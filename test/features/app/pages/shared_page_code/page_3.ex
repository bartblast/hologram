# A page without the code the other two share.
defmodule HologramFeatureTests.SharedPageCode.Page3 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.SharedPageCode.Page1

  route "/shared-page-code/3"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Shared page code page 3</h1>
    <p>
      <Link to={Page1}>Page 1 link</Link>
    </p>
    """
  end
end
