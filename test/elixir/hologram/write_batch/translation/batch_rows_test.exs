defmodule Hologram.WriteBatch.Translation.BatchRowsTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.WriteBatch.Translation.BatchRows

  @untouched %{base: :rest, changes: [], gone: false}

  defp rows(entries) do
    entries
    |> Enum.with_index()
    |> new(fn {_entry, index} -> MapSet.new(["field_#{index}"]) end)
  end

  defp change(entry, index), do: {entry, index, MapSet.new(["field_#{index}"])}

  defp write(op, id, type \\ "A")

  defp write("cancel", id, type),
    do: %{"op" => "cancel", "entity_type" => type, "entity_id" => id}

  defp write(op, id, type),
    do: %{"op" => op, "entity_type" => type, "entity_id" => id, "stamp" => 5}

  test "new/2 skips what names no row" do
    assert rows([nil, %{}, write("create", 1), write("create", "1", nil)]) == %{}
  end

  describe "last/3" do
    test "returns the writes of a created row in order" do
      writes = [write("create", "1"), write("update", "2"), write("add_relationship", "1")]
      [create, _other, edge] = writes

      assert last(rows(writes), "A", "1") == %{
               base: :created,
               changes: [change(create, 0), change(edge, 2)],
               gone: false
             }
    end

    test "returns the writes of a row at rest up to its delete" do
      writes = [write("update", "1"), write("delete", "1")]

      assert last(rows(writes), "A", "1") == %{
               base: :rest,
               changes: [change(hd(writes), 0)],
               gone: true
             }
    end

    test "returns a row deleted as gone, and one made again as created" do
      delete = write("delete", "1")
      create = write("create", "1")

      assert last(rows([delete]), "A", "1") == %{@untouched | gone: true}

      assert last(rows([create, delete, create]), "A", "1") == %{
               base: :created,
               changes: [change(create, 2)],
               gone: false
             }
    end

    test "leaves a cancel out of the row's writes" do
      create = write("create", "1")
      cancel = write("cancel", "1")
      delete = write("delete", "1")

      assert last(rows([cancel]), "A", "1") == @untouched

      assert last(rows([create, cancel]), "A", "1") == %{
               base: :created,
               changes: [change(create, 0)],
               gone: false
             }

      assert last(rows([delete, cancel]), "A", "1") == %{@untouched | gone: true}
    end

    test "returns an untouched row for one the batch doesn't write" do
      assert last(rows([write("create", "1")]), "B", "1") == @untouched
      assert last(rows([write("create", "1")]), "A", "2") == @untouched
    end
  end

  test "of_write/4 returns the life the write belongs to" do
    writes = [write("create", "1"), write("delete", "1"), write("create", "1")]

    assert %{changes: [{_create, 0, _unreadable}], gone: true} =
             of_write(rows(writes), "A", "1", 0)

    assert %{changes: [{_create, 2, _unreadable}], gone: false} =
             of_write(rows(writes), "A", "1", 2)

    assert of_write(rows(writes), "A", "1", 5) == @untouched
  end

  test "without/2 leaves out the fields of each write, and the links of the relationships" do
    [create, update] =
      for op <- ["create", "update"] do
        op
        |> write("1")
        |> Map.put("new_data", %{"a" => 1, "b" => 2})
      end

    link =
      "add_relationship"
      |> write("1")
      |> Map.put("relationship", "c")

    writes = [create, update, link, link]
    rows = rows(writes)

    fields = %{
      0 => MapSet.new(["a", "d"]),
      1 => MapSet.new(["a", "d"]),
      2 => MapSet.new([{:links, "c"}])
    }

    left = [
      change(%{hd(writes) | "new_data" => %{"a" => nil, "b" => 2}}, 0),
      change(%{Enum.at(writes, 1) | "new_data" => %{"b" => 2}}, 1),
      change(link, 3)
    ]

    assert without(rows, fields) == %{
             {"A", "1"} => [%{base: :created, changes: left, gone: false}]
           }

    assert without(rows, %{}) == rows
  end

  test "without/2 leaves out the values an update sent back unchanged apart from those it sets" do
    update =
      "update"
      |> write("1")
      |> Map.merge(%{"new_data" => %{"a" => 1, "b" => 2}, unchanged: %{"a" => 3, "c" => 4}})

    for {field, left} <- [
          {{:unchanged, "a"}, %{update | unchanged: %{"c" => 4}}},
          {"a", %{update | "new_data" => %{"b" => 2}}}
        ] do
      assert without(rows([update]), %{0 => MapSet.new([field])}) == %{
               {"A", "1"} => [%{base: :rest, changes: [change(left, 0)], gone: false}]
             }
    end
  end

  test "of_type/2 returns the last lives of the type's rows" do
    writes = [write("update", "1"), write("update", "1", "B"), write("delete", "2")]

    lives =
      writes
      |> rows()
      |> of_type("A")

    assert [{"1", %{gone: false}}, {"2", %{gone: true}}] = Enum.sort(lives)
  end
end
