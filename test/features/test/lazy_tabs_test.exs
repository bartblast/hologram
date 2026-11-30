defmodule HologramFeatureTests.LazyTabsTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.LazyTotalsPage

  # The tabs of one browser share one sync session, held by the tab that leads. The tab that follows
  # has no stream, so what it asks for and what it is told go through the leading one.
  setup do
    truncate_entity_tables([Shoe])
  end

  defp create_shoe(category, name) do
    %{category: category, name: name}
    |> Shoe.new()
    |> DB.create!()
  end

  defp create_shoes(category, names), do: Enum.map(names, &create_shoe(category, &1))

  defp leader?(session) do
    script_result(session, "return globalThis.Hologram.durability.leader();")
  end

  defp await_leader(session) do
    await_script(session, "return globalThis.Hologram.durability.leader();")
  end

  # Opens the running shoes and waits until the browser stored the rows on screen, so the session
  # knows which rows it holds and keeps the list and the total current.
  defp visit_leading_tab(session, held_shoes) do
    session =
      session
      |> visit(LazyTotalsPage, initial_category: "running")
      |> await_local_fill()
      |> await_stored_rows(Shoe, held_shoes)
      |> await_leader()

    {session, tab_handle(session)}
  end

  defp open_following_tab(session) do
    following = open_tab(session, LazyTotalsPage, initial_category: "running")
    refute leader?(following)

    {following, tab_handle(following)}
  end

  feature "shows a created row and the new total in both tabs", %{session: session} do
    shoes = create_shoes("running", ~w(b c d e))

    {leading, first} = visit_leading_tab(session, Enum.take(shoes, 3))
    {following, _second} = open_following_tab(leading)

    create_shoe("running", "a")

    following
    |> assert_text(css("#shoes"), ~r/^a,b,c$/)
    |> assert_text(css("#totals"), ~r/^3 of 5$/)
    |> focus_tab(first)
    |> assert_text(css("#shoes"), ~r/^a,b,c$/)
    |> assert_text(css("#totals"), ~r/^3 of 5$/)
  end

  # The browser asked for the hiking shoes once. With every request of both tabs held, the second
  # tab's answer can only be the one the leading tab already has.
  feature "gives a tab the rows and the total of a query another tab shows",
          %{session: session} do
    running = create_shoes("running", ~w(a b c d))
    hiking = create_shoes("hiking", ~w(f g h i))

    {leading, first} = visit_leading_tab(session, Enum.take(running, 3))

    leading
    |> click(button("Show hiking"))
    |> assert_text(css("#totals"), ~r/^3 of 4$/)
    |> assert_text(css("#shoes"), ~r/^f,g,h$/)
    |> await_stored_rows(Shoe, Enum.take(running, 3) ++ Enum.take(hiking, 3))

    {following, second} = open_following_tab(leading)

    following
    |> focus_tab(first)
    |> hold_sync_requests()
    |> focus_tab(second)
    |> hold_sync_requests()
    |> click(button("Show hiking"))
    |> assert_text(css("#shoes"), ~r/^f,g,h$/)
    |> assert_text(css("#totals"), ~r/^3 of 4$/)
    |> refute_has(css("#counting"))
  end

  feature "loads and keeps current a query only the following tab shows", %{session: session} do
    running = create_shoes("running", ~w(a b c d))
    create_shoes("hiking", ~w(f g h i))

    {leading, first} = visit_leading_tab(session, Enum.take(running, 3))
    {following, _second} = open_following_tab(leading)

    following
    |> click(button("Show hiking"))
    |> assert_text(css("#shoes"), ~r/^f,g,h$/)
    |> assert_text(css("#totals"), ~r/^3 of 4$/)
    |> refute_has(css("#counting"))

    create_shoe("hiking", "e")

    following
    |> assert_text(css("#shoes"), ~r/^e,f,g$/)
    |> assert_text(css("#totals"), ~r/^3 of 5$/)
    |> focus_tab(first)
    |> assert_text(css("#shoes"), ~r/^a,b,c$/)
    |> assert_text(css("#totals"), ~r/^3 of 4$/)
  end

  feature "keeps a query current in one tab after the other that showed it closes",
          %{session: session} do
    shoes = create_shoes("running", ~w(b c d e))

    {leading, first} = visit_leading_tab(session, Enum.take(shoes, 3))
    {following, _second} = open_following_tab(leading)

    survivor =
      following
      |> close_tab(first)
      |> await_leader_locks(:pending, 0)

    create_shoe("running", "a")

    survivor
    |> assert_text(css("#shoes"), ~r/^a,b,c$/)
    |> assert_text(css("#totals"), ~r/^3 of 5$/)
  end

  # The tab that closes held the stream, so the query has to be asked for anew by the one left.
  feature "keeps a query current in the following tab after the leading one closes",
          %{session: session} do
    running = create_shoes("running", ~w(a b c d))
    create_shoes("hiking", ~w(f g h i))

    {leading, first} = visit_leading_tab(session, Enum.take(running, 3))
    {following, second} = open_following_tab(leading)

    survivor =
      following
      |> click(button("Show hiking"))
      |> assert_text(css("#totals"), ~r/^3 of 4$/)
      |> focus_tab(first)
      |> close_tab(second)
      |> await_leader()

    create_shoe("hiking", "e")

    survivor
    |> assert_text(css("#shoes"), ~r/^e,f,g$/)
    |> assert_text(css("#totals"), ~r/^3 of 5$/)
  end
end
