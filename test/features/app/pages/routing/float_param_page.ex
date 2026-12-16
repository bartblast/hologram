defmodule HologramFeatureTests.Routing.FloatParamPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/routing/float-param/:amount"

  param :amount, :float

  layout HologramFeatureTests.Components.DefaultLayout

  state :params, :any

  def init(params, component, _server) do
    put_state(component, :params, params)
  end

  def template do
    ~HOLO"""
    <h1>Float Param Page</h1>
    <button $click="put_page_with_negative_zero">Put page with negative zero</button>
    <p>
      Page params: <strong id="page_params"><code>{inspect(@params)}</code></strong>
    </p>
    """
  end

  # The client builds the page request's URL, so the param goes through its query string.
  def action(:put_page_with_negative_zero, _params, component) do
    put_page(component, __MODULE__, amount: -0.0)
  end
end
