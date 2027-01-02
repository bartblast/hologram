defmodule Hologram.Test.NodeRunner do
  @moduledoc false

  # Runs scripts under node with a timeout.

  # How many lines a shortened output keeps at its start, and how many at its end.
  @kept_lines 50

  @doc """
  Runs node with the given args, the script's path first, in the given dir, and returns its output,
  stderr included, and its exit status. Past the timeout, in milliseconds, it kills node, which a
  script that never ends would otherwise hang the test with, and raises. The message names the OS
  process it killed, and the work with the given text, like "running MyModule", and holds the
  output so far, shortened with `shorten_output/1`.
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
                "killed. Output so far:\n#{shorten_output(output)}"
    end
  end

  @doc """
  Shortens an output for a failure message, so that a script that prints a lot doesn't flood the
  log. An output of up to #{2 * @kept_lines} lines comes back unchanged. A longer one keeps its first
  and last #{@kept_lines} lines, with a line in between that says how many were left out. The start
  holds what a script prints before its work, and the end holds node's own error or the last thing
  the script did.
  """
  @spec shorten_output(String.t()) :: String.t()
  def shorten_output(output) do
    lines =
      output
      |> String.replace(~r/\r?\n\z/, "")
      |> String.split(["\r\n", "\n"])

    left_out_count = length(lines) - 2 * @kept_lines

    if left_out_count > 0 do
      first_lines = Enum.take(lines, @kept_lines)
      last_lines = Enum.take(lines, -@kept_lines)
      left_out_line = "... #{format_count(left_out_count)} lines left out ..."

      [first_lines, [left_out_line], last_lines]
      |> Enum.concat()
      |> Enum.join("\n")
    else
      output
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

  # 59900 as "59,900".
  defp format_count(count), do: String.replace("#{count}", ~r/\B(?=(\d{3})+$)/, ",")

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
