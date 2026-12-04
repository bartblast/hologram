defmodule HologramFeatureTests.Middleware.Page14 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Middleware.Page12
  alias HologramFeatureTests.Middleware.Page15

  route "/middleware/14"

  layout HologramFeatureTests.Components.DefaultLayout

  # Where the route params tests navigate from, so that the middleware runs on a client-side
  # navigation, where the request path holds the page module instead of the route params.
  def template do
    ~HOLO"""
    <h1>Middleware / Page 14</h1>

    <Link to={Page12, a: 2, b: "link_redirect"}>Redirecting link</Link>
    <Link to={Page15, a: 4, b: "link_stash"}>Rendered link</Link>

    <p id="result">navigation origin</p>
    """
  end
end
