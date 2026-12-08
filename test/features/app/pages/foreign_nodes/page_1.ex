defmodule HologramFeatureTests.ForeignNodes.Page1 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.ForeignNodes.Page2

  route "/foreign-nodes/1"

  layout HologramFeatureTests.Components.ForeignNodesLayout

  state :theme, :string

  def init(_params, component, _server) do
    put_state(component, :theme, "light")
  end

  # The root sits directly in the body, and its class comes from state, so a snapshot restored over
  # the served state changes an attribute of a direct child of the body. Only its class tells it
  # apart, so the start takes the served root for it, and a foreign div with the class a restored
  # snapshot gives it would be taken if the start went by the restored state.
  def template do
    ~HOLO"""
    <div class="page-1-root {@theme}">
      <h1>Foreign nodes page 1</h1>
      <button $click="switch_to_dark_theme">Switch to dark theme</button>
      <Link to={Page2}>Page 2 link</Link>
    </div>
    """
  end

  def action(:switch_to_dark_theme, _params, component) do
    put_state(component, :theme, "dark")
  end
end
