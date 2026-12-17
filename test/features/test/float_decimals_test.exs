defmodule HologramFeatureTests.FloatDecimalsTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.FloatDecimalsPage

  feature "float_to_binary/2 rounds like the server", %{session: session} do
    session
    |> visit(FloatDecimalsPage)
    |> click(button("Binary rounding"))
    |> assert_text(css("#result"), "4.9448")
  end

  feature "float_to_binary/2 writes a large float without an exponent", %{session: session} do
    session
    |> visit(FloatDecimalsPage)
    |> click(button("Binary large float"))
    |> assert_text(css("#result"), "10000000000000000000000.00")
  end

  feature "float_to_list/2 rounds like the server", %{session: session} do
    session
    |> visit(FloatDecimalsPage)
    |> click(button("Charlist rounding"))
    |> assert_text(css("#result"), "4.9448")
  end
end
