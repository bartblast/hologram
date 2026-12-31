defmodule Hologram.Router do
  @moduledoc false

  use Plug.Router

  alias Hologram.Assets.PathRegistry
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

  # No cache-control options, so a copy gets the headers a Plug.Static the app sets up sends by
  # default.
  @root_copy_opts Plug.Static.init(
                    at: "/",
                    from: {PathRegistry, :app_static_dir, []},
                    gzip: true
                  )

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

  # Answers a request for a bundle a live reload replaced. It reloads only while the document loads,
  # since a script missing then can keep the page from mounting. Once it has loaded, only the runtime
  # adds scripts, and it takes one that ran without announcing itself as failed (see
  # ScriptRegistry.markFailedUnlessAnnounced in assets/js/script_registry.mjs), as it does a 404.
  @reload_script ~s|if (document.readyState !== "complete") location.reload();|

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
    Controller.handle_command_request(conn)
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

  # Where the client of an earlier release asks for a page, by its module. Refused, since the page run
  # here might not be the one the router gives the visited address to. The client then loads that
  # address as a new document.
  post "/hologram/page/:_module_str" do
    refuse_page_request(conn, 409)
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
  # model too. A page waits behind the notice while the dev database isn't in step, and the notice
  # document isn't a page, so the client that asked for one loads it as a new document.
  #
  # The client's own request for a page is a POST to the page's address, told from others by a header,
  # which another site's form can't send. For a path that is no page it stops here, since the app can
  # have a POST route there, which following a link must not run.
  #
  # The digested copy of a file at the root of the app's static dir, such as favicon-<md5>.ico, is
  # served here: asset_path/1 links it, but the app's Plug.Static lists the root files by their plain
  # names and passes a request for the copy on. A copy gone from the disk is handled as any other path.
  #
  # In dev, a script of a page that asks for a bundle a live reload replaced is answered here too (see
  # maybe_reload_replaced_bundle/1). It reads no data model, so it doesn't wait for one.
  match _ do
    conn =
      conn
      |> maybe_serve_root_copy()
      |> maybe_reload_replaced_bundle()

    if conn.halted do
      conn
    else
      maybe_await_model()

      page_module = PageModuleResolver.resolve(conn.request_path)
      client_page_request? = client_page_request?(conn)

      cond do
        !page_module and client_page_request? ->
          refuse_page_request(conn, 404)

        !page_module ->
          conn

        DevNotice.paused?() ->
          DevNotice.send_document(conn)

        client_page_request? ->
          Controller.handle_subsequent_page_request(conn, page_module)

        true ->
          Controller.handle_initial_page_request(conn, page_module)
      end
    end
  end

  defp bind_to_test(conn) do
    if Store.running?(), do: Request.bind(conn), else: {:ok, conn}
  end

  defp client_page_request?(conn) do
    conn.method == "POST" and
      Plug.Conn.get_req_header(conn, "hologram-page-request") == ["true"]
  end

  # In dev, a save holds the data model until its live reload pass has compiled it (see
  # Hologram.LiveReload.await_model/0). The requests that can read the model wait for that here,
  # before they open any transaction, rather than being refused by their first read of it. A command
  # or a write request waits in the controller, once its body is read, since a save can come during the
  # upload.
  defp maybe_await_model do
    if Hologram.env() == :dev, do: LiveReload.await_model()

    :ok
  end

  # In dev, a live reload deletes the bundles it replaced, and a document rendered before that can ask
  # for one afterwards. A document missing one of its scripts never mounts, so it opens no stream to be
  # told to reload through. The script it gets in place of the bundle reloads it instead.
  defp maybe_reload_replaced_bundle(conn) do
    if not conn.halted and Hologram.env() == :dev and replaced_bundle_request?(conn) do
      conn
      |> put_resp_content_type("text/javascript")
      |> put_resp_header("cache-control", "no-store")
      |> send_resp(200, @reload_script)
      |> halt()
    else
      conn
    end
  end

  defp maybe_serve_root_copy(conn) do
    if root_copy_request?(conn), do: Plug.Static.call(conn, @root_copy_opts), else: conn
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

  # Answers a client's page request with no page. Never cached, since the address can be a page's later.
  defp refuse_page_request(conn, status) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(status, "")
    |> halt()
  end

  # The file name is decoded, since a page module's name can hold non-ASCII letters.
  defp replaced_bundle_request?(%{method: "GET", path_info: ["hologram", segment]}) do
    segment
    |> URI.decode()
    |> LiveReload.replaced_bundle?()
  end

  defp replaced_bundle_request?(_conn), do: false

  # The path is decoded to match a file name. The router has decoded it once to match the route, so
  # a malformed percent-encoding was already refused.
  defp root_copy_request?(%{method: method, path_info: [segment]}) when method in ~w(GET HEAD) do
    segment
    |> URI.decode()
    |> PathRegistry.root_copy?()
  end

  defp root_copy_request?(_conn), do: false
end
