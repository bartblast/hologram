defmodule HologramFeatureTests.Routing.ParamFallbackStaticPage do
  use Hologram.Page

  route "/routing/param-fallback/shoes/size-guide"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Param Fallback Static Page</h1>
    """
  end
end
