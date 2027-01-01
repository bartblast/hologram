defmodule HologramFeatureTests.Components.ComponentProcesses.Component2 do
  use Hologram.Component

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.Components.ComponentProcesses.Component1

  state :result, :any

  def init(_props, component) do
    put_state(component, :result, :replaced)
  end

  def template do
    ~HOLO"""
    <p>
      <button id="{@cid}_find_server" $click="find_server"> Find server </button>
    </p>
    <p>
      Result: <strong id="{@cid}_result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:find_server, _params, component) do
    put_state(component, :result, Component1.find_server())
  end
end
