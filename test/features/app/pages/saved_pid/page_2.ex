defmodule HologramFeatureTests.SavedPid.Page2 do
  use Hologram.Page

  route "/saved-pid/2"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Saved PID / Page 2</h1>
    """
  end
end
