defmodule HologramFeatureTests.Components.ComponentProcesses.Component2 do
  use Hologram.Component

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  state :result, :any

  def init(_props, component) do
    put_state(component, :result, :replaced)
  end

  def template do
    ~HOLO"""
    <p>
      Result: <strong id="{@cid}_result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end
end
