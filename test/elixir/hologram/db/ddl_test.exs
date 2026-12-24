defmodule Hologram.DB.DDLTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.DB.DDL

  describe "built_index_check_statement/1" do
    test "counts the valid indexes carrying the name" do
      expected =
        normalize_newlines("""
        SELECT COUNT(*)
        FROM pg_catalog.pg_index i
        JOIN pg_catalog.pg_class c ON c.oid = i.indexrelid
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'hologram_data' AND c.relname = 'task_project_id_$idx' AND i.indisvalid = TRUE\
        """)

      assert normalize_newlines(built_index_check_statement("task_project_id_$idx")) == expected
    end

    test "escapes a quote in the index name" do
      statement = normalize_newlines(built_index_check_statement("od'd_$idx"))

      assert statement =~ ~s(c.relname = 'od''d_$idx')
    end
  end

  describe "cast_check_statement/4" do
    test "counts rows with fractional parts or an out-of-range magnitude for float8 to int8" do
      assert cast_check_statement("task", "score", "float8", "int8") ==
               ~s/SELECT COUNT(*) FROM "hologram_data"."task" / <>
                 ~s/WHERE "score" <> trunc("score") / <>
                 ~s/OR "score" >= 9223372036854775808::float8 / <>
                 ~s/OR "score" < -9223372036854775808::float8/
    end

    test "counts rows with non-integer or out-of-range text for text to int8" do
      assert cast_check_statement("task", "count", "text", "int8") ==
               ~s/SELECT COUNT(*) FROM "hologram_data"."task" WHERE / <>
                 ~s/CASE WHEN NOT ("count" ~ '^\\s*[+-]?[0-9]+\\s*$') THEN true / <>
                 ~s/WHEN "count" ~ '^\\s*[+-]?0*[1-9][0-9]{19,}\\s*$' THEN true / <>
                 ~s/ELSE "count"::numeric NOT BETWEEN / <>
                 ~s/-9223372036854775808 AND 9223372036854775807 END/
    end

    test "counts rows with non-numeric or out-of-range text for text to float8" do
      assert cast_check_statement("task", "score", "text", "float8") ==
               ~s/SELECT COUNT(*) FROM "hologram_data"."task" WHERE / <>
                 ~s/CASE WHEN "score" ~* '^\\s*[+-]?(inf(inity)?|nan)\\s*$' THEN false / <>
                 ~s/WHEN NOT ("score" ~ / <>
                 ~s/'^\\s*[+-]?([0-9]+(\\.[0-9]*)?|\\.[0-9]+)([eE][+-]?[0-9]+)?\\s*$') / <>
                 ~s/THEN true / <>
                 ~s/WHEN "score" ~ '^\\s*[+-]?(0+(\\.0*)?|\\.0+)([eE][+-]?[0-9]+)?\\s*$' / <>
                 ~s/THEN false / <>
                 ~s/WHEN length("score") > 2000 THEN true / <>
                 ~s/WHEN "score" ~ '[eE][+-]?[0-9]{4,}\\s*$' THEN true / <>
                 ~s/ELSE abs("score"::numeric) > 1.7976931348623157e308 / <>
                 ~s/OR abs("score"::numeric) < 4.9406564584124654e-324 END/
    end

    test "counts rows with a time part for timestamptz to date" do
      assert cast_check_statement("task", "due_at", "timestamptz", "date") ==
               ~s{SELECT COUNT(*) FROM "hologram_data"."task" } <>
                 ~s{WHERE "due_at" <> date_trunc('day', "due_at")}
    end
  end

  describe "cast_class/2" do
    # Every ordered pair of the eight builtin types, as a literal table: 64 cells, so no
    # combination can be added to the type set and quietly land in :unsupported unnoticed.
    # Read down the FROM column, across the TO row.
    test "classifies every pair of builtin types" do
      classes = %{
        {"boolean", "boolean"} => :safe,
        {"boolean", "date"} => :unsupported,
        {"boolean", "float8"} => :unsupported,
        {"boolean", "int8"} => :unsupported,
        {"boolean", "text"} => :safe,
        {"boolean", "time"} => :unsupported,
        {"boolean", "timestamptz"} => :unsupported,
        {"boolean", "uuid"} => :unsupported,
        {"date", "boolean"} => :unsupported,
        {"date", "date"} => :safe,
        {"date", "float8"} => :unsupported,
        {"date", "int8"} => :unsupported,
        {"date", "text"} => :safe,
        {"date", "time"} => :unsupported,
        {"date", "timestamptz"} => :safe,
        {"date", "uuid"} => :unsupported,
        {"float8", "boolean"} => :unsupported,
        {"float8", "date"} => :unsupported,
        {"float8", "float8"} => :safe,
        {"float8", "int8"} => :data_dependent,
        {"float8", "text"} => :safe,
        {"float8", "time"} => :unsupported,
        {"float8", "timestamptz"} => :unsupported,
        {"float8", "uuid"} => :unsupported,
        {"int8", "boolean"} => :unsupported,
        {"int8", "date"} => :unsupported,
        {"int8", "float8"} => :safe,
        {"int8", "int8"} => :safe,
        {"int8", "text"} => :safe,
        {"int8", "time"} => :unsupported,
        {"int8", "timestamptz"} => :unsupported,
        {"int8", "uuid"} => :unsupported,
        {"text", "boolean"} => :unsupported,
        {"text", "date"} => :unsupported,
        {"text", "float8"} => :data_dependent,
        {"text", "int8"} => :data_dependent,
        {"text", "text"} => :safe,
        {"text", "time"} => :unsupported,
        {"text", "timestamptz"} => :unsupported,
        {"text", "uuid"} => :unsupported,
        {"time", "boolean"} => :unsupported,
        {"time", "date"} => :unsupported,
        {"time", "float8"} => :unsupported,
        {"time", "int8"} => :unsupported,
        {"time", "text"} => :safe,
        {"time", "time"} => :safe,
        {"time", "timestamptz"} => :unsupported,
        {"time", "uuid"} => :unsupported,
        {"timestamptz", "boolean"} => :unsupported,
        {"timestamptz", "date"} => :data_dependent,
        {"timestamptz", "float8"} => :unsupported,
        {"timestamptz", "int8"} => :unsupported,
        {"timestamptz", "text"} => :safe,
        {"timestamptz", "time"} => :unsupported,
        {"timestamptz", "timestamptz"} => :safe,
        {"timestamptz", "uuid"} => :unsupported,
        {"uuid", "boolean"} => :unsupported,
        {"uuid", "date"} => :unsupported,
        {"uuid", "float8"} => :unsupported,
        {"uuid", "int8"} => :unsupported,
        {"uuid", "text"} => :safe,
        {"uuid", "time"} => :unsupported,
        {"uuid", "timestamptz"} => :unsupported,
        {"uuid", "uuid"} => :safe
      }

      actual =
        Map.new(classes, fn {{from_type, to_type}, _class} ->
          {{from_type, to_type}, cast_class(from_type, to_type)}
        end)

      assert actual == classes
    end

    # A derived enum type is not in the builtin set, and only one direction is automatic:
    # text is the universal sink, and nothing casts INTO an enum without knowing its values.
    test "classifies a derived enum type to text as safe and back as unsupported" do
      assert cast_class("task_status_$enum", "text") == :safe
      assert cast_class("task_status_$enum", "task_status_$enum") == :safe
      assert cast_class("text", "task_status_$enum") == :unsupported
      assert cast_class("int8", "task_status_$enum") == :unsupported
    end

    # Every pair the table above marks :data_dependent has a check statement, and no other
    # pair does - the two are one fact. A pair in only one of them would raise at apply time
    # for want of a clause, or refuse rows that nothing ever checks.
    test "gives every data-dependent pair a check statement, and only those" do
      builtin_types = ["boolean", "date", "float8", "int8", "text", "time", "timestamptz", "uuid"]
      pairs = for from_type <- builtin_types, to_type <- builtin_types, do: {from_type, to_type}

      {data_dependent, others} =
        Enum.split_with(pairs, fn {from_type, to_type} ->
          cast_class(from_type, to_type) == :data_dependent
        end)

      Enum.each(data_dependent, fn {from_type, to_type} ->
        assert is_binary(cast_check_statement("task", "value", from_type, to_type))
      end)

      Enum.each(others, fn {from_type, to_type} ->
        assert_raise FunctionClauseError, fn ->
          cast_check_statement("task", "value", from_type, to_type)
        end
      end)
    end
  end

  describe "cast_duplicate_check_statement/5" do
    test "counts the key groups that repeat once the column is converted" do
      statement =
        cast_duplicate_check_statement(
          "task",
          ["project_id", "slug"],
          "slug",
          "int8",
          ["project_id", "slug"]
        )

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM "hologram_data"."task" } <>
                 ~s{WHERE "project_id" IS NOT NULL AND "slug" IS NOT NULL } <>
                 ~s{GROUP BY "project_id", "slug"::int8 HAVING COUNT(*) > 1) AS duplicates}
    end

    test "skips the rows holding NULL in a not-null column, read before the cast" do
      statement =
        cast_duplicate_check_statement("task", ["project_id", "slug"], "slug", "int8", ["slug"])

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM "hologram_data"."task" } <>
                 ~s{WHERE "slug" IS NOT NULL } <>
                 ~s{GROUP BY "project_id", "slug"::int8 HAVING COUNT(*) > 1) AS duplicates}
    end

    test "compares nulls as values with no not-null columns" do
      statement =
        cast_duplicate_check_statement("task", ["estimate", "slug"], "estimate", "float8", [])

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM "hologram_data"."task" } <>
                 ~s{GROUP BY "estimate"::float8, "slug" HAVING COUNT(*) > 1) AS duplicates}
    end
  end

  describe "duplicate_check_statement/4" do
    test "counts the duplicate key groups, nulls compared as values" do
      statement = duplicate_check_statement("task", ["project_id", "slug"], [])

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM "hologram_data"."task" } <>
                 ~s{GROUP BY "project_id", "slug" HAVING COUNT(*) > 1) AS duplicates}
    end

    test "skips the rows holding NULL in any column when every column is not-null" do
      statement =
        duplicate_check_statement("task", ["project_id", "slug"], ["project_id", "slug"])

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM "hologram_data"."task" } <>
                 ~s{WHERE "project_id" IS NOT NULL AND "slug" IS NOT NULL } <>
                 ~s{GROUP BY "project_id", "slug" HAVING COUNT(*) > 1) AS duplicates}
    end

    test "skips only the rows holding NULL in a not-null column" do
      statement = duplicate_check_statement("task", ["project_id", "slug"], ["slug"])

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM "hologram_data"."task" } <>
                 ~s{WHERE "slug" IS NOT NULL } <>
                 ~s{GROUP BY "project_id", "slug" HAVING COUNT(*) > 1) AS duplicates}
    end

    test "counts only the groups holding a row the written condition meets" do
      statement = duplicate_check_statement("task", ["slug"], ["slug"], ~s{"amount" IS NULL})

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM "hologram_data"."task" } <>
                 ~s{WHERE "slug" IS NOT NULL GROUP BY "slug" HAVING COUNT(*) > 1 } <>
                 ~s{AND COUNT(*) FILTER (WHERE "amount" IS NULL) > 0) AS duplicates}
    end
  end

  describe "enum_values_check_statement/3" do
    test "counts rows holding any of the given values" do
      assert enum_values_check_statement("task", "status", ["wip", "blocked"]) ==
               ~s{SELECT COUNT(*) FROM "hologram_data"."task" } <>
                 ~s{WHERE "status"::text IN ('wip', 'blocked')}
    end
  end

  describe "filled_duplicate_check_statement/4" do
    test "counts the key groups that repeat once the column's nulls take the bound value" do
      statement =
        filled_duplicate_check_statement(
          "task",
          ["project_id", "slug"],
          "slug",
          ["project_id", "slug"]
        )

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM "hologram_data"."task" } <>
                 ~s{WHERE "project_id" IS NOT NULL } <>
                 ~s{GROUP BY "project_id", COALESCE("slug", $1) HAVING COUNT(*) > 1 } <>
                 ~s{AND COUNT(*) FILTER (WHERE "slug" IS NULL) > 0) AS duplicates}
    end

    test "compares nulls as values with no not-null columns" do
      statement =
        filled_duplicate_check_statement("task", ["project_id", "slug"], "project_id", [])

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM "hologram_data"."task" } <>
                 ~s{GROUP BY COALESCE("project_id", $1), "slug" HAVING COUNT(*) > 1 } <>
                 ~s{AND COUNT(*) FILTER (WHERE "project_id" IS NULL) > 0) AS duplicates}
    end

    test "skips the rows holding NULL in a not-null column other than the filled one" do
      statement =
        filled_duplicate_check_statement("task", ["project_id", "slug", "code"], "code", [
          "slug",
          "code"
        ])

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM "hologram_data"."task" } <>
                 ~s{WHERE "slug" IS NOT NULL } <>
                 ~s{GROUP BY "project_id", "slug", COALESCE("code", $1) HAVING COUNT(*) > 1 } <>
                 ~s{AND COUNT(*) FILTER (WHERE "code" IS NULL) > 0) AS duplicates}
    end

    test "filters nothing when the filled column is the only not-null one" do
      statement = filled_duplicate_check_statement("task", ["slug"], "slug", ["slug"])

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM "hologram_data"."task" } <>
                 ~s{GROUP BY COALESCE("slug", $1) HAVING COUNT(*) > 1 } <>
                 ~s{AND COUNT(*) FILTER (WHERE "slug" IS NULL) > 0) AS duplicates}
    end
  end

  describe "grant_id_update_statement/1" do
    test "moves each grant from the old id to the new one, both given as text" do
      assert grant_id_update_statement("hologram_role_grant") ==
               ~s{UPDATE "hologram_data"."hologram_role_grant" AS "grant" } <>
                 ~s{SET "id" = "moved"."new"::uuid } <>
                 ~s{FROM unnest($1::text[], $2::text[]) AS "moved" ("old", "new") } <>
                 ~s{WHERE "grant"."id" = "moved"."old"::uuid}
    end
  end

  describe "grant_identity_statement/2" do
    test "reads a page of the grants holding the label, by id, as text" do
      assert grant_identity_statement("hologram_role_grant", "role") ==
               ~s{SELECT "id"::text, "user_id"::text, "entity_type"::text, } <>
                 ~s{"entity_id"::text, "role"::text } <>
                 ~s{FROM "hologram_data"."hologram_role_grant" } <>
                 ~s{WHERE "role"::text = $1 AND "id" > $2::text::uuid } <>
                 ~s{ORDER BY "hologram_data"."hologram_role_grant"."id" LIMIT $3}
    end
  end

  describe "grant_clash_check_statement/3" do
    test "counts the keys holding both roles, per entity type" do
      assert grant_clash_check_statement("hologram_role_grant", "role", "entity_type") ==
               ~s{SELECT "entity_type"::text, COUNT(*) FROM (SELECT "entity_type" } <>
                 ~s{FROM "hologram_data"."hologram_role_grant" } <>
                 ~s{WHERE "role"::text IN ($1, $2) } <>
                 ~s{AND ($3::text IS NULL OR "entity_type"::text = $3) } <>
                 ~s{GROUP BY "user_id", "entity_type", "entity_id" } <>
                 ~s{HAVING COUNT(DISTINCT "role") > 1) AS clashes GROUP BY 1 ORDER BY 1}
    end
  end

  describe "grant_repeat_check_statement/2" do
    test "counts the identity key groups that repeat among the grants holding the label" do
      assert grant_repeat_check_statement("hologram_role_grant", "role") ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM "hologram_data"."hologram_role_grant" } <>
                 ~s{WHERE "role"::text = $1 } <>
                 ~s{GROUP BY "user_id", "entity_type", "entity_id", "role" } <>
                 ~s{HAVING COUNT(*) > 1) AS repeats}
    end
  end

  describe "inserted_duplicate_check_statement/5" do
    test "counts the key groups a new row repeats, skipping keys with a null" do
      statement =
        inserted_duplicate_check_statement(
          "task",
          ["project_id", "slug"],
          ["project_id", "slug"],
          ~s|SELECT 2 AS "project_id", 1 AS "slug"|,
          ["project_id", "slug"]
        )

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM (SELECT "project_id", "slug", } <>
                 ~s{FALSE AS "$inserted" FROM "hologram_data"."task" UNION ALL } <>
                 ~s{SELECT "project_id", "slug", TRUE } <>
                 ~s{FROM (SELECT 2 AS "project_id", 1 AS "slug") AS "$new") } <>
                 ~s{AS "$rows" WHERE "project_id" IS NOT NULL AND "slug" IS NOT NULL } <>
                 ~s{GROUP BY "project_id", "slug" } <>
                 ~s{HAVING COUNT(*) > 1 AND bool_or("$inserted")) AS duplicates}
    end

    test "reads a column the rows aren't given as null and compares nulls as values" do
      statement =
        inserted_duplicate_check_statement(
          "task",
          ["project_id", "slug"],
          [],
          ~s|SELECT 1 AS "slug"|,
          ["slug"]
        )

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM (SELECT "project_id", "slug", } <>
                 ~s{FALSE AS "$inserted" FROM "hologram_data"."task" UNION ALL } <>
                 ~s{SELECT NULL, "slug", TRUE FROM (SELECT 1 AS "slug") AS "$new") } <>
                 ~s{AS "$rows" GROUP BY "project_id", "slug" } <>
                 ~s{HAVING COUNT(*) > 1 AND bool_or("$inserted")) AS duplicates}
    end

    test "skips only the keys holding NULL in a not-null column" do
      statement =
        inserted_duplicate_check_statement(
          "task",
          ["project_id", "slug"],
          ["slug"],
          ~s|SELECT 1 AS "slug"|,
          ["slug"]
        )

      assert statement ==
               ~s{SELECT COUNT(*) FROM (SELECT 1 FROM (SELECT "project_id", "slug", } <>
                 ~s{FALSE AS "$inserted" FROM "hologram_data"."task" UNION ALL } <>
                 ~s{SELECT NULL, "slug", TRUE FROM (SELECT 1 AS "slug") AS "$new") } <>
                 ~s{AS "$rows" WHERE "slug" IS NOT NULL GROUP BY "project_id", "slug" } <>
                 ~s{HAVING COUNT(*) > 1 AND bool_or("$inserted")) AS duplicates}
    end
  end

  describe "invalid_index_check_statement/1" do
    test "counts the invalid indexes carrying the name" do
      expected =
        normalize_newlines("""
        SELECT COUNT(*)
        FROM pg_catalog.pg_index i
        JOIN pg_catalog.pg_class c ON c.oid = i.indexrelid
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'hologram_data' AND c.relname = 'task_project_id_$idx' AND i.indisvalid = FALSE\
        """)

      assert normalize_newlines(invalid_index_check_statement("task_project_id_$idx")) ==
               expected
    end

    test "escapes a quote in the index name" do
      statement = normalize_newlines(invalid_index_check_statement("od'd_$idx"))

      assert statement =~ ~s(c.relname = 'od''d_$idx')
    end
  end

  describe "invalid_indexes_statement/1" do
    test "lists the invalid indexes of the data schema, by name, with whether they take writes and are live" do
      statement = normalize_newlines(invalid_indexes_statement())

      assert statement =~ "SELECT ic.relname, i.indisready, i.indislive"
      assert statement =~ "WHERE n.nspname = 'hologram_data' AND NOT i.indisvalid\n"
      assert statement =~ "ORDER BY ic.relname"
    end

    test "lists the invalid unique indexes of the data schema" do
      statement = normalize_newlines(invalid_indexes_statement(true))

      assert statement =~ "SELECT ic.relname, i.indisready, i.indislive"

      assert statement =~
               "WHERE n.nspname = 'hologram_data' AND NOT i.indisvalid AND i.indisunique"
    end

    test "lists the other invalid indexes of the data schema" do
      statement = normalize_newlines(invalid_indexes_statement(false))

      assert statement =~
               "WHERE n.nspname = 'hologram_data' AND NOT i.indisvalid AND NOT i.indisunique"
    end
  end

  describe "not_null_columns/1" do
    test "gives every column of an index keeping nulls distinct" do
      index = %{columns: ["project_id", "slug"], nulls_distinct: true, unique: true}

      assert not_null_columns(index) == ["project_id", "slug"]
    end

    test "gives no column of an index comparing nulls as values with no condition" do
      index = %{columns: ["project_id", "slug"], nulls_distinct: false, unique: true}

      assert not_null_columns(index) == []
    end

    test "gives the condition's columns of an index comparing nulls as values" do
      index = %{
        columns: ["project_id", "slug"],
        not_null: ["slug"],
        nulls_distinct: false,
        unique: true
      }

      assert not_null_columns(index) == ["slug"]
    end
  end

  describe "null_check_statement/2" do
    test "counts rows with a NULL in the column" do
      assert null_check_statement("task", "subtitle") ==
               ~s{SELECT COUNT(*) FROM "hologram_data"."task" WHERE "subtitle" IS NULL}
    end
  end

  describe "null_exists_statement/2" do
    test "asks whether any row holds a NULL in the column" do
      assert null_exists_statement("task", "subtitle") ==
               ~s{SELECT EXISTS (SELECT 1 FROM "hologram_data"."task" WHERE "subtitle" IS NULL)}
    end
  end

  describe "rows_check_statement/1" do
    test "counts the rows of the table" do
      assert rows_check_statement("task") ==
               ~s{SELECT COUNT(*) FROM "hologram_data"."task"}
    end
  end

  describe "statements/1 for add_column" do
    test "renders a time column type without schema-qualifying it" do
      op = %{
        op: :add_column,
        table: "task",
        column: "opens_at",
        definition: %{type: "time", collation: nil, null: true}
      }

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" ADD COLUMN "opens_at" time)
             ]
    end

    test "renders the column definition with collation and nullability" do
      op = %{
        op: :add_column,
        table: "task",
        column: "name",
        definition: %{type: "text", collation: "C", null: false}
      }

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" ADD COLUMN "name" text COLLATE "C" NOT NULL)
             ]
    end

    test "renders optional columns without the NOT NULL clause" do
      op = %{
        op: :add_column,
        table: "task",
        column: "done",
        definition: %{type: "boolean", collation: nil, null: true}
      }

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" ADD COLUMN "done" boolean)
             ]
    end
  end

  describe "statements/1 for add_enum_value" do
    test "renders a plain append for nil position" do
      op = %{
        op: :add_enum_value,
        enum_type: "task_status_$enum",
        value: "archived",
        position: nil
      }

      assert statements(op) == [
               ~s(ALTER TYPE "hologram_data"."task_status_$enum" ADD VALUE 'archived')
             ]
    end

    test "renders the BEFORE anchor for positioned values" do
      op = %{
        op: :add_enum_value,
        enum_type: "task_status_$enum",
        value: "draft",
        position: {:before, "todo"}
      }

      assert statements(op) == [
               ~s(ALTER TYPE "hologram_data"."task_status_$enum" ) <>
                 "ADD VALUE 'draft' BEFORE 'todo'"
             ]
    end
  end

  describe "statements/1 for add_foreign_key" do
    test "renders a named constraint referencing the target id with the delete action" do
      op = %{
        op: :add_foreign_key,
        table: "task",
        column: "project_id",
        references: "project",
        on_delete: :restrict,
        constraint: "task_project_id_$fk"
      }

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" ) <>
                 ~s(ADD CONSTRAINT "task_project_id_$fk" ) <>
                 ~s{FOREIGN KEY ("project_id") } <>
                 ~s{REFERENCES "hologram_data"."project" ("id") } <>
                 "ON DELETE RESTRICT"
             ]
    end

    test "renders the no action delete action" do
      op = %{
        op: :add_foreign_key,
        table: "hologram_role_grant",
        column: "user_id",
        references: "user",
        on_delete: :no_action,
        constraint: "hologram_role_grant_user_id_$fk"
      }

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."hologram_role_grant" ) <>
                 ~s(ADD CONSTRAINT "hologram_role_grant_user_id_$fk" ) <>
                 ~s{FOREIGN KEY ("user_id") } <>
                 ~s{REFERENCES "hologram_data"."user" ("id") } <>
                 "ON DELETE NO ACTION"
             ]
    end
  end

  describe "statements/1 for alter_column" do
    test "renders SET NOT NULL when the column becomes required" do
      op = %{
        op: :alter_column,
        table: "task",
        column: "name",
        before: %{type: "text", collation: "C", null: true},
        after: %{type: "text", collation: "C", null: false}
      }

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" ALTER COLUMN "name" SET NOT NULL)
             ]
    end

    test "renders DROP NOT NULL when the column becomes optional" do
      op = %{
        op: :alter_column,
        table: "task",
        column: "name",
        before: %{type: "text", collation: "C", null: false},
        after: %{type: "text", collation: "C", null: true}
      }

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" ALTER COLUMN "name" DROP NOT NULL)
             ]
    end

    test "renders a type change with a USING cast" do
      op = %{
        op: :alter_column,
        table: "task",
        column: "count",
        before: %{type: "int8", collation: nil, null: false},
        after: %{type: "float8", collation: nil, null: false}
      }

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" ) <>
                 ~s(ALTER COLUMN "count" TYPE float8 USING "count"::float8)
             ]
    end

    test "renders a type change to a collated type with the collation" do
      op = %{
        op: :alter_column,
        table: "task",
        column: "count",
        before: %{type: "int8", collation: nil, null: false},
        after: %{type: "text", collation: "C", null: false}
      }

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" ) <>
                 ~s(ALTER COLUMN "count" TYPE text COLLATE "C" USING "count"::text)
             ]
    end

    test "renders a move between two enum types with a cast through text" do
      op = %{
        op: :alter_column,
        table: "task",
        column: "status",
        before: %{type: "a", collation: nil, null: true},
        after: %{type: "b", collation: nil, null: true},
        values: ["todo", "done"]
      }

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" ) <>
                 ~s(ALTER COLUMN "status" TYPE "hologram_data"."b" ) <>
                 ~s(USING "status"::text::"hologram_data"."b")
             ]
    end

    test "renders a type change to an enum type without values with a direct cast" do
      op = %{
        op: :alter_column,
        table: "task",
        column: "status",
        before: %{type: "int4", collation: nil, null: true},
        after: %{type: "b", collation: nil, null: true}
      }

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" ) <>
                 ~s(ALTER COLUMN "status" TYPE "hologram_data"."b" USING "status"::"hologram_data"."b")
             ]
    end

    test "combines type and nullability actions in one statement" do
      op = %{
        op: :alter_column,
        table: "task",
        column: "count",
        before: %{type: "int8", collation: nil, null: false},
        after: %{type: "float8", collation: nil, null: true}
      }

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" ) <>
                 ~s(ALTER COLUMN "count" TYPE float8 USING "count"::float8, ) <>
                 ~s(ALTER COLUMN "count" DROP NOT NULL)
             ]
    end
  end

  describe "statements/1 for create_enum_type" do
    test "renders the type with its values in order" do
      op = %{op: :create_enum_type, enum_type: "task_status_$enum", values: ["todo", "done"]}

      assert statements(op) == [
               ~s{CREATE TYPE "hologram_data"."task_status_$enum" AS ENUM ('todo', 'done')}
             ]
    end

    test "escapes single quotes in values" do
      op = %{op: :create_enum_type, enum_type: "task_status_$enum", values: ["won't do"]}

      assert statements(op) == [
               ~s{CREATE TYPE "hologram_data"."task_status_$enum" AS ENUM ('won''t do')}
             ]
    end
  end

  describe "statements/1 for create_index" do
    test "renders a named index over its columns" do
      op = %{
        op: :create_index,
        table: "task",
        index: "task_project_id_$idx",
        columns: ["project_id"],
        nulls_distinct: true,
        unique: false
      }

      assert statements(op) == [
               ~s{CREATE INDEX "task_project_id_$idx" ON "hologram_data"."task" ("project_id")}
             ]
    end

    test "renders a concurrent build when the op asks for one" do
      op = %{
        op: :create_index,
        table: "task",
        index: "task_project_id_$idx",
        columns: ["project_id"],
        nulls_distinct: true,
        unique: false,
        concurrently: true
      }

      assert statements(op) == [
               ~s{CREATE INDEX CONCURRENTLY "task_project_id_$idx" } <>
                 ~s{ON "hologram_data"."task" ("project_id")}
             ]
    end

    test "renders multi-column indexes in column order" do
      op = %{
        op: :create_index,
        table: "task_tags_$join",
        index: "task_tags_$join_target_id_source_id_$idx",
        columns: ["target_id", "source_id"],
        nulls_distinct: true,
        unique: false
      }

      assert statements(op) == [
               ~s(CREATE INDEX "task_tags_$join_target_id_source_id_$idx" ) <>
                 ~s{ON "hologram_data"."task_tags_$join" ("target_id", "source_id")}
             ]
    end

    test "renders NULLS FIRST after each column the op lists as nulls-first" do
      op = %{
        op: :create_index,
        table: "task",
        index: "task_project_id_score_rank_$idx",
        columns: ["project_id", "score", "rank"],
        nulls_distinct: true,
        nulls_first: ["score", "rank"],
        unique: false
      }

      assert statements(op) == [
               ~s(CREATE INDEX "task_project_id_score_rank_$idx" ) <>
                 ~s{ON "hologram_data"."task" ("project_id", "score" NULLS FIRST, "rank" NULLS FIRST)}
             ]
    end

    test "renders unique indexes comparing nulls as values" do
      op = %{
        op: :create_index,
        table: "hologram_role_grant",
        index: "hologram_role_grant_user_id_entity_type_entity_id_role_$uidx",
        columns: ["user_id", "entity_type", "entity_id", "role"],
        nulls_distinct: false,
        unique: true
      }

      assert statements(op) == [
               ~s(CREATE UNIQUE INDEX "hologram_role_grant_user_id_entity_type_entity_id_role_$uidx" ) <>
                 ~s{ON "hologram_data"."hologram_role_grant" } <>
                 ~s{("user_id", "entity_type", "entity_id", "role") NULLS NOT DISTINCT}
             ]
    end

    test "renders a unique index that leaves out rows with nil in one column" do
      op = %{
        op: :create_index,
        table: "employee",
        index: "employee_workspace_id_employeeNumber_$uidx",
        columns: ["workspace_id", "employeeNumber"],
        not_null: ["employeeNumber"],
        nulls_distinct: false,
        unique: true
      }

      assert statements(op) == [
               ~s(CREATE UNIQUE INDEX "employee_workspace_id_employeeNumber_$uidx" ) <>
                 ~s{ON "hologram_data"."employee" ("workspace_id", "employeeNumber") } <>
                 ~s{NULLS NOT DISTINCT WHERE "employeeNumber" IS NOT NULL}
             ]
    end

    test "renders a unique index that leaves out rows with nil in any of two columns" do
      op = %{
        op: :create_index,
        table: "item",
        index: "item_workspace_id_team_id_number_$uidx",
        columns: ["workspace_id", "team_id", "number"],
        not_null: ["team_id", "number"],
        nulls_distinct: false,
        unique: true,
        concurrently: true
      }

      assert statements(op) == [
               ~s(CREATE UNIQUE INDEX CONCURRENTLY "item_workspace_id_team_id_number_$uidx" ) <>
                 ~s{ON "hologram_data"."item" ("workspace_id", "team_id", "number") } <>
                 ~s{NULLS NOT DISTINCT WHERE "team_id" IS NOT NULL AND "number" IS NOT NULL}
             ]
    end
  end

  describe "statements/1 for create_table" do
    test "renders columns in canonical order with the named primary key constraint" do
      op = %{
        op: :create_table,
        table: "task",
        columns: %{
          "id" => %{type: "uuid", collation: nil, null: false},
          "name" => %{type: "text", collation: "C", null: false},
          "done" => %{type: "boolean", collation: nil, null: true},
          "created_at" => %{type: "timestamptz", collation: nil, null: false},
          "server_created_at" => %{type: "timestamptz", collation: nil, null: false},
          "server_created_seq" => %{type: "int8", collation: nil, null: false},
          "server_updated_at" => %{type: "timestamptz", collation: nil, null: false},
          "server_updated_seq" => %{type: "int8", collation: nil, null: false},
          "updated_at" => %{type: "timestamptz", collation: nil, null: false}
        },
        primary_key: %{columns: ["id"], constraint: "task_$pk"}
      }

      expected_statement =
        normalize_newlines("""
        CREATE TABLE "hologram_data"."task" (
          "id" uuid NOT NULL,
          "done" boolean,
          "name" text COLLATE "C" NOT NULL,
          "created_at" timestamptz NOT NULL,
          "server_created_at" timestamptz NOT NULL,
          "server_created_seq" int8 NOT NULL,
          "server_updated_at" timestamptz NOT NULL,
          "server_updated_seq" int8 NOT NULL,
          "updated_at" timestamptz NOT NULL,
          CONSTRAINT "task_$pk" PRIMARY KEY ("id")
        )\
        """)

      assert statements(op) == [expected_statement]
    end

    test "schema-qualifies derived enum column types" do
      op = %{
        op: :create_table,
        table: "task",
        columns: %{
          "id" => %{type: "uuid", collation: nil, null: false},
          "status" => %{type: "task_status_$enum", collation: nil, null: false}
        },
        primary_key: %{columns: ["id"], constraint: "task_$pk"}
      }

      expected_statement =
        normalize_newlines("""
        CREATE TABLE "hologram_data"."task" (
          "id" uuid NOT NULL,
          "status" "hologram_data"."task_status_$enum" NOT NULL,
          CONSTRAINT "task_$pk" PRIMARY KEY ("id")
        )\
        """)

      assert statements(op) == [expected_statement]
    end

    test "renders composite primary keys" do
      op = %{
        op: :create_table,
        table: "task_tags_$join",
        columns: %{
          "source_id" => %{type: "uuid", collation: nil, null: false},
          "target_id" => %{type: "uuid", collation: nil, null: false}
        },
        primary_key: %{columns: ["source_id", "target_id"], constraint: "task_tags_$join_$pk"}
      }

      expected_statement =
        normalize_newlines("""
        CREATE TABLE "hologram_data"."task_tags_$join" (
          "source_id" uuid NOT NULL,
          "target_id" uuid NOT NULL,
          CONSTRAINT "task_tags_$join_$pk" PRIMARY KEY ("source_id", "target_id")
        )\
        """)

      assert statements(op) == [expected_statement]
    end
  end

  describe "statements/1 for delete_grants" do
    test "renders the delete of the rows holding every label of one of the maps" do
      op = %{
        op: :delete_grants,
        table: "hologram_role_grant",
        grants: [
          %{"entity_type" => "MyApp.Task", "role" => "it's"},
          %{"entity_type" => nil, "role" => "MyApp.Admin"}
        ]
      }

      assert statements(op) == [
               ~s{DELETE FROM "hologram_data"."hologram_role_grant" } <>
                 ~s{WHERE ("entity_type"::text = 'MyApp.Task' AND "role"::text = 'it''s') } <>
                 ~s{OR ("entity_type" IS NULL AND "role"::text = 'MyApp.Admin')}
             ]
    end
  end

  describe "statements/1 for delete_role_grants" do
    test "renders the schema-qualified delete" do
      op = %{op: :delete_role_grants, table: "hologram_role_grant"}

      assert statements(op) == [~s(DELETE FROM "hologram_data"."hologram_role_grant")]
    end
  end

  describe "statements/1 for drop_column" do
    test "renders the column drop" do
      op = %{op: :drop_column, table: "task", column: "name"}

      assert statements(op) == [~s(ALTER TABLE "hologram_data"."task" DROP COLUMN "name")]
    end

    test "removes the column's revision key first when the op carries revisions" do
      op = %{op: :drop_column, table: "task", column: "name", revisions: true}

      assert statements(op) == [
               ~s|UPDATE "hologram_data"."task" SET "$revisions" = "$revisions" - 'name' | <>
                 ~s|WHERE "$revisions" ? 'name'|,
               ~s(ALTER TABLE "hologram_data"."task" DROP COLUMN "name")
             ]
    end
  end

  describe "statements/1 for drop_enum_type" do
    test "renders the schema-qualified type drop" do
      op = %{op: :drop_enum_type, enum_type: "task_status_$enum"}

      assert statements(op) == [~s(DROP TYPE "hologram_data"."task_status_$enum")]
    end
  end

  describe "statements/1 for drop_foreign_key" do
    test "renders the constraint drop" do
      op = %{op: :drop_foreign_key, table: "task", constraint: "task_project_id_$fk"}

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" DROP CONSTRAINT "task_project_id_$fk")
             ]
    end
  end

  describe "statements/1 for drop_index" do
    test "renders the schema-qualified index drop" do
      op = %{op: :drop_index, index: "task_project_id_$idx"}

      assert statements(op) == [~s(DROP INDEX "hologram_data"."task_project_id_$idx")]
    end

    test "renders a concurrent drop" do
      op = %{op: :drop_index, index: "task_project_id_$idx", concurrently: true}

      assert statements(op) == [
               ~s(DROP INDEX CONCURRENTLY "hologram_data"."task_project_id_$idx")
             ]
    end

    test "renders a drop that skips a missing index" do
      op = %{op: :drop_index, index: "task_project_id_$idx", if_exists: true}

      assert statements(op) == [
               ~s(DROP INDEX IF EXISTS "hologram_data"."task_project_id_$idx")
             ]
    end

    test "renders a concurrent drop that skips a missing index" do
      op = %{
        op: :drop_index,
        index: "task_project_id_$idx",
        concurrently: true,
        if_exists: true
      }

      assert statements(op) == [
               ~s(DROP INDEX CONCURRENTLY IF EXISTS "hologram_data"."task_project_id_$idx")
             ]
    end
  end

  describe "statements/1 for drop_table" do
    test "renders a schema-qualified drop" do
      op = %{op: :drop_table, table: "task"}

      assert statements(op) == [~s(DROP TABLE "hologram_data"."task")]
    end
  end

  describe "statements/1 for rebuild_enum_type" do
    test "renders the rename-create-cast-drop sequence" do
      op = %{
        op: :rebuild_enum_type,
        enum_type: "task_status_$enum",
        values: ["todo", "done"],
        columns: [{"task", "status"}]
      }

      assert statements(op) == [
               ~s(ALTER TYPE "hologram_data"."task_status_$enum" ) <>
                 ~s(RENAME TO "task_status_$enum_$old"),
               ~s{CREATE TYPE "hologram_data"."task_status_$enum" AS ENUM ('todo', 'done')},
               ~s(ALTER TABLE "hologram_data"."task" ) <>
                 ~s(ALTER COLUMN "status" TYPE "hologram_data"."task_status_$enum" ) <>
                 ~s(USING "status"::text::"hologram_data"."task_status_$enum"),
               ~s(DROP TYPE "hologram_data"."task_status_$enum_$old")
             ]
    end

    test "renders one cast statement per column using the type" do
      op = %{
        op: :rebuild_enum_type,
        enum_type: "task_status_$enum",
        values: ["done"],
        columns: [{"project", "state"}, {"task", "status"}]
      }

      cast_statements =
        op
        |> statements()
        |> Enum.filter(&String.contains?(&1, "ALTER COLUMN"))

      assert length(cast_statements) == 2
      assert Enum.at(cast_statements, 0) =~ ~s(ALTER TABLE "hologram_data"."project")
      assert Enum.at(cast_statements, 1) =~ ~s(ALTER TABLE "hologram_data"."task")
    end

    test "renders an unscoped remap entry as a CASE expression in the cast" do
      op = %{
        op: :rebuild_enum_type,
        enum_type: "task_status_$enum",
        values: ["todo", "done"],
        columns: [{"task", "status"}],
        remap: [%{from: "wip", to: "todo", scope: nil}]
      }

      cast_statement =
        op
        |> statements()
        |> Enum.at(2)

      assert cast_statement ==
               ~s(ALTER TABLE "hologram_data"."task" ) <>
                 ~s(ALTER COLUMN "status" TYPE "hologram_data"."task_status_$enum" ) <>
                 ~s{USING (CASE WHEN "status"::text = 'wip' THEN 'todo' } <>
                 ~s{ELSE "status"::text END)::"hologram_data"."task_status_$enum"}
    end

    test "renders a scoped remap entry with its second column in the condition" do
      op = %{
        op: :rebuild_enum_type,
        enum_type: "hologram_role_grant_role_$enum",
        values: ["editor", "reviewer"],
        columns: [{"hologram_role_grant", "role"}],
        remap: [%{from: "editor", to: "reviewer", scope: {"entity_type", "MyApp.Task"}}]
      }

      cast_statement =
        op
        |> statements()
        |> Enum.at(2)

      assert cast_statement =~
               ~s{USING (CASE WHEN "role"::text = 'editor' } <>
                 ~s{AND "entity_type"::text = 'MyApp.Task' THEN 'reviewer' } <>
                 ~s{ELSE "role"::text END)}
    end

    test "renders a scoped remap entry before an unscoped one for the same value" do
      op = %{
        op: :rebuild_enum_type,
        enum_type: "hologram_role_grant_role_$enum",
        values: ["editor", "reviewer", "viewer"],
        columns: [{"hologram_role_grant", "role"}],
        remap: [
          %{from: "editor", to: "viewer", scope: nil},
          %{from: "editor", to: "reviewer", scope: {"entity_type", "MyApp.Task"}}
        ]
      }

      cast_statement =
        op
        |> statements()
        |> Enum.at(2)

      # First match wins in a searched CASE, so an unscoped branch rendered first would
      # swallow every row the scoped one singles out.
      {scoped_at, _length} = :binary.match(cast_statement, "'MyApp.Task'")
      {unscoped_at, _length} = :binary.match(cast_statement, "THEN 'viewer'")

      assert scoped_at < unscoped_at
    end

    test "shortens the temporary type name over the PostgreSQL identifier limit, keeping its suffix" do
      op = %{
        op: :rebuild_enum_type,
        enum_type: "task_extraordinarily_long_attribute_name_for_the_status_$enum",
        values: ["done"],
        columns: []
      }

      fitted_old_type = "task_extraordinarily_long_attribute_name_for_the_e6814778_$old"
      [rename_statement, _create_statement, drop_statement] = statements(op)

      assert rename_statement =~ ~s(RENAME TO "#{fitted_old_type}")
      assert drop_statement == ~s(DROP TYPE "hologram_data"."#{fitted_old_type}")
    end
  end

  describe "statements/1 for rename_constraint" do
    test "renders the constraint rename" do
      op = %{op: :rename_constraint, table: "task", from: "task_pkey", to: "task_$pk"}

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" ) <>
                 ~s(RENAME CONSTRAINT "task_pkey" TO "task_$pk")
             ]
    end
  end

  describe "statements/1 for widen_to_many" do
    test "renders the move of the reference values into the join table" do
      op = %{
        op: :widen_to_many,
        table: "task",
        join_table: "task_tags_$join",
        column: "tag_id"
      }

      assert statements(op) == [
               ~s{INSERT INTO "hologram_data"."task_tags_$join" ("source_id", "target_id") } <>
                 ~s{SELECT "id", "tag_id" FROM "hologram_data"."task" } <>
                 ~s{WHERE "tag_id" IS NOT NULL}
             ]
    end
  end

  describe "statements/1 for rename_column" do
    test "renders the column rename" do
      op = %{op: :rename_column, table: "task", from: "name", to: "title"}

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" RENAME COLUMN "name" TO "title")
             ]
    end

    test "moves the column's revision key after when the op carries revisions" do
      op = %{op: :rename_column, table: "task", from: "name", to: "title", revisions: true}

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."task" RENAME COLUMN "name" TO "title"),
               ~s|UPDATE "hologram_data"."task" SET "$revisions" = ("$revisions" - 'name') | <>
                 ~s/|| jsonb_build_object('title', "$revisions" -> 'name') / <>
                 ~s|WHERE "$revisions" ? 'name'|
             ]
    end
  end

  describe "statements/1 for rename_enum_type" do
    test "renders the type rename" do
      op = %{op: :rename_enum_type, from: "draft_status_$enum", to: "sketch_status_$enum"}

      assert statements(op) == [
               ~s(ALTER TYPE "hologram_data"."draft_status_$enum" ) <>
                 ~s(RENAME TO "sketch_status_$enum")
             ]
    end
  end

  describe "statements/1 for rename_enum_value" do
    test "renders the value rename" do
      op = %{
        op: :rename_enum_value,
        enum_type: "task_status_$enum",
        from: "done",
        to: "completed"
      }

      assert statements(op) == [
               ~s(ALTER TYPE "hologram_data"."task_status_$enum" ) <>
                 "RENAME VALUE 'done' TO 'completed'"
             ]
    end
  end

  describe "statements/1 for rename_index" do
    test "renders the index rename" do
      op = %{op: :rename_index, from: "draft_author_id_$idx", to: "sketch_author_id_$idx"}

      assert statements(op) == [
               ~s(ALTER INDEX "hologram_data"."draft_author_id_$idx" ) <>
                 ~s(RENAME TO "sketch_author_id_$idx")
             ]
    end

    test "renders a rename that skips a missing index" do
      op = %{
        op: :rename_index,
        from: "draft_author_id_$idx",
        to: "sketch_author_id_$idx",
        if_exists: true
      }

      assert statements(op) == [
               ~s(ALTER INDEX IF EXISTS "hologram_data"."draft_author_id_$idx" ) <>
                 ~s(RENAME TO "sketch_author_id_$idx")
             ]
    end
  end

  describe "statements/1 for retire_index" do
    test "renders the rename to the retired name" do
      op = %{
        op: :retire_index,
        table: "task",
        index: "task_kind_slug_$uidx",
        retired: "task_kind_slug_$old_uidx"
      }

      assert statements(op) == [
               ~s(ALTER INDEX "hologram_data"."task_kind_slug_$uidx" ) <>
                 ~s(RENAME TO "task_kind_slug_$old_uidx")
             ]
    end
  end

  describe "statements/1 for rename_table" do
    test "renders the table rename" do
      op = %{op: :rename_table, from: "draft", to: "sketch"}

      assert statements(op) == [
               ~s(ALTER TABLE "hologram_data"."draft" RENAME TO "sketch")
             ]
    end
  end
end
