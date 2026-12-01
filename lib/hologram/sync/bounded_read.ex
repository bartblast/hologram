defmodule Hologram.Sync.BoundedRead do
  @moduledoc false

  # Runs a read a client chose the arguments of in a process of its own, which is killed when it takes
  # too much memory or too long. The rest of the node, the caller included, carries on, and the
  # database connection the read was on is given back.
  #
  # The process's heap is what the limit counts, with the binaries it refers to: the driver reads and
  # decodes a statement's rows in the process that runs it, so a big answer is stopped while it
  # arrives, before its memory is spent. The limit is checked when the process collects garbage, so it's
  # no hard ceiling: a read can be over it for a moment. What a read answers is copied to the caller, so
  # an answer is held twice for a moment.

  alias Hologram.DB.Connection

  # Measured: rows of two short strings reach it at about 200 thousand, where 5 thousand rows take
  # under 10 MB. A page's read takes far less, and a node has memory for several of them at once.
  @max_memory 100 * 1024 * 1024

  @max_time_ms :timer.seconds(15)

  # The driver's own timeout counts the wait for a connection, unlike the time limit, and closes the
  # connection when it passes. So where the caller has set none, it is the driver's default on top of
  # the time limit, and the limit is what stops a read.
  @driver_timeout_ms @max_time_ms + :timer.seconds(15)

  @doc """
  Runs the given function in a process of its own and returns `{:ok, result}`, or why it was stopped:

    * `{:error, :memory}` - it took more memory than it may, or else its process was killed from
      outside, which looks the same.

    * `{:error, :time}` - it took longer than it may.

    * `{:error, :exit}` - its process was ended from outside, as by one it linked to that crashed.

  What it raises, throws or exits with is raised, thrown or exited with here.

  The function is given another one, to run what reads the database with: it runs the function it is
  given on one connection of whatever the calling process's statements go through (see
  `Hologram.DB.Connection.capture/1`) and returns what that returns. The time limit counts no wait in
  the pool's queue for the connection: the wait is the pool's to bound, and a wave of clients coming
  back waits long (see `Hologram.Sync.Pool`). It counts all that is sent on the connection, so one
  that went silent is given up on.

  The limits are `:max_memory`, in bytes, and `:max_time_ms`. The function's closure is copied to its
  process, so it should hold only what it needs.
  """
  @spec run((((-> any) -> any) -> result), keyword) ::
          {:ok, result} | {:error, :exit | :memory | :time}
        when result: any
  def run(fun, opts \\ []) do
    max_memory = Keyword.get(opts, :max_memory, @max_memory)
    max_time_ms = Keyword.get(opts, :max_time_ms, @max_time_ms)

    caller = self()
    callers = [caller | Process.get(:"$callers", [])]
    ref = make_ref()

    on_connection = &run_on_connection(&1, caller, ref)
    captured = Connection.capture(fn -> fun.(on_connection) end)

    {reader, monitor} =
      :erlang.spawn_opt(
        fn ->
          Process.put(:"$callers", callers)
          stop_with(caller)
          send(caller, {ref, run_caught(captured)})
        end,
        [:monitor, max_heap_size: heap_limit(max_memory)]
      )

    outcome = await(reader, monitor, ref, max_time_ms)
    Process.demonitor(monitor, [:flush])
    flush(ref)

    case outcome do
      {:raised, kind, reason, stacktrace} -> :erlang.raise(kind, reason, stacktrace)
      outcome -> outcome
    end
  end

  defp await(reader, monitor, ref, left_ms) do
    started_ms = System.monotonic_time(:millisecond)

    receive do
      {^ref, :connecting} ->
        await_connection(reader, monitor, ref, left_after(started_ms, left_ms))

      # Sent also when the function run on a connection ends.
      {^ref, :connected} ->
        await(reader, monitor, ref, left_after(started_ms, left_ms))

      {^ref, outcome} ->
        outcome

      {:DOWN, ^monitor, :process, ^reader, reason} ->
        stopped(reason)
    after
      left_ms ->
        Process.exit(reader, :kill)

        # Nothing of it comes after this.
        receive do
          {:DOWN, ^monitor, :process, ^reader, _reason} -> {:error, :time}
        end
    end
  end

  defp await_connection(reader, monitor, ref, left_ms) do
    receive do
      {^ref, :connected} -> await(reader, monitor, ref, left_ms)
      {^ref, outcome} -> outcome
      {:DOWN, ^monitor, :process, ^reader, reason} -> stopped(reason)
    end
  end

  defp left_after(started_ms, left_ms) do
    ran_ms = System.monotonic_time(:millisecond) - started_ms

    max(left_ms - ran_ms, 0)
  end

  defp flush(ref) do
    receive do
      {^ref, _message} -> flush(ref)
    after
      0 -> :ok
    end
  end

  # Not reported by the runtime: whoever runs the read tells of it, knowing what it was.
  defp heap_limit(max_memory) do
    %{
      error_logger: false,
      include_shared_binaries: true,
      kill: true,
      size: div(max_memory, :erlang.system_info(:wordsize))
    }
  end

  # Everything is caught: the runtime would log what an uncaught one left behind, with the values of
  # the arguments in it.
  defp run_caught(fun) do
    {:ok, fun.()}
  catch
    kind, reason -> {:raised, kind, reason, __STACKTRACE__}
  end

  # The clock is started again however the wait ends, or a function that goes on after a failed one
  # would have no time limit.
  defp run_on_connection(fun, caller, ref) do
    on_checkout = fn -> send(caller, {ref, :connected}) end
    on_wait = fn -> send(caller, {ref, :connecting}) end

    on_wait.()

    Connection.with_default_timeout(@driver_timeout_ms, fn ->
      Connection.checkout(fun, on_checkout: on_checkout, on_retry: on_wait)
    end)
  after
    send(caller, {ref, :connected})
  end

  # A read goes with its caller, as one the caller ran itself would. They aren't linked: a killed read
  # would take the caller with it.
  defp stop_with(caller) do
    reader = self()

    spawn(fn ->
      caller_monitor = Process.monitor(caller)
      reader_monitor = Process.monitor(reader)

      receive do
        {:DOWN, ^caller_monitor, :process, ^caller, _reason} -> Process.exit(reader, :kill)
        {:DOWN, ^reader_monitor, :process, ^reader, _reason} -> :ok
      end
    end)
  end

  # The heap limit, or else it was killed from outside, as by one linked to it that was killed, which
  # looks the same.
  defp stopped(:killed), do: {:error, :memory}

  defp stopped(_reason), do: {:error, :exit}
end
