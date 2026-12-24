defmodule Hologram.Commons.TaskUtils do
  @moduledoc false

  @doc """
  Maps the function over the enumerable in concurrent tasks, at most `:max_concurrency` of them
  (default: the number of online schedulers), and returns the results in the enumerable's order.

  Each task takes the next element until none is left, so one task runs the function for many
  elements, one after another. What the function captures is copied once per task, not once per
  element. The function must leave nothing behind in the process, like a process dictionary key, that
  a later element would read.

  A task that raises, throws or exits does not take the caller down through the link: the failure is
  raised again in the caller, with the task's stacktrace, as soon as it happens, and the tasks still
  running are stopped. The caller's `rescue` and `after` clauses then run as for a failure of its
  own, which is what lets the compiler release its lock when a bundle fails.

  A list of one element is mapped in the caller's process: a task would run nothing concurrently, and
  what the function captures would be copied to it.
  """
  @spec map_concurrently(Enum.t(), (term -> term), keyword) :: list(term)
  def map_concurrently(enumerable, fun, opts \\ [])

  def map_concurrently([], _fun, _opts), do: []

  def map_concurrently([elem], fun, _opts), do: [fun.(elem)]

  def map_concurrently(enumerable, fun, opts) do
    max_concurrency = Keyword.get(opts, :max_concurrency, System.schedulers_online())
    indexed_elems = Enum.with_index(enumerable, fn elem, index -> {index, elem} end)
    worker_count = min(max_concurrency, length(indexed_elems))

    # The elements are taken from a table, so that each is copied only to the task that maps it,
    # which frees its place in the table.
    queue = :ets.new(:task_utils_queue, [:public, write_concurrency: true])
    :ets.insert(queue, indexed_elems)
    next_index = :atomics.new(1, [])

    try do
      # Taken as they finish rather than in order: in order, a failure would wait behind every
      # unfinished task ahead of it. The index puts the results back in the enumerable's order.
      1..worker_count//1
      |> Task.async_stream(fn _worker -> map_queue(queue, next_index, fun, []) end,
        max_concurrency: max_concurrency,
        ordered: false,
        timeout: :infinity
      )
      |> Enum.reduce_while([], fn
        {:ok, {:ok, task_results}}, results ->
          {:cont, task_results ++ results}

        {:ok, {:failed, _kind, _reason, _stacktrace} = failure}, _results ->
          {:halt, failure}

        # Reached only by a caller that traps exits, for a task that died without returning
        # (killed). A caller that does not trap exits dies with such a task through the link before
        # this runs.
        {:exit, reason}, _results ->
          {:halt, {:exited, reason}}
      end)
      |> sort_or_reraise()
    after
      :ets.delete(queue)
    end
  end

  defp capture_failure(fun, elem) do
    {:ok, fun.(elem)}
  catch
    kind, reason -> {:failed, kind, reason, __STACKTRACE__}
  end

  # Maps the elements the calling task takes from the queue, until none is left or one fails.
  defp map_queue(queue, next_index, fun, results) do
    index = :atomics.add_get(next_index, 1, 1) - 1

    case :ets.take(queue, index) do
      [{^index, elem}] ->
        case capture_failure(fun, elem) do
          {:ok, result} -> map_queue(queue, next_index, fun, [{index, result} | results])
          failure -> failure
        end

      [] ->
        {:ok, results}
    end
  end

  defp sort_or_reraise({:exited, reason}), do: exit(reason)

  defp sort_or_reraise({:failed, kind, reason, stacktrace}) do
    :erlang.raise(kind, reason, stacktrace)
  end

  defp sort_or_reraise(indexed_results) do
    indexed_results
    |> Enum.sort_by(fn {index, _result} -> index end)
    |> Enum.map(fn {_index, result} -> result end)
  end
end
