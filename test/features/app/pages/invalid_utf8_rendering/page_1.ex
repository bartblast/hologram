defmodule HologramFeatureTests.InvalidUtf8Rendering.Page1 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.InvalidUtf8Rendering.Page2

  route "/invalid-utf8-rendering/1"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Invalid UTF-8 rendering / Page 1</h1>
    <Link to={Page2}>Page 2 link</Link>
    """
  end
end
