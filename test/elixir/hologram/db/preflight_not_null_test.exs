defmodule Hologram.DB.PreflightNotNullTest do
  # The duplicate checks against real unique indexes whose WHERE asks some of their columns for a
  # value: a row holding NULL in one of those columns holds no key, so it repeats nothing, while
  # NULL in another column of the key counts as a value.
  #
  # async: false - the sandbox isolates data, not locks: DDL on shared relations
  # takes AccessExclusiveLock, which deadlocks with row locks that concurrent
  # sandboxed tests hold until rollback.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.DB.Preflight

  alias Hologram.DB.Connection

  @index "shaped_a_b_$uidx"

  defp alter_a_to_int8_op do
    %{
      op: :alter_column,
      table: "shaped",
      column: "a",
      before: %{type: "text", collation: nil, null: true},
      after: %{type: "int8", collation: nil, null: true}
    }
  end

  # A create backfill making shaped rows that give only the given columns, from the given query.
  defp create_rows_op(given) do
    %{
      op: :create_rows,
      table: "source",
      column: "link",
      entry: %{table: "shaped", columns: [%{name: "a", source: nil}, %{name: "b", source: nil}]},
      columns: Enum.map(given, &%{column: &1})
    }
  end

  # With nil, the table alone: the index the check asks about isn't built yet.
  defp create_shaped_table!(nil) do
    {:ok, _result} =
      Connection.query(~s{CREATE TABLE "hologram_data"."shaped" ("a" text, "b" int8)})
  end

  defp create_shaped_table!(not_null) do
    create_shaped_table!(nil)

    where = Enum.map_join(not_null, " AND ", &~s("#{&1}" IS NOT NULL))

    {:ok, _result} =
      Connection.query(
        ~s{CREATE UNIQUE INDEX "#{@index}" ON "hologram_data"."shaped" ("a", "b") } <>
          ~s{NULLS NOT DISTINCT WHERE #{where}}
      )
  end

  defp fill_b_op do
    %{op: :alter_column, table: "shaped", column: "b", fill: 7}
  end

  defp insert_rows!(rows) do
    Enum.each(rows, fn [a, b] ->
      {:ok, _result} =
        Connection.query(~s{INSERT INTO "hologram_data"."shaped" ("a", "b") VALUES ($1, $2)}, [
          a,
          b
        ])
    end)
  end

  # Marks the index invalid and stops writes going through it, so rows repeating its key can be
  # written - a superuser's catalog write, which the test user is.
  defp set_index_invalid! do
    {:ok, _result} =
      Connection.query("""
      UPDATE pg_catalog.pg_index SET "indisvalid" = false, "indisready" = false
      WHERE "indexrelid" = '"hologram_data"."#{@index}"'::regclass
      """)
  end

  defp unique_index_op(not_null) do
    %{
      op: :create_index,
      table: "shaped",
      index: @index,
      columns: ["a", "b"],
      not_null: not_null,
      nulls_distinct: false,
      unique: true
    }
  end

  describe "check_unique_index!/1" do
    test "passes rows that repeat a key only outside the condition" do
      create_shaped_table!(nil)
      insert_rows!([["x", nil], ["x", nil]])

      assert check_unique_index!(unique_index_op(["b"])) == :ok
    end

    test "refuses rows that repeat a key inside the condition, nil in another column included" do
      create_shaped_table!(nil)
      insert_rows!([[nil, 5], [nil, 5]])

      expected_msg = ~s{found 1 duplicate key in "shaped"}

      assert_error RuntimeError, ~r/#{Regex.escape(expected_msg)}/, fn ->
        check_unique_index!(unique_index_op(["b"]))
      end
    end
  end

  describe "check_cast!/1" do
    test "passes values that convert to one only in rows outside the condition" do
      create_shaped_table!(["b"])
      insert_rows!([["1", nil], ["01", nil]])

      assert check_cast!(alter_a_to_int8_op()) == :ok
    end

    test "refuses values that convert to one in rows inside the condition" do
      create_shaped_table!(["b"])
      insert_rows!([["1", 5], ["01", 5]])

      expected_msg = ~s{cannot change column "a" on table "shaped" from text to int8}

      assert_error RuntimeError, ~r/#{Regex.escape(expected_msg)}/, fn ->
        check_cast!(alter_a_to_int8_op())
      end
    end
  end

  describe "check_fill!/1" do
    test "passes a fill that repeats a key only in rows outside the condition" do
      create_shaped_table!(["a"])
      insert_rows!([[nil, nil], [nil, 7]])

      assert check_fill!(fill_b_op()) == :ok
    end

    test "refuses a fill that repeats a key in rows inside the condition" do
      create_shaped_table!(["a"])
      insert_rows!([["x", nil], ["x", 7]])

      expected_msg = ~s{cannot make column "b" on table "shaped" required}

      assert_error RuntimeError, ~r/#{Regex.escape(expected_msg)}/, fn ->
        check_fill!(fill_b_op())
      end
    end

    test "counts the filled column as holding a value when the condition asks it for one" do
      create_shaped_table!(["b"])
      insert_rows!([["x", nil], ["x", 7]])

      expected_msg = ~s{cannot make column "b" on table "shaped" required}

      assert_error RuntimeError, ~r/#{Regex.escape(expected_msg)}/, fn ->
        check_fill!(fill_b_op())
      end
    end
  end

  describe "check_created_keys!/2" do
    test "passes new rows that leave out a column the condition asks for a value" do
      create_shaped_table!(["b"])
      insert_rows!([["x", nil]])

      rows = {~s{SELECT 'x'::text AS "a"}, []}

      assert check_created_keys!(create_rows_op(["a"]), rows) == :ok
    end

    test "refuses new rows that repeat a key inside the condition through nil" do
      create_shaped_table!(["a"])
      insert_rows!([["x", nil]])

      rows = {~s{SELECT 'x'::text AS "a"}, []}

      expected_msg = ~s{the backfill of column "link" on table "source" creates rows in "shaped"}

      assert_error RuntimeError, ~r/#{Regex.escape(expected_msg)}/, fn ->
        check_created_keys!(create_rows_op(["a"]), rows)
      end
    end
  end

  describe "check_invalid_unique_indexes!/3" do
    # Marking an index invalid writes to pg_catalog.pg_index, which only a superuser can.
    @describetag :requires_superuser

    test "passes an invalid index whose rows repeat a key only outside the condition" do
      create_shaped_table!(["b"])
      set_index_invalid!()
      insert_rows!([["x", nil], ["x", nil]])

      assert check_invalid_unique_indexes!("shaped", {:rewrite, ["a"]}, fn _name, _covers? ->
               false
             end) == []
    end

    test "refuses an invalid index whose rows repeat a key inside the condition" do
      create_shaped_table!(["b"])
      set_index_invalid!()
      insert_rows!([[nil, 5], [nil, 5]])

      expected_msg = ~s{"shaped"}

      assert_error RuntimeError, ~r/#{Regex.escape(expected_msg)}/, fn ->
        check_invalid_unique_indexes!("shaped", {:rewrite, ["a"]}, fn _name, _covers? ->
          false
        end)
      end
    end
  end
end
