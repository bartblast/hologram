defmodule Hologram.Test.NodeRunner do
  @moduledoc false

  # Runs scripts under node with a timeout.

  @doc """
  Runs node with the given args, the script's path first, in the given dir, and returns its output,
  stderr included, and its exit status. Past the timeout, in milliseconds, it kills node, which a
  script that never ends would otherwise hang the test with, and raises. The message names the OS
  process it killed, and the work with the given text, like "running MyModule".
  """
  @spec run([String.t()], Path.t(), String.t(), pos_integer) :: {String.t(), non_neg_integer}
  def run(args, dir, work, timeout) do
    port =
      Port.open({:spawn_executable, node!()}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        :hide,
        args: ["--no-warnings" | args],
        cd: dir
      ])

    deadline = System.monotonic_time(:millisecond) + timeout

    case collect_port_output(port, deadline, []) do
      {:exit, output, status} ->
        {output, status}

      {:timeout, output} ->
        os_pid = kill_port_process(port)
        os_process_info = if os_pid, do: " (OS process #{os_pid})", else: ""

        raise "node#{os_process_info} didn't finish #{work} in #{timeout} ms, so it was " <>
                "killed. Output so far:\n#{output}"
    end
  end

  defp await_port_exit(port) do
    receive do
      {^port, {:data, _data}} -> await_port_exit(port)
      {^port, {:exit_status, _status}} -> :ok
    after
      5_000 -> Port.close(port)
    end
  end

  # The deadline is checked before each receive, since a receive takes queued output before its
  # after clause, so a node that keeps printing would otherwise run past it.
  defp collect_port_output(port, deadline, chunks) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      {:timeout, IO.iodata_to_binary(chunks)}
    else
      receive do
        {^port, {:data, data}} ->
          collect_port_output(port, deadline, [chunks | data])

        {^port, {:exit_status, status}} ->
          {:exit, IO.iodata_to_binary(chunks), status}
      after
        remaining -> {:timeout, IO.iodata_to_binary(chunks)}
      end
    end
  end

  # Closing the port doesn't stop node, so its OS process is killed, and the port closes once it
  # exits. Returns the OS pid, or nil when node already exited by itself.
  defp kill_port_process(port) do
    os_pid =
      case Port.info(port, :os_pid) do
        {:os_pid, os_pid} -> os_pid
        nil -> nil
      end

    if os_pid do
      case :os.type() do
        {:win32, _name} -> System.cmd("taskkill", ["/F", "/PID", "#{os_pid}"])
        _unix -> System.cmd("kill", ["-KILL", "#{os_pid}"])
      end
    end

    await_port_exit(port)

    os_pid
  end

  defp node! do
    System.find_executable("node") || raise "node is not on the PATH"
  end
end
