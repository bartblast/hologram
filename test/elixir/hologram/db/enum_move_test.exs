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

  defp term(status_type, enum_types, indexes \\ %{}) do
    %{
      tables: %{
        "task" => %{
          columns: %{
            "id" => %{type: "uuid", collation: nil, null: false},
            "status" => %{type: status_type, collation: nil, null: true}
          },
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

  defp insert_statuses!(statuses) do
    Enum.each(statuses, fn status ->
      {:ok, _result} =
        Connection.query(
          ~s{INSERT INTO "hologram_data"."task" ("id", "status") VALUES (gen_random_uuid(), $1)},
          [status]
        )
    end)
  end

  defp setup_actual!(actual, statuses) do
    {:ok, _result} = Connection.query(~s{CREATE SCHEMA "hologram_data"})
    apply_diff!(@empty, actual)
    insert_statuses!(statuses)
  end

  defp statuses do
    {:ok, %{rows: rows}} =
      Connection.query(
        ~s{SELECT "status"::text, pg_typeof("status")::text FROM "hologram_data"."task" } <>
          ~s{ORDER BY "status"}
      )

    rows
  end

  test "moves a column to a new enum type, keeping its values", %{scratch: scratch} do
    route(scratch, fn ->
      actual = term("a", %{"a" => ["todo", "done"]})
      target = term("b", %{"b" => ["todo", "doing", "done"]})

      setup_actual!(actual, ["todo", "done"])
      apply_diff!(actual, target)

      assert statuses() == [["done", "hologram_data.b"], ["todo", "hologram_data.b"]]
    end)
  end

  test "moves a column under a unique index", %{scratch: scratch} do
    route(scratch, fn ->
      indexes = %{"task_status_$uidx" => @unique_index}
      actual = term("a", %{"a" => ["todo", "done"]}, indexes)
      target = term("b", %{"b" => ["todo", "done"]}, indexes)

      setup_actual!(actual, ["todo", "done"])
      apply_diff!(actual, target)

      assert statuses() == [["done", "hologram_data.b"], ["todo", "hologram_data.b"]]
    end)
  end

  test "refuses a move whose rows hold a value the new type lacks", %{scratch: scratch} do
    route(scratch, fn ->
      actual = term("a", %{"a" => ["todo", "done"]})
      target = term("b", %{"b" => ["todo"]})

      setup_actual!(actual, ["todo", "done"])

      assert_raise RuntimeError,
                   ~s(found 1 row in "task"."status" holding removed enum value 'done' - ) <>
                     "update the rows or re-add the value",
                   fn -> apply_diff!(actual, target) end
    end)
  end
end
