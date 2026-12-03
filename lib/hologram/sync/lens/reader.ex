defmodule Hologram.Sync.Lens.Reader do
  @moduledoc false

  # Reads a lazy query for a tab built against an older model, past the rows the tab is kept from for a
  # reason no clause can say (see `Hologram.Sync.Lens.hides_past_clauses?/2`). The read term's clauses
  # leave out the others (see `Hologram.Sync.Lens.Term.withhold/2`).
  #
  # Such a row is found only by reading it, so a page cut by the database can hold some, and so can the
  # pages before it, which would move the page's own rows. So the rows up to the end of the page are
  # read on their own first, judged, and the hidden ones left out by their ids when the page itself is
  # read. Rows read whole, as an included set's always are, are judged once they are read, and the
  # hidden ones dropped.
  #
  # A row can turn servable at any write, so the ids are good for one read only.

  alias Hologram.Entity.Derived
  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Lens.Related

  # Rows are judged and let go a slice at a time, so a count over many of them takes little memory.
  @max_slice 5_000

  @doc """
  Returns what the given read term answers with for the tab of the given lens: its rows and the sets
  they include without the ones the tab is kept from, pages filled past them, or the count of the rows
  the tab can be told about. The lens has to be a resolved one (see `Hologram.Sync.Lens.resolve/2`), and
  the term one `Hologram.Sync.Lens.Term.withhold/2` returned.

  A to-one's row and a derived field's rows come as they are, for the caller to leave out.

  The rows are judged for the given user, nil for an anonymous one, who the given function reads
  them as: what a tab is given for a row can be read from others they may not read (see
  `Hologram.Sync.Lens.Related.servable/3`).

  The given function runs a term and returns its result. It runs once for a term reading no type with
  rows only their values tell apart, and otherwise as often as it takes, so every run has to read the
  same snapshot.
  """
  @spec read(Lens.t(), Query.t(), any, (Query.t() -> result)) :: result
        when result: list(struct) | struct | integer | nil
  def read(lens, term, user_id, run) do
    hiding_types =
      term
      |> types()
      |> Enum.uniq()
      |> Enum.filter(&Lens.hides_past_clauses?(lens, &1))

    if hiding_types == [],
      do: run.(term),
      else:
        read_past_hidden(term, %{
          hiding_types: hiding_types,
          lens: lens,
          run: run,
          user_id: user_id
        })
  end

  # The rows a count is over, up to the last one it counts.
  defp count(term, reader) do
    rows_term = Stage.normalize(%{term | cardinality: :set, include: %{}, sort: []})
    needed_count = if term.take, do: needed_count(term), else: :infinity
    {servable_count, nil} = judge_rows(rows_term, needed_count, reader, nil)
    count = max(servable_count - (term.skip || 0), 0)

    # An atom is greater than any number.
    min(count, term.take)
  end

  defp cut?(term), do: term.skip != nil or term.take != nil

  defp drop_hidden(nil, _term, _reader), do: nil

  defp drop_hidden(rows, term, reader) when is_list(rows) do
    servable_rows = if hiding?(term.entity, reader), do: servable(rows, reader), else: rows

    Enum.map(servable_rows, &drop_hidden(&1, term, reader))
  end

  defp drop_hidden(row, term, reader) do
    for {name, sub_term} <- includes(term), reduce: row do
      acc -> Map.update!(acc, name, &drop_hidden(&1, sub_term, reader))
    end
  end

  defp exclude(term, []), do: term

  defp exclude(term, ids), do: Stage.filter(term, id: {:not_in, ids})

  defp hiding?(entity_type, reader), do: entity_type in reader.hiding_types

  # The relationships the term includes, without the derived fields, whose rows are read by the
  # definition's own clauses.
  defp includes(term) do
    Enum.reject(term.include, fn {name, _sub_term} -> Derived.declared?(term.entity, name) end)
  end

  # Judges the rows of the given term from the first one on, until as many servable ones are found as
  # are needed or no row is left. Returns how many were found and the given ids with those of the hidden
  # ones passed, or nil when given nil, for a caller with no use for them.
  defp judge_rows(term, needed_count, reader, hidden_ids) do
    judge_rows(term, needed_count, reader, 0, min(needed_count, @max_slice), {0, hidden_ids})
  end

  defp judge_rows(_term, needed_count, _reader, _offset, _size, {servable_count, _ids} = judged)
       when servable_count >= needed_count,
       do: judged

  defp judge_rows(term, needed_count, reader, offset, size, {servable_count, hidden_ids}) do
    rows = reader.run.(%{term | skip: offset, take: size})

    servable_ids =
      rows
      |> servable(reader)
      |> MapSet.new(& &1.id)

    judged =
      {servable_count + MapSet.size(servable_ids), put_hidden(hidden_ids, rows, servable_ids)}

    if length(rows) < size do
      judged
    else
      next_size = min(size * 2, @max_slice)
      judge_rows(term, needed_count, reader, offset + size, next_size, judged)
    end
  end

  # How many servable rows have to be found for every hidden one that can move the page to be known.
  # The ones after the `skip` of a term with no `take` move nothing, and are dropped once read.
  defp needed_count(%{take: 0}), do: 0

  defp needed_count(%{cardinality: :one} = term), do: (term.skip || 0) + 1

  defp needed_count(term), do: (term.skip || 0) + (term.take || 0)

  defp put_hidden(nil, _rows, _servable_ids), do: nil

  defp put_hidden(hidden_ids, rows, servable_ids) do
    rows
    |> Enum.map(& &1.id)
    |> Enum.reject(&MapSet.member?(servable_ids, &1))
    |> Enum.concat(hidden_ids)
  end

  defp read_past_hidden(%{cardinality: :count} = term, reader) do
    if hiding?(term.entity, reader), do: count(term, reader), else: reader.run.(term)
  end

  defp read_past_hidden(term, reader) do
    term
    |> without_hidden_roots(reader)
    |> reader.run.()
    |> drop_hidden(term, reader)
  end

  defp servable(rows, reader) do
    reader.lens
    |> Related.servable(rows, reader.user_id)
    |> Enum.map(fn {row, _given} -> row end)
  end

  # The types of the term's own rows and of the ones it includes.
  defp types(term) do
    included_types =
      term
      |> includes()
      |> Enum.flat_map(fn {_name, sub_term} -> types(sub_term) end)

    [term.entity | included_types]
  end

  defp without_hidden_roots(term, reader) do
    if hiding?(term.entity, reader) and (cut?(term) or term.cardinality == :one) do
      rows_term = %{term | cardinality: :set, include: %{}}
      {_servable_count, hidden_ids} = judge_rows(rows_term, needed_count(term), reader, [])

      term
      |> exclude(hidden_ids)
      |> Stage.normalize()
    else
      term
    end
  end
end
