defmodule HologramPagesBenchmark.ServerTest do
  use ExUnit.Case, async: true

  alias HologramPagesBenchmark.Server

  @moduletag :tmp_dir

  # An app whose phx.server task answers 200 at /benchmark and 404 anywhere else.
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
          {:ok, {:http_request, :GET, {:abs_path, "/benchmark"}, _version}} -> "200 OK"
          _other -> "404 Not Found"
        end

      :gen_tcp.send(socket, ["HTTP/1.1 ", status, "\\r\\ncontent-length: 0\\r\\nconnection: close\\r\\n\\r\\n"])
      :gen_tcp.close(socket)
      accept(listener)
    end
  end
  """

  # A port nothing listens on.
  defp free_port do
    {:ok, socket} = :gen_tcp.listen(0, [])
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)

    port
  end

  test "start!/5 waits for the given page, so the app needs no home page", %{tmp_dir: tmp_dir} do
    {:ok, _apps} = Application.ensure_all_started(:inets)

    tmp_dir
    |> Path.join("mix.exs")
    |> File.write!(@mix_exs)

    port = free_port()
    log = Path.join(tmp_dir, "server.log")

    server = Server.start!(tmp_dir, port, "/benchmark", log, [])
    on_exit(fn -> Server.stop(server) end)

    assert server.url == "http://127.0.0.1:#{port}"
  end
end
