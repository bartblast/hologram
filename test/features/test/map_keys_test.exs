defmodule HologramFeatureTests.MapKeysTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.MapKeysPage

  feature "tuples whose atom names hold key punctuation", %{session: session} do
    session
    |> visit(MapKeysPage)
    |> click(button("Odd atom names"))
    |> assert_text(css("#result"), "{2, 1, 2}")
  end

  feature "0.0 and -0.0", %{session: session} do
    session
    |> visit(MapKeysPage)
    |> click(button("Zeros"))
    |> assert_text(css("#result"), "{2, 1, 2}")
  end

  feature "two captures of the same function", %{session: session} do
    session
    |> visit(MapKeysPage)
    |> click(button("Captures"))
    |> assert_text(css("#result"), "1")
  end

  feature "function compared with itself", %{session: session} do
    session
    |> visit(MapKeysPage)
    |> click(button("Function equality"))
    |> assert_text(css("#result"), "{true, true, true}")
  end
end
