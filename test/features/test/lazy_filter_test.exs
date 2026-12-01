defmodule HologramFeatureTests.LazyFilterTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.LazyFilterPage

  setup do
    truncate_entity_tables([Shoe])

    create_shoe("climbing", "chalk")
    boot = create_shoe("hiking", "boot")
    racer = create_shoe("running", "racer")
    runner = create_shoe("running", "runner")

    [boot: boot, racer: racer, runner: runner]
  end

  defp assert_ready(session) do
    session
    |> refute_has(css("#loading"))
    |> refute_has(css("#counting"))
  end

  defp create_shoe(category, name) do
    %{category: category, name: name}
    |> Shoe.new()
    |> DB.create!()
  end

  # Opens the running shoes, then the hiking ones, and waits until the session keeps both current.
  defp pick_running_and_hiking(session, boot, running) do
    session
    |> visit(LazyFilterPage, initial_category: "running")
    |> await_local_fill()
    |> await_stored_rows(Shoe, running)
    |> mark_this_page_load()
    |> click(button("Show hiking"))
    |> assert_text(css("#shoes"), ~r/^boot$/)
    |> assert_text(css("#total"), ~r/^1$/)
    |> assert_ready()
    |> await_stored_rows(Shoe, [boot | running])
  end

  # A request held is never answered, so nothing but the kept answer can show the running shoes. The
  # climbing shoes, never shown, then need a request, so the hold does catch them.
  feature "shows a recent filter at once, with no sync request", %{
    session: session,
    boot: boot,
    racer: racer,
    runner: runner
  } do
    session =
      session
      |> pick_running_and_hiking(boot, [racer, runner])
      |> hold_sync_requests()
      |> watch_shown("#list")
      |> click(button("Show running"))
      |> assert_text(css("#shoes"), ~r/^racer,runner$/)

    assert shown(session) == [
             ["Category: hiking", "Shoes: boot", "Total: 1"],
             ["Category: running", "Shoes: racer,runner", "Total: 2"]
           ]

    session
    |> assert_script_result("return globalThis.__hologramSyncHold.held.length;", 0)
    |> click(button("Show climbing"))
    |> assert_text(css("#category"), ~r/^climbing$/)
    |> await_held_sync_request()
    |> assert_has(css("#loading"))
    |> assert_has(css("#counting"))
    |> assert_same_page_load()
  end

  # The session still tells of a filter's rows while another one is on screen.
  feature "keeps a recent filter current", %{
    session: session,
    boot: boot,
    racer: racer,
    runner: runner
  } do
    picked = pick_running_and_hiking(session, boot, [racer, runner])
    sprinter = create_shoe("running", "sprinter")

    flipped_back =
      picked
      |> await_stored_rows(Shoe, [boot, racer, runner, sprinter])
      |> hold_sync_requests()
      |> watch_shown("#list")
      |> click(button("Show running"))
      |> assert_text(css("#shoes"), ~r/^racer,runner,sprinter$/)
      |> assert_text(css("#total"), ~r/^3$/)
      |> assert_same_page_load()

    assert shown(flipped_back) == [
             ["Category: hiking", "Shoes: boot", "Total: 1"],
             ["Category: running", "Shoes: racer,runner,sprinter", "Total: 3"]
           ]
  end

  feature "has a recent filter ready while the stream is down, and one never shown not ready", %{
    session: session,
    boot: boot,
    racer: racer,
    runner: runner
  } do
    session = pick_running_and_hiking(session, boot, [racer, runner])

    session
    |> while_disconnected(fn ->
      session
      |> click(button("Show running"))
      |> assert_text(css("#shoes"), ~r/^racer,runner$/)
      |> assert_text(css("#total"), ~r/^2$/)
      |> assert_ready()
      |> click(button("Show climbing"))
      |> assert_text(css("#category"), ~r/^climbing$/)
      |> assert_has(css("#loading"))
      |> assert_has(css("#counting"))
      |> assert_text(css("#shoes"), ~r/^racer,runner$/)
      |> assert_text(css("#total"), ~r/^2$/)
    end)
    |> assert_text(css("#shoes"), ~r/^chalk$/)
    |> assert_text(css("#total"), ~r/^1$/)
    |> assert_ready()
    |> assert_same_page_load()
  end
end
