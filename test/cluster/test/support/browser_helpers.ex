defmodule HologramClusterTests.BrowserHelpers do
  @moduledoc """
  Browser helpers for cluster tests: opening a page so that it's ready to be used, and choosing
  which peers serve the browser.
  """

  alias Hologram.Router
  alias HologramClusterTests.Proxy
  alias Wallaby.Browser

  @page_state_script """
  return [globalThis.Hologram?.['mountedPage'], globalThis.Hologram?.['sseConnected?']];
  """

  @poll_interval 100

  @doc """
  Routes the session's requests by `policy`, which takes the arguments `Proxy.register_policy/1`
  describes.

  The proxy has to be started first.
  """
  @spec put_routing_policy(Wallaby.Session.t(), (map, map -> pos_integer)) :: Wallaby.Session.t()
  def put_routing_policy(session, policy) do
    token = Proxy.register_policy(policy)

    # A cookie can only be set on a loaded origin.
    session
    |> Browser.visit("/external")
    |> Browser.set_cookie(Proxy.route_cookie(), token)
  end

  @doc """
  Visits the page and blocks until the client runtime has mounted it and opened its SSE stream, so
  that the first click can't come before the runtime listens for it.

  It takes a page module only: a visit to a path couldn't tell which page to wait for.
  """
  @spec visit(Wallaby.Session.t(), module) :: Wallaby.Session.t()
  def visit(session, page_module) when is_atom(page_module) do
    path = Router.Helpers.page_path(page_module)

    session
    |> Browser.visit(path)
    |> wait_for_page(page_module)
  end

  # Not the wait of Hologram.Test.FeatureHelpers, which also waits for the WebSocket: the proxy
  # doesn't forward it.
  defp wait_for_page(session, page_module) do
    mounted_page = inspect(page_module)

    result =
      Browser.retry(fn ->
        case session.driver.execute_script(session, @page_state_script) do
          {:ok, [^mounted_page, true]} ->
            {:ok, session}

          read ->
            # retry/1 loops without a pause.
            Process.sleep(@poll_interval)
            {:error, read}
        end
      end)

    case result do
      {:ok, session} ->
        session

      {:error, read} ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for #{mounted_page} to mount and open its SSE stream, " <>
                "the last read of [mounted page, SSE connected?] was #{inspect(read)}"
    end
  end
end
