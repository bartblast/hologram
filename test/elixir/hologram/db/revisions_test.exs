defmodule Hologram.DB.RevisionsTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.DB.EntityOperations, only: [create: 1]
  import Hologram.DB.Revisions

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module3

  @created_at ~U[2026-03-04 05:06:07.123457Z]

  @created_revision DateTime.to_unix(@created_at, :microsecond)

  defp column(entity_type, name) do
    entity_type
    |> Mapper.columns()
    |> Enum.find(&(&1.name == name))
  end

  # The revisions by column name, in order.
  defp effective_by_name(entity_type, stored) do
    entity_type
    |> Mapper.columns()
    |> effective(stored, @created_at)
    |> Enum.map(fn {column, revision} -> {column.name, revision} end)
  end

  # What the SQL gives for each of the given columns of the given row.
  defp read_stored(id, names) do
    selected = Enum.map_join(names, ", ", &stored_sql("'#{&1}'", ~s|"$t".|))

    {:ok, %Postgrex.Result{rows: [row]}} =
      Connection.query(
        ~s|SELECT #{selected} FROM "hologram_data"."#{Mapper.table_name(Module2)}" AS "$t" WHERE "id" = $1|,
        [Codec.encode(id, :id)]
      )

    row
  end

  describe "created_sql/1" do
    test "reads the row's own created_at without a qualifier" do
      assert created_sql() == ~s|(EXTRACT(EPOCH FROM "created_at") * 1000000)::int8|
    end

    test "puts the qualifier before created_at" do
      assert created_sql(~s|"$t".|) == ~s|(EXTRACT(EPOCH FROM "$t"."created_at") * 1000000)::int8|
    end
  end

  describe "effective/3" do
    test "gives every settable column created_at when nothing is listed" do
      assert effective_by_name(Module2, %{}) == [
               {"a", @created_revision},
               {"b", @created_revision},
               {"c", @created_revision}
             ]
    end

    test "takes the listed revisions and created_at for the rest" do
      listed = @created_revision + 5

      assert effective_by_name(Module3, %{"b_id" => listed}) == [
               {"b_id", listed},
               {"c_id", @created_revision}
             ]
    end

    test "takes a listed revision below created_at" do
      assert effective_by_name(Module3, %{"b_id" => 3, "c_id" => 2}) == [{"b_id", 3}, {"c_id", 2}]
    end

    test "ignores a stored key naming no column" do
      assert effective_by_name(Module3, %{"gone" => 1}) == [
               {"b_id", @created_revision},
               {"c_id", @created_revision}
             ]
    end

    test "leaves out system and derived columns, listed or not" do
      columns = Enum.map(["c", "c_$sort", "c_$search", "created_at"], &column(Module2, &1))

      assert [{%{name: "c"}, 7}] =
               effective(columns, %{"c" => 7, "c_$sort" => 8, "created_at" => 9}, @created_at)
    end
  end

  describe "settable?/1" do
    test "is true for an attribute" do
      assert settable?(column(Module2, "c"))
    end

    test "is true for a to-one reference" do
      assert settable?(column(Module3, "b_id"))
    end

    test "is false for a system column" do
      refute settable?(column(Module2, "created_at"))
    end

    test "is false for a sort key companion" do
      refute settable?(column(Module2, "c_$sort"))
    end

    test "is false for the revisions column" do
      refute settable?(column(Module2, "$revisions"))
    end
  end

  describe "stored_sql/2" do
    test "reads the row's own columns without a qualifier" do
      assert stored_sql("'c'") ==
               ~s|COALESCE(("$revisions"->>'c')::int8, | <>
                 ~s|(EXTRACT(EPOCH FROM "created_at") * 1000000)::int8)|
    end

    test "puts the qualifier before both columns" do
      assert stored_sql("$3::text", ~s|"$t".|) ==
               ~s|COALESCE(("$t"."$revisions"->>$3::text)::int8, | <>
                 ~s|(EXTRACT(EPOCH FROM "$t"."created_at") * 1000000)::int8)|
    end

    test "gives the listed revision, and created_at to the microsecond for the rest" do
      {:ok, entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      set_revisions(Module2, entity.id, %{"a" => 3})

      # Far enough out that a double, with its 53 bits, can't hold the microseconds.
      created_at = ~U[2500-03-04 05:06:07.123457Z]
      set_created_at(Module2, entity.id, created_at)

      created_revision = DateTime.to_unix(created_at, :microsecond)

      assert trunc(created_revision * 1.0) != created_revision
      assert read_stored(entity.id, ["a", "b", "c"]) == [3, created_revision, created_revision]
    end
  end
end
