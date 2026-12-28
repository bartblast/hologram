defmodule HologramFeatureTests.Middleware.Page19 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Middleware.Page20
  alias HologramFeatureTests.Middleware.Page21

  route "/middleware/19"

  layout HologramFeatureTests.Components.DefaultLayout

  # Where the page URL tests navigate from, so that the server is asked for the page by its module
  # rather than by its URL.
  def template do
    ~HOLO"""
    <h1>Middleware / Page 19</h1>

    <Link to={Page20, a: 1, b: "my value"}>Page link</Link>
    <Link to={Page21}>Redirecting link</Link>

    <button id="put_page" $click="put_page_20">put page</button>

    <p id="result">navigation origin</p>
    """
  end

  def action(:put_page_20, _params, component) do
    put_page(component, Page20, a: 1, b: "my value")
  end
end
