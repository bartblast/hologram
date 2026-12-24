# Client-reachable code on this page must name the fixture's function only in the spawn call,
# otherwise the scenario silently stops testing that the spawn call brings it to the page.
defmodule HologramFeatureTests.CallGraph.SpawnedFunctionPage do
  use Hologram.Page

  alias HologramFeatureTests.SpawnedFunctionFixture

  route "/call-graph/spawned-function"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <p>
      <button $click={:start, args: [1, 2]}> Start </button>
    </p>
    """
  end

  def action(:start, params, component) do
    start(params.args)

    component
  end

  # The args list equals the one the function got, so erlc passes on that one and builds no new list
  # the compiler could read the arity from.
  def start([a, b]), do: spawn(SpawnedFunctionFixture, :work, [a, b])
end
