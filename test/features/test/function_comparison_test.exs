defmodule HologramFeatureTests.FunctionComparisonTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.FunctionComparisonPage

  feature "anonymous function < function capture", %{session: session} do
    session
    |> visit(FunctionComparisonPage)
    |> click(button("Function less than capture"))
    |> assert_text(css("#result"), "true")
  end

  feature "Enum.sort/1 on functions", %{session: session} do
    session
    |> visit(FunctionComparisonPage)
    |> click(button("Sort functions"))
    |> assert_text(css("#result"), "true")
  end

  feature "function capture < function capture", %{session: session} do
    session
    |> visit(FunctionComparisonPage)
    |> click(button("Capture less than capture"))
    |> assert_text(css("#result"), "true")
  end

  feature "max/2 on functions", %{session: session} do
    session
    |> visit(FunctionComparisonPage)
    |> click(button("Max of two functions"))
    |> assert_text(css("#result"), "true")
  end

  feature "Enum.sort/1 orders two anonymous functions the same way whatever the input order",
          %{session: session} do
    session
    |> visit(FunctionComparisonPage)
    |> click(button("Sort two closures the same way"))
    |> assert_text(css("#result"), "true")
  end
end
