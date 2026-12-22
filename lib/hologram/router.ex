defmodule Hologram.Router do
  @moduledoc false

  use Plug.Router

  alias Hologram.Controller
  alias Hologram.DB.Instance.Request
  alias Hologram.DB.Instance.Store
  alias Hologram.LiveReload
  alias Hologram.Migrator.DevNotice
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
    only_matching: ~w(chunk- data-model- page- runtime-)

  plug :match
  plug :dispatch

  # When Hologram is disabled (see `Hologram.enabled?/0`) its supervision tree -
  # including the page module resolver and asset registries that the routes
  # below depend on - is not started. Pass the connection straight through to
  # the next plug instead of attempting to serve a Hologram route and crashing.
  #
  # In a test run the process is bound to the request's test before anything else, so that the app's
  # own routes, which run after this in the same process, use the test's database too.
  @doc false
  @spec call(Plug.Conn.t(), Plug.opts()) :: Plug.Conn.t()
  def call(conn, opts) do
    if Hologram.enabled?() do
      case bind_to_test(conn) do
        {:ok, conn} -> super(conn, opts)
        {:ended, conn} -> refuse_ended(conn)
      end
    else
      conn
    end
  end

  post "/hologram/command" do
    maybe_await_model()

    if DevNotice.paused?() do
      DevNotice.refuse(conn)
    else
      Controller.handle_command_request(conn)
    end
  end

  # The dev database notice's routes, there in dev only. They read no data model: the run waits for
  # it in the controller, after the token check, and the status reads none.
  get "/hologram/dev/database" do
    if Hologram.env() == :dev do
      Controller.handle_dev_database_status_request(conn)
    else
      not_found(conn)
    end
  end

  post "/hologram/dev/database" do
    if Hologram.env() == :dev do
      Controller.handle_dev_database_run_request(conn)
    else
      not_found(conn)
    end
  end

  get "/hologram/identity-tag" do
    Controller.handle_identity_tag_request(conn)
  end

  post "/hologram/page/:module_str" do
    page_module = Module.safe_concat([module_str])

    # An error page is rendered only in place of an error response, never requested on its own.
    if error_page?(page_module) do
      not_found(conn)
    else
      maybe_await_model()

      # The notice document isn't a page, so the client loads it as a new document.
      if DevNotice.paused?() do
        DevNotice.send_document(conn)
      else
        Controller.handle_subsequent_page_request(conn, page_module)
      end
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

  post "/hologram/subscriptions" do
    Controller.handle_subscriptions_request(conn)
  end

  post "/hologram/sync" do
    Controller.handle_sync_request(conn)
  end

  get "/hologram/websocket" do
    conn
    |> WebSockAdapter.upgrade(Connection, conn, timeout: 60_000)
    |> halt()
  end

  post "/hologram/write" do
    Controller.handle_write_request(conn)
  end

  # A request for a path that is no page goes on to the app's own routes, which can read the data
  # model too. A page waits behind the notice while the dev database isn't in step.
  match _ do
    maybe_await_model()

    if page_module = PageModuleResolver.resolve(conn.request_path) do
      if DevNotice.paused?() do
        DevNotice.send_document(conn)
      else
        Controller.handle_initial_page_request(conn, page_module)
      end
    else
      conn
    end
  end

  defp bind_to_test(conn) do
    if Store.running?(), do: Request.bind(conn), else: {:ok, conn}
  end

  defp error_page?(page_module) do
    Code.ensure_loaded?(page_module) and
      function_exported?(page_module, :__error_statuses__, 0)
  end

  # In dev, a save holds the data model until its live reload pass has compiled it (see
  # Hologram.LiveReload.await_model/0). The requests that can read the model wait for that here,
  # before they open any transaction, rather than being refused by their first read of it. A write
  # request waits in the controller, once its body is read, since a save can come during the upload.
  defp maybe_await_model do
    if Hologram.env() == :dev, do: LiveReload.await_model()

    :ok
  end

  defp not_found(conn) do
    conn
    |> send_resp(404, "")
    |> halt()
  end

  # A browser left from a test that has ended.
  defp refuse_ended(conn) do
    conn
    |> send_resp(503, "The test this request was made for has ended")
    |> halt()
  end
end
