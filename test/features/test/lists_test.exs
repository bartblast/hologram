defmodule HologramFeatureTests.ListsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ListsPage

  feature "List.keyfind/3 finds a key before an improper tail", %{session: session} do
    session
    |> visit(ListsPage)
    |> click(button("Keyfind on improper list"))
    |> assert_text(css("#result"), "{1, :a}")
  end
end
