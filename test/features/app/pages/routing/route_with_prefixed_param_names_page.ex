defmodule HologramFeatureTests.Routing.RouteWithPrefixedParamNamesPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/routing/route-with-prefixed-param-names/:id/:id_slug"

  param :id, :integer
  param :id_slug, :string

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Route With Prefixed Param Names Page</h1>
    <p>
      param id = <strong id="param_id"><code>{inspect(@id)}</code></strong>
    </p>
    <p>
      param id_slug = <strong id="param_id_slug"><code>{inspect(@id_slug)}</code></strong>
    </p>
    """
  end
end
