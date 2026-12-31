defmodule HologramFeatureTests.ProcessActionsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ProcessActionsPage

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
end
