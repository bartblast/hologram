defmodule HologramFeatureTests.WorkerPool.Page2 do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/worker-pool/2"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="add"> Add </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:add, _params, component) do
    put_state(component, :result, add(1, 2))
  end

  # Public, so that the test can call it in a worker.
  def add(a, b), do: a + b
end
