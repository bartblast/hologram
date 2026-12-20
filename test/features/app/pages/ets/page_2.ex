defmodule HologramFeatureTests.Ets.Page2 do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/ets/2"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="look_up_in_named_table"> Look up in named table </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:look_up_in_named_table, _params, component) do
    result =
      try do
        :ets.lookup(:feature_test_table, :my_key)
      rescue
        error -> Exception.message(error)
      end

    put_state(component, :result, result)
  end
end
