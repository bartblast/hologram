defmodule HologramFeatureTests.Rendering.NestingPage do
  use Hologram.Page

  alias HologramFeatureTests.Components.Rendering.NestingComponent

  route "/rendering/nesting"

  layout HologramFeatureTests.Components.DefaultLayout

  state :show?, :boolean, default: false

  # The component is left out of the server render, so the page loads and the <div> it renders
  # into the <p> appears first in the client's render after the action.
  def template do
    ~HOLO"""
    <p>
      {%if @show?}<NestingComponent />{/if}
      <button $click="show">Show</button>
    </p>
    """
  end

  def action(:show, _params, component) do
    put_state(component, :show?, true)
  end
end
