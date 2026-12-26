# Looks up no atoms, so its bundle has no atom list.
defmodule HologramFeatureTests.ExistingAtoms.Page1 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.ExistingAtoms.Page2

  route "/existing-atoms/1"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Existing atoms / Page 1</h1>
    <Link to={Page2}>Page 2 link</Link>
    """
  end
end
