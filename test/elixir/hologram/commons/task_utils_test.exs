defmodule Hologram.Commons.TaskUtilsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Commons.TaskUtils

  describe "map_concurrently/3" do
    test "returns results in the enumerable's order" do
      assert map_concurrently(1..5, &(&1 * 10)) == [10, 20, 30, 40, 50]
    end

    test "returns an empty list for an empty list" do
      assert map_concurrently([], fn _elem -> raise "called" end) == []
    end

    test "runs a list of one element in the caller's process" do
      assert map_concurrently([1], &{&1, self()}) == [{1, self()}]
    end

    test "returns an empty list for an empty enumerable that's not a list" do
      assert map_concurrently(1..0//1, fn _elem -> raise "called" end) == []
    end

    test "runs a list of more elements in tasks, concurrently" do
      started = :counters.new(1, [:atomics])

      pids =
        map_concurrently(
          [1, 2],
          fn _elem ->
            :counters.add(started, 1, 1)
            wait_until(fn -> :counters.get(started, 1) == 2 end)
            self()
          end,
          max_concurrency: 2
        )

      refute self() in pids
      assert length(Enum.uniq(pids)) == 2
    end

    test "starts no more than max_concurrency tasks, however many elements there are" do
      pids = map_concurrently(1..20, fn _elem -> self() end, max_concurrency: 3)

      assert length(pids) == 20
      assert length(Enum.uniq(pids)) <= 3
    end

    test "leaves no table behind when it returns or fails" do
      owned_tables = fn -> Enum.filter(:ets.all(), &(:ets.info(&1, :owner) == self())) end
      tables_before = owned_tables.()

      map_concurrently([1, 2], & &1)
      catch_throw(map_concurrently([1, 2], fn _elem -> throw(:boom) end))

      assert owned_tables.() == tables_before
    end

    test "runs at most max_concurrency tasks at once" do
      counter = :counters.new(2, [:atomics])

      map_concurrently(
        1..20,
        fn _elem ->
          # Slot 1 counts the tasks running now; slot 2 keeps the highest count seen. The peak
          # read is not atomic with the increment, so it can under-count but never over-count.
          :counters.add(counter, 1, 1)
          running = :counters.get(counter, 1)
          if running > :counters.get(counter, 2), do: :counters.put(counter, 2, running)
          Process.sleep(10)
          :counters.sub(counter, 1, 1)
        end,
        max_concurrency: 3
      )

      assert :counters.get(counter, 2) <= 3
      assert :counters.get(counter, 2) > 1
    end

    test "a task's raise is raised in the caller" do
      assert_raise RuntimeError, "boom", fn ->
        map_concurrently([1, 2], fn
          1 -> :ok
          2 -> raise "boom"
        end)
      end
    end

    test "a task's raise keeps the task's stacktrace" do
      stacktrace =
        try do
          map_concurrently([1, 2], fn _elem -> raise "boom" end)
        rescue
          RuntimeError -> __STACKTRACE__
        end

      assert Enum.any?(stacktrace, fn {module, _function, _arity, _location} ->
               module == __MODULE__
             end)
    end

    test "a task's throw is thrown in the caller" do
      assert catch_throw(map_concurrently([1, 2], fn _elem -> throw(:boom) end)) == :boom
    end

    test "a task's exit is an exit in the caller" do
      assert catch_exit(map_concurrently([1, 2], fn _elem -> exit(:boom) end)) == :boom
    end

    test "the caller's after clause runs when a task fails" do
      test_pid = self()

      try do
        map_concurrently([1, 2], fn _elem -> raise "boom" end)
      rescue
        RuntimeError -> :ok
      after
        send(test_pid, :after_ran)
      end

      assert_received :after_ran
    end

    test "the failure of a list's one element keeps its kind and stacktrace" do
      stacktrace =
        try do
          map_concurrently([1], fn _elem -> raise "boom" end)
        rescue
          RuntimeError -> __STACKTRACE__
        end

      assert Enum.any?(stacktrace, fn {module, _function, _arity, _location} ->
               module == __MODULE__
             end)

      assert catch_throw(map_concurrently([1], fn _elem -> throw(:boom) end)) == :boom
      assert catch_exit(map_concurrently([1], fn _elem -> exit(:boom) end)) == :boom
    end

    test "the tasks after a failure are not all run" do
      counter = :counters.new(1, [:atomics])

      assert_raise RuntimeError, fn ->
        map_concurrently(
          1..20,
          fn
            1 ->
              raise "boom"

            _elem ->
              :counters.add(counter, 1, 1)
              Process.sleep(50)
          end,
          max_concurrency: 2
        )
      end

      assert :counters.get(counter, 1) < 19
    end

    test "a failure behind a task that has not finished is raised at once" do
      counter = :counters.new(1, [:atomics])

      {elapsed_us, message} =
        :timer.tc(fn ->
          try do
            map_concurrently(
              1..20,
              fn
                # Does not finish on its own within the test: the stream's stop after the
                # failure is what ends it.
                1 ->
                  receive do
                    :never -> :ok
                  after
                    10_000 -> :ok
                  end

                2 ->
                  raise "boom"

                _elem ->
                  :counters.add(counter, 1, 1)
              end,
              max_concurrency: 2
            )
          rescue
            error in RuntimeError -> error.message
          end
        end)

      assert message == "boom"
      assert elapsed_us < 5_000_000
      assert :counters.get(counter, 1) <= 2
    end

    test "a task killed outright is an exit in a caller that traps exits" do
      Process.flag(:trap_exit, true)

      reason =
        catch_exit(
          map_concurrently([1, 2], fn
            1 -> Process.exit(self(), :kill)
            2 -> :ok
          end)
        )

      assert reason == :killed
    end

    test "returns results in the enumerable's order when tasks finish out of order" do
      result =
        map_concurrently(
          1..4,
          fn elem ->
            Process.sleep((5 - elem) * 20)
            elem
          end,
          max_concurrency: 4
        )

      assert result == [1, 2, 3, 4]
    end
  end
end
