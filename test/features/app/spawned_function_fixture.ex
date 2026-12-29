defmodule HologramFeatureTests.SpawnedFunctionFixture do
  # No client code names this one, so it stays out of the bundles.
  def unused(a, b), do: {:unused, a, b}

  def work(a, b), do: :ets.insert(:spawned_function_results, {:work, a, b})
end
