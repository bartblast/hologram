defmodule Hologram.DB.EnumMoveTest do
  # A column moving from one enum type to another, applied to real rows the way the migrator
  # applies a diff: each op checked right before it applies, then its statements, all in one
  # transaction. PostgreSQL has no cast between two enum types, so only a database shows the
  # move converts.
  #
  # async: false - every module of the scratch tier opens raw sessions beside its scratch
  # connection.
  use Hologram.Test.ScratchDatabaseCase, async: false

  alias Hologram.DB.Connection
  alias Hologram.DB.DDL
  alias Hologram.DB.Preflight
  alias Hologram.DB.Schema

  @empty %{tables: %{}, enum_types: %{}}

  @unique_index %{columns: ["status"], nulls_distinct: true, unique: true}

  # The given columns, keyed by name to their types, are nullable beside the id.
  defp term(column_types, enum_types, indexes \\ %{}) do
    columns =
      Map.new(column_types, fn {column, type} ->
        {column, %{type: type, collation: nil, null: true}}
      end)

    %{
      tables: %{
        "task" => %{
          columns: Map.put(columns, "id", %{type: "uuid", collation: nil, null: false}),
          primary_key: %{columns: ["id"], constraint: "task_$pk"},
          foreign_keys: %{},
          indexes: indexes
        }
      },
      enum_types: enum_types
    }
  end

  defp apply_diff!(actual, target) do
    Connection.transaction(fn ->
      actual
      |> Schema.diff(target, renames: false)
      |> Enum.each(&apply_op!/1)
    end)
  end

  defp apply_op!(op) do
    Preflight.check!(op)

    if op.op == :alter_column, do: Preflight.check_cast!(op)

    op
    |> DDL.statements()
    |> Enum.each(&({:ok, _result} = Connection.query(&1)))
  end

  # Each row is a map of column name to value, or a status value alone.
  defp insert_rows!(rows) do
    Enum.each(rows, fn row ->
      row = if is_map(row), do: row, else: %{"status" => row}
      {columns, values} = Enum.unzip(row)
      column_list = Enum.map_join(columns, ", ", &~s{"#{&1}"})
      params = Enum.map_join(1..length(values), ", ", &"$#{&1}")

      {:ok, _result} =
        Connection.query(
          ~s{INSERT INTO "hologram_data"."task" ("id", #{column_list}) } <>
            ~s{VALUES (gen_random_uuid(), #{params})},
          values
        )
    end)
  end

  defp setup_actual!(actual, rows) do
    {:ok, _result} = Connection.query(~s{CREATE SCHEMA "hologram_data"})
    apply_diff!(@empty, actual)
    insert_rows!(rows)
  end

  defp column_values(column) do
    {:ok, %{rows: rows}} =
      Connection.query(
        ~s{SELECT "#{column}"::text, pg_typeof("#{column}")::text FROM "hologram_data"."task" } <>
          ~s{ORDER BY "#{column}"}
      )

    rows
  end

  defp statuses, do: column_values("status")

  test "moves a column to a new enum type, keeping its values", %{scratch: scratch} do
    route(scratch, fn ->
      actual = term(%{"status" => "a"}, %{"a" => ["todo", "done"]})
      target = term(%{"status" => "b"}, %{"b" => ["todo", "doing", "done"]})

      setup_actual!(actual, ["todo", "done"])
      apply_diff!(actual, target)

      assert statuses() == [["done", "hologram_data.b"], ["todo", "hologram_data.b"]]
    end)
  end

  test "moves a column under a unique index", %{scratch: scratch} do
    route(scratch, fn ->
      indexes = %{"task_status_$uidx" => @unique_index}
      actual = term(%{"status" => "a"}, %{"a" => ["todo", "done"]}, indexes)
      target = term(%{"status" => "b"}, %{"b" => ["todo", "done"]}, indexes)

      setup_actual!(actual, ["todo", "done"])
      apply_diff!(actual, target)

      assert statuses() == [["done", "hologram_data.b"], ["todo", "hologram_data.b"]]
    end)
  end

  test "refuses a move whose rows already repeat the key of an invalid unique index", %{
    scratch: scratch
  } do
    route(scratch, fn ->
      indexes = %{"task_status_$uidx" => @unique_index}
      actual = term(%{"status" => "a"}, %{"a" => ["todo", "done"]}, indexes)
      target = term(%{"status" => "b"}, %{"b" => ["todo", "done"]}, indexes)

      setup_actual!(actual, [])

      # A superuser's catalog write, which the test user is: the index no longer takes writes,
      # as a concurrent build that failed leaves it, so rows repeating its key can be written.
      {:ok, _result} =
        Connection.query("""
        UPDATE pg_catalog.pg_index SET "indisvalid" = false, "indisready" = false
        WHERE "indexrelid" = '"hologram_data"."task_status_$uidx"'::regclass
        """)

      insert_rows!(["todo", "todo"])

      assert_raise RuntimeError,
                   ~s(cannot change column "status" on table "task" from a to b - ) <>
                     ~s{1 key over ("status") would repeat once converted - } <>
                     "fix the data, or drop the unique declaration before changing the type",
                   fn -> apply_diff!(actual, target) end
    end)
  end

  test "refuses a move whose rows hold a value the new type lacks", %{scratch: scratch} do
    route(scratch, fn ->
      actual = term(%{"status" => "a"}, %{"a" => ["todo", "done"]})
      target = term(%{"status" => "b"}, %{"b" => ["todo"]})

      setup_actual!(actual, ["todo", "done"])

      assert_raise RuntimeError,
                   ~s(found 1 row in "task"."status" holding removed enum value 'done' - ) <>
                     "update the rows or re-add the value",
                   fn -> apply_diff!(actual, target) end
    end)
  end

  test "moves a column off an enum type whose name a new column takes", %{scratch: scratch} do
    route(scratch, fn ->
      actual = term(%{"status" => "a"}, %{"a" => ["todo", "done"]})

      target =
        term(%{"status" => "b", "phase" => "a"}, %{"a" => ["x"], "b" => ["todo", "done"]})

      setup_actual!(actual, ["todo"])
      apply_diff!(actual, target)

      assert statuses() == [["todo", "hologram_data.b"]]

      {:ok, _result} = Connection.query(~s{UPDATE "hologram_data"."task" SET "phase" = 'x'})

      assert column_values("phase") == [["x", "hologram_data.a"]]
    end)
  end

  test "swaps the enum types of two columns", %{scratch: scratch} do
    route(scratch, fn ->
      enum_types = %{"a" => ["todo"], "b" => ["x"]}
      actual = term(%{"status" => "a", "phase" => "b"}, enum_types)
      target = term(%{"status" => "b", "phase" => "a"}, %{"a" => ["x"], "b" => ["todo"]})

      setup_actual!(actual, [%{"status" => "todo", "phase" => "x"}])
      apply_diff!(actual, target)

      assert statuses() == [["todo", "hologram_data.b"]]
      assert column_values("phase") == [["x", "hologram_data.a"]]
    end)
  end

  test "moves columns along a chain of enum types", %{scratch: scratch} do
    route(scratch, fn ->
      actual = term(%{"status" => "x", "phase" => "y"}, %{"x" => ["todo"], "y" => ["early"]})

      target =
        term(
          %{"status" => "y", "phase" => "z", "stage" => "x"},
          %{"x" => ["new"], "y" => ["todo"], "z" => ["early"]}
        )

      setup_actual!(actual, [%{"status" => "todo", "phase" => "early"}])
      apply_diff!(actual, target)

      assert statuses() == [["todo", "hologram_data.y"]]
      assert column_values("phase") == [["early", "hologram_data.z"]]
    end)
  end

  test "moves a column onto an enum type that gains the value it holds", %{scratch: scratch} do
    route(scratch, fn ->
      actual = term(%{"status" => "a", "phase" => "b"}, %{"a" => ["todo"], "b" => ["x"]})
      target = term(%{"status" => "b", "phase" => "c"}, %{"b" => ["x", "todo"], "c" => ["x"]})

      setup_actual!(actual, [%{"status" => "todo", "phase" => "x"}])
      apply_diff!(actual, target)

      assert statuses() == [["todo", "hologram_data.b"]]
      assert column_values("phase") == [["x", "hologram_data.c"]]
    end)
  end
end
