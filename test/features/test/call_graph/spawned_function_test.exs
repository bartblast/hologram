defmodule HologramFeatureTests.SpawnedFunctionTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CallGraph.SpawnedFunctionPage
  alias HologramFeatureTests.SpawnedFunctionFixture

  # TODO: in #2304, click the button and check that the process ran.
  test "the bundle of a page that spawns a function has it" do
    page_bundle = read_page_bundle(SpawnedFunctionPage)

    assert bundle_defines?(page_bundle, {SpawnedFunctionFixture, :work, 2})
    refute bundle_defines?(page_bundle, {SpawnedFunctionFixture, :unused, 2})
  end
end
