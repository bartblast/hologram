# The scenario on this page verifies that an exception's message/1 ships with its type for an
# exception only server code names: init/3 puts the exception fixture into the state.
# Client-reachable code on this page (template, actions) must not name the exception fixture,
# otherwise the scenario silently stops testing that.
defmodule HologramFeatureTests.CallGraph.ServerExceptionsPage do
  use Hologram.Page

  alias HologramFeatureTests.ExceptionMessageFixture

  route "/call-graph/server-exceptions"

  layout HologramFeatureTests.Components.DefaultLayout

  state :error, :any
  state :shown, :boolean

  def init(_params, component, _server) do
    put_state(component, error: %ExceptionMessageFixture{code: "from init"}, shown: false)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="show"> Show </button>
    </p>
    <p>
      Message: <strong id="message">{%if @shown}{Exception.message(@error)}{/if}</strong>
    </p>
    """
  end

  def action(:show, _params, component) do
    put_state(component, :shown, true)
  end
end
