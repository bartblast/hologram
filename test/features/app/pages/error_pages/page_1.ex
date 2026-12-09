defmodule HologramFeatureTests.ErrorPages.Page1 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.ErrorPages.ErrorPage1
  alias HologramFeatureTests.ErrorPages.Page10
  alias HologramFeatureTests.ErrorPages.Page2
  alias HologramFeatureTests.ErrorPages.Page4
  alias HologramFeatureTests.ErrorPages.Page5
  alias HologramFeatureTests.ErrorPages.Page6
  alias HologramFeatureTests.ErrorPages.Page8
  alias HologramFeatureTests.ErrorPages.Page9

  route "/error-pages/1"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string, default: "navigation origin"

  # Where the navigation tests start, and where the history tests log in and out.
  #
  # The inline script counts its own runs, which is how the tests tell a client-side navigation
  # from a document load: a load runs it again and resets the count.
  def template do
    ~HOLO"""
    <h1>Error Pages / Page 1</h1>

    <p>
      <Link to={Page2}>Forbidden link</Link>
      <Link to={Page4, id: 2}>Not found link</Link>
      <Link to={Page5}>Redirecting link</Link>
      <Link to={Page6}>Login required link</Link>
      <Link to={Page9}>Raising in init link</Link>
      <Link to={Page8}>Raising in middleware link</Link>
      <Link to={Page10}>Raising in template link</Link>
    </p>

    <p>
      <button $click="put_forbidden_page">Put forbidden page</button>
      <button $click="put_not_found_page">Put not found page</button>
      <button $click="build_error_page_path">Build error page path</button>
      <button $click="put_result">Run action</button>
      <button $click={command: :log_in}>Log in</button>
      <button $click={command: :log_out}>Log out</button>
    </p>

    <p>
      Result: <strong id="result">{@result}</strong>
    </p>

    <script>
      {%raw}
        window.__documentLoads = (window.__documentLoads || 0) + 1;
      {/raw}
    </script>
    """
  end

  def action(:build_error_page_path, _params, component) do
    put_state(component, :result, page_path(ErrorPage1))
  end

  def action(:put_forbidden_page, _params, component) do
    put_page(component, Page2)
  end

  def action(:put_not_found_page, _params, component) do
    put_page(component, Page4, id: 2)
  end

  def action(:put_login_result, params, component) do
    put_state(component, :result, params.result)
  end

  def action(:put_result, _params, component) do
    put_state(component, :result, "action ran on page 1")
  end

  def command(:log_in, _params, server) do
    server
    |> put_user_id("alice")
    |> put_action(:put_login_result, result: "logged in")
  end

  def command(:log_out, _params, server) do
    server
    |> delete_user_id()
    |> put_action(:put_login_result, result: "logged out")
  end
end
