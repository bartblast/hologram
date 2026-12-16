defmodule HologramFeatureTests.MapComparisonTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.MapComparisonPage

  feature "map < map", %{session: session} do
    session
    |> visit(MapComparisonPage)
    |> click(button("Map less than map"))
    |> assert_text(css("#result"), "true")
  end

  feature "integer < map", %{session: session} do
    session
    |> visit(MapComparisonPage)
    |> click(button("Integer less than map"))
    |> assert_text(css("#result"), "true")
  end

  feature "Enum.sort/1 on maps", %{session: session} do
    session
    |> visit(MapComparisonPage)
    |> click(button("Sort maps"))
    |> assert_text(css("#result"), "[%{a: 1}, %{b: 1}]")
  end

  feature "Enum.max/1 on tuples holding maps", %{session: session} do
    session
    |> visit(MapComparisonPage)
    |> click(button("Max of tuples with maps"))
    |> assert_text(css("#result"), "{1, %{a: 2}}")
  end

  feature "atom < function", %{session: session} do
    session
    |> visit(MapComparisonPage)
    |> click(button("Atom less than function"))
    |> assert_text(css("#result"), "true")
  end

  feature "reference < function", %{session: session} do
    session
    |> visit(MapComparisonPage)
    |> click(button("Reference less than function"))
    |> assert_text(css("#result"), "true")
  end
end
