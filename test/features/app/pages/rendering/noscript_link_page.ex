defmodule HologramFeatureTests.Rendering.NoscriptLinkPage do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Rendering.NoscriptPage

  route "/rendering/noscript-link"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <Link to={NoscriptPage}>Noscript page link</Link>
    """
  end
end
