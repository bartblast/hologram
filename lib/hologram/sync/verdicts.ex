defmodule Hologram.Sync.Verdicts do
  @moduledoc false

  # What a session has told its client of the server's verdicts, and which of them a batch makes
  # out of date.
  #
  # A verdict is the server's answer on an operation whose rules a browser cannot decide over the
  # rows it holds (see Hologram.Auth.verdicts/2). Every row a client is put carries its verdicts, so
  # a row that arrives is current. A row the client already holds can have its verdicts move without
  # the row moving at all - a task deletable while its board has no cards stops being so the moment
  # a card is added - so the session keeps what it last told, and tells only what changed: of the
  # verdicts a batch's recheck read for the rows it may have moved them of (see
  # `Hologram.Sync.Live.parts/7`), and of the ones worked out for the rows it holds of a type read
  # again whole.
  #
  # The bookkeeping is kept here, apart from the session that holds it, so what is told when can be
  # judged without a running session.

  alias Hologram.DB.QueryCache
  alias Hologram.Policy
  alias Hologram.Sync.Catchup
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Recheck

  @doc """
  Returns the given rows' verdicts, `{row, verdicts}`, that differ from what was told, in the order
  given - for verdicts already worked out, as a batch's recheck works them out (see
  `Hologram.Sync.Live.parts/7`).
  """
  @spec moved(list({struct, map}), %{String.t() => map}) :: list({struct, map})
  def moved(row_verdicts, told) do
    Enum.reject(row_verdicts, fn {row, verdicts} -> verdicts == Map.get(told, row.id, %{}) end)
  end

  @doc """
  Returns the given round's patches, `{row, changes}`, as a frame carries them -
  `{row, changes, verdicts}` - with the given stale verdicts, `{row, verdicts}`, riding them: the
  verdicts of a patched row beside its changes, nil for one whose verdicts did not move, and a patch
  naming no value for a row whose verdicts alone moved, in id order after the others.
  """
  @spec patches(list({struct, map}), list({struct, map})) :: list({struct, map, map | nil})
  def patches(patched, stale) do
    stale_by_id = Map.new(stale, fn {row, verdicts} -> {row.id, verdicts} end)
    patched_ids = MapSet.new(patched, fn {row, _changes} -> row.id end)

    with_verdicts =
      Enum.map(patched, fn {row, changes} -> {row, changes, Map.get(stale_by_id, row.id)} end)

    verdicts_only =
      stale
      |> Enum.reject(fn {row, _verdicts} -> MapSet.member?(patched_ids, row.id) end)
      |> Enum.sort_by(fn {row, _verdicts} -> row.id end)
      |> Enum.map(fn {row, verdicts} -> {row, %{}, verdicts} end)

    with_verdicts ++ verdicts_only
  end

  @doc """
  Returns the given told verdicts, `%{id => verdicts}`, with what the given outgoing deltas tell
  recorded: a put states a row's verdicts whole - none when it carries none - a patch carrying
  verdicts replaces them, and a row that left the client takes them with it.
  """
  @spec remember(%{String.t() => map}, list(map)) :: %{String.t() => map}
  def remember(told, deltas) do
    Enum.reduce(deltas, told, fn
      %{data: data, id: id, op: :put_entity}, acc ->
        case Map.get(data, :"$verdicts") do
          nil -> Map.delete(acc, id)
          verdicts -> Map.put(acc, id, verdicts)
        end

      %{data: %{"$verdicts": verdicts}, id: id, op: :patch_entity}, acc ->
        Map.put(acc, id, verdicts)

      %{id: id, op: :unsync_entity}, acc ->
        Map.delete(acc, id)

      _delta, acc ->
        acc
    end)
  end

  @doc """
  Returns what `stale/3` does for the given rows, all of the given entity type, with the verdicts
  read in a recheck, a statement for many rows, rather than worked out row by row. A row the given
  user may no longer read is left out.

  For the held rows of a lazy type read again whole, which one change can have every session on the
  node do at once (see `Hologram.Sync.Search`).
  """
  @spec recheck_stale(module, list(struct), %{String.t() => map}, String.t() | nil) ::
          list({struct, map})
  def recheck_stale(entity_type, rows, told, actor_user_id) do
    if Policy.verdict_operations(entity_type) != [] and QueryCache.permission_checking?() do
      rows
      |> Enum.chunk_every(Catchup.rows_per_frame())
      |> Enum.flat_map(&recheck_verdicts(entity_type, &1, actor_user_id))
      |> moved(told)
    else
      []
    end
  end

  @doc """
  Returns the rows among the given ones whose verdicts for the given user differ from what was
  told, each with its verdicts now, in the order given. Only rows of a type the server sends
  verdicts on are worked out (see `Hologram.Policy.verdict_operations/1`): a row of any other type
  is left out, whatever was told of it, so a caller can't rely on this to clear verdicts told
  before - and a session has none of it to clear: such a row is put with none (see
  `Hologram.Sync.Frame.row_verdicts/2`), and no rule reads any a client holds of it from an earlier
  build.

  For the rows a client holds of an eager type read again whole - a batch's rows come with theirs worked
  out (see `moved/2`).
  """
  @spec stale(list(struct), %{String.t() => map}, String.t() | nil) :: list({struct, map})
  def stale(rows, told, actor_user_id) do
    rows
    |> Enum.filter(&(Policy.verdict_operations(&1.__struct__) != []))
    |> Enum.map(&{&1, Frame.row_verdicts(actor_user_id, &1)})
    |> moved(told)
  end

  defp recheck_verdicts(entity_type, rows, actor_user_id) do
    ids = Enum.map(rows, & &1.id)
    %{^entity_type => rechecked} = Recheck.run(%{entity_type => ids}, [actor_user_id])

    for row <- rows, {_fresh_row, _readers, verdicts} <- [rechecked[row.id]] do
      {row, Recheck.verdicts(verdicts, actor_user_id)}
    end
  end
end
