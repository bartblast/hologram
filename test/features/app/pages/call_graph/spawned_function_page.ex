# Client-reachable code on this page must name the fixture's function only in the spawn call,
# otherwise the scenario silently stops testing that the spawn call brings it to the page.
defmodule HologramFeatureTests.CallGraph.SpawnedFunctionPage do
  use Hologram.Page

  alias HologramFeatureTests.SpawnedFunctionFixture

  route "/call-graph/spawned-function"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click={:start, args: [1, 2]}> Start </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # The spawned process leaves its result in the table, so the action waits until the process ends
  # before it reads the table.
  def action(:start, params, component) do
    :ets.new(:spawned_function_results, [:named_table, :public])

    ref =
      params.args
      |> start()
      |> Process.monitor()

    receive do
      {:DOWN, ^ref, :process, _pid, _reason} -> :ok
    end

    put_state(component, :result, :ets.tab2list(:spawned_function_results))
  end

  # The args list equals the one the function got, so erlc passes on that one and builds no new list
  # the compiler could read the arity from.
  def start([a, b]), do: spawn(SpawnedFunctionFixture, :work, [a, b])
end
