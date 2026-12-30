defmodule HologramFeatureTests.Middleware.Page22 do
  use Hologram.Page

  # Page 23 has one of this route's addresses, the one with "stats" as the section.
  route "/middleware/22/:section"

  param :section, :string

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Middleware / Page 22</h1>
    """
  end
end
