defmodule HologramFeatureTests.LazyTotalsTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  import Hologram.DB.EntityOperations, only: [delete: 2, update: 3]

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.LazyTotalsPage

  setup do
    truncate_entity_tables([Shoe])
  end

  defp create_shoe(category, name, opts \\ []) do
    %{category: category, name: name, public: Keyword.get(opts, :public, true)}
    |> Shoe.new()
    |> DB.create!()
  end

  # Opens the running shoes and waits until the browser stored the rows on screen, so the session
  # knows which rows it holds and keeps the list and the total current.
  defp visit_running_shoes(session, held_shoes) do
    session
    |> visit(LazyTotalsPage, initial_category: "running")
    |> await_local_fill()
    |> await_stored_rows(Shoe, held_shoes)
    |> mark_this_page_load()
  end

  feature "counts the rows the browser doesn't hold", %{session: session} do
    create_shoe("hiking", "a")
    shoes = Enum.map(~w(a b c d e), &create_shoe("running", &1))

    session
    |> visit_running_shoes(Enum.take(shoes, 3))
    |> assert_text(css("#shoes"), ~r/^a,b,c$/)
    |> assert_text(css("#totals"), ~r/^3 of 5$/)
  end

  feature "leaves out the rows the user can't read", %{session: session} do
    shoes = Enum.map(~w(a b c d), &create_shoe("running", &1))
    create_shoe("running", "e", public: false)

    session
    |> visit_running_shoes(Enum.take(shoes, 3))
    |> assert_text(css("#totals"), ~r/^3 of 4$/)
  end

  # The new rows come after the ones on screen, so only the total tells of them, and the browser is
  # sent none of them. The hiking shoes come first, both at once, so a total that counted them would
  # go past 6 without showing it.
  feature "counts a row created elsewhere that isn't sent to the browser", %{session: session} do
    shoes = Enum.map(~w(a b c d e), &create_shoe("running", &1))
    held_shoes = Enum.take(shoes, 3)

    session =
      session
      |> visit_running_shoes(held_shoes)
      |> assert_text(css("#totals"), ~r/^3 of 5$/)
      |> record_sent_rows()

    :ok =
      DB.transaction(fn ->
        create_shoe("hiking", "f")
        create_shoe("hiking", "g")

        :ok
      end)

    create_shoe("running", "f")

    session
    |> assert_text(css("#totals"), ~r/^3 of 6$/)
    |> assert_text(css("#shoes"), ~r/^a,b,c$/)
    |> await_stored_rows(Shoe, held_shoes)

    # Told after whatever the creates sent.
    held_shoe = List.last(held_shoes)
    :ok = update(Shoe, held_shoe.id, name: "cc")

    session
    |> assert_text(css("#shoes"), ~r/^a,b,cc$/)
    |> assert_same_page_load()

    assert sent_row_ids(session, Shoe) == []
  end

  feature "follows rows the browser doesn't hold that stop matching or are deleted",
          %{session: session} do
    shoes = Enum.map(~w(a b c d e), &create_shoe("running", &1))
    held_shoes = Enum.take(shoes, 3)
    [unheld_1, unheld_2] = Enum.drop(shoes, 3)

    session =
      session
      |> visit_running_shoes(held_shoes)
      |> assert_text(css("#totals"), ~r/^3 of 5$/)

    :ok = update(Shoe, unheld_1.id, category: "hiking")

    assert_text(session, css("#totals"), ~r/^3 of 4$/)

    :ok = delete(Shoe, unheld_2.id)

    session
    |> assert_text(css("#totals"), ~r/^3 of 3$/)
    |> assert_text(css("#shoes"), ~r/^a,b,c$/)
    |> await_stored_rows(Shoe, held_shoes)
    |> assert_same_page_load()
  end

  # The browser holds three of the five running shoes and none of the hiking ones, so a total counted
  # over its own rows would show 3 or 0.
  feature "keeps the old total until the new one is ready", %{session: session} do
    shoes = Enum.map(~w(a b c d e), &create_shoe("running", &1))
    Enum.each(~w(f g h i), &create_shoe("hiking", &1))

    session =
      session
      |> visit_running_shoes(Enum.take(shoes, 3))
      |> hold_sync_requests()
      |> watch_shown("#list")
      |> click(button("Show hiking"))
      |> assert_text(css("#category"), ~r/^hiking$/)
      |> await_held_sync_request()
      |> assert_has(css("#counting"))
      |> assert_text(css("#totals"), ~r/^3 of 5$/)
      |> release_sync_requests()
      |> assert_text(css("#totals"), ~r/^3 of 4$/)
      |> assert_text(css("#shoes"), ~r/^f,g,h$/)
      |> refute_has(css("#counting"))
      |> assert_same_page_load()

    totals_shown =
      session
      |> shown()
      |> Enum.map(&Enum.find(&1, fn line -> String.starts_with?(line, "Shown:") end))
      |> Enum.dedup()

    assert totals_shown == ["Shown: 3 of 5", "Shown: 3 of 4"]
  end

  # The total asked for in the browser is kept current the same way as the one a render carried.
  feature "keeps a total asked for in the browser current", %{session: session} do
    shoes = Enum.map(~w(a b c d e), &create_shoe("running", &1))
    Enum.each(~w(f g h i), &create_shoe("hiking", &1))

    session =
      session
      |> visit_running_shoes(Enum.take(shoes, 3))
      |> click(button("Show hiking"))
      |> assert_text(css("#shoes"), ~r/^f,g,h$/)
      |> assert_text(css("#totals"), ~r/^3 of 4$/)

    create_shoe("hiking", "j")

    session
    |> assert_text(css("#totals"), ~r/^3 of 5$/)
    |> assert_text(css("#shoes"), ~r/^f,g,h$/)
    |> assert_same_page_load()
  end
end
