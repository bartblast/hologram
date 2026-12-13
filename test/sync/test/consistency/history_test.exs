defmodule HologramSyncTests.Consistency.HistoryTest do
  use ExUnit.Case, async: true

  alias HologramSyncTests.Consistency.History

  # Writers append once their transaction returns, so one that committed first can append second.
  test "lists committed transactions in the order they got the commit lock" do
    history = start_supervised!(History)

    # The last two read the same monotonic time, so only their place in lock order tells them apart.
    for {lock_order, writer} <- [{2, :second}, {1, :first}, {3, :third}] do
      entry = %{after_lock_at: min(lock_order, 2) * 10, lock_order: lock_order, writer: writer}

      :ok = History.put_committed(history, entry)
    end

    writers =
      history
      |> History.entries()
      |> Enum.map(& &1.writer)

    assert writers == [:first, :second, :third]
  end

  # Every answer comes after the batch's commit, and a resend's can come before the first send's.
  test "gives a write batch its earliest answer time as its commit time" do
    history = start_supervised!(History)

    :ok = History.put_committed(history, %{committed_at: 5, lock_order: 1, writer: :writer})

    for {lock_order, batch} <- [{2, {"r-1", 1}}, {3, {"r-1", 2}}] do
      entry = %{batch: batch, committed_at: nil, lock_order: lock_order, writer: {:batch, batch}}

      :ok = History.put_committed(history, entry)
    end

    :ok = History.put_answered(history, {"r-1", 1}, 30)
    :ok = History.put_answered(history, {"r-1", 1}, 20)
    :ok = History.put_answered(history, {"r-1", 1}, 40)

    committed_ats =
      history
      |> History.entries()
      |> Enum.map(& &1.committed_at)

    assert committed_ats == [5, 20, :infinity]
  end
end
