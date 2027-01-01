defmodule HologramFeatureTests.ComponentProcessesPage do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Components.ComponentProcesses.Component1
  alias HologramFeatureTests.Components.ComponentProcesses.Component2
  alias HologramFeatureTests.Components.ProcessActions.Login
  alias HologramFeatureTests.EmptyPage

  route "/component-processes"

  layout HologramFeatureTests.Components.DefaultLayout

  state :replaced?, :boolean

  def init(_params, component, _server) do
    put_state(component, :replaced?, false)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="replace_first"> Replace first </button>
      <Link to={EmptyPage}>Empty page link</Link>
    </p>
    {%if @replaced?}
      <Component2 cid="first" />
    {%else}
      <Component1 cid="first" />
    {/if}
    <Component1 cid="second" />
    <Login cid="login" />
    """
  end

  def action(:replace_first, _params, component) do
    put_state(component, :replaced?, true)
  end
end
