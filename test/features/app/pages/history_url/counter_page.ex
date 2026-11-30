defmodule HologramFeatureTests.HistoryUrl.CounterPage do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.HistoryUrl.BackBeforeRuntimePage
  alias HologramFeatureTests.HistoryUrl.BackBeforeSocketPage
  alias HologramFeatureTests.HistoryUrl.OtherPage

  route "/history-url/counter"

  layout HologramFeatureTests.Components.DefaultLayout

  middleware :no_store
  middleware :redirect_when_asked

  state :count, :integer

  @doc """
  Returns the name of the cookie that makes the page redirect to the other page.
  """
  @spec redirect_cookie() :: String.t()
  def redirect_cookie, do: "history_url_redirect"

  # The document isn't kept in the browser's HTTP cache, so a Back that loads it asks the server.
  def no_store(server, _opts) do
    put_response_header(server, "cache-control", "no-store")
  end

  def redirect_when_asked(server, _opts) do
    if get_cookie(server, redirect_cookie()) do
      put_redirect(server, OtherPage)
    else
      server
    end
  end

  def init(_params, component, _server) do
    put_state(component, :count, 0)
  end

  # The count is state only the page holds: Back shows it only by restoring the page as it was
  # left.
  def template do
    ~HOLO"""
    <h1>History URL / Counter Page</h1>
    <p>Count: <strong id="count">{@count}</strong></p>
    <p>
      <button $click="increment">Increment</button>
      <Link to={OtherPage}>Other page link</Link>
      <Link to={BackBeforeRuntimePage}>Back before runtime link</Link>
      <Link to={BackBeforeSocketPage}>Back before socket link</Link>
      <a href="/external">External link</a>
    </p>
    """
  end

  def action(:increment, _params, component) do
    put_state(component, :count, component.state.count + 1)
  end
end
