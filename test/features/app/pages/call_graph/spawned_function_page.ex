# Client-reachable code on this page must name the fixture's function only in the spawn call,
# otherwise the scenario silently stops testing that the spawn call brings it to the page.
defmodule HologramFeatureTests.CallGraph.SpawnedFunctionPage do
  use Hologram.Page

  alias HologramFeatureTests.SpawnedFunctionFixture

  route "/call-graph/spawned-function"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any
  state :run_count, :integer

  def init(_params, component, _server) do
    put_state(component, result: nil, run_count: 0)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click={:start, args: [1, 2]}> Start </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    <p>
      Run count: <strong id="run_count"><code>{@run_count}</code></strong>
    </p>
    """
  end

  # The spawned process leaves its result in the table, so the action waits until the process ends
  # before it reads the table. The table would outlive the action, so the action deletes it, or the
  # next run couldn't create it.
  def action(:start, params, component) do
    :ets.new(:spawned_function_results, [:named_table, :public])

    ref =
      params.args
      |> start()
      |> Process.monitor()

    receive do
      {:DOWN, ^ref, :process, _pid, _reason} -> :ok
    end

    result = :ets.tab2list(:spawned_function_results)
    :ets.delete(:spawned_function_results)

    put_state(component, result: result, run_count: component.state.run_count + 1)
  end

  # The args list equals the one the function got, so erlc passes on that one and builds no new list
  # the compiler could read the arity from.
  def start([a, b]), do: spawn(SpawnedFunctionFixture, :work, [a, b])
end
