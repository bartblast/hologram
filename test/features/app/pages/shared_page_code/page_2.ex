defmodule HologramFeatureTests.SharedPageCode.Page2 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Components.SharedPageCode.Catalog
  alias HologramFeatureTests.SharedPageCode.Page1
  alias HologramFeatureTests.SharedPageCode.Page3

  route "/shared-page-code/2"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Shared page code page 2</h1>
    <Catalog cid="catalog" first_index={101} />
    <p>
      <Link to={Page1}>Page 1 link</Link>
      <Link to={Page3}>Page 3 link</Link>
      <a href="/external">External link</a>
    </p>
    """
  end
end
