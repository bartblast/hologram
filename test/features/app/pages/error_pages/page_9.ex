defmodule HologramFeatureTests.ErrorPages.Page9 do
  use Hologram.Page

  route "/error-pages/9"

  layout HologramFeatureTests.Components.DefaultLayout

  def init(_params, _component, _server), do: raise("raised in init/3")

  def template do
    ~HOLO"""
    <h1>Error Pages / Page 9</h1>
    """
  end
end
