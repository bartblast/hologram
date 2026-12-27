defmodule Hologram.DB.SchemaReconcilerTest do
  # async: false - the sandbox isolates data, not locks: DDL on shared relations
  # takes AccessExclusiveLock, which deadlocks with row locks that concurrent
  # sandboxed tests hold until rollback.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.DB.SchemaReconciler

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.IndexPlan
  alias Hologram.DB.Introspection
  alias Hologram.DB.Mapper
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.Oplog
  alias Hologram.DB.Schema
  alias Hologram.DB.SortKey
  alias Hologram.Entity.Model
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module19
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module26
  alias Hologram.Test.Fixtures.Entity.Module27
  alias Hologram.Test.Fixtures.Entity.Module3
  alias Hologram.Test.Fixtures.Entity.Module4
  alias Hologram.Test.Fixtures.Entity.Module52
  alias Hologram.Test.Fixtures.Entity.Module68
  alias Hologram.Test.Fixtures.Role

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  @marker %{
    otp_app: "hologram",
    env: "test",
    managed_by: "reconciliation",
    system_schema_version: 1
  }

  @module2_table ~s("hologram_data"."test_fixtures_entity_module2")

  @module4_table ~s("hologram_data"."test_fixtures_entity_module4")

  @not_managed_msg "the configured database contains Hologram schemas but no " <>
                     "managed-database marker - it is not managed by schema " <>
                     "reconciliation - drop the \"hologram_system\" and " <>
                     "\"hologram_data\" schemas or point the config at another database"

  # Upgrade steps standing in for a later release's: the first creates a table in hologram_system,
  # which fails if it runs again, and the second changes it, which fails if the first never ran.
  @create_probe_step {2, [~s{CREATE TABLE "hologram_system"."upgrade_probe" ("id" integer)}]}

  @alter_probe_step {3,
                     [~s{ALTER TABLE "hologram_system"."upgrade_probe" ADD COLUMN "note" text}]}

  # An index step standing in for a later release's, on the table the create step makes.
  @index_probe_step {3,
                     {:index,
                      %{table: "upgrade_probe", name: "upgrade_probe_id_$idx", columns: ["id"]}}}

  defp drop_hologram_schemas do
    {:ok, _result} = Connection.query(~s(DROP SCHEMA "hologram_system" CASCADE))
    {:ok, _result} = Connection.query(~s(DROP SCHEMA "hologram_data" CASCADE))
  end

  # The given SQL values as a row of the registry: kind, table name and name.
  defp insert_registry_row(values) do
    Connection.query("""
    INSERT INTO "hologram_system"."reconciled_schema_object" ("kind", "table_name", "name")
    VALUES (#{values})
    """)
  end

  # Inserts a batch with the given columns, spelled as SQL, beside the ones every batch has.
  defp insert_write_batch_row(columns) do
    names = Enum.map_join(columns, fn {name, _value} -> ~s(, "#{name}") end)
    values = Enum.map_join(columns, fn {_name, value} -> ", #{value}" end)

    Connection.query("""
    INSERT INTO "hologram_system"."write_batch"
      ("id", "processed_at", "replica_id", "seq", "data_model_digest"#{names})
    VALUES (gen_random_uuid(), now(), gen_random_uuid(), 1, '\\x00'#{values})
    """)
  end

  defp insert_module2_row(b_value, c_value) do
    statement = """
    INSERT INTO "hologram_data"."test_fixtures_entity_module2"
      ("id", "a", "b", "c", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
    VALUES ('00000000-0000-0000-0000-000000000001', TRUE, #{b_value}, #{c_value},
            '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
    """

    {:ok, _result} = Connection.query(statement)
  end

  # The grant store is derived into every mapping - dropped here so a run converges
  # exactly the entity types the test names (its user references would otherwise point
  # at a table outside the mapping). Tests converging the store itself use
  # reconcile_context_with_grant_store/1.
  # The indexes the database holds over Module27's channel reference, by name.
  defp channel_indexes do
    indexes = Introspection.schema().tables["test_fixtures_entity_module27"].indexes

    Map.filter(indexes, fn {_name, index} -> index.columns == ["channel_id"] end)
  end

  defp insert_module2_rows(c_values) do
    c_values
    |> Enum.with_index(1)
    |> Enum.each(fn {c_value, index} ->
      statement = """
      INSERT INTO "hologram_data"."test_fixtures_entity_module2"
        ("id", "a", "b", "c", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ('00000000-0000-0000-0000-00000000000#{index}', TRUE, NULL, '#{c_value}',
              '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
      """

      {:ok, _result} = Connection.query(statement)
    end)
  end

  defp module2_sort_pairs do
    select_statement =
      ~s(SELECT "c", "c_$sort" FROM "hologram_data"."test_fixtures_entity_module2" ) <>
        ~s(ORDER BY "c_$sort")

    {:ok, %{rows: rows}} = Connection.query(select_statement)

    rows
  end

  # Module27's mapping as it would stand if its channel reference were not unique: no unique index,
  # so the index plan gives the reference column its plain one.
  defp non_unique_channel_context do
    [Module26, Module27]
    |> reconcile_context()
    |> update_mapping_indexes(Module27, fn indexes ->
      Map.delete(indexes, "test_fixtures_entity_module27_channel_id_$uidx")
    end)
  end

  # An index standing under another name, as an older naming rule left it - registered under
  # that name too unless the test wants it unknown.
  defp rename_index_by_hand(table, from, to, registered?) do
    {:ok, _result} =
      Connection.query(
        ~s(ALTER INDEX "hologram_data".#{Mapper.quote_identifier(from)} RENAME TO #{Mapper.quote_identifier(to)})
      )

    if registered? do
      statement = """
      UPDATE "hologram_system"."reconciled_schema_object" SET "name" = $3
      WHERE "kind" = 'index' AND "table_name" = $1 AND "name" = $2
      """

      {:ok, _result} = Connection.query(statement, [table, from, to])
    else
      statement = """
      DELETE FROM "hologram_system"."reconciled_schema_object"
      WHERE "kind" = 'index' AND "table_name" = $1 AND "name" = $2
      """

      {:ok, _result} = Connection.query(statement, [table, from])
    end
  end

  @module3_join_table "test_fixtures_entity_module3_a_$join"

  # A join table standing under another name, as an older naming rule left it - registered
  # under that name too unless the test wants it unknown. Its constraints and index keep the
  # names the model derives.
  defp rename_join_table_by_hand(to, registered?) do
    {:ok, _result} =
      Connection.query(
        ~s(ALTER TABLE "hologram_data".#{Mapper.quote_identifier(@module3_join_table)} RENAME TO #{Mapper.quote_identifier(to)})
      )

    if registered? do
      {:ok, _result} =
        Connection.query(
          ~s(UPDATE "hologram_system"."reconciled_schema_object" SET "name" = $1 WHERE "kind" = 'table' AND "name" = $2),
          [to, @module3_join_table]
        )

      {:ok, _result} =
        Connection.query(
          ~s(UPDATE "hologram_system"."reconciled_schema_object" SET "table_name" = $1 WHERE "table_name" = $2),
          [to, @module3_join_table]
        )
    else
      {:ok, _result} =
        Connection.query(
          ~s(DELETE FROM "hologram_system"."reconciled_schema_object" WHERE "name" = $1 OR "table_name" = $1),
          [@module3_join_table]
        )
    end
  end

  # One Module3 row linked to one Module2 row through the join table.
  defp insert_module3_link do
    module1_id = "00000000-0000-0000-0000-0000000000a1"
    module3_id = "00000000-0000-0000-0000-0000000000a3"

    {:ok, _result} =
      Connection.query("""
      INSERT INTO "hologram_data"."test_fixtures_entity_module1"
        ("id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ('#{module1_id}', now(), now(), 0, now(), 0, now(), '{}')
      """)

    insert_module2_row("NULL", "'x'")

    {:ok, _result} =
      Connection.query("""
      INSERT INTO "hologram_data"."test_fixtures_entity_module3"
        ("id", "c_id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ('#{module3_id}', '#{module1_id}', now(), now(), 0, now(), 0, now(), '{}')
      """)

    {:ok, _result} =
      Connection.query("""
      INSERT INTO "hologram_data".#{Mapper.quote_identifier(@module3_join_table)}
        ("source_id", "target_id")
      VALUES ('#{module3_id}', '00000000-0000-0000-0000-000000000001')
      """)
  end

  defp insert_module4_row(c_value, b_value \\ "2026-01-01 00:00:00+00") do
    insert_statement = """
    INSERT INTO "hologram_data"."test_fixtures_entity_module4"
      ("id", "a", "b", "c", "d", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
    VALUES ('00000000-0000-0000-0000-000000000001', '2026-01-01', '#{b_value}',
            '#{c_value}', 1.5, '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
    """

    {:ok, _result} = Connection.query(insert_statement)
  end

  # An enum type standing under another name, as an older naming rule left it, and registered
  # under that name.
  defp rename_enum_type_by_hand(from, to) do
    {:ok, _result} =
      Connection.query(
        ~s(ALTER TYPE "hologram_data".#{Mapper.quote_identifier(from)} RENAME TO #{Mapper.quote_identifier(to)})
      )

    {:ok, _result} =
      Connection.query(
        ~s(UPDATE "hologram_system"."reconciled_schema_object" SET "name" = $2 WHERE "kind" = 'enum' AND "name" = $1),
        [from, to]
      )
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

  # The columns of the probe table the upgrade steps above create, none when it doesn't exist.
  defp probe_columns do
    statement = """
    SELECT a.attname
    FROM pg_catalog.pg_attribute a
    JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'hologram_system' AND c.relname = 'upgrade_probe'
      AND a.attnum > 0 AND NOT a.attisdropped
    ORDER BY a.attnum
    """

    {:ok, %{rows: rows}} = Connection.query(statement)

    Enum.map(rows, fn [name] -> name end)
  end

  # A claim at layout 1, whatever steps the running Hologram has - the upgrade tests start there.
  defp reconcile_at_layout_1(entity_types) do
    entity_types
    |> reconcile_context()
    |> Map.put(:system_upgrades, [])
    |> reconcile()
  end

  defp set_system_schema_version(version) do
    statement = ~s(UPDATE "hologram_system"."database" SET "system_schema_version" = $1)
    {:ok, _result} = Connection.query(statement, [version])
  end

  # What a reconciliation converges to: the model's schema with the index plan the context leaves to
  # the reconciler, the framework's own lookups'.
  defp expected_schema(context) do
    Schema.from_mapping(context.mapping, IndexPlan.framework_plan(context.mapping))
  end

  defp reconcile_context(entity_types) do
    mapping =
      entity_types
      |> Mapper.derive!([])
      |> Map.drop([RoleGrant])

    Map.put(@context, :mapping, mapping)
  end

  defp reconcile_context_with_grant_store(entity_types) do
    Map.put(@context, :mapping, Mapper.derive!(entity_types, Reflection.list_roles()))
  end

  defp recorded_model_count do
    {:ok, %{rows: [[count]]}} =
      Connection.query(~s|SELECT count(*) FROM "hologram_system"."data_model"|)

    count
  end

  # Module2's mapping gaining a column "z" with the given default and nullability, and a key
  # over ("c", "z").
  defp key_over_added_column_context(default, null) do
    new_column = %{
      name: "z",
      type: :string,
      sql_type: "text",
      collation: "C",
      enum_values: nil,
      default: default,
      null: null,
      references: nil,
      fk_constraint: nil,
      source: {:attribute, :z}
    }

    [Module2]
    |> reconcile_context()
    |> update_in([:mapping, Module2, :columns], &[new_column | &1])
    |> update_mapping_indexes(Module2, fn indexes ->
      Map.put(indexes, "test_fixtures_entity_module2_c_z_$uidx", %{
        columns: ["c", "z"],
        nulls_distinct: false,
        unique: true
      })
    end)
  end

  # Module2's mapping with a key over ("b", "c").
  defp key_over_b_c_context(entity_types, nulls_distinct \\ true) do
    entity_types
    |> reconcile_context()
    |> update_mapping_indexes(Module2, fn indexes ->
      Map.put(indexes, "test_fixtures_entity_module2_b_c_$uidx", %{
        columns: ["b", "c"],
        nulls_distinct: nulls_distinct,
        unique: true
      })
    end)
  end

  defp duplicate_c_z_key_msg do
    ~s{found 1 duplicate key in "test_fixtures_entity_module2" over ("c", "z") - } <>
      "a unique index cannot be built while rows repeat a key - " <>
      "update the rows or drop the unique declaration"
  end

  defp filled_duplicate_key_msg do
    ~s(cannot make column "b" on table "test_fixtures_entity_module2" required - ) <>
      ~s{filling its NULLs with the default would make 1 key repeat over ("b", "c") - } <>
      "fix the data, keep the attribute optional: true, or drop the unique declaration before " <>
      "making it required"
  end

  # Module2's mapping with two optional string columns "y" and "z", and a key over them.
  defp two_string_key_context do
    new_columns =
      Enum.map([{"y", :y}, {"z", :z}], fn {name, attribute} ->
        %{
          name: name,
          type: :string,
          sql_type: "text",
          collation: "C",
          enum_values: nil,
          default: nil,
          null: true,
          references: nil,
          fk_constraint: nil,
          source: {:attribute, attribute}
        }
      end)

    [Module2]
    |> reconcile_context()
    |> update_in([:mapping, Module2, :columns], &(new_columns ++ &1))
    |> update_mapping_indexes(Module2, fn indexes ->
      Map.put(indexes, "test_fixtures_entity_module2_y_z_$uidx", %{
        columns: ["y", "z"],
        nulls_distinct: true,
        unique: true
      })
    end)
  end

  # Module4's mapping with "c" optional, before added_enum_default_context/0's.
  defp optional_enum_context do
    [Module4]
    |> reconcile_context()
    |> update_mapping_column(Module4, "c", &%{&1 | default: nil, null: true})
  end

  # Module4's mapping with a new value "z" of "c", between the ones it has, as the default of
  # the column, which is required.
  defp added_enum_default_context do
    [Module4]
    |> reconcile_context()
    |> update_mapping_column(
      Module4,
      "c",
      &%{&1 | default: :z, enum_values: ["x", "z", "y"], null: false}
    )
  end

  # Module4's rows, one per given value of "c", which is nil for NULL.
  defp insert_module4_rows(c_values) do
    c_values
    |> Enum.with_index(1)
    |> Enum.each(fn {c_value, index} ->
      statement = """
      INSERT INTO "hologram_data"."test_fixtures_entity_module4"
        ("id", "a", "b", "c", "d", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ('00000000-0000-0000-0000-00000000000#{index}', '2026-01-01', now(),
              #{if c_value, do: "'#{c_value}'", else: "NULL"}, 1.5, now(), now(), 0, now(), 0, now(), '{}')
      """

      {:ok, _result} = Connection.query(statement)
    end)
  end

  defp module4_c_values do
    {:ok, %{rows: rows}} =
      Connection.query(
        ~s(SELECT "c"::text FROM "hologram_data"."test_fixtures_entity_module4" ORDER BY "id")
      )

    List.flatten(rows)
  end

  # The file the table's rows are in, which a rewrite of the table replaces.
  defp module4_file do
    {:ok, %{rows: [[file]]}} =
      Connection.query(
        "SELECT relfilenode FROM pg_catalog.pg_class WHERE oid = $1::text::regclass",
        [@module4_table]
      )

    file
  end

  # The given context with a key over "a" and "c" of Module4.
  defp with_a_c_key(context) do
    update_mapping_indexes(context, Module4, fn indexes ->
      Map.put(indexes, "test_fixtures_entity_module4_a_c_$uidx", %{
        columns: ["a", "c"],
        nulls_distinct: true,
        unique: true
      })
    end)
  end

  # Module2's mapping with a unique index over "c".
  defp unique_c_context do
    [Module2]
    |> reconcile_context()
    |> update_mapping_indexes(Module2, fn indexes ->
      Map.put(indexes, "test_fixtures_entity_module2_c_$uidx", %{
        columns: ["c"],
        nulls_distinct: true,
        unique: true
      })
    end)
  end

  defp unique_column_context(null) do
    new_column = %{
      name: "z",
      type: :string,
      sql_type: "text",
      collation: "C",
      enum_values: nil,
      default: nil,
      null: null,
      references: nil,
      fk_constraint: nil,
      source: {:attribute, :z}
    }

    [Module2]
    |> reconcile_context()
    |> update_in([:mapping, Module2, :columns], &[new_column | &1])
    |> update_mapping_indexes(Module2, fn indexes ->
      Map.put(indexes, "test_fixtures_entity_module2_z_$uidx", %{
        columns: ["z"],
        nulls_distinct: true,
        unique: true
      })
    end)
  end

  defp update_mapping_indexes(context, entity_type, fun) do
    update_in(context, [:mapping, entity_type, :indexes], fun)
  end

  defp update_mapping_column(context, entity_type, column_name, fun) do
    update_in(context, [:mapping, entity_type, :columns], fn columns ->
      Enum.map(columns, fn
        %{name: ^column_name} = column -> fun.(column)
        column -> column
      end)
    end)
  end

  describe "add_oplog_entity_types/1" do
    setup do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))
      create_system_tables([Module2])
    end

    test "adds the labels the enum doesn't have, in order, after the ones it has" do
      assert add_oplog_entity_types([Module3, Module2, Module14]) == :ok

      assert oplog_entity_types() == [
               "Hologram.Test.Fixtures.Entity.Module2",
               "Hologram.Test.Fixtures.Entity.Module14",
               "Hologram.Test.Fixtures.Entity.Module3"
             ]
    end

    test "keeps the labels of types it isn't given" do
      assert add_oplog_entity_types([]) == :ok
      assert oplog_entity_types() == ["Hologram.Test.Fixtures.Entity.Module2"]
    end
  end

  describe "backfill_companions!/2" do
    setup do
      drop_hologram_schemas()
      reconcile(reconcile_context([Module2]))

      :ok
    end

    test "fills the sort key an add-column op names" do
      insert_module2_rows(["Łódź"])
      {:ok, _result} = Connection.query(~s(UPDATE #{@module2_table} SET "c_$sort" = NULL))

      op = %{op: :add_column, table: "test_fixtures_entity_module2", column: "c_$sort"}

      assert backfill_companions!([op], reconcile_context([Module2]).mapping) == :ok
      assert module2_sort_pairs() == [["Łódź", "lodz"]]
    end

    test "fills the search key an add-column op names" do
      long_value = String.duplicate("Zurich ", 10)

      insert_module2_rows([long_value])
      {:ok, _result} = Connection.query(~s(UPDATE #{@module2_table} SET "c_$search" = NULL))

      op = %{op: :add_column, table: "test_fixtures_entity_module2", column: "c_$search"}

      assert backfill_companions!([op], reconcile_context([Module2]).mapping) == :ok

      {:ok, %{rows: rows}} = Connection.query(~s(SELECT "c_$search" FROM #{@module2_table}))

      assert rows == [[String.downcase(long_value)]]
    end

    test "passes over an op adding a column that is no companion" do
      insert_module2_rows(["Łódź"])
      {:ok, _result} = Connection.query(~s(UPDATE #{@module2_table} SET "c_$sort" = NULL))

      op = %{op: :add_column, table: "test_fixtures_entity_module2", column: "c"}

      assert backfill_companions!([op], reconcile_context([Module2]).mapping) == :ok
      assert module2_sort_pairs() == [["Łódź", nil]]
    end
  end

  describe "check_system_schema_version!/2" do
    test "returns :ok for a layout at or below the running one" do
      context = %{system_upgrades: [{2, []}]}

      assert check_system_schema_version!(%{system_schema_version: 1}, context) == :ok
      assert check_system_schema_version!(%{system_schema_version: 2}, context) == :ok
    end

    test "raises for a layout above the running one" do
      expected_msg =
        "the configured database's system tables are at layout version 3, from a newer " <>
          "Hologram - this Hologram knows layout versions up to 2 - upgrade Hologram or " <>
          "point the config at another database"

      assert_error RuntimeError, expected_msg, fn ->
        check_system_schema_version!(%{system_schema_version: 3}, %{system_upgrades: [{2, []}]})
      end
    end
  end

  describe "create_system_tables/1" do
    test "creates the marker, registry, migration, draft, data model, oplog, and write batch tables" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      assert read_marker() == nil
      assert registry() == MapSet.new()

      statement = """
      SELECT c.relname
      FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'hologram_system' AND c.relkind = 'r'
      ORDER BY c.relname
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [
               ["data_model"],
               ["database"],
               ["draft"],
               ["migration"],
               ["oplog"],
               ["reconciled_schema_object"],
               ["sync_token_renewed_on_write_loss"],
               ["write_batch"]
             ]
    end

    test "gives the table of the sync token renewed on write loss its value as the only column" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull
      FROM pg_catalog.pg_attribute a
      JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'hologram_system' AND c.relname = 'sync_token_renewed_on_write_loss' AND a.attnum > 0
      ORDER BY a.attname
      """

      assert {:ok, %{rows: [["value", "uuid", true]]}} = Connection.query(statement)
    end

    test "keeps the table of the sync token renewed on write loss at one row" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      assert {:error, %Postgrex.Error{postgres: postgres}} =
               Connection.query(
                 ~s|INSERT INTO "hologram_system"."sync_token_renewed_on_write_loss" DEFAULT VALUES|
               )

      assert postgres.code == :unique_violation
      assert postgres.constraint == "sync_token_renewed_on_write_loss_$uidx"
    end

    test "keeps the marker table at one row" do
      drop_hologram_schemas()
      assert ensure_managed!(@context) == :claimed

      assert {:error, %Postgrex.Error{postgres: postgres}} =
               Connection.query(
                 ~s(INSERT INTO "hologram_system"."database" SELECT * FROM "hologram_system"."database")
               )

      assert postgres.code == :unique_violation
      assert postgres.constraint == "database_$uidx"
    end

    test "keeps the sync token renewed on a dump restore in a view a restore fills again" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT c.relispopulated, a.attname, format_type(a.atttypid, a.atttypmod)
      FROM pg_catalog.pg_attribute a
      JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'hologram_system' AND c.relname = 'sync_token_renewed_on_dump_restore'
        AND c.relkind = 'm' AND a.attnum > 0
      """

      assert {:ok, %{rows: [[true, "value", "uuid"]]}} = Connection.query(statement)
    end

    # The serials start over, so a cursor from the dropped database would read as a place in the new
    # log.
    test "gives a database dropped and claimed again another digest of the sync tokens" do
      sync_tokens_digest = Oplog.sync_tokens_digest()

      drop_hologram_schemas()
      assert ensure_managed!(@context) == :claimed

      claimed_sync_tokens_digest = Oplog.sync_tokens_digest()

      assert claimed_sync_tokens_digest =~ ~r/\A[0-9a-f]{32}\z/
      refute claimed_sync_tokens_digest == sync_tokens_digest
    end

    test "gives the marker table the columns the guard and the local database rebuilds need" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull
      FROM pg_catalog.pg_attribute a
      JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'hologram_system' AND c.relname = 'database' AND a.attnum > 0
      ORDER BY a.attname
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [
               ["env", "text", true],
               ["local_database_rebuild_enabled", "boolean", true],
               ["local_database_rebuild_seq", "integer", true],
               ["managed_by", ~s(hologram_system."database_managed_by_$enum"), true],
               ["otp_app", "text", true],
               ["system_schema_version", "integer", true]
             ]
    end

    test "gives the marker's managed_by type the two ways a database is managed" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT e.enumlabel
      FROM pg_catalog.pg_enum e
      JOIN pg_catalog.pg_type t ON t.oid = e.enumtypid
      JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
      WHERE n.nspname = 'hologram_system' AND t.typname = 'database_managed_by_$enum'
      ORDER BY e.enumsortorder
      """

      assert {:ok, %{rows: [["migrations"], ["reconciliation"]]}} = Connection.query(statement)
    end

    test "refuses a marker managed by anything else" do
      drop_hologram_schemas()
      assert ensure_managed!(@context) == :claimed

      marker = read_marker()

      assert {:error, %Postgrex.Error{postgres: postgres}} =
               Connection.query(
                 ~s(UPDATE "hologram_system"."database" SET "managed_by" = 'migration')
               )

      assert postgres.code == :invalid_text_representation
      assert read_marker() == marker
    end

    test "gives the migration table its columns in order" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull,
        pg_get_expr(d.adbin, d.adrelid)
      FROM pg_catalog.pg_attribute a
      JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      LEFT JOIN pg_catalog.pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
      WHERE n.nspname = 'hologram_system' AND c.relname = 'migration' AND a.attnum > 0
      ORDER BY a.attnum
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      seq_default = ~s[nextval('hologram_system."migration_seq_$seq"'::regclass)]

      assert rows == [
               ["version", "bigint", true, nil],
               ["seq", "integer", true, seq_default],
               ["applied_at", "timestamp with time zone", true, nil],
               ["hologram_version", "text", true, nil],
               ["source_code", "text", false, nil],
               ["ops", "jsonb", true, nil],
               ["data_model_digest", "bytea", true, nil]
             ]
    end

    test "keys the migration table by version and keeps its seq unique" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      # Only the key and the unique constraints: PostgreSQL 18 lists NOT NULL ones here too.
      statement = """
      SELECT conname, pg_get_constraintdef(oid)
      FROM pg_catalog.pg_constraint
      WHERE conrelid = '"hologram_system"."migration"'::regclass AND contype IN ('p', 'u')
      ORDER BY conname
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [
               ["migration_$pk", "PRIMARY KEY (version)"],
               ["migration_seq_$uidx", "UNIQUE (seq)"]
             ]
    end

    test "numbers the migrations from an integer sequence the seq column owns" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT format_type(seqtypid, NULL),
        pg_get_serial_sequence('"hologram_system"."migration"', 'seq')
      FROM pg_catalog.pg_sequence
      WHERE seqrelid = '"hologram_system"."migration_seq_$seq"'::regclass
      """

      assert {:ok, %{rows: [["integer", ~s(hologram_system."migration_seq_$seq")]]}} =
               Connection.query(statement)
    end

    test "gives the data_model table its columns in order" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull,
        pg_get_expr(d.adbin, d.adrelid)
      FROM pg_catalog.pg_attribute a
      JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      LEFT JOIN pg_catalog.pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
      WHERE n.nspname = 'hologram_system' AND c.relname = 'data_model' AND a.attnum > 0
      ORDER BY a.attnum
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      id_default = ~s[nextval('hologram_system."data_model_id_$seq"'::regclass)]

      assert rows == [
               ["id", "integer", true, id_default],
               ["digest", "bytea", true, nil],
               ["recorded_at", "timestamp with time zone", true, nil],
               ["hologram_version", "text", true, nil],
               ["definition", "jsonb", true, nil]
             ]
    end

    test "keys the data_model table by id and keeps its digest unique" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      # Only the key and the unique constraints: PostgreSQL 18 lists NOT NULL ones here too.
      statement = """
      SELECT conname, pg_get_constraintdef(oid)
      FROM pg_catalog.pg_constraint
      WHERE conrelid = '"hologram_system"."data_model"'::regclass AND contype IN ('p', 'u')
      ORDER BY conname
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [
               ["data_model_$pk", "PRIMARY KEY (id)"],
               ["data_model_digest_$uidx", "UNIQUE (digest)"]
             ]
    end

    test "numbers the data models from an integer sequence the id column owns" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT format_type(seqtypid, NULL),
        pg_get_serial_sequence('"hologram_system"."data_model"', 'id')
      FROM pg_catalog.pg_sequence
      WHERE seqrelid = '"hologram_system"."data_model_id_$seq"'::regclass
      """

      assert {:ok, %{rows: [["integer", ~s(hologram_system."data_model_id_$seq")]]}} =
               Connection.query(statement)
    end

    test "says in the database what the digest of a data model is calculated from" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT pg_catalog.col_description(attrelid, attnum)
      FROM pg_catalog.pg_attribute
      WHERE attrelid = '"hologram_system"."data_model"'::regclass AND attname = 'digest'
      """

      {:ok, %{rows: [[comment]]}} = Connection.query(statement)

      assert comment ==
               "Calculated from the Elixir value of the data model, not from the JSON in definition, so hashing definition does not give it."
    end

    test "gives the reconciled_schema_object table its columns in order" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull,
        pg_get_expr(d.adbin, d.adrelid)
      FROM pg_catalog.pg_attribute a
      JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      LEFT JOIN pg_catalog.pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
      WHERE n.nspname = 'hologram_system' AND c.relname = 'reconciled_schema_object'
        AND a.attnum > 0
      ORDER BY a.attnum
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [
               ["kind", ~s(hologram_system."reconciled_schema_object_kind_$enum"), true, nil],
               ["table_name", "text", false, nil],
               ["name", "text", true, nil]
             ]
    end

    test "gives the kind of a reconciled schema object its values in order" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT e.enumlabel
      FROM pg_catalog.pg_enum e
      JOIN pg_catalog.pg_type t ON t.oid = e.enumtypid
      JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
      WHERE n.nspname = 'hologram_system' AND t.typname = 'reconciled_schema_object_kind_$enum'
      ORDER BY e.enumsortorder
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [["column"], ["constraint"], ["enum"], ["index"], ["table"]]
    end

    test "keeps reconciled schema objects unique and checks their table names" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      # Only the unique and the check constraints: PostgreSQL 18 lists NOT NULL ones here too.
      statement = """
      SELECT conname, contype::text, pg_get_constraintdef(oid)
      FROM pg_catalog.pg_constraint
      WHERE conrelid = '"hologram_system"."reconciled_schema_object"'::regclass
        AND contype IN ('p', 'u', 'c')
      ORDER BY conname
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert [
               [
                 "reconciled_schema_object_kind_table_name_name_$uidx",
                 "u",
                 "UNIQUE NULLS NOT DISTINCT (kind, table_name, name)"
               ],
               ["reconciled_schema_object_table_name_$check", "c", _definition]
             ] = rows
    end

    test "says in the database what the table name of a reconciled schema object is" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT pg_catalog.col_description(attrelid, attnum)
      FROM pg_catalog.pg_attribute
      WHERE attrelid = '"hologram_system"."reconciled_schema_object"'::regclass
        AND attname = 'table_name'
      """

      {:ok, %{rows: [[comment]]}} = Connection.query(statement)

      assert comment ==
               "The table a column, a constraint or an index is on. Empty for a table and for an enum."
    end

    test "refuses a reconciled schema object of an unknown kind" do
      assert {:error, %Postgrex.Error{postgres: postgres}} =
               insert_registry_row("'enum_type', NULL, 'task_status_$enum'")

      assert postgres.code == :invalid_text_representation
    end

    test "refuses a column, a constraint and an index without a table name" do
      for kind <- ["column", "constraint", "index"] do
        assert {:error, %Postgrex.Error{postgres: postgres}} =
                 insert_registry_row("'#{kind}', NULL, 'done'")

        assert postgres.code == :check_violation
        assert postgres.constraint == "reconciled_schema_object_table_name_$check"
      end
    end

    test "refuses a table and an enum with a table name" do
      for kind <- ["table", "enum"] do
        assert {:error, %Postgrex.Error{postgres: postgres}} =
                 insert_registry_row("'#{kind}', 'task', 'task'")

        assert postgres.code == :check_violation
        assert postgres.constraint == "reconciled_schema_object_table_name_$check"
      end
    end

    test "gives the draft table its columns in order" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull,
        pg_get_expr(d.adbin, d.adrelid)
      FROM pg_catalog.pg_attribute a
      JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      LEFT JOIN pg_catalog.pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
      WHERE n.nspname = 'hologram_system' AND c.relname = 'draft' AND a.attnum > 0
      ORDER BY a.attnum
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [
               ["ops", "jsonb", true, nil],
               ["source_code", "text", false, nil],
               ["applied_at", "timestamp with time zone", true, nil],
               ["hologram_version", "text", true, nil],
               ["data_model_digest", "bytea", true, nil]
             ]
    end

    test "keeps the draft table at one row" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      INSERT INTO "hologram_system"."draft"
        ("ops", "source_code", "applied_at", "hologram_version", "data_model_digest")
      VALUES ($1::text::jsonb, $2, $3, $4, $5)
      """

      first = ["[]", "defmodule A do\nend\n", ~U[2026-08-13 09:30:00Z], "0.5.0", <<0>>]
      second = [~s([{"op": "noop"}]), nil, ~U[2026-08-14 10:45:00Z], "0.6.0", <<1>>]

      assert {:ok, %{num_rows: 1}} = Connection.query(statement, first)
      assert {:error, %Postgrex.Error{postgres: postgres}} = Connection.query(statement, second)

      assert postgres.code == :unique_violation
      assert postgres.constraint == "draft_$uidx"
    end

    # PostgreSQL refuses both on a logged table without a primary key or a replica identity.
    #
    # Only a superuser can create a publication for all tables.
    @tag :requires_superuser
    test "lets the marker, the draft and the registry be updated and deleted from under a publication for all tables" do
      drop_hologram_schemas()

      # Before the claim: PostgreSQL remembers what it publishes of a table once the table is written
      # to, and a later publication doesn't reset that for a table made in the same transaction.
      #
      # Creating one warns when the server's wal_level is below logical.
      {:ok, _result} = Connection.query("SET LOCAL client_min_messages = error")
      {:ok, _result} = Connection.query("CREATE PUBLICATION everything FOR ALL TABLES")

      assert ensure_managed!(@context) == :claimed

      {:ok, _result} = insert_registry_row("'table', NULL, 'task'")
      {:ok, _result} = insert_registry_row("'column', 'task', 'done'")

      {:ok, _result} =
        Connection.query("""
        INSERT INTO "hologram_system"."draft"
          ("ops", "applied_at", "hologram_version", "data_model_digest")
        VALUES ('[]', now(), '0.5.0', '\\x00')
        """)

      for statement <- [
            ~s(UPDATE "hologram_system"."database" SET "env" = 'dev'),
            ~s(DELETE FROM "hologram_system"."database")
          ] do
        assert {:ok, %{num_rows: 1}} = Connection.query(statement)
      end

      for statement <- [
            ~s(UPDATE "hologram_system"."draft" SET "hologram_version" = '0.6.0'),
            ~s(DELETE FROM "hologram_system"."draft")
          ] do
        assert {:ok, %{num_rows: 1}} = Connection.query(statement)
      end

      for statement <- [
            ~s(UPDATE "hologram_system"."reconciled_schema_object" SET "name" = "name" || '2'),
            ~s(DELETE FROM "hologram_system"."reconciled_schema_object")
          ] do
        assert {:ok, %{num_rows: 2}} = Connection.query(statement)
      end
    end

    test "gives the oplog no index but the one of its key and the one of a row's entries" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT c.relname, am.amname, a.attname
      FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      JOIN pg_catalog.pg_am am ON am.oid = c.relam
      JOIN pg_catalog.pg_attribute a ON a.attrelid = c.oid
      WHERE n.nspname = 'hologram_system' AND c.relkind = 'i' AND c.relname LIKE 'oplog%'
      ORDER BY c.relname, a.attnum
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [
               ["oplog_$pk", "btree", "seq"],
               ["oplog_entity_id_seq_$idx", "btree", "entity_id"],
               ["oplog_entity_id_seq_$idx", "btree", "seq"]
             ]
    end

    test "gives the oplog its columns in order" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull
      FROM pg_catalog.pg_attribute a
      JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'hologram_system' AND c.relname = 'oplog' AND a.attnum > 0
      ORDER BY a.attnum
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [
               ["seq", "bigint", true],
               ["transaction_id", "xid8", true],
               ["written_at", "timestamp with time zone", true],
               ["server_written_at", "timestamp with time zone", true],
               ["actor_id", "uuid", false],
               ["replica_id", "uuid", false],
               ["write_batch_seq", "bigint", false],
               ["job_type", ~s(hologram_system."oplog_entity_type_$enum"), false],
               ["job_id", "uuid", false],
               ["job_attempt", "integer", false],
               ["authority", ~s(hologram_system."oplog_authority_$enum"), true],
               ["data_model_id", "integer", true],
               ["op", ~s(hologram_system."oplog_op_$enum"), true],
               ["entity_type", ~s(hologram_system."oplog_entity_type_$enum"), true],
               ["entity_id", "uuid", true],
               ["new_data", "jsonb", false],
               ["old_data", "jsonb", false]
             ]
    end

    test "says in the database what each operation puts in the oplog's data columns" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT attname, pg_catalog.col_description(attrelid, attnum)
      FROM pg_catalog.pg_attribute
      WHERE attrelid = '"hologram_system"."oplog"'::regclass AND attname IN ('new_data', 'old_data')
      ORDER BY attnum
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [
               [
                 "new_data",
                 "What the change wrote. All fields the app declared for a create, the changed fields for an update (none for one a migration made by dropping fields), relationship and target_id for an add_relationship. Empty for a delete and a delete_relationship. The entity's ID and times are left out."
               ],
               [
                 "old_data",
                 "What the change replaced or removed. All fields the app declared and the entity's four times for a delete, the old values of the changed references for an update that changed any (for an update a migration made by filling fields, only the ones of to-ones it added or filled only where they held nil, which were nil), the values the dropped fields held for an update a migration made by dropping fields, relationship and target_id for a delete_relationship. Empty for a create and an add_relationship. The entity's ID is left out."
               ]
             ]
    end

    test "says in the database whose time each of the oplog's times is" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT attname, pg_catalog.col_description(attrelid, attnum)
      FROM pg_catalog.pg_attribute
      WHERE attrelid = '"hologram_system"."oplog"'::regclass
        AND attname IN ('written_at', 'server_written_at')
      ORDER BY attnum
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [
               [
                 "written_at",
                 "When the writer made the change. The browser's time for a change made there, also when it was offline, and the app server's time for any other change and for cancelling a job."
               ],
               [
                 "server_written_at",
                 "When the server made the change, by the app server's clock."
               ]
             ]
    end

    test "gives the oplog's op and authority their values in order" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT t.typname, array_agg(e.enumlabel::text ORDER BY e.enumsortorder)
      FROM pg_catalog.pg_enum e
      JOIN pg_catalog.pg_type t ON t.oid = e.enumtypid
      JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
      WHERE n.nspname = 'hologram_system'
        AND t.typname IN ('oplog_authority_$enum', 'oplog_op_$enum')
      GROUP BY t.typname
      ORDER BY t.typname
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [
               [
                 "oplog_authority_$enum",
                 [
                   "rules",
                   "trust",
                   "outside_session",
                   "creator_grant",
                   "migration",
                   "framework"
                 ]
               ],
               [
                 "oplog_op_$enum",
                 ["create", "update", "delete", "add_relationship", "delete_relationship"]
               ]
             ]
    end

    test "gives the oplog's entity type the labels of the given types" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables([Module2, Module14]) == :ok

      assert oplog_entity_types() == [
               "Hologram.Test.Fixtures.Entity.Module14",
               "Hologram.Test.Fixtures.Entity.Module2"
             ]
    end

    test "gives the oplog's entity type no label without types" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok
      assert oplog_entity_types() == []
    end

    test "refuses an oplog row with an unknown op, authority or entity type" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables([Module2]) == :ok

      module2 = "Hologram.Test.Fixtures.Entity.Module2"

      for {op, authority, entity_type, refused} <- [
            {"upsert", "framework", module2, "upsert"},
            {"delete", "server", module2, "server"},
            {"delete", "framework", "Task", "Task"}
          ] do
        # Written as literals, so it's the column that refuses them and not the encoding of a parameter.
        statement = """
        INSERT INTO "hologram_system"."oplog"
          ("written_at", "server_written_at", "authority", "data_model_id", "op", "entity_type",
           "entity_id")
        VALUES (now(), now(), '#{authority}', 0, '#{op}', '#{entity_type}', gen_random_uuid())
        """

        assert {:error, %Postgrex.Error{postgres: postgres}} = Connection.query(statement)
        assert postgres.code == :invalid_text_representation
        assert postgres.message =~ ~s("#{refused}")
      end
    end

    test "gives the write_batch table its columns in order" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT attname, format_type(atttypid, atttypmod), attnotnull
      FROM pg_catalog.pg_attribute
      WHERE attrelid = '"hologram_system"."write_batch"'::regclass AND attnum > 0
      ORDER BY attnum
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [
               ["id", "uuid", true],
               ["processed_at", "timestamp with time zone", true],
               ["actor_id", "uuid", false],
               ["replica_id", "uuid", true],
               ["seq", "bigint", true],
               ["data_model_digest", "bytea", true],
               ["status", ~s(hologram_system."write_batch_status_$enum"), false],
               ["translation", "jsonb", false],
               ["untranslated_values", "jsonb", false],
               ["overridden_values", "jsonb", false],
               ["replacement_values", "jsonb", false],
               ["rejection_write_index", "integer", false],
               ["rejection_reason", "text", false],
               ["rejected_writes", "jsonb", false],
               ["dropped_deletes", "jsonb", false]
             ]
    end

    test "gives the status of a write batch its values in order" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT e.enumlabel
      FROM pg_catalog.pg_enum e
      JOIN pg_catalog.pg_type t ON t.oid = e.enumtypid
      JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
      WHERE n.nspname = 'hologram_system' AND t.typname = 'write_batch_status_$enum'
      ORDER BY e.enumsortorder
      """

      assert {:ok, %{rows: [["confirmed"], ["rejected"]]}} = Connection.query(statement)
    end

    # The keys ARE the dedup: the second arrival of a batch cannot insert its own row, so it
    # blocks on the first and then answers from what the first recorded.
    test "keys the write_batch table by id and keeps the replica and its number unique" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      # Without the NOT NULL constraints, which PostgreSQL 18 lists here too.
      statement = """
      SELECT conname, contype::text, pg_get_constraintdef(oid)
      FROM pg_catalog.pg_constraint
      WHERE conrelid = '"hologram_system"."write_batch"'::regclass AND contype IN ('p', 'u', 'c')
      ORDER BY conname
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert [
               ["write_batch_$pk", "p", "PRIMARY KEY (id)"],
               ["write_batch_replica_id_seq_$uidx", "u", "UNIQUE (replica_id, seq)"],
               ["write_batch_status_$check", "c", _definition]
             ] = rows
    end

    test "says in the database what each column of the write_batch table is" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables() == :ok

      statement = """
      SELECT attname, pg_catalog.col_description(attrelid, attnum)
      FROM pg_catalog.pg_attribute
      WHERE attrelid = '"hologram_system"."write_batch"'::regclass AND attnum > 0
      ORDER BY attnum
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [
               [
                 "id",
                 "The batch's ID, the same when another replica sends the batch again."
               ],
               [
                 "processed_at",
                 "When the server processed the batch, by the app server's clock."
               ],
               [
                 "actor_id",
                 "The user who sent the batch. Empty for a visitor, and for a user whose ID isn't an entity ID."
               ],
               [
                 "replica_id",
                 "The replica that sent the batch, which is one browser's copy of the data."
               ],
               [
                 "seq",
                 "The batch's number among its replica's batches, which is the order the replica sends them in."
               ],
               [
                 "data_model_digest",
                 "The data model the batch was made under, which can be older than the server's."
               ],
               [
                 "status",
                 "confirmed or rejected. Empty only inside the transaction that applies the batch."
               ],
               [
                 "translation",
                 "How a batch from an older data model was rewritten for the current one."
               ],
               [
                 "untranslated_values",
                 "Values of a batch from an older data model that weren't saved, because the current data model has no place for them."
               ],
               [
                 "overridden_values",
                 "Values that weren't saved because the database kept what it had. For a delete that lost to a newer edit, the entity's fields, with empty values unless it's a role grant."
               ],
               [
                 "replacement_values",
                 "What the browser puts in place of its own values."
               ],
               [
                 "rejection_write_index",
                 "The position of the write the batch was rejected for. Empty when the reason is about the whole batch."
               ],
               [
                 "rejection_reason",
                 "Why the batch was rejected."
               ],
               [
                 "rejected_writes",
                 "The writes of a rejected batch as they arrived, without the rest of the message."
               ],
               [
                 "dropped_deletes",
                 "The deletes the batch dropped, each as its entity type and ID, because they lost to a newer edit or to an entity pointed at the deleted one after the browser's copy. Empty when it dropped none."
               ]
             ]
    end

    test "takes a write batch claimed, confirmed or rejected" do
      confirmed_columns = [
        {"translation", "'{}'"},
        {"untranslated_values", "'{}'"},
        {"overridden_values", "'{}'"},
        {"replacement_values", "'{}'"}
      ]

      rejected_columns = [{"status", "'rejected'"}, {"rejection_reason", "'a'"}]

      for columns <- [
            [],
            [{"status", "'confirmed'"}],
            [{"status", "'confirmed'"} | confirmed_columns],
            # Without its writes, as one whose writes were cleared since.
            rejected_columns,
            rejected_columns ++ [{"rejection_write_index", "0"}, {"rejected_writes", "'[]'"}]
          ] do
        assert {:ok, %{num_rows: 1}} = insert_write_batch_row(columns)
      end
    end

    test "refuses a rejected write batch with no reason" do
      assert {:error, %Postgrex.Error{postgres: postgres}} =
               insert_write_batch_row([{"status", "'rejected'"}])

      assert postgres.code == :check_violation
      assert postgres.constraint == "write_batch_status_$check"
    end

    test "refuses a rejected write batch with a column of a confirmed one" do
      for name <- [
            "translation",
            "untranslated_values",
            "overridden_values",
            "replacement_values"
          ] do
        assert {:error, %Postgrex.Error{postgres: postgres}} =
                 insert_write_batch_row([
                   {"status", "'rejected'"},
                   {"rejection_reason", "'a'"},
                   {name, "'{}'"}
                 ])

        assert postgres.code == :check_violation
        assert postgres.constraint == "write_batch_status_$check"
      end
    end

    test "refuses a confirmed or a claimed write batch with a column of a rejected one" do
      for status <- ["'confirmed'", "NULL"],
          column <- [
            {"rejection_write_index", "0"},
            {"rejection_reason", "'a'"},
            {"rejected_writes", "'[]'"}
          ] do
        assert {:error, %Postgrex.Error{postgres: postgres}} =
                 insert_write_batch_row([{"status", status}, column])

        assert postgres.code == :check_violation
        assert postgres.constraint == "write_batch_status_$check"
      end
    end

    test "refuses an oplog row with only one of the replica and its batch's number" do
      for {column, value} <- [{"replica_id", "gen_random_uuid()"}, {"write_batch_seq", "7"}] do
        statement = """
        INSERT INTO "hologram_system"."oplog"
          ("written_at", "server_written_at", "authority", "data_model_id", "op", "entity_type",
           "entity_id", "#{column}")
        VALUES (
          now(), now(), 'framework', 0, 'delete', 'Hologram.Test.Fixtures.Entity.Module2', gen_random_uuid(),
          #{value}
        )
        """

        assert {:error, %Postgrex.Error{postgres: postgres}} = Connection.query(statement)
        assert postgres.code == :check_violation
        assert postgres.constraint == "oplog_write_batch_$check"
      end
    end

    test "refuses an oplog row with only some of the job's type, ID and attempt" do
      job_type = {"job_type", "'Hologram.Test.Fixtures.Job.Module3'"}
      job_id = {"job_id", "gen_random_uuid()"}
      job_attempt = {"job_attempt", "1"}

      for columns <- [
            [job_type],
            [job_id],
            [job_attempt],
            [job_type, job_id],
            [job_type, job_attempt],
            [job_id, job_attempt]
          ] do
        {names, values} = Enum.unzip(columns)

        statement = """
        INSERT INTO "hologram_system"."oplog"
          ("written_at", "server_written_at", "authority", "data_model_id", "op", "entity_type",
           "entity_id", #{Enum.map_join(names, ", ", &~s("#{&1}"))})
        VALUES (
          now(), now(), 'framework', 0, 'delete', 'Hologram.Test.Fixtures.Entity.Module2', gen_random_uuid(),
          #{Enum.join(values, ", ")}
        )
        """

        assert {:error, %Postgrex.Error{postgres: postgres}} = Connection.query(statement)
        assert postgres.code == :check_violation
        assert postgres.constraint == "oplog_job_$check"
      end
    end

    # That two DIFFERENT transactions take different ids is not reachable here - the sandbox
    # runs every test inside one transaction, so these rows share it whatever the default does.
    # What this pins is that the default fires at all and that seq advances.
    test "stamps an oplog row with the transaction that wrote it" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))

      assert create_system_tables([Module2]) == :ok

      first = insert_oplog_row()
      second = insert_oplog_row()

      {:ok, %{rows: [[transaction_id]]}} = Connection.query("SELECT pg_current_xact_id()")

      assert second.seq > first.seq
      assert first.transaction_id == transaction_id
      assert second.transaction_id == transaction_id
    end
  end

  describe "ensure_managed!/1" do
    test "claims a virgin database" do
      drop_hologram_schemas()

      assert ensure_managed!(Map.put(@context, :system_upgrades, [])) == :claimed

      assert read_marker() == %{
               otp_app: "hologram",
               env: "test",
               managed_by: "reconciliation",
               system_schema_version: 1
             }

      assert registry() == MapSet.new()
    end

    test "claims a virgin database at the running layout" do
      drop_hologram_schemas()

      ensure_managed!(Map.put(@context, :system_upgrades, [{2, []}, {3, []}]))

      assert read_marker().system_schema_version == 3
    end

    test "returns :managed when the marker matches the context" do
      drop_hologram_schemas()
      ensure_managed!(@context)

      assert ensure_managed!(@context) == :managed
    end

    test "raises when the system tables are at a newer layout than the running one" do
      drop_hologram_schemas()
      ensure_managed!(@context)
      set_system_schema_version(3)

      expected_msg =
        "the configured database's system tables are at layout version 3, from a newer " <>
          "Hologram - this Hologram knows layout versions up to 2 - upgrade Hologram or " <>
          "point the config at another database"

      assert_error RuntimeError, expected_msg, fn ->
        ensure_managed!(Map.put(@context, :system_upgrades, [{2, []}]))
      end
    end

    test "names another app ahead of a newer layout" do
      drop_hologram_schemas()
      ensure_managed!(@context)
      set_system_schema_version(3)

      expected_msg =
        "the configured database belongs to app \"hologram\" - " <>
          "the current app is \"other_app\" - point the config at the right database"

      assert_error RuntimeError, expected_msg, fn ->
        @context
        |> Map.merge(%{otp_app: "other_app", system_upgrades: [{2, []}]})
        |> ensure_managed!()
      end
    end

    test "raises when Hologram schemas exist without a marker" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_data"))

      assert_error RuntimeError, @not_managed_msg, fn ->
        ensure_managed!(@context)
      end
    end

    test "raises when only one Hologram schema exists" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_data"))

      assert_error RuntimeError, @not_managed_msg, fn ->
        ensure_managed!(@context)
      end
    end

    test "raises when the marker row is missing" do
      drop_hologram_schemas()
      ensure_managed!(@context)
      {:ok, _result} = Connection.query(~s(DELETE FROM "hologram_system"."database"))

      assert_error RuntimeError, @not_managed_msg, fn ->
        ensure_managed!(@context)
      end
    end

    test "raises when the marker belongs to another app" do
      drop_hologram_schemas()
      ensure_managed!(@context)

      expected_msg =
        "the configured database belongs to app \"hologram\" - " <>
          "the current app is \"other_app\" - point the config at the right database"

      assert_error RuntimeError, expected_msg, fn ->
        ensure_managed!(%{@context | otp_app: "other_app"})
      end
    end

    test "raises when the marker belongs to another env" do
      drop_hologram_schemas()
      ensure_managed!(@context)

      expected_msg =
        "the configured database belongs to the \"test\" env - " <>
          "the current env is \"dev\" - the config points at another env's database"

      assert_error RuntimeError, expected_msg, fn ->
        ensure_managed!(%{@context | env: "dev"})
      end
    end

    test "raises when the database is managed by migrations" do
      drop_hologram_schemas()
      ensure_managed!(@context)
      write_marker(%{read_marker() | managed_by: "migrations"})

      expected_msg =
        "the configured database is managed by migrations - " <>
          "schema reconciliation never touches it"

      assert_error RuntimeError, expected_msg, fn ->
        ensure_managed!(@context)
      end
    end
  end

  describe "log_system_upgrades/1" do
    test "logs one info line per version, in order" do
      log = capture_info_log(fn -> assert log_system_upgrades([2, 3]) == :ok end)

      assert Regex.scan(
               ~r/\[info\] Hologram: upgraded the system tables to layout version (\d+)/,
               log,
               capture: :all_but_first
             ) == [["2"], ["3"]]
    end
  end

  describe "missing_oplog_entity_types/1" do
    test "returns the labels the enum doesn't have, in order" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))
      create_system_tables([Module2])

      assert missing_oplog_entity_types([Module3, Module2, Module14]) == [
               "Hologram.Test.Fixtures.Entity.Module14",
               "Hologram.Test.Fixtures.Entity.Module3"
             ]
    end

    test "returns nothing when the enum has them all" do
      drop_hologram_schemas()
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))
      create_system_tables([Module2, Module3])

      assert missing_oplog_entity_types([Module2]) == []
    end
  end

  describe "pending_system_upgrades/1" do
    setup do
      drop_hologram_schemas()
      ensure_managed!(Map.put(@context, :system_upgrades, []))
      :ok
    end

    test "returns every step above the database's layout, in order" do
      context = %{system_upgrades: [@create_probe_step, @alter_probe_step]}

      assert pending_system_upgrades(context) == [@create_probe_step, @alter_probe_step]

      set_system_schema_version(2)

      assert pending_system_upgrades(context) == [@alter_probe_step]
    end

    test "returns none for a database at the running layout" do
      set_system_schema_version(3)

      assert pending_system_upgrades(%{system_upgrades: [@create_probe_step, @alter_probe_step]}) ==
               []
    end
  end

  describe "read_marker/0" do
    test "returns nil when no marker has been written" do
      {:ok, _result} = Connection.query(~s(DELETE FROM "hologram_system"."database"))

      assert read_marker() == nil
    end

    test "returns the written marker" do
      write_marker(@marker)

      assert read_marker() == @marker
    end
  end

  describe "reconcile/1" do
    setup do
      drop_hologram_schemas()
      :ok
    end

    test "claims a virgin database and converges it to the mapping" do
      context = reconcile_context([Module1])

      result = reconcile(context)

      assert result.status == :claimed
      assert Introspection.schema() == expected_schema(context)
      assert {:table, nil, "test_fixtures_entity_module1"} in registry()
      assert read_marker().managed_by == "reconciliation"
    end

    test "leaves the marker as it was" do
      reconcile(reconcile_context([Module1]))
      set_system_schema_version(0)

      context =
        [Module1]
        |> reconcile_context()
        |> Map.put(:system_upgrades, [])

      reconcile(context)

      assert read_marker() == %{@marker | system_schema_version: 0}
    end

    test "upgrades the system tables of a database at an older layout, step by step" do
      reconcile_at_layout_1([Module1])

      context =
        [Module1]
        |> reconcile_context()
        |> Map.put(:system_upgrades, [@create_probe_step, @alter_probe_step])

      log = capture_info_log(fn -> reconcile(context) end)

      assert probe_columns() == ["id", "note"]
      assert read_marker().system_schema_version == 3

      assert Regex.scan(~r/upgraded the system tables to layout version (\d+)/, log,
               capture: :all_but_first
             ) == [["2"], ["3"]]
    end

    test "builds an index step's index in reconciliation's transaction" do
      reconcile_at_layout_1([Module1])

      context =
        [Module1]
        |> reconcile_context()
        |> Map.put(:system_upgrades, [@create_probe_step, @index_probe_step])

      # The case's transaction is open around the call, so a CONCURRENTLY build would be refused.
      log = capture_info_log(fn -> reconcile(context) end)

      statement = """
      SELECT pg_catalog.pg_get_indexdef(i."indexrelid"), i."indisvalid"
      FROM pg_catalog.pg_index i
      WHERE i."indexrelid" = '"hologram_system"."upgrade_probe_id_$idx"'::pg_catalog.regclass
      """

      assert {:ok, %{rows: [[indexdef, true]]}} = Connection.query(statement)

      assert indexdef ==
               ~s[CREATE INDEX "upgrade_probe_id_$idx" ON hologram_system.upgrade_probe USING btree (id)]

      assert read_marker().system_schema_version == 3
      assert log =~ "upgraded the system tables to layout version 3"
    end

    test "runs only the upgrade steps above the database's layout" do
      reconcile_at_layout_1([Module1])

      [Module1]
      |> reconcile_context()
      |> Map.put(:system_upgrades, [@create_probe_step])
      |> reconcile()

      log =
        capture_info_log(fn ->
          [Module1]
          |> reconcile_context()
          |> Map.put(:system_upgrades, [@create_probe_step, @alter_probe_step])
          |> reconcile()
        end)

      assert probe_columns() == ["id", "note"]
      assert read_marker().system_schema_version == 3
      refute log =~ "layout version 2"
      assert log =~ "upgraded the system tables to layout version 3"
    end

    test "claims a virgin database at the running layout without running a step" do
      [Module1]
      |> reconcile_context()
      |> Map.put(:system_upgrades, [@create_probe_step])
      |> reconcile()

      assert probe_columns() == []
      assert read_marker().system_schema_version == 2
    end

    test "rolls the upgrade back with a refused reconciliation, and logs none" do
      reconcile_at_layout_1([Module1])

      {:ok, _result} = Connection.query(~s{CREATE TABLE "hologram_data"."alien" ("x" int8)})

      context =
        [Module1]
        |> reconcile_context()
        |> Map.put(:system_upgrades, [@create_probe_step])

      expected_msg =
        ~s(unknown table "alien" in the hologram_data schema - ) <>
          "this schema is derived from the data model - move the object to another schema or remove it"

      log =
        capture_info_log(fn ->
          assert_error RuntimeError, expected_msg, fn -> reconcile(context) end
        end)

      assert probe_columns() == []
      assert read_marker().system_schema_version == 1
      refute log =~ "upgraded the system tables"
    end

    test "returns no ops when the schema already matches" do
      context = reconcile_context([Module1])
      reconcile(context)

      result = reconcile(context)

      assert result.status == :managed
      assert result.ops == []
    end

    test "gives the oplog the mapping's entity types when it claims the database" do
      reconcile(reconcile_context([Module1, Module2]))

      assert oplog_entity_types() == [
               "Hologram.Test.Fixtures.Entity.Module1",
               "Hologram.Test.Fixtures.Entity.Module2"
             ]
    end

    test "adds a new entity type to the oplog's and keeps one the model no longer has" do
      reconcile(reconcile_context([Module1, Module2]))
      reconcile(reconcile_context([Module1, Module14]))

      assert oplog_entity_types() == [
               "Hologram.Test.Fixtures.Entity.Module1",
               "Hologram.Test.Fixtures.Entity.Module2",
               "Hologram.Test.Fixtures.Entity.Module14"
             ]
    end

    test "records the model the context carries, with the context's Hologram version" do
      model = Model.from_modules([Module1])
      data_model_digest = Model.digest(model)

      [Module1]
      |> reconcile_context()
      |> Map.put(:model, model)
      |> reconcile()

      assert ModelHistory.fetch_model(data_model_digest) ==
               {:ok, %{hologram_version: "0.5.0", model: model}}

      assert recorded_model_count() == 1
    end

    test "records the model on a run that changes no schema" do
      context = reconcile_context([Module1])
      reconcile(context)

      model = Model.from_modules([Module1])
      data_model_digest = Model.digest(model)

      result =
        context
        |> Map.put(:model, model)
        |> reconcile()

      assert result.ops == []
      assert {:ok, %{model: ^model}} = ModelHistory.fetch_model(data_model_digest)
    end

    test "records nothing more on a run with the model recorded already" do
      context =
        [Module1]
        |> reconcile_context()
        |> Map.put(:model, Model.from_modules([Module1]))

      reconcile(context)
      reconcile(context)

      assert recorded_model_count() == 1
    end

    test "records no model for a context that carries none" do
      reconcile(reconcile_context([Module1]))

      assert recorded_model_count() == 0
    end

    test "keeps the run's schema when the model can't be recorded" do
      context = reconcile_context([Module1])
      reconcile(context)

      # A pid in the term, which encoding it refuses.
      unstorable_context =
        [Module1, Module2]
        |> reconcile_context()
        |> Map.put(:model, %{Model.from_modules([Module1, Module2]) | user_entity_type: self()})

      assert_raise ArgumentError, fn -> reconcile(unstorable_context) end

      assert recorded_model_count() == 0
      assert Introspection.schema() == expected_schema(unstorable_context)
    end

    test "converges relationships, join tables, and indexes" do
      context = reconcile_context([Module1, Module2, Module3])

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
    end

    test "builds the indexes of the plan the context carries, and drops one it no longer names" do
      context = reconcile_context([Module1, Module2, Module3])
      table = "test_fixtures_entity_module3"

      wide = %{
        table: table,
        eq: MapSet.new(["b_id", "c_id"]),
        range: nil,
        range_sorted: false,
        order: [],
        nulls_first: MapSet.new(),
        null_checked: MapSet.new()
      }

      plan_with_wide =
        context.mapping
        |> IndexPlan.framework_needs()
        |> Enum.concat([wide])
        |> IndexPlan.select(context.mapping)

      reconcile(Map.put(context, :plan, plan_with_wide))

      # The wider index serves the lookup by b_id the framework needs, so b_id gets no index of its
      # own, while c_id, which it doesn't lead with, keeps one.
      assert Map.keys(Introspection.schema().tables[table].indexes) == [
               "test_fixtures_entity_module3_b_id_c_id_$idx",
               "test_fixtures_entity_module3_c_id_$idx"
             ]

      ExUnit.CaptureLog.capture_log(fn -> reconcile(context) end)

      assert Introspection.schema() == expected_schema(context)
    end

    test "converges a unique attribute's index" do
      context = reconcile_context([Module19])

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
    end

    test "converges the index of each key declared with unique" do
      context = reconcile_context([Module1, Module52])

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)

      assert Introspection.schema().tables["test_fixtures_entity_module52"].indexes[
               "test_fixtures_entity_module52_workspace_id_slug_$uidx"
             ] == %{columns: ["workspace_id", "slug"], nulls_distinct: false, unique: true}
    end

    test "converges the partial index of a key declared with a condition, and finds nothing to " <>
           "do on a second run" do
      context = reconcile_context([Module1, Module68])

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)

      assert Introspection.schema().tables["test_fixtures_entity_module68"].indexes[
               "test_fixtures_entity_module68_workspace_id_number_$uidx"
             ] == %{
               columns: ["workspace_id", "number"],
               not_null: ["number"],
               nulls_distinct: false,
               unique: true
             }

      assert reconcile(context).ops == []
    end

    test "replaces the index of a key that gains a condition" do
      name = "test_fixtures_entity_module68_workspace_id_number_$uidx"

      [Module1, Module68]
      |> reconcile_context()
      |> update_mapping_indexes(
        Module68,
        &Map.update!(&1, name, fn index -> Map.delete(index, :not_null) end)
      )
      |> reconcile()

      refute Map.has_key?(
               Introspection.schema().tables["test_fixtures_entity_module68"].indexes[name],
               :not_null
             )

      context = reconcile_context([Module1, Module68])
      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
    end

    test "replaces the index of a key whose condition changed" do
      name = "test_fixtures_entity_module68_workspace_id_number_$uidx"

      [Module1, Module68]
      |> reconcile_context()
      |> update_mapping_indexes(
        Module68,
        &Map.update!(&1, name, fn index -> %{index | not_null: ["workspace_id", "number"]} end)
      )
      |> reconcile()

      assert Introspection.schema().tables["test_fixtures_entity_module68"].indexes[name].not_null ==
               ["workspace_id", "number"]

      context = reconcile_context([Module1, Module68])
      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
    end

    test "renames an index standing under an old name instead of rebuilding it" do
      context = reconcile_context([Module19])
      reconcile(context)

      table = "test_fixtures_entity_module19"
      old_name = "test_fixtures_entity_module19_old_$uidx"
      new_name = "test_fixtures_entity_module19_slug_$uidx"

      rename_index_by_hand(table, new_name, old_name, true)

      result = reconcile(context)

      assert result.ops == [%{op: :rename_index, table: table, from: old_name, to: new_name}]
      assert Introspection.schema() == expected_schema(context)

      assert {:index, table, new_name} in registry()
      refute {:index, table, old_name} in registry()
    end

    test "leaves one registry row for a renamed index whatever stale rows stood before" do
      context = reconcile_context([Module19])
      reconcile(context)

      table = "test_fixtures_entity_module19"
      old_name = "test_fixtures_entity_module19_old_$uidx"
      new_name = "test_fixtures_entity_module19_slug_$uidx"

      rename_index_by_hand(table, new_name, old_name, true)

      insert_statement = """
      INSERT INTO "hologram_system"."reconciled_schema_object" ("kind", "table_name", "name")
      VALUES ('index', $1, $2), ('index', 'elsewhere', $3)
      """

      {:ok, _result} = Connection.query(insert_statement, [table, new_name, old_name])

      reconcile(context)

      index_rows =
        Enum.filter(registry(), fn {kind, _table_name, name} ->
          kind == :index and name in [old_name, new_name]
        end)

      assert index_rows == [{:index, table, new_name}]
    end

    test "raises for an unregistered index the model's definition matches" do
      context = reconcile_context([Module19])
      reconcile(context)

      table = "test_fixtures_entity_module19"
      hand_made_name = "hand_made_slug_index"

      rename_index_by_hand(
        table,
        "test_fixtures_entity_module19_slug_$uidx",
        hand_made_name,
        false
      )

      expected_msg =
        ~s(unknown index "hand_made_slug_index" in the hologram_data schema - ) <>
          "this schema is derived from the data model - move the object to another schema or remove it"

      assert_error RuntimeError, expected_msg, fn -> reconcile(context) end
    end

    test "converges an attribute that stops being unique" do
      reconcile(reconcile_context([Module19]))

      context =
        [Module19]
        |> reconcile_context()
        |> update_mapping_indexes(Module19, fn indexes ->
          Map.reject(indexes, fn {_name, index} -> index.unique end)
        end)

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
    end

    test "converges a unique to-one's reference index" do
      context = reconcile_context([Module26, Module27])

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)

      assert channel_indexes() == %{
               "test_fixtures_entity_module27_channel_id_$uidx" => %{
                 columns: ["channel_id"],
                 nulls_distinct: true,
                 unique: true
               }
             }
    end

    test "converges a to-one that becomes unique" do
      reconcile(non_unique_channel_context())

      context = reconcile_context([Module26, Module27])

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)

      assert channel_indexes() == %{
               "test_fixtures_entity_module27_channel_id_$uidx" => %{
                 columns: ["channel_id"],
                 nulls_distinct: true,
                 unique: true
               }
             }
    end

    test "converges a to-one that stops being unique" do
      reconcile(reconcile_context([Module26, Module27]))

      assert Map.keys(channel_indexes()) == ["test_fixtures_entity_module27_channel_id_$uidx"]

      context = non_unique_channel_context()

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)

      assert channel_indexes() == %{
               "test_fixtures_entity_module27_channel_id_$idx" => %{
                 columns: ["channel_id"],
                 nulls_distinct: true,
                 unique: false
               }
             }
    end

    test "converges a new required unique column on an empty table" do
      reconcile(reconcile_context([Module2]))

      context = unique_column_context(false)

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
    end

    test "converges a new optional unique column on a table with rows" do
      reconcile(reconcile_context([Module2]))
      insert_module2_rows(["abc", "def"])

      context = unique_column_context(true)

      reconcile(context)

      select_statement =
        ~s(SELECT "z" FROM "hologram_data"."test_fixtures_entity_module2" ORDER BY "c")

      {:ok, %{rows: rows}} = Connection.query(select_statement)

      assert rows == [[nil], [nil]]
      assert Introspection.schema() == expected_schema(context)
    end

    test "converges enum types" do
      context = reconcile_context([Module4])

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
    end

    test "converges a role type with no values and finds it converged on the next run" do
      context =
        Reflection.list_entities()
        |> reconcile_context_with_grant_store()
        |> update_mapping_column(RoleGrant, "role", &%{&1 | enum_values: []})

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)

      result = reconcile(context)

      assert result.ops == []
      assert Introspection.schema() == expected_schema(context)
    end

    test "converges additive model changes" do
      reconcile(reconcile_context([Module1]))
      context = reconcile_context([Module1, Module4])

      result = reconcile(context)

      assert result.status == :managed
      assert Introspection.schema() == expected_schema(context)
    end

    test "converges destructive model changes and cleans the registry" do
      reconcile(reconcile_context([Module1, Module4]))
      context = reconcile_context([Module1])

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
      refute {:table, nil, "test_fixtures_entity_module4"} in registry()
      refute {:enum, nil, "test_fixtures_entity_module4_c_$enum"} in registry()
    end

    test "converges a data-dependent type change when the rows allow it" do
      reconcile(reconcile_context([Module2]))
      insert_module2_row("NULL", "' 123 '")

      context =
        [Module2]
        |> reconcile_context()
        |> update_mapping_column(Module2, "c", &%{&1 | sql_type: "int8", collation: nil})

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
    end

    # A run sets UTC for the sandbox's whole transaction, so the zone is set again after the one
    # that creates the table.
    test "converts a date to UTC midnight in a session outside UTC" do
      reconcile(reconcile_context([Module4]))
      insert_module4_row("x")

      context =
        [Module4]
        |> reconcile_context()
        |> update_mapping_column(Module4, "a", &%{&1 | sql_type: "timestamptz"})

      {:ok, _result} = Connection.query("SET LOCAL TimeZone TO 'America/New_York'")

      reconcile(context)

      {:ok, %{rows: rows}} = Connection.query(~s(SELECT "a" FROM #{@module4_table}))

      assert rows == [[~U[2026-01-01 00:00:00.000000Z]]]
    end

    test "converts a UTC midnight to its date in a session outside UTC" do
      reconcile(reconcile_context([Module4]))
      insert_module4_row("x")

      context =
        [Module4]
        |> reconcile_context()
        |> update_mapping_column(Module4, "b", &%{&1 | sql_type: "date"})

      {:ok, _result} = Connection.query("SET LOCAL TimeZone TO 'America/New_York'")

      reconcile(context)

      {:ok, %{rows: rows}} = Connection.query(~s(SELECT "b" FROM #{@module4_table}))

      assert rows == [[~D[2026-01-01]]]
    end

    test "converges an enum value removal when no rows hold it" do
      reconcile(reconcile_context([Module4]))

      context =
        [Module4]
        |> reconcile_context()
        |> update_mapping_column(Module4, "c", &%{&1 | enum_values: ["x"]})

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
    end

    test "fills NULLs with the declared default when making a column required" do
      reconcile(reconcile_context([Module2]))
      insert_module2_row("NULL", "'abc'")

      context =
        [Module2]
        |> reconcile_context()
        |> update_mapping_column(Module2, "b", &%{&1 | default: 42, null: false})

      reconcile(context)

      select_statement =
        ~s(SELECT "b" FROM "hologram_data"."test_fixtures_entity_module2")

      {:ok, %{rows: rows}} = Connection.query(select_statement)

      assert rows == [[42]]
      assert Introspection.schema() == expected_schema(context)
    end

    test "fills NULLs with an enum value the run adds" do
      reconcile(optional_enum_context())
      insert_module4_rows([nil, "y"])

      context = added_enum_default_context()
      reconcile(context)

      assert module4_c_values() == ["z", "y"]
      assert Introspection.schema() == expected_schema(context)
      assert reconcile(context).ops == []
    end

    test "fills NULLs with an enum value the run adds under a key that stands" do
      reconcile(with_a_c_key(optional_enum_context()))
      insert_module4_rows([nil, "y"])

      context = with_a_c_key(added_enum_default_context())
      reconcile(context)

      assert module4_c_values() == ["z", "y"]
      assert Introspection.schema() == expected_schema(context)
    end

    test "fills NULLs with a value the run adds to an enum type under an old name" do
      reconcile(optional_enum_context())
      insert_module4_rows([nil, "y"])

      rename_enum_type_by_hand(
        "test_fixtures_entity_module4_c_$enum",
        "test_fixtures_entity_module4_old_$enum"
      )

      context = added_enum_default_context()
      reconcile(context)

      assert module4_c_values() == ["z", "y"]
      assert Introspection.schema() == expected_schema(context)
    end

    test "makes a column of an empty table required with an enum value the run adds as its default" do
      reconcile(optional_enum_context())

      context = added_enum_default_context()
      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
    end

    test "doesn't rewrite the table for an enum value the run adds when no row holds NULL" do
      reconcile(optional_enum_context())
      insert_module4_rows(["x", "y"])
      file = module4_file()

      context = added_enum_default_context()
      reconcile(context)

      assert module4_file() == file
      assert module4_c_values() == ["x", "y"]
      assert Introspection.schema() == expected_schema(context)
    end

    test "neither returns nor logs the rebuild that makes an enum value the run adds usable" do
      reconcile(optional_enum_context())
      insert_module4_rows([nil])

      {result, log} =
        ExUnit.CaptureLog.with_log(fn -> reconcile(added_enum_default_context()) end)

      assert Enum.map(result.ops, & &1.op) == [:add_enum_value, :alter_column]
      refute log =~ "rebuilt enum type"
    end

    test "raises when filling NULLs with an enum value the run adds makes rows repeat a key" do
      optional_context = with_a_c_key(optional_enum_context())
      reconcile(optional_context)
      insert_module4_rows([nil, nil])

      expected_msg =
        ~s(cannot make column "c" on table "test_fixtures_entity_module4" required - ) <>
          ~s{filling its NULLs with the default would make 1 key repeat over ("a", "c") - } <>
          "fix the data, keep the attribute optional: true, or drop the unique declaration " <>
          "before making it required"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(with_a_c_key(added_enum_default_context()))
      end

      assert Introspection.schema() == expected_schema(optional_context)
    end

    test "fills the sort and search keys of a string it fills when making the string required" do
      optional_context =
        [Module2]
        |> reconcile_context()
        |> update_mapping_column(Module2, "c", &%{&1 | null: true})

      reconcile(optional_context)
      insert_module2_row("NULL", "NULL")

      long_default = "Abc" <> String.duplicate("x", 70)

      context =
        [Module2]
        |> reconcile_context()
        |> update_mapping_column(Module2, "c", &%{&1 | default: long_default})

      reconcile(context)

      select_statement =
        ~s(SELECT "c", "c_$sort", "c_$search" FROM "hologram_data"."test_fixtures_entity_module2")

      {:ok, %{rows: rows}} = Connection.query(select_statement)

      assert rows == [
               [long_default, SortKey.compute(long_default), SortKey.search_key(long_default)]
             ]
    end

    test "fills existing rows with the declared default when adding a required column" do
      reconcile(reconcile_context([Module2]))
      insert_module2_row("NULL", "'abc'")

      new_column = %{
        name: "z",
        type: :integer,
        sql_type: "int8",
        collation: nil,
        enum_values: nil,
        default: 7,
        null: false,
        references: nil,
        fk_constraint: nil,
        source: {:attribute, :z}
      }

      context =
        update_in(reconcile_context([Module2]), [:mapping, Module2, :columns], fn columns ->
          [new_column | columns]
        end)

      reconcile(context)

      select_statement =
        ~s(SELECT "z" FROM "hologram_data"."test_fixtures_entity_module2")

      {:ok, %{rows: rows}} = Connection.query(select_statement)

      assert rows == [[7]]
      assert Introspection.schema() == expected_schema(context)
    end

    test "fills the sort-key companion of a column it adds" do
      reconcile(reconcile_context([Module2]))
      insert_module2_rows(["Zürich", "apple"])
      {:ok, _result} = Connection.query(~s(ALTER TABLE #{@module2_table} DROP COLUMN "c_$sort"))

      context = reconcile_context([Module2])

      reconcile(context)

      assert module2_sort_pairs() == [["apple", "apple"], ["Zürich", "zurich"]]
      assert Introspection.schema() == expected_schema(context)
    end

    test "fills a companion whose source is cast to text in the same run" do
      reconcile(reconcile_context([Module2]))
      insert_module2_rows(["10", "9"])

      {:ok, _result} = Connection.query(~s(ALTER TABLE #{@module2_table} DROP COLUMN "c_$sort"))

      {:ok, _result} =
        Connection.query(
          ~s(ALTER TABLE #{@module2_table} ALTER COLUMN "c" TYPE int8 USING "c"::int8)
        )

      context = reconcile_context([Module2])

      reconcile(context)

      assert module2_sort_pairs() == [["10", "10"], ["9", "9"]]
    end

    test "logs each destructive action after the run" do
      reconcile(reconcile_context([Module1, Module4]))
      context = reconcile_context([Module1])

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          reconcile(context)
        end)

      assert log =~
               ~s(Hologram: schema reconciliation dropped table "test_fixtures_entity_module4")

      assert log =~
               ~s(Hologram: schema reconciliation dropped enum type "test_fixtures_entity_module4_c_$enum")
    end

    test "moves a column off an enum type whose name a new column takes" do
      reconcile(reconcile_context([Module4]))
      insert_module4_row("y")

      new_column = %{
        name: "e",
        type: :enum,
        sql_type: "test_fixtures_entity_module4_c_$enum",
        collation: nil,
        enum_values: ["p"],
        default: nil,
        null: true,
        references: nil,
        fk_constraint: nil,
        source: {:attribute, :e}
      }

      context =
        [Module4]
        |> reconcile_context()
        |> update_mapping_column(
          Module4,
          "c",
          &%{&1 | sql_type: "test_fixtures_entity_module4_status_$enum"}
        )
        |> update_in([:mapping, Module4, :columns], &[new_column | &1])

      log = ExUnit.CaptureLog.capture_log(fn -> reconcile(context) end)

      {:ok, %{rows: rows}} =
        Connection.query(~s{SELECT "c"::text, pg_typeof("c")::text FROM #{@module4_table}})

      assert rows == [["y", ~s(hologram_data."test_fixtures_entity_module4_status_$enum")]]
      assert Introspection.schema() == expected_schema(context)

      assert log =~
               ~s(Hologram: schema reconciliation dropped enum type "test_fixtures_entity_module4_c_$enum")

      refute log =~ "$old"

      registry = registry()

      assert {:enum, nil, "test_fixtures_entity_module4_c_$enum"} in registry
      assert {:enum, nil, "test_fixtures_entity_module4_status_$enum"} in registry
      refute {:enum, nil, "test_fixtures_entity_module4_c_$enum_$old"} in registry
    end

    test "refuses moving a column off an enum type whose rows hold a value the new type lacks" do
      reconcile(reconcile_context([Module4]))
      insert_module4_row("y")

      new_column = %{
        name: "e",
        type: :enum,
        sql_type: "test_fixtures_entity_module4_c_$enum",
        collation: nil,
        enum_values: ["p"],
        default: nil,
        null: true,
        references: nil,
        fk_constraint: nil,
        source: {:attribute, :e}
      }

      context =
        [Module4]
        |> reconcile_context()
        |> update_mapping_column(
          Module4,
          "c",
          &%{&1 | sql_type: "test_fixtures_entity_module4_status_$enum", enum_values: ["x"]}
        )
        |> update_in([:mapping, Module4, :columns], &[new_column | &1])

      expected_msg =
        ~s(found 1 row in "test_fixtures_entity_module4"."c" ) <>
          "holding removed enum value 'y' - update the rows or re-add the value"

      assert_error RuntimeError, expected_msg, fn -> reconcile(context) end

      enum_types = Introspection.schema().enum_types

      assert Map.has_key?(enum_types, "test_fixtures_entity_module4_c_$enum")
      refute Map.has_key?(enum_types, "test_fixtures_entity_module4_c_$enum_$old")
      refute Map.has_key?(enum_types, "test_fixtures_entity_module4_status_$enum")
    end

    test "refuses a hand-made type holding the name a replaced enum type moves aside to" do
      reconcile(reconcile_context([Module4]))

      {:ok, _result} =
        Connection.query(
          ~s{CREATE TYPE "hologram_data"."test_fixtures_entity_module4_c_$enum_$old" AS ENUM ('z')}
        )

      new_column = %{
        name: "e",
        type: :enum,
        sql_type: "test_fixtures_entity_module4_c_$enum",
        collation: nil,
        enum_values: ["p"],
        default: nil,
        null: true,
        references: nil,
        fk_constraint: nil,
        source: {:attribute, :e}
      }

      context =
        [Module4]
        |> reconcile_context()
        |> update_mapping_column(
          Module4,
          "c",
          &%{&1 | sql_type: "test_fixtures_entity_module4_status_$enum"}
        )
        |> update_in([:mapping, Module4, :columns], &[new_column | &1])

      expected_msg =
        ~s(unknown enum type "test_fixtures_entity_module4_c_$enum_$old" in the hologram_data schema - ) <>
          "this schema is derived from the data model - move the object to another schema or remove it"

      assert_error RuntimeError, expected_msg, fn -> reconcile(context) end
    end

    test "removes the revision key of a column it drops and keeps the others" do
      reconcile(reconcile_context([Module2]))
      insert_module2_row(7, ~s('x'))

      {:ok, _result} =
        Connection.query(~s(UPDATE #{@module2_table} SET "$revisions" = '{"a": 1, "b": 2}'))

      context =
        [Module2]
        |> reconcile_context()
        |> update_in([:mapping, Module2, :columns], fn columns ->
          Enum.reject(columns, &(&1.name == "b"))
        end)

      ExUnit.CaptureLog.capture_log(fn -> reconcile(context) end)

      {:ok, %{rows: [[revisions]]}} =
        Connection.query(~s(SELECT "$revisions" FROM #{@module2_table}))

      assert revisions == %{"a" => 1}
    end

    test "renames a join table standing under an old name, keeping its links" do
      context = reconcile_context([Module1, Module2, Module3])
      reconcile(context)
      insert_module3_link()

      old_name = "test_fixtures_entity_module3_old_$join"
      rename_join_table_by_hand(old_name, true)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert reconcile(context).ops == [
                   %{op: :rename_table, from: old_name, to: @module3_join_table}
                 ]
        end)

      assert log =~
               ~s(Hologram: schema reconciliation renamed join table "#{old_name}" to "#{@module3_join_table}", ) <>
                 "keeping its links. If relationship :a of Hologram.Test.Fixtures.Entity.Module3 " <>
                 "is a new relationship, not a rename, delete its links or reset the database"

      assert Introspection.schema() == expected_schema(context)

      {:ok, %{rows: rows}} =
        Connection.query(
          ~s|SELECT count(*) FROM "hologram_data".#{Mapper.quote_identifier(@module3_join_table)}|
        )

      assert rows == [[1]]

      registry = registry()

      assert {:table, nil, @module3_join_table} in registry
      assert {:column, @module3_join_table, "source_id"} in registry

      refute Enum.any?(registry, fn {_kind, table_name, name} ->
               old_name in [table_name, name]
             end)
    end

    test "renames a join table with its constraints, registry included" do
      reconcile(reconcile_context([Module1, Module2, Module3]))
      insert_module3_link()

      new_name = "test_fixtures_entity_module3_z_$join"

      context =
        [Module1, Module2, Module3]
        |> reconcile_context()
        |> update_in([:mapping, Module3, :join_tables], fn [join_table] ->
          [
            %{
              join_table
              | name: new_name,
                pk_constraint: "#{new_name}_$pk",
                source_fk_constraint: "#{new_name}_source_id_$fk",
                target_fk_constraint: "#{new_name}_target_id_$fk"
            }
          ]
        end)

      ExUnit.CaptureLog.capture_log(fn ->
        op_kinds = Enum.map(reconcile(context).ops, & &1.op)

        assert op_kinds == [
                 :rename_table,
                 :rename_constraint,
                 :rename_constraint,
                 :rename_constraint
               ]
      end)

      assert Introspection.schema() == expected_schema(context)

      {:ok, %{rows: rows}} =
        Connection.query(
          ~s|SELECT count(*) FROM "hologram_data".#{Mapper.quote_identifier(new_name)}|
        )

      assert rows == [[1]]

      registry_rows =
        registry()
        |> Enum.filter(fn {_kind, table_name, name} -> new_name in [table_name, name] end)
        |> Enum.sort()

      assert registry_rows == [
               {:column, new_name, "source_id"},
               {:column, new_name, "target_id"},
               {:constraint, new_name, "#{new_name}_$pk"},
               {:constraint, new_name, "#{new_name}_source_id_$fk"},
               {:constraint, new_name, "#{new_name}_target_id_$fk"},
               {:index, new_name,
                "test_fixtures_entity_module3_a_$join_target_id_source_id_$idx"},
               {:table, nil, new_name}
             ]
    end

    test "renames a join table whatever stale registry rows stood under its new name" do
      context = reconcile_context([Module1, Module2, Module3])
      reconcile(context)

      old_name = "test_fixtures_entity_module3_old_$join"
      rename_join_table_by_hand(old_name, true)

      insert_statement = """
      INSERT INTO "hologram_system"."reconciled_schema_object" ("kind", "table_name", "name")
      VALUES ('table', NULL, $1), ('column', $1, 'source_id')
      """

      {:ok, _result} = Connection.query(insert_statement, [@module3_join_table])

      ExUnit.CaptureLog.capture_log(fn -> reconcile(context) end)

      registry_rows =
        Enum.filter(registry(), fn {_kind, table_name, name} ->
          @module3_join_table in [table_name, name] or old_name in [table_name, name]
        end)

      assert Enum.sort(registry_rows) == [
               {:column, @module3_join_table, "source_id"},
               {:column, @module3_join_table, "target_id"},
               {:constraint, @module3_join_table, "#{@module3_join_table}_$pk"},
               {:constraint, @module3_join_table, "#{@module3_join_table}_source_id_$fk"},
               {:constraint, @module3_join_table, "#{@module3_join_table}_target_id_$fk"},
               {:index, @module3_join_table, "#{@module3_join_table}_target_id_source_id_$idx"},
               {:table, nil, @module3_join_table}
             ]
    end

    test "raises for an unregistered join-shaped table the model's ends match" do
      context = reconcile_context([Module1, Module2, Module3])
      reconcile(context)

      rename_join_table_by_hand("hand_made_links", false)

      expected_msg =
        ~s(unknown table "hand_made_links" in the hologram_data schema - ) <>
          "this schema is derived from the data model - move the object to another schema or remove it"

      assert_error RuntimeError, expected_msg, fn -> reconcile(context) end
    end

    test "raises for a hand-created table in hologram_data" do
      reconcile(reconcile_context([Module1]))

      {:ok, _result} = Connection.query(~s{CREATE TABLE "hologram_data"."alien" ("x" int8)})

      expected_msg =
        ~s(unknown table "alien" in the hologram_data schema - ) <>
          "this schema is derived from the data model - move the object to another schema or remove it"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(reconcile_context([Module1]))
      end
    end

    test "raises for a hand-added column on a managed table" do
      reconcile(reconcile_context([Module1]))

      alter_statement =
        ~s(ALTER TABLE "hologram_data"."test_fixtures_entity_module1" ADD COLUMN "extra" int8)

      {:ok, _result} = Connection.query(alter_statement)

      expected_msg =
        ~s(unknown column "extra" on table "test_fixtures_entity_module1" ) <>
          "in the hologram_data schema - this schema is derived from the data model - " <>
          "move the object to another schema or remove it"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(reconcile_context([Module1]))
      end
    end

    test "raises for an unsupported type change" do
      reconcile(reconcile_context([Module2]))

      context =
        [Module2]
        |> reconcile_context()
        |> update_mapping_column(Module2, "c", &%{&1 | sql_type: "boolean", collation: nil})

      expected_msg =
        ~s(changing column "c" on table "test_fixtures_entity_module2" ) <>
          "from text to boolean is not supported - " <>
          "remove the attribute and re-add it with the new type"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    test "raises for a data-dependent type change blocked by existing rows" do
      reconcile(reconcile_context([Module2]))
      insert_module2_row("NULL", "'abc'")

      context =
        [Module2]
        |> reconcile_context()
        |> update_mapping_column(Module2, "c", &%{&1 | sql_type: "int8", collation: nil})

      expected_msg =
        ~s(1 row in "test_fixtures_entity_module2"."c" ) <>
          "cannot convert from text to int8 - " <>
          "fix the data or remove the attribute and re-add it with the new type"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    test "raises for a datetime off UTC midnight that a session outside UTC would convert to a date" do
      reconcile(reconcile_context([Module4]))

      # Midnight in New York.
      insert_module4_row("x", "2026-01-01 05:00:00+00")

      context =
        [Module4]
        |> reconcile_context()
        |> update_mapping_column(Module4, "b", &%{&1 | sql_type: "date"})

      {:ok, _result} = Connection.query("SET LOCAL TimeZone TO 'America/New_York'")

      expected_msg =
        ~s(1 row in "test_fixtures_entity_module4"."b" ) <>
          "cannot convert from timestamptz to date - " <>
          "fix the data or remove the attribute and re-add it with the new type"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    test "raises when a type change makes rows repeat a unique value" do
      reconcile(unique_c_context())
      insert_module2_rows(["1", "01"])

      context =
        update_mapping_column(
          unique_c_context(),
          Module2,
          "c",
          &%{&1 | sql_type: "int8", collation: nil}
        )

      expected_msg =
        ~s(cannot change column "c" on table "test_fixtures_entity_module2" ) <>
          ~s{from text to int8 - 1 key over ("c") would repeat once converted - } <>
          "fix the data, or drop the unique declaration before changing the type"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end

      assert Introspection.schema() == expected_schema(unique_c_context())
    end

    test "raises when a type change makes rows repeat a key" do
      reconcile(key_over_b_c_context([Module2]))
      insert_module2_rows(["1", "1.0", "2"])

      {:ok, _result} =
        Connection.query(~s(UPDATE "hologram_data"."test_fixtures_entity_module2" SET "b" = 5))

      context =
        [Module2]
        |> key_over_b_c_context()
        |> update_mapping_column(Module2, "c", &%{&1 | sql_type: "float8", collation: nil})

      expected_msg =
        ~s(cannot change column "c" on table "test_fixtures_entity_module2" ) <>
          ~s{from text to float8 - 1 key over ("b", "c") would repeat once converted - } <>
          "fix the data, or drop the unique declaration before changing the type"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    # The index does not stand when the type changes, so the refusal is the index build's.
    test "leaves rows a type change makes repeat a key the run builds to the index build" do
      reconcile(reconcile_context([Module2]))
      insert_module2_rows(["1", "01"])

      context =
        update_mapping_column(
          unique_c_context(),
          Module2,
          "c",
          &%{&1 | sql_type: "int8", collation: nil}
        )

      expected_msg =
        ~s{found 1 duplicate key in "test_fixtures_entity_module2" over ("c") - } <>
          "a unique index cannot be built while rows repeat a key - " <>
          "update the rows or drop the unique declaration"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    # int8 to float8 has no row check of its own: every value converts, and two past 2^53
    # convert to one.
    test "raises when an integer to float change makes rows repeat a key" do
      reconcile(key_over_b_c_context([Module2]))
      insert_module2_rows(["abc", "abc"])

      Enum.each([{1, 9_007_199_254_740_992}, {2, 9_007_199_254_740_993}], fn {index, value} ->
        {:ok, _result} =
          Connection.query("""
          UPDATE "hologram_data"."test_fixtures_entity_module2" SET "b" = #{value}
          WHERE "id" = '00000000-0000-0000-0000-00000000000#{index}'
          """)
      end)

      context =
        [Module2]
        |> key_over_b_c_context()
        |> update_mapping_column(Module2, "b", &%{&1 | sql_type: "float8"})

      expected_msg =
        ~s(cannot change column "b" on table "test_fixtures_entity_module2" ) <>
          ~s{from int8 to float8 - 1 key over ("b", "c") would repeat once converted - } <>
          "fix the data, or drop the unique declaration before changing the type"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    # Neither change alone makes the rows repeat the key: ("1", "01") and ("01", "1") do
    # once both columns are integers. Each change asks against the rows as the one before
    # left them.
    test "raises when two type changes together make rows repeat a key" do
      context = two_string_key_context()

      reconcile(context)

      Enum.each([{1, "1", "01"}, {2, "01", "1"}], fn {index, y_value, z_value} ->
        {:ok, _result} =
          Connection.query("""
          INSERT INTO "hologram_data"."test_fixtures_entity_module2"
            ("id", "a", "b", "c", "y", "z", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
          VALUES ('00000000-0000-0000-0000-00000000000#{index}', TRUE, NULL, 'abc',
                  '#{y_value}', '#{z_value}',
                  '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
          """)
      end)

      changed_context =
        context
        |> update_mapping_column(Module2, "y", &%{&1 | sql_type: "int8", collation: nil})
        |> update_mapping_column(Module2, "z", &%{&1 | sql_type: "int8", collation: nil})

      expected_msg =
        ~s(cannot change column "z" on table "test_fixtures_entity_module2" ) <>
          ~s{from text to int8 - 1 key over ("y", "z") would repeat once converted - } <>
          "fix the data, or drop the unique declaration before changing the type"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(changed_context)
      end
    end

    test "changes the type of a key's column when no rows repeat the key once converted" do
      reconcile(key_over_b_c_context([Module2]))
      insert_module2_rows(["1", "01"])

      {:ok, _result} =
        Connection.query("""
        UPDATE "hologram_data"."test_fixtures_entity_module2" SET "b" = 5
        WHERE "id" = '00000000-0000-0000-0000-000000000001'
        """)

      context =
        [Module2]
        |> key_over_b_c_context()
        |> update_mapping_column(Module2, "c", &%{&1 | sql_type: "int8", collation: nil})

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
    end

    test "raises when making a column required while rows hold NULL" do
      reconcile(reconcile_context([Module2]))
      insert_module2_row("NULL", "'abc'")

      context =
        [Module2]
        |> reconcile_context()
        |> update_mapping_column(Module2, "b", &%{&1 | null: false})

      expected_msg =
        ~s(cannot make column "b" on table "test_fixtures_entity_module2" required - ) <>
          "found 1 row with NULL - " <>
          "declare default: <value>, keep the attribute optional: true, or fix the data"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    # A relationship declares no default, so it isn't offered one.
    test "raises when making a to-one column required while rows hold NULL" do
      column = %{
        name: "z_id",
        type: :uuid,
        sql_type: "uuid",
        collation: nil,
        enum_values: nil,
        default: nil,
        null: true,
        references: "test_fixtures_entity_module2",
        fk_constraint: "test_fixtures_entity_module2_z_id_$fk",
        source: {:relationship, :z}
      }

      optional_context =
        update_in(reconcile_context([Module2]), [:mapping, Module2, :columns], fn columns ->
          [column | columns]
        end)

      reconcile(optional_context)
      insert_module2_row("NULL", "'abc'")

      context = update_mapping_column(optional_context, Module2, "z_id", &%{&1 | null: false})

      expected_msg =
        ~s(cannot make column "z_id" on table "test_fixtures_entity_module2" required - ) <>
          "found 1 row with NULL - keep the relationship optional: true, or fix the data"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    test "raises when adding a required column to a table with rows" do
      reconcile(reconcile_context([Module2]))
      insert_module2_row("NULL", "'abc'")

      new_column = %{
        name: "z",
        type: :integer,
        sql_type: "int8",
        collation: nil,
        enum_values: nil,
        default: nil,
        null: false,
        references: nil,
        fk_constraint: nil,
        source: {:attribute, :z}
      }

      context =
        update_in(reconcile_context([Module2]), [:mapping, Module2, :columns], fn columns ->
          [new_column | columns]
        end)

      expected_msg =
        ~s(cannot add required column "z" to table "test_fixtures_entity_module2" - ) <>
          "1 existing row would have no value - " <>
          "declare default: <value>, make the attribute optional: true, or clear the rows"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    # A relationship declares no default, so it isn't offered one.
    test "raises when adding a required to-one column to a table with rows" do
      reconcile(reconcile_context([Module2]))
      insert_module2_row("NULL", "'abc'")

      new_column = %{
        name: "z_id",
        type: :uuid,
        sql_type: "uuid",
        collation: nil,
        enum_values: nil,
        default: nil,
        null: false,
        references: "test_fixtures_entity_module2",
        fk_constraint: "test_fixtures_entity_module2_z_id_$fk",
        source: {:relationship, :z}
      }

      context =
        update_in(reconcile_context([Module2]), [:mapping, Module2, :columns], fn columns ->
          [new_column | columns]
        end)

      expected_msg =
        ~s(cannot add required column "z_id" to table "test_fixtures_entity_module2" - ) <>
          "1 existing row would have no value - " <>
          "make the relationship optional: true, or clear the rows"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    # A unique attribute can't declare a default, so it isn't offered one.
    test "raises when adding a required unique column to a table with rows" do
      reconcile(reconcile_context([Module2]))
      insert_module2_row("NULL", "'abc'")

      expected_msg =
        ~s(cannot add required column "z" to table "test_fixtures_entity_module2" - ) <>
          "1 existing row would have no value - " <>
          "make the attribute optional: true, or clear the rows"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(unique_column_context(false))
      end
    end

    test "raises when making a unique column required while rows hold NULL" do
      reconcile(unique_column_context(true))
      insert_module2_row("NULL", "'abc'")

      expected_msg =
        ~s(cannot make column "z" on table "test_fixtures_entity_module2" required - ) <>
          "found 1 row with NULL - keep the attribute optional: true, or fix the data"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(unique_column_context(false))
      end
    end

    # No member declares a join table's column, so only the rows can give way.
    test "raises when adding a join table's column back to a table with rows" do
      context = reconcile_context([Module1, Module2, Module3])
      reconcile(context)
      insert_module3_link()

      {:ok, _result} =
        Connection.query(
          ~s(ALTER TABLE "hologram_data".#{Mapper.quote_identifier(@module3_join_table)} DROP COLUMN "source_id" CASCADE)
        )

      expected_msg =
        ~s(cannot add required column "source_id" to table "#{@module3_join_table}" - ) <>
          "1 existing row would have no value - clear the rows"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    # The default fills nothing beside the type change, so it isn't offered.
    test "raises for a combined type change and tightening with NULLs despite a default" do
      reconcile(reconcile_context([Module2]))
      insert_module2_row("NULL", "'abc'")

      context =
        [Module2]
        |> reconcile_context()
        |> update_mapping_column(
          Module2,
          "b",
          &%{&1 | default: 4.2, sql_type: "float8", null: false}
        )

      expected_msg =
        ~s(cannot make column "b" on table "test_fixtures_entity_module2" required - ) <>
          "found 1 row with NULL - keep the attribute optional: true, or fix the data"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    test "renames an enum type standing under an old name, keeping its column's values" do
      context = reconcile_context([Module4])
      reconcile(context)
      insert_module4_row("y")

      enum_type = "test_fixtures_entity_module4_c_$enum"
      old_name = "test_fixtures_entity_module4_old_$enum"
      rename_enum_type_by_hand(enum_type, old_name)

      assert reconcile(context).ops == [
               %{op: :rename_enum_type, from: old_name, to: enum_type}
             ]

      assert Introspection.schema() == expected_schema(context)

      {:ok, %{rows: rows}} =
        Connection.query(~s(SELECT "c"::text FROM "hologram_data"."test_fixtures_entity_module4"))

      assert rows == [["y"]]

      assert {:enum, nil, enum_type} in registry()
      refute {:enum, nil, old_name} in registry()
    end

    test "refuses a renamed enum type losing a value rows still hold" do
      reconcile(reconcile_context([Module4]))
      insert_module4_row("y")

      rename_enum_type_by_hand(
        "test_fixtures_entity_module4_c_$enum",
        "test_fixtures_entity_module4_old_$enum"
      )

      context =
        [Module4]
        |> reconcile_context()
        |> update_mapping_column(Module4, "c", &%{&1 | enum_values: ["x"]})

      expected_msg =
        ~s(found 1 row in "test_fixtures_entity_module4"."c" ) <>
          "holding removed enum value 'y' - update the rows or re-add the value"

      assert_error RuntimeError, expected_msg, fn -> reconcile(context) end

      old_name = "test_fixtures_entity_module4_old_$enum"

      assert Map.has_key?(Introspection.schema().enum_types, old_name)
      assert {:enum, nil, old_name} in registry()
    end

    test "renames an enum type under an old name and adds a value to it" do
      reconcile(reconcile_context([Module4]))
      insert_module4_row("y")

      enum_type = "test_fixtures_entity_module4_c_$enum"
      rename_enum_type_by_hand(enum_type, "test_fixtures_entity_module4_old_$enum")

      context =
        [Module4]
        |> reconcile_context()
        |> update_mapping_column(Module4, "c", &%{&1 | enum_values: ["x", "y", "z"]})

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
      assert Introspection.schema().enum_types[enum_type] == ["x", "y", "z"]

      {:ok, %{rows: rows}} =
        Connection.query(~s(SELECT "c"::text FROM "hologram_data"."test_fixtures_entity_module4"))

      assert rows == [["y"]]
    end

    test "renames an enum type under an old name and rebuilds it without a value no row holds" do
      reconcile(reconcile_context([Module4]))
      insert_module4_row("x")

      enum_type = "test_fixtures_entity_module4_c_$enum"
      rename_enum_type_by_hand(enum_type, "test_fixtures_entity_module4_old_$enum")

      context =
        [Module4]
        |> reconcile_context()
        |> update_mapping_column(Module4, "c", &%{&1 | enum_values: ["x"]})

      ExUnit.CaptureLog.capture_log(fn -> reconcile(context) end)

      assert Introspection.schema() == expected_schema(context)
      assert Introspection.schema().enum_types[enum_type] == ["x"]

      {:ok, %{rows: rows}} =
        Connection.query(~s(SELECT "c"::text FROM "hologram_data"."test_fixtures_entity_module4"))

      assert rows == [["x"]]
    end

    test "raises for an unregistered enum type the model's column matches" do
      context = reconcile_context([Module4])
      reconcile(context)

      enum_type = "test_fixtures_entity_module4_c_$enum"

      {:ok, _result} =
        Connection.query(
          ~s(ALTER TYPE "hologram_data".#{Mapper.quote_identifier(enum_type)} RENAME TO "hand_made_status")
        )

      {:ok, _result} =
        Connection.query(
          ~s(DELETE FROM "hologram_system"."reconciled_schema_object" WHERE "kind" = 'enum' AND "name" = $1),
          [enum_type]
        )

      expected_msg =
        ~s(unknown enum type "hand_made_status" in the hologram_data schema - ) <>
          "this schema is derived from the data model - move the object to another schema or remove it"

      assert_error RuntimeError, expected_msg, fn -> reconcile(context) end
    end

    test "raises when removing an enum value that rows still hold" do
      reconcile(reconcile_context([Module4]))

      insert_statement = """
      INSERT INTO "hologram_data"."test_fixtures_entity_module4"
        ("id", "a", "b", "c", "d", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      VALUES ('00000000-0000-0000-0000-000000000001', '2026-01-01', '2026-01-01 00:00:00+00',
              'y', 1.5, '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
      """

      {:ok, _result} = Connection.query(insert_statement)

      context =
        [Module4]
        |> reconcile_context()
        |> update_mapping_column(Module4, "c", &%{&1 | enum_values: ["x"]})

      expected_msg =
        ~s(found 1 row in "test_fixtures_entity_module4"."c" ) <>
          "holding removed enum value 'y' - update the rows or re-add the value"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    test "raises when adding a unique index over rows that repeat a value" do
      reconcile(reconcile_context([Module2]))
      insert_module2_rows(["abc", "abc"])

      context =
        [Module2]
        |> reconcile_context()
        |> update_mapping_indexes(Module2, fn indexes ->
          Map.put(indexes, "test_fixtures_entity_module2_c_$uidx", %{
            columns: ["c"],
            nulls_distinct: true,
            unique: true
          })
        end)

      expected_msg =
        ~s{found 1 duplicate key in "test_fixtures_entity_module2" over ("c") - } <>
          "a unique index cannot be built while rows repeat a key - " <>
          "update the rows or drop the unique declaration"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    test "raises when a key over a column added with a default meets rows repeating the rest" do
      reconcile(reconcile_context([Module2]))
      insert_module2_rows(["abc", "abc"])

      assert_error RuntimeError, duplicate_c_z_key_msg(), fn ->
        reconcile(key_over_added_column_context("en", false))
      end
    end

    test "builds a key over a column added with a default when no rows repeat the rest" do
      reconcile(reconcile_context([Module2]))
      insert_module2_rows(["abc", "abd"])

      context = key_over_added_column_context("en", false)
      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
    end

    test "raises when a key over a column added without a default meets rows repeating the rest" do
      reconcile(reconcile_context([Module2]))
      insert_module2_rows(["abc", "abc"])

      assert_error RuntimeError, duplicate_c_z_key_msg(), fn ->
        reconcile(key_over_added_column_context(nil, true))
      end
    end

    # An optional column's default fills no existing row, so the rows hold NULL in it.
    test "raises when a key over an optional column added with a default meets rows repeating " <>
           "the rest" do
      reconcile(reconcile_context([Module2]))
      insert_module2_rows(["abc", "abc"])

      assert_error RuntimeError, duplicate_c_z_key_msg(), fn ->
        reconcile(key_over_added_column_context("en", true))
      end
    end

    test "raises when adding a key over rows that repeat it through nil" do
      reconcile(reconcile_context([Module2]))
      insert_module2_rows(["abc", "abc"])

      expected_msg =
        ~s{found 1 duplicate key in "test_fixtures_entity_module2" over ("b", "c") - } <>
          "a unique index cannot be built while rows repeat a key - " <>
          "update the rows or drop the unique declaration"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(key_over_b_c_context([Module2], false))
      end
    end

    test "replaces a key's index that keeps nulls distinct" do
      reconcile(key_over_b_c_context([Module2]))
      insert_module2_rows(["abc", "abd"])

      context = key_over_b_c_context([Module2], false)
      reconcile(context)

      assert Introspection.schema() == expected_schema(context)
    end

    test "leaves a key's index that keeps nulls distinct over rows that repeat it through nil" do
      reconcile(key_over_b_c_context([Module2]))
      insert_module2_rows(["abc", "abc"])

      expected_msg =
        ~s{found 1 duplicate key in "test_fixtures_entity_module2" over ("b", "c") - } <>
          "a unique index cannot be built while rows repeat a key - " <>
          "update the rows or drop the unique declaration"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(key_over_b_c_context([Module2], false))
      end

      assert Introspection.schema() == expected_schema(key_over_b_c_context([Module2]))
    end

    test "raises when a key meets rows that repeat it once a tightened column is filled" do
      reconcile(reconcile_context([Module2]))
      insert_module2_rows(["abc", "abc"])

      context =
        [Module2]
        |> key_over_b_c_context()
        |> update_mapping_column(Module2, "b", &%{&1 | default: 7, null: false})

      assert_error RuntimeError, filled_duplicate_key_msg(), fn ->
        reconcile(context)
      end
    end

    test "raises when filling a tightened column makes rows repeat a key that stands" do
      reconcile(key_over_b_c_context([Module2]))
      insert_module2_rows(["abc", "abc"])

      context =
        [Module2]
        |> key_over_b_c_context()
        |> update_mapping_column(Module2, "b", &%{&1 | default: 7, null: false})

      assert_error RuntimeError, filled_duplicate_key_msg(), fn ->
        reconcile(context)
      end

      assert Introspection.schema() ==
               expected_schema(key_over_b_c_context([Module2]))
    end

    test "raises when a filled row would repeat the key of a row holding the default" do
      reconcile(key_over_b_c_context([Module2]))
      insert_module2_rows(["abc", "abc"])

      {:ok, _result} =
        Connection.query("""
        UPDATE "hologram_data"."test_fixtures_entity_module2" SET "b" = 7
        WHERE "id" = '00000000-0000-0000-0000-000000000001'
        """)

      context =
        [Module2]
        |> key_over_b_c_context()
        |> update_mapping_column(Module2, "b", &%{&1 | default: 7, null: false})

      assert_error RuntimeError, filled_duplicate_key_msg(), fn ->
        reconcile(context)
      end
    end

    # The key compares nulls as values, so the rows can't repeat it before the fill: one holds
    # the default and one a NULL the fill turns into it.
    test "raises when a filled row would repeat the key of a row holding the default under a " <>
           "key comparing nulls as values" do
      reconcile(key_over_b_c_context([Module2], false))
      insert_module2_rows(["abc", "abd"])

      {:ok, _result} =
        Connection.query("""
        UPDATE "hologram_data"."test_fixtures_entity_module2" SET "b" = 7, "c" = 'abc'
        WHERE "id" = '00000000-0000-0000-0000-000000000002'
        """)

      context =
        [Module2]
        |> key_over_b_c_context(false)
        |> update_mapping_column(Module2, "b", &%{&1 | default: 7, null: false})

      assert_error RuntimeError, filled_duplicate_key_msg(), fn ->
        reconcile(context)
      end

      assert Introspection.schema() == expected_schema(key_over_b_c_context([Module2], false))
    end

    # The fill touches no row here, so the refusal is the index build's.
    test "leaves rows that repeat a key without the fill to the index build" do
      reconcile(reconcile_context([Module2]))
      insert_module2_rows(["abc", "abd"])

      {:ok, _result} =
        Connection.query(~s(UPDATE "hologram_data"."test_fixtures_entity_module2" SET "b" = 5))

      context =
        "en"
        |> key_over_added_column_context(false)
        |> update_mapping_column(Module2, "b", &%{&1 | default: 7, null: false})
        |> update_mapping_indexes(Module2, fn indexes ->
          Map.put(indexes, "test_fixtures_entity_module2_b_z_$uidx", %{
            columns: ["b", "z"],
            nulls_distinct: true,
            unique: true
          })
        end)

      expected_msg =
        ~s{found 1 duplicate key in "test_fixtures_entity_module2" over ("b", "z") - } <>
          "a unique index cannot be built while rows repeat a key - " <>
          "update the rows or drop the unique declaration"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end

    test "fills a tightened column of a key that stands when no rows repeat the rest" do
      reconcile(key_over_b_c_context([Module2]))
      insert_module2_rows(["abc", "abd"])

      context =
        [Module2]
        |> key_over_b_c_context()
        |> update_mapping_column(Module2, "b", &%{&1 | default: 7, null: false})

      reconcile(context)

      assert Introspection.schema() == expected_schema(context)

      {:ok, %{rows: rows}} =
        Connection.query(
          ~s(SELECT "b" FROM "hologram_data"."test_fixtures_entity_module2" ORDER BY "id")
        )

      assert rows == [[7], [7]]
    end

    test "raises when making a to-one unique over rows that repeat a reference" do
      reconcile(non_unique_channel_context())

      {:ok, _result} =
        Connection.query("""
        INSERT INTO "hologram_data"."test_fixtures_entity_module26"
          ("id", "name", "name_$sort", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
        VALUES ('00000000-0000-0000-0000-000000000001', 'general', NULL,
                '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
        """)

      Enum.each(1..2, fn index ->
        {:ok, _result} =
          Connection.query("""
          INSERT INTO "hologram_data"."test_fixtures_entity_module27"
            ("id", "channel_id", "code", "summary", "summary_$sort", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at",
             "$revisions")
          VALUES ('00000000-0000-0000-0000-00000000001#{index}',
                  '00000000-0000-0000-0000-000000000001', NULL, 'welcome', NULL,
                  '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', 0, '2026-01-01 00:00:00+00', '{}')
          """)
      end)

      expected_msg =
        ~s{found 1 duplicate key in "test_fixtures_entity_module27" over ("channel_id") - } <>
          "a unique index cannot be built while rows repeat a key - " <>
          "update the rows or drop the unique declaration"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(reconcile_context([Module26, Module27]))
      end
    end
  end

  describe "reconcile/1 for the role grant store" do
    test "raises when removing a role that grants still hold" do
      user =
        %{email: "reconciler_1@example.com"}
        |> Module14.new()
        |> DB.create!()

      Auth.grant_role(user, Role.Module1)

      context =
        Reflection.list_entities()
        |> reconcile_context_with_grant_store()
        |> update_mapping_column(RoleGrant, "role", fn column ->
          %{column | enum_values: column.enum_values -- ["Hologram.Test.Fixtures.Role.Module1"]}
        end)

      expected_msg =
        ~s(found 1 row in "hologram_role_grant"."role" ) <>
          "holding removed enum value 'Hologram.Test.Fixtures.Role.Module1' - " <>
          "update the rows or re-add the value"

      assert_error RuntimeError, expected_msg, fn ->
        reconcile(context)
      end
    end
  end

  describe "registry/0" do
    test "returns an empty set when nothing is registered" do
      {:ok, _result} =
        Connection.query(~s(DELETE FROM "hologram_system"."reconciled_schema_object"))

      assert registry() == MapSet.new()
    end
  end

  describe "system_schema_upgrades/0" do
    # What a later release's step has to follow, so a claimed database's version can never skip
    # a step or run one twice.
    test "numbers its steps one above the last, from 2" do
      steps = system_schema_upgrades()

      expected_versions =
        steps
        |> Enum.with_index(2)
        |> Enum.map(fn {_step, index} -> index end)

      assert Enum.map(steps, fn {version, _statements} -> version end) == expected_versions
    end
  end

  describe "system_schema_version/1" do
    test "is 1 without upgrade steps" do
      assert system_schema_version(%{system_upgrades: []}) == 1
    end

    test "is the last upgrade step's version" do
      assert system_schema_version(%{system_upgrades: [{2, []}, {3, []}]}) == 3
    end
  end

  describe "update_registry/1" do
    setup do
      {:ok, _result} =
        Connection.query(~s(DELETE FROM "hologram_system"."reconciled_schema_object"))

      :ok
    end

    test "registers a created table with its columns and primary key constraint" do
      op = %{
        op: :create_table,
        table: "task",
        columns: %{
          "id" => %{type: "uuid", collation: nil, null: false},
          "name" => %{type: "text", collation: "C", null: false}
        },
        primary_key: %{columns: ["id"], constraint: "task_$pk"}
      }

      update_registry([op])

      assert registry() ==
               MapSet.new([
                 {:table, nil, "task"},
                 {:column, "task", "id"},
                 {:column, "task", "name"},
                 {:constraint, "task", "task_$pk"}
               ])
    end

    test "registers added columns, foreign keys, indexes, and enum types" do
      ops = [
        %{
          op: :add_column,
          table: "task",
          column: "done",
          definition: %{type: "boolean", collation: nil, null: false}
        },
        %{
          op: :add_foreign_key,
          table: "task",
          column: "project_id",
          references: "project",
          on_delete: :restrict,
          constraint: "task_project_id_$fk"
        },
        %{
          op: :create_index,
          table: "task",
          index: "task_project_id_$idx",
          columns: ["project_id"]
        },
        %{op: :create_enum_type, enum_type: "task_status_$enum", values: ["todo"]}
      ]

      update_registry(ops)

      assert registry() ==
               MapSet.new([
                 {:column, "task", "done"},
                 {:constraint, "task", "task_project_id_$fk"},
                 {:index, "task", "task_project_id_$idx"},
                 {:enum, nil, "task_status_$enum"}
               ])
    end

    test "deregisters a dropped table together with everything on it" do
      create_op = %{
        op: :create_table,
        table: "task",
        columns: %{"id" => %{type: "uuid", collation: nil, null: false}},
        primary_key: %{columns: ["id"], constraint: "task_$pk"}
      }

      other_op = %{op: :create_enum_type, enum_type: "task_status_$enum", values: ["todo"]}

      update_registry([create_op, other_op])
      update_registry([%{op: :drop_table, table: "task"}])

      assert registry() == MapSet.new([{:enum, nil, "task_status_$enum"}])
    end

    test "deregisters dropped columns, foreign keys, indexes, and enum types" do
      add_ops = [
        %{
          op: :add_column,
          table: "task",
          column: "done",
          definition: %{type: "boolean", collation: nil, null: false}
        },
        %{
          op: :add_foreign_key,
          table: "task",
          column: "project_id",
          references: "project",
          on_delete: :restrict,
          constraint: "task_project_id_$fk"
        },
        %{
          op: :create_index,
          table: "task",
          index: "task_project_id_$idx",
          columns: ["project_id"]
        },
        %{op: :create_enum_type, enum_type: "task_status_$enum", values: ["todo"]}
      ]

      drop_ops = [
        %{op: :drop_column, table: "task", column: "done"},
        %{op: :drop_foreign_key, table: "task", constraint: "task_project_id_$fk"},
        %{op: :drop_index, index: "task_project_id_$idx"},
        %{op: :drop_enum_type, enum_type: "task_status_$enum"}
      ]

      update_registry(add_ops)
      update_registry(drop_ops)

      assert registry() == MapSet.new()
    end

    test "renames a registered constraint" do
      add_op = %{
        op: :add_foreign_key,
        table: "task",
        column: "project_id",
        references: "project",
        on_delete: :restrict,
        constraint: "task_project_id_fkey"
      }

      rename_op = %{
        op: :rename_constraint,
        table: "task",
        from: "task_project_id_fkey",
        to: "task_project_id_$fk"
      }

      update_registry([add_op])
      update_registry([rename_op])

      assert registry() == MapSet.new([{:constraint, "task", "task_project_id_$fk"}])
    end

    test "renames a registered constraint whatever stale row stood under its new name" do
      {:ok, _result} = insert_registry_row("'constraint', 'task', 'task_project_id_fkey'")
      {:ok, _result} = insert_registry_row("'constraint', 'task', 'task_project_id_$fk'")

      update_registry([
        %{
          op: :rename_constraint,
          table: "task",
          from: "task_project_id_fkey",
          to: "task_project_id_$fk"
        }
      ])

      assert registry() == MapSet.new([{:constraint, "task", "task_project_id_$fk"}])
    end

    test "leaves a renamed constraint it doesn't know unregistered" do
      update_registry([
        %{
          op: :rename_constraint,
          table: "task",
          from: "task_project_id_fkey",
          to: "task_project_id_$fk"
        }
      ])

      assert registry() == MapSet.new()
    end

    test "re-registering an existing object is a no-op" do
      op = %{
        op: :add_column,
        table: "task",
        column: "done",
        definition: %{type: "boolean", collation: nil, null: false}
      }

      update_registry([op])
      update_registry([op])

      assert registry() == MapSet.new([{:column, "task", "done"}])
    end

    test "registers a table and an enum once when they're registered twice" do
      ops = [
        %{
          op: :create_table,
          table: "task",
          columns: %{"id" => %{type: "uuid", collation: nil, null: false}},
          primary_key: %{columns: ["id"], constraint: "task_$pk"}
        },
        %{op: :create_enum_type, enum_type: "task_status_$enum", values: ["todo"]}
      ]

      update_registry(ops)
      update_registry(ops)

      # Read from the table, since registry/0 returns a set.
      statement = """
      SELECT "kind"::text, "table_name", "name"
      FROM "hologram_system"."reconciled_schema_object"
      WHERE "table_name" IS NULL
      ORDER BY "kind"
      """

      {:ok, %{rows: rows}} = Connection.query(statement)

      assert rows == [["enum", nil, "task_status_$enum"], ["table", nil, "task"]]
    end

    test "deregisters a dropped enum alone" do
      update_registry([
        %{op: :create_enum_type, enum_type: "task_priority_$enum", values: ["low"]},
        %{op: :create_enum_type, enum_type: "task_status_$enum", values: ["todo"]}
      ])

      update_registry([%{op: :drop_enum_type, enum_type: "task_status_$enum"}])

      assert registry() == MapSet.new([{:enum, nil, "task_priority_$enum"}])
    end

    test "renames a table with everything on it and leaves the enums alone" do
      update_registry([
        %{
          op: :create_table,
          table: "task",
          columns: %{"id" => %{type: "uuid", collation: nil, null: false}},
          primary_key: %{columns: ["id"], constraint: "task_$pk"}
        },
        %{op: :create_enum_type, enum_type: "task_status_$enum", values: ["todo"]}
      ])

      update_registry([%{op: :rename_table, from: "task", to: "todo"}])

      assert registry() ==
               MapSet.new([
                 {:table, nil, "todo"},
                 {:column, "todo", "id"},
                 {:constraint, "todo", "task_$pk"},
                 {:enum, nil, "task_status_$enum"}
               ])
    end

    test "leaves the registry untouched for identity-preserving ops" do
      ops = [
        %{
          op: :alter_column,
          table: "task",
          column: "done",
          before: %{type: "boolean", collation: nil, null: false},
          after: %{type: "boolean", collation: nil, null: true}
        },
        %{op: :add_enum_value, enum_type: "task_status_$enum", value: "done", position: nil},
        %{op: :rebuild_enum_type, enum_type: "task_status_$enum", values: ["todo"], columns: []},
        %{op: :rename_enum_value, enum_type: "task_status_$enum", from: "todo", to: "later"}
      ]

      update_registry(ops)

      assert registry() == MapSet.new()
    end
  end

  describe "upgrade_system_tables!/1" do
    setup do
      drop_hologram_schemas()
      ensure_managed!(Map.put(@context, :system_upgrades, []))
      :ok
    end

    test "runs the pending steps in order and returns their versions" do
      context = %{system_upgrades: [@create_probe_step, @alter_probe_step]}

      assert upgrade_system_tables!(context) == [2, 3]
      assert probe_columns() == ["id", "note"]
      assert read_marker().system_schema_version == 3
    end

    test "logs one info line per step" do
      context = %{system_upgrades: [@create_probe_step, @alter_probe_step]}

      log = capture_info_log(fn -> upgrade_system_tables!(context) end)

      assert Regex.scan(
               ~r/\[info\] Hologram: upgraded the system tables to layout version (\d+)/,
               log,
               capture: :all_but_first
             ) == [["2"], ["3"]]
    end

    test "returns no versions for a database at the running layout" do
      set_system_schema_version(3)

      assert upgrade_system_tables!(%{system_upgrades: [@create_probe_step, @alter_probe_step]}) ==
               []

      assert probe_columns() == []
      assert read_marker().system_schema_version == 3
    end
  end

  describe "write_marker/1" do
    test "writes the given layout version" do
      write_marker(%{@marker | system_schema_version: 7})

      assert read_marker().system_schema_version == 7
    end

    test "replaces the previous marker row" do
      write_marker(@marker)
      write_marker(%{@marker | env: "dev"})

      assert read_marker() == %{@marker | env: "dev"}
    end
  end
end
