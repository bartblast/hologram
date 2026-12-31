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
    |> await_result({nil, :from_process})
    |> click(button("Read own dictionary"))
    |> assert_text(css("#result"), "{:own, :from_action}")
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

  feature "an action can't wait for a message", %{session: session} do
    session = visit(session, ProcessesPage)

    assert_js_error(session, "the root process can't wait for a message", fn ->
      click(session, button("Receive in action"))
    end)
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

  # Waits until the browser printed a line that contains the text.
  defp await_printed_text(session, text) do
    script = """
    return globalThis.__printed.some((args) => String(args[0]).includes(#{Jason.encode!(text)}));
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
end
