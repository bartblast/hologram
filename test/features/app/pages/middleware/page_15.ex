defmodule HologramFeatureTests.Middleware.Page15 do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/middleware/15/:a/:b"

  param :a, :integer
  param :b, :string

  layout HologramFeatureTests.Components.DefaultLayout

  middleware :record_params

  state :result, :map

  def record_params(server, _opts) do
    put_stash(server, :middleware_params, server.params)
  end

  def init(_params, component, server) do
    put_state(component, :result, get_stash(server, :middleware_params))
  end

  def template do
    ~HOLO"""
    <h1>Middleware / Page 15</h1>

    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end
end
