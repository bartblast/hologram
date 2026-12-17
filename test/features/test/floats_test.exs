defmodule HologramFeatureTests.FloatsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.FloatsPage

  feature ":erlang.float_to_binary/2 rounds a tie to even", %{session: session} do
    session
    |> visit(FloatsPage)
    |> click(button("Float to binary"))
    |> assert_text(css("#result"), "3.03628064627435507812e+13")
  end

  feature ":erlang.float_to_list/1 rounds a tie to even", %{session: session} do
    session
    |> visit(FloatsPage)
    |> click(button("Float to list"))
    |> assert_text(css("#result"), "3.03628064627435507812e+13")
  end
end
