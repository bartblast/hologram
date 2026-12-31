defmodule HologramFeatureTests.SharedPageCode.Page1 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Components.SharedPageCode.Catalog
  alias HologramFeatureTests.SharedPageCode.Page2
  alias HologramFeatureTests.SharedPageCode.Page3

  route "/shared-page-code/1"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Shared page code page 1</h1>
    <Catalog cid="catalog" first_index={1} />
    <p>
      <Link to={Page2}>Page 2 link</Link>
      <Link to={Page3}>Page 3 link</Link>
      <a href="/external">External link</a>
    </p>
    """
  end
end
