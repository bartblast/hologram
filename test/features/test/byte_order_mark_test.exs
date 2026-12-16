defmodule HologramFeatureTests.ByteOrderMarkTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.ByteOrderMarkPage

  feature ":unicode.characters_to_list/1", %{session: session} do
    session
    |> visit(ByteOrderMarkPage)
    |> click(button("Characters to list"))
    |> assert_text(css("#result"), "[65279, 97]")
  end

  feature ":erlang.binary_to_atom/2", %{session: session} do
    session
    |> visit(ByteOrderMarkPage)
    |> click(button("Binary to atom"))
    |> assert_text(css("#result"), "[65279, 97]")
  end

  feature "equality after the binary is read as text", %{session: session} do
    session
    |> visit(ByteOrderMarkPage)
    |> click(button("Equality"))
    |> assert_text(css("#result"), "false")
  end

  feature "utf8 segment after a byte", %{session: session} do
    session
    |> visit(ByteOrderMarkPage)
    |> click(button("UTF-8 segment"))
    |> assert_text(css("#result"), "65279")
  end
end
