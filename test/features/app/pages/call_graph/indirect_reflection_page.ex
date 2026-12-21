# The scenario on this page verifies that a reflection function ships when the only call that hands
# its caller a module read from state goes through a helper module held in a variable, while another
# call names the helper and passes it a module written in the code. Client-reachable code on this
# page (template, actions) must not name ReflectionFixture, call a reflection function itself or
# pass the helper a module read from state by the helper's name, otherwise the function ships
# through ordinary calls and the scenario silently stops testing the call through the variable.
defmodule HologramFeatureTests.CallGraph.IndirectReflectionPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.NamedReflectionFixture
  alias HologramFeatureTests.ReflectionFixture
  alias HologramFeatureTests.ReflectionHelper

  route "/call-graph/indirect-reflection"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any
  state :schema_module, :any

  def init(_params, component, _server) do
    put_state(component, result: nil, schema_module: ReflectionFixture)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="build_by_name"> Build by name </button>
      <button $click="build_through_variable"> Build through a variable </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:build_by_name, _params, component) do
    put_state(component, :result, ReflectionHelper.build(NamedReflectionFixture))
  end

  def action(:build_through_variable, _params, component) do
    build_with(ReflectionHelper, component)
  end

  defp build_with(helper, component) do
    put_state(component, :result, helper.build(component.state.schema_module))
  end
end
