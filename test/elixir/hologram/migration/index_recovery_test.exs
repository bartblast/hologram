defmodule Hologram.Migration.IndexRecoveryTest do
  # The two states a deploy can die in that leave an index unfinished, and what the next
  # boot does with each: the index is ABSENT when the node died before its build began, and
  # INVALID when it died partway. Neither heals on its own - the file is recorded as
  # applied, so no later boot revisits it, and an invalid index still reads as present to
  # the drift check.
  #
  # Structurally unreachable from the sandboxed tier, which is why the repair path shipped
  # with only its no-op cases covered: a concurrent build refuses to run inside a
  # transaction and waits on every other transaction that could see the table, and the
  # sandbox is made of both. Everything here is a real build against committed rows.
  #
  # The invalid index is reached the way a crash reaches it where a build can reach it: a
  # unique build over rows that duplicate a key fails, and what it leaves behind is what a
  # killed build leaves behind. Two states are written into the catalog instead (see
  # set_index_ready/2). An invalid index that still takes writes, which a build leaves only
  # when a repeat lands between its snapshot and its check of the rows - reaching it for real
  # takes two writers held across the build's two waits, told apart by its progress. And an
  # invalid index holding the name of one a file builds over a column it adds, which no build
  # can leave, since the column isn't there before the file.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Migrator

  alias Hologram.DB.Connection
  alias Hologram.DB.DDL
  alias Hologram.DB.Mapper
  alias Hologram.DB.Schema
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.Migrator.Dev

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  # The one unique index the model derives: the grant fact, with nulls compared as values.
  @index "hologram_role_grant_user_id_entity_type_entity_id_role_$uidx"

  @index_op %{
    op: :create_index,
    table: "hologram_role_grant",
    index: @index,
    columns: ["user_id", "entity_type", "entity_id", "role"],
    nulls_distinct: false,
    unique: true
  }

  @key_index "my_app_task_kind_code_$uidx"

  @key_index_op %{
    op: :create_index,
    table: "my_app_task",
    index: @key_index,
    columns: ["kind", "code"],
    not_null: ["code"],
    nulls_distinct: false,
    unique: true
  }

  @retired_index "my_app_task_slug_kind_$old_uidx"

  @slug_kind_index "my_app_task_slug_kind_$uidx"

  @duplicate_key_msg ~s{found 1 duplicate key in "my_app_task" over ("kind", "code") - a unique index cannot be built while rows repeat a key - update the rows or drop the unique declaration}

  @duplicate_grant_msg ~s{found 1 duplicate key in "hologram_role_grant" over ("user_id", "entity_type", "entity_id", "role") - a unique index cannot be built while rows repeat a key - update the rows or drop the unique declaration}

  @duplicate_slug_msg ~s{found 1 duplicate key in "my_app_task" over ("slug") - a unique index cannot be built while rows repeat a key - update the rows or drop the unique declaration}

  @global_grant_statement """
  INSERT INTO "hologram_data"."hologram_role_grant"
    ("id", "user_id", "role", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
  VALUES (gen_random_uuid(), $1, 'editor', now(), now(), 0, now(), 0, now(), '{}')
  """

  @task_statement """
  INSERT INTO "hologram_data"."my_app_task" ("id", "slug", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
  VALUES (gen_random_uuid(), $1, now(), now(), 0, now(), 0, now(), '{}')
  """

  defp build_index_concurrently(op \\ @index_op) do
    concurrent_op = Map.put(op, :concurrently, true)
    [statement] = DDL.statements(concurrent_op)

    Connection.query(statement)
  end

  # A computed fill of every row of the table, reading the slug.
  defp computed_copy(version) do
    migration(version, [
      %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :copy,
        type: :string,
        opts: [optional: true, backfill: %Value{term: {:name, [:slug]}}],
        line: 3
      }
    ])
  end

  # A row of a new type for each task, holding its slug.
  defp copy_of_tasks_ops do
    [
      %{op: :create_entity_type, entity_type: MyApp.Label, line: 3},
      %{
        op: :add_attribute,
        entity_type: MyApp.Label,
        name: :name,
        type: :string,
        opts: [optional: true],
        line: 4
      },
      extract(MyApp.Task, :label, MyApp.Label, name: {:name, [:slug]})
    ]
  end

  defp count_rows(from_where) do
    {:ok, %{rows: [[count]]}} =
      Connection.query(~s|SELECT COUNT(*) FROM "hologram_data".#{from_where}|)

    count
  end

  # The key's index as the given model derives it, under its retired name - what the file's
  # retirement leaves from the index the file replaced.
  defp create_retired_index(model, name \\ @retired_index) do
    definition =
      model
      |> Mapper.derive_from_model!()
      |> Schema.from_mapping()
      |> get_in([Access.key!(:tables), "my_app_task", :indexes, @slug_kind_index])

    %{op: :create_index, table: "my_app_task", index: name}
    |> Map.merge(definition)
    |> DDL.statements()
    |> Enum.each(&({:ok, _result} = Connection.query(&1)))
  end

  defp delete_all_rows_but_one(table) do
    statement = """
    DELETE FROM "hologram_data"."#{table}"
    WHERE "id" NOT IN (SELECT "id" FROM "hologram_data"."#{table}" LIMIT 1)
    """

    {:ok, _result} = Connection.query(statement)
  end

  defp drop_index(index \\ @index) do
    {:ok, _result} = Connection.query(~s{DROP INDEX "hologram_data"."#{index}"})
  end

  # An optional to-one with a row of the target made for each source row.
  defp extract(source, name, target, pairs) do
    %{
      op: :add_relationship,
      entity_type: source,
      name: name,
      type: target,
      opts: [optional: true, backfill: %Value{term: {:create, pairs}}],
      line: 5
    }
  end

  defp grant_count do
    statement = ~s{SELECT COUNT(*) FROM "hologram_data"."hologram_role_grant"}

    {:ok, %{rows: [[count]]}} = Connection.query(statement)

    count
  end

  # Every index of the table but the primary key's, valid or not, so a leftover copy shows.
  defp index_names(table) do
    statement = """
    SELECT ic."relname"
    FROM pg_catalog.pg_index i
    JOIN pg_catalog.pg_class ic ON ic.oid = i."indexrelid"
    JOIN pg_catalog.pg_class c ON c.oid = i."indrelid"
    WHERE c."relname" = $1 AND NOT i."indisprimary"
    ORDER BY ic."relname"
    """

    {:ok, %{rows: rows}} = Connection.query(statement, [table])

    Enum.map(rows, fn [index] -> index end)
  end

  defp index_definition(index) do
    statement = """
    SELECT "indexdef" FROM pg_catalog.pg_indexes
    WHERE "schemaname" = 'hologram_data' AND "indexname" = $1
    """

    {:ok, %{rows: [[indexdef]]}} = Connection.query(statement, [index])

    indexdef
  end

  # Tells the index a refusal left alone from one dropped and built again under its name.
  defp index_oid(index \\ @index) do
    {:ok, %{rows: [[oid]]}} =
      Connection.query(~s{SELECT '"hologram_data"."#{index}"'::regclass::oid})

    oid
  end

  # :absent, false (a build died partway) or true (the index serves queries).
  defp index_validity(index \\ @index) do
    statement = """
    SELECT i."indisvalid"
    FROM pg_catalog.pg_index i
    JOIN pg_catalog.pg_class ic ON ic.oid = i."indexrelid"
    JOIN pg_catalog.pg_class c ON c.oid = i."indrelid"
    JOIN pg_catalog.pg_namespace n ON n.oid = c."relnamespace"
    WHERE n."nspname" = 'hologram_data' AND ic."relname" = $1
    """

    case Connection.query(statement, [index]) do
      {:ok, %{rows: [[valid?]]}} -> valid?
      {:ok, %{rows: []}} -> :absent
    end
  end

  # A global grant - both resource columns nil - so two of them collide only because the
  # index compares nulls as values.
  defp insert_global_grant(user_id) do
    {:ok, _result} = Connection.query(@global_grant_statement, [Ecto.UUID.dump!(user_id)])
  end

  # What a node that is still running does while the index is missing: nothing stops it from
  # writing a grant that repeats the key.
  defp insert_repeated_grants(user_id) do
    insert_user(user_id)

    # Two global grants of the same role to the same user: identical on every indexed
    # column, nils included, which the index refuses only because it compares nulls as
    # values. Written through SQL - the grant API refuses the second one.
    insert_global_grant(user_id)
    insert_global_grant(user_id)
  end

  defp insert_nick(nick) do
    user_id = Ecto.UUID.generate()
    insert_user(user_id)

    {:ok, _result} =
      Connection.query(
        ~s{UPDATE "hologram_data"."my_app_user" SET "nick" = $1 WHERE "id" = $2},
        [nick, Ecto.UUID.dump!(user_id)]
      )
  end

  defp insert_user(user_id) do
    statement = """
    INSERT INTO "hologram_data"."my_app_user" ("id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
    VALUES ($1, now(), now(), 0, now(), 0, now(), '{}')
    """

    {:ok, _result} = Connection.query(statement, [Ecto.UUID.dump!(user_id)])
  end

  defp insert_kind_and_code(kind, code) do
    statement = """
    INSERT INTO "hologram_data"."my_app_task" ("id", "kind", "code", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
    VALUES (gen_random_uuid(), $1, $2, now(), now(), 0, now(), 0, now(), '{}')
    """

    {:ok, _result} = Connection.query(statement, [kind, code])
  end

  defp insert_slug_kind_code(slug, kind, code) do
    statement = """
    INSERT INTO "hologram_data"."my_app_task" ("id", "slug", "kind", "code", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
    VALUES (gen_random_uuid(), $1, $2, $3, now(), now(), 0, now(), 0, now(), '{}')
    """

    {:ok, _result} = Connection.query(statement, [slug, kind, code])
  end

  defp insert_task(slug) do
    {:ok, _result} = Connection.query(@task_statement, [slug])
  end

  defp labels_of_amounts(version) do
    migration(version, [
      %{op: :create_entity_type, entity_type: MyApp.Label, line: 3},
      %{
        op: :add_attribute,
        entity_type: MyApp.Label,
        name: :name,
        type: :string,
        opts: [optional: true],
        line: 4
      },
      extract(MyApp.Task, :label, MyApp.Label, name: {:name, [:amount]})
    ])
  end

  defp migration(version, ops) do
    %{version: version, path: "app/migrations/#{version}.ex", ops: ops}
  end

  defp set_amount(slug) do
    {:ok, _result} =
      Connection.query(
        ~s{UPDATE "hologram_data"."my_app_task" SET "amount" = 'held' WHERE "slug" = $1},
        [slug]
      )
  end

  # Marks the index invalid and stops or restarts writes going through it - a superuser's
  # catalog write, which the test user is. The flag is re-read by every later statement.
  defp set_index_ready(index, ready?) do
    {:ok, _result} =
      Connection.query(
        """
        UPDATE pg_catalog.pg_index SET "indisvalid" = false, "indisready" = $1
        WHERE "indexrelid" = '"hologram_data"."#{index}"'::regclass
        """,
        [ready?]
      )
  end

  # What a concurrent drop killed after it marked the index dead leaves: writes skip the index
  # from then on, and so does a table rewrite, unless it converts a column the index covers.
  defp set_index_dead(index) do
    {:ok, _result} =
      Connection.query("""
      UPDATE pg_catalog.pg_index SET "indisvalid" = false, "indisready" = false, "indislive" = false
      WHERE "indexrelid" = '"hologram_data"."#{index}"'::regclass
      """)
  end

  # A task for each user, holding its nick.
  defp tasks_of_users(version) do
    migration(version, [extract(MyApp.User, :task, MyApp.Task, slug: {:name, [:nick]})])
  end

  setup %{scratch: scratch} do
    create =
      migration("20260813091522000", [
        %{op: :create_entity_type, entity_type: MyApp.User, line: 3},
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
        %{op: :add_role, entity_type: MyApp.Task, name: :editor, opts: [], line: 5},
        %{op: :set_user_entity_type, entity_type: MyApp.User, line: 6}
      ])

    model = Model.fold(Model.empty(), create.ops)

    route(scratch, fn ->
      :ok = run([create], model, @context)
    end)

    [chain: [create], mapping: Mapper.derive_from_model!(model), model: model]
  end

  describe "repair_indexes/1" do
    test "builds an index the deploy never got to", %{mapping: mapping, scratch: scratch} do
      route(scratch, fn ->
        # What a node killed before its build began leaves: the file is recorded applied,
        # and the index the model derives is simply not there.
        drop_index()

        assert index_validity() == :absent

        assert repair_indexes(mapping) == :ok

        assert index_validity() == true
      end)
    end

    test "rebuilds an index a failed build left invalid", %{mapping: mapping, scratch: scratch} do
      user_id = "00000000-0000-0000-0000-0000000000a1"

      route(scratch, fn ->
        derived_names = index_names("hologram_role_grant")

        drop_index()
        insert_repeated_grants(user_id)

        assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
                 build_index_concurrently()

        # The state a node killed mid-build leaves behind, reached by a build that really
        # failed: the index holds the name and serves no query.
        assert index_validity() == false

        delete_all_rows_but_one("hologram_role_grant")

        assert grant_count() == 1

        assert repair_indexes(mapping) == :ok

        assert index_validity() == true

        # Dropped and built again under its own name, so no copy is left beside it - a REINDEX
        # CONCURRENTLY builds one, which stays behind when it fails.
        assert index_names("hologram_role_grant") == derived_names
      end)
    end

    # The repair's own drop, killed after it marked the index dead: the next boot drops it
    # again and builds it.
    test "rebuilds an index a killed drop left dead", %{mapping: mapping, scratch: scratch} do
      route(scratch, fn ->
        set_index_dead(@index)

        assert repair_indexes(mapping) == :ok

        assert index_validity() == true
      end)
    end

    test "refuses to build a missing unique index while rows repeat its key", %{
      mapping: mapping,
      scratch: scratch
    } do
      route(scratch, fn ->
        drop_index()
        insert_repeated_grants("00000000-0000-0000-0000-0000000000a1")

        names = index_names("hologram_role_grant")

        assert_error RuntimeError, @duplicate_grant_msg, fn -> repair_indexes(mapping) end

        # Refused before the build, so no failed build is left holding the name.
        assert index_validity() == :absent
        assert index_names("hologram_role_grant") == names

        # Every boot until the rows are fixed refuses the same way, and adds nothing.
        assert_error RuntimeError, @duplicate_grant_msg, fn -> repair_indexes(mapping) end

        assert index_names("hologram_role_grant") == names
      end)
    end

    test "refuses to rebuild an invalid unique index while rows repeat its key", %{
      mapping: mapping,
      scratch: scratch
    } do
      route(scratch, fn ->
        derived_names = index_names("hologram_role_grant")

        drop_index()
        insert_repeated_grants("00000000-0000-0000-0000-0000000000a1")

        assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
                 build_index_concurrently()

        oid = index_oid()

        assert_error RuntimeError, @duplicate_grant_msg, fn -> repair_indexes(mapping) end

        # Left as it was found - the same index, not one dropped and failed again under its
        # name - still invalid, and no copy beside it.
        assert index_oid() == oid
        assert index_validity() == false
        assert index_names("hologram_role_grant") == derived_names

        assert_error RuntimeError, @duplicate_grant_msg, fn -> repair_indexes(mapping) end

        assert index_oid() == oid
        assert index_names("hologram_role_grant") == derived_names
      end)
    end

    # A running node writes the repeated key after the repair counted and before its build
    # finished. The build waits for every transaction that could see the table to end, so a
    # write left open across the count lands exactly there.
    test "refuses when a key repeats while the build runs", %{
      mapping: mapping,
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      user_id = "00000000-0000-0000-0000-0000000000a1"
      test_pid = self()

      route(scratch, fn ->
        drop_index()
        insert_user(user_id)
        insert_global_grant(user_id)
      end)

      {:ok, writer_connection} = Postgrex.start_link(scratch_opts)

      writer =
        Task.async(fn ->
          Postgrex.transaction(writer_connection, fn connection ->
            Postgrex.query!(connection, @global_grant_statement, [Ecto.UUID.dump!(user_id)])
            send(test_pid, :written)

            receive do
              :commit -> :ok
            end
          end)
        end)

      assert_receive :written, 5_000

      repair =
        Task.async(fn ->
          route(scratch, fn ->
            assert_error RuntimeError, @duplicate_grant_msg, fn -> repair_indexes(mapping) end
          end)
        end)

      wait_for_blocked_sessions(scratch_opts, 1)

      send(writer.pid, :commit)
      assert {:ok, :ok} = Task.await(writer)

      Task.await(repair)

      # The failed build holds the name, which the next boot's repair counts before it touches.
      route(scratch, fn ->
        assert index_validity() == false
      end)
    end

    test "leaves an invalid index the model does not derive alone", %{
      mapping: mapping,
      scratch: scratch
    } do
      extra_index = "hologram_role_grant_extra_$uidx"

      route(scratch, fn ->
        # Two grants of one role to two users, which the derived index allows.
        for user_id <- [
              "00000000-0000-0000-0000-0000000000a1",
              "00000000-0000-0000-0000-0000000000a2"
            ] do
          insert_user(user_id)
          insert_global_grant(user_id)
        end

        extra_op = %{@index_op | index: extra_index, columns: ["role"]}

        assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
                 build_index_concurrently(extra_op)

        assert repair_indexes(mapping) == :ok

        assert index_validity(extra_index) == false
        assert index_validity() == true
      end)
    end

    # The repair builds the model's definition, so rebuilding a hand-made index that only
    # shares the name would replace it with another one. The drift check names it instead.
    test "leaves an invalid index under a derived name with another definition alone", %{
      mapping: mapping,
      scratch: scratch
    } do
      route(scratch, fn ->
        drop_index()

        for user_id <- [
              "00000000-0000-0000-0000-0000000000a1",
              "00000000-0000-0000-0000-0000000000a2"
            ] do
          insert_user(user_id)
          insert_global_grant(user_id)
        end

        assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
                 build_index_concurrently(%{@index_op | columns: ["role"]})

        oid = index_oid()

        assert repair_indexes(mapping) == :ok

        assert index_oid() == oid
        assert index_validity() == false
      end)
    end
  end

  describe "repair_indexes/1 of a key with a condition" do
    setup %{chain: chain, model: model, scratch: scratch} do
      keyed =
        migration("20260813142237000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :code,
            type: :string,
            opts: [optional: true],
            line: 3
          },
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :kind,
            type: :string,
            opts: [optional: true],
            line: 4
          },
          %{
            op: :add_unique,
            entity_type: MyApp.Task,
            fields: [:kind, :code],
            opts: [when: [code: {:!=, nil}]],
            line: 5
          }
        ])

      keyed_model = Model.fold(model, keyed.ops)

      route(scratch, fn ->
        :ok = run(Enum.concat(chain, [keyed]), keyed_model, @context)
      end)

      [mapping: Mapper.derive_from_model!(keyed_model)]
    end

    test "builds the index with its condition when the deploy never got to it", %{
      mapping: mapping,
      scratch: scratch
    } do
      route(scratch, fn ->
        drop_index(@key_index)

        # Outside the condition, so they repeat nothing.
        insert_kind_and_code("a", nil)
        insert_kind_and_code("a", nil)

        assert repair_indexes(mapping) == :ok

        assert index_validity(@key_index) == true
        assert index_definition(@key_index) =~ "NULLS NOT DISTINCT WHERE (code IS NOT NULL)"
      end)
    end

    test "rebuilds the index a build failed on a repeat inside the condition left invalid", %{
      mapping: mapping,
      scratch: scratch
    } do
      route(scratch, fn ->
        drop_index(@key_index)

        insert_kind_and_code("a", "x")
        insert_kind_and_code("a", "x")
        insert_kind_and_code("a", nil)
        insert_kind_and_code("a", nil)

        assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
                 build_index_concurrently(@key_index_op)

        assert index_validity(@key_index) == false

        # One repeat: the rows outside the condition aren't counted.
        assert_error RuntimeError, @duplicate_key_msg, fn -> repair_indexes(mapping) end

        {:ok, _result} =
          Connection.query("""
          DELETE FROM "hologram_data"."my_app_task"
          WHERE "id" = (SELECT "id" FROM "hologram_data"."my_app_task" WHERE "code" = 'x' LIMIT 1)
          """)

        assert repair_indexes(mapping) == :ok

        assert index_validity(@key_index) == true
        assert index_definition(@key_index) =~ "WHERE (code IS NOT NULL)"
      end)
    end
  end

  describe "run/3 with a tail build" do
    # A file's tail builds after the file commits, and meets an invalid index under the name
    # only when one stood there before the file applied - the index of a crashed deploy is the
    # repair's, since the file is no longer pending.
    test "drops an invalid index holding the name before building", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      add_slug =
        migration("20260813091523000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            type: :string,
            opts: [optional: true, unique: true],
            line: 3
          }
        ])

      slug_index = "my_app_task_slug_$uidx"

      route(scratch, fn ->
        {:ok, _result} =
          Connection.query(
            ~s{CREATE INDEX "#{slug_index}" ON "hologram_data"."my_app_task" ("created_at")}
          )

        {:ok, _result} =
          Connection.query("""
          UPDATE pg_catalog.pg_index SET "indisvalid" = false
          WHERE "indexrelid" = '"hologram_data"."#{slug_index}"'::regclass
          """)

        assert index_validity(slug_index) == false

        assert run(Enum.concat(chain, [add_slug]), Model.fold(model, add_slug.ops), @context) ==
                 :ok

        assert index_validity(slug_index) == true
      end)
    end

    # An invalid index enforces its key only partly, if at all, so a file replacing it drops it as
    # before rather than keeping it under its retired name, where it would check the file's later
    # writes against rows it never validated. Seen while the new index builds, held in its first
    # wait by a session queued for the table behind the file's transaction.
    test "drops an invalid index a file replaces rather than retiring it", %{
      chain: chain,
      model: model,
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      keyed =
        migration("20260813091523000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :code,
            type: :string,
            opts: [optional: true],
            line: 3
          },
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :kind,
            type: :string,
            opts: [optional: true],
            line: 4
          },
          %{op: :add_unique, entity_type: MyApp.Task, fields: [:kind, :code], opts: [], line: 5}
        ])

      reordered =
        migration("20260813091524000", [
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :code], line: 3},
          %{op: :add_unique, entity_type: MyApp.Task, fields: [:code, :kind], opts: [], line: 4}
        ])

      keyed_chain = Enum.concat(chain, [keyed])
      keyed_model = Model.fold(model, keyed.ops)
      full_chain = Enum.concat(keyed_chain, [reordered])
      full_model = Model.fold(keyed_model, reordered.ops)

      route(scratch, fn ->
        :ok = run(keyed_chain, keyed_model, @context)
        insert_kind_and_code("a", "1")
        set_index_ready("my_app_task_kind_code_$uidx", false)
      end)

      lock_statement = ~s(LOCK TABLE "hologram_data"."my_app_task" IN ROW EXCLUSIVE MODE)

      writer = hold_in_transaction(scratch_opts, lock_statement)
      assert_receive {:holding, writer_pid} when writer_pid == writer.pid, 5_000

      boot =
        Task.async(fn ->
          {:ok, session} = Postgrex.start_link(scratch_opts)

          route(session, fn -> run(full_chain, full_model, @context) end)
        end)

      wait_for_blocked_sessions(scratch_opts, 1)

      locker = hold_in_transaction(scratch_opts, lock_statement)
      wait_for_blocked_sessions(scratch_opts, 2)

      send(writer.pid, :release)
      assert {:ok, :ok} = Task.await(writer)
      assert_receive {:holding, locker_pid} when locker_pid == locker.pid, 5_000

      route(scratch, fn ->
        wait_until(fn -> index_validity("my_app_task_code_kind_$uidx") == false end)

        assert index_names("my_app_task") == ["my_app_task_code_kind_$uidx"]
      end)

      send(locker.pid, :release)
      assert {:ok, :ok} = Task.await(locker)
      assert Task.await(boot, 30_000) == :ok

      route(scratch, fn ->
        assert index_names("my_app_task") == ["my_app_task_code_kind_$uidx"]
        assert index_validity("my_app_task_code_kind_$uidx") == true
      end)
    end

    # The file's check counts the rows before it commits, and nothing enforces the key until
    # its tail's build finishes, so a running node can write a repeat in between. A write left
    # open across the check lands exactly there: the build waits for it to end.
    test "refuses when a key repeats between the file's check and its build", %{
      chain: chain,
      model: model,
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      add_slug =
        migration("20260813091523000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            type: :string,
            opts: [optional: true],
            line: 3
          }
        ])

      make_unique =
        migration("20260813091524000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [unique: true],
            line: 3
          }
        ])

      slug_chain = Enum.concat(chain, [add_slug])
      slug_model = Model.fold(model, add_slug.ops)
      test_pid = self()

      route(scratch, fn ->
        :ok = run(slug_chain, slug_model, @context)
        insert_task("taken")
      end)

      {:ok, writer_connection} = Postgrex.start_link(scratch_opts)

      writer =
        Task.async(fn ->
          Postgrex.transaction(writer_connection, fn connection ->
            Postgrex.query!(connection, @task_statement, ["taken"])
            send(test_pid, :written)

            receive do
              :commit -> :ok
            end
          end)
        end)

      assert_receive :written, 5_000

      boot =
        Task.async(fn ->
          route(scratch, fn ->
            assert_error RuntimeError, @duplicate_slug_msg, fn ->
              run(
                Enum.concat(slug_chain, [make_unique]),
                Model.fold(slug_model, make_unique.ops),
                @context
              )
            end
          end)
        end)

      wait_for_blocked_sessions(scratch_opts, 1)

      send(writer.pid, :commit)
      assert {:ok, :ok} = Task.await(writer)

      Task.await(boot)

      # The file committed before its build, which failed holding the name for the next
      # boot's repair to count.
      route(scratch, fn ->
        assert make_unique.version in applied_versions()
        assert index_validity("my_app_task_slug_$uidx") == false
      end)
    end
  end

  # A file replacing a key keeps the old index under its retired name until the new one is
  # built, and its tail drops it last. A node stopping before the end of the tail leaves one of
  # three states: the new index absent or invalid beside the retired one, the retired one invalid
  # from a drop killed partway, or both valid. Each is staged by hand after the files applied.
  describe "run/3 after a replacement a stopped node left" do
    @code_index "my_app_task_code_$uidx"

    @duplicate_slug_kind_msg ~s{found 1 duplicate key in "my_app_task" over ("slug", "kind") - a unique index cannot be built while rows repeat a key - update the rows or drop the unique declaration}

    # Every task without a kind given "plain": over the rows staged below, it repeats the key
    # without its condition, which counts a nil slug as a value, and not the key with it.
    @fill_kind %{
      version: "20260813091526000",
      path: "app/migrations/20260813091526000.ex",
      ops: [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :kind,
          changes: [optional: false, backfill: "plain"],
          line: 3
        }
      ]
    }

    # The key losing its condition again, under the same name.
    @tightened %{
      version: "20260813091526000",
      path: "app/migrations/20260813091526000.ex",
      ops: [
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3},
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:slug, :kind], opts: [], line: 4}
      ]
    }

    setup %{chain: chain, model: model, scratch: scratch} do
      keyed =
        migration("20260813091523000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            type: :string,
            opts: [optional: true],
            line: 3
          },
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :kind,
            type: :string,
            opts: [optional: true],
            line: 4
          },
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :code,
            type: :string,
            opts: [optional: true, unique: true],
            line: 5
          },
          %{op: :add_unique, entity_type: MyApp.Task, fields: [:slug, :kind], opts: [], line: 6}
        ])

      # The key gaining a condition, so its new index takes the old one's name.
      loosened =
        migration("20260813091524000", [
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3},
          %{
            op: :add_unique,
            entity_type: MyApp.Task,
            fields: [:slug, :kind],
            opts: [when: [slug: {:!=, nil}]],
            line: 4
          }
        ])

      keyed_model = Model.fold(model, keyed.ops)
      key_chain = Enum.concat(chain, [keyed, loosened])
      key_model = Model.fold(keyed_model, loosened.ops)

      route(scratch, fn ->
        :ok = run(key_chain, key_model, @context)
      end)

      [chain: key_chain, keyed_model: keyed_model, model: key_model]
    end

    test "builds the replacing index the node never got to and drops the retired one", %{
      chain: chain,
      keyed_model: keyed_model,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        drop_index(@slug_kind_index)
        create_retired_index(keyed_model)

        assert run(chain, model, @context) == :ok

        assert index_names("my_app_task") == [@code_index, @slug_kind_index]
        assert index_validity(@slug_kind_index) == true
        assert index_definition(@slug_kind_index) =~ "WHERE (slug IS NOT NULL)"
      end)
    end

    test "rebuilds the replacing index a build left invalid and drops the retired one", %{
      chain: chain,
      keyed_model: keyed_model,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        set_index_ready(@slug_kind_index, false)
        create_retired_index(keyed_model)

        assert run(chain, model, @context) == :ok

        assert index_names("my_app_task") == [@code_index, @slug_kind_index]
        assert index_validity(@slug_kind_index) == true
      end)
    end

    # The leftover goes by its own replacement, whatever else on the table waits for the repair.
    test "drops a retired index whose replacement is built before the pending files while " <>
           "another unique index on its table is invalid",
         %{chain: chain, keyed_model: keyed_model, model: model, scratch: scratch} do
      route(scratch, fn ->
        insert_slug_kind_code(nil, nil, "a")
        insert_slug_kind_code(nil, "plain", "b")
        create_retired_index(keyed_model)
        set_index_ready(@code_index, false)

        assert run(Enum.concat(chain, [@fill_kind]), Model.fold(model, @fill_kind.ops), @context) ==
                 :ok

        assert index_names("my_app_task") == [@code_index, @slug_kind_index]
        assert index_validity(@code_index) == true
        assert count_rows(~s{"my_app_task" WHERE "kind" = 'plain'}) == 2
      end)
    end

    # The repair refuses to build the new index over rows repeating its key, and the retired
    # index goes on refusing repeats under the old rules rather than leaving the key unenforced.
    test "refuses while rows repeat the replacing index's key, keeping the retired one", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      tightened_chain = Enum.concat(chain, [@tightened])
      tightened_model = Model.fold(model, @tightened.ops)

      route(scratch, fn ->
        :ok = run(tightened_chain, tightened_model, @context)

        drop_index(@slug_kind_index)
        create_retired_index(model)
        insert_slug_kind_code(nil, "plain", "a")
        insert_slug_kind_code(nil, "plain", "b")

        assert_error RuntimeError, @duplicate_slug_kind_msg, fn ->
          run(tightened_chain, tightened_model, @context)
        end

        assert index_validity(@slug_kind_index) == :absent
        assert index_validity(@retired_index) == true
      end)
    end

    # Kept, the leftover would refuse the fill under the key's old rules on every boot, since the
    # repair that builds the replacement runs after the files.
    test "rebuilds a replacement a build left invalid and drops the retired index before the " <>
           "pending files",
         %{chain: chain, keyed_model: keyed_model, model: model, scratch: scratch} do
      route(scratch, fn ->
        insert_slug_kind_code(nil, nil, "a")
        insert_slug_kind_code(nil, "plain", "b")
        set_index_ready(@slug_kind_index, false)
        create_retired_index(keyed_model)

        assert run(Enum.concat(chain, [@fill_kind]), Model.fold(model, @fill_kind.ops), @context) ==
                 :ok

        assert index_names("my_app_task") == [@code_index, @slug_kind_index]
        assert index_validity(@slug_kind_index) == true
        assert count_rows(~s{"my_app_task" WHERE "kind" = 'plain'}) == 2
      end)
    end

    # Rows repeating the replacement's key: the rebuild before the files is skipped, leaving both
    # indexes as they were, so the pending files meet the retired index and the repair after them
    # refuses.
    test "keeps a retired index and its replacement a build left invalid over repeats of the " <>
           "new key through the pending files",
         %{chain: chain, model: model, scratch: scratch} do
      tightened_chain = Enum.concat(chain, [@tightened])
      tightened_model = Model.fold(model, @tightened.ops)

      add_note =
        migration("20260813091527000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :note,
            type: :string,
            opts: [optional: true],
            line: 3
          }
        ])

      route(scratch, fn ->
        :ok = run(tightened_chain, tightened_model, @context)

        set_index_ready(@slug_kind_index, false)
        create_retired_index(model)
        insert_slug_kind_code(nil, "plain", "a")
        insert_slug_kind_code(nil, "plain", "b")
        replacement_oid = index_oid(@slug_kind_index)

        assert_error RuntimeError, @duplicate_slug_kind_msg, fn ->
          run(
            Enum.concat(tightened_chain, [add_note]),
            Model.fold(tightened_model, add_note.ops),
            @context
          )
        end

        assert add_note.version in applied_versions()
        assert index_validity(@retired_index) == true
        assert index_validity(@slug_kind_index) == false
        assert index_oid(@slug_kind_index) == replacement_oid
      end)
    end

    # The pending file deletes the key, so the retired index the boot kept beside the replacement
    # it couldn't build goes with the key's index, before the file's fill: kept, it would refuse
    # the fill under rules nothing declares any more, on every boot.
    test "drops a retired index kept through the pending files with the index of the key a " <>
           "pending file deletes",
         %{chain: chain, model: model, scratch: scratch} do
      tightened_chain = Enum.concat(chain, [@tightened])
      tightened_model = Model.fold(model, @tightened.ops)

      unkeyed =
        migration("20260813091527000", [
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3},
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :kind,
            changes: [optional: false, backfill: "plain"],
            line: 4
          }
        ])

      route(scratch, fn ->
        :ok = run(tightened_chain, tightened_model, @context)

        set_index_ready(@slug_kind_index, false)
        create_retired_index(model)
        insert_slug_kind_code(nil, "plain", "a")
        insert_slug_kind_code(nil, "plain", "b")
        insert_slug_kind_code("s", nil, "c")
        insert_slug_kind_code("s", "plain", "d")

        assert run(
                 Enum.concat(tightened_chain, [unkeyed]),
                 Model.fold(tightened_model, unkeyed.ops),
                 @context
               ) == :ok

        assert index_names("my_app_task") == [@code_index]
        assert count_rows(~s{"my_app_task" WHERE "kind" = 'plain'}) == 4
      end)
    end

    # The earlier file's copy writes every row, through the replacement, which takes writes over
    # the repeats of its key, so the boot drops it ahead of the copy, since the later file drops
    # it anyway. The retired index stays through the copy, which writes none of its key, so the old
    # rules stay enforced until the later file deletes the key - committed on its own, the earlier
    # file would leave them unenforced were the later file refused.
    test "drops a replacement taking writes ahead of an earlier file's write, and keeps the " <>
           "retired index until a later pending file deletes the key",
         %{chain: chain, model: model, scratch: scratch} do
      tightened_chain = Enum.concat(chain, [@tightened])
      tightened_model = Model.fold(model, @tightened.ops)

      copied =
        migration("20260813091527000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :note,
            type: :string,
            opts: [optional: true, backfill: %Value{term: {:name, [:code]}}],
            line: 3
          }
        ])

      unkeyed =
        migration("20260813091528000", [
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3},
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :kind,
            changes: [optional: false, backfill: "plain"],
            line: 4
          }
        ])

      pending = [copied, unkeyed]
      post_model = Enum.reduce(pending, tightened_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        :ok = run(tightened_chain, tightened_model, @context)

        set_index_ready(@slug_kind_index, false)
        create_retired_index(model)
        insert_slug_kind_code(nil, "plain", "a")
        insert_slug_kind_code(nil, "plain", "b")
        insert_slug_kind_code("s", nil, "c")
        insert_slug_kind_code("s", "plain", "d")
        set_index_ready(@slug_kind_index, true)

        level = Logger.level()
        Logger.configure(level: :info)

        log =
          try do
            ExUnit.CaptureLog.capture_log([level: :info], fn ->
              assert run(Enum.concat(tightened_chain, pending), post_model, @context) == :ok
            end)
          after
            Logger.configure(level: level)
          end

        assert log =~ ~s(Hologram: dropping unbuilt unique index "#{@slug_kind_index}")
        refute log =~ "ahead of a change it would check"

        assert log =~
                 ~s(Hologram: dropping retired unique index "#{@retired_index}" on table "my_app_task" - a migration op drops the key it kept enforced)

        assert index_names("my_app_task") == [@code_index]
        assert count_rows(~s{"my_app_task" WHERE "kind" = 'plain'}) == 4
      end)
    end

    # The earlier file's fill makes rows repeat a key of the retired index, which the boot kept
    # beside the replacement it couldn't build, so the boot drops it ahead of the fill, since the
    # later file deletes its key anyway: kept, it would refuse the fill on every boot.
    test "drops a retired index kept through the pending files ahead of a write when a later " <>
           "pending file deletes its key",
         %{chain: chain, model: model, scratch: scratch} do
      tightened_chain = Enum.concat(chain, [@tightened])
      tightened_model = Model.fold(model, @tightened.ops)

      filled =
        migration("20260813091527000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :kind,
            changes: [optional: false, backfill: "plain"],
            line: 3
          }
        ])

      unkeyed =
        migration("20260813091528000", [
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3}
        ])

      pending = [filled, unkeyed]
      post_model = Enum.reduce(pending, tightened_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        :ok = run(tightened_chain, tightened_model, @context)

        set_index_ready(@slug_kind_index, false)
        create_retired_index(model)
        insert_slug_kind_code(nil, "plain", "a")
        insert_slug_kind_code(nil, "plain", "b")
        insert_slug_kind_code("s", nil, "c")
        insert_slug_kind_code("s", "plain", "d")

        level = Logger.level()
        Logger.configure(level: :info)

        log =
          try do
            ExUnit.CaptureLog.capture_log([level: :info], fn ->
              assert run(Enum.concat(tightened_chain, pending), post_model, @context) == :ok
            end)
          after
            Logger.configure(level: level)
          end

        assert log =~
                 ~s(Hologram: dropping retired unique index "#{@retired_index}" on table "my_app_task" ahead of a change it would check - a later migration op drops its key)

        assert index_names("my_app_task") == [@code_index]
        assert count_rows(~s{"my_app_task" WHERE "kind" = 'plain'}) == 4
      end)
    end

    # Rebuilding an enum type to use a value the file adds rewrites the table and keeps every label,
    # so it makes no key of the retired index repeat, though the index covers the enum's column. The
    # old rules stay enforced until the later file deletes the key, as with a write that leaves the
    # key alone.
    test "keeps a retired index kept through the pending files over an enum column whose type a " <>
           "file rebuilds, until a later pending file deletes the key",
         %{chain: chain, model: model, scratch: scratch} do
      staged =
        migration("20260813091526000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :stage,
            type: :enum,
            opts: [values: [:early], optional: true],
            line: 3
          },
          %{op: :add_unique, entity_type: MyApp.Task, fields: [:slug, :stage], opts: [], line: 4}
        ])

      copied =
        migration("20260813091527000", [
          %{
            op: :add_enum_value,
            entity_type: MyApp.Task,
            attribute: :stage,
            value: :late,
            opts: [],
            line: 3
          },
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :copy,
            type: :enum,
            opts: [
              values: [:early, :late],
              optional: true,
              backfill: %Value{term: {:coalesce, [{:name, [:stage]}, {:value, :late}]}}
            ],
            line: 4
          }
        ])

      unkeyed =
        migration("20260813091528000", [
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :stage], line: 3}
        ])

      staged_chain = Enum.concat(chain, [staged])
      staged_model = Model.fold(model, staged.ops)
      pending = [copied, unkeyed]
      post_model = Enum.reduce(pending, staged_model, &Model.fold(&2, &1.ops))
      replacement = "my_app_task_slug_stage_$uidx"
      retired = "my_app_task_slug_stage_$old_uidx"

      route(scratch, fn ->
        :ok = run(staged_chain, staged_model, @context)

        # The replacement couldn't be built over the two rows without a slug, which the old rules
        # leave out.
        set_index_ready(replacement, false)

        {:ok, _result} =
          Connection.query(
            ~s|CREATE UNIQUE INDEX "#{retired}" ON "hologram_data"."my_app_task" | <>
              ~s|("slug", "stage") NULLS NOT DISTINCT WHERE "slug" IS NOT NULL|
          )

        insert_slug_kind_code(nil, "x", "a")
        insert_slug_kind_code(nil, "y", "b")

        level = Logger.level()
        Logger.configure(level: :info)

        log =
          try do
            ExUnit.CaptureLog.capture_log([level: :info], fn ->
              assert run(Enum.concat(staged_chain, pending), post_model, @context) == :ok
            end)
          after
            Logger.configure(level: level)
          end

        refute log =~ "ahead of a change it would check"

        assert log =~
                 ~s(Hologram: dropping retired unique index "#{retired}" on table "my_app_task" - a migration op drops the key it kept enforced)

        assert index_validity(retired) == :absent
        assert count_rows(~s{"my_app_task" WHERE "copy" = 'late'}) == 2
      end)
    end

    # The same as with a fill when the later file replaces the key once more rather than deleting
    # it: its retirement ends the retired index, under the same name, and the fill passes the new
    # rules.
    test "drops a retired index kept through the pending files ahead of a write when a later " <>
           "pending file replaces its key",
         %{chain: chain, model: model, scratch: scratch} do
      tightened_chain = Enum.concat(chain, [@tightened])
      tightened_model = Model.fold(model, @tightened.ops)

      filled =
        migration("20260813091527000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [optional: false, backfill: "s"],
            line: 3
          }
        ])

      rekeyed =
        migration("20260813091528000", [
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3},
          %{
            op: :add_unique,
            entity_type: MyApp.Task,
            fields: [:slug, :kind],
            opts: [when: [kind: {:!=, nil}]],
            line: 4
          }
        ])

      pending = [filled, rekeyed]
      post_model = Enum.reduce(pending, tightened_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        :ok = run(tightened_chain, tightened_model, @context)

        set_index_ready(@slug_kind_index, false)
        create_retired_index(model)
        insert_slug_kind_code(nil, nil, "a")
        insert_slug_kind_code(nil, nil, "b")

        level = Logger.level()
        Logger.configure(level: :info)

        log =
          try do
            ExUnit.CaptureLog.capture_log([level: :info], fn ->
              assert run(Enum.concat(tightened_chain, pending), post_model, @context) == :ok
            end)
          after
            Logger.configure(level: level)
          end

        assert log =~
                 ~s(Hologram: dropping retired unique index "#{@retired_index}" on table "my_app_task" ahead of a change it would check - a later migration op drops its key)

        assert index_names("my_app_task") == [@code_index, @slug_kind_index]
        assert index_validity(@slug_kind_index) == true
        assert count_rows(~s{"my_app_task" WHERE "slug" = 's'}) == 2
      end)
    end

    # The same for a leftover under a numbered retired name - a file whose renames had
    # another retirement take the plain one - which the later file's retirement, under the plain
    # name, ends all the same.
    test "drops a numbered retired index kept through the pending files ahead of a write when a " <>
           "later pending file replaces its key",
         %{chain: chain, model: model, scratch: scratch} do
      numbered = "my_app_task_slug_kind_$old_uidx_2"
      tightened_chain = Enum.concat(chain, [@tightened])
      tightened_model = Model.fold(model, @tightened.ops)

      filled =
        migration("20260813091527000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [optional: false, backfill: "n"],
            line: 3
          }
        ])

      rekeyed =
        migration("20260813091528000", [
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3},
          %{
            op: :add_unique,
            entity_type: MyApp.Task,
            fields: [:slug, :kind],
            opts: [when: [kind: {:!=, nil}]],
            line: 4
          }
        ])

      pending = [filled, rekeyed]
      post_model = Enum.reduce(pending, tightened_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        :ok = run(tightened_chain, tightened_model, @context)

        set_index_ready(@slug_kind_index, false)
        create_retired_index(model, numbered)
        insert_slug_kind_code(nil, nil, "a")
        insert_slug_kind_code(nil, nil, "b")

        assert run(Enum.concat(tightened_chain, pending), post_model, @context) == :ok

        assert index_names("my_app_task") == [@code_index, @slug_kind_index]
        assert index_validity(@slug_kind_index) == true
        assert count_rows(~s{"my_app_task" WHERE "slug" = 'n'}) == 2
      end)
    end

    # No node stopped: the file's own retirement keeps the key enforced until its tail builds the
    # new index, though the file writes the table and a later file deletes the key.
    test "keeps the index a file retires through its write when a later pending file deletes " <>
           "the key",
         %{chain: chain, model: model, scratch: scratch} do
      rekeyed =
        migration("20260813091526000", [
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3},
          %{
            op: :add_unique,
            entity_type: MyApp.Task,
            fields: [:slug, :kind],
            opts: [when: [kind: {:!=, nil}]],
            line: 4
          },
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :note,
            type: :string,
            opts: [optional: true, backfill: "x"],
            line: 5
          }
        ])

      unkeyed =
        migration("20260813091527000", [
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3}
        ])

      pending = [rekeyed, unkeyed]
      post_model = Enum.reduce(pending, model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        insert_slug_kind_code("s", "plain", "a")

        level = Logger.level()
        Logger.configure(level: :info)

        log =
          try do
            ExUnit.CaptureLog.capture_log([level: :info], fn ->
              assert run(Enum.concat(chain, pending), post_model, @context) == :ok
            end)
          after
            Logger.configure(level: level)
          end

        refute log =~ "ahead of a change it would check"
        assert index_names("my_app_task") == [@code_index]
        assert count_rows(~s{"my_app_task" WHERE "note" = 'x'}) == 1
      end)
    end

    test "drops a retired index a killed drop left invalid", %{
      chain: chain,
      keyed_model: keyed_model,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        create_retired_index(keyed_model)
        set_index_dead(@retired_index)

        assert run(chain, model, @context) == :ok

        assert index_names("my_app_task") == [@code_index, @slug_kind_index]
      end)
    end

    # Nothing pending and every model index valid, so only the leftover sends the boot to the
    # locked procedure.
    test "drops a retired index left beside its built replacement with nothing pending", %{
      chain: chain,
      keyed_model: keyed_model,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        create_retired_index(keyed_model)

        assert run(chain, model, @context) == :ok

        assert index_names("my_app_task") == [@code_index, @slug_kind_index]
      end)
    end

    # Kept, the leftover would refuse the fill under the key's old rules.
    test "drops a retired index left beside its built replacement before the pending files", %{
      chain: chain,
      keyed_model: keyed_model,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        insert_slug_kind_code(nil, nil, "a")
        insert_slug_kind_code(nil, "plain", "b")
        create_retired_index(keyed_model)

        assert run(Enum.concat(chain, [@fill_kind]), Model.fold(model, @fill_kind.ops), @context) ==
                 :ok

        assert index_names("my_app_task") == [@code_index, @slug_kind_index]
        assert count_rows(~s{"my_app_task" WHERE "kind" = 'plain'}) == 2
      end)
    end

    # The dev database meets the leftover the same way on a live reload, through the dev apply.
    test "drops a retired index left beside its built replacement before the pending files in dev",
         %{chain: chain, keyed_model: keyed_model, model: model, scratch: scratch} do
      chain = Enum.concat(chain, [@fill_kind])

      route(scratch, fn ->
        {:ok, _result} =
          Connection.query(~s(UPDATE "hologram_system"."database" SET "env" = 'dev'))

        insert_slug_kind_code(nil, nil, "a")
        insert_slug_kind_code(nil, "plain", "b")
        create_retired_index(keyed_model)

        log =
          capture_log(fn ->
            assert Dev.refresh!(chain, Model.fold(model, @fill_kind.ops), %{@context | env: "dev"}) ==
                     :ok
          end)

        refute log =~ "[error]"
        assert index_validity(@retired_index) == :absent
        assert count_rows(~s{"my_app_task" WHERE "kind" = 'plain'}) == 2
      end)
    end

    # The pending file retires the built index under the name the leftover holds.
    test "drops a retired index before a pending file replacing the same key again", %{
      chain: chain,
      keyed_model: keyed_model,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        create_retired_index(keyed_model)

        assert run(Enum.concat(chain, [@tightened]), Model.fold(model, @tightened.ops), @context) ==
                 :ok

        assert index_names("my_app_task") == [@code_index, @slug_kind_index]
        assert index_validity(@slug_kind_index) == true
        refute index_definition(@slug_kind_index) =~ "WHERE"
      end)
    end
  end

  # A later release meeting the index an interrupted deploy left unfinished: its file renames
  # or drops an index that a build never started, or one that a failed build left invalid.
  describe "run/3" do
    @slug_index "my_app_task_slug_$uidx"

    @slug_index_op %{
      op: :create_index,
      table: "my_app_task",
      index: @slug_index,
      columns: ["slug"],
      nulls_distinct: true,
      unique: true
    }

    @invalid_slug_msg ~s{found 1 duplicate key in "my_app_task" over ("slug") - the unique index over it is not built yet, and a type change on the table rebuilds it - update the rows}

    @drop_unique_slug %{
      version: "20260813091525000",
      path: "app/migrations/20260813091525000.ex",
      ops: [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :slug,
          changes: [unique: false],
          line: 3
        }
      ]
    }

    @update_amount_type %{
      version: "20260813091525000",
      path: "app/migrations/20260813091525000.ex",
      ops: [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :amount,
          changes: [type: :integer],
          line: 3
        }
      ]
    }

    @checking_slug_msg ~s{found 1 duplicate key in "my_app_task" over ("slug") - the unique index over it is not built yet, but it already checks the rows this file writes - update the rows}

    @created_slug_msg ~s{the backfill of column "task_id" on table "my_app_user" creates rows in "my_app_task" that would make 1 key repeat over ("slug") - fix the data or the backfill, or drop the unique declaration before the op}

    @swap_unique %{
      version: "20260813091527000",
      path: "app/migrations/20260813091527000.ex",
      ops: [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :slug,
          changes: [unique: false],
          line: 3
        },
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :amount,
          changes: [unique: true],
          line: 4
        }
      ]
    }

    setup %{chain: chain, model: model, scratch: scratch} do
      # A unique column added to a table that predates the file, so its index builds
      # concurrently, after the file commits.
      add_slug =
        migration("20260813091523000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            type: :string,
            opts: [optional: true, unique: true],
            line: 3
          }
        ])

      slug_chain = Enum.concat(chain, [add_slug])
      slug_model = Model.fold(model, add_slug.ops)

      route(scratch, fn ->
        :ok = run(slug_chain, slug_model, @context)
      end)

      [chain: slug_chain, model: slug_model]
    end

    # The repair runs before the drift check, so a boot that finds a model index missing builds it
    # rather than refusing over it.
    test "builds an index dropped by hand rather than refusing", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        drop_index()

        assert run(chain, model, @context) == :ok

        assert index_validity() == true
      end)
    end

    # Nothing pending: the repair after the files meets the index the deploy never built, over
    # rows a running node wrote meanwhile.
    test "refuses while rows repeat a missing index's key, and boots once they no longer do", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        derived_names = index_names("my_app_task")

        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")

        assert_error RuntimeError, @duplicate_slug_msg, fn -> run(chain, model, @context) end
        assert_error RuntimeError, @duplicate_slug_msg, fn -> run(chain, model, @context) end

        delete_all_rows_but_one("my_app_task")

        # The drift check passes too: nothing the failed boots did is left to clean up.
        assert run(chain, model, @context) == :ok

        assert index_validity(@slug_index) == true
        assert index_names("my_app_task") == derived_names
      end)
    end

    test "builds an index a deploy never got to before a pending file renames it", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      rename =
        migration("20260813091524000", [
          %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 3}
        ])

      post_model = Model.fold(model, rename.ops)

      route(scratch, fn ->
        # What a node killed after the file committed and before its build began leaves.
        drop_index(@slug_index)

        assert run(Enum.concat(chain, [rename]), post_model, @context) == :ok

        assert index_validity("my_app_task_handle_$uidx") == true
        assert index_validity(@slug_index) == :absent
      end)
    end

    test "builds an index a deploy never got to before a pending file drops it", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      drop =
        migration("20260813091524000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [unique: false],
            line: 3
          }
        ])

      post_model = Model.fold(model, drop.ops)

      route(scratch, fn ->
        drop_index(@slug_index)

        assert run(Enum.concat(chain, [drop]), post_model, @context) == :ok

        assert index_validity(@slug_index) == :absent
      end)
    end

    # The repair would refuse to rebuild the index while rows repeat its key, and it doesn't
    # need to: the index holds its name, so the pending drop finds it and takes it away.
    test "leaves an index a failed build left invalid to the pending file that drops it", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      drop =
        migration("20260813091524000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [unique: false],
            line: 3
          }
        ])

      post_model = Model.fold(model, drop.ops)

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")

        assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
                 build_index_concurrently(@slug_index_op)

        assert index_validity(@slug_index) == false

        assert run(Enum.concat(chain, [drop]), post_model, @context) == :ok

        assert index_validity(@slug_index) == :absent
      end)
    end

    # A running node wrote the repeated key while the index was missing. The build before the
    # pending files fails on it and leaves the index invalid, which the pending drop takes away.
    test "boots on the first try when a pending file drops a missing index whose key repeats",
         %{chain: chain, model: model, scratch: scratch} do
      drop =
        migration("20260813091524000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [unique: false],
            line: 3
          }
        ])

      post_model = Model.fold(model, drop.ops)

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")

        assert run(Enum.concat(chain, [drop]), post_model, @context) == :ok

        assert index_validity(@slug_index) == :absent
      end)
    end

    # The table's drop takes the index with it whether or not the build ran, so this one guards
    # only that the failed build doesn't stop the boot.
    test "boots on the first try when a pending file deletes the entity of a missing index " <>
           "whose key repeats",
         %{chain: chain, model: model, scratch: scratch} do
      delete =
        migration("20260813091524000", [
          %{op: :delete_entity_type, entity_type: MyApp.Task, line: 3}
        ])

      post_model = Model.fold(model, delete.ops)

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")

        assert run(Enum.concat(chain, [delete]), post_model, @context) == :ok

        assert index_validity(@slug_index) == :absent
      end)
    end

    # The pending file keeps the index under a new name, so the repair after it refuses there.
    test "refuses a missing index whose key repeats after a pending file renames it, and " <>
           "boots once the key no longer repeats",
         %{chain: chain, model: model, scratch: scratch} do
      rename =
        migration("20260813091524000", [
          %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 3}
        ])

      renamed_chain = Enum.concat(chain, [rename])
      post_model = Model.fold(model, rename.ops)
      handle_index = "my_app_task_handle_$uidx"

      expected_msg =
        ~s{found 1 duplicate key in "my_app_task" over ("handle") - a unique index cannot be built while rows repeat a key - update the rows or drop the unique declaration}

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")

        assert_error RuntimeError, expected_msg, fn ->
          run(renamed_chain, post_model, @context)
        end

        # A rename leaves the rows as they are, so the pending file applied, and the failed
        # build it renamed holds the new name.
        assert "20260813091524000" in applied_versions()
        assert index_validity(handle_index) == false

        assert_error RuntimeError, expected_msg, fn ->
          run(renamed_chain, post_model, @context)
        end

        delete_all_rows_but_one("my_app_task")

        assert run(renamed_chain, post_model, @context) == :ok

        assert index_validity(handle_index) == true
      end)
    end

    # The pass before the pending files leaves the index invalid over the repeated key, and a
    # type change on its table rebuilds every index there - this one included, which fails.
    test "refuses a pending type change on the table of a missing index whose key repeats", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      update =
        migration("20260813091525000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :amount,
            changes: [type: :integer],
            line: 3
          }
        ])

      assert_refused_with_invalid_index(scratch, extra_chain, extra_model, update)
    end

    test "refuses a pending enum rebuild on the table of a missing index whose key repeats", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      delete_value =
        migration("20260813091525000", [
          %{
            op: :delete_enum_value,
            entity_type: MyApp.Task,
            attribute: :status,
            value: :done,
            line: 3
          }
        ])

      assert_refused_with_invalid_index(scratch, extra_chain, extra_model, delete_value)
    end

    # A slug every row can convert, so the cast's own row check passes, and the refusal names
    # the repeat the rows already hold rather than one the cast would make.
    test "refuses a pending type change on the column of a missing index whose key repeats", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      update =
        migration("20260813091524000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [type: :integer],
            line: 3
          }
        ])

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("1")
        insert_task("1")

        assert_error RuntimeError, @invalid_slug_msg, fn ->
          run(Enum.concat(chain, [update]), Model.fold(model, update.ops), @context)
        end

        refute "20260813091524000" in applied_versions()
      end)
    end

    # A repeat a running node writes while a concurrent build runs, after the build took its
    # snapshot and before it checked the rows, fails the build in its last phase. The index it
    # leaves is invalid and serves no query, but writes already go through it, and a write
    # that puts a row with the repeated key back into it fails. Staged in the catalog, which
    # leaves the same index behind with one writer instead of two: the index stops taking
    # writes, the repeat is written past it, and it takes writes again.
    test "refuses a pending fill on the table of an invalid index still checking writes", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      fill =
        migration("20260813091525000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :amount,
            changes: [optional: false, default: "none"],
            line: 3
          }
        ])

      assert_refused_with_checking_index(scratch, extra_chain, extra_model, fill)
    end

    test "refuses a pending required attribute on the table of an invalid index still " <>
           "checking writes",
         %{chain: chain, model: model, scratch: scratch} do
      add =
        migration("20260813091524000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :priority,
            type: :integer,
            opts: [default: 5],
            line: 3
          }
        ])

      assert_refused_with_checking_index(scratch, chain, model, add)
    end

    # The build before the pending files fails over the repeat while building, which leaves
    # an index that takes no writes. Fills go past it, and the later file that drops the
    # unique declaration takes it away.
    test "boots on the first try when pending fills pass an invalid index taking no writes", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      fills =
        migration("20260813091524000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :priority,
            type: :integer,
            opts: [default: 5],
            line: 3
          },
          # Two rows without a slug take the same one, a repeat of its own - one only a valid
          # index would refuse.
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [optional: false, default: "filled"],
            line: 4
          }
        ])

      pending = [fills, @drop_unique_slug]
      post_model = Enum.reduce(pending, model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")
        insert_task(nil)
        insert_task(nil)

        assert run(Enum.concat(chain, pending), post_model, @context) == :ok

        assert index_validity(@slug_index) == :absent
      end)
    end

    # The rewrite passes over a dead index off the column it converts, and the later file drops
    # it, so the repeat it never refused doesn't matter.
    test "boots on the first try when a pending type change meets an index a killed drop left " <>
           "dead",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      update =
        migration("20260813091525000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :amount,
            changes: [type: :integer],
            line: 3
          }
        ])

      drop_unique = migration("20260813091526000", @drop_unique_slug.ops)
      pending = [update, drop_unique]
      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        set_index_dead(@slug_index)
        insert_task("taken")
        insert_task("taken")

        assert run(Enum.concat(extra_chain, pending), post_model, @context) == :ok

        assert index_validity(@slug_index) == :absent
      end)
    end

    # The type change builds an index over its column again from the definition, a dead one
    # included, and that build fails over the repeat.
    test "refuses a pending type change on the column of an index a killed drop left dead", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      update =
        migration("20260813091524000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [type: :integer],
            line: 3
          }
        ])

      route(scratch, fn ->
        set_index_dead(@slug_index)
        insert_task("1")
        insert_task("1")

        assert_error RuntimeError, @invalid_slug_msg, fn ->
          run(Enum.concat(chain, [update]), Model.fold(model, update.ops), @context)
        end

        refute "20260813091524000" in applied_versions()
      end)
    end

    # The tightening writes only the rows without an amount, and the repeated rows hold one,
    # so its fill never puts the repeated key back into the index.
    test "boots on the first try when a pending tightening writes none of the repeated rows", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      fill =
        migration("20260813091525000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :amount,
            changes: [optional: false, default: "none"],
            line: 3
          }
        ])

      drop_unique = migration("20260813091526000", @drop_unique_slug.ops)
      pending = [fill, drop_unique]
      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        insert_task("taken")
        set_index_ready(@slug_index, false)
        insert_task("taken")

        {:ok, _result} =
          Connection.query(
            ~s{UPDATE "hologram_data"."my_app_task" SET "amount" = 'set' WHERE "slug" = 'taken'}
          )

        set_index_ready(@slug_index, true)
        insert_task("other")

        assert run(Enum.concat(extra_chain, pending), post_model, @context) == :ok

        assert index_validity(@slug_index) == :absent
      end)
    end

    # The pass before the pending files leaves the index invalid over the repeated key, and the
    # type change would rebuild it. The later file takes the index away, so the first one drops
    # it ahead of its change.
    test "boots on the first try when a later pending file drops a missing index whose key " <>
           "repeats, past a type change on its table",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      pending = [@update_amount_type, migration("20260813091526000", @drop_unique_slug.ops)]
      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")

        # The suite runs at :warning, and the line is an info one. The module is async: false,
        # so raising the level for one run touches no other test.
        level = Logger.level()
        Logger.configure(level: :info)

        log =
          try do
            ExUnit.CaptureLog.capture_log([level: :info], fn ->
              assert run(Enum.concat(extra_chain, pending), post_model, @context) == :ok
            end)
          after
            Logger.configure(level: level)
          end

        assert log =~
                 ~s(Hologram: dropping unbuilt unique index "#{@slug_index}" on table "my_app_task" ahead of a change it would fail - a later migration op removes it)

        assert index_validity(@slug_index) == :absent
      end)
    end

    # The index is followed through the entity's rename to the file that deletes the entity.
    # The rename in between names an index the first file already dropped.
    test "boots on the first try when a later pending file deletes the renamed entity of a " <>
           "missing index whose key repeats, past an enum rebuild on its table",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      pending = [
        migration("20260813091525000", [
          %{
            op: :delete_enum_value,
            entity_type: MyApp.Task,
            attribute: :status,
            value: :done,
            line: 3
          }
        ]),
        migration("20260813091526000", [
          %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 3}
        ]),
        migration("20260813091527000", [
          %{op: :delete_entity_type, entity_type: MyApp.Job, line: 3}
        ])
      ]

      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")

        assert run(Enum.concat(extra_chain, pending), post_model, @context) == :ok

        assert index_validity(@slug_index) == :absent
        assert index_validity("my_app_job_slug_$uidx") == :absent
      end)
    end

    # One file: the rename starts a part of its own, so the rename and the drop of the index
    # come after the type change that dropped it.
    test "boots on the first try when a later part of the file renames and drops a missing " <>
           "index whose key repeats, past a type change on its column",
         %{chain: chain, model: model, scratch: scratch} do
      update =
        migration("20260813091524000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [type: :integer],
            line: 3
          },
          %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 4},
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :handle,
            changes: [unique: false],
            line: 5
          }
        ])

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("1")
        insert_task("1")

        assert run(Enum.concat(chain, [update]), Model.fold(model, update.ops), @context) == :ok

        assert index_validity(@slug_index) == :absent
        assert index_validity("my_app_task_handle_$uidx") == :absent
      end)
    end

    test "boots on the first try when a later pending file drops an invalid index still " <>
           "checking writes, past a fill on its table",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      fill =
        migration("20260813091525000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :amount,
            changes: [optional: false, default: "none"],
            line: 3
          }
        ])

      pending = [fill, migration("20260813091526000", @drop_unique_slug.ops)]

      assert_boots_past_checking_index(scratch, extra_chain, extra_model, pending)
    end

    test "boots on the first try when a later pending file drops an invalid index still " <>
           "checking writes, past a required attribute added to its table",
         %{chain: chain, model: model, scratch: scratch} do
      add =
        migration("20260813091524000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :priority,
            type: :integer,
            opts: [default: 5],
            line: 3
          }
        ])

      assert_boots_past_checking_index(scratch, chain, model, [add, @drop_unique_slug])
    end

    # The later file gives the table another unique index, but no pending change touches the
    # column of the one dropped early, so nothing it would have refused goes unasked.
    test "boots on the first try when a later pending file swaps a missing index whose key " <>
           "repeats for a unique index on another column",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      swap =
        migration("20260813091526000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [unique: false],
            line: 3
          },
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :amount,
            changes: [unique: true],
            line: 4
          }
        ])

      pending = [@update_amount_type, swap]
      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")

        assert run(Enum.concat(extra_chain, pending), post_model, @context) == :ok

        assert index_validity(@slug_index) == :absent
        assert index_validity("my_app_task_amount_$uidx") == true
      end)
    end

    test "refuses a pending computed fill on the table of an invalid index still checking " <>
           "writes",
         %{chain: chain, model: model, scratch: scratch} do
      assert_refused_with_checking_index(
        scratch,
        chain,
        model,
        computed_copy("20260813091524000")
      )
    end

    test "boots on the first try when a later pending file drops an invalid index still " <>
           "checking writes, past a computed fill on its table",
         %{chain: chain, model: model, scratch: scratch} do
      pending = [computed_copy("20260813091524000"), @drop_unique_slug]

      assert_boots_past_checking_index(scratch, chain, model, pending)

      route(scratch, fn ->
        {:ok, %{rows: [[total, taken, wrong]]}} =
          Connection.query(
            ~s|SELECT COUNT(*), COUNT(*) FILTER (WHERE "slug" = 'taken'), | <>
              ~s|COUNT(*) FILTER (WHERE "copy" IS DISTINCT FROM "slug") | <>
              ~s|FROM "hologram_data"."my_app_task"|
          )

        assert total == 302
        assert taken == 2
        assert wrong == 0
      end)
    end

    # Dropped early, the index would not be there when the fill writes the table, and the
    # unique index the last file brings back would be built over whatever the fill left.
    test "refuses a pending type change on the table of a missing index whose key repeats " <>
           "when a later computed fill writes the table and a unique index comes back",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      swap =
        migration("20260813091527000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [unique: false],
            line: 3
          },
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :amount,
            changes: [unique: true],
            line: 4
          }
        ])

      pending = [@update_amount_type, computed_copy("20260813091526000"), swap]
      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")

        assert_error RuntimeError, @invalid_slug_msg, fn ->
          run(Enum.concat(extra_chain, pending), post_model, @context)
        end

        refute "20260813091525000" in applied_versions()
        assert index_validity(@slug_index) == false
      end)
    end

    # The added column's constant backfill writes every row of the table, as a fill does.
    test "refuses a pending type change on the table of a missing index whose key repeats " <>
           "when a later constant backfill of an added column writes the table and a unique " <>
           "index comes back",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      constant_add =
        migration("20260813091526000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :label,
            type: :string,
            opts: [backfill: "none"],
            line: 3
          }
        ])

      swap =
        migration("20260813091527000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [unique: false],
            line: 3
          },
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :amount,
            changes: [unique: true],
            line: 4
          }
        ])

      pending = [@update_amount_type, constant_add, swap]
      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")

        assert_error RuntimeError, @invalid_slug_msg, fn ->
          run(Enum.concat(extra_chain, pending), post_model, @context)
        end

        refute "20260813091525000" in applied_versions()
        assert index_validity(@slug_index) == false
      end)
    end

    # A create backfill writes the target's rows and the source rows pointing at them.
    test "refuses a pending type change on the table of a missing index whose key repeats " <>
           "when a later create backfill makes rows in the table and a unique index comes back",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      assert_refused_before_swap(
        scratch,
        extra_chain,
        extra_model,
        migration("20260813091526000", [
          extract(MyApp.User, :task, MyApp.Task, slug: {:value, "made"})
        ])
      )
    end

    test "refuses a pending type change on the table of a missing index whose key repeats " <>
           "when a later create backfill reads the table and a unique index comes back",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      assert_refused_before_swap(
        scratch,
        extra_chain,
        extra_model,
        migration("20260813091526000", copy_of_tasks_ops())
      )
    end

    test "refuses a pending create backfill reading the table of an invalid index still " <>
           "checking writes",
         %{chain: chain, model: model, scratch: scratch} do
      pending = migration("20260813091524000", copy_of_tasks_ops())

      assert_refused_with_checking_index(scratch, chain, model, pending)
    end

    test "boots on the first try when a later pending file drops an invalid index still " <>
           "checking writes, past a create backfill reading its table",
         %{chain: chain, model: model, scratch: scratch} do
      pending = [migration("20260813091524000", copy_of_tasks_ops()), @drop_unique_slug]

      assert_boots_past_checking_index(scratch, chain, model, pending)

      route(scratch, fn ->
        assert count_rows(~s|"my_app_label" WHERE "name" = 'taken'|) == 2
        assert count_rows(~s|"my_app_task" WHERE "label_id" IS NULL|) == 0
      end)
    end

    test "refuses a pending create backfill making rows that repeat the key of an invalid " <>
           "index still checking writes",
         %{chain: chain, model: model, scratch: scratch} do
      {nick_chain, nick_model} = apply_nick(chain, model, scratch)

      pending = [tasks_of_users("20260813091526000")]
      post_model = Enum.reduce(pending, nick_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        insert_nick("taken")
        insert_task("taken")
        set_index_ready(@slug_index, true)

        assert_error RuntimeError, @created_slug_msg, fn ->
          run(Enum.concat(nick_chain, pending), post_model, @context)
        end

        refute "20260813091526000" in applied_versions()
        assert index_validity(@slug_index) == false
        assert count_rows(~s|"my_app_task"|) == 1

        {:ok, _result} = Connection.query(~s{DELETE FROM "hologram_data"."my_app_task"})

        assert run(Enum.concat(nick_chain, pending), post_model, @context) == :ok
        assert index_validity(@slug_index) == true
      end)
    end

    test "boots on the first try when a later pending file drops an invalid index still " <>
           "checking writes, past a create backfill making rows that repeat its key",
         %{chain: chain, model: model, scratch: scratch} do
      {nick_chain, nick_model} = apply_nick(chain, model, scratch)

      drop_unique = migration("20260813091527000", @drop_unique_slug.ops)
      pending = [tasks_of_users("20260813091526000"), drop_unique]
      post_model = Enum.reduce(pending, nick_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        # One repeats a row there, the others one another.
        Enum.each(["new", "new", "taken"], &insert_nick/1)
        insert_task("taken")
        set_index_ready(@slug_index, true)

        assert run(Enum.concat(nick_chain, pending), post_model, @context) == :ok

        assert index_validity(@slug_index) == :absent
        assert count_rows(~s|"my_app_task" WHERE "slug" = 'taken'|) == 2
        assert count_rows(~s|"my_app_task" WHERE "slug" = 'new'|) == 2
        assert count_rows(~s|"my_app_user" WHERE "task_id" IS NULL|) == 0
      end)
    end

    # The rows made could break the unique index that comes back.
    test "refuses a pending create backfill making rows that repeat the key of an invalid " <>
           "index still checking writes when a later file swaps it for another",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)
      {nick_chain, nick_model} = apply_nick(extra_chain, extra_model, scratch)

      pending = [tasks_of_users("20260813091526000"), @swap_unique]
      post_model = Enum.reduce(pending, nick_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        insert_nick("taken")
        insert_task("taken")
        set_index_ready(@slug_index, true)

        assert_error RuntimeError, @created_slug_msg, fn ->
          run(Enum.concat(nick_chain, pending), post_model, @context)
        end

        refute "20260813091526000" in applied_versions()
        assert index_validity(@slug_index) == false
      end)
    end

    # No row made goes through a repeat, so the repeats stay the repair's to refuse.
    test "applies a pending create backfill making rows that repeat no key of an invalid index " <>
           "still checking writes, over rows there that do",
         %{chain: chain, model: model, scratch: scratch} do
      {nick_chain, nick_model} = apply_nick(chain, model, scratch)

      pending = [tasks_of_users("20260813091526000")]
      post_model = Enum.reduce(pending, nick_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        Enum.each(["new", nil], &insert_nick/1)
        insert_task("taken")
        set_index_ready(@slug_index, false)
        insert_task("taken")
        set_index_ready(@slug_index, true)

        assert_error RuntimeError, @duplicate_slug_msg, fn ->
          run(Enum.concat(nick_chain, pending), post_model, @context)
        end

        assert "20260813091526000" in applied_versions()
        assert index_validity(@slug_index) == false
        assert count_rows(~s|"my_app_task" WHERE "slug" = 'new'|) == 1
      end)
    end

    # The index stands over no column the rows made are given, so they hold no key in it.
    test "applies a pending create backfill leaving the column of an invalid index still " <>
           "checking writes out",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      pending = [
        migration("20260813091525000", [
          extract(MyApp.User, :task, MyApp.Task, amount: {:value, "made"})
        ])
      ]

      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        Enum.each(1..2, fn _n -> insert_user(Ecto.UUID.generate()) end)
        insert_task("taken")
        set_index_ready(@slug_index, false)
        insert_task("taken")
        set_index_ready(@slug_index, true)

        assert_error RuntimeError, @duplicate_slug_msg, fn ->
          run(Enum.concat(extra_chain, pending), post_model, @context)
        end

        assert "20260813091525000" in applied_versions()
        assert index_validity(@slug_index) == false
        assert count_rows(~s|"my_app_task" WHERE "amount" = 'made'|) == 2
      end)
    end

    # The repeated rows point at a label already, so the backfill writes neither.
    test "applies a pending create backfill writing none of the repeated rows of an invalid " <>
           "index still checking writes",
         %{chain: chain, model: model, scratch: scratch} do
      labels =
        migration("20260813091524000", [
          %{op: :create_entity_type, entity_type: MyApp.Label, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Label,
            name: :name,
            type: :string,
            opts: [optional: true],
            line: 4
          },
          extract(MyApp.Task, :label, MyApp.Label, name: {:name, [:slug]})
        ])

      tighten =
        migration("20260813091525000", [
          %{
            op: :update_relationship,
            entity_type: MyApp.Task,
            name: :label,
            changes: [
              optional: false,
              backfill: %Value{term: {:create, [name: {:name, [:slug]}]}}
            ],
            line: 3
          }
        ])

      label_chain = Enum.concat(chain, [labels])
      label_model = Model.fold(model, labels.ops)
      tighten_chain = Enum.concat(label_chain, [tighten])
      tighten_model = Model.fold(label_model, tighten.ops)

      route(scratch, fn ->
        insert_task("taken")
        set_index_ready(@slug_index, false)
        insert_task("taken")

        # Takes no writes yet, so the extract passes it and the repair refuses it.
        assert_error RuntimeError, @duplicate_slug_msg, fn ->
          run(label_chain, label_model, @context)
        end

        set_index_ready(@slug_index, true)
        insert_task("other")

        assert_error RuntimeError, @duplicate_slug_msg, fn ->
          run(tighten_chain, tighten_model, @context)
        end

        assert "20260813091525000" in applied_versions()
        assert count_rows(~s|"my_app_label"|) == 3
      end)
    end

    # The repeated rows hold no amount, so the optional backfill leaves both without a label.
    test "applies a pending create backfill skipping the repeated rows of an invalid index " <>
           "still checking writes",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      pending = [labels_of_amounts("20260813091525000")]
      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        insert_task("taken")
        set_index_ready(@slug_index, false)
        insert_task("taken")
        insert_task("other")
        set_amount("other")
        set_index_ready(@slug_index, true)

        assert_error RuntimeError, @duplicate_slug_msg, fn ->
          run(Enum.concat(extra_chain, pending), post_model, @context)
        end

        assert "20260813091525000" in applied_versions()
        assert count_rows(~s|"my_app_label"|) == 1
        assert count_rows(~s|"my_app_task" WHERE "label_id" IS NULL|) == 2
      end)
    end

    # The repeated rows get no label, but their links get the times their amounts were cleared at.
    test "refuses a pending create backfill storing the times of skipped rows repeating a key in an " <>
           "invalid index still checking writes",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      pending = labels_of_amounts("20260813091525000")
      pending_chain = Enum.concat(extra_chain, [pending])
      post_model = Model.fold(extra_model, pending.ops)

      route(scratch, fn ->
        insert_cleared_repeats()

        assert_error RuntimeError, @checking_slug_msg, fn ->
          run(pending_chain, post_model, @context)
        end

        refute pending.version in applied_versions()
      end)
    end

    test "boots on the first try when a later pending file drops an invalid index still checking " <>
           "writes, past a create backfill storing the times of skipped rows",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      drop_unique = migration("20260813091526000", @drop_unique_slug.ops)
      pending = [labels_of_amounts("20260813091525000"), drop_unique]
      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        insert_cleared_repeats()

        assert run(Enum.concat(extra_chain, pending), post_model, @context) == :ok

        assert index_validity(@slug_index) == :absent
        assert count_rows(~s|"my_app_label"|) == 0

        # The fillers had no amount to clear, so their links get no time.
        {:ok, %{rows: stamped}} =
          Connection.query(
            ~s|SELECT "slug", "$revisions" -> 'label_id' FROM "hologram_data"."my_app_task" | <>
              ~s|WHERE "$revisions" ? 'label_id'|
          )

        assert stamped == [["taken", 1], ["taken", 1]]
      end)
    end

    # One of the rows repeating the key takes a label, the other one doesn't.
    test "refuses a pending create backfill writing one of the repeated rows of an invalid index " <>
           "still checking writes",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      pending = [labels_of_amounts("20260813091525000")]
      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        insert_task("taken")
        set_amount("taken")
        set_index_ready(@slug_index, false)
        insert_task("taken")
        set_index_ready(@slug_index, true)

        assert_error RuntimeError, @checking_slug_msg, fn ->
          run(Enum.concat(extra_chain, pending), post_model, @context)
        end

        refute "20260813091525000" in applied_versions()
      end)
    end

    # The later file only renames the index, so it survives the pending files.
    test "refuses a pending type change on the table of a missing index whose key repeats " <>
           "when a later pending file renames the index",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      rename =
        migration("20260813091526000", [
          %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 3}
        ])

      pending = [@update_amount_type, rename]
      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")

        assert_error RuntimeError, @invalid_slug_msg, fn ->
          run(Enum.concat(extra_chain, pending), post_model, @context)
        end

        refute "20260813091525000" in applied_versions()
        assert index_validity(@slug_index) == false
      end)
    end

    # Dropped early, the index would not be there to ask whether the slug's type change makes
    # keys repeat, and the unique index the last file brings back would be built over whatever
    # the conversion left.
    test "refuses a pending type change on the table of a missing index whose key repeats " <>
           "when the pending files convert its column and bring a unique index back",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      update_both =
        migration("20260813091525000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :amount,
            changes: [type: :integer],
            line: 3
          },
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [type: :integer],
            line: 4
          }
        ])

      make_unique =
        migration("20260813091527000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [unique: true],
            line: 3
          }
        ])

      pending = [update_both, migration("20260813091526000", @drop_unique_slug.ops), make_unique]
      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("1")
        insert_task("1")

        assert_error RuntimeError, @invalid_slug_msg, fn ->
          run(Enum.concat(extra_chain, pending), post_model, @context)
        end

        refute "20260813091525000" in applied_versions()
        assert index_validity(@slug_index) == false
      end)
    end

    # The index covers the converted column, so it is the one the type change asks whether it
    # makes keys repeat. Dropped early it could not answer, and the unique index the last file
    # brings back would be built over whatever the conversion left.
    test "refuses a pending type change on the column of a missing index whose key repeats " <>
           "when later pending files drop the index and bring a unique index back",
         %{chain: chain, model: model, scratch: scratch} do
      update =
        migration("20260813091524000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [type: :integer],
            line: 3
          }
        ])

      make_unique =
        migration("20260813091526000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [unique: true],
            line: 3
          }
        ])

      pending = [update, @drop_unique_slug, make_unique]
      post_model = Enum.reduce(pending, model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("1")
        insert_task("1")

        assert_error RuntimeError, @invalid_slug_msg, fn ->
          run(Enum.concat(chain, pending), post_model, @context)
        end

        refute "20260813091524000" in applied_versions()
        assert index_validity(@slug_index) == false
      end)
    end

    # The type change builds a dead index over its column again, so it is dropped ahead of the
    # change like any other the later file removes.
    test "boots on the first try when a later pending file drops an index a killed drop left " <>
           "dead, past a type change on its column",
         %{chain: chain, model: model, scratch: scratch} do
      update =
        migration("20260813091524000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [type: :integer],
            line: 3
          }
        ])

      pending = [update, @drop_unique_slug]
      post_model = Enum.reduce(pending, model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        set_index_dead(@slug_index)
        insert_task("1")
        insert_task("1")

        assert run(Enum.concat(chain, pending), post_model, @context) == :ok

        assert index_validity(@slug_index) == :absent
      end)
    end

    # The drop rides the file's transaction: the tightening after the rename refuses over the
    # rows without an amount, which takes back the type change and the drop before it.
    test "leaves a missing index whose key repeats as it was when a later part of the file " <>
           "that dropped it refuses",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      update =
        migration("20260813091525000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :amount,
            changes: [type: :integer],
            line: 3
          },
          %{op: :rename_attribute, entity_type: MyApp.Task, from: :amount, to: :total, line: 4},
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :total,
            changes: [optional: false],
            line: 5
          }
        ])

      pending = [update, migration("20260813091526000", @drop_unique_slug.ops)]
      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      expected_msg =
        ~s(cannot make column "total" on table "my_app_task" required - found 2 rows with NULL - add backfill: <value or expression> to the op, declare default: <value>, keep the attribute optional: true, or fix the data)

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")

        assert_error RuntimeError, expected_msg, fn ->
          run(Enum.concat(extra_chain, pending), post_model, @context)
        end

        refute "20260813091525000" in applied_versions()
        assert index_validity(@slug_index) == false
      end)
    end

    # The first file commits with the index dropped, and the boot stops at the second. The
    # next boot builds the index again before the pending files, as it does for any index an
    # applied file derives, which leaves it invalid over the same rows.
    test "boots after a refusal at a pending file between the type change that dropped a " <>
           "missing index whose key repeats and the file that removes it",
         %{chain: chain, model: model, scratch: scratch} do
      {extra_chain, extra_model} = apply_extra_attributes(chain, model, scratch)

      tighten =
        migration("20260813091526000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :amount,
            changes: [optional: false],
            line: 3
          }
        ])

      pending = [
        @update_amount_type,
        tighten,
        migration("20260813091527000", @drop_unique_slug.ops)
      ]

      pending_chain = Enum.concat(extra_chain, pending)
      post_model = Enum.reduce(pending, extra_model, &Model.fold(&2, &1.ops))

      expected_msg =
        ~s(cannot make column "amount" on table "my_app_task" required - found 2 rows with NULL - add backfill: <value or expression> to the op, declare default: <value>, keep the attribute optional: true, or fix the data)

      route(scratch, fn ->
        drop_index(@slug_index)
        insert_task("taken")
        insert_task("taken")

        assert_error RuntimeError, expected_msg, fn ->
          run(pending_chain, post_model, @context)
        end

        assert "20260813091525000" in applied_versions()
        refute "20260813091526000" in applied_versions()
        assert index_validity(@slug_index) == :absent

        assert_error RuntimeError, expected_msg, fn ->
          run(pending_chain, post_model, @context)
        end

        assert index_validity(@slug_index) == false

        {:ok, _result} =
          Connection.query(~s{UPDATE "hologram_data"."my_app_task" SET "amount" = 1})

        assert run(pending_chain, post_model, @context) == :ok

        assert index_validity(@slug_index) == :absent
      end)
    end
  end

  # Two optional attributes the rows leave NULL, which any type change or enum rebuild takes.
  defp apply_extra_attributes(chain, model, scratch) do
    extra =
      migration("20260813091524000", [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :amount,
          type: :string,
          opts: [optional: true],
          line: 3
        },
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :status,
          type: :enum,
          opts: [values: [:done, :todo], optional: true],
          line: 4
        }
      ])

    extra_chain = Enum.concat(chain, [extra])
    extra_model = Model.fold(model, extra.ops)

    route(scratch, fn ->
      :ok = run(extra_chain, extra_model, @context)
    end)

    {extra_chain, extra_model}
  end

  defp apply_nick(chain, model, scratch) do
    nick =
      migration("20260813091525000", [
        %{
          op: :add_attribute,
          entity_type: MyApp.User,
          name: :nick,
          type: :string,
          opts: [optional: true],
          line: 3
        }
      ])

    nick_chain = Enum.concat(chain, [nick])
    nick_model = Model.fold(model, nick.ops)

    route(scratch, fn ->
      :ok = run(nick_chain, nick_model, @context)
    end)

    {nick_chain, nick_model}
  end

  # A type change, the given file, then a swap of the index for a unique one on another column.
  defp assert_refused_before_swap(scratch, chain, model, file) do
    pending = [@update_amount_type, file, @swap_unique]
    post_model = Enum.reduce(pending, model, &Model.fold(&2, &1.ops))

    route(scratch, fn ->
      drop_index(@slug_index)
      insert_task("taken")
      insert_task("taken")

      assert_error RuntimeError, @invalid_slug_msg, fn ->
        run(Enum.concat(chain, pending), post_model, @context)
      end

      refute "20260813091525000" in applied_versions()
      assert index_validity(@slug_index) == false
    end)
  end

  # The same index as in assert_refused_with_checking_index/4, which the last pending file
  # takes away.
  defp assert_boots_past_checking_index(scratch, chain, model, pending) do
    post_model = Enum.reduce(pending, model, &Model.fold(&2, &1.ops))

    route(scratch, fn ->
      insert_task("taken")
      set_index_ready(@slug_index, false)
      insert_task("taken")
      set_index_ready(@slug_index, true)

      Enum.each(1..300, &insert_task("filler-#{&1}"))

      assert run(Enum.concat(chain, pending), post_model, @context) == :ok

      assert index_validity(@slug_index) == :absent
    end)
  end

  # The repeat goes in first, so the rows written after it fill its page: a fill of a column no
  # index covers then can't keep the row's new version on that page, and has to write it into
  # every index. A fill of an indexed column writes into every index anyway.
  defp assert_refused_with_checking_index(scratch, chain, model, pending) do
    pending_chain = Enum.concat(chain, [pending])
    post_model = Model.fold(model, pending.ops)

    route(scratch, fn ->
      insert_task("taken")
      set_index_ready(@slug_index, false)
      insert_task("taken")
      set_index_ready(@slug_index, true)

      Enum.each(1..300, &insert_task("filler-#{&1}"))

      assert_error RuntimeError, @checking_slug_msg, fn ->
        run(pending_chain, post_model, @context)
      end

      refute pending.version in applied_versions()

      {:ok, _result} =
        Connection.query(~s{DELETE FROM "hologram_data"."my_app_task" WHERE "slug" = 'taken'})

      assert run(pending_chain, post_model, @context) == :ok

      assert index_validity(@slug_index) == true
    end)
  end

  defp assert_refused_with_invalid_index(scratch, chain, model, pending) do
    route(scratch, fn ->
      drop_index(@slug_index)
      insert_task("taken")
      insert_task("taken")

      assert_error RuntimeError, @invalid_slug_msg, fn ->
        run(Enum.concat(chain, [pending]), Model.fold(model, pending.ops), @context)
      end

      # Refused before the change, which the file's transaction takes back.
      refute pending.version in applied_versions()
      assert index_validity(@slug_index) == false

      delete_all_rows_but_one("my_app_task")

      assert run(Enum.concat(chain, [pending]), Model.fold(model, pending.ops), @context) == :ok

      assert index_validity(@slug_index) == true
    end)
  end

  # Two tasks repeating a slug, whose amounts were cleared at some time, under an index still checking
  # writes. The rows after them fill their page, as in assert_refused_with_checking_index/4.
  defp insert_cleared_repeats do
    statement =
      String.replace(@task_statement, "'{}'", ~s|jsonb_build_object('amount', 1)|)

    {:ok, _result} = Connection.query(statement, ["taken"])
    set_index_ready(@slug_index, false)
    {:ok, _result} = Connection.query(statement, ["taken"])
    set_index_ready(@slug_index, true)

    Enum.each(1..300, &insert_task("filler-#{&1}"))
  end
end
