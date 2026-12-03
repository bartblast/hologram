defmodule HologramCowboyTests.RaisingPage do
  use Hologram.Page

  route "/raising"

  layout HologramCowboyTests.Components.DefaultLayout

  def init(_params, _component, _server), do: raise("raised in init/3")

  def template do
    ~HOLO"""
    <p id="text">Never served</p>
    """
  end
end
