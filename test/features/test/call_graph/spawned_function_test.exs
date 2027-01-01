defmodule HologramFeatureTests.SpawnedFunctionTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CallGraph.SpawnedFunctionPage
  alias HologramFeatureTests.SpawnedFunctionFixture

  test "the code of a page that spawns a function has it" do
    page_code = read_page_code(SpawnedFunctionPage)

    assert bundle_defines?(page_code, {SpawnedFunctionFixture, :work, 2})
    refute bundle_defines?(page_code, {SpawnedFunctionFixture, :unused, 2})
  end

  feature "the spawned process runs the function", %{session: session} do
    session
    |> visit(SpawnedFunctionPage)
    |> click(button("Start"))
    |> assert_text(css("#result"), "[{:work, 1, 2}]")
  end

  feature "the action can run again", %{session: session} do
    session
    |> visit(SpawnedFunctionPage)
    |> click(button("Start"))
    |> assert_text(css("#run_count"), "1")
    |> click(button("Start"))
    |> assert_text(css("#run_count"), "2")
  end
end
