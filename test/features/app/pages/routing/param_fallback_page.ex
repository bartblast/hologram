defmodule HologramFeatureTests.Routing.ParamFallbackPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/routing/param-fallback/:category"

  param :category, :string

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Param Fallback Page</h1>
    <p>
      category = <strong id="category"><code>{inspect(@category)}</code></strong>
    </p>
    """
  end
end
