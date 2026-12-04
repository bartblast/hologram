defmodule Hologram.Sync.Lens.OldTerm.ToCurrentTest do
  use Hologram.Test.FixtureDatabaseCase, async: true
  use Hologram.DB

  import Hologram.Sync.Lens.OldTerm

  alias Hologram.DB
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.QueryRunner
  alias Hologram.Entity.Model
  alias Hologram.Query.Stage
  alias Hologram.Sync.Lens
  alias Hologram.Test.Fixtures.Entity.Module17, as: Item
  alias Hologram.Test.Fixtures.Entity.Module31, as: Shelf

  @rows [a: :low, b: :high, c: nil, d: :medium, e: :low, f: :high, g: :medium]

  defp create_item({label, priority}) do
    %{label: Atom.to_string(label), priority: priority}
    |> Item.new()
    |> DB.create!()
  end

  defp labels(query, lens) do
    query
    |> run(lens)
    |> Enum.map(& &1.label)
  end

  defp lens!(op, old_values) do
    definitions = %{
      attributes: [{:priority, :enum, [optional: true, values: old_values]}],
      relationships: [],
      roles: [],
      uniques: []
    }

    {:ok, lens} = Lens.build(%{Model.empty() | entities: %{Item => definitions}}, [op])

    Lens.resolve(lens, [Item, Shelf])
  end

  # The rows of the tab's query, which has the names the current model does.
  defp run(query, lens) do
    {:ok, term} = to_current(lens, Stage.normalize(query))

    QueryRunner.run(term, DB.mapping())
  end

  # The tab has the order high, medium and low.
  defp reordered_lens do
    lens!(
      %{
        op: :reorder_enum_values,
        entity: Item,
        attribute: :priority,
        values: [:low, :medium, :high]
      },
      [:high, :medium, :low]
    )
  end

  # The tab has `:medium` as `:low`.
  defp shared_lens do
    lens!(
      %{
        op: :add_enum_value,
        entity: Item,
        attribute: :priority,
        value: :medium,
        opts: [after: :low, old_clients_get: :low]
      },
      [:low, :high]
    )
  end

  setup do
    [items: Enum.map(@rows, &create_item/1)]
  end

  test "reads the rows a clause on a shared value means to the tab" do
    lens = shared_lens()

    for {query, labels} <- [
          {filter(Item, priority == :low), ~w(a d e g)},
          {filter(Item, priority != :low), ~w(b c f)},
          {filter(Item, priority in [nil, :high]), ~w(b c f)},
          {filter(Item, priority not in [nil, :high]), ~w(a d e g)},
          {filter(Item, priority > :low), ~w(b f)},
          {filter(Item, priority >= :low), ~w(a b d e f g)},
          {filter(Item, priority < :low), []},
          {filter(Item, priority <= :low), ~w(a d e g)},
          {filter(Item, priority == nil), ~w(c)}
        ] do
      assert labels(sort(query, label), lens) == labels
      assert run(count(query), lens) == length(labels)
    end
  end

  test "reads the rows a clause on a reordered enum means to the tab" do
    lens = reordered_lens()

    for {query, labels} <- [
          {filter(Item, priority == :low), ~w(a e)},
          {filter(Item, priority != :low), ~w(b c d f g)},
          {filter(Item, priority < :low), ~w(b d f g)},
          {filter(Item, priority <= :medium), ~w(b d f g)},
          {filter(Item, priority > :high), ~w(a d e g)},
          {filter(Item, priority >= :low), ~w(a e)}
        ] do
      assert labels(sort(query, label), lens) == labels
      assert run(count(query), lens) == length(labels)
    end
  end

  test "reads the rows in the tab's order, each on one page" do
    for {lens, ordered} <- [
          {reordered_lens(), %{asc: ~w(b f d g a e c), desc: ~w(a e d g b f c)}},
          {shared_lens(), %{asc: ~w(a d e g b f c), desc: ~w(b f a d e g c)}}
        ],
        direction <- [:asc, :desc] do
      query = sort(Item, [{:priority, ^direction}, {:label, :asc}])

      assert labels(query, lens) == ordered[direction]

      pages =
        for offset <- [0, 2, 4, 6] do
          query
          |> skip(^offset)
          |> take(2)
          |> labels(lens)
        end

      assert Enum.concat(pages) == ordered[direction]
    end
  end

  test "reads each row on one page when only the id tells those of one value apart" do
    for lens <- [reordered_lens(), shared_lens()], direction <- [:asc, :desc] do
      query = sort(Item, [{:priority, ^direction}])

      pages =
        for offset <- 0..6 do
          query
          |> skip(^offset)
          |> take(1)
          |> labels(lens)
        end

      paged_labels = Enum.concat(pages)

      assert paged_labels == labels(query, lens)
      assert Enum.sort(paged_labels) == ~w(a b c d e f g)
    end
  end

  test "reads an included set in the tab's order, and judges it by the tab's values", context do
    shelf =
      %{}
      |> Shelf.new()
      |> DB.create!()

    for item <- context.items do
      :ok = EntityOperations.add_relationship(Shelf, shelf.id, :items, item.id)
    end

    # A set is included in the order its relationship declares, with no bound unless it has one.
    items = %{Stage.normalize(Item) | sort: [priority: :asc, label: :asc, id: :asc], take: 3}
    query = %{Stage.normalize(Shelf) | include: %{items: items}}

    assert [%{items: items}] = run(query, reordered_lens())
    assert Enum.map(items, & &1.label) == ~w(b f d)

    assert [_shelf] =
             run(filter(Shelf, any(item <- items, item.priority < :medium)), reordered_lens())

    assert [] = run(filter(Shelf, all(item <- items, item.priority == :low)), shared_lens())
    assert [] = run(filter(Shelf, any(item <- items, item.priority < :low)), shared_lens())
  end
end
