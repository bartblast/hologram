defmodule Hologram.Sync.Lens.Related do
  @moduledoc false

  # What a tab built against an older data model is given for rows whose stand-ins read related rows
  # (see `Hologram.Sync.Lens.StandIn`), for many rows at once.
  #
  # A value read from a row the user may not read is never sent. So the rows are found and checked in
  # one snapshot: with two, a row found while it's hidden from the user could be shown to them before
  # the check, and a row could be checked as it is after it stopped being related to the other.

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.Entity
  alias Hologram.Migration.Value.Loader
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Lens.StandIn
  alias Hologram.Sync.Recheck

  @type given :: {:ok, %{atom => any}, %{atom => pos_integer}} | :none

  @doc """
  Returns, for each of the given ids, the values of the members given to the tab for that row of the
  given entity type, as `Hologram.Sync.Lens.given_values/2` gives them, with their revisions by the
  same names (see `Hologram.Sync.Lens.StandIn.revision/2`) - or `:none` when the tab can't be told
  about the row. A value with no revision has none in the map.

  The given user, nil for an anonymous one, sees the row and the related ones as they may read them
  now. A row they may not read gives `:none`, and so does one with a value read through a to-one
  from a row they may not read. A set is the rows of it they may read.

  Has to be called outside a transaction, or in one where every statement sees the same commits:
  it can't have a snapshot of its own inside another one.

  Returns an empty map, reading nothing, for an entity type with no stand-in that reads related
  rows: a row of it says all there is to know.
  """
  @spec given(Lens.t(), module, list(Entity.id()), any) :: %{Entity.id() => given}
  def given(lens, entity_type, ids, user_id) do
    stand_ins = Lens.given_stand_ins(lens, entity_type)
    reads = reads(stand_ins)

    if reads == %{} or ids == [] do
      %{}
    else
      rows = readable_rows(reads, entity_type, ids, user_id)

      Map.new(ids, fn id -> {id, given_row(lens, stand_ins, Map.get(rows, id))} end)
    end
  end

  # The ids of the given rows and of the related ones they hold, by entity type.
  defp collect_ids(rows, entity_type, reads, ids) do
    own_ids = MapSet.new(rows, & &1.id)
    collected = Map.update(ids, entity_type, own_ids, &MapSet.union(&1, own_ids))

    Enum.reduce(reads, collected, fn {key, subtree}, acc ->
      rows
      |> Enum.flat_map(&List.wrap(Map.fetch!(&1, key)))
      |> collect_ids(related_type(entity_type, key), subtree, acc)
    end)
  end

  defp given_row(_lens, _stand_ins, nil), do: :none

  defp given_row(lens, stand_ins, row) do
    with {:ok, values} <- Lens.given_values(lens, row) do
      revisions =
        for {name, stand_in} <- stand_ins,
            revision = StandIn.revision(stand_in, row),
            into: %{},
            do: {name, revision}

      {:ok, values, revisions}
    end
  end

  defp put_related(row, key, :unreadable), do: Map.delete(row, key)

  defp put_related(row, key, related), do: Map.put(row, key, related)

  # The given row as the check read it, holding the related rows of the loaded one, or `:unreadable`.
  # The stand-ins take a to-one's name left out as a row they may not read.
  defp readable(%{id: id} = row, entity_type, reads, checked) do
    case checked do
      %{^entity_type => %{^id => {struct, _readers, _verdicts}}} ->
        Enum.reduce(reads, struct, fn {key, subtree}, acc ->
          related_type = related_type(entity_type, key)
          related = readable_related(Map.fetch!(row, key), related_type, subtree, checked)

          put_related(acc, key, related)
        end)

      _unreadable ->
        :unreadable
    end
  end

  # What the given row, as loaded, holds under a key, with only the related rows the user may read.
  # A to-one's row they may not read is `:unreadable`, as nil would say there is none.
  defp readable_related(nil, _entity_type, _reads, _checked), do: nil

  defp readable_related(rows, entity_type, reads, checked) when is_list(rows) do
    rows
    |> Enum.map(&readable(&1, entity_type, reads, checked))
    |> Enum.reject(&(&1 == :unreadable))
  end

  defp readable_related(row, entity_type, reads, checked),
    do: readable(row, entity_type, reads, checked)

  defp readable_rows(reads, entity_type, ids, user_id) do
    {:ok, rows} =
      Connection.snapshot(fn ->
        loaded = Loader.load(reads, entity_type, ids, DB.mapping())

        checked =
          loaded
          |> collect_ids(entity_type, reads, %{})
          |> Recheck.run([user_id], verdicts: false)

        for row <- loaded,
            readable_row = readable(row, entity_type, reads, checked),
            readable_row != :unreadable,
            into: %{},
            do: {row.id, readable_row}
      end)

    rows
  end

  # Everything the given stand-ins read of related rows, loaded at once.
  defp reads(stand_ins) do
    stand_ins
    |> Enum.map(fn {_name, stand_in} -> StandIn.reads(stand_in) end)
    |> StandIn.merge_reads()
  end

  defp related_type(_entity_type, {type, _name}), do: type

  defp related_type(entity_type, name), do: Entity.related_type(entity_type, name)
end
