defmodule HologramSyncBenchmark.ProcessCost do
  @moduledoc false

  # What OS processes cost, as macOS counts it: the CPU time they used, how long they were ready to
  # run but waited for a core, and the instructions they ran. Unlike `Measure.cpu_ms/2`, the CPU
  # time leaves out the time a process was descheduled, so it holds up on a busy machine.
  #
  # Read through a small C program (priv/process_cost.c), since `ps` steps in 10 ms and doesn't
  # tell the wait. Only processes of the same OS user can be read, so Postgres's backends need a
  # server started by whoever runs the benchmark.

  @app :hologram_sync_benchmark

  @ns_per_ms 1_000_000

  # A read takes microseconds a process, so a reader silent this long is broken.
  @read_timeout_ms 5_000

  # Longer than any line the reader writes.
  @max_line_bytes 1_024

  @type cost :: %{cpu_ms: float, instructions: integer, wait_ms: float}

  @type counters :: %{
          cpu_ns: non_neg_integer,
          instructions: non_neg_integer,
          runnable_ns: non_neg_integer
        }

  @type sample :: %{pos_integer => counters}

  @doc """
  Compiles the reader into the build folder, starts it and returns it, for `read!/2`.

  It belongs to the calling process, the only one that can read through it, and ends with it.
  Raises on anything but macOS.
  """
  @spec start! :: port
  def start! do
    if :os.type() != {:unix, :darwin} do
      raise "this case reads what processes cost from macOS, so it runs only there"
    end

    Port.open({:spawn_executable, compile!()}, [
      :binary,
      :exit_status,
      {:line, @max_line_bytes}
    ])
  end

  @doc """
  Raises when this machine doesn't count the instructions processes run, else returns :ok.

  For the cases that compare instructions, before they seed: a count of 0 has no ratio, so it would
  end the run only when the results are worked out.
  """
  @spec check_instructions!(port) :: :ok
  def check_instructions!(reader) do
    # The benchmark's own process has run some by now, so a 0 means they aren't counted.
    pid = String.to_integer(System.pid())

    if read!(reader, [pid])[pid].instructions == 0 do
      raise "this machine doesn't count the instructions a process runs"
    end

    :ok
  end

  @doc """
  Stops the given reader and returns :ok.
  """
  @spec stop(port) :: :ok
  def stop(reader) do
    true = Port.close(reader)

    :ok
  end

  @doc """
  Returns what each of the given OS processes has cost since it started, by its id, for `cost/2`.

  For the edges of a slice, while the processes are paused, so a slice's work is all in it. A
  thread running during the read can put its wait off by about 10 ms either way, since macOS brings
  the two times it comes from up to date at different moments. An Erlang node is never fully
  paused, so its slices have to be long against that. Raises when a process is gone or belongs to
  another user.
  """
  @spec read!(port, [pos_integer]) :: sample
  def read!(reader, pids) do
    true = Port.command(reader, [Enum.join(pids, " "), "\n"])

    # Every answer is taken before one is parsed, so an error in one leaves none for the next read.
    pids
    |> Enum.map(fn _pid -> await_line!(reader) end)
    |> Map.new(&parse_line!/1)
  end

  @doc """
  Returns what the processes of the given samples cost together between the two. Both samples have
  to hold the same processes.
  """
  @spec cost(sample, sample) :: cost
  def cost(earlier, later) when map_size(earlier) == map_size(later) do
    cpu_ns = sum_delta(earlier, later, :cpu_ns)

    # The runnable time macOS counts holds the time spent running too.
    wait_ns = sum_delta(earlier, later, :runnable_ns) - cpu_ns

    %{
      cpu_ms: cpu_ns / @ns_per_ms,
      instructions: sum_delta(earlier, later, :instructions),
      wait_ms: wait_ns / @ns_per_ms
    }
  end

  @doc """
  Returns how long the processes waited for a core per unit of CPU time they used: 0 when a core
  was always free, 1 when they waited as long as they ran.

  It counts the benchmark's own processes queueing for a core behind each other as well as behind
  other programs, so on its own it doesn't tell how busy the rest of the machine was.

  Raises when they used no CPU time, since a slice that did no work measures nothing.
  """
  @spec wait_ratio(cost) :: float
  def wait_ratio(cost) do
    if cost.cpu_ms == 0, do: raise("the measured processes used no CPU time in a slice")

    cost.wait_ms / cost.cpu_ms
  end

  defp await_line!(reader) do
    receive do
      {^reader, {:data, {:eol, line}}} -> line
      {^reader, {:exit_status, status}} -> raise "the process cost reader exited with #{status}"
    after
      @read_timeout_ms -> raise "the process cost reader didn't answer"
    end
  end

  # Compiled on every start, which takes a fraction of a second, so it never runs an old build.
  defp compile! do
    source = Application.app_dir(@app, "priv/process_cost.c")
    binary = Path.join(Mix.Project.build_path(), "process_cost")

    compiler =
      System.find_executable("cc") ||
        raise "this case needs a C compiler, `cc`, which `xcode-select --install` sets up"

    case System.cmd(compiler, ["-O2", "-Wall", "-Werror", "-o", binary, source],
           stderr_to_stdout: true
         ) do
      {_output, 0} -> binary
      {output, status} -> raise "compiling #{source} failed with #{status}:\n#{output}"
    end
  end

  defp parse_line!(line) do
    case String.split(line, " ", parts: 4) do
      [pid, "error" | reason] ->
        raise "can't read what process #{pid} cost: #{Enum.join(reason, " ")}"

      [pid, cpu_ns, runnable_ns, instructions] ->
        {String.to_integer(pid),
         %{
           cpu_ns: String.to_integer(cpu_ns),
           instructions: String.to_integer(instructions),
           runnable_ns: String.to_integer(runnable_ns)
         }}
    end
  end

  defp sum_delta(earlier, later, counter) do
    Enum.sum_by(later, fn {pid, counters} ->
      Map.fetch!(counters, counter) - Map.fetch!(Map.fetch!(earlier, pid), counter)
    end)
  end
end
