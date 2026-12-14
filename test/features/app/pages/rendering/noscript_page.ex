defmodule HologramFeatureTests.Rendering.NoscriptPage do
  use Hologram.Page

  route "/rendering/noscript"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <noscript><img src="/hologram-test-noscript-pixel.gif" /></noscript>
    """
  end
end
