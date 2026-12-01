defmodule Hologram.Migration.BackfillContentionTest do
  # A migration file running beside a session whose writes aren't committed yet: the file waits for
  # them before its first op, so what its backfills check and read is what stands when it commits.
  #
  # async: false - every module of the scratch tier opens raw sessions beside its scratch
  # connection.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Migrator, only: [run: 3]

  alias Hologram.DB.Connection
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0",
    timestamp: ~U[2026-08-13 09:15:22.000000Z]
  }

  setup %{scratch: scratch} do
    create =
      migration("20260813091522", [
        create_entity(MyApp.Region),
        add_attribute(MyApp.Region, :name, :string, optional: true),
        create_entity(MyApp.Stop),
        add_attribute(MyApp.Stop, :note, :string, optional: true),
        create_entity(MyApp.Team),
        add_attribute(MyApp.Team, :name, :string, optional: true),
        add_to_one(MyApp.Team, :region, MyApp.Region, optional: true),
        create_entity(MyApp.User),
        add_attribute(MyApp.User, :nick, :string, optional: true),
        create_entity(MyApp.Trip),
        add_attribute(MyApp.Trip, :kind, :string, optional: true),
        add_attribute(MyApp.Trip, :title, :string, optional: true),
        add_to_one(MyApp.Trip, :owner, MyApp.User, optional: true),
        add_to_one(MyApp.Trip, :team, MyApp.Team, optional: true)
      ])

    first_model = Model.fold(Model.empty(), create.ops)

    route(scratch, fn -> assert run([create], first_model, @context) == :ok end)

    [create: create, first_model: first_model]
  end

  defp add_attribute(entity, name, type, opts) do
    %{op: :add_attribute, entity: entity, name: name, type: type, opts: opts, line: 3}
  end

  defp add_to_one(entity, name, target, opts) do
    %{op: :add_relationship, entity: entity, name: name, type: target, opts: opts, line: 4}
  end

  defp create_entity(entity), do: %{op: :create_entity, entity: entity, line: 2}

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

  # Runs the file while another session holds the given writes, which it commits once the file waits
  # for it.
  defp run_beside(context, ops, statements) do
    %{create: create, first_model: first_model, scratch: scratch, scratch_opts: scratch_opts} =
      context

    file = migration("20260813142237", ops)
    post_model = Model.fold(first_model, ops)

    session = start_supervised!({Postgrex, scratch_opts}, id: :session)

    Postgrex.query!(session, "BEGIN", [])
    Enum.each(statements, &Postgrex.query!(session, &1, []))

    # A refusal is kept as a value, since a raise would take the linked test down with it.
    migration =
      Task.async(fn ->
        route(scratch, fn ->
          try do
            run([create, file], post_model, @context)
          rescue
            error -> {:error, error}
          end
        end)
      end)

    wait_for_blocked_sessions(scratch_opts, 1)

    Postgrex.query!(session, "COMMIT", [])

    Task.await(migration, 30_000)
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
        op: :change_attribute,
        entity: MyApp.Trip,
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
        compile_migration("20260813091599", """
        change_entity MyApp.Trip do
          change_attribute :title, optional: false, backfill: fn kind -> kind <> "?" end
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
        create_entity(MyApp.Address),
        add_attribute(MyApp.Address, :label, :string, optional: true),
        add_to_one(MyApp.Trip, :address, MyApp.Address,
          backfill: %Value{term: {:create, [label: {:name, [:team, :name]}]}}
        ),
        last_op
      ]
    end

    defp delete_attribute(entity, name) do
      %{op: :delete_attribute, entity: entity, name: name, line: 5}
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
        op: :change_relationship,
        entity: MyApp.Trip,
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
        %{op: :delete_relationship, entity: MyApp.Trip, name: :team, line: 5}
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
end
