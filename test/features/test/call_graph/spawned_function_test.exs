defmodule HologramFeatureTests.SpawnedFunctionTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CallGraph.SpawnedFunctionPage
  alias HologramFeatureTests.SpawnedFunctionFixture

  test "the bundle of a page that spawns a function has it" do
    page_bundle = read_page_bundle(SpawnedFunctionPage)

    assert bundle_defines?(page_bundle, {SpawnedFunctionFixture, :work, 2})
    refute bundle_defines?(page_bundle, {SpawnedFunctionFixture, :unused, 2})
  end

  feature "the spawned process runs the function", %{session: session} do
    session
    |> visit(SpawnedFunctionPage)
    |> click(button("Start"))
    |> click(button("Read result"))
    |> assert_text(css("#result"), "[{:work, 1, 2}]")
  end
end
