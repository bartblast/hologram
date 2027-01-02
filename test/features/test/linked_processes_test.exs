defmodule HologramFeatureTests.LinkedProcessesTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.LinkedProcessesDestinationPage
  alias HologramFeatureTests.LinkedProcessesPage

  # Many times the interval the counters count at.
  @watch_time 300

  # The counts are in order with none missing, so the counter never started anew.
  defp assert_counted_in_order(session, counter) do
    counts = counts(session, counter)

    assert counts == Enum.to_list(1..length(counts))

    session
  end

  defp assert_paused(session, counter) do
    counts = counts(session, counter)
    sleep(session, @watch_time)

    assert counts(session, counter) == counts

    session
  end

  defp await_more_counts(session, counter) do
    count = length(counts(session, counter))

    await_script(session, "return (globalThis.__counts?.#{counter} ?? []).length > #{count + 2};")
  end

  # Ends once the page shows another count than it did when this was called.
  defp await_shown_count_change(session) do
    shown = script_result(session, "return document.querySelector('#count').textContent;")

    await_script(
      session,
      "return document.querySelector('#count').textContent !== '#{shown}';"
    )
  end

  defp counts(session, counter) do
    script_result(session, "return globalThis.__counts?.#{counter} ?? [];")
  end

  defp leave(session) do
    session
    |> click(link("Destination link"))
    |> assert_page(LinkedProcessesDestinationPage)
    |> assert_text("Linked processes destination title")
  end

  # Keeps the warnings about processes that no link to a component pauses, for the test to read.
  defp record_unlinked_warnings(session) do
    execute_script(session, """
    globalThis.__unlinkedWarnings = [];
    const warn = console.warn;

    console.warn = (...args) => {
      if (String(args[0]).startsWith("Hologram: a process keeps running")) {
        globalThis.__unlinkedWarnings.push(args);
      }

      warn(...args);
    };
    """)
  end

  defp start_counter(session, counter) do
    session
    |> click(button("Start #{counter} counter"))
    |> await_more_counts(counter)
  end

  feature "a linked process pauses while its page is left and goes on after Back", %{
    session: session
  } do
    session
    |> visit(LinkedProcessesPage)
    |> record_unlinked_warnings()
    |> start_counter("linked")
    |> leave()
    |> assert_paused("linked")
    |> go_back()
    |> assert_page(LinkedProcessesPage)
    |> await_more_counts("linked")
    |> await_shown_count_change()
    |> assert_counted_in_order("linked")
    |> assert_script_result("return globalThis.__unlinkedWarnings;", [])
  end

  feature "a supervised server pauses while its page is left and goes on after Back", %{
    session: session
  } do
    session
    |> visit(LinkedProcessesPage)
    |> start_counter("supervised")
    |> leave()
    |> assert_paused("supervised")
    |> go_back()
    |> assert_page(LinkedProcessesPage)
    |> await_more_counts("supervised")
    |> await_shown_count_change()
    |> assert_counted_in_order("supervised")
  end

  feature "an unlinked process keeps running after its page is left, with one warning", %{
    session: session
  } do
    session
    |> visit(LinkedProcessesPage)
    |> record_unlinked_warnings()
    |> start_counter("unlinked")
    |> assert_script_result("return globalThis.__unlinkedWarnings;", [])
    |> leave()
    |> await_more_counts("unlinked")
    |> assert_script_result("return globalThis.__unlinkedWarnings;", [
      [
        "Hologram: a process keeps running and dispatched an action after its page has been left, since it isn't linked to a component of the page in a way that pauses it. To pause it while the page is left, start it in an action with spawn_link or start_link. The action:",
        ":show_count"
      ]
    ])
  end

  # The counter shows that all the page's processes go on for as long as the action waits.
  feature "an action waiting for a linked process when its page is left shows its result after Back",
          %{session: session} do
    session
    |> visit(LinkedProcessesPage)
    |> start_counter("linked")
    |> click(button("Ask linked process"))
    |> await_script("return typeof globalThis.__releaseAnswer === 'function';")
    |> leave()
    |> await_more_counts("linked")
    |> execute_script("globalThis.__releaseAnswer();")
    |> await_script("return globalThis.__answered === true;")
    |> assert_paused("linked")
    |> go_back()
    |> assert_page(LinkedProcessesPage)
    |> assert_text(css("#answer"), ":answered")
    |> await_more_counts("linked")
    |> assert_counted_in_order("linked")
  end

  feature "a login ends the paused processes of a left page", %{session: session} do
    session
    |> visit(LinkedProcessesPage)
    |> start_counter("linked")
    |> start_counter("supervised")
    |> leave()
    |> click(button("Find counters"))
    |> assert_text(css("#found"), ~r/\A\{#PID<.+>, #PID<.+>\}\z/)
    |> click(button("Log in"))
    |> assert_text(css("#login_result"), "logged_in")
    |> click(button("Find counters"))
    |> assert_text(css("#found"), "{nil, nil}")
  end
end
