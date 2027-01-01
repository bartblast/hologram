defmodule HologramFeatureTests.ProcessActionsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.EmptyPage
  alias HologramFeatureTests.ProcessActionsDestinationPage
  alias HologramFeatureTests.ProcessActionsPage

  @all_reports "[:action_ended, 1, 2, 3]"

  defp assert_no_reports(session) do
    session
    |> assert_text(css("#log"), "[]")
    |> assert_text(css("#recorded"), "nil")
  end

  defp assert_reports(session) do
    session
    |> assert_text(css("#log"), @all_reports)
    |> assert_text(css("#recorded"), inspect(%{a: 1, b: 2}))
  end

  # The process makes four calls, and only the first one dropped is reported.
  defp assert_reports_dropped_for_other_user(session) do
    assert_script_result(session, "return globalThis.__processWarnings;", [
      "Hologram: dropped an action from a process started before the logged-in user changed, and won't report its later ones:"
    ])
  end

  defp leave(session) do
    session
    |> click(link("Destination link"))
    |> assert_page(ProcessActionsDestinationPage)
    |> assert_text("Process actions destination title")
  end

  # Keeps the warnings about dropped actions of processes, for the test to read.
  defp record_process_warnings(session) do
    execute_script(session, """
    globalThis.__processWarnings = [];
    const warn = console.warn;

    console.warn = (...args) => {
      if (String(args[0]).startsWith("Hologram: dropped an action from a process")) {
        globalThis.__processWarnings.push(args[0]);
      }

      warn(...args);
    };
    """)
  end

  # Ends once the process has made all its calls.
  defp release_reports(session) do
    session
    |> execute_script("globalThis.__releaseReports();")
    |> await_script("return globalThis.__reported === true;")
  end

  defp start_held_process(session) do
    session
    |> click(button("Report once released"))
    |> assert_text(css("#log"), "[:action_ended]")
    |> await_script("return typeof globalThis.__releaseReports === 'function';")
  end

  feature "a process shows its progress after the action that spawned it", %{session: session} do
    session =
      session
      |> visit(ProcessActionsPage)
      |> watch_shown("#log")
      |> click(button("Report progress"))
      |> assert_text(css("#log"), "[:action_ended, 25, 50, 75, 100]")

    assert shown(session) == [
             ["[]"],
             ["[:action_ended]"],
             ["[:action_ended, 25]"],
             ["[:action_ended, 25, 50]"],
             ["[:action_ended, 25, 50, 75]"],
             ["[:action_ended, 25, 50, 75, 100]"]
           ]
  end

  feature "a process runs an action of a component", %{session: session} do
    session
    |> visit(ProcessActionsPage)
    |> click(button("Report to component"))
    |> assert_text(css("#recorded"), inspect(%{a: 1, b: 2}))
  end

  feature "a process runs an action of the layout", %{session: session} do
    session
    |> visit(ProcessActionsPage)
    |> click(button("Report to layout"))
    |> assert_text(css("#layout_result"), inspect({:layout_action_2, %{a: 1, b: 2}}))
  end

  feature "a process's action waits for its component's unfinished action and sees its state", %{
    session: session
  } do
    session
    |> visit(ProcessActionsPage)
    |> click(button("Report while waiting"))
    |> assert_text(css("#log"), "[:action_ended, :from_process]")
  end

  feature "an action waits for an action of another component", %{session: session} do
    session
    |> visit(ProcessActionsPage)
    |> click(button("Ask component"))
    |> assert_text(css("#log"), "[:answered]")
    |> assert_text(css("#recorded"), ":asked")
  end

  feature "a process spawned by a process that has ended runs an action", %{session: session} do
    session
    |> visit(ProcessActionsPage)
    |> click(button("Report from nested process"))
    |> assert_text(css("#log"), "[:action_ended, :outer_ended]")
  end

  feature "a callback JavaScript calls runs an action", %{session: session} do
    session
    |> visit(ProcessActionsPage)
    |> click(button("Report from callback"))
    |> assert_text(css("#log"), "[:action_ended, :from_callback]")
  end

  feature "a cid of no component gives an uncaught error, and the process goes on", %{
    session: session
  } do
    session = visit(session, ProcessActionsPage)

    expected_report =
      ~s|** (ArgumentError) invalid action target, there is no component with CID: "no_such_cid"|

    # No Elixir function raises the error, so its report names none. The browser's log elides the
    # middle of the report, so only its end is matched there.
    assert_js_error(session, ~r/CID: "no_such_cid"\s+JavaScript stacktrace:/, fn ->
      click(session, button("Report to unknown cid"))
    end)

    assert_text(session, css(".hologram-error-overlay__content"), expected_report)
    refute_has(session, css(".hologram-error-overlay__content", text: "nil.nil/0"))

    assert_text(session, css("#log"), "[went_on: :ok]")
  end

  # The destination has the same cids, so an action that ran there would show.
  feature "the actions of a process whose page was left run on that page after Back", %{
    session: session
  } do
    session
    |> visit(ProcessActionsPage)
    |> start_held_process()
    |> leave()
    |> release_reports()
    |> assert_no_reports()
    |> go_back()
    |> assert_page(ProcessActionsPage)
    |> assert_reports()
  end

  feature "a process goes on running actions on its page after Back", %{session: session} do
    session
    |> visit(ProcessActionsPage)
    |> start_held_process()
    |> leave()
    |> go_back()
    |> assert_page(ProcessActionsPage)
    |> assert_text(css("#log"), "[:action_ended]")
    |> release_reports()
    |> assert_reports()
  end

  # The process ends with its document, so only what was stored with the left page can run.
  feature "the actions of a process whose page was left run after a full page load and Back", %{
    session: session
  } do
    session
    |> visit(ProcessActionsPage)
    |> start_held_process()
    |> leave()
    |> release_reports()
    |> mark_document()
    |> visit(EmptyPage)
    |> wait_for_unmarked_document()
    |> go_back()
    |> assert_page(ProcessActionsDestinationPage)
    |> assert_no_reports()
    |> go_back()
    |> assert_page(ProcessActionsPage)
    |> assert_reports()
  end

  feature "the actions of a process whose page was left are dropped after a login", %{
    session: session
  } do
    session
    |> visit(ProcessActionsPage)
    |> record_process_warnings()
    |> start_held_process()
    |> leave()
    |> click(button("Log in"))
    |> assert_text(css("#login_result"), "logged_in")
    |> release_reports()
    |> assert_reports_dropped_for_other_user()
    |> assert_no_reports()
    |> go_back()
    |> assert_page(ProcessActionsPage)
    |> assert_text(css("#recorded"), "nil")
    |> refute_has(css("#log", text: "1, 2, 3"))
  end

  feature "the actions of a process whose page was left are dropped after a logout", %{
    session: session
  } do
    session
    |> visit(ProcessActionsPage)
    |> click(button("Log in"))
    |> assert_text(css("#login_result"), "logged_in")
    |> record_process_warnings()
    |> start_held_process()
    |> leave()
    |> click(button("Log out"))
    |> assert_text(css("#login_result"), "logged_out")
    |> release_reports()
    |> assert_reports_dropped_for_other_user()
    |> assert_no_reports()
    |> go_back()
    |> assert_page(ProcessActionsPage)
    |> assert_text(css("#recorded"), "nil")
    |> refute_has(css("#log", text: "1, 2, 3"))
  end

  feature "the actions of a process are dropped after a logout on the same page", %{
    session: session
  } do
    session
    |> visit(ProcessActionsPage)
    |> click(button("Log in"))
    |> assert_text(css("#login_result"), "logged_in")
    |> record_process_warnings()
    |> start_held_process()
    |> click(button("Log out"))
    |> assert_text(css("#login_result"), "logged_out")
    |> release_reports()
    |> assert_reports_dropped_for_other_user()
    |> assert_text(css("#log"), "[:action_ended]")
    |> assert_text(css("#recorded"), "nil")
  end
end
