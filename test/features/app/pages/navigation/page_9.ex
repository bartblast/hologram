defmodule HologramFeatureTests.Navigation.Page9 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Routing.RouteWithPrefixedParamNamesPage

  route "/navigation/9"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Page 9 title</h1>
    <Link to={RouteWithPrefixedParamNamesPage, id: 1, id_slug: "journey"}>Link with prefixed param names</Link>
    """
  end
end
