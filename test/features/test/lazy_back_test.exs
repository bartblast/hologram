defmodule HologramFeatureTests.LazyBackTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.LazyLoadMorePage
  alias HologramFeatureTests.LazyShoePage

  setup do
    truncate_entity_tables([Shoe])
  end

  defp create_shoe(name) do
    %{category: "any", name: name}
    |> Shoe.new()
    |> DB.create!()
  end

  # Blocks until a sync request sent since `forget_sync_requests/1` was answered.
  defp await_sync_request(session) do
    await_script(
      session,
      "return performance.getEntriesByType('resource').some((entry) => entry.name.endsWith('/hologram/sync'));"
    )
  end

  defp forget_sync_requests(session) do
    execute_script(session, "performance.clearResourceTimings();")
  end

  # Grows the list, opens a shoe from it and waits until the session was asked to close the list's
  # query, so the server has nothing to tell of it any more.
  defp leave_grown_list(session, shoes) do
    session
    |> visit(LazyLoadMorePage)
    |> await_local_fill()
    |> await_stored_rows(Shoe, Enum.take(shoes, 5))
    |> mark_this_page_load()
    |> click(button("Load more"))
    |> assert_text(css("#shoes"), ~r/^a,b,c,d,e,f,g,h,i,j$/)
    |> await_stored_rows(Shoe, Enum.take(shoes, 10))
    |> forget_sync_requests()
    |> click(link("Open c"))
    |> assert_page(LazyShoePage, id: Enum.at(shoes, 2).id)
    |> assert_text(css("#shoe"), ~r/^c$/)
    |> await_sync_request()
  end

  # The request is held, so nothing the server says can be in what Back shows first.
  feature "shows the grown list at once, not ready, until the server answers again",
          %{session: session} do
    shoes = Enum.map(~w(a b c d e f g h i j k l), &create_shoe/1)
    left = leave_grown_list(session, shoes)

    create_shoe("cc")

    returned =
      left
      |> hold_sync_requests()
      |> watch_shown("body")
      |> go_back()
      |> assert_page(LazyLoadMorePage)
      |> await_held_sync_request()
      |> assert_has(css("#loading"))
      |> assert_text(css("#shoes"), ~r/^a,b,c,d,e,f,g,h,i,j$/)
      |> release_sync_requests()
      |> assert_text(css("#shoes"), ~r/^a,b,c,cc,d,e,f,g,h,i$/)
      |> refute_has(css("#loading"))
      |> assert_same_page_load()

    assert shown(returned) == [
             ["Shoe: c"],
             ["Load more", "Shoes: a,b,c,d,e,f,g,h,i,j", "Loading"],
             ["Load more", "Shoes: a,b,c,cc,d,e,f,g,h,i"]
           ]
  end
end
