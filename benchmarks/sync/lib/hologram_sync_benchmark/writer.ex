defmodule HologramSyncBenchmark.Writer do
  @moduledoc false

  # A timed write, run on the server node the way an action's write runs there: read the row,
  # change it, write it back through the Writer, which logs the effect and notifies the nodes in
  # the same transaction.

  use Hologram.DB

  alias Hologram.DB
  alias Hologram.DB.Instance
  alias Hologram.DB.Oplog
  alias Hologram.Entity
  alias Hologram.Sync.ReadEdge

  # How long the place a filling client is given may take to reach the warm-up write.
  @warm_up_wait_ms 30_000

  @warm_up_poll_ms 10

  @doc """
  Returns the ids of the given entity type's rows in the order of their position, for a step to
  read once and untimed, so a timed write finds its row by id. Runs on the server node.
  """
  @spec ids(module) :: tuple
  def ids(entity_type) do
    table = DB.table_name(entity_type)

    ~s(SELECT "id" FROM "#{DB.schema_name()}"."#{table}" ORDER BY "position")
    |> DB.sql!()
    |> Map.fetch!(:rows)
    |> Enum.map(fn [uuid] -> Entity.uuid_to_id(uuid) end)
    |> List.to_tuple()
  end

  @doc """
  Sets the given attribute of the given entity's row with the given id to the given value, and
  returns when the write returned, as `:os.system_time(:microsecond)`. Runs on the server node.

  The row is read by id first, as an action reads what it changes, which is one primary key
  lookup. Taken after the write returns, so it's an upper bound on the commit, and every delivery
  time measured from it is a lower bound by the same few microseconds.
  """
  @spec update(module, term, atom, term) :: integer
  def update(entity_type, id, attribute, value) do
    entity_type
    |> filter(id == ^id)
    |> one()
    |> DB.read()
    |> put_attribute(attribute, value)
    |> DB.update!()

    :os.system_time(:microsecond)
  end

  @doc """
  Sets the given attribute of the given entity's row with the given id to the given value, waits
  until the node has read the log up to that write, and returns :ok. Runs on the server node.

  For before a step's clients fill. The place a filling client is given is how far the node has read
  the log, so after this it's an entry of the log, this write's or a later one, as a client of an app
  in use has, rather than the place before the log's first entry. Only a save elsewhere still running
  in the same database can delay it. A transaction that never writes to the log doesn't.
  """
  @spec warm_up(module, term, atom, term) :: :ok
  def warm_up(entity_type, id, attribute, value) do
    seq_before = Oplog.last_seq()
    _committed_at = update(entity_type, id, attribute, value)
    seq = Oplog.last_seq()

    # Every place is at or past a seq of 0, so the wait would pass at once.
    if seq <= seq_before, do: raise("the warm-up write logged nothing")

    await_place(seq, System.monotonic_time(:millisecond) + @warm_up_wait_ms)
  end

  defp await_place(seq, deadline) do
    cond do
      place_reached?(seq) ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        raise "the place a filling client is given didn't reach the warm-up write in " <>
                "#{@warm_up_wait_ms} ms, which a save still running in the same database can cause"

      true ->
        Process.sleep(@warm_up_poll_ms)
        await_place(seq, deadline)
    end
  end

  defp place_reached?(seq) do
    case ReadEdge.get(Instance.current!().read_edge) do
      {{place_seq, _transaction_id, _server_written_at}, _sync_tokens_digest} -> place_seq >= seq
      nil -> false
    end
  end
end
