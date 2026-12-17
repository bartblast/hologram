defmodule HologramFeatureTests.IdentifiersTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.IdentifiersPage

  # The page holds, in this order, a local PID, a PID of the node a@host with the same id and
  # serial, a port and a reference, all made on the server.

  feature "PIDs of different nodes sort in the browser as on the server", %{session: session} do
    session
    |> visit(IdentifiersPage)
    |> click(button("Sort PIDs"))
    |> assert_text(css("#result"), "true")
  end

  feature "map lookup by server identifiers, small map", %{session: session} do
    session
    |> visit(IdentifiersPage)
    |> click(button("Get from small map"))
    |> assert_text(css("#result"), "[0, 1, 2, 3]")
  end

  feature "map lookup by server identifiers, large map", %{session: session} do
    session
    |> visit(IdentifiersPage)
    |> click(button("Get from large map"))
    |> assert_text(css("#result"), "[0, 1, 2, 3]")
  end

  feature "server identifiers survive the round trip through the browser", %{session: session} do
    session
    |> visit(IdentifiersPage)
    |> click(button("Round trip"))
    |> assert_text(css("#result"), "[true, true, true, true]")
  end
end
