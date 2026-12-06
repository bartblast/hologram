defmodule Hologram.Entity.IdClockTest do
  # async: false - the clock is one for the whole node, and the burst of ids in the next/1 tests
  # can run its counter out and borrow the next millisecond, which would make an id another test
  # makes at the same time embed a millisecond the system clock hasn't reached yet.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Entity.IdClock

  defp state(unix_ms, counter), do: unix_ms * 4096 + counter

  describe "step/3" do
    test "a later millisecond starts the counter from the seed" do
      assert step(state(1_000, 7), 1_001, 300) == state(1_001, 300)
    end

    test "the same millisecond adds one to the counter" do
      assert step(state(1_000, 7), 1_000, 300) == state(1_000, 8)
    end

    test "a clock that went back keeps the last millisecond and adds one to the counter" do
      assert step(state(1_000, 7), 999, 300) == state(1_000, 8)
    end

    test "a counter that ran out moves to the next millisecond and starts from the seed" do
      assert step(state(1_000, 0xFFF), 1_000, 300) == state(1_001, 300)
    end
  end

  describe "next/1" do
    test "returns a millisecond not before the system time read just before the call" do
      unix_ms_before = System.system_time(:millisecond)
      {unix_ms, _counter} = next(0)

      assert unix_ms >= unix_ms_before
    end

    test "returns distinct results, each process's own in increasing order, when processes call it at once" do
      results =
        1..8
        |> Enum.map(fn _index ->
          Task.async(fn -> Enum.map(1..3_000, fn _index -> next(0) end) end)
        end)
        |> Task.await_many()

      for task_results <- results do
        assert task_results
               |> Enum.chunk_every(2, 1, :discard)
               |> Enum.all?(fn [previous, current] -> previous < current end)
      end

      all_results = List.flatten(results)

      assert length(Enum.uniq(all_results)) == length(all_results)
    end
  end
end
