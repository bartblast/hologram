defmodule HologramFeatureTests.Middleware.Page13 do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/middleware/13/:a/:b"

  param :a, :integer
  param :b, :string

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :map

  def init(params, component, _server) do
    put_state(component, :result, params)
  end

  def template do
    ~HOLO"""
    <h1>Middleware / Page 13</h1>

    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end
end
