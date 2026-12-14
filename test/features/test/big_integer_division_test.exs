defmodule HologramFeatureTests.BigIntegerDivisionTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.BigIntegerDivisionPage

  @float 894_409_892_244_004.25

  feature "div/2", %{session: session} do
    session
    |> visit(BigIntegerDivisionPage)
    |> click(css("#div"))
    |> assert_text(css("#result"), "3002399751580331")
  end

  feature "Integer.floor_div/2", %{session: session} do
    session
    |> visit(BigIntegerDivisionPage)
    |> click(css("#floor_div"))
    |> assert_text(css("#result"), "3002399751580331")
  end

  feature "Float.round/2", %{session: session} do
    session
    |> visit(BigIntegerDivisionPage)
    |> click(css("#float_round"))
    |> assert_text(css("#result"), "#{Float.to_string(@float)} true")
  end
end
