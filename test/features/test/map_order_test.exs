defmodule HologramFeatureTests.MapOrderTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.MapOrderPage

  # The BEAM's order for a small map: every integer, then every float, then tuples, then binaries.
  @listed ~s'[{1, 3}, {3, 6}, {2.0, 2}, {{1}, 5}, {"a", 4}, {"b", 1}]'

  feature "a small map lists its entries in the BEAM's order on the client", %{session: session} do
    session
    |> visit(MapOrderPage)
    |> assert_text(css("#result"), "server #{@listed}")
    |> click(css("#list_map"))
    |> assert_text(css("#result"), "client #{@listed}")
  end
end
