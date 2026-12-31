defmodule HologramFeatureTests.WorkerPool.BlockedPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/worker-pool/blocked"

  layout HologramFeatureTests.Components.BlockedWorkersLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="multiply"> Multiply </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:multiply, _params, component) do
    put_state(component, :result, multiply(6, 7))
  end

  # Public, so that the test can call it in a worker.
  def multiply(a, b), do: a * b
end
