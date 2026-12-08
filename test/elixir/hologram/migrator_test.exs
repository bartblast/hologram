defmodule Hologram.MigratorTest do
  # async: false - the sandbox isolates data, not locks: DDL on shared relations
  # takes AccessExclusiveLock, which deadlocks with row locks that concurrent
  # sandboxed tests hold until rollback.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.Migrator

  alias Hologram.DB.Connection
  alias Hologram.DB.DDL
  alias Hologram.DB.Introspection
  alias Hologram.DB.Mapper
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.SchemaReconciler
  alias Hologram.DB.SortKey
  alias Hologram.Entity.Model
  alias Hologram.Test.Fixtures.Entity.Module14, as: UserEntity

  @applied_at ~U[2026-08-13 09:15:22.000000Z]

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  defp claim_as(managed_by, env \\ @context.env) do
    {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))
    {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_data"))

    SchemaReconciler.create_system_tables()

    SchemaReconciler.write_marker(%{
      otp_app: @context.otp_app,
      env: env,
      managed_by: managed_by,
      system_schema_version: SchemaReconciler.system_schema_version(@context)
    })
  end

  defp drop_hologram_schemas do
    {:ok, _result} = Connection.query(~s(DROP SCHEMA "hologram_system" CASCADE))
    {:ok, _result} = Connection.query(~s(DROP SCHEMA "hologram_data" CASCADE))
  end

  defp insert_task_rows(values, column) do
    values
    |> Enum.with_index(1)
    |> Enum.each(fn {value, index} ->
      statement = """
      INSERT INTO "hologram_data"."my_app_task" ("id", "#{column}", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ('00000000-0000-0000-0000-00000000000#{index}', #{value},
              '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
      """

      {:ok, _result} = Connection.query(statement)
    end)
  end

  defp index_oid(name) do
    {:ok, %{rows: [[oid]]}} =
      Connection.query(
        ~s{SELECT c.oid FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c."relnamespace" WHERE n."nspname" = 'hologram_data' AND c."relname" = $1},
        [name]
      )

    oid
  end

  defp migration(version, ops) do
    %{version: version, path: "app/migrations/#{version}.ex", ops: ops}
  end

  # The labels of the enum of the oplog's entity types, in the enum's order.
  defp oplog_entity_types do
    statement = """
    SELECT "enumlabel" FROM pg_catalog.pg_enum
    WHERE "enumtypid" = '"hologram_system"."oplog_entity_type_$enum"'::regtype
    ORDER BY "enumsortorder"
    """

    {:ok, %{rows: rows}} = Connection.query(statement)

    Enum.map(rows, fn [label] -> label end)
  end

  defp recorded_models do
    {:ok, %{rows: rows}} =
      Connection.query(~s|SELECT "digest" FROM "hologram_system"."data_model"|)

    Map.new(rows, fn [digest_bytes] ->
      digest = ModelHistory.decode_digest(digest_bytes)
      {:ok, fetched} = ModelHistory.fetch_model(digest)

      {digest, fetched}
    end)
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

  # The revisions of the one task row, after setting them to the given JSON object.
  defp seed_task_revisions(json) do
    {:ok, _result} =
      Connection.query(~s(UPDATE "hologram_data"."my_app_task" SET "$revisions" = '#{json}'))
  end

  defp task_revisions do
    {:ok, %{rows: [[revisions]]}} =
      Connection.query(~s(SELECT "$revisions" FROM "hologram_data"."my_app_task"))

    revisions
  end

  defp task_rows(columns) do
    statement =
      ~s(SELECT #{columns} FROM "hologram_data"."my_app_task" ORDER BY #{columns})

    {:ok, %{rows: rows}} = Connection.query(statement)

    rows
  end

  setup do
    drop_hologram_schemas()
    :ok
  end

  describe "apply_pending/3" do
    # TODO: Two claims of the apply loop cannot be made here, because every test shares
    # one sandboxed connection: that concurrent appliers serialize (advisory locks are
    # per-session, so two processes on one connection share the lock instead of
    # contending for it), and that a killed applier resumes at the file it failed on.
    # The cluster feature tests, whose nodes run as separate systems, cover both.
    setup do
      ensure_managed!(@context)
      :ok
    end

    test "applies a chain, recording each file as it commits" do
      migrations = [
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

      post_model = apply_pending(migrations, Model.empty(), @context)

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

      assert applied_versions() ==
               MapSet.new(["20260813091522000", "20260813142237000"])

      assert post_model.entity_types[MyApp.Task].attributes == [
               {:priority, :integer, [optional: true]},
               {:title, :string, []}
             ]
    end

    test "records each file under the digest of the data model that file produces" do
      create =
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
        ])

      add =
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

      mid_model = Model.fold(Model.empty(), create.ops)
      post_model = Model.fold(mid_model, add.ops)

      apply_pending([create, add], Model.empty(), @context)

      statement =
        ~s(SELECT "data_model_digest" FROM "hologram_system"."migration" ORDER BY "version")

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert Enum.map(rows, fn [digest] -> ModelHistory.decode_digest(digest) end) ==
               [Model.digest(mid_model), Model.digest(post_model)]
    end

    test "records the model each file produces" do
      create =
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
        ])

      add =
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

      mid_model = Model.fold(Model.empty(), create.ops)
      post_model = Model.fold(mid_model, add.ops)

      apply_pending([create, add], Model.empty(), @context)

      assert recorded_models() == %{
               Model.digest(mid_model) => %{hologram_version: "0.5.0", model: mid_model},
               Model.digest(post_model) => %{hologram_version: "0.5.0", model: post_model}
             }
    end

    test "records the ops and the source of each file, with the Hologram version" do
      create =
        "20260813091522000"
        |> migration([%{op: :create_entity_type, entity_type: MyApp.Task, line: 3}])
        |> Map.put(:source_code, "the file's text")

      delete =
        migration("20260813142237000", [
          %{op: :delete_entity_type, entity_type: MyApp.Task, line: 3}
        ])

      apply_pending([create, delete], Model.empty(), @context)

      create_ops = create.ops
      delete_ops = delete.ops

      assert [
               %{
                 hologram_version: "0.5.0",
                 ops: ^create_ops,
                 source_code: "the file's text",
                 version: "20260813091522000"
               },
               %{
                 hologram_version: "0.5.0",
                 ops: ^delete_ops,
                 source_code: nil,
                 version: "20260813142237000"
               }
             ] = ModelHistory.fetch_migrations()
    end

    test "fills the rows that predate a required column with its backfill" do
      create =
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
        ])

      apply_pending([create], Model.empty(), @context)

      insert = """
      INSERT INTO "hologram_data"."my_app_task" ("id", "title", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ('00000000-0000-0000-0000-000000000001', 'existing',
              '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
      """

      {:ok, _result} = Connection.query(insert)

      backfilled =
        migration("20260813142237000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :priority,
            type: :integer,
            opts: [backfill: 7],
            line: 3
          }
        ])

      model = apply_pending([create], Model.empty(), @context)
      apply_pending([backfilled], model, @context)

      {:ok, %{rows: rows}} =
        Connection.query(~s(SELECT "priority" FROM "hologram_data"."my_app_task"))

      assert rows == [[7]]
    end

    test "fills the rows that predate a required column with its declared default" do
      create =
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
        ])

      model = apply_pending([create], Model.empty(), @context)

      insert = """
      INSERT INTO "hologram_data"."my_app_task" ("id", "title", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ('00000000-0000-0000-0000-000000000003', 'existing',
              '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
      """

      {:ok, _result} = Connection.query(insert)

      # Schema reconciliation fills from a declared default in dev, so the applier has to
      # leave the same rows behind for the same declaration, not merely the same column.
      defaulted =
        migration("20260813142237000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :priority,
            type: :integer,
            opts: [default: 1],
            line: 3
          }
        ])

      apply_pending([defaulted], model, @context)

      {:ok, %{rows: rows}} =
        Connection.query(~s(SELECT "priority" FROM "hologram_data"."my_app_task"))

      assert rows == [[1]]
    end

    test "keeps another entity type's grants when a shared role name is renamed" do
      # The store tells :editor on one type from :editor on another by entity_type - the
      # enum value is shared - so renaming one type's role must move only its own grants.
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: UserEntity, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
          %{op: :add_role, entity_type: MyApp.Task, name: :editor, opts: [], line: 5},
          %{op: :create_entity_type, entity_type: MyApp.Other, line: 6},
          %{op: :add_role, entity_type: MyApp.Other, name: :editor, opts: [], line: 7},
          %{op: :set_user_entity_type, entity_type: UserEntity, line: 8}
        ])

      model = apply_pending([create], Model.empty(), @context)

      user_id = "00000000-0000-0000-0000-0000000000a1"

      insert_user = """
      INSERT INTO "hologram_data"."test_fixtures_entity_module14"
        ("id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ($1, '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
      """

      {:ok, _result} = Connection.query(insert_user, [Ecto.UUID.dump!(user_id)])

      insert_grants = """
      INSERT INTO "hologram_data"."hologram_role_grant"
        ("id", "user_id", "role", "entity_type", "entity_id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES
        ($1, $3, 'editor', 'MyApp.Task', $4, '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}'),
        ($2, $3, 'editor', 'MyApp.Other', $4, '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
      """

      {:ok, _result} =
        Connection.query(insert_grants, [
          Ecto.UUID.dump!("00000000-0000-0000-0000-0000000000b1"),
          Ecto.UUID.dump!("00000000-0000-0000-0000-0000000000b2"),
          Ecto.UUID.dump!(user_id),
          Ecto.UUID.dump!("00000000-0000-0000-0000-0000000000c1")
        ])

      rename =
        migration("20260813142237000", [
          %{op: :rename_role, entity_type: MyApp.Task, from: :editor, to: :reviewer, line: 3}
        ])

      apply_pending([rename], model, @context)

      select = """
      SELECT "entity_type"::text, "role"::text
      FROM "hologram_data"."hologram_role_grant"
      ORDER BY "entity_type"::text
      """

      {:ok, %{rows: rows}} = Connection.query(select)

      assert rows == [["MyApp.Other", "editor"], ["MyApp.Task", "reviewer"]]
    end

    test "drops two related entity types whatever their table names sort like" do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Author, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
          %{
            op: :add_relationship,
            entity_type: MyApp.Task,
            name: :author,
            type: MyApp.Author,
            opts: [],
            line: 5
          }
        ])

      model = apply_pending([create], Model.empty(), @context)

      # "my_app_author" sorts first, so it is dropped first - which PostgreSQL refuses while
      # my_app_task's foreign key still references it. The names decide the drop order, so
      # they must not decide whether the file applies.
      drop =
        migration("20260813142237000", [
          %{op: :delete_entity_type, entity_type: MyApp.Author, line: 3},
          %{op: :delete_entity_type, entity_type: MyApp.Task, line: 4}
        ])

      apply_pending([drop], model, @context)

      assert table_columns("my_app_author") == []
      assert table_columns("my_app_task") == []
    end

    test "drops the user entity type together with its grant store" do
      # "acme_user" sorts before "hologram_role_grant", so the user entity table is dropped
      # while the store's two references to it still stand - the same collision the entity
      # pair above hits, reached through the store nothing declares.
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: Acme.User, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.Other, line: 4},
          %{op: :add_role, entity_type: MyApp.Other, name: :editor, opts: [], line: 5},
          %{op: :set_user_entity_type, entity_type: Acme.User, line: 6}
        ])

      model = apply_pending([create], Model.empty(), @context)

      user_id = "00000000-0000-0000-0000-0000000000a1"

      insert_user = """
      INSERT INTO "hologram_data"."acme_user" ("id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ($1, '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
      """

      {:ok, _result} = Connection.query(insert_user, [Ecto.UUID.dump!(user_id)])

      insert_grant = """
      INSERT INTO "hologram_data"."hologram_role_grant"
        ("id", "user_id", "role", "entity_type", "entity_id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ($1, $2, 'editor', 'MyApp.Other', $3,
              '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
      """

      {:ok, _result} =
        Connection.query(insert_grant, [
          Ecto.UUID.dump!("00000000-0000-0000-0000-0000000000b1"),
          Ecto.UUID.dump!(user_id),
          Ecto.UUID.dump!("00000000-0000-0000-0000-0000000000c1")
        ])

      drop =
        migration("20260813142237000", [
          %{op: :delete_role_grants, line: 3},
          %{op: :delete_entity_type, entity_type: Acme.User, line: 4}
        ])

      apply_pending([drop], model, @context)

      assert table_columns("acme_user") == []
      assert table_columns("hologram_role_grant") == []

      assert table_columns("my_app_other") == [
               "$revisions",
               "created_at",
               "id",
               "server_created_at",
               "server_created_seq",
               "server_updated_at",
               "server_updated_seq",
               "updated_at"
             ]
    end

    test "skips the migrations another applier already recorded" do
      migrations = [
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3}
        ])
      ]

      apply_pending(migrations, Model.empty(), @context)
      schema_after_first = Introspection.schema()

      apply_pending(migrations, Model.empty(), @context)

      assert Introspection.schema() == schema_after_first
      assert applied_versions() == MapSet.new(["20260813091522000"])
    end

    test "renames a companion with its attribute and passes the drift check" do
      create =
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
        ])

      model = apply_pending([create], Model.empty(), @context)

      insert_task_rows([~s('Zoe')], "title")

      # The key is seeded as a write through the entity path would leave it - what the
      # rename must carry over is an existing key, not a refilled one.
      {:ok, _result} =
        Connection.query(~s(UPDATE "hologram_data"."my_app_task" SET "title_$sort" = 'zoe'))

      rename =
        migration("20260813142237000", [
          %{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :name, line: 3}
        ])

      post_model = apply_pending([rename], model, @context)

      assert task_rows(~s("name", "name_$sort")) == [["Zoe", "zoe"]]
      assert check_drift!(Mapper.derive_from_model!(post_model)) == :ok
    end

    test "renames a unique attribute's index with it and passes the drift check" do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            type: :string,
            opts: [optional: true, unique: true],
            line: 4
          }
        ])

      model = apply_pending([create], Model.empty(), @context)

      rename =
        migration("20260813142237000", [
          %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 3}
        ])

      post_model = apply_pending([rename], model, @context)

      assert check_drift!(Mapper.derive_from_model!(post_model)) == :ok
    end

    test "changes an enum attribute to a string over existing rows" do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :status,
            type: :enum,
            opts: [values: [:done, :todo], optional: true],
            line: 4
          }
        ])

      model = apply_pending([create], Model.empty(), @context)

      insert_task_rows([~s('todo')], "status")

      update =
        migration("20260813142237000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :status,
            changes: [type: :string],
            line: 3
          }
        ])

      post_model = apply_pending([update], model, @context)

      assert task_rows(~s("status", "status_$sort")) == [["todo", SortKey.compute("todo")]]
      assert check_drift!(Mapper.derive_from_model!(post_model)) == :ok
    end

    # MyApp.Task.item_status and MyApp.TaskItem.status derive one enum type name.
    for {label, order} <- [{"below", :converter_first}, {"above", :taker_first}] do
      test "gives a converted enum's type name to a new attribute written #{label} it" do
        create =
          migration("20260813091522000", [
            %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
            %{
              op: :add_attribute,
              entity_type: MyApp.Task,
              name: :item_status,
              type: :enum,
              opts: [values: [:a, :b], optional: true],
              line: 4
            }
          ])

        model = apply_pending([create], Model.empty(), @context)

        insert_task_rows([~s('a')], "item_status")

        converter = %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :item_status,
          changes: [type: :string],
          line: 3
        }

        taker = [
          %{op: :create_entity_type, entity_type: MyApp.TaskItem, line: 4},
          %{
            op: :add_attribute,
            entity_type: MyApp.TaskItem,
            name: :status,
            type: :enum,
            opts: [values: [:x, :y], optional: true],
            line: 5
          }
        ]

        ops =
          if unquote(order) == :converter_first,
            do: [converter | taker],
            else: Enum.concat(taker, [converter])

        post_model = apply_pending([migration("20260813142237000", ops)], model, @context)

        assert task_rows(~s("item_status")) == [["a"]]
        assert check_drift!(Mapper.derive_from_model!(post_model)) == :ok
      end
    end

    test "leaves the earlier files applied when a later one refuses" do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :title,
            type: :string,
            opts: [optional: true],
            line: 4
          }
        ])

      model = apply_pending([create], Model.empty(), @context)

      insert = """
      INSERT INTO "hologram_data"."my_app_task" ("id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ('00000000-0000-0000-0000-000000000002',
              '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
      """

      {:ok, _result} = Connection.query(insert)

      # The existing row holds no title, so requiring one has nothing to give it.
      refused =
        migration("20260813142237000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :title,
            changes: [optional: false],
            line: 3
          }
        ])

      assert_raise RuntimeError, fn -> apply_pending([refused], model, @context) end

      assert applied_versions() == MapSet.new(["20260813091522000"])
      assert "title" in table_columns("my_app_task")

      assert recorded_models() == %{
               Model.digest(model) => %{hologram_version: "0.5.0", model: model}
             }
    end

    test "moves a row's revision to the new name when an attribute is renamed" do
      create =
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
        ])

      model = apply_pending([create], Model.empty(), @context)

      insert_task_rows([~s('Zoe')], "title")
      seed_task_revisions(~s({"title": 5}))

      rename =
        migration("20260813142237000", [
          %{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :name, line: 3}
        ])

      apply_pending([rename], model, @context)

      assert task_revisions() == %{"name" => 5}
    end

    test "moves a row's revision to the new reference column when a to-one is renamed" do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_relationship,
            entity_type: MyApp.Task,
            name: :parent,
            type: MyApp.Task,
            opts: [optional: true],
            line: 4
          }
        ])

      model = apply_pending([create], Model.empty(), @context)

      insert_task_rows(["NULL"], "parent_id")
      seed_task_revisions(~s({"parent_id": 4}))

      rename =
        migration("20260813142237000", [
          %{
            op: :rename_relationship,
            entity_type: MyApp.Task,
            from: :parent,
            to: :container,
            line: 3
          }
        ])

      apply_pending([rename], model, @context)

      assert task_revisions() == %{"container_id" => 4}
    end

    test "removes a row's revision of a deleted attribute and keeps the others" do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :title,
            type: :string,
            opts: [],
            line: 4
          },
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :note,
            type: :string,
            opts: [optional: true],
            line: 5
          }
        ])

      model = apply_pending([create], Model.empty(), @context)

      insert_task_rows([~s('Zoe')], "title")
      seed_task_revisions(~s({"note": 2, "title": 5}))

      delete =
        migration("20260813142237000", [
          %{op: :delete_attribute, entity_type: MyApp.Task, name: :note, line: 3}
        ])

      apply_pending([delete], model, @context)

      assert task_revisions() == %{"title" => 5}
    end

    test "starts an attribute deleted and added again under its name from no revision" do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :note,
            type: :string,
            opts: [optional: true],
            line: 4
          }
        ])

      model = apply_pending([create], Model.empty(), @context)

      insert_task_rows([~s('old')], "note")
      seed_task_revisions(~s({"note": 2}))

      replace =
        migration("20260813142237000", [
          %{op: :delete_attribute, entity_type: MyApp.Task, name: :note, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :note,
            type: :string,
            opts: [optional: true],
            line: 4
          }
        ])

      apply_pending([replace], model, @context)

      assert task_revisions() == %{}
    end

    test "gives the oplog the entity types of every file, the ones a later file renames or deletes too" do
      create =
        migration("20260813091522", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.Draft, line: 4}
        ])

      rename =
        migration("20260813142237", [
          %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Todo, line: 3},
          %{op: :delete_entity_type, entity_type: MyApp.Draft, line: 4}
        ])

      model = apply_pending([create, rename], Model.empty(), @context)

      assert oplog_entity_types() == ["MyApp.Draft", "MyApp.Task", "MyApp.Todo"]

      apply_pending([], model, @context)

      assert oplog_entity_types() == ["MyApp.Draft", "MyApp.Task", "MyApp.Todo"]
    end

    test "keeps the oplog's entity types and adds a later run's after them" do
      create =
        migration("20260813091522", [%{op: :create_entity_type, entity_type: MyApp.Task, line: 3}])

      model = apply_pending([create], Model.empty(), @context)

      add =
        migration("20260813142237", [
          %{op: :create_entity_type, entity_type: MyApp.Draft, line: 3}
        ])

      apply_pending([add], model, @context)

      assert oplog_entity_types() == ["MyApp.Task", "MyApp.Draft"]
    end
  end

  describe "apply_pending/3 tail" do
    setup do
      ensure_managed!(@context)
      :ok
    end

    test "refuses a file whose unique index would meet duplicate rows" do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            type: :string,
            opts: [optional: true],
            line: 4
          }
        ])

      model = apply_pending([create], Model.empty(), @context)

      insert = """
      INSERT INTO "hologram_data"."my_app_task" ("id", "slug", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ('00000000-0000-0000-0000-000000000003', 'taken',
              '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}'),
             ('00000000-0000-0000-0000-000000000004', 'taken',
              '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
      """

      {:ok, _result} = Connection.query(insert)

      refused =
        migration("20260813091523000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [unique: true],
            line: 3
          }
        ])

      expected_msg =
        ~s{found 1 duplicate key in "my_app_task" over ("slug") - } <>
          "a unique index cannot be built while rows repeat a key - " <>
          "update the rows or drop the unique declaration"

      assert_error RuntimeError, expected_msg, fn ->
        apply_pending([refused], model, @context)
      end

      assert applied_versions() == MapSet.new(["20260813091522000"])
    end

    # What another node leaves in the window between a file's commit and its tail: the index the
    # tail is about to build, already standing and valid. The tail builds nothing over it and drops
    # nothing - the same index, by its oid, stands after. A unique attribute's, since migrations
    # build the model's indexes alone, and declared by a later file, so that its table stands and the
    # build goes to the tail.
    test "leaves a valid index of the same name alone" do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            type: :string,
            opts: [optional: true],
            line: 4
          }
        ])

      unique =
        migration("20260813091523000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [unique: true],
            line: 3
          }
        ])

      model = apply_pending([create], Model.empty(), @context)

      index = "my_app_task_slug_$uidx"

      {:ok, _result} =
        Connection.query(
          ~s{CREATE UNIQUE INDEX "#{index}" ON "hologram_data"."my_app_task" ("slug")}
        )

      oid = index_oid(index)

      apply_pending([unique], model, @context)

      built_check = DDL.built_index_check_statement(index)
      {:ok, %{rows: [[built]]}} = Connection.query(built_check)

      assert built == 1
      assert index_oid(index) == oid
    end

    # The file's own add puts the column and its fill in place before the tail is checked,
    # so the check has to read the schema the file produced: against the one the file
    # started from, the column is absent and the check would answer zero.
    test "refuses a file whose backfill repeats across a new unique column" do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            type: :string,
            opts: [optional: true],
            line: 4
          }
        ])

      model = apply_pending([create], Model.empty(), @context)
      insert_task_rows(["'a'", "'b'"], "slug")

      refused =
        migration("20260813091523000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :key,
            type: :string,
            opts: [backfill: "taken", unique: true],
            line: 3
          }
        ])

      expected_msg =
        ~s{found 1 duplicate key in "my_app_task" over ("key") - } <>
          "a unique index cannot be built while rows repeat a key - " <>
          "update the rows or drop the unique declaration"

      assert_error RuntimeError, expected_msg, fn ->
        apply_pending([refused], model, @context)
      end

      assert applied_versions() == MapSet.new(["20260813091522000"])
      refute "key" in table_columns("my_app_task")
    end
  end

  describe "apply_pending/3, an entity type deleted and created again" do
    setup do
      ensure_managed!(@context)

      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :title,
            type: :string,
            opts: [optional: true],
            line: 4
          },
          %{op: :create_entity_type, entity_type: MyApp.Other, line: 5}
        ])

      model = apply_pending([create], Model.empty(), @context)
      insert_task_rows(["'a'", "'b'"], "title")

      %{model: model}
    end

    test "leaves the recreated entity type with no rows", %{model: model} do
      recreate =
        migration("20260813091523000", [
          %{op: :delete_entity_type, entity_type: MyApp.Task, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :code,
            type: :integer,
            opts: [optional: true],
            line: 5
          }
        ])

      apply_pending([recreate], model, @context)

      assert task_rows(~s("id")) == []

      columns = table_columns("my_app_task")

      assert "code" in columns
      refute "title" in columns
    end

    test "adds a required attribute to the recreated entity type without a value for the old rows",
         %{model: model} do
      recreate =
        migration("20260813091523000", [
          %{op: :delete_entity_type, entity_type: MyApp.Task, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :code,
            type: :integer,
            opts: [],
            line: 5
          }
        ])

      apply_pending([recreate], model, @context)

      assert task_rows(~s("id")) == []
    end

    test "leaves no rows with a rename between the delete and the create", %{model: model} do
      recreate =
        migration("20260813091523000", [
          %{op: :delete_entity_type, entity_type: MyApp.Task, line: 3},
          %{op: :rename_entity_type, from: MyApp.Other, to: MyApp.Job, line: 4},
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 5},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :code,
            type: :integer,
            opts: [],
            line: 6
          }
        ])

      apply_pending([recreate], model, @context)

      assert task_rows(~s("id")) == []
    end
  end

  describe "applied_versions/0" do
    test "returns the recorded versions" do
      ensure_managed!(@context)

      for version <- ["20260813091522000", "20260813142237000"] do
        record_applied(migration(version, []), @applied_at, "0.5.0", Model.empty())
      end

      assert applied_versions() == MapSet.new(["20260813091522000", "20260813142237000"])
    end

    test "returns a version with its leading zeros" do
      ensure_managed!(@context)

      migration = migration("00000000000000001", [])
      record_applied(migration, @applied_at, "0.5.0", Model.empty())

      assert {:ok, %{rows: [[1]]}} =
               Connection.query(~s(SELECT "version" FROM "hologram_system"."migration"))

      assert applied_versions() == MapSet.new(["00000000000000001"])
      assert pending([migration], applied_versions()) == []
    end

    test "returns an empty set for a freshly claimed database" do
      ensure_managed!(@context)

      assert applied_versions() == MapSet.new()
    end
  end

  describe "check_covered!/2" do
    test "passes a history that produces the model" do
      migrations = [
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
        ])
      ]

      model = %{
        Model.empty()
        | entity_types: %{
            MyApp.Task => %{
              attributes: [{:title, :string, []}],
              relationships: [],
              roles: [],
              uniques: []
            }
          },
          roles: [],
          user_entity_type: nil
      }

      assert check_covered!(migrations, model) == :ok
    end

    test "raises naming each unanswered resolve! op of the history" do
      migrations = [
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 4}
        ]),
        migration("20260813142237000", [
          %{
            op: :resolve!,
            entity_type: MyApp.Task,
            kind: :fill,
            payload: [attributes: [:title]],
            line: 5
          }
        ])
      ]

      model = %{
        Model.empty()
        | entity_types: %{
            MyApp.Task => %{attributes: [{:title, :string, []}], relationships: [], roles: []}
          },
          roles: [],
          user_entity_type: nil
      }

      expected_msg =
        normalize_newlines("""
        the migrations have unanswered questions:
          app/migrations/20260813142237000.ex:5 - :fill
        Write the ops that express what happened, delete the resolve! lines, then run mix holo.gen.migration.\
        """)

      assert_error RuntimeError, expected_msg, fn -> check_covered!(migrations, model) end
    end

    test "raises when model changes have no migration" do
      migrations = [
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3}
        ])
      ]

      model = %{
        Model.empty()
        | entity_types: %{
            MyApp.Comment => %{attributes: [], relationships: [], roles: [], uniques: []},
            MyApp.Task => %{attributes: [], relationships: [], roles: [], uniques: []}
          },
          roles: [{MyApp.Roles.Admin, []}],
          user_entity_type: nil
      }

      expected_msg =
        "migration history does not produce this data model - " <>
          "2 data model changes have no migration (MyApp.Comment, MyApp.Roles.Admin) - " <>
          "run mix holo.gen.migration"

      assert_error RuntimeError, expected_msg, fn -> check_covered!(migrations, model) end
    end

    test "raises naming the user entity type when it is the only change without a migration" do
      migrations = [
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3}
        ])
      ]

      # Adding user: true to an entity and not generating the migration leaves every
      # entity and role covered, so the user entity type is the whole of what is missing.
      model = %{
        Model.empty()
        | entity_types: %{
            MyApp.Task => %{attributes: [], relationships: [], roles: [], uniques: []}
          },
          roles: [],
          user_entity_type: MyApp.Task
      }

      expected_msg =
        "migration history does not produce this data model - " <>
          "1 data model change has no migration (the user entity type) - " <>
          "run mix holo.gen.migration"

      assert_error RuntimeError, expected_msg, fn -> check_covered!(migrations, model) end
    end

    test "raises naming the user entity type alongside the entities and roles it accompanies" do
      migrations = [
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3}
        ])
      ]

      model = %{
        Model.empty()
        | entity_types: %{
            MyApp.Comment => %{attributes: [], relationships: [], roles: [], uniques: []},
            MyApp.Task => %{attributes: [], relationships: [], roles: [], uniques: []}
          },
          roles: [],
          user_entity_type: MyApp.Task
      }

      expected_msg =
        "migration history does not produce this data model - " <>
          "2 data model changes have no migration (MyApp.Comment, the user entity " <>
          "type) - run mix holo.gen.migration"

      assert_error RuntimeError, expected_msg, fn -> check_covered!(migrations, model) end
    end
  end

  describe "covered?/2" do
    test "true for a history that produces the model" do
      migrations = [
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3}
        ])
      ]

      model = %{
        Model.empty()
        | entity_types: %{
            MyApp.Task => %{attributes: [], relationships: [], roles: [], uniques: []}
          }
      }

      assert covered?(migrations, model)
    end

    test "false for a history that doesn't produce the model" do
      migrations = [
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3}
        ])
      ]

      refute covered?(migrations, Model.empty())
    end
  end

  describe "check_drift!/1" do
    setup do
      ensure_managed!(@context)

      migrations = [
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
        ])
      ]

      model = apply_pending(migrations, Model.empty(), @context)

      [mapping: Mapper.derive_from_model!(model)]
    end

    test "passes a database exactly matching the model", %{mapping: mapping} do
      assert check_drift!(mapping) == :ok
    end

    test "refuses a hand-added object", %{mapping: mapping} do
      create_index =
        ~s{CREATE INDEX "task_title_hotfix" ON "hologram_data"."my_app_task" ("title")}

      {:ok, _result} = Connection.query(create_index)

      expected_msg =
        normalize_newlines("""
        schema drift detected - the database does not match the data model:
          * index "task_title_hotfix" is not derived from the data model
        hologram_data is derived from the data model - restore what is missing, remove what was added by hand, or express the change as a migration\
        """)

      assert_error RuntimeError, expected_msg, fn -> check_drift!(mapping) end
    end

    test "refuses a hand-dropped object", %{mapping: mapping} do
      drop_column = ~s(ALTER TABLE "hologram_data"."my_app_task" DROP COLUMN "title")
      {:ok, _result} = Connection.query(drop_column)

      expected_msg =
        normalize_newlines("""
        schema drift detected - the database does not match the data model:
          * column "title" on table "my_app_task" declared by the data model is missing
        hologram_data is derived from the data model - restore what is missing, remove what was added by hand, or express the change as a migration\
        """)

      assert_error RuntimeError, expected_msg, fn -> check_drift!(mapping) end
    end

    test "refuses a missing sort-key companion", %{mapping: mapping} do
      drop_column = ~s{ALTER TABLE "hologram_data"."my_app_task" DROP COLUMN "title_$sort"}

      {:ok, _result} = Connection.query(drop_column)

      expected_msg =
        normalize_newlines("""
        schema drift detected - the database does not match the data model:
          * column "title_$sort" on table "my_app_task" declared by the data model is missing
        hologram_data is derived from the data model - restore what is missing, remove what was added by hand, or express the change as a migration\
        """)

      assert_error RuntimeError, expected_msg, fn -> check_drift!(mapping) end
    end
  end

  describe "describe_difference/1" do
    test "describes a renamed index" do
      op = %{op: :rename_index, table: "task", from: "task_old_$idx", to: "task_new_$idx"}

      assert describe_difference(op) ==
               ~s(index "task_old_$idx" on table "task" is named outside the derived scheme - the data model derives "task_new_$idx")
    end

    test "describes an index nothing derives with the ways it isn't plain" do
      op = %{op: :drop_index, index: "task_project_id_$idx", non_plain: [:include, :predicate]}

      assert describe_difference(op) ==
               ~s|index "task_project_id_$idx" is not derived from the data model (it has INCLUDE columns, a predicate)|
    end

    test "describes a renamed enum type" do
      op = %{op: :rename_enum_type, from: "task_old_$enum", to: "task_status_$enum"}

      assert describe_difference(op) ==
               ~s(enum type "task_old_$enum" is named outside the derived scheme - the data model derives "task_status_$enum")
    end

    test "describes a renamed table" do
      op = %{op: :rename_table, from: "task_tags_$join", to: "task_labels_$join"}

      assert describe_difference(op) ==
               ~s(table "task_tags_$join" is named outside the derived scheme - the data model derives "task_labels_$join")
    end

    test "describes a missing foreign key" do
      op = %{op: :add_foreign_key, table: "task", constraint: "task_project_id_$fkey"}

      assert describe_difference(op) ==
               ~s(constraint "task_project_id_$fkey" on table "task" declared by the data model is missing)
    end

    test "describes a missing enum type" do
      op = %{op: :create_enum_type, enum_type: "task_status_$enum"}

      assert describe_difference(op) ==
               ~s(enum type "task_status_$enum" declared by the data model is missing)
    end

    test "describes a missing table" do
      op = %{op: :create_table, table: "task"}

      assert describe_difference(op) == ~s(table "task" declared by the data model is missing)
    end

    test "describes an enum type nothing derives" do
      op = %{op: :drop_enum_type, enum_type: "task_rogue_$enum"}

      assert describe_difference(op) ==
               ~s(enum type "task_rogue_$enum" is not derived from the data model)
    end

    test "describes a foreign key nothing derives" do
      op = %{op: :drop_foreign_key, table: "task", constraint: "task_rogue_fkey"}

      assert describe_difference(op) ==
               ~s(constraint "task_rogue_fkey" on table "task" is not derived from the data model)
    end

    test "describes a table nothing derives" do
      op = %{op: :drop_table, table: "rogue"}

      assert describe_difference(op) == ~s(table "rogue" is not derived from the data model)
    end
  end

  describe "ensure_managed!/1" do
    test "claims a virgin database for migrations" do
      assert ensure_managed!(Map.put(@context, :system_upgrades, [])) == :claimed

      assert SchemaReconciler.read_marker() == %{
               otp_app: "hologram",
               env: "test",
               managed_by: "migrations",
               system_schema_version: 1
             }

      assert applied_versions() == MapSet.new()
    end

    test "claims a virgin database at the running layout" do
      ensure_managed!(Map.put(@context, :system_upgrades, [{2, []}, {3, []}]))

      assert SchemaReconciler.read_marker().system_schema_version == 3
    end

    test "returns :managed when the marker matches the context" do
      ensure_managed!(@context)

      assert ensure_managed!(@context) == :managed
    end

    test "raises for system tables at a newer layout than the running one" do
      claim_as("migrations")

      {:ok, _result} =
        Connection.query(~s(UPDATE "hologram_system"."database" SET "system_schema_version" = 3))

      expected_msg =
        "the configured database's system tables are at layout version 3, from a newer " <>
          "Hologram - this Hologram knows layout versions up to 2 - upgrade Hologram or " <>
          "point the config at another database"

      assert_error RuntimeError, expected_msg, fn ->
        ensure_managed!(Map.put(@context, :system_upgrades, [{2, []}]))
      end
    end

    test "raises for another app ahead of a newer layout" do
      claim_as("migrations")

      {:ok, _result} =
        Connection.query(~s(UPDATE "hologram_system"."database" SET "system_schema_version" = 3))

      expected_msg =
        "the configured database belongs to app \"hologram\" - " <>
          "the current app is \"other_app\" - point the config at the right database"

      assert_error RuntimeError, expected_msg, fn ->
        @context
        |> Map.merge(%{otp_app: "other_app", system_upgrades: [{2, []}]})
        |> ensure_managed!()
      end
    end

    test "raises for Hologram schemas without a marker" do
      claim_as("migrations")
      {:ok, _result} = Connection.query(~s(DELETE FROM "hologram_system"."database"))

      expected_msg =
        "the configured database contains Hologram schemas but no managed-database " <>
          "marker - it is not managed by migrations - drop the " <>
          ~s("hologram_system" and "hologram_data" schemas or point the config ) <>
          "at another database"

      assert_error RuntimeError, expected_msg, fn -> ensure_managed!(@context) end
    end

    test "raises for Hologram schemas without a marker table" do
      claim_as("migrations")
      {:ok, _result} = Connection.query(~s(DROP TABLE "hologram_system"."database"))

      expected_msg =
        "the configured database contains Hologram schemas but no managed-database " <>
          "marker - it is not managed by migrations - drop the " <>
          ~s("hologram_system" and "hologram_data" schemas or point the config ) <>
          "at another database"

      assert_error RuntimeError, expected_msg, fn -> ensure_managed!(@context) end
    end

    test "raises for a database belonging to another app" do
      claim_as("migrations")

      expected_msg =
        "the configured database belongs to app \"hologram\" - " <>
          "the current app is \"other_app\" - point the config at the right database"

      assert_error RuntimeError, expected_msg, fn ->
        ensure_managed!(%{@context | otp_app: "other_app"})
      end
    end

    test "raises for a database belonging to another env" do
      claim_as("migrations")

      expected_msg =
        "the configured database belongs to the \"test\" env - " <>
          "the current env is \"prod\" - the config points at another env's database"

      assert_error RuntimeError, expected_msg, fn ->
        ensure_managed!(%{@context | env: "prod"})
      end
    end

    test "raises for a database managed by schema reconciliation" do
      claim_as("reconciliation")

      expected_msg =
        "the configured database is managed by schema reconciliation, which builds test " <>
          "databases from the data model - migrations never apply to one - " <>
          "point the config at a database of this environment"

      assert_error RuntimeError, expected_msg, fn -> ensure_managed!(@context) end
    end

    test "says a rebuild is needed in dev for a database managed by schema reconciliation" do
      claim_as("reconciliation", "dev")

      assert ensure_managed!(%{@context | env: "dev"}) == :rebuild_needed
    end
  end

  describe "pending/2" do
    test "returns the migrations the database has not applied, in their order" do
      migrations = [
        %{version: "20260813091522000", path: "app/migrations/20260813091522000.ex", ops: []},
        %{version: "20260813142237000", path: "app/migrations/20260813142237000.ex", ops: []},
        %{version: "20260814080000000", path: "app/migrations/20260814080000000.ex", ops: []}
      ]

      applied = MapSet.new(["20260813091522000"])

      assert pending(migrations, applied) == [
               %{
                 version: "20260813142237000",
                 path: "app/migrations/20260813142237000.ex",
                 ops: []
               },
               %{
                 version: "20260814080000000",
                 path: "app/migrations/20260814080000000.ex",
                 ops: []
               }
             ]
    end

    test "returns an empty list when every migration is applied" do
      migrations = [
        %{version: "20260813091522000", path: "app/migrations/20260813091522000.ex", ops: []}
      ]

      assert pending(migrations, MapSet.new(["20260813091522000"])) == []
    end
  end

  describe "repair_indexes/1" do
    setup do
      ensure_managed!(@context)

      migrations = [
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.User, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
          %{
            op: :add_relationship,
            entity_type: MyApp.Task,
            name: :author,
            type: MyApp.User,
            opts: [],
            line: 5
          }
        ])
      ]

      model = apply_pending(migrations, Model.empty(), @context)

      [mapping: Mapper.derive_from_model!(model)]
    end

    # No index plan: these apply files without a boot, and the plan's indexes are its own to build.
    test "passes a database carrying every index the model derives", %{mapping: mapping} do
      assert repair_indexes(mapping) == :ok
    end

    test "leaves a table the database does not have to the drift check", %{mapping: mapping} do
      {:ok, _result} = Connection.query(~s{DROP TABLE "hologram_data"."my_app_task"})

      # Its indexes went with it. Creating them here would raise a relation error before
      # check_drift!/1 reports the missing table, which is the cause worth naming.
      assert repair_indexes(mapping) == :ok
    end
  end

  describe "run/3" do
    test "refuses an uncovered model before changing the database" do
      migrations = []

      model = %{
        Model.empty()
        | entity_types: %{
            MyApp.Task => %{attributes: [], relationships: [], roles: [], uniques: []}
          },
          roles: [],
          user_entity_type: nil
      }

      assert_raise RuntimeError, fn -> run(migrations, model, @context) end

      # The check ran before the guard: nothing was claimed.
      statement = """
      SELECT nspname
      FROM pg_catalog.pg_namespace
      WHERE nspname IN ('hologram_data', 'hologram_system')
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == []
    end
  end

  describe "record_applied/4" do
    test "records the migration as it ran, and the model it produces" do
      ensure_managed!(@context)

      migration =
        "20260813091522000"
        |> migration([%{op: :create_entity_type, entity_type: MyApp.Task, line: 4}])
        |> Map.put(:source_code, "the file's text")

      post_model = Model.fold(Model.empty(), migration.ops)
      data_model_digest = Model.digest(post_model)

      assert record_applied(migration, @applied_at, "0.6.0", post_model) == :ok

      assert ModelHistory.fetch_migrations() == [
               %{
                 applied_at: @applied_at,
                 data_model_digest: data_model_digest,
                 hologram_version: "0.6.0",
                 ops: migration.ops,
                 source_code: "the file's text",
                 version: "20260813091522000"
               }
             ]

      assert recorded_models() == %{
               data_model_digest => %{hologram_version: "0.6.0", model: post_model}
             }
    end

    test "stores the digest as the bytes of its hex text" do
      ensure_managed!(@context)

      record_applied(migration("20260813091522000", []), @applied_at, "0.5.0", Model.empty())

      statement = """
      SELECT "data_model_digest", encode("data_model_digest", 'hex')
      FROM "hologram_system"."migration"
      """

      {:ok, %{rows: [[bytes, hex]]}} = Connection.query(statement)

      assert byte_size(bytes) == 16
      assert hex == Model.digest(Model.empty())
    end

    test "records no source code for a migration carrying none" do
      ensure_managed!(@context)

      migration = migration("20260813091522000", [])

      assert record_applied(migration, @applied_at, "0.5.0", Model.empty()) == :ok
      assert [%{source_code: nil}] = ModelHistory.fetch_migrations()

      assert {:ok, %{rows: [[nil]]}} =
               Connection.query(~s(SELECT "source_code" FROM "hologram_system"."migration"))
    end
  end
end
