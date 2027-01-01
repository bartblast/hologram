defmodule HologramFeatureTests.ProcessesTest do
  # async: false - each test truncates the shared table.
  use HologramFeatureTests.TestCase, async: false

  alias HologramFeatureTests.Entities.Todo
  alias HologramFeatureTests.ProcessesPage

  # Todo references nothing, so it truncates alone.
  setup do
    truncate_entity_tables([Todo])
  end

  feature "a spawned process runs after the action that spawned it", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Run after action"))
    |> assert_text(css("#result"), "{:in_action, []}")
    |> await_result(:ran)
  end

  feature "processes send each other messages and wait for them", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Exchange messages"))
    |> await_result({[2, 4, 6], 3})
  end

  feature "a receive with no matching message times out", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Receive with timeout"))
    |> await_result(:timed_out)
  end

  feature "Process.sleep/1 pauses the process for the given time", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Sleep"))
    |> await_result({:ok, true})
  end

  feature "a process has a dictionary of its own", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Use dictionary"))
    |> assert_text(css("#result"), "{nil, :from_process, :from_action}")
  end

  feature "a waiting process gets the DOWN message of a monitor", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Monitor process"))
    |> await_result({:down, :my_reason})
  end

  feature "a special process answers after sys resumes it, and gives sys its state", %{
    session: session
  } do
    session
    |> visit(ProcessesPage)
    |> click(button("Suspend special process"))
    |> await_result({:my_state, {:from_callback, :my_state}})
  end

  feature "a suspended process answers a message only after it's resumed", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Suspend with Erlang"))
    |> assert_text(css("#result"), "{2, :no_answer, {:status, :suspended}, 4, 2}")
  end

  feature "IO.puts/2 sends the text to a process", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Puts to process"))
    |> await_result({:ok, "abc\n"})
  end

  feature ":ets.i/0 prints the tables from a process", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> record_console("log")
    |> click(button("List tables"))
    |> await_result(:ok)
    |> await_printed_text("id              name              type  size   mem      owner")
    |> await_printed_text("processes_page_results processes_page_results set   0 ")
  end

  feature "Process.list/0 lists the live processes", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("List processes"))
    |> assert_text(
      css("#result"),
      "%{has_killed?: false, has_self?: true, has_spawned?: true, same_count?: true}"
    )
  end

  feature "an action waits for a message", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Receive in action"))
    |> assert_text(css("#result"), "{:received, 123}")
  end

  feature "an action stops waiting for a message after the given time", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Receive or time out"))
    |> assert_text(css("#result"), ":timed_out")
  end

  feature "Process.sleep/1 pauses an action for the given time", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Pause in action"))
    |> assert_text(css("#result"), "{:ok, true}")
  end

  feature "Process.send_after/3 sends an action a message after the given time", %{
    session: session
  } do
    session
    |> visit(ProcessesPage)
    |> click(button("Send after delay"))
    |> assert_text(css("#result"), "{:received, true}")
  end

  feature "a waiting action gets the DOWN message of a monitor", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Monitor in action"))
    |> assert_text(css("#result"), "{:down, :my_reason}")
  end

  feature "IO.puts/2 in an action sends the text to a process", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Puts in action"))
    |> assert_text(css("#result"), ~S'{:ok, "abc\n"}')
  end

  # The console is recorded, so the crash report of the linked process isn't the error found.
  feature "a crash of a linked process fails the action", %{session: session} do
    session =
      session
      |> visit(ProcessesPage)
      |> record_console("error")

    assert_js_error(session, "(exit) {:my_linked_crash, ", fn ->
      click(session, button("Crash linked process"))
    end)

    await_printed_text(session, "(ErlangError) Erlang error: :my_linked_crash")
  end

  feature "an action that traps exits gets the crash of a linked process as a message", %{
    session: session
  } do
    session
    |> visit(ProcessesPage)
    |> record_console("error")
    |> click(button("Catch linked crash"))
    |> assert_text(css("#result"), ~s'{:trapped, "my linked crash", true}')
    |> await_printed_text("(RuntimeError) my linked crash")
  end

  # The page's actions share a process, so a flag left on would turn the second crash into a message too.
  feature "a crash of a linked process fails an action after one that trapped exits", %{
    session: session
  } do
    session =
      session
      |> visit(ProcessesPage)
      |> record_console("error")
      |> click(button("Catch linked crash"))
      |> assert_text(css("#result"), ~s'{:trapped, "my linked crash", true}')

    assert_js_error(session, "(exit) {:my_linked_crash, ", fn ->
      click(session, button("Crash linked process"))
    end)
  end

  feature "exit/1 in an action is reported as an uncaught error", %{session: session} do
    session = visit(session, ProcessesPage)

    assert_js_error(session, "(exit) :my_reason", fn ->
      click(session, button("Exit action"))
    end)
  end

  feature "a process that exits with a struct that can't be inspected keeps its reason", %{
    session: session
  } do
    session =
      session
      |> visit(ProcessesPage)
      |> record_console("error")
      |> click(button("End process with struct"))
      |> assert_text(css("#result"), "{:down, true}")

    # An exit isn't a crash, so it has no crash report.
    assert script_result(session, "return globalThis.__printed;") == []
  end

  feature "a process that throws a struct that can't be inspected keeps its reason", %{
    session: session
  } do
    session
    |> visit(ProcessesPage)
    |> record_console("error")
    |> click(button("Throw struct in process"))
    |> assert_text(css("#result"), "{:down, true, true}")
    |> await_printed_text(
      "{:nocatch, %{__struct__: HologramFeatureTests.InspectFixtures.ThrowingStruct, value: 1}}"
    )
    |> await_printed_text("(message derivation failed: ** (throw) :my_failure)")
  end

  # The task logs its crash itself, before it exits, so there is no crash report beside its own.
  feature "a task logs the struct that it throws when it can't be inspected", %{
    session: session
  } do
    session =
      session
      |> visit(ProcessesPage)
      |> record_console("error")
      |> click(button("Throw struct in task"))
      |> assert_text(css("#result"), "{:down, true, ")

    assert [[report]] = script_result(session, "return globalThis.__printed;")

    # The report can't be formatted, so it's printed as an Erlang term, like on the server.
    assert report =~ "[error] FORMATTER CRASH: {report,"
    assert report =~ "#{result_pid(session)}"
    assert report =~ "{nocatch,"
    assert report =~ "'Elixir.HologramFeatureTests.InspectFixtures.ThrowingStruct'"
  end

  # The report prints the reason as a term, so the message of the error isn't in it.
  feature "a task that raises an error whose message reads self() logs its own PID", %{
    session: session
  } do
    session =
      session
      |> visit(ProcessesPage)
      |> record_console("error")
      |> click(button("Crash task"))
      |> assert_text(css("#result"), "{:down, true, ")

    assert [[report]] = script_result(session, "return globalThis.__printed;")

    assert report =~ "[error] ** Task #PID#{result_pid(session)} terminating\n"
    assert report =~ "HologramFeatureTests.SelfExceptionFixture"
  end

  # The GenServer logs its crash itself too, so the message of its error has its own PID.
  feature "a GenServer whose last message can't be inspected logs its crash", %{
    session: session
  } do
    session =
      session
      |> visit(ProcessesPage)
      |> record_console("error")
      |> click(button("Crash GenServer"))
      |> assert_text(css("#result"), "{:down, true, ")

    assert [[report]] = script_result(session, "return globalThis.__printed;")

    pid = result_pid(session)

    assert report =~
             "[error] GenServer #PID#{pid} terminating\n** (HologramFeatureTests.SelfExceptionFixture) raised in #PID#{pid}\n"

    # The state isn't there, since the app logs at the warning level.
    assert String.ends_with?(
             report,
             ~s'\nLast message: {:"$gen_cast", {:crash, %{__struct__: HologramFeatureTests.InspectFixtures.ThrowingStruct, value: 1}}} (message derivation failed: ** (throw) :my_failure)'
           )
  end

  feature "exit/1 with a struct that can't be inspected in an action is reported as that exit", %{
    session: session
  } do
    session = visit(session, ProcessesPage)

    # The browser cuts the middle out of the message, so the page's own copy is read for the rest.
    assert_js_error(session, "(exit) %{__struct__: HologramFeatureTests.", fn ->
      click(session, button("End action with struct"))
    end)

    assert script_result(session, "return globalThis.Hologram.lastBoxedError;") == %{
             "module" => "exit",
             "message" =>
               "%{__struct__: HologramFeatureTests.InspectFixtures.ThrowingStruct, value: 1} (message derivation failed: ** (throw) :my_failure)"
           }
  end

  feature "a process runs while another one awaits a JS promise", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Await in process"))
    |> assert_text(css("#result"), "[computed: 6, awaited: 3]")
  end

  feature "a process awaits a JS promise in a callback", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Await in callback"))
    |> assert_text(css("#result"), "[1, 12, 3]")
  end

  feature "a process awaits a JS promise in a function called with apply/3", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Await through apply"))
    |> assert_text(css("#result"), "{3, true}")
  end

  feature "a process killed while it awaits a JS promise stays ended", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> click(button("Kill awaiting process"))
    |> assert_text(css("#result"), "{:killed, 7, nil, false}")
  end

  feature "a JS promise rejected with a JS error ends the process", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> record_console("error")
    |> click(button("Reject promise"))
    |> assert_text(css("#result"), ~s'{:down, "Error", "my rejection"}')
    |> await_printed_text("(Hologram.JSError) Error: my rejection")
  end

  feature "a process rescues the error of a callback called in an async JS function", %{
    session: session
  } do
    session
    |> visit(ProcessesPage)
    |> click(button("Rescue callback error"))
    |> assert_text(css("#result"), ~s'{:rescued, "my callback error"}')
  end

  feature "a process can't write to the database", %{session: session} do
    session
    |> visit(ProcessesPage)
    |> record_console("error")
    |> click(button("Write in process"))
    |> await_printed_text(
      "(Hologram.MisuseError) create was called in a spawned process - only an action's own code can write, not a process it spawned"
    )
    |> assert_count("#todos li", 0)
    |> click(button("Create todo"))
    |> assert_text(css("#result"), ~s({:created, "from action"}))

    # Writes are sent in order, so one from the process would be here by now.
    assert [%Todo{title: "from action"}] = await_server_todos(1)
  end

  feature "the action of a button that a process clicks can write to the database", %{
    session: session
  } do
    session
    |> visit(ProcessesPage)
    |> click(button("Click button in process"))
    |> assert_text(css("#result"), ~s({:created, "from action"}))
    |> assert_text(css("#todos"), "from action 0")

    assert [%Todo{title: "from action"}] = await_server_todos(1)
  end

  # Waits until the browser printed a line that contains the text. The first argument can be a format
  # string, with the text in one after it.
  defp await_printed_text(session, text) do
    script = """
    return globalThis.__printed.some((args) => args.join(" ").includes(#{Jason.encode!(text)}));
    """

    await_script_result(session, script, true)
  end

  # Reads the result again until the process has left it.
  defp await_result(session, result, attempts_left \\ 100) do
    expected_text = inspect(result: result)

    actual_text =
      session
      |> click(button("Read result"))
      |> script_result("return document.querySelector('#result').textContent;")

    cond do
      actual_text == expected_text ->
        session

      attempts_left == 0 ->
        flunk("Expected the process to leave #{expected_text}, but got #{actual_text}")

      true ->
        Process.sleep(50)
        await_result(session, result, attempts_left - 1)
    end
  end

  # The PID at the end of the result on the page, like "<0.5.0>".
  defp result_pid(session) do
    result = script_result(session, "return document.querySelector('#result').textContent;")
    [_match, pid] = Regex.run(~r/#PID(<.+>)}$/, result)

    pid
  end
end
