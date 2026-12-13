defmodule Hologram.Migration.ApplyTest do
  # One node, a virgin database, the whole chain - and what a second run finds when the
  # chain is already there. The happy path the other suites of this tier start from and
  # then perturb: they plant a prefix, kill a build, or race two appliers, and each needs
  # this one to hold before its own question means anything.
  #
  # The scratch tier is what makes it askable. The procedure runs on a session of its own -
  # it holds a session-scoped lock across statements a concurrent index build forbids inside
  # a transaction - and a second session cannot see inside the sandboxed tier's one
  # never-committed transaction. Under the sandbox the guard blocks forever on the fixture's
  # own uncommitted DROP SCHEMA. Here "virgin" is literally true: the database is created
  # from template0 for this test and dropped after it.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Migrator

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.ModelHistory
  alias Hologram.Entity.Model

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  defp applied_migration_rows do
    statement = """
    SELECT "version", "applied_at" FROM "hologram_system"."migration" ORDER BY "version"
    """

    {:ok, %{rows: rows}} = Connection.query(statement)

    Enum.map(rows, fn [version, applied_at] ->
      {ModelHistory.decode_version(version), applied_at}
    end)
  end

  defp column_nullable?(table, column) do
    statement = """
    SELECT "is_nullable" FROM information_schema.columns
    WHERE "table_schema" = 'hologram_data' AND "table_name" = $1 AND "column_name" = $2
    """

    {:ok, %{rows: [[nullable]]}} = Connection.query(statement, [table, column])

    nullable == "YES"
  end

  defp delete_model_rows do
    {:ok, _result} = Connection.query(~s|DELETE FROM "hologram_system"."data_model"|)
  end

  defp migration(version, ops) do
    %{version: version, path: "app/migrations/#{version}.ex", ops: ops}
  end

  defp table_columns(table) do
    statement = """
    SELECT a.attname
    FROM pg_catalog.pg_attribute a
    JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'hologram_data' AND c.relname = $1
      AND a.attnum > 0 AND NOT a.attisdropped
    ORDER BY a.attname
    """

    {:ok, %{rows: rows}} = Connection.query(statement, [table])

    Enum.map(rows, fn [name] -> name end)
  end

  defp unique_index do
    statement = """
    SELECT "indexname" FROM pg_catalog.pg_indexes
    WHERE "schemaname" = 'hologram_data' AND "tablename" = 'my_app_task'
      AND "indexdef" LIKE 'CREATE UNIQUE INDEX%(priority)%'
    """

    {:ok, %{rows: rows}} = Connection.query(statement)

    case rows do
      [[name]] -> name
      [] -> nil
    end
  end

  defp versions_in_seq_order do
    statement = ~s(SELECT "version" FROM "hologram_system"."migration" ORDER BY "seq")

    {:ok, %{rows: rows}} = Connection.query(statement)

    Enum.map(rows, fn [version] -> ModelHistory.decode_version(version) end)
  end

  setup do
    chain = [
      migration("20260813091522000", [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :title,
          type: :string,
          opts: [],
          line: 4
        }
      ]),
      migration("20260813142237000", [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          type: :integer,
          opts: [optional: true],
          line: 3
        }
      ])
    ]

    model = Enum.reduce(chain, Model.empty(), &Model.fold(&2, &1.ops))

    [chain: chain, model: model]
  end

  describe "run/3" do
    test "claims the database and applies the pending suffix", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        assert run(chain, model, @context) == :ok

        # The companion column rides the string attribute's declaration, so the layout the
        # chain leaves is the full derived one rather than the two attributes it names.
        assert table_columns("my_app_task") == [
                 "$revisions",
                 "created_at",
                 "id",
                 "priority",
                 "server_created_at",
                 "server_created_seq",
                 "server_updated_at",
                 "server_updated_seq",
                 "title",
                 "title_$search",
                 "title_$sort",
                 "updated_at"
               ]

        assert Enum.map(applied_migration_rows(), fn {version, _applied_at} -> version end) ==
                 ["20260813091522000", "20260813142237000"]
      end)
    end

    test "records each file with the time it was applied at", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        time_before = DateTime.utc_now(:microsecond)
        assert run(chain, model, @context) == :ok
        time_after = DateTime.utc_now(:microsecond)

        assert [{"20260813091522000", first_at}, {"20260813142237000", second_at}] =
                 applied_migration_rows()

        assert DateTime.compare(time_before, first_at) != :gt
        assert DateTime.compare(first_at, second_at) != :gt
        assert DateTime.compare(second_at, time_after) != :gt
      end)
    end

    test "gives a file merged late a higher seq than the newer ones applied before it", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      late =
        migration("20260813120000000", [
          %{op: :create_entity_type, entity_type: MyApp.Project, line: 3}
        ])

      late_chain = List.insert_at(chain, 1, late)
      late_model = Enum.reduce(late_chain, Model.empty(), &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        assert run(chain, model, @context) == :ok
        assert run(late_chain, late_model, @context) == :ok

        assert versions_in_seq_order() == [
                 "20260813091522000",
                 "20260813142237000",
                 "20260813120000000"
               ]
      end)
    end

    test "leaves a database that already has the chain exactly as it was", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        assert run(chain, model, @context) == :ok

        rows = applied_migration_rows()

        # A second deploy of the same release. Nothing is pending, so nothing applies - and
        # the times prove it rather than the count: a file applied again would carry the time
        # of the second run.
        assert run(chain, model, @context) == :ok
        assert applied_migration_rows() == rows
      end)
    end

    # What another Hologram version hashing the same declarations differently would find: every
    # file applied, and no row under the digest it stamps.
    test "records the model on a boot with nothing pending", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      data_model_digest = Model.digest(model)

      route(scratch, fn ->
        assert run(chain, model, @context) == :ok

        delete_model_rows()

        assert run(chain, model, %{@context | hologram_version: "0.6.0"}) == :ok

        assert ModelHistory.fetch_model(data_model_digest) ==
                 {:ok, %{hologram_version: "0.6.0", model: model}}
      end)
    end

    # An index the model derives is missing, so the boot has work and takes the lock, with no file
    # pending.
    test "records the model on a boot that takes the lock with nothing pending", %{
      chain: chain,
      scratch: scratch
    } do
      unique =
        migration("20260814142237000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :priority,
            changes: [unique: true],
            line: 3
          }
        ])

      unique_chain = Enum.concat(chain, [unique])
      unique_model = Enum.reduce(unique_chain, Model.empty(), &Model.fold(&2, &1.ops))
      unique_data_model_digest = Model.digest(unique_model)

      route(scratch, fn ->
        assert run(unique_chain, unique_model, @context) == :ok

        {:ok, _result} = Connection.query(~s|DROP INDEX "hologram_data"."#{unique_index()}"|)
        delete_model_rows()

        assert run(unique_chain, unique_model, @context) == :ok

        assert unique_index()
        assert {:ok, _fetched} = ModelHistory.fetch_model(unique_data_model_digest)
      end)
    end

    # An id and a uuid are both stored as a uuid column, so the change rewrites no row - the
    # value a row holds reads back as the same 128-bit number.
    test "keeps the values of an attribute changed from :uuid to :id", %{scratch: scratch} do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :ref,
            type: :uuid,
            opts: [],
            line: 4
          }
        ])

      update =
        migration("20260813142237000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :ref,
            changes: [type: :id],
            line: 3
          }
        ])

      first_model = Model.fold(Model.empty(), create.ops)
      full_model = Model.fold(first_model, update.ops)

      insert_statement = """
      INSERT INTO "hologram_data"."my_app_task" ("id", "ref", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES (gen_random_uuid(), '0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f', now(), now(), 0, now(), 0, now(), '{}')
      """

      route(scratch, fn ->
        assert run([create], first_model, @context) == :ok

        {:ok, _result} = Connection.query(insert_statement)

        assert run([create, update], full_model, @context) == :ok

        {:ok, %{rows: rows}} =
          Connection.query(~s|SELECT "ref"::text FROM "hologram_data"."my_app_task"|)

        assert rows == [["0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f"]]
      end)
    end

    # The one cycle between chunks that holds rows: the backfill fills the column closing it, and
    # the file breaks the cycle again after a rename.
    test "applies a file whose required to-one cycle stands only between renames", %{
      scratch: scratch
    } do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.B, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.A, line: 4},
          %{
            op: :add_attribute,
            entity_type: MyApp.A,
            name: :title,
            type: :string,
            opts: [optional: true],
            line: 5
          },
          %{
            op: :add_relationship,
            entity_type: MyApp.A,
            name: :b,
            type: MyApp.B,
            opts: [],
            line: 6
          }
        ])

      first_model = Model.fold(Model.empty(), create.ops)

      b_statement = """
      INSERT INTO "hologram_data"."my_app_b" ("id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES (gen_random_uuid(), now(), now(), 0, now(), 0, now(), '{}')
      RETURNING "id"
      """

      a_statement = """
      INSERT INTO "hologram_data"."my_app_a" ("b_id", "id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ($1, gen_random_uuid(), now(), now(), 0, now(), 0, now(), '{}')
      RETURNING "id"
      """

      route(scratch, fn ->
        assert run([create], first_model, @context) == :ok

        {:ok, %{rows: [[b_id]]}} = Connection.query(b_statement)
        {:ok, %{rows: [[a_id]]}} = Connection.query(a_statement, [b_id])

        cycle =
          migration("20260813142237000", [
            %{
              op: :add_relationship,
              entity_type: MyApp.B,
              name: :a,
              type: MyApp.A,
              opts: [backfill: Codec.decode(a_id, :id)],
              line: 3
            },
            %{op: :rename_attribute, entity_type: MyApp.A, from: :title, to: :name, line: 4},
            %{
              op: :update_relationship,
              entity_type: MyApp.A,
              name: :b,
              changes: [optional: true],
              line: 5
            }
          ])

        full_model = Model.fold(first_model, cycle.ops)

        assert run([create, cycle], full_model, @context) == :ok

        {:ok, %{rows: rows}} = Connection.query(~s|SELECT "a_id" FROM "hologram_data"."my_app_b"|)

        assert rows == [[a_id]]
        assert column_nullable?("my_app_a", "b_id")
      end)
    end
  end
end
