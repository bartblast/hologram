defmodule HologramPagesBenchmark.ServerTest do
  use ExUnit.Case, async: true

  alias HologramPagesBenchmark.Server

  @moduletag :tmp_dir

  # An app whose phx.server task answers 404, and 200 at /benchmark once its folder has a file named
  # ready. Until then a request for it leaves a file named asked.
  @mix_exs """
  defmodule FakeApp.MixProject do
    use Mix.Project

    def project do
      [aliases: ["phx.server": &serve/1], app: :fake_app, version: "0.1.0"]
    end

    defp serve(_args) do
      port = String.to_integer(System.fetch_env!("PORT"))
      opts = [:binary, active: false, packet: :http_bin, reuseaddr: true]
      {:ok, listener} = :gen_tcp.listen(port, opts)
      accept(listener)
    end

    defp accept(listener) do
      {:ok, socket} = :gen_tcp.accept(listener)

      status =
        case :gen_tcp.recv(socket, 0) do
          {:ok, {:http_request, :GET, {:abs_path, "/benchmark"}, _version}} -> benchmark_status()
          _other -> "404 Not Found"
        end

      :gen_tcp.send(socket, ["HTTP/1.1 ", status, "\\r\\ncontent-length: 0\\r\\nconnection: close\\r\\n\\r\\n"])
      :gen_tcp.close(socket)
      accept(listener)
    end

    defp benchmark_status do
      if File.exists?("ready") do
        "200 OK"
      else
        File.touch!("asked")
        "404 Not Found"
      end
    end
  end
  """

  defp await_file(path, attempts \\ 300) do
    cond do
      File.exists?(path) ->
        :ok

      attempts == 0 ->
        flunk("no file at #{path} within 30 seconds")

      true ->
        Process.sleep(100)
        await_file(path, attempts - 1)
    end
  end

  # A port nothing listens on.
  defp free_port do
    {:ok, socket} = :gen_tcp.listen(0, [])
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)

    port
  end

  test "start!/5 returns once the given page answers, so the app needs no home page", %{
    tmp_dir: tmp_dir
  } do
    {:ok, _apps} = Application.ensure_all_started(:inets)

    tmp_dir
    |> Path.join("mix.exs")
    |> File.write!(@mix_exs)

    port = free_port()
    log = Path.join(tmp_dir, "server.log")

    # The server stops with the task, which owns its port.
    task =
      Task.async(fn ->
        server = Server.start!(tmp_dir, port, "/benchmark", log, [])
        Server.stop(server)

        server
      end)

    tmp_dir
    |> Path.join("asked")
    |> await_file()

    refute Task.yield(task, 1_000)

    tmp_dir
    |> Path.join("ready")
    |> File.touch!()

    server = Task.await(task, 30_000)

    assert server.url == "http://127.0.0.1:#{port}"
  end

  test "stop/1 stops a server whose port has closed" do
    port = Port.open({:spawn_executable, "/bin/cat"}, [])
    {:os_pid, os_pid} = Port.info(port, :os_pid)
    Port.close(port)

    server = %Server{log: "server.log", os_pid: os_pid, port: port, url: "http://127.0.0.1:1"}

    assert Server.stop(server) == :ok
  end
end
