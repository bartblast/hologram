defmodule HologramPagesBenchmark.HomePage do
  use Hologram.Page

  route "/"

  layout HologramPagesBenchmark.Components.Layout

  # What a run polls until the server answers. The pages it measures are in the nav.
  def template do
    ~HOLO"""
    <h1>Hologram pages benchmark</h1>
    """
  end
end
