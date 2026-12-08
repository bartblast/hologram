defmodule Hologram.Test.FeatureHelpers do
  @moduledoc false

  # This is not public API yet - it is consumed by the Hologram feature tests
  # and umbrella tests apps.
  # TODO: consider promoting to public API (docs, stable surface), so that
  # client apps can use these helpers in their own Wallaby suites.

  # Wallaby is not a Hologram dependency - client apps that use these helpers
  # bring their own. This lets the module compile without Wallaby present.
  @compile {:no_warn_undefined, [Wallaby.Browser, Wallaby.ExpectationNotMetError]}

  alias Hologram.Router
  alias Wallaby.Browser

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
