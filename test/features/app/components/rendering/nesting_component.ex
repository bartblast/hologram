defmodule HologramFeatureTests.Components.Rendering.NestingComponent do
  use Hologram.Component

  def template do
    ~HOLO"""
    <div>Block</div>
    """
  end
end
