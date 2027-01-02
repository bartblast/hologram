defmodule HologramFeatureTests.ComponentProcessesTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ComponentProcessesPage
  alias HologramFeatureTests.EmptyPage

  @dismiss_overlay_button css("#hologram-uncaught-error-overlay button[aria-label='Dismiss']")

  # Looks for what the first component's process started. Goes through the second component, since an
  # action of the first one would end an outdated process of it before looking.
  defp assert_server_alive(session) do
    session
    |> click(css("#second_find_server"))
    |> assert_text(css("#second_result"), ~r/\A\{#PID<.+>, #Reference<.+>\}\z/)
  end

  # See assert_server_alive/1.
  defp assert_server_gone(session) do
    session
    |> click(css("#second_find_server"))
    |> assert_text(css("#second_result"), "{nil, :undefined}")
  end

  # Keeps the warnings about dropped messages, for the test to read. They start with "Hologram: ", so
  # record_console/2 would leave them out.
  defp record_dropped_message_warnings(session) do
    execute_script(session, """
    globalThis.__droppedMessageWarnings = [];
    const warn = console.warn;

    console.warn = (...args) => {
      if (String(args[0]).startsWith("Hologram: dropped a message")) {
        globalThis.__droppedMessageWarnings.push(args[0]);
      }

      warn(...args);
    };
    """)
  end

  defp save_pid(session, cid) do
    session
    |> click(css("##{cid}_save_pid"))
    |> assert_text(css("##{cid}_result"), ~r/\A#PID<.+>\z/)
  end

  defp saved_pid(session, cid) do
    script_result(session, "return document.querySelector('##{cid}_result').textContent;")
  end

  defp start_server(session) do
    session
    |> click(css("#first_start_server"))
    |> assert_text(css("#first_result"), ":started")
  end

  feature "the actions of a component run in the same process", %{session: session} do
    session
    |> visit(ComponentProcessesPage)
    |> save_pid("first")
    |> click(css("#first_compare_pids"))
    |> assert_text(css("#first_result"), "{true, true}")
  end

  feature "each component has a process of its own", %{session: session} do
    session =
      session
      |> visit(ComponentProcessesPage)
      |> save_pid("first")
      |> save_pid("second")

    assert saved_pid(session, "first") != saved_pid(session, "second")
  end

  feature "a later action uses the supervised server and the table an action made", %{
    session: session
  } do
    session
    |> visit(ComponentProcessesPage)
    |> start_server()
    |> click(css("#first_use_server"))
    |> assert_text(css("#first_result"), "{3, [my_key: 3]}")
  end

  feature "a crash ends what the component's process started and keeps the state", %{
    session: session
  } do
    session =
      session
      |> visit(ComponentProcessesPage)
      |> start_server()
      |> save_pid("first")
      |> assert_server_alive()

    pid = saved_pid(session, "first")

    assert_js_error(session, "(RuntimeError) my crash", fn ->
      click(session, css("#first_crash"))
    end)

    session
    |> click(@dismiss_overlay_button)
    |> assert_text(css("#first_result"), pid)
    |> assert_server_gone()
    |> click(css("#first_compare_pids"))
    |> assert_text(css("#first_result"), "{false, false}")
  end

  feature "a message no action waits for is dropped with a warning", %{session: session} do
    session
    |> visit(ComponentProcessesPage)
    |> record_dropped_message_warnings()
    |> click(css("#first_send_late_message"))
    |> assert_text(css("#first_result"), ":action_ended")
    |> await_script_result("return globalThis.__droppedMessageWarnings;", [
      ~s'Hologram: dropped a message that no action of HologramFeatureTests.Components.ComponentProcesses.Component1 (cid: "first") was waiting for: :my_message. To reach the component from a process, use Hologram.dispatch_action/3.'
    ])
    |> click(css("#first_receive_message"))
    |> assert_text(css("#first_result"), ":no_message")
  end

  # The state shown after Back is the one the page was left with, so the page was restored.
  feature "a component's process is still there after leaving the page and going back", %{
    session: session
  } do
    session
    |> visit(ComponentProcessesPage)
    |> start_server()
    |> click(link("Empty page link"))
    |> assert_page(EmptyPage)
    |> go_back()
    |> assert_page(ComponentProcessesPage)
    |> assert_text(css("#first_result"), ":started")
    |> click(css("#first_use_server"))
    |> assert_text(css("#first_result"), "{3, [my_key: 3]}")
  end

  feature "a component's process ends when another module takes its cid", %{session: session} do
    session
    |> visit(ComponentProcessesPage)
    |> start_server()
    |> assert_server_alive()
    |> click(button("Replace first"))
    |> assert_text(css("#first_result"), ":replaced")
    |> assert_server_gone()
  end

  feature "a login ends a component's process and keeps its state", %{session: session} do
    session =
      session
      |> visit(ComponentProcessesPage)
      |> start_server()
      |> save_pid("first")
      |> assert_server_alive()
      |> mark_this_page_load()

    pid = saved_pid(session, "first")

    session
    |> click(button("Log in"))
    |> assert_text(css("#login_result"), "logged_in")
    |> assert_text(css("#first_result"), pid)
    |> assert_server_gone()
    |> click(css("#first_compare_pids"))
    |> assert_text(css("#first_result"), "{false, false}")
    |> assert_same_page_load()
  end
end
