defmodule HologramPagesBenchmark.Server do
  @moduledoc false

  # credo:disable-for-this-file Credo.Check.Refactor.IoPuts

  # A side's app served in prod by mix phx.server, as an OS process of its own under the shell's
  # keeper, so it's stopped with everything in its group when the port closes or the driver's VM
  # goes down. The port reports the server's exit status if it exits by itself.

  alias HologramPagesBenchmark.Shell

  defstruct [:log, :os_pid, :port, :url]

  @type t :: %__MODULE__{
          log: String.t(),
          os_pid: non_neg_integer,
          port: port,
          url: String.t()
        }

  # How long the server may take to answer its first request, and how often it's asked.
  @boot_timeout_ms 60_000

  @poll_interval_ms 250

  # How long stopping waits for the keeper, past its own 10 seconds for the server.
  @stop_timeout_ms 15_000

  @doc """
  Returns :ok when nothing listens on the given local port, and raises otherwise.
  """
  @spec ensure_port_free!(:inet.port_number()) :: :ok
  def ensure_port_free!(port_number) do
    case :gen_tcp.connect(~c"127.0.0.1", port_number, [], 500) do
      {:ok, socket} ->
        :gen_tcp.close(socket)

        raise "port #{port_number} is taken, stop what listens on it first: " <>
                "`lsof -nP -iTCP:#{port_number} -sTCP:LISTEN` shows it"

      {:error, _reason} ->
        :ok
    end
  end

  @doc """
  Starts the app at the given path with mix phx.server in prod on the given port, logging to the
  given file, with the given environment additions. Returns the server once its page at the given path
  answers. Raises when the port is taken, the server exits or it doesn't answer within 60 seconds.
  """
  @spec start!(String.t(), pos_integer, String.t(), String.t(), [{String.t(), String.t()}]) :: t
  def start!(app_path, port_number, page_path, log, extra_env) do
    url = "http://127.0.0.1:#{port_number}"

    # A server left from an earlier run would answer the readiness poll for this one.
    ensure_port_free!(port_number)

    File.rm_rf!(log)

    env = [
      {"MIX_ENV", "prod"},
      {"PHX_SERVER", "true"},
      {"PORT", Integer.to_string(port_number)},
      {"SECRET_KEY_BASE", secret_key_base()} | extra_env
    ]

    port = Shell.open!("mix", ["phx.server"], app_path, log, env)

    {:os_pid, os_pid} = Port.info(port, :os_pid)
    server = %__MODULE__{log: log, os_pid: os_pid, port: port, url: url}

    deadline = System.monotonic_time(:millisecond) + @boot_timeout_ms

    try do
      await_ready!(server, page_path, deadline)
    rescue
      error ->
        stop(server)
        reraise error, __STACKTRACE__
    end
  end

  @doc """
  Stops the server and everything in its process group, and returns :ok once its keeper has exited.
  Returns :timeout, with a warning printed, when the keeper is still there after 15 seconds.
  """
  @spec stop(t) :: :ok | :timeout
  def stop(server) do
    close_port(server.port)

    deadline = System.monotonic_time(:millisecond) + @stop_timeout_ms
    await_exit(server.os_pid, deadline)
  end

  # A port closes by itself when its program exits, which can happen at any moment.
  defp close_port(port) do
    Port.close(port)
  rescue
    ArgumentError -> true
  end

  # A throwaway secret, new for every server.
  defp secret_key_base do
    48
    |> :crypto.strong_rand_bytes()
    |> Base.encode64()
  end

  defp await_exit(os_pid, deadline) do
    {_output, status} =
      System.cmd("kill", ["-0", Integer.to_string(os_pid)], stderr_to_stdout: true)

    cond do
      status != 0 ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        IO.puts(:stderr, "the server keeper #{os_pid} didn't exit, stop it by hand")
        :timeout

      true ->
        Process.sleep(100)
        await_exit(os_pid, deadline)
    end
  end

  defp await_ready!(server, page_path, deadline) do
    port = server.port

    receive do
      {^port, {:exit_status, status}} ->
        raise "the server at #{server.url} exited with status #{status}, " <>
                "the end of #{server.log}:\n\n#{Shell.tail(server.log)}"
    after
      0 -> :ok
    end

    page_url =
      server.url
      |> URI.merge(page_path)
      |> URI.to_string()

    case :httpc.request(:get, {page_url, []}, [autoredirect: false, timeout: 2_000], []) do
      {:ok, {{_version, status, _reason}, _headers, _body}} when status in 200..399 ->
        server

      result ->
        if System.monotonic_time(:millisecond) > deadline do
          raise "the server at #{server.url} didn't answer within #{@boot_timeout_ms} ms, " <>
                  "last #{inspect(result, limit: 5)}, the end of #{server.log}:\n\n" <>
                  Shell.tail(server.log)
        end

        Process.sleep(@poll_interval_ms)
        await_ready!(server, page_path, deadline)
    end
  end
end
