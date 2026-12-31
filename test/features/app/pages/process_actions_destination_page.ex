defmodule HologramFeatureTests.ProcessActionsDestinationPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.Components.ProcessActions.Login
  alias HologramFeatureTests.Components.ProcessActions.Recorder

  route "/process-actions-destination"

  layout HologramFeatureTests.Components.ActionsLayout

  # The newest item comes first.
  state :log, :list

  # Has the cids, the state and the actions the process actions page has, so an action of a process
  # of that page that ran here would show.
  def init(_params, component, _server) do
    put_state(component, :log, [])
  end

  def template do
    ~HOLO"""
    <h1>Process actions destination title</h1>
    <div id="log">
      <p>{inspect(Enum.reverse(@log))}</p>
    </div>
    <Recorder cid="recorder" />
    <Login cid="login" />
    """
  end

  def action(:append, params, component) do
    put_state(component, :log, [params.item | component.state.log])
  end
end
