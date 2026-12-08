defmodule Hologram.Test.FeatureHelpers do
  @moduledoc false

  # This is not public API yet - it is consumed by the Hologram feature tests
  # and umbrella tests apps.
  # TODO: consider promoting to public API (docs, stable surface), so that
  # client apps can use these helpers in their own Wallaby suites.

  # Wallaby is not a Hologram dependency - client apps that use these helpers
  # bring their own. This lets the module compile without Wallaby present.
  @compile {:no_warn_undefined,
            [Wallaby.Browser, Wallaby.ExpectationNotMetError, Wallaby.Feature.Utils]}

  alias Hologram.Router
  alias Hologram.Test.BrowserSession
  alias Wallaby.Browser
  alias Wallaby.Feature.Utils

  @doc """
  Asserts that the session has navigated to the given page: blocks until the
  current path and the page's query params match the page's path, the
  Hologram client runtime has mounted the page, and its server connections are
  established. Query params the page doesn't declare are ignored, and so are
  empty ones and ones equal to their default, the way the server reads them.

  ## Options

    * `:debug` - when true, prints the mounted vs expected page and the client
      logs on each mounting poll. Defaults to false.
  """
  @spec assert_page(struct, module, keyword, keyword) :: struct
  def assert_page(session, page_module, params \\ [], opts \\ []) do
    path = Router.Helpers.page_path(page_module, params)

    session
    |> wait_for_path(page_module, path)
    |> wait_for_page_mounting(page_module, opts)
    |> wait_for_ws_connection()
    |> wait_for_sse_connection()
  end

  @doc """
  Blocks until the gate `hold_sync_frames/2` armed is holding at least one frame.

  With `only: :all` that is the moment the fill has delivered everything before the marker saying
  the client holds everything - the marker comes last - so a test can act on what the narrower
  markers alone made true.
  """
  @spec await_held_sync_frame(struct, non_neg_integer) :: struct
  def await_held_sync_frame(session, attempts_left \\ 100)

  def await_held_sync_frame(_session, 0) do
    raise Wallaby.ExpectationNotMetError, "Timed out waiting for the sync gate to hold a frame"
  end

  def await_held_sync_frame(session, attempts_left) do
    script = "return globalThis.__hologramSyncGate?.parked.length ?? 0;"

    Browser.execute_script(session, script, [], fn held ->
      if held > 0 do
        :ok
      else
        Process.sleep(50)
        await_held_sync_frame(session, attempts_left - 1)
      end
    end)
  end

  @doc """
  Blocks until the client holds the given number of write batches waiting to ship.

  The point a test can act on after releasing held write traffic: zero pending batches means
  every batch has been answered, so what is on screen is what the answers left there.
  """
  @spec await_pending_writes(struct, non_neg_integer, non_neg_integer) :: struct
  def await_pending_writes(session, count, attempts_left \\ 100)

  def await_pending_writes(session, count, 0) do
    callback = fn pending ->
      raise Wallaby.ExpectationNotMetError,
            "Timed out waiting for #{count} pending write batches, the client holds #{inspect(pending)}"
    end

    Browser.execute_script(session, pending_writes_script(), [], callback)
  end

  def await_pending_writes(session, count, attempts_left) do
    callback = fn pending ->
      if pending == count do
        :ok
      else
        Process.sleep(50)
        await_pending_writes(session, count, attempts_left - 1)
      end
    end

    Browser.execute_script(session, pending_writes_script(), [], callback)
  end

  @doc """
  Closes the tab the session is looking at and focuses `handle`, returning the `session`.

  A session drives one tab at a time, so closing the current one leaves it pointing at nothing -
  the handle to move to is passed in rather than guessed.
  """
  @spec close_tab(struct, String.t()) :: struct
  def close_tab(session, handle) do
    Browser.close_window(session)

    focus_tab(session, handle)
  end

  @doc """
  Points the session at the tab named by `handle` and returns the `session`.
  """
  @spec focus_tab(struct, String.t()) :: struct
  def focus_tab(session, handle) do
    Browser.focus_window(session, handle)
  end

  @doc """
  Holds every row a sync fill delivers, and the marker that ends it, until `release_sync_frames/1`.

  What it buys a test: the window between a client being told to start over and its replacement
  rows arriving. That window is milliseconds in the wild, so nothing a browser test does lands
  inside it on its own - and it is where the rows a client keeps on screen are the only rows it
  has.

  The starting-over frame itself is NOT held, so a test can wait for the client to report that it
  holds no place any more and know it is inside the window.

  With `only: :all`, only the marker saying the client holds everything is held, and every row and
  every narrower marker before it goes through. What that buys a test: a fill that has delivered all
  it will, with the client still told nothing is complete beyond what the narrower markers said.
  The server sends that marker last, so once it is held (see `await_held_sync_frame/1`) everything
  before it has been applied. Rows and markers arriving after it are held behind it, in order: a
  frame carrying a later place would otherwise be overwritten by the marker's older one on release.

  Only the tab leading its group has a stream of its own to hold - the others are handed frames by
  the leader - so a test with several tabs arms and awaits in the leading one.

  Wraps the `EventSource` constructor, so it must be called BEFORE the stream it means to hold is
  opened. A client opens a fresh one whenever it reconnects, which is what makes this usable in
  the middle of a test: hold, then provoke the disconnect. Calling it again arms the gate again,
  with the options of the new call, and drops whatever it still holds - release first to keep it.
  """
  @spec hold_sync_frames(struct, keyword) :: struct
  def hold_sync_frames(session, opts \\ []) do
    only =
      case Keyword.get(opts, :only) do
        nil -> nil
        :all -> "all"
      end

    script = """
    (() => {
      const only = arguments[0];
      const held = globalThis.__hologramSyncGate;

      if (held) {
        held.only = only;
        held.open = false;
        held.parked = [];

        return;
      }

      const gate = {native: globalThis.EventSource, only, open: false, parked: []};

      globalThis.__hologramSyncGate = gate;

      gate.release = () => {
        gate.open = true;

        const parked = gate.parked;
        gate.parked = [];

        for (const [listener, event] of parked) {
          listener(event);
        }
      };

      // Read per event rather than when the listener is wrapped, so arming the gate again changes
      // what an open stream's listeners hold.
      const holds = (type, event) => {
        if (gate.only === "all" && gate.parked.length === 0) {
          return type === "synced" && JSON.parse(event.data).scope === "all";
        }

        return type === "sync_deltas" || type === "synced";
      };

      globalThis.EventSource = class extends gate.native {
        addEventListener(type, listener, ...rest) {
          const holdable = type === "sync_deltas" || type === "synced";

          const wrapped = holdable
            ? (event) => {
                if (gate.open || !holds(type, event)) {
                  listener(event);
                } else {
                  gate.parked.push([listener, event]);
                }
              }
            : listener;

          return super.addEventListener(type, wrapped, ...rest);
        }
      };
    })();\
    """

    Browser.execute_script(session, script, [only])
  end

  @doc """
  Holds every write request the page makes AFTER it is sent, parking its answer until
  `release_writes/1`.

  What it buys a test: the server applies the batch and its effects reach the stream, so the
  frame carrying this client's own write lands while the batch is still pending. That ordering
  happens on its own in the wild and never reliably in a test.
  """
  @spec hold_write_answers(struct) :: struct
  def hold_write_answers(session) do
    hold_writes(session, "answers")
  end

  @doc """
  Holds every write request the page makes BEFORE it is sent, until `release_writes/1`.

  What it buys a test: a write made elsewhere reaches the server first, so the browser meets a
  newer value under a write of its own that nobody has ruled on yet.
  """
  @spec hold_write_requests(struct) :: struct
  def hold_write_requests(session) do
    hold_writes(session, "requests")
  end

  @doc """
  Opens `page_module` in a second tab of the same browser, points the session at it, and blocks
  until the Hologram client runtime has mounted it and established its server connections.

  A second Wallaby SESSION is a second browser: its own profile, its own stored data, its own
  locks. A second TAB is what a person opens, and the only way to reach anything a browser shares
  between them - the local database, the queue of writes waiting to go out, and the tab that
  speaks to the server for the rest.

  Answers the `session`, now driving the new tab. `tab_handle/1` taken before the call is what
  goes back to the first one.
  """
  @spec open_tab(struct, module, keyword) :: struct
  def open_tab(session, page_module, params \\ []) do
    path = Router.Helpers.page_path(page_module, params)

    known =
      session
      |> Browser.window_handles()
      |> MapSet.new()

    Browser.execute_script(session, "window.open(arguments[0]);", [path])

    session
    |> focus_tab(wait_for_new_tab(session, known))
    |> wait_for_page_mounting(page_module, [])
    |> wait_for_ws_connection()
    |> wait_for_sse_connection()
  end

  @doc """
  Releases whatever `hold_sync_frames/1` is holding, in the order it arrived.

  Does nothing when nothing is held, and nothing again when called twice - a released gate stays
  released, so a test may release without tracking whether it has.
  """
  @spec release_sync_frames(struct) :: struct
  def release_sync_frames(session) do
    Browser.execute_script(session, "globalThis.__hologramSyncGate?.release();")
  end

  @doc """
  Releases whatever `hold_write_answers/1` or `hold_write_requests/1` is holding.

  Does nothing when nothing is held, and nothing again when called twice - a resolved gate stays
  resolved, so a test may release without tracking whether it has.
  """
  @spec release_writes(struct) :: struct
  def release_writes(session) do
    Browser.execute_script(session, "globalThis.__hologramWriteGate?.release();")
  end

  @doc """
  Starts the Wallaby sessions the test registered through the `@sessions`
  attribute and returns them as the test's setup context.

  The registered value is either a count or per-session options. Sessions carry
  the test's ownership metadata, so a session's requests reach the same
  checked-out state the test holds. A `:create_session_fn` in the context, like the
  one of `Hologram.Test.E2ECase`, creates them.

  Without one, a session start that gets no answer is retried. The test's exit waits for
  Wallaby to end its sessions, restarting a session store stuck on a browser that
  stopped answering, so it doesn't fail the tests after it.
  """
  @spec start_sessions(map) :: keyword
  def start_sessions(context) do
    test_pid = self()
    ExUnit.Callbacks.on_exit(fn -> BrowserSession.await_teardown(test_pid) end)

    metadata = Utils.maybe_checkout_repos(context[:async])

    start_session_opts =
      Utils.put_create_session_fn(
        [metadata: metadata],
        context[:create_session_fn] || (&BrowserSession.create_session/2)
      )

    context
    |> get_in([:registered, :sessions])
    |> Utils.sessions_iterable()
    |> Enum.map(fn
      opts when is_list(opts) -> Utils.start_session(opts, start_session_opts)
      count when is_number(count) -> Utils.start_session([], start_session_opts)
    end)
    |> Utils.build_setup_return()
  end

  @doc """
  Returns the handle of the tab the session is looking at, so it can be returned to later.
  """
  @spec tab_handle(struct) :: String.t()
  def tab_handle(session) do
    Browser.window_handle(session)
  end

  @doc """
  Visits the given path or URL in the session, without waiting for any
  Hologram page mounting or server connections.
  """
  @spec visit(struct, String.t()) :: struct
  def visit(session, path_or_url) when is_binary(path_or_url) do
    Browser.visit(session, path_or_url)
  end

  @doc """
  Visits the page in the session and blocks until the Hologram client runtime
  has mounted it and established its server connections, so that subsequent
  interactions can't race the runtime's event listener attachment.
  """
  @spec visit(struct, module, keyword) :: struct
  def visit(session, page_module, params \\ []) do
    path = Router.Helpers.page_path(page_module, params)

    session
    |> Browser.visit(path)
    |> wait_for_page_mounting(page_module, [])
    |> wait_for_ws_connection()
    |> wait_for_sse_connection()
  end

  defp current_time do
    :erlang.monotonic_time(:milli_seconds)
  end

  # One wrapper around fetch, installed once and re-armed on every call, so a test may hold, release
  # and hold again. Only the write endpoint is parked - the page's own requests, the SSE
  # handshake and every command go straight through, or holding a write would freeze the page.
  #
  # The abort race is not decoration: the sender gives a write request 30 seconds
  # (`Config.writeTimeoutMs`) plus time to upload its body, and aborts it through the signal it
  # passes here. A parked request that ignored the signal would wait on the gate forever, and the
  # queue behind it with it - the test would then be holding something the browser had already given
  # up on.
  #
  # fetch is bound to the global, because calling it as a method of anything else is an illegal
  # invocation in a browser.
  defp hold_writes(session, mode) do
    script = """
    (() => {
      const held = globalThis.__hologramWriteGate;

      if (held) {
        held.mode = "#{mode}";

        held.gate = new Promise((resolve) => {
          held.release = resolve;
        });

        return;
      }

      const gate = {mode: "#{mode}", real: globalThis.fetch.bind(globalThis)};

      gate.gate = new Promise((resolve) => {
        gate.release = resolve;
      });

      globalThis.__hologramWriteGate = gate;

      globalThis.fetch = (url, opts = {}) => {
        if (typeof url !== "string" || !url.endsWith("/hologram/write")) {
          return gate.real(url, opts);
        }

        const aborted = new Promise((_resolve, reject) => {
          const abort = () => reject(new DOMException("aborted", "AbortError"));

          if (opts.signal?.aborted) {
            abort();
          }

          opts.signal?.addEventListener("abort", abort);
        });

        const sent =
          gate.mode === "requests"
            ? gate.gate.then(() => gate.real(url, opts))
            : gate.real(url, opts).then((response) => gate.gate.then(() => response));

        return Promise.race([sent, aborted]);
      };
    })();\
    """

    Browser.execute_script(session, script)
  end

  # Read at runtime (not compile time) so that the client app's Wallaby config
  # is honored - this module is compiled as part of the Hologram dependency,
  # before the client app's config exists.
  defp max_wait_time do
    Application.get_env(:wallaby, :max_wait_time, 3_000)
  end

  defp maybe_print_page_mounting_debug_info(session, opts, mounted_page, expected_page) do
    if opts[:debug] do
      # credo:disable-for-lines:2 Credo.Check.Refactor.IoPuts
      IO.puts("----------")
      IO.puts("mounted page: #{inspect(mounted_page)}, expected page: #{inspect(expected_page)}")

      print_client_logs(session)
    end
  end

  # Answers null rather than zero for a page whose runtime has not attached the window yet, so a
  # wait for zero pending batches keeps waiting instead of passing before the client can write.
  defp pending_writes_script do
    "return globalThis.Hologram?.['writes']?.pendingCount() ?? null;"
  end

  defp print_client_logs(session) do
    script = "return sessionStorage.getItem('hologram_logs');"

    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    Browser.execute_script(session, script, [], &IO.inspect/1)
  end

  # The path, and the query params the server would read: declared, not empty, and not equal to
  # their default.
  defp page_location(url, query_param_defaults) do
    uri = URI.parse(url)

    query_params =
      (uri.query || "")
      |> URI.decode_query()
      |> Map.filter(fn {name, value} ->
        Map.has_key?(query_param_defaults, name) and value != "" and
          value != query_param_defaults[name]
      end)

    {uri.path, query_params}
  end

  # Maps the name of each param the route doesn't name to its default as text, or nil without one.
  defp query_param_defaults(page_module) do
    route_param_names = Router.Helpers.route_param_names(page_module.__route__())

    for {name, _type, opts} <- page_module.__params__(),
        name not in route_param_names,
        into: %{} do
      {Atom.to_string(name), default_as_text(opts)}
    end
  end

  defp default_as_text(opts) do
    case Keyword.get(opts, :default) do
      nil -> nil
      default -> to_string(default)
    end
  end

  defp raise_page_mounting_timeout(session, expected_page, mounted_page) do
    Browser.execute_script(session, "return document.body.innerText;", [], fn page_text ->
      page_text_start = String.slice(page_text, 0, 500)

      raise Wallaby.ExpectationNotMetError,
            "Timed out waiting for page mounting, expected #{inspect(expected_page)}, " <>
              "mounted #{inspect(mounted_page)}, page text: #{inspect(page_text_start)}"
    end)
  end

  defp timed_out?(start_time) do
    current_time() - start_time > max_wait_time()
  end

  # The handle a window.open() produced, which the browser reports when it feels like it - so this
  # waits for a handle that was not there before rather than assuming the last one is new.
  defp wait_for_new_tab(session, known, start_time \\ nil) do
    start_time = start_time || current_time()

    opened =
      session
      |> Browser.window_handles()
      |> Enum.find(&(!MapSet.member?(known, &1)))

    cond do
      opened ->
        opened

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError, "Timed out waiting for a second tab to open"

      true ->
        :timer.sleep(50)
        wait_for_new_tab(session, known, start_time)
    end
  end

  defp wait_for_page_mounting(session, expected_page, opts, start_time \\ nil) do
    start_time = start_time || current_time()

    callback = fn mounted_page ->
      cond do
        mounted_page == inspect(expected_page) ->
          :ok

        timed_out?(start_time) ->
          raise_page_mounting_timeout(session, expected_page, mounted_page)

        true ->
          maybe_print_page_mounting_debug_info(session, opts, mounted_page, expected_page)
          :timer.sleep(100)
          wait_for_page_mounting(session, expected_page, opts, start_time)
      end
    end

    script = "return globalThis.Hologram?.['mountedPage'];"

    Browser.execute_script(session, script, [], callback)
  end

  # Wallaby's current_path/1 drops the query string, which page_path/2 writes for query params,
  # so the current URL is read whole.
  defp wait_for_path(session, page_module, path, start_time \\ nil) do
    start_time = start_time || current_time()
    query_param_defaults = query_param_defaults(page_module)
    current_url = Browser.current_url(session)

    cond do
      page_location(current_url, query_param_defaults) ==
          page_location(path, query_param_defaults) ->
        session

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for path #{path}, current URL is #{current_url}"

      true ->
        :timer.sleep(100)
        wait_for_path(session, page_module, path, start_time)
    end
  end

  defp wait_for_sse_connection(session, start_time \\ nil) do
    start_time = start_time || current_time()

    callback = fn connected? ->
      cond do
        connected? ->
          :ok

        timed_out?(start_time) ->
          raise Wallaby.ExpectationNotMetError, "Timed out waiting for SSE connection"

        true ->
          :timer.sleep(100)
          wait_for_sse_connection(session, start_time)
      end
    end

    script = "return globalThis.Hologram?.['sseConnected?'];"

    Browser.execute_script(session, script, [], callback)
  end

  defp wait_for_ws_connection(session, start_time \\ nil) do
    start_time = start_time || current_time()

    callback = fn connected? ->
      cond do
        connected? ->
          :ok

        timed_out?(start_time) ->
          raise Wallaby.ExpectationNotMetError, "Timed out waiting for WebSocket connection"

        true ->
          :timer.sleep(100)
          wait_for_ws_connection(session, start_time)
      end
    end

    script = "return globalThis.Hologram?.['wsConnected?'];"

    Browser.execute_script(session, script, [], callback)
  end
end
