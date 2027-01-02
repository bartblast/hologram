defmodule HologramFeatureTests.LinkedProcessesDestinationPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.Components.ProcessActions.Login
  alias HologramFeatureTests.TickServerFixture

  route "/linked-processes-destination"

  layout HologramFeatureTests.Components.DefaultLayout

  state :found, :any

  def init(_params, component, _server) do
    put_state(component, :found, nil)
  end

  def template do
    ~HOLO"""
    <h1>Linked processes destination title</h1>
    <p>
      <button $click="find_counters"> Find counters </button>
    </p>
    <p>
      Found: <strong id="found"><code>{inspect(@found)}</code></strong>
    </p>
    <Login cid="login" />
    """
  end

  # Looks for the counters the linked processes page started.
  def action(:find_counters, _params, component) do
    found = {Process.whereis(:linked_counter), Process.whereis(TickServerFixture)}

    put_state(component, :found, found)
  end
end
