defmodule HologramSyncTests.Consistency.History do
  @moduledoc false

  # Every state the writers' transactions left, in commit order, and the transactions that rolled
  # back - what check 2 picks the states a frame could have been read from out of.
  #
  # Writers append once their transaction has returned, so two can arrive in either order. Commit
  # order is lock order, and each entry's `lock_order` is taken while its transaction holds the lock
  # every writer takes last, so sorting by it gives commit order - `after_lock_at` too, save that two
  # monotonic time reads can be equal.
  #
  # A browser's write batch is added from inside its transaction, before the commit, so it has no
  # commit time of its own: it takes the earliest time any send of the batch was answered, which
  # comes after the commit - two sends of a batch race for its claim, and the one that loses waits
  # until the winner commits.

  use Agent

  @typedoc """
  A committed transaction: when it got the commit lock and when it had committed, as
  `System.monotonic_time/0` in native units, its place in lock order, the first and last serials
  its log entries hold (nil for a transaction that logged nothing), the writer and the operations
  it ran, and the state of the tables it left (see `HologramSyncTests.Consistency.Model.snapshot/0`).

  A browser's write batch also names its `:batch`, `{replica_id, seq}`. Its commit time is the
  earliest answer any send of it got, `:infinity` when none was answered, and nil until
  `entries/1` fills it in.
  """
  @type entry :: %{
          optional(:batch) => {String.t(), pos_integer},
          after_lock_at: integer,
          committed_at: integer | :infinity | nil,
          lock_order: integer,
          max_seq: pos_integer | nil,
          min_seq: pos_integer | nil,
          ops: list(String.t()),
          state: map,
          writer: term
        }

  @doc """
  Starts an empty history.
  """
  @spec start_link(keyword) :: Agent.on_start()
  def start_link(_opts \\ []) do
    Agent.start_link(fn -> %{aborted: [], answered: %{}, committed: []} end)
  end

  @doc """
  Returns the transactions that rolled back, each with its writer, operations and reason, oldest
  first.
  """
  @spec aborted(pid) :: list(map)
  def aborted(history) do
    Agent.get(history, &Enum.reverse(&1.aborted))
  end

  @doc """
  Returns the committed transactions in commit order, each write batch with its commit time filled
  in.
  """
  @spec entries(pid) :: list(entry)
  def entries(history) do
    Agent.get(history, fn %{answered: answered, committed: committed} ->
      committed
      |> Enum.map(&fill_committed_at(&1, answered))
      |> Enum.sort_by(& &1.lock_order)
    end)
  end

  @doc """
  Adds a transaction that rolled back.
  """
  @spec put_aborted(pid, map) :: :ok
  def put_aborted(history, aborted) do
    Agent.update(history, &%{&1 | aborted: [aborted | &1.aborted]})
  end

  @doc """
  Records that a send of the given write batch, `{replica_id, seq}`, was answered at the given
  `System.monotonic_time/0`, keeping the earliest answer of all its sends.
  """
  @spec put_answered(pid, {String.t(), pos_integer}, integer) :: :ok
  def put_answered(history, batch, answered_at) do
    Agent.update(history, fn state ->
      %{state | answered: Map.update(state.answered, batch, answered_at, &min(&1, answered_at))}
    end)
  end

  @doc """
  Adds a committed transaction.
  """
  @spec put_committed(pid, entry) :: :ok
  def put_committed(history, entry) do
    Agent.update(history, &%{&1 | committed: [entry | &1.committed]})
  end

  defp fill_committed_at(%{batch: batch, committed_at: nil} = entry, answered) do
    %{entry | committed_at: Map.get(answered, batch, :infinity)}
  end

  defp fill_committed_at(entry, _answered), do: entry
end
