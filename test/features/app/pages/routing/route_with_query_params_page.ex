defmodule HologramFeatureTests.Routing.RouteWithQueryParamsPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias Hologram.UI.Link
  alias HologramFeatureTests.Routing.RouteWithQueryParamsPage

  route "/routing/route-with-query-params/:a"

  param :a, :string
  param :category, :string, default: nil
  param :page, :integer, default: 1

  layout HologramFeatureTests.Components.DefaultLayout

  state :module, :any
  state :params, :any

  def init(params, component, _server) do
    put_state(component, module: __MODULE__, params: params)
  end

  def template do
    ~HOLO"""
    <h1>Route With Query Params Page</h1>
    <Link to={RouteWithQueryParamsPage, a: "x", category: "elixir", page: 3}>Next page link</Link>
    <p>
      Page module: <strong id="page_module"><code>{inspect(@module)}</code></strong>
    </p>
    <p>
      Page params: <strong id="page_params"><code>{inspect(@params)}</code></strong>
    </p>
    """
  end
end
