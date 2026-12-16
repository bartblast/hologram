defmodule HologramFeatureTests.NegativeZeroTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.NegativeZeroPage

  feature "-0.0 === 0.0", %{session: session} do
    session
    |> visit(NegativeZeroPage)
    |> click(button("Strict equality"))
    |> assert_text(css("#result"), "false")
  end

  feature "case pattern -0.0 against 0.0", %{session: session} do
    session
    |> visit(NegativeZeroPage)
    |> click(button("Case pattern"))
    |> assert_text(css("#result"), ":other")
  end

  feature "function clause pattern -0.0 against 0.0", %{session: session} do
    session
    |> visit(NegativeZeroPage)
    |> click(button("Function clause"))
    |> assert_text(css("#result"), ":other")
  end

  feature "{-0.0} === {0.0}", %{session: session} do
    session
    |> visit(NegativeZeroPage)
    |> click(button("Nested strict equality"))
    |> assert_text(css("#result"), "false")
  end

  feature "0.0 in [-0.0, 1.0] in a guard", %{session: session} do
    session
    |> visit(NegativeZeroPage)
    |> click(button("Guard in"))
    |> assert_text(css("#result"), ":other")
  end

  feature "variable repeated in a bitstring segment, 0.0 and -0.0", %{session: session} do
    session
    |> visit(NegativeZeroPage)
    |> click(button("Bitstring segment"))
    |> assert_text(css("#result"), ":other")
  end
end
