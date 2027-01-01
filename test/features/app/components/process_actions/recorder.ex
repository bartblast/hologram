defmodule HologramFeatureTests.Components.ProcessActions.Recorder do
  use Hologram.Component

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  state :recorded, :any

  def init(_props, component, _server) do
    put_state(component, :recorded, nil)
  end

  def template do
    ~HOLO"""
    <p>
      Recorded: <strong id="recorded"><code>{inspect(@recorded)}</code></strong>
    </p>
    """
  end

  def action(:answer, params, component) do
    send(params.asker, :answered)

    put_state(component, :recorded, :asked)
  end

  def action(:record, params, component) do
    put_state(component, :recorded, params)
  end
end
