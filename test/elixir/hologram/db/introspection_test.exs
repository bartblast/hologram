defmodule Hologram.DB.IntrospectionTest do
  # async: false - the sandbox isolates data, not locks: DDL on shared relations
  # takes AccessExclusiveLock, which deadlocks with row locks that concurrent
  # sandboxed tests hold until rollback.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.DB.Introspection

  alias Hologram.DB.Connection

  describe "schema/0" do
    test "lists the tables in the hologram_data schema" do
      table_names =
        schema().tables
        |> Map.keys()
        |> Enum.sort()

      assert table_names == [
               "hologram_role_grant",
               "test_fixtures_compiler_impl_reach_entity1",
               "test_fixtures_compiler_impl_reach_entity10",
               "test_fixtures_compiler_impl_reach_entity11",
               "test_fixtures_compiler_impl_reach_entity12",
               "test_fixtures_compiler_impl_reach_entity13",
               "test_fixtures_compiler_impl_reach_entity15",
               "test_fixtures_compiler_impl_reach_entity2",
               "test_fixtures_compiler_impl_reach_entity3",
               "test_fixtures_compiler_impl_reach_entity4",
               "test_fixtures_compiler_impl_reach_entity5",
               "test_fixtures_compiler_impl_reach_entity6",
               "test_fixtures_compiler_impl_reach_entity7",
               "test_fixtures_compiler_impl_reach_entity8",
               "test_fixtures_compiler_impl_reach_entity9",
               "test_fixtures_compiler_query_chains_module3",
               "test_fixtures_entity_module1",
               "test_fixtures_entity_module10",
               "test_fixtures_entity_module11",
               "test_fixtures_entity_module12",
               "test_fixtures_entity_module13",
               "test_fixtures_entity_module14",
               "test_fixtures_entity_module15",
               "test_fixtures_entity_module16",
               "test_fixtures_entity_module16_secrets_$join",
               "test_fixtures_entity_module17",
               "test_fixtures_entity_module18",
               "test_fixtures_entity_module19",
               "test_fixtures_entity_module2",
               "test_fixtures_entity_module20",
               "test_fixtures_entity_module21",
               "test_fixtures_entity_module22",
               "test_fixtures_entity_module23",
               "test_fixtures_entity_module24",
               "test_fixtures_entity_module25",
               "test_fixtures_entity_module26",
               "test_fixtures_entity_module27",
               "test_fixtures_entity_module28",
               "test_fixtures_entity_module28_labels_$join",
               "test_fixtures_entity_module29",
               "test_fixtures_entity_module3",
               "test_fixtures_entity_module30",
               "test_fixtures_entity_module30_follows_$join",
               "test_fixtures_entity_module31",
               "test_fixtures_entity_module31_items_$join",
               "test_fixtures_entity_module32",
               "test_fixtures_entity_module33",
               "test_fixtures_entity_module34",
               "test_fixtures_entity_module35",
               "test_fixtures_entity_module36",
               "test_fixtures_entity_module37",
               "test_fixtures_entity_module37_members_$join",
               "test_fixtures_entity_module38",
               "test_fixtures_entity_module39",
               "test_fixtures_entity_module39_mentors_$join",
               "test_fixtures_entity_module3_a_$join",
               "test_fixtures_entity_module4",
               "test_fixtures_entity_module40",
               "test_fixtures_entity_module40_mentors_$join",
               "test_fixtures_entity_module40_players_$join",
               "test_fixtures_entity_module41",
               "test_fixtures_entity_module41_tags_$join",
               "test_fixtures_entity_module42",
               "test_fixtures_entity_module43",
               "test_fixtures_entity_module44",
               "test_fixtures_entity_module45",
               "test_fixtures_entity_module46",
               "test_fixtures_entity_module47",
               "test_fixtures_entity_module48",
               "test_fixtures_entity_module49",
               "test_fixtures_entity_module5",
               "test_fixtures_entity_module50",
               "test_fixtures_entity_module51",
               "test_fixtures_entity_module52",
               "test_fixtures_entity_module53",
               "test_fixtures_entity_module54",
               "test_fixtures_entity_module55",
               "test_fixtures_entity_module56",
               "test_fixtures_entity_module57",
               "test_fixtures_entity_module58",
               "test_fixtures_entity_module59",
               "test_fixtures_entity_module6",
               "test_fixtures_entity_module60",
               "test_fixtures_entity_module60_items_$join",
               "test_fixtures_entity_module61",
               "test_fixtures_entity_module62",
               "test_fixtures_entity_module63",
               "test_fixtures_entity_module64",
               "test_fixtures_entity_module65",
               "test_fixtures_entity_module66",
               "test_fixtures_entity_module67",
               "test_fixtures_entity_module68",
               "test_fixtures_entity_module69",
               "test_fixtures_entity_module6_a_$join",
               "test_fixtures_entity_module7",
               "test_fixtures_entity_module70",
               "test_fixtures_entity_module71",
               "test_fixtures_entity_module72",
               "test_fixtures_entity_module8",
               "test_fixtures_entity_module9",
               "test_fixtures_entity_module9_a_$join",
               "test_fixtures_job_module1",
               "test_fixtures_job_module2",
               "test_fixtures_job_module3",
               "test_fixtures_job_module4",
               "test_fixtures_job_module5",
               "test_fixtures_job_module6",
               "test_fixtures_job_module7",
               "test_fixtures_job_module8",
               "test_fixtures_mix_tasks_compile_hologram_module12",
               "test_fixtures_policy_module1",
               "test_fixtures_policy_module10",
               "test_fixtures_policy_module11",
               "test_fixtures_policy_module12",
               "test_fixtures_policy_module13",
               "test_fixtures_policy_module14",
               "test_fixtures_policy_module15",
               "test_fixtures_policy_module16",
               "test_fixtures_policy_module17",
               "test_fixtures_policy_module17_labels_$join",
               "test_fixtures_policy_module18",
               "test_fixtures_policy_module19",
               "test_fixtures_policy_module2",
               "test_fixtures_policy_module20",
               "test_fixtures_policy_module20_tags_$join",
               "test_fixtures_policy_module21",
               "test_fixtures_policy_module22",
               "test_fixtures_policy_module23",
               "test_fixtures_policy_module24",
               "test_fixtures_policy_module25",
               "test_fixtures_policy_module25_badges_$join",
               "test_fixtures_policy_module26",
               "test_fixtures_policy_module27",
               "test_fixtures_policy_module27_marks_$join",
               "test_fixtures_policy_module28",
               "test_fixtures_policy_module29",
               "test_fixtures_policy_module3",
               "test_fixtures_policy_module30",
               "test_fixtures_policy_module31",
               "test_fixtures_policy_module31_tags_$join",
               "test_fixtures_policy_module32",
               "test_fixtures_policy_module33",
               "test_fixtures_policy_module34",
               "test_fixtures_policy_module35",
               "test_fixtures_policy_module35_children_$join",
               "test_fixtures_policy_module36",
               "test_fixtures_policy_module37",
               "test_fixtures_policy_module38",
               "test_fixtures_policy_module38_tags_$join",
               "test_fixtures_policy_module39",
               "test_fixtures_policy_module3_children_$join",
               "test_fixtures_policy_module4",
               "test_fixtures_policy_module40",
               "test_fixtures_policy_module41",
               "test_fixtures_policy_module42",
               "test_fixtures_policy_module43",
               "test_fixtures_policy_module44",
               "test_fixtures_policy_module45",
               "test_fixtures_policy_module46",
               "test_fixtures_policy_module47",
               "test_fixtures_policy_module48",
               "test_fixtures_policy_module49",
               "test_fixtures_policy_module5",
               "test_fixtures_policy_module50",
               "test_fixtures_policy_module51",
               "test_fixtures_policy_module52",
               "test_fixtures_policy_module53",
               "test_fixtures_policy_module54",
               "test_fixtures_policy_module55",
               "test_fixtures_policy_module56",
               "test_fixtures_policy_module57",
               "test_fixtures_policy_module58",
               "test_fixtures_policy_module59",
               "test_fixtures_policy_module59_labels_$join",
               "test_fixtures_policy_module6",
               "test_fixtures_policy_module60",
               "test_fixtures_policy_module61",
               "test_fixtures_policy_module62",
               "test_fixtures_policy_module62_members_$join",
               "test_fixtures_policy_module63",
               "test_fixtures_policy_module64",
               "test_fixtures_policy_module65",
               "test_fixtures_policy_module66",
               "test_fixtures_policy_module67",
               "test_fixtures_policy_module68",
               "test_fixtures_policy_module69",
               "test_fixtures_policy_module7",
               "test_fixtures_policy_module70",
               "test_fixtures_policy_module70_labels_$join",
               "test_fixtures_policy_module70_peers_$join",
               "test_fixtures_policy_module71",
               "test_fixtures_policy_module72",
               "test_fixtures_policy_module8",
               "test_fixtures_policy_module9",
               "test_fixtures_policy_readers_module1",
               "test_fixtures_policy_readers_module10",
               "test_fixtures_policy_readers_module11",
               "test_fixtures_policy_readers_module12",
               "test_fixtures_policy_readers_module12_lists_$join",
               "test_fixtures_policy_readers_module13",
               "test_fixtures_policy_readers_module13_lists_$join",
               "test_fixtures_policy_readers_module14",
               "test_fixtures_policy_readers_module15",
               "test_fixtures_policy_readers_module16",
               "test_fixtures_policy_readers_module17",
               "test_fixtures_policy_readers_module18",
               "test_fixtures_policy_readers_module19",
               "test_fixtures_policy_readers_module2",
               "test_fixtures_policy_readers_module20",
               "test_fixtures_policy_readers_module21",
               "test_fixtures_policy_readers_module22",
               "test_fixtures_policy_readers_module23",
               "test_fixtures_policy_readers_module24",
               "test_fixtures_policy_readers_module25",
               "test_fixtures_policy_readers_module26",
               "test_fixtures_policy_readers_module27",
               "test_fixtures_policy_readers_module28",
               "test_fixtures_policy_readers_module29",
               "test_fixtures_policy_readers_module3",
               "test_fixtures_policy_readers_module30",
               "test_fixtures_policy_readers_module31",
               "test_fixtures_policy_readers_module32",
               "test_fixtures_policy_readers_module33",
               "test_fixtures_policy_readers_module4",
               "test_fixtures_policy_readers_module5",
               "test_fixtures_policy_readers_module6",
               "test_fixtures_policy_readers_module7",
               "test_fixtures_policy_readers_module8",
               "test_fixtures_policy_readers_module9",
               "test_fixtures_sync_lens_related_module1",
               "test_fixtures_sync_lens_related_module1_tags_$join",
               "test_fixtures_sync_lens_related_module2",
               "test_fixtures_sync_lens_related_module3",
               "test_fixtures_sync_lens_related_module4",
               "test_fixtures_sync_lens_related_module5",
               "test_fixtures_sync_lens_related_module6",
               "test_fixtures_write_batch_module1",
               "test_fixtures_write_batch_module10",
               "test_fixtures_write_batch_module11",
               "test_fixtures_write_batch_module11_places_$join",
               "test_fixtures_write_batch_module12",
               "test_fixtures_write_batch_module12_helpers_$join",
               "test_fixtures_write_batch_module13",
               "test_fixtures_write_batch_module14",
               "test_fixtures_write_batch_module15",
               "test_fixtures_write_batch_module16",
               "test_fixtures_write_batch_module17",
               "test_fixtures_write_batch_module17_projects_$join",
               "test_fixtures_write_batch_module18",
               "test_fixtures_write_batch_module18_links_$join",
               "test_fixtures_write_batch_module2",
               "test_fixtures_write_batch_module3",
               "test_fixtures_write_batch_module4",
               "test_fixtures_write_batch_module4_secrets_$join",
               "test_fixtures_write_batch_module5",
               "test_fixtures_write_batch_module6",
               "test_fixtures_write_batch_module6_tags_$join",
               "test_fixtures_write_batch_module7",
               "test_fixtures_write_batch_module8",
               "test_fixtures_write_batch_module9"
             ]
    end

    test "introspects columns with type, collation, and nullability" do
      # The same map as the mapper projects in schema_test - reconciliation diffs the two, so
      # they are identical on purpose and both must spell every column.
      # credo:disable-for-next-line Credo.Check.Design.DuplicatedCode
      assert schema().tables["test_fixtures_entity_module2"].columns == %{
               "id" => %{type: "uuid", collation: nil, null: false},
               "a" => %{type: "boolean", collation: nil, null: false},
               "b" => %{type: "int8", collation: nil, null: true},
               "c" => %{type: "text", collation: "C", null: false},
               "c_$sort" => %{type: "text", collation: "C", null: true},
               "c_$search" => %{type: "text", collation: "C", null: true},
               "created_at" => %{type: "timestamptz", collation: nil, null: false},
               "server_created_at" => %{type: "timestamptz", collation: nil, null: false},
               "server_created_seq" => %{type: "int8", collation: nil, null: false},
               "server_updated_at" => %{type: "timestamptz", collation: nil, null: false},
               "server_updated_seq" => %{type: "int8", collation: nil, null: false},
               "updated_at" => %{type: "timestamptz", collation: nil, null: false},
               "$revisions" => %{type: "jsonb", collation: nil, null: false}
             }
    end

    test "introspects enum columns with the derived enum type name" do
      columns = schema().tables["test_fixtures_entity_module4"].columns

      assert columns["c"] == %{
               type: "test_fixtures_entity_module4_c_$enum",
               collation: nil,
               null: false
             }
    end

    test "excludes dropped-column tombstones" do
      drop_statement =
        ~s(ALTER TABLE "hologram_data"."test_fixtures_entity_module2" DROP COLUMN "b")

      {:ok, _result} = Connection.query(drop_statement)

      refute Map.has_key?(schema().tables["test_fixtures_entity_module2"].columns, "b")
    end

    test "excludes tables outside the hologram_data schema" do
      create_statement = ~s{CREATE TABLE "public"."introspection_alien" ("x" int8)}

      {:ok, _result} = Connection.query(create_statement)

      refute Map.has_key?(schema().tables, "introspection_alien")
    end

    test "lists tables with no remaining columns" do
      create_statement = ~s{CREATE TABLE "hologram_data"."columnless" ("x" int8)}
      drop_statement = ~s(ALTER TABLE "hologram_data"."columnless" DROP COLUMN "x")

      {:ok, _result} = Connection.query(create_statement)
      {:ok, _result} = Connection.query(drop_statement)

      assert schema().tables["columnless"].columns == %{}
    end

    test "introspects the primary key with its constraint name" do
      create_statement = """
      CREATE TABLE "hologram_data"."pk_owner" (
        "id" uuid NOT NULL,
        CONSTRAINT "pk_owner_$pk" PRIMARY KEY ("id")
      )
      """

      {:ok, _result} = Connection.query(create_statement)

      assert schema().tables["pk_owner"].primary_key == %{
               columns: ["id"],
               constraint: "pk_owner_$pk"
             }
    end

    test "introspects composite primary keys in constraint column order" do
      create_statement = """
      CREATE TABLE "hologram_data"."composite_pk_owner" (
        "a" uuid NOT NULL,
        "b" uuid NOT NULL,
        CONSTRAINT "composite_pk_owner_$pk" PRIMARY KEY ("b", "a")
      )
      """

      {:ok, _result} = Connection.query(create_statement)

      assert schema().tables["composite_pk_owner"].primary_key == %{
               columns: ["b", "a"],
               constraint: "composite_pk_owner_$pk"
             }
    end

    test "derives nil primary key for tables without one" do
      create_statement = ~s{CREATE TABLE "hologram_data"."pk_less" ("x" int8)}

      {:ok, _result} = Connection.query(create_statement)

      assert schema().tables["pk_less"].primary_key == nil
    end

    test "introspects foreign keys keyed by owning column" do
      referencing_statement = """
      CREATE TABLE "hologram_data"."referencing" (
        "target_id" uuid,
        CONSTRAINT "referencing_target_id_$fk" FOREIGN KEY ("target_id")
          REFERENCES "hologram_data"."test_fixtures_entity_module1" ("id") ON DELETE RESTRICT
      )
      """

      {:ok, _result} = Connection.query(referencing_statement)

      assert schema().tables["referencing"].foreign_keys == %{
               "target_id" => %{
                 references: "test_fixtures_entity_module1",
                 on_delete: :restrict,
                 constraint: "referencing_target_id_$fk"
               }
             }
    end

    test "decodes delete actions beyond restrict" do
      referencing_statement = """
      CREATE TABLE "hologram_data"."cascading" (
        "target_id" uuid,
        CONSTRAINT "cascading_target_id_$fk" FOREIGN KEY ("target_id")
          REFERENCES "hologram_data"."test_fixtures_entity_module1" ("id") ON DELETE CASCADE
      )
      """

      {:ok, _result} = Connection.query(referencing_statement)

      assert schema().tables["cascading"].foreign_keys["target_id"].on_delete == :cascade
    end

    test "introspects indexes with their column order" do
      create_statement = ~s{CREATE TABLE "hologram_data"."indexed" ("a" int8, "b" int8)}

      index_statement =
        ~s{CREATE INDEX "indexed_b_a_$idx" ON "hologram_data"."indexed" ("b", "a")}

      {:ok, _result} = Connection.query(create_statement)
      {:ok, _result} = Connection.query(index_statement)

      assert schema().tables["indexed"].indexes == %{
               "indexed_b_a_$idx" => %{columns: ["b", "a"], nulls_distinct: true, unique: false}
             }
    end

    # One table, one index per case: the definition carries :non_plain only when the index
    # differs from the plain btree over whole columns every derived index is.
    defp index_definition(index_clause) do
      create_statement = ~s{CREATE TABLE "hologram_data"."shaped" ("a" text, "b" int8)}
      {:ok, _result} = Connection.query(create_statement)

      {:ok, _result} =
        Connection.query(~s{CREATE #{index_clause}})

      schema().tables["shaped"].indexes["shaped_$idx"]
    end

    test "marks no reason on a plain index, nulls not distinct included" do
      definition =
        index_definition(
          ~s{UNIQUE INDEX "shaped_$idx" ON "hologram_data"."shaped" ("a", "b") NULLS NOT DISTINCT}
        )

      assert definition == %{columns: ["a", "b"], nulls_distinct: false, unique: true}
    end

    test "marks an index with a predicate" do
      definition =
        index_definition(~s{INDEX "shaped_$idx" ON "hologram_data"."shaped" ("a") WHERE "b" > 0})

      assert definition.non_plain == [:predicate]
    end

    test "reads a unique index whose predicate asks one key column for a value" do
      definition =
        index_definition(
          ~s{UNIQUE INDEX "shaped_$idx" ON "hologram_data"."shaped" ("a", "b") } <>
            ~s{NULLS NOT DISTINCT WHERE "b" IS NOT NULL}
        )

      assert definition == %{
               columns: ["a", "b"],
               not_null: ["b"],
               nulls_distinct: false,
               unique: true
             }
    end

    test "reads several checks over plain, mixed case, dollar and reserved names in key order" do
      create_statement =
        ~s{CREATE TABLE "hologram_data"."shaped" } <>
          ~s{("name" text, "employeeNumber" int8, "a$b" text, "user" uuid, "x""y" text)}

      {:ok, _result} = Connection.query(create_statement)

      {:ok, _result} =
        Connection.query(
          ~s{CREATE UNIQUE INDEX "shaped_$idx" ON "hologram_data"."shaped" } <>
            ~s{("user", "name", "a$b", "employeeNumber", "x""y") NULLS NOT DISTINCT } <>
            ~s{WHERE "x""y" IS NOT NULL AND ("employeeNumber" IS NOT NULL AND name IS NOT NULL) } <>
            ~s{AND "a$b" IS NOT NULL AND "user" IS NOT NULL}
        )

      assert schema().tables["shaped"].indexes["shaped_$idx"] == %{
               columns: ["user", "name", "a$b", "employeeNumber", "x\"y"],
               not_null: ["user", "name", "a$b", "employeeNumber", "x\"y"],
               nulls_distinct: false,
               unique: true
             }
    end

    test "reads a check on a mixed case name alone" do
      create_statement =
        ~s{CREATE TABLE "hologram_data"."shaped" ("a" text, "employeeNumber" int8)}

      {:ok, _result} = Connection.query(create_statement)

      {:ok, _result} =
        Connection.query(
          ~s{CREATE UNIQUE INDEX "shaped_$idx" ON "hologram_data"."shaped" } <>
            ~s{("a", "employeeNumber") NULLS NOT DISTINCT WHERE "employeeNumber" IS NOT NULL}
        )

      assert schema().tables["shaped"].indexes["shaped_$idx"].not_null == ["employeeNumber"]
    end

    test "marks a non-unique index whose predicate asks a key column for a value" do
      definition =
        index_definition(
          ~s{INDEX "shaped_$idx" ON "hologram_data"."shaped" ("a", "b") WHERE "b" IS NOT NULL}
        )

      assert definition == %{
               columns: ["a", "b"],
               non_plain: [:predicate],
               nulls_distinct: true,
               unique: false
             }
    end

    test "marks a unique index whose predicate asks a column outside the key for a value" do
      definition =
        index_definition(
          ~s{UNIQUE INDEX "shaped_$idx" ON "hologram_data"."shaped" ("a") WHERE "b" IS NOT NULL}
        )

      assert definition.non_plain == [:predicate]
      refute Map.has_key?(definition, :not_null)
    end

    test "marks a unique index whose predicate asks a key column for nil" do
      definition =
        index_definition(
          ~s{UNIQUE INDEX "shaped_$idx" ON "hologram_data"."shaped" ("a", "b") WHERE "b" IS NULL}
        )

      assert definition.non_plain == [:predicate]
      refute Map.has_key?(definition, :not_null)
    end

    test "marks a unique index whose predicate joins checks with OR" do
      definition =
        index_definition(
          ~s{UNIQUE INDEX "shaped_$idx" ON "hologram_data"."shaped" ("a", "b") } <>
            ~s{WHERE "a" IS NOT NULL OR "b" IS NOT NULL}
        )

      assert definition.non_plain == [:predicate]
      refute Map.has_key?(definition, :not_null)
    end

    test "marks a unique index whose predicate compares a key column with a value" do
      definition =
        index_definition(
          ~s{UNIQUE INDEX "shaped_$idx" ON "hologram_data"."shaped" ("a", "b") } <>
            ~s{WHERE "a" IS NOT NULL AND "b" > 0}
        )

      assert definition.non_plain == [:predicate]
      refute Map.has_key?(definition, :not_null)
    end

    test "marks an index over an expression" do
      definition =
        index_definition(~s{INDEX "shaped_$idx" ON "hologram_data"."shaped" (lower("a"), "b")})

      assert definition.non_plain == [:expression]
    end

    test "marks a unique index over expressions alone whose predicate asks a column for a value" do
      definition =
        index_definition(
          ~s{UNIQUE INDEX "shaped_$idx" ON "hologram_data"."shaped" (lower("a")) } <>
            ~s{WHERE "a" IS NOT NULL}
        )

      assert definition.non_plain == [:expression, :predicate]
      refute Map.has_key?(definition, :not_null)
    end

    test "marks an index with INCLUDE columns" do
      definition =
        index_definition(~s{INDEX "shaped_$idx" ON "hologram_data"."shaped" ("a") INCLUDE ("b")})

      assert definition.non_plain == [:include]
    end

    test "marks an index built with another access method" do
      definition =
        index_definition(~s{INDEX "shaped_$idx" ON "hologram_data"."shaped" USING hash ("a")})

      assert definition.non_plain == [:method]
    end

    test "marks an index with a non-default sort order" do
      definition =
        index_definition(~s{INDEX "shaped_$idx" ON "hologram_data"."shaped" ("b" DESC)})

      assert definition.non_plain == [:sort_order]
    end

    test "reads a non-unique index with an ascending nulls-first column as plain" do
      definition =
        index_definition(
          ~s{INDEX "shaped_$idx" ON "hologram_data"."shaped" ("a", "b" NULLS FIRST)}
        )

      assert definition == %{
               columns: ["a", "b"],
               nulls_distinct: true,
               nulls_first: ["b"],
               unique: false
             }
    end

    test "lists the nulls-first columns in index column order" do
      definition =
        index_definition(
          ~s{INDEX "shaped_$idx" ON "hologram_data"."shaped" ("b" NULLS FIRST, "a" NULLS FIRST)}
        )

      assert definition.nulls_first == ["b", "a"]
    end

    test "aligns nulls-first marks with the key columns past an expression" do
      definition =
        index_definition(
          ~s{INDEX "shaped_$idx" ON "hologram_data"."shaped" (lower("a") NULLS FIRST, "b")}
        )

      assert definition.non_plain == [:expression]
      refute Map.has_key?(definition, :nulls_first)
    end

    test "marks a descending nulls-first column as a non-default sort order" do
      definition =
        index_definition(
          ~s{INDEX "shaped_$idx" ON "hologram_data"."shaped" ("b" DESC NULLS FIRST)}
        )

      assert definition.non_plain == [:sort_order]
      refute Map.has_key?(definition, :nulls_first)
    end

    test "marks a unique index with a nulls-first column as a non-default sort order" do
      definition =
        index_definition(
          ~s{UNIQUE INDEX "shaped_$idx" ON "hologram_data"."shaped" ("b" NULLS FIRST)}
        )

      assert definition.non_plain == [:sort_order]
      refute Map.has_key?(definition, :nulls_first)
    end

    test "marks an index with a non-default operator class" do
      definition =
        index_definition(
          ~s{INDEX "shaped_$idx" ON "hologram_data"."shaped" ("a" text_pattern_ops)}
        )

      assert definition.non_plain == [:operator_class]
    end

    test "marks an index with a collation other than its column's" do
      definition =
        index_definition(~s{INDEX "shaped_$idx" ON "hologram_data"."shaped" ("a" COLLATE "C")})

      assert definition.non_plain == [:collation]
    end

    test "marks an index an owning constraint backs" do
      create_statement = ~s{CREATE TABLE "hologram_data"."shaped" ("a" text, "b" int8)}

      constraint_statement =
        ~s{ALTER TABLE "hologram_data"."shaped" ADD CONSTRAINT "shaped_$idx" UNIQUE ("a")}

      {:ok, _result} = Connection.query(create_statement)
      {:ok, _result} = Connection.query(constraint_statement)

      assert schema().tables["shaped"].indexes["shaped_$idx"].non_plain == [:constraint]
    end

    test "marks no reason on a unique index a foreign key references" do
      index_definition(~s{UNIQUE INDEX "shaped_$idx" ON "hologram_data"."shaped" ("b")})

      {:ok, _result} =
        Connection.query("""
        CREATE TABLE "hologram_data"."referencing" (
          "b" int8 REFERENCES "hologram_data"."shaped" ("b")
        )
        """)

      {:ok, _result} =
        Connection.query("""
        ALTER TABLE "hologram_data"."shaped"
          ADD COLUMN "c" int8 REFERENCES "hologram_data"."shaped" ("b")
        """)

      refute Map.has_key?(schema().tables["shaped"].indexes["shaped_$idx"], :non_plain)
    end

    test "lists every reason an index has, sorted" do
      definition =
        index_definition(
          ~s{INDEX "shaped_$idx" ON "hologram_data"."shaped" ("b" DESC) WHERE "b" > 0}
        )

      assert definition.non_plain == [:predicate, :sort_order]
    end

    test "excludes primary-key-backing indexes" do
      create_statement = """
      CREATE TABLE "hologram_data"."pk_indexed" (
        "id" uuid NOT NULL,
        CONSTRAINT "pk_indexed_$pk" PRIMARY KEY ("id")
      )
      """

      {:ok, _result} = Connection.query(create_statement)

      assert schema().tables["pk_indexed"].indexes == %{}
    end

    test "introspects the fixture join table reverse index" do
      assert schema().tables["test_fixtures_entity_module3_a_$join"].indexes == %{
               "test_fixtures_entity_module3_a_$join_target_id_source_id_$idx" => %{
                 columns: ["target_id", "source_id"],
                 nulls_distinct: true,
                 unique: false
               }
             }
    end

    test "introspects the role grant store's user references as no action" do
      foreign_keys = schema().tables["hologram_role_grant"].foreign_keys

      assert foreign_keys["user_id"].on_delete == :no_action
      assert foreign_keys["granted_by_id"].on_delete == :no_action
    end

    test "introspects the role grant store's unique index comparing nulls as values" do
      assert schema().tables["hologram_role_grant"].indexes[
               "hologram_role_grant_user_id_entity_type_entity_id_role_$uidx"
             ] == %{
               columns: ["user_id", "entity_type", "entity_id", "role"],
               nulls_distinct: false,
               unique: true
             }
    end

    test "introspects the role grant store's entity index" do
      assert schema().tables["hologram_role_grant"].indexes[
               "hologram_role_grant_entity_type_entity_id_role_$idx"
             ] == %{
               columns: ["entity_type", "entity_id", "role"],
               nulls_distinct: true,
               unique: false
             }
    end

    # The unique ones alone: the test bootstrap reconciles the index plan too, whose indexes on the
    # table depend on what the build's queries read.
    test "introspects a unique attribute's index as unique" do
      indexes =
        schema().tables["test_fixtures_entity_module19"].indexes
        |> Enum.filter(fn {_name, index} -> index.unique end)
        |> Map.new()

      assert indexes == %{
               "test_fixtures_entity_module19_code_$uidx" => %{
                 columns: ["code"],
                 nulls_distinct: true,
                 unique: true
               },
               "test_fixtures_entity_module19_slug_$uidx" => %{
                 columns: ["slug"],
                 nulls_distinct: true,
                 unique: true
               }
             }
    end

    test "introspects enum types with their values" do
      assert schema().enum_types == %{
               "hologram_role_grant_entity_type_$enum" => [
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity1",
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity10",
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity11",
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity12",
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity13",
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity15",
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity2",
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity3",
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity4",
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity5",
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity6",
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity7",
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity8",
                 "Hologram.Test.Fixtures.Compiler.ImplReach.Entity9",
                 "Hologram.Test.Fixtures.Compiler.QueryChains.Module3",
                 "Hologram.Test.Fixtures.Entity.Module1",
                 "Hologram.Test.Fixtures.Entity.Module10",
                 "Hologram.Test.Fixtures.Entity.Module11",
                 "Hologram.Test.Fixtures.Entity.Module12",
                 "Hologram.Test.Fixtures.Entity.Module13",
                 "Hologram.Test.Fixtures.Entity.Module14",
                 "Hologram.Test.Fixtures.Entity.Module15",
                 "Hologram.Test.Fixtures.Entity.Module16",
                 "Hologram.Test.Fixtures.Entity.Module17",
                 "Hologram.Test.Fixtures.Entity.Module18",
                 "Hologram.Test.Fixtures.Entity.Module19",
                 "Hologram.Test.Fixtures.Entity.Module2",
                 "Hologram.Test.Fixtures.Entity.Module20",
                 "Hologram.Test.Fixtures.Entity.Module21",
                 "Hologram.Test.Fixtures.Entity.Module22",
                 "Hologram.Test.Fixtures.Entity.Module23",
                 "Hologram.Test.Fixtures.Entity.Module24",
                 "Hologram.Test.Fixtures.Entity.Module25",
                 "Hologram.Test.Fixtures.Entity.Module26",
                 "Hologram.Test.Fixtures.Entity.Module27",
                 "Hologram.Test.Fixtures.Entity.Module28",
                 "Hologram.Test.Fixtures.Entity.Module29",
                 "Hologram.Test.Fixtures.Entity.Module3",
                 "Hologram.Test.Fixtures.Entity.Module30",
                 "Hologram.Test.Fixtures.Entity.Module31",
                 "Hologram.Test.Fixtures.Entity.Module32",
                 "Hologram.Test.Fixtures.Entity.Module33",
                 "Hologram.Test.Fixtures.Entity.Module34",
                 "Hologram.Test.Fixtures.Entity.Module35",
                 "Hologram.Test.Fixtures.Entity.Module36",
                 "Hologram.Test.Fixtures.Entity.Module37",
                 "Hologram.Test.Fixtures.Entity.Module38",
                 "Hologram.Test.Fixtures.Entity.Module39",
                 "Hologram.Test.Fixtures.Entity.Module4",
                 "Hologram.Test.Fixtures.Entity.Module40",
                 "Hologram.Test.Fixtures.Entity.Module41",
                 "Hologram.Test.Fixtures.Entity.Module42",
                 "Hologram.Test.Fixtures.Entity.Module43",
                 "Hologram.Test.Fixtures.Entity.Module44",
                 "Hologram.Test.Fixtures.Entity.Module45",
                 "Hologram.Test.Fixtures.Entity.Module46",
                 "Hologram.Test.Fixtures.Entity.Module47",
                 "Hologram.Test.Fixtures.Entity.Module48",
                 "Hologram.Test.Fixtures.Entity.Module49",
                 "Hologram.Test.Fixtures.Entity.Module5",
                 "Hologram.Test.Fixtures.Entity.Module50",
                 "Hologram.Test.Fixtures.Entity.Module51",
                 "Hologram.Test.Fixtures.Entity.Module52",
                 "Hologram.Test.Fixtures.Entity.Module53",
                 "Hologram.Test.Fixtures.Entity.Module54",
                 "Hologram.Test.Fixtures.Entity.Module55",
                 "Hologram.Test.Fixtures.Entity.Module56",
                 "Hologram.Test.Fixtures.Entity.Module57",
                 "Hologram.Test.Fixtures.Entity.Module58",
                 "Hologram.Test.Fixtures.Entity.Module59",
                 "Hologram.Test.Fixtures.Entity.Module6",
                 "Hologram.Test.Fixtures.Entity.Module60",
                 "Hologram.Test.Fixtures.Entity.Module61",
                 "Hologram.Test.Fixtures.Entity.Module62",
                 "Hologram.Test.Fixtures.Entity.Module63",
                 "Hologram.Test.Fixtures.Entity.Module64",
                 "Hologram.Test.Fixtures.Entity.Module65",
                 "Hologram.Test.Fixtures.Entity.Module66",
                 "Hologram.Test.Fixtures.Entity.Module67",
                 "Hologram.Test.Fixtures.Entity.Module68",
                 "Hologram.Test.Fixtures.Entity.Module69",
                 "Hologram.Test.Fixtures.Entity.Module7",
                 "Hologram.Test.Fixtures.Entity.Module70",
                 "Hologram.Test.Fixtures.Entity.Module71",
                 "Hologram.Test.Fixtures.Entity.Module72",
                 "Hologram.Test.Fixtures.Entity.Module8",
                 "Hologram.Test.Fixtures.Entity.Module9",
                 "Hologram.Test.Fixtures.Job.Module1",
                 "Hologram.Test.Fixtures.Job.Module2",
                 "Hologram.Test.Fixtures.Job.Module3",
                 "Hologram.Test.Fixtures.Job.Module4",
                 "Hologram.Test.Fixtures.Job.Module5",
                 "Hologram.Test.Fixtures.Job.Module6",
                 "Hologram.Test.Fixtures.Job.Module7",
                 "Hologram.Test.Fixtures.Job.Module8",
                 "Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module12",
                 "Hologram.Test.Fixtures.Policy.Module1",
                 "Hologram.Test.Fixtures.Policy.Module10",
                 "Hologram.Test.Fixtures.Policy.Module11",
                 "Hologram.Test.Fixtures.Policy.Module12",
                 "Hologram.Test.Fixtures.Policy.Module13",
                 "Hologram.Test.Fixtures.Policy.Module14",
                 "Hologram.Test.Fixtures.Policy.Module15",
                 "Hologram.Test.Fixtures.Policy.Module16",
                 "Hologram.Test.Fixtures.Policy.Module17",
                 "Hologram.Test.Fixtures.Policy.Module18",
                 "Hologram.Test.Fixtures.Policy.Module19",
                 "Hologram.Test.Fixtures.Policy.Module2",
                 "Hologram.Test.Fixtures.Policy.Module20",
                 "Hologram.Test.Fixtures.Policy.Module21",
                 "Hologram.Test.Fixtures.Policy.Module22",
                 "Hologram.Test.Fixtures.Policy.Module23",
                 "Hologram.Test.Fixtures.Policy.Module24",
                 "Hologram.Test.Fixtures.Policy.Module25",
                 "Hologram.Test.Fixtures.Policy.Module26",
                 "Hologram.Test.Fixtures.Policy.Module27",
                 "Hologram.Test.Fixtures.Policy.Module28",
                 "Hologram.Test.Fixtures.Policy.Module29",
                 "Hologram.Test.Fixtures.Policy.Module3",
                 "Hologram.Test.Fixtures.Policy.Module30",
                 "Hologram.Test.Fixtures.Policy.Module31",
                 "Hologram.Test.Fixtures.Policy.Module32",
                 "Hologram.Test.Fixtures.Policy.Module33",
                 "Hologram.Test.Fixtures.Policy.Module34",
                 "Hologram.Test.Fixtures.Policy.Module35",
                 "Hologram.Test.Fixtures.Policy.Module36",
                 "Hologram.Test.Fixtures.Policy.Module37",
                 "Hologram.Test.Fixtures.Policy.Module38",
                 "Hologram.Test.Fixtures.Policy.Module39",
                 "Hologram.Test.Fixtures.Policy.Module4",
                 "Hologram.Test.Fixtures.Policy.Module40",
                 "Hologram.Test.Fixtures.Policy.Module41",
                 "Hologram.Test.Fixtures.Policy.Module42",
                 "Hologram.Test.Fixtures.Policy.Module43",
                 "Hologram.Test.Fixtures.Policy.Module44",
                 "Hologram.Test.Fixtures.Policy.Module45",
                 "Hologram.Test.Fixtures.Policy.Module46",
                 "Hologram.Test.Fixtures.Policy.Module47",
                 "Hologram.Test.Fixtures.Policy.Module48",
                 "Hologram.Test.Fixtures.Policy.Module49",
                 "Hologram.Test.Fixtures.Policy.Module5",
                 "Hologram.Test.Fixtures.Policy.Module50",
                 "Hologram.Test.Fixtures.Policy.Module51",
                 "Hologram.Test.Fixtures.Policy.Module52",
                 "Hologram.Test.Fixtures.Policy.Module53",
                 "Hologram.Test.Fixtures.Policy.Module54",
                 "Hologram.Test.Fixtures.Policy.Module55",
                 "Hologram.Test.Fixtures.Policy.Module56",
                 "Hologram.Test.Fixtures.Policy.Module57",
                 "Hologram.Test.Fixtures.Policy.Module58",
                 "Hologram.Test.Fixtures.Policy.Module59",
                 "Hologram.Test.Fixtures.Policy.Module6",
                 "Hologram.Test.Fixtures.Policy.Module60",
                 "Hologram.Test.Fixtures.Policy.Module61",
                 "Hologram.Test.Fixtures.Policy.Module62",
                 "Hologram.Test.Fixtures.Policy.Module63",
                 "Hologram.Test.Fixtures.Policy.Module64",
                 "Hologram.Test.Fixtures.Policy.Module65",
                 "Hologram.Test.Fixtures.Policy.Module66",
                 "Hologram.Test.Fixtures.Policy.Module67",
                 "Hologram.Test.Fixtures.Policy.Module68",
                 "Hologram.Test.Fixtures.Policy.Module69",
                 "Hologram.Test.Fixtures.Policy.Module7",
                 "Hologram.Test.Fixtures.Policy.Module70",
                 "Hologram.Test.Fixtures.Policy.Module71",
                 "Hologram.Test.Fixtures.Policy.Module72",
                 "Hologram.Test.Fixtures.Policy.Module8",
                 "Hologram.Test.Fixtures.Policy.Module9",
                 "Hologram.Test.Fixtures.Policy.Readers.Module1",
                 "Hologram.Test.Fixtures.Policy.Readers.Module10",
                 "Hologram.Test.Fixtures.Policy.Readers.Module11",
                 "Hologram.Test.Fixtures.Policy.Readers.Module12",
                 "Hologram.Test.Fixtures.Policy.Readers.Module13",
                 "Hologram.Test.Fixtures.Policy.Readers.Module14",
                 "Hologram.Test.Fixtures.Policy.Readers.Module15",
                 "Hologram.Test.Fixtures.Policy.Readers.Module16",
                 "Hologram.Test.Fixtures.Policy.Readers.Module17",
                 "Hologram.Test.Fixtures.Policy.Readers.Module18",
                 "Hologram.Test.Fixtures.Policy.Readers.Module19",
                 "Hologram.Test.Fixtures.Policy.Readers.Module2",
                 "Hologram.Test.Fixtures.Policy.Readers.Module20",
                 "Hologram.Test.Fixtures.Policy.Readers.Module21",
                 "Hologram.Test.Fixtures.Policy.Readers.Module22",
                 "Hologram.Test.Fixtures.Policy.Readers.Module23",
                 "Hologram.Test.Fixtures.Policy.Readers.Module24",
                 "Hologram.Test.Fixtures.Policy.Readers.Module25",
                 "Hologram.Test.Fixtures.Policy.Readers.Module26",
                 "Hologram.Test.Fixtures.Policy.Readers.Module27",
                 "Hologram.Test.Fixtures.Policy.Readers.Module28",
                 "Hologram.Test.Fixtures.Policy.Readers.Module29",
                 "Hologram.Test.Fixtures.Policy.Readers.Module3",
                 "Hologram.Test.Fixtures.Policy.Readers.Module30",
                 "Hologram.Test.Fixtures.Policy.Readers.Module31",
                 "Hologram.Test.Fixtures.Policy.Readers.Module32",
                 "Hologram.Test.Fixtures.Policy.Readers.Module33",
                 "Hologram.Test.Fixtures.Policy.Readers.Module4",
                 "Hologram.Test.Fixtures.Policy.Readers.Module5",
                 "Hologram.Test.Fixtures.Policy.Readers.Module6",
                 "Hologram.Test.Fixtures.Policy.Readers.Module7",
                 "Hologram.Test.Fixtures.Policy.Readers.Module8",
                 "Hologram.Test.Fixtures.Policy.Readers.Module9",
                 "Hologram.Test.Fixtures.Sync.Lens.Related.Module1",
                 "Hologram.Test.Fixtures.Sync.Lens.Related.Module2",
                 "Hologram.Test.Fixtures.Sync.Lens.Related.Module3",
                 "Hologram.Test.Fixtures.Sync.Lens.Related.Module4",
                 "Hologram.Test.Fixtures.Sync.Lens.Related.Module5",
                 "Hologram.Test.Fixtures.Sync.Lens.Related.Module6",
                 "Hologram.Test.Fixtures.WriteBatch.Module1",
                 "Hologram.Test.Fixtures.WriteBatch.Module10",
                 "Hologram.Test.Fixtures.WriteBatch.Module11",
                 "Hologram.Test.Fixtures.WriteBatch.Module12",
                 "Hologram.Test.Fixtures.WriteBatch.Module13",
                 "Hologram.Test.Fixtures.WriteBatch.Module14",
                 "Hologram.Test.Fixtures.WriteBatch.Module15",
                 "Hologram.Test.Fixtures.WriteBatch.Module16",
                 "Hologram.Test.Fixtures.WriteBatch.Module17",
                 "Hologram.Test.Fixtures.WriteBatch.Module18",
                 "Hologram.Test.Fixtures.WriteBatch.Module2",
                 "Hologram.Test.Fixtures.WriteBatch.Module3",
                 "Hologram.Test.Fixtures.WriteBatch.Module4",
                 "Hologram.Test.Fixtures.WriteBatch.Module5",
                 "Hologram.Test.Fixtures.WriteBatch.Module6",
                 "Hologram.Test.Fixtures.WriteBatch.Module7",
                 "Hologram.Test.Fixtures.WriteBatch.Module8",
                 "Hologram.Test.Fixtures.WriteBatch.Module9"
               ],
               "hologram_role_grant_role_$enum" => [
                 "Hologram.Test.Fixtures.Role.Module1",
                 "Hologram.Test.Fixtures.Role.Module2",
                 "admin",
                 "editor",
                 "maintainer",
                 "member",
                 "owner",
                 "viewer"
               ],
               "test_fixtures_policy_module59_status_$enum" => ["pending", "approved", "rejected"],
               "test_fixtures_policy_module67_status_$enum" => ["draft", "paid", "sent"],
               "test_fixtures_entity_module17_priority_$enum" => ["low", "medium", "high"],
               "test_fixtures_entity_module24_level_$enum" => ["low", "medium", "high"],
               "test_fixtures_entity_module24_priority_$enum" => ["low", "medium", "high"],
               "test_fixtures_entity_module24_tier_$enum" => ["low", "high"],
               "test_fixtures_entity_module31_floor_$enum" => ["low", "medium", "high"],
               "test_fixtures_entity_module31_tier_$enum" => ["low", "high"],
               "test_fixtures_entity_module39_kind_$enum" => ["guest", "staff"],
               "test_fixtures_entity_module63_status_$enum" => ["draft", "paid", "sent"],
               "test_fixtures_entity_module65_status_$enum" => ["draft", "paid", "sent"],
               "test_fixtures_job_module1_actor_kind_$enum" => ["user", "visitor", "server"],
               "test_fixtures_job_module1_status_$enum" => [
                 "queued",
                 "running",
                 "done",
                 "failed",
                 "cancelled"
               ],
               "test_fixtures_job_module2_actor_kind_$enum" => ["user", "visitor", "server"],
               "test_fixtures_job_module2_status_$enum" => [
                 "queued",
                 "running",
                 "done",
                 "failed",
                 "cancelled"
               ],
               "test_fixtures_job_module3_outcome_$enum" => [
                 "cancelled_error",
                 "cancelled_ok",
                 "create_allowed_row",
                 "create_granting_row",
                 "create_next",
                 "create_row",
                 "delete_self",
                 "error",
                 "exit",
                 "garbage",
                 "hang",
                 "make_due",
                 "ok",
                 "ok_tuple",
                 "postpone",
                 "postpone_then_make_due",
                 "raise",
                 "record_actor",
                 "recreated",
                 "rescheduled",
                 "superseded",
                 "swept",
                 "throw"
               ],
               "test_fixtures_job_module3_actor_kind_$enum" => ["user", "visitor", "server"],
               "test_fixtures_job_module3_status_$enum" => [
                 "queued",
                 "running",
                 "done",
                 "failed",
                 "cancelled"
               ],
               "test_fixtures_job_module4_actor_kind_$enum" => ["user", "visitor", "server"],
               "test_fixtures_job_module4_status_$enum" => [
                 "queued",
                 "running",
                 "done",
                 "failed",
                 "cancelled"
               ],
               "test_fixtures_job_module5_actor_kind_$enum" => ["user", "visitor", "server"],
               "test_fixtures_job_module5_status_$enum" => [
                 "queued",
                 "running",
                 "done",
                 "failed",
                 "cancelled"
               ],
               "test_fixtures_job_module6_actor_kind_$enum" => ["user", "visitor", "server"],
               "test_fixtures_job_module6_status_$enum" => [
                 "queued",
                 "running",
                 "done",
                 "failed",
                 "cancelled"
               ],
               "test_fixtures_job_module7_actor_kind_$enum" => ["user", "visitor", "server"],
               "test_fixtures_job_module7_status_$enum" => [
                 "queued",
                 "running",
                 "done",
                 "failed",
                 "cancelled"
               ],
               "test_fixtures_job_module8_actor_kind_$enum" => ["user", "visitor", "server"],
               "test_fixtures_job_module8_status_$enum" => [
                 "queued",
                 "running",
                 "done",
                 "failed",
                 "cancelled"
               ],
               "test_fixtures_entity_module4_c_$enum" => ["x", "y"],
               "test_fixtures_entity_module53_kind_$enum" => ["x", "y"],
               "test_fixtures_entity_module67_kind_$enum" => ["x", "y"]
             }
    end

    test "introspects enum values in sort order after positioned additions" do
      add_statement =
        ~s(ALTER TYPE "hologram_data"."test_fixtures_entity_module4_c_$enum" ) <>
          "ADD VALUE 'w' BEFORE 'x'"

      {:ok, _result} = Connection.query(add_statement)

      assert schema().enum_types["test_fixtures_entity_module4_c_$enum"] == ["w", "x", "y"]
    end

    test "introspects an enum type that has no values yet" do
      create_statement = ~s{CREATE TYPE "hologram_data"."empty_$enum" AS ENUM ()}

      {:ok, _result} = Connection.query(create_statement)

      assert schema().enum_types["empty_$enum"] == []
    end

    test "excludes enum types outside the hologram_data schema" do
      create_statement = ~s{CREATE TYPE "public"."alien_$enum" AS ENUM ('a')}

      {:ok, _result} = Connection.query(create_statement)

      refute Map.has_key?(schema().enum_types, "alien_$enum")
    end
  end
end
