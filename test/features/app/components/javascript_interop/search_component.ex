defmodule HologramFeatureTests.Components.JavaScriptInterop.SearchComponent do
  use Hologram.Component

  def template do
    ~HOLO"""
    <p>Search component</p>
    """
  end

  def action(:clear, _params, component) do
    component
  end
end
