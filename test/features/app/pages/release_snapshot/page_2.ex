defmodule HologramFeatureTests.ReleaseSnapshot.Page2 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.ReleaseSnapshot.Page1

  route "/release-snapshot/2"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Release snapshot page 2</h1>
    <Link to={Page1}>Page 1 link</Link>
    """
  end
end
