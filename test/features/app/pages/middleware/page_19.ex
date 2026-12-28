defmodule HologramFeatureTests.Middleware.Page19 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Middleware.Page20
  alias HologramFeatureTests.Middleware.Page21
  alias HologramFeatureTests.Middleware.Page22

  route "/middleware/19"

  layout HologramFeatureTests.Components.DefaultLayout

  # Where the page URL tests navigate from, so that the client asks the server for the page.
  def template do
    ~HOLO"""
    <h1>Middleware / Page 19</h1>

    <Link to={Page20, a: 1, b: "my value"}>Page link</Link>
    <Link to={Page21}>Redirecting link</Link>
    <Link to={Page22, section: "stats"}>Clashing link</Link>

    <button id="put_page" $click="put_page_20">put page</button>

    <p id="result">navigation origin</p>
    """
  end

  def action(:put_page_20, _params, component) do
    put_page(component, Page20, a: 1, b: "my value")
  end
end
