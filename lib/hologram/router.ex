defmodule Hologram.Router do
  @moduledoc false

  use Plug.Router

  alias Hologram.Controller
  alias Hologram.Realtime.SSE
  alias Hologram.Router.PageModuleResolver
  alias Hologram.Runtime.Connection
  alias Hologram.Runtime.PlugConnUtils
  alias Hologram.Runtime.Session

  # The bundles, from the dir the compiler writes them to (see `Hologram.Reflection.bundles_dir/0`),
  # which is Hologram's own static dir in the build dir of the env at hand. Only the bundles' names
  # are looked up on disk, so the other /hologram/ routes skip the file check. A bundle's name
  # carries the hash of its content, so a browser keeps it for good once it has it, and gets the
  # gzip copy the compiler writes next to it when it accepts gzip.
  plug Plug.Static,
    at: "/hologram",
    cache_control_for_etags: "public, max-age=31536000, immutable",
    from: {:hologram, "priv/static"},
    gzip: true,
    only_matching: ~w(chunk- page- runtime-)

  plug :match
  plug :dispatch

  # When Hologram is disabled (see `Hologram.enabled?/0`) its supervision tree -
  # including the page module resolver and asset registries that the routes
  # below depend on - is not started. Pass the connection straight through to
  # the next plug instead of attempting to serve a Hologram route and crashing.
  @doc false
  @spec call(Plug.Conn.t(), Plug.opts()) :: Plug.Conn.t()
  def call(conn, opts) do
    if Hologram.enabled?() do
      super(conn, opts)
    else
      conn
    end
  end

  post "/hologram/command" do
    Controller.handle_command_request(conn)
  end

  get "/hologram/identity-tag" do
    Controller.handle_identity_tag_request(conn)
  end

  post "/hologram/page/:module_str" do
    page_module = Module.safe_concat([module_str])

    # An error page is rendered only in place of an error response, never requested on its own.
    if error_page?(page_module) do
      conn
      |> send_resp(404, "")
      |> halt()
    else
      Controller.handle_subsequent_page_request(conn, page_module)
    end
  end

  get "/hologram/ping" do
    Controller.handle_ping_request(conn)
  end

  get "/hologram/sse" do
    conn = PlugConnUtils.init_conn(conn)

    case Session.get_session_id(conn) do
      nil ->
        conn
        |> send_resp(401, "Unauthorized")
        |> halt()

      _session_id ->
        conn
        |> SSE.stream()
        |> halt()
    end
  end

  post "/hologram/sse/handshake" do
    Controller.handle_sse_handshake_request(conn)
  end

  get "/hologram/websocket" do
    conn
    |> WebSockAdapter.upgrade(Connection, conn, timeout: 60_000)
    |> halt()
  end

  match _ do
    if page_module = PageModuleResolver.resolve(conn.request_path) do
      Controller.handle_initial_page_request(conn, page_module)
    else
      conn
    end
  end

  defp error_page?(page_module) do
    Code.ensure_loaded?(page_module) and
      function_exported?(page_module, :__error_statuses__, 0)
  end
end
