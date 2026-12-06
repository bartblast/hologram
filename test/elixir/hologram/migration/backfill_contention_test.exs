defmodule Hologram.Migration.BackfillContentionTest do
  # A migration file running beside a session whose writes aren't committed yet: the file waits for
  # them before its first op, so what its ops check and read is what stands when it commits. And a
  # session the file, or the renames ahead of it, would deadlock with if it locked less than it does,
  # or later.
  #
  # async: false - every module of the scratch tier opens raw sessions beside its scratch
  # connection.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import ExUnit.CaptureLog, only: [capture_log: 1]
  import Hologram.Migrator, only: [apply_pending: 3, run: 3]

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Connection
  alias Hologram.DB.Introspection
  alias Hologram.DB.Mapper
  alias Hologram.DB.SchemaReconciler
  alias Hologram.DB.TableLock
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.Renderer
  alias Hologram.Migration.Value

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  setup %{scratch: scratch} do
    create =
      migration("20260813091522000", [
        create_entity_type(MyApp.Account),
        %{op: :set_user_entity_type, entity_type: MyApp.Account, line: 2},
        create_entity_type(MyApp.Depot),
        create_entity_type(MyApp.Region),
        add_attribute(MyApp.Region, :name, :string, optional: true),
        create_entity_type(MyApp.Stop),
        add_attribute(MyApp.Stop, :note, :string, optional: true),
        create_entity_type(MyApp.Team),
        add_attribute(MyApp.Team, :name, :string, optional: true),
        add_to_one(MyApp.Team, :region, MyApp.Region, optional: true),
        create_entity_type(MyApp.User),
        add_attribute(MyApp.User, :nick, :string, optional: true),
        create_entity_type(MyApp.Trip),
        add_attribute(MyApp.Trip, :cost, :float, optional: true),
        add_attribute(MyApp.Trip, :kind, :string, optional: true),
        add_attribute(MyApp.Trip, :state, :enum, optional: true, values: [:open, :closed]),
        add_attribute(MyApp.Trip, :title, :string, optional: true),
        add_to_one(MyApp.Trip, :owner, MyApp.User, optional: true),
        add_to_one(MyApp.Trip, :team, MyApp.Team, optional: true),
        %{op: :add_role, entity_type: MyApp.Trip, name: :editor, opts: [], line: 5}
      ])

    first_model = Model.fold(Model.empty(), create.ops)

    route(scratch, fn -> assert run([create], first_model, @context) == :ok end)

    [create: create, first_model: first_model]
  end

  defp add_attribute(entity, name, type, opts) do
    %{op: :add_attribute, entity_type: entity, name: name, type: type, opts: opts, line: 3}
  end

  defp add_to_one(entity, name, target, opts) do
    %{op: :add_relationship, entity_type: entity, name: name, type: target, opts: opts, line: 4}
  end

  defp create_entity_type(entity), do: %{op: :create_entity_type, entity_type: entity, line: 2}

  defp insert_row(scratch, table, values) do
    columns = Enum.map(values, fn {name, _value} -> ~s("#{name}", ) end)
    params = Enum.map(values, fn {_name, value} -> value end)

    slots =
      values
      |> Enum.with_index(1)
      |> Enum.map(fn {_value, position} -> "$#{position}, " end)

    route(scratch, fn ->
      {:ok, %{rows: [[id]]}} =
        Connection.query(
          ~s|INSERT INTO "hologram_data"."#{table}" (#{columns}"id", "created_at", | <>
            ~s|"server_created_at", "server_created_seq", "server_updated_at", | <>
            ~s|"server_updated_seq", "updated_at", "$revisions") | <>
            ~s|VALUES (#{slots}gen_random_uuid(), now(), now(), 0, now(), 0, now(), '{}') | <>
            ~s|RETURNING "id"|,
          params
        )

      id
    end)
  end

  defp migration(version, ops) do
    %{version: version, path: "app/migrations/#{version}.ex", ops: ops}
  end

  # The given column of the row each trip's reference points at.
  defp pointed(scratch, column, table, reference) do
    values(
      scratch,
      ~s|SELECT p."#{column}" FROM "hologram_data"."my_app_trip" t | <>
        ~s|JOIN "hologram_data"."#{table}" p ON p."id" = t."#{reference}" ORDER BY 1|
    )
  end

  # Runs the file while another session holds what the given statements take. Once the file waits for
  # it, the session runs the late statements and commits.
  defp run_beside(context, ops, statements, late_statements \\ []) do
    session = start_session(context)

    Postgrex.query!(session, "BEGIN", [])
    Enum.each(statements, &Postgrex.query!(session, &1, []))

    migration = start_file(context, ops)
    wait_for_blocked_sessions(context.scratch_opts, 1)

    Enum.each(late_statements, &Postgrex.query!(session, &1, []))
    Postgrex.query!(session, "COMMIT", [])

    Task.await(migration, 30_000)
  end

  # A refusal is kept as a value, since a raise would take the linked test down with it.
  defp start_file(context, ops) do
    %{create: create, first_model: first_model, scratch: scratch} = context

    file = migration("20260813142237000", ops)
    post_model = Model.fold(first_model, ops)

    Task.async(fn ->
      route(scratch, fn ->
        try do
          run([create, file], post_model, @context)
        rescue
          error -> {:error, error}
        end
      end)
    end)
  end

  defp start_session(context, id \\ :session) do
    start_supervised!({Postgrex, context.scratch_opts}, id: id)
  end

  defp values(scratch, statement) do
    route(scratch, fn ->
      {:ok, %{rows: rows}} = Connection.query(statement)

      List.flatten(rows)
    end)
  end

  describe "run/3, a tightening beside a session adding a row with no value" do
    @insert ~s|INSERT INTO "hologram_data"."my_app_trip" ("id", "kind", "created_at", | <>
              ~s|"server_created_at", "server_created_seq", "server_updated_at", | <>
              ~s|"server_updated_seq", "updated_at", "$revisions") | <>
              ~s|VALUES (gen_random_uuid(), 'b', now(), now(), 0, now(), 0, now(), '{}')|

    setup %{scratch: scratch} do
      insert_row(scratch, "my_app_trip", kind: "a")

      :ok
    end

    defp tighten_title(changes) do
      %{
        op: :update_attribute,
        entity_type: MyApp.Trip,
        name: :title,
        changes: [{:optional, false} | changes],
        line: 3
      }
    end

    defp titles(scratch) do
      values(scratch, ~s|SELECT "title" FROM "hologram_data"."my_app_trip" ORDER BY "kind"|)
    end

    test "fills it with a constant", %{scratch: scratch} = context do
      ops = [tighten_title(backfill: "x")]

      assert run_beside(context, ops, [@insert]) == :ok
      assert titles(scratch) == ["x", "x"]
    end

    test "fills it with the declared default", %{scratch: scratch} = context do
      ops = [tighten_title(default: "x")]

      assert run_beside(context, ops, [@insert]) == :ok
      assert titles(scratch) == ["x", "x"]
    end

    test "fills it with an expression", %{scratch: scratch} = context do
      ops = [tighten_title(backfill: %Value{term: {:concat, [{:name, [:kind]}, {:value, "!"}]}})]

      assert run_beside(context, ops, [@insert]) == :ok
      assert titles(scratch) == ["a!", "b!"]
    end

    test "fills it with an Elixir function", %{scratch: scratch} = context do
      module =
        compile_migration("20260813091559000", """
        update_entity_type MyApp.Trip do
          update_attribute :title, optional: false, backfill: fn kind -> kind <> "?" end
        end
        """)

      %{ops: ops} = module.__hologram_migration__()

      assert run_beside(context, ops, [@insert]) == :ok
      assert titles(scratch) == ["a?", "b?"]
    end
  end

  # Most are read twice: by a file that then deletes what it reads, and by one that then changes a
  # table the session holds too, so that the file can't commit ahead of the session.
  describe "run/3, a backfill reading other rows beside a session changing them" do
    @hold_stop ~s|LOCK TABLE "hologram_data"."my_app_stop" IN SHARE ROW EXCLUSIVE MODE|

    @leave_team ~s|UPDATE "hologram_data"."my_app_trip" SET "team_id" = NULL | <>
                  ~s|WHERE "kind" = 'car'|

    @move_team ~s|UPDATE "hologram_data"."my_app_team" SET "region_id" = | <>
                 ~s|(SELECT "id" FROM "hologram_data"."my_app_region" WHERE "name" = 'South')|

    @rename_kind ~s|UPDATE "hologram_data"."my_app_trip" SET "kind" = 'van' WHERE "kind" = 'bus'|

    @rename_region ~s|UPDATE "hologram_data"."my_app_region" SET "name" = 'South'|

    @rename_team ~s|UPDATE "hologram_data"."my_app_team" SET "name" = 'Red'|

    setup %{scratch: scratch} do
      region_id = insert_row(scratch, "my_app_region", name: "North")
      team_id = insert_row(scratch, "my_app_team", name: "Blue", region_id: region_id)

      for kind <- ["bus", "bus", "car"] do
        insert_row(scratch, "my_app_trip", kind: kind, team_id: team_id)
      end

      :ok
    end

    defp change_stop, do: add_attribute(MyApp.Stop, :extra, :string, optional: true)

    defp create_address(last_op) do
      [
        create_entity_type(MyApp.Address),
        add_attribute(MyApp.Address, :label, :string, optional: true),
        add_to_one(MyApp.Trip, :address, MyApp.Address,
          backfill: %Value{term: {:create, [label: {:name, [:team, :name]}]}}
        ),
        last_op
      ]
    end

    defp delete_attribute(entity, name) do
      %{op: :delete_attribute, entity_type: entity, name: name, line: 5}
    end

    defp fill(entity, name, type, term) do
      add_attribute(entity, name, type, optional: true, backfill: %Value{term: term})
    end

    defp fill_label(path), do: fill(MyApp.Trip, :label, :string, {:name, path})

    defp fill_top_kind do
      fill(
        MyApp.Team,
        :top_kind,
        :string,
        {:most_common, {:referencing, MyApp.Trip, :team}, :kind}
      )
    end

    defp fill_trip_count do
      fill(MyApp.Team, :trip_count, :integer, {:count, {:referencing, MyApp.Trip, :team}})
    end

    defp labels(scratch) do
      values(scratch, ~s|SELECT "label" FROM "hologram_data"."my_app_trip" ORDER BY 1|)
    end

    defp team_values(scratch, column) do
      values(scratch, ~s|SELECT "#{column}" FROM "hologram_data"."my_app_team"|)
    end

    defp tighten_owner do
      %{
        op: :update_relationship,
        entity_type: MyApp.Trip,
        name: :owner,
        changes: [
          optional: false,
          backfill: %Value{term: {:create, [nick: {:name, [:team, :name]}]}}
        ],
        line: 6
      }
    end

    test "reads the row a path leads to", %{scratch: scratch} = context do
      ops = [fill_label([:team, :name]), change_stop()]

      assert run_beside(context, ops, [@rename_team, @hold_stop]) == :ok
      assert labels(scratch) == ["Red", "Red", "Red"]
    end

    test "reads the row a path leads to before the attribute goes",
         %{scratch: scratch} = context do
      ops = [fill_label([:team, :name]), delete_attribute(MyApp.Team, :name)]

      assert run_beside(context, ops, [@rename_team]) == :ok
      assert labels(scratch) == ["Red", "Red", "Red"]
    end

    test "reads the row two hops lead to", %{scratch: scratch} = context do
      ops = [fill_label([:team, :region, :name]), change_stop()]

      assert run_beside(context, ops, [@rename_region, @hold_stop]) == :ok
      assert labels(scratch) == ["South", "South", "South"]
    end

    test "reads the row two hops lead to before the attribute goes",
         %{scratch: scratch} = context do
      ops = [fill_label([:team, :region, :name]), delete_attribute(MyApp.Region, :name)]

      assert run_beside(context, ops, [@rename_region]) == :ok
      assert labels(scratch) == ["South", "South", "South"]
    end

    test "reads the row in the middle of two hops", %{scratch: scratch} = context do
      insert_row(scratch, "my_app_region", name: "South")

      ops = [fill_label([:team, :region, :name]), change_stop()]

      assert run_beside(context, ops, [@move_team, @hold_stop]) == :ok
      assert labels(scratch) == ["South", "South", "South"]
    end

    # A row leaving the reference holds nothing on the table the count fills.
    test "counts the rows", %{scratch: scratch} = context do
      ops = [fill_trip_count(), change_stop()]
      assert run_beside(context, ops, [@leave_team, @hold_stop]) == :ok
      assert team_values(scratch, "trip_count") == [2]
    end

    test "counts the rows before their reference goes", %{scratch: scratch} = context do
      ops = [
        fill_trip_count(),
        %{op: :delete_relationship, entity_type: MyApp.Trip, name: :team, line: 5}
      ]

      assert run_beside(context, ops, [@leave_team]) == :ok
      assert team_values(scratch, "trip_count") == [2]
    end

    test "reads the most common value", %{scratch: scratch} = context do
      ops = [fill_top_kind(), change_stop()]
      assert run_beside(context, ops, [@rename_kind, @hold_stop]) == :ok
      assert team_values(scratch, "top_kind") == ["van"]
    end

    test "reads the most common value before its attribute goes",
         %{scratch: scratch} = context do
      ops = [fill_top_kind(), delete_attribute(MyApp.Trip, :kind)]
      assert run_beside(context, ops, [@rename_kind]) == :ok
      assert team_values(scratch, "top_kind") == ["van"]
    end

    test "makes the rows of an added to-one", %{scratch: scratch} = context do
      ops = create_address(change_stop())

      assert run_beside(context, ops, [@rename_team, @hold_stop]) == :ok
      assert pointed(scratch, "label", "my_app_address", "address_id") == ["Red", "Red", "Red"]
    end

    test "makes the rows of an added to-one before the attribute goes",
         %{scratch: scratch} = context do
      ops = create_address(delete_attribute(MyApp.Team, :name))

      assert run_beside(context, ops, [@rename_team]) == :ok
      assert pointed(scratch, "label", "my_app_address", "address_id") == ["Red", "Red", "Red"]
    end

    test "makes the rows of a tightened to-one", %{scratch: scratch} = context do
      ops = [tighten_owner(), change_stop()]

      assert run_beside(context, ops, [@rename_team, @hold_stop]) == :ok
      assert pointed(scratch, "nick", "my_app_user", "owner_id") == ["Red", "Red", "Red"]
    end

    test "makes the rows of a tightened to-one before the attribute goes",
         %{scratch: scratch} = context do
      ops = [tighten_owner(), delete_attribute(MyApp.Team, :name)]

      assert run_beside(context, ops, [@rename_team]) == :ok
      assert pointed(scratch, "nick", "my_app_user", "owner_id") == ["Red", "Red", "Red"]
    end
  end

  describe "run/3, a check beside a session writing what it would refuse" do
    defp assert_refused(result, message) do
      assert {:error, %RuntimeError{message: ^message}} = result
    end

    defp insert_trip(column, value) do
      ~s|INSERT INTO "hologram_data"."my_app_trip" ("id", "#{column}", "created_at", | <>
        ~s|"server_created_at", "server_created_seq", "server_updated_at", | <>
        ~s|"server_updated_seq", "updated_at", "$revisions") | <>
        ~s|VALUES (gen_random_uuid(), #{value}, now(), now(), 0, now(), 0, now(), '{}')|
    end

    test "refuses a tightening over its nil", context do
      assert_refused(
        run_beside(context, [tighten_title([])], [insert_trip("kind", "'a'")]),
        ~s(cannot make column "title" on table "my_app_trip" required - ) <>
          "found 1 row with NULL - add backfill: <value or expression> to the op, " <>
          "declare default: <value>, keep the attribute optional: true, or fix the data"
      )
    end

    # A unique attribute declares no default, so nothing fills the column.
    test "refuses a required add over its row", context do
      ops = [
        add_attribute(MyApp.Trip, :serial, :integer, optional: true, unique: true),
        %{
          op: :update_attribute,
          entity_type: MyApp.Trip,
          name: :serial,
          changes: [optional: false],
          line: 4
        }
      ]

      assert {:error, %RuntimeError{message: message}} =
               run_beside(context, ops, [insert_trip("kind", "'a'")])

      assert message =~
               ~s(cannot add required column "serial" to table "my_app_trip" - ) <>
                 "1 existing row would have no value - "
    end

    test "refuses a type change its value can't take", %{scratch: scratch} = context do
      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Trip,
          name: :cost,
          changes: [type: :integer],
          line: 3
        }
      ]

      assert_refused(
        run_beside(context, ops, [insert_trip("cost", "1.5")]),
        ~s(1 row in "my_app_trip"."cost" cannot convert from float8 to int8 - ) <>
          "fix the data or remove the attribute and re-add it with the new type"
      )

      assert values(scratch, ~s|SELECT "cost" FROM "hologram_data"."my_app_trip"|) == [1.5]
    end

    test "refuses removing the enum value it holds", context do
      ops = [
        %{
          op: :delete_enum_value,
          entity_type: MyApp.Trip,
          attribute: :state,
          value: :closed,
          line: 3
        }
      ]

      assert_refused(
        run_beside(context, ops, [insert_trip("state", "'closed'")]),
        ~s(found 1 row in "my_app_trip"."state" holding removed enum value 'closed' - ) <>
          "update the rows or re-add the value"
      )
    end
  end

  describe "run/3, a role rename beside a session granting the role" do
    test "gives the grant the id of its new label", %{scratch: scratch} = context do
      user_id =
        scratch
        |> insert_row("my_app_account", [])
        |> Ecto.UUID.load!()

      insert_grant =
        ~s|INSERT INTO "hologram_data"."hologram_role_grant" ("id", "user_id", "role", | <>
          ~s|"created_at", "server_created_at", "server_created_seq", "server_updated_at", | <>
          ~s|"server_updated_seq", "updated_at", "$revisions") | <>
          ~s|VALUES ('#{grant_id(user_id, "editor")}', '#{user_id}', 'editor', | <>
          ~s|now(), now(), 0, now(), 0, now(), '{}')|

      ops = [rename_role(), change_stop()]

      assert run_beside(context, ops, [insert_grant, @hold_stop]) == :ok

      assert values(
               scratch,
               ~s|SELECT "role"::text, "id"::text FROM "hologram_data"."hologram_role_grant"|
             ) == ["writer", grant_id(user_id, "writer")]
    end

    # The grant names no resource.
    defp grant_id(user_id, role) do
      user_id
      |> Entity.uuid_to_id()
      |> RoleGrant.derive_id_from_labels(nil, nil, role)
      |> Entity.id_to_uuid()
    end

    defp rename_role do
      %{op: :rename_role, entity_type: MyApp.Trip, from: :editor, to: :writer, line: 4}
    end
  end

  describe "run/3, a database that is repeatable read by default" do
    test "reads what the file waited for", %{scratch: scratch} = context do
      insert_row(scratch, "my_app_trip", kind: "a")

      # The file's session is started later, so it gets it from the database.
      [database] = values(scratch, "SELECT quote_ident(current_database())")

      Postgrex.query!(
        scratch,
        "ALTER DATABASE #{database} SET default_transaction_isolation = 'repeatable read'",
        []
      )

      assert run_beside(context, [tighten_title(backfill: "x")], [@insert]) == :ok
      assert titles(scratch) == ["x", "x"]
    end
  end

  describe "run/3, beside a session taking locks of its own" do
    setup %{scratch: scratch} do
      team_id = insert_row(scratch, "my_app_team", name: "Blue")
      insert_row(scratch, "my_app_trip", kind: "bus", team_id: team_id)

      :ok
    end

    # Stops each write of the trips, under all the file's locks, until the session it returns lets go
    # of its advisory lock.
    defp pause_trip_updates(%{scratch: scratch} = context) do
      Postgrex.query!(
        scratch,
        """
        CREATE FUNCTION "public"."pause"() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          PERFORM pg_advisory_xact_lock(1);
          RETURN NEW;
        END
        $$
        """,
        []
      )

      Postgrex.query!(
        scratch,
        ~s|CREATE TRIGGER "pause" BEFORE UPDATE ON "hologram_data"."my_app_trip" | <>
          ~s|FOR EACH ROW EXECUTE FUNCTION "public"."pause"()|,
        []
      )

      holder = start_session(context, :holder)
      Postgrex.query!(holder, "SELECT pg_advisory_lock(1)", [])

      holder
    end

    # Each op updates the trips, so the second one checks the reference to the team.
    defp write_trips_twice do
      [
        add_attribute(MyApp.Trip, :first, :integer, default: 1),
        add_attribute(MyApp.Trip, :second, :integer, default: 2)
      ]
    end

    test "finishes when the session read a table the file reads and then changes, and writes it",
         %{scratch: scratch} = context do
      ops = [fill_label([:team, :name]), delete_attribute(MyApp.Team, :name)]

      assert run_beside(
               context,
               ops,
               [~s|SELECT "name" FROM "hologram_data"."my_app_team"|],
               [@rename_team]
             ) == :ok

      assert labels(scratch) == ["Red"]
    end

    # Reading the team alone would lock it SHARE, which lets the session in: it would wait for that
    # lock holding the row the file's second write of the trips waits for.
    test "finishes when the session holds a row FOR UPDATE that the trips point at, and updates it",
         %{scratch: scratch} = context do
      ops = [fill_label([:team, :name]) | write_trips_twice()]

      assert run_beside(
               context,
               ops,
               [~s|SELECT "id" FROM "hologram_data"."my_app_team" FOR UPDATE|],
               [@rename_team]
             ) == :ok

      assert labels(scratch) == ["Red"]
    end

    # Without a lock on the team, the delete would hold its row and wait for the trips, which its own
    # check reads, while the file's second write of them waits for the row.
    @tag :requires_superuser
    test "finishes when the session deletes a row the trips point at",
         %{scratch_opts: scratch_opts} = context do
      holder = pause_trip_updates(context)

      migration = start_file(context, write_trips_twice())
      wait_for_blocked_sessions(scratch_opts, 1)

      # Looks for a deadlock as soon as it waits, so it's the file that would find one.
      session = start_session(context)
      Postgrex.query!(session, "SET deadlock_timeout = '1ms'", [])

      delete =
        Task.async(fn ->
          Postgrex.query(session, ~s|DELETE FROM "hologram_data"."my_app_team"|, [])
        end)

      wait_for_blocked_sessions(scratch_opts, 2)
      Process.sleep(100)

      Postgrex.query!(holder, "SELECT pg_advisory_unlock(1)", [])

      assert Task.await(migration, 30_000) == :ok

      # Refused as it is with no migration running. PostgreSQL 18 and later report the RESTRICT key
      # as a restrict violation, earlier versions as a foreign key violation.
      assert {:error, %Postgrex.Error{postgres: %{code: code}}} = Task.await(delete, 30_000)
      assert code in [:foreign_key_violation, :restrict_violation]
    end

    # The file's table locks don't cover the migration table, which a session can hold SHARE while it
    # waits for the trips, and the file's INSERT into it then closes the cycle.
    @tag :requires_superuser
    test "runs the file again when PostgreSQL stops it as a deadlock victim",
         %{scratch: scratch, scratch_opts: scratch_opts} = context do
      holder = pause_trip_updates(context)

      log =
        capture_log(fn ->
          migration = start_file(context, write_trips_twice())
          wait_for_blocked_sessions(scratch_opts, 1)

          # Looks for a deadlock long after the file does, so it's the file PostgreSQL stops.
          session = start_session(context)
          Postgrex.query!(session, "SET deadlock_timeout = '60s'", [])
          Postgrex.query!(session, "BEGIN", [])

          Postgrex.query!(
            session,
            ~s|LOCK TABLE "hologram_system"."migration" IN SHARE MODE|,
            []
          )

          update =
            Task.async(fn ->
              Postgrex.query(
                session,
                ~s|UPDATE "hologram_data"."my_app_trip" SET "id" = "id"|,
                []
              )
            end)

          wait_for_blocked_sessions(scratch_opts, 2)

          Postgrex.query!(holder, "SELECT pg_advisory_unlock(1)", [])

          assert {:ok, _result} = Task.await(update, 30_000)
          Postgrex.query!(session, "COMMIT", [])

          assert Task.await(migration, 30_000) == :ok
        end)

      assert log =~
               "Hologram: migration 20260813142237000 was stopped by a deadlock, running it again"

      assert values(scratch, ~s|SELECT "first" FROM "hologram_data"."my_app_trip"|) == [1]
      assert values(scratch, ~s|SELECT "second" FROM "hologram_data"."my_app_trip"|) == [2]
    end
  end

  describe "run/3, renames beside a session taking locks of its own" do
    defp primary_key(scratch, table) do
      values(
        scratch,
        ~s|SELECT "conname" FROM pg_catalog.pg_constraint WHERE "contype" = 'p' | <>
          ~s|AND "conrelid" = '"hologram_data"."#{table}"'::regclass|
      )
    end

    # The session looks for no deadlock itself, so it's the boot that would find one.
    @tag :requires_superuser
    test "finish when the session read one renamed table and then reads another",
         %{scratch: scratch} = context do
      for table <- ["my_app_account", "my_app_trip"] do
        Postgrex.query!(
          scratch,
          ~s|ALTER TABLE "hologram_data"."#{table}" | <>
            ~s|RENAME CONSTRAINT "#{table}_$pk" TO "#{table}_old_$pk"|,
          []
        )
      end

      assert run_beside(
               context,
               [],
               [
                 "SET deadlock_timeout = '1min'",
                 ~s|SELECT "id" FROM "hologram_data"."my_app_trip"|
               ],
               [~s|SELECT "id" FROM "hologram_data"."my_app_account"|]
             ) == :ok

      assert primary_key(scratch, "my_app_account") == ["my_app_account_$pk"]
      assert primary_key(scratch, "my_app_trip") == ["my_app_trip_$pk"]
    end
  end

  describe "apply_pending/3, the locks held at the end of a file" do
    # What may be held on a table planned in the given mode: the modes it makes no difference to.
    @covered %{
      share: ["AccessShareLock", "RowShareLock", "ShareLock"],
      share_row_exclusive: [
        "AccessShareLock",
        "RowExclusiveLock",
        "RowShareLock",
        "ShareLock",
        "ShareRowExclusiveLock",
        "ShareUpdateExclusiveLock"
      ],
      exclusive: [
        "AccessShareLock",
        "ExclusiveLock",
        "RowExclusiveLock",
        "RowShareLock",
        "ShareLock",
        "ShareRowExclusiveLock",
        "ShareUpdateExclusiveLock"
      ]
    }

    @planned %{
      access_exclusive: "AccessExclusiveLock",
      exclusive: "ExclusiveLock",
      share: "ShareLock",
      share_row_exclusive: "ShareRowExclusiveLock"
    }

    @unplanned ["AccessShareLock", "RowExclusiveLock", "RowShareLock"]

    defp covered?(_mode, :access_exclusive), do: true

    defp covered?(mode, nil), do: mode in @unplanned

    defp covered?(mode, planned), do: mode in @covered[planned]

    # The modes the calling session holds, by table, for the given tables by oid.
    defp held_modes(tables) do
      {:ok, %{rows: rows}} =
        Connection.query("""
        SELECT "relation"::int8, "mode" FROM pg_catalog.pg_locks
        WHERE "pid" = pg_backend_pid() AND "locktype" = 'relation' AND "granted"
        """)

      for [oid, mode] <- rows, Map.has_key?(tables, oid), do: {tables[oid], mode}
    end

    # The plan of the file, as the migrator makes it.
    defp planned_modes(ops, model) do
      render = Renderer.render(ops, model)
      assert render.tail == []

      companions = %{
        op: :fill_companions,
        columns: render.added_columns,
        mapping: Mapper.derive_from_model!(render.post_model)
      }

      render.transactional
      |> Enum.concat([companions])
      |> TableLock.plan(Introspection.schema())
      |> Map.new(fn {table, mode} -> {{"hologram_data", table}, mode} end)
    end

    # Hologram's tables as they stand, by oid, since a file can rename or drop one.
    defp standing_tables do
      {:ok, %{rows: rows}} =
        Connection.query("""
        SELECT c."oid"::int8, n."nspname"::text, c."relname"::text
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n."oid" = c."relnamespace"
        WHERE n."nspname" IN ('hologram_data', 'hologram_system') AND c."relkind" = 'r'
        """)

      Map.new(rows, fn [oid, schema, table] -> {oid, {schema, table}} end)
    end

    # Locks of every mode, and ops of most kinds, on rows that make them write.
    defp wide_ops do
      [
        fill_label([:team, :region, :name]),
        fill_trip_count(),
        tighten_title(default: "x"),
        tighten_owner(),
        %{
          op: :update_attribute,
          entity_type: MyApp.Trip,
          name: :cost,
          changes: [type: :integer],
          line: 7
        },
        %{
          op: :delete_enum_value,
          entity_type: MyApp.Trip,
          attribute: :state,
          value: :closed,
          line: 8
        },
        rename_role(),
        add_attribute(MyApp.Trip, :grade, :string, default: "low"),
        %{op: :rename_attribute, entity_type: MyApp.Trip, from: :kind, to: :category, line: 9},
        add_to_one(MyApp.Stop, :depot, MyApp.Depot, optional: true),
        delete_attribute(MyApp.Stop, :note),
        %{op: :delete_relationship, entity_type: MyApp.Trip, name: :team, line: 10},
        create_entity_type(MyApp.Address),
        add_attribute(MyApp.Address, :label, :string, optional: true),
        add_to_one(MyApp.Trip, :address, MyApp.Address,
          backfill: %Value{term: {:create, [label: {:name, [:title]}]}}
        ),
        %{op: :rename_entity_type, from: MyApp.Stop, to: MyApp.Station, line: 11}
      ]
    end

    test "are within the plan", %{first_model: first_model, scratch: scratch} do
      region_id = insert_row(scratch, "my_app_region", name: "North")
      team_id = insert_row(scratch, "my_app_team", name: "Blue", region_id: region_id)

      insert_row(scratch, "my_app_stop", note: "a")
      insert_row(scratch, "my_app_trip", cost: 1.0, kind: "bus", state: "open", team_id: team_id)

      ops = wide_ops()

      route(scratch, fn ->
        tables = standing_tables()
        planned = planned_modes(ops, first_model)

        assert planned == %{
                 {"hologram_data", "hologram_role_grant"} => :exclusive,
                 {"hologram_data", "my_app_account"} => :exclusive,
                 {"hologram_data", "my_app_depot"} => :share_row_exclusive,
                 {"hologram_data", "my_app_region"} => :share,
                 {"hologram_data", "my_app_stop"} => :access_exclusive,
                 {"hologram_data", "my_app_team"} => :access_exclusive,
                 {"hologram_data", "my_app_trip"} => :access_exclusive,
                 {"hologram_data", "my_app_user"} => :exclusive
               }

        # The file logs the rows of this type it makes, and a label added in the transaction below can't
        # be used in it.
        SchemaReconciler.add_oplog_entity_types([MyApp.Address])

        {:ok, held} =
          Connection.transaction(fn ->
            apply_pending([migration("20260813142237000", ops)], first_model, @context)

            held_modes(tables)
          end)

        for {table, mode} <- planned do
          assert {table, @planned[mode]} in held
        end

        # Beside the tables it locks, it writes Hologram's own.
        assert {{"hologram_system", "migration"}, "RowExclusiveLock"} in held

        assert Enum.reject(held, fn {table, mode} -> covered?(mode, planned[table]) end) == []
      end)
    end
  end
end
