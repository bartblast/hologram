defmodule HologramFeatureTests.LazyLoadMoreTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.LazyLoadMorePage

  setup do
    truncate_entity_tables([Shoe])
  end

  defp create_shoe(name) do
    %{category: "any", name: name}
    |> Shoe.new()
    |> DB.create!()
  end

  defp row_ids(rows) do
    rows
    |> Enum.map(& &1.id)
    |> Enum.sort()
  end

  # Opens the list and waits until the browser stored the first page, so the session knows which rows
  # it holds and keeps the list current.
  defp visit_list(session, first_page) do
    session
    |> visit(LazyLoadMorePage)
    |> await_local_fill()
    |> await_stored_rows(Shoe, first_page)
    |> assert_text(css("#shoes"), ~r/^a,b,c,d,e$/)
    |> mark_this_page_load()
  end

  feature "keeps the old rows until the new ones arrive, then shows them in one step",
          %{session: session} do
    shoes = Enum.map(~w(a b c d e f g h i j k l), &create_shoe/1)

    session =
      session
      |> visit_list(Enum.take(shoes, 5))
      |> hold_sync_requests()
      |> watch_shown("#list")
      |> click(button("Load more"))
      |> await_held_sync_request()
      |> assert_has(css("#loading"))
      |> assert_text(css("#shoes"), ~r/^a,b,c,d,e$/)
      |> release_sync_requests()
      |> assert_text(css("#shoes"), ~r/^a,b,c,d,e,f,g,h,i,j$/)
      |> assert_same_page_load()

    assert shown(session) == [
             ["Shoes: a,b,c,d,e"],
             ["Shoes: a,b,c,d,e", "Loading"],
             ["Shoes: a,b,c,d,e,f,g,h,i,j"]
           ]
  end

  # The browser holds only the rows on screen, and each load is told only the rows it lacks. The
  # last one has fewer than a page left.
  feature "is sent only the new rows", %{session: session} do
    shoes = Enum.map(~w(a b c d e f g h i j k l), &create_shoe/1)

    grown =
      session
      |> visit_list(Enum.take(shoes, 5))
      |> record_sent_rows()
      |> click(button("Load more"))
      |> assert_text(css("#shoes"), ~r/^a,b,c,d,e,f,g,h,i,j$/)
      |> await_stored_rows(Shoe, Enum.take(shoes, 10))

    assert sent_row_ids(grown, Shoe) == row_ids(Enum.slice(shoes, 5..9))

    whole =
      grown
      |> click(button("Load more"))
      |> assert_text(css("#shoes"), ~r/^a,b,c,d,e,f,g,h,i,j,k,l$/)
      |> await_stored_rows(Shoe, shoes)
      |> assert_same_page_load()

    assert sent_row_ids(whole, Shoe) == row_ids(Enum.slice(shoes, 5..11))
  end

  # The list is one query however far it grew, so the new row pushes the last one off the list.
  feature "shows a row created mid-list in its place", %{session: session} do
    shoes = Enum.map(~w(a b c d e f g h i j k l), &create_shoe/1)

    session =
      session
      |> visit_list(Enum.take(shoes, 5))
      |> click(button("Load more"))
      |> assert_text(css("#shoes"), ~r/^a,b,c,d,e,f,g,h,i,j$/)
      |> await_stored_rows(Shoe, Enum.take(shoes, 10))

    create_shoe("cc")

    session
    |> assert_text(css("#shoes"), ~r/^a,b,c,cc,d,e,f,g,h,i$/)
    |> assert_same_page_load()
  end

  feature "has no gap or repeated row when one is created mid-list while more are on the way",
          %{session: session} do
    shoes = Enum.map(~w(a b c d e f g h i j k l), &create_shoe/1)

    session =
      session
      |> visit_list(Enum.take(shoes, 5))
      |> hold_sync_requests()
      |> click(button("Load more"))
      |> await_held_sync_request()

    create_shoe("cc")

    session
    |> release_sync_requests()
    |> assert_text(css("#shoes"), ~r/^a,b,c,cc,d,e,f,g,h,i$/)
    |> assert_same_page_load()
  end
end
