defmodule HologramFeatureTests.LazySearchTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.LazySearchPage

  setup do
    truncate_entity_tables([Shoe])
  end

  defp create_shoe(name, price) do
    %{category: "any", name: name, price: price}
    |> Shoe.new()
    |> DB.create!()
  end

  defp ask_ready(session, answer) do
    session
    |> click(button("Ask now"))
    |> assert_text(css("#ready_in_action"), answer)
  end

  defp ask_ready_around_search(session, term, answers) do
    session
    |> click(button("Ask around #{term} search"))
    |> assert_text(css("#term"), ~r/^#{term}$/)
    |> assert_text(css("#ready_in_action"), answers)
  end

  # Opens the page and waits until it asked for its query and stored the rows found, then holds the
  # sync requests, so only a later search is held. A search that finds no rows stores none, so the
  # request itself is waited for too: the browser lists it once it was answered.
  defp visit_search(session, term, found_shoes) do
    session
    |> visit(LazySearchPage, initial_term: term)
    |> await_local_fill()
    |> await_script(
      "return performance.getEntriesByType('resource').some((entry) => entry.name.endsWith('/hologram/sync'));"
    )
    |> await_stored_rows(Shoe, found_shoes)
    |> mark_this_page_load()
    |> hold_sync_requests()
    |> watch_shown("#search")
  end

  defp search(session, term) do
    session
    |> click(button("Search #{term}"))
    |> assert_text(css("#term"), ~r/^#{term}$/)
    |> await_held_sync_request()
  end

  # Waits for the line of text the new answer brings, which a held search must not show before.
  defp release_and_await(session, selector, text) do
    session
    |> release_sync_requests()
    |> assert_text(css(selector), text)
    |> assert_same_page_load()
  end

  feature "keeps the old results until the new ones are ready, then shows them in one step",
          %{session: session} do
    create_shoe("hiking boot", 40)
    create_shoe("rain boot", 90)
    runner = create_shoe("road runner", 30)
    racer = create_shoe("trail runner", 80)

    session =
      session
      |> visit_search("runner", [runner, racer])
      |> search("boot")
      |> assert_text(css("#shoes"), ~r/^road runner,trail runner$/)
      |> assert_has(css("#searching"))
      |> release_and_await("#shoes", ~r/^hiking boot,rain boot$/)

    assert shown(session) == [
             ["Term: runner", "Shoes: road runner,trail runner", "Cheap: road runner"],
             [
               "Term: boot",
               "Shoes: road runner,trail runner",
               "Searching",
               "Cheap: road runner"
             ],
             ["Term: boot", "Shoes: hiking boot,rain boot", "Cheap: hiking boot"]
           ]
  end

  # The old search has no results, so an unguarded message would stay on screen over the new search.
  feature "hides the messages of an empty search until the new one is ready",
          %{session: session} do
    create_shoe("hiking boot", 40)

    session =
      session
      |> visit_search("runner", [])
      |> assert_text(css("#no_results"), "No results")
      |> search("boot")
      |> refute_has(css("#no_results"))
      |> refute_has(css("#no_cheap_shoes"))
      |> release_and_await("#shoes", ~r/^hiking boot$/)

    assert shown(session) == [
             ["Term: runner", "Shoes:", "No results", "Cheap:", "No cheap shoes"],
             ["Term: boot", "Shoes:", "Searching", "Cheap:"],
             ["Term: boot", "Shoes: hiking boot", "Cheap: hiking boot"]
           ]
  end

  feature "says a search has no results only once it is ready", %{session: session} do
    runner = create_shoe("road runner", 30)

    session =
      session
      |> visit_search("runner", [runner])
      |> search("sandal")
      |> release_and_await("#no_results", "No results")

    assert shown(session) == [
             ["Term: runner", "Shoes: road runner", "Cheap: road runner"],
             ["Term: sandal", "Shoes: road runner", "Searching", "Cheap: road runner"],
             ["Term: sandal", "Shoes:", "No results", "Cheap:", "No cheap shoes"]
           ]
  end

  # The child filters its prop, so its message follows the readiness of the parent's field.
  feature "hides a child's message about the results it was passed until the new ones are ready",
          %{session: session} do
    create_shoe("hiking boot", 40)
    runner = create_shoe("road runner", 90)

    session =
      session
      |> visit_search("runner", [runner])
      |> assert_text(css("#no_cheap_shoes"), "No cheap shoes")
      |> search("boot")
      |> assert_text(css("#shoes"), ~r/^road runner$/)
      |> refute_has(css("#no_cheap_shoes"))
      |> release_and_await("#cheap_shoes", ~r/^hiking boot$/)

    assert shown(session) == [
             ["Term: runner", "Shoes: road runner", "Cheap:", "No cheap shoes"],
             ["Term: boot", "Shoes: road runner", "Searching", "Cheap:"],
             ["Term: boot", "Shoes: hiking boot", "Cheap: hiking boot"]
           ]
  end

  feature "tells an action whether the field is ready", %{session: session} do
    create_shoe("hiking boot", 40)
    runner = create_shoe("road runner", 30)

    session
    |> visit_search("runner", [runner])
    |> ask_ready(~r/^true$/)
    |> search("boot")
    |> ask_ready(~r/^false$/)
    |> release_and_await("#shoes", ~r/^hiking boot$/)
    |> ask_ready(~r/^true$/)
  end

  # The runner search is answered already, so going back to it makes the field ready at once, but
  # only for the next action.
  feature "keeps what it tells an action until the action ends", %{session: session} do
    create_shoe("hiking boot", 40)
    runner = create_shoe("road runner", 30)

    session
    |> visit_search("runner", [runner])
    |> ask_ready_around_search("boot", ~r/^true,true$/)
    |> await_held_sync_request()
    |> ask_ready(~r/^false$/)
    |> ask_ready_around_search("runner", ~r/^false,false$/)
    |> ask_ready(~r/^true$/)
    |> assert_same_page_load()
  end
end
