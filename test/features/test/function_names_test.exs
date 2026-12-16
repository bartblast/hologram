defmodule HologramFeatureTests.FunctionNamesTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.FunctionNamesPage

  feature "function name with a quote", %{session: session} do
    session
    |> visit(FunctionNamesPage)
    |> click(button("Quote"))
    |> assert_text(css("#result"), "quote")
  end

  feature "function name with a line break", %{session: session} do
    session
    |> visit(FunctionNamesPage)
    |> click(button("Line break"))
    |> assert_text(css("#result"), "line break")
  end

  feature "function name with a trailing backslash", %{session: session} do
    session
    |> visit(FunctionNamesPage)
    |> click(button("Trailing backslash"))
    |> assert_text(css("#result"), "trailing backslash")
  end

  feature "function name with a backslash, called dynamically", %{session: session} do
    session
    |> visit(FunctionNamesPage)
    |> click(button("Backslash"))
    |> assert_text(css("#result"), "backslash")
  end
end
