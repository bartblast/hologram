defmodule Hologram.Runtime.CappedProcess do
  @moduledoc false

  # Decodes what a client sent in a process of its own, whose heap can't grow past a limit. A small
  # body can spell a term many times its size, so a limit on the bytes alone doesn't bound the memory.

  # Every app has the command, sync and write endpoints open, so the most generous one would decide how
  # much memory a client can make any server take. That's why they share one limit.
  @max_decode_memory 128_000_000

  @doc """
  Returns how many bytes the heap of the process that decodes a client request may take (see `run/2`
  for what isn't counted). For a write request the limit grows with the app's batch limit (see
  `Hologram.WriteBatch.Body.max_memory/0`).
  """
  @spec max_decode_memory() :: pos_integer
  def max_decode_memory, do: @max_decode_memory

  @doc """
  Runs the given function in a process whose heap may take at most the given number of bytes.

  Returns `{:error, :memory_limit}` when the function needs more. What the function raises, throws or
  exits with goes on in the caller, with the original stacktrace.

  The function can't depend on the calling process, for example on its process dictionary. What it
  closes over is copied to the new process and counts towards the limit, as its result does. Binaries
  over 64 bytes and compiled regexes live outside the heap, so they are neither copied nor counted.
  The runtime checks the limit when it collects garbage, which it does whenever the heap has to grow.
  """
  @spec run((-> result), pos_integer) :: {:ok, result} | {:error, :memory_limit} when result: any
  def run(fun, max_bytes) do
    max_words = div(max_bytes, :erlang.system_info(:wordsize))

    # The outcome is the exit reason, so that it's copied to the caller once.
    {pid, ref} =
      :erlang.spawn_opt(
        fn -> exit(outcome(fun)) end,
        [:monitor, max_heap_size: %{size: max_words, kill: true, error_logger: false}]
      )

    receive do
      {:DOWN, ^ref, :process, ^pid, {:returned, result}} ->
        {:ok, result}

      {:DOWN, ^ref, :process, ^pid, {:raised, kind, reason, stacktrace}} ->
        :erlang.raise(kind, reason, stacktrace)

      # An exit of the function's own comes as :raised, so only the runtime kills the process.
      {:DOWN, ^ref, :process, ^pid, :killed} ->
        {:error, :memory_limit}
    end
  end

  defp outcome(fun) do
    {:returned, fun.()}
  catch
    kind, reason -> {:raised, kind, reason, __STACKTRACE__}
  end
end
