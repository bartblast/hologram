defmodule HologramFeatureTests.JavaScriptInterop.SwappedActionPage do
  use Hologram.Page

  alias HologramFeatureTests.Components.JavaScriptInterop.SearchComponent

  route "/js-interop/swapped-action"

  layout HologramFeatureTests.Components.DefaultLayout

  # The component's cid is also the name of the page's action.
  def template do
    ~HOLO"""
    <SearchComponent cid="search" />
    """
  end

  def action(:search, _params, component) do
    component
  end
end
