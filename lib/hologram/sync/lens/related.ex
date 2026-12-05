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
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value.Loader
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Lens.StandIn
  alias Hologram.Sync.Recheck

  # How many rows are loaded with what they read at a time, so many rows at once take little memory.
  @load_size 1_000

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
    reads =
      lens
      |> Lens.given_stand_ins(entity_type)
      |> reads()

    if reads == %{} or ids == [] do
      %{}
    else
      rows = readable_rows(reads, entity_type, ids, user_id)

      Map.new(ids, fn id -> {id, given_row(lens, Map.get(rows, id))} end)
    end
  end

  @doc """
  Returns the rows of the given entity type with the given ids the given user may read, nil for an
  anonymous one, by id. Each holds the related rows the given stand-ins, by any key, read of it (see
  `Hologram.Sync.Lens.StandIn.value/2`), without those the user may not read.

  Has to be called as `given/4` has to.
  """
  @spec readable_with(%{any => StandIn.t()}, module, list(Entity.id()), any) :: %{
          Entity.id() => struct
        }
  def readable_with(stand_ins, entity_type, ids, user_id) do
    reads = reads(stand_ins)

    ids
    |> Enum.chunk_every(@load_size)
    |> Enum.reduce(%{}, &Map.merge(&2, readable_rows(reads, entity_type, &1, user_id)))
  end

  @doc """
  Returns the given rows the tab can be told about (see `Hologram.Sync.Lens.servable?/2`), in their
  order, each with the values given to the tab for it and their revisions, as
  `Hologram.Sync.Lens.put_given/4` takes them. The rows are the given user's, as they may read them.

  A row given a value read from related rows is judged as it stands now, with what it reads (see
  `given/4`), so one hidden from the user since isn't among the returned ones. None of them is when
  the lens leads to a model that is no longer the current one, as after a live reload: what they
  read can be gone. The session of such a tab sends it nothing more.

  The row itself goes out as the caller read it, which can be before the load, so it has to hold
  only values the tab has too (see `Hologram.Sync.Lens.known_values?/2`).

  Has to be called as `given/4` has to.
  """
  @spec servable(Lens.t(), list(struct), any) :: list({struct, Lens.given_row()})
  def servable(lens, rows, user_id) do
    related =
      rows
      |> Enum.group_by(fn %entity_type{} -> entity_type end, & &1.id)
      |> Enum.filter(fn {entity_type, _ids} -> Lens.reads_related?(lens, entity_type) end)
      |> Map.new(fn {entity_type, ids} ->
        {entity_type, load_given(lens, entity_type, Enum.uniq(ids), user_id)}
      end)

    Enum.flat_map(rows, fn %entity_type{id: id} = row ->
      case related do
        %{^entity_type => given} -> loaded_given(lens, row, given[id])
        _not_related -> own_given(lens, row)
      end
    end)
  end

  @doc """
  Returns the given rows with the rows of their to-many sets the tab can't be told about left out
  (see `Hologram.Sync.Lens.servable_members/3`), as `servable/3` judges them for the given user.
  """
  @spec servable_members(Lens.t(), list(struct), any) :: list(struct)
  def servable_members(lens, rows, user_id) do
    # A type all of whose rows the tab can be told about needs no load to find that out.
    loaded? = &(Lens.reads_related?(lens, &1) and Lens.withholds?(lens, &1))

    judged =
      rows
      |> Enum.flat_map(&members/1)
      |> Enum.filter(fn %entity_type{} -> loaded?.(entity_type) end)

    servable =
      for {%entity_type{id: id}, _given} <- servable(lens, judged, user_id),
          into: MapSet.new(),
          do: {entity_type, id}

    servable? = fn %entity_type{id: id} = member ->
      cond do
        # The rows can hold several copies of one, each read at another time.
        loaded?.(entity_type) ->
          MapSet.member?(servable, {entity_type, id}) and Lens.known_values?(lens, member)

        Lens.reads_related?(lens, entity_type) ->
          true

        true ->
          Lens.servable?(lens, member)
      end
    end

    Enum.map(rows, &Lens.servable_members(lens, &1, servable?))
  end

  # The ids of the given rows and of the related ones they hold, by entity type.
  defp collect_ids(rows, entity_type, reads, ids) do
    own_ids = MapSet.new(rows, & &1.id)
    collected = Map.update(ids, entity_type, own_ids, &MapSet.union(&1, own_ids))

    Enum.reduce(reads, collected, fn {key, subtree}, acc ->
      rows
      |> Enum.flat_map(&List.wrap(Map.fetch!(&1, key)))
      |> collect_ids(Entity.related_type(entity_type, key), subtree, acc)
    end)
  end

  defp given_row(_lens, nil), do: :none

  defp given_row(lens, row) do
    with {:ok, values} <- Lens.given_values(lens, row),
         do: {:ok, values, Lens.given_revisions(lens, row)}
  end

  defp load_given(lens, entity_type, ids, user_id) do
    if lens.data_model_digest == Model.digest() do
      ids
      |> Enum.chunk_every(@load_size)
      |> Enum.reduce(%{}, &Map.merge(&2, given(lens, entity_type, &1, user_id)))
    else
      %{}
    end
  end

  defp loaded_given(lens, row, {:ok, values, revisions}) do
    if Lens.known_values?(lens, row), do: [{row, {values, revisions}}], else: []
  end

  # A row the lens of another model gives nothing for has no entry at all.
  defp loaded_given(_lens, _row, given) when given in [:none, nil], do: []

  # What the given row's sets hold. A set that isn't loaded is no list.
  defp members(%entity_type{} = row) do
    to_many = for {name, [_target], _opts} <- entity_type.__relationships__(), do: name
    inverses = for {name, _type, _opts} <- entity_type.__inverse_relationships__(), do: name

    Enum.flat_map(to_many ++ inverses, fn name ->
      case Map.get(row, name) do
        members when is_list(members) -> members
        _not_a_set -> []
      end
    end)
  end

  defp own_given(lens, row) do
    case given_row(lens, row) do
      {:ok, values, revisions} -> [{row, {values, revisions}}]
      :none -> []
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
          related_type = Entity.related_type(entity_type, key)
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
end
