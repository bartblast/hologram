defmodule HologramFeatureTests.ActionsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.Actions.LateResultDestinationPage
  alias HologramFeatureTests.Actions.LateResultPage
  alias HologramFeatureTests.Actions.Page1
  alias HologramFeatureTests.Actions.Page10
  alias HologramFeatureTests.Actions.Page11
  alias HologramFeatureTests.Actions.Page12
  alias HologramFeatureTests.Actions.Page13
  alias HologramFeatureTests.Actions.Page14
  alias HologramFeatureTests.Actions.Page15
  alias HologramFeatureTests.Actions.Page16
  alias HologramFeatureTests.Actions.Page17
  alias HologramFeatureTests.Actions.Page18
  alias HologramFeatureTests.Actions.Page19
  alias HologramFeatureTests.Actions.Page2
  alias HologramFeatureTests.Actions.Page20
  alias HologramFeatureTests.Actions.Page21
  alias HologramFeatureTests.Actions.Page22
  alias HologramFeatureTests.Actions.Page23
  alias HologramFeatureTests.Actions.Page24
  alias HologramFeatureTests.Actions.Page25
  alias HologramFeatureTests.Actions.Page26
  alias HologramFeatureTests.Actions.Page27
  alias HologramFeatureTests.Actions.Page28
  alias HologramFeatureTests.Actions.Page29
  alias HologramFeatureTests.Actions.Page3
  alias HologramFeatureTests.Actions.Page4
  alias HologramFeatureTests.Actions.Page5
  alias HologramFeatureTests.Actions.Page6
  alias HologramFeatureTests.Actions.Page7
  alias HologramFeatureTests.Actions.Page8
  alias HologramFeatureTests.Actions.Page9

  defp assert_delayed_actions_ran(session) do
    session
    |> assert_text(css("#layout_result"), ~s/"layout_action_ran"/)
    |> assert_text(css("#component_21_result"), ~s/"component_action_ran"/)
    |> assert_text(css("#page_result"), ~s/"page_action_ran"/)
  end

  defp assert_slow_results_ran(session) do
    session
    |> assert_text(css("#layout_result"), ~s/"layout_result_ran"/)
    |> assert_text(css("#component_result"), ~s/"component_result_ran"/)
    |> assert_text(css("#page_result"), ~s/"page_result_ran"/)
    |> assert_text(css("#page_busy"), "false")
  end

  defp click_delayed_action_buttons(session) do
    session
    |> click(button("Run delayed layout action"))
    |> click(button("Run delayed component action"))
    |> click(button("Run delayed page action"))
  end

  defp click_slow_action_buttons(session) do
    session
    |> click(button("Run slow layout action"))
    |> click(button("Run slow component action"))
    |> click(button("Run slow page action"))
    |> assert_text(css("#page_busy"), "true")
  end

  # Makes the slow actions await until settle_slow_actions/2 rather than for a fixed time.
  defp hold_slow_actions(session) do
    execute_script(session, "globalThis.pendingSlowValues = [];")
  end

  # The actions end in microtasks, which the browser runs before it takes the next command of the
  # test, so their results are in once this returns.
  defp settle_slow_actions(session, expected_count) do
    script = """
    const pendingSlowValues = globalThis.pendingSlowValues.splice(0);
    pendingSlowValues.forEach((settle) => settle());

    return pendingSlowValues.length;
    """

    execute_script(session, script, [], fn count -> assert count == expected_count end)
  end

  describe "syntax" do
    feature "text syntax", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='page_action_1']"))
      |> assert_text(
        css("#page_result"),
        ~r/\{:page_action_1, %\{event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "expression shorthand syntax without params", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='page_action_2']"))
      |> assert_text(
        css("#page_result"),
        ~r/\{:page_action_2, %\{event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "expression shorthand syntax with params", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='page_action_3']"))
      |> assert_text(
        css("#page_result"),
        ~r/\{:page_action_3, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "expression longhand syntax", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='page_action_4']"))
      |> assert_text(
        css("#page_result"),
        ~r/\{:page_action_4, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "multi-chunk syntax", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='page_action_5']"))
      |> assert_text(
        css("#page_result"),
        ~r/\{:page_action_5, %\{event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end
  end

  describe "layout action" do
    feature "triggered from layout (default target)", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='layout_action_1']"))
      |> assert_text(
        css("#layout_result"),
        ~r/\{:layout_action_1, %\{event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "triggered from page", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='layout_action_2']"))
      |> assert_text(
        css("#layout_result"),
        ~r/\{:layout_action_2, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "triggered from component", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='layout_action_3']"))
      |> assert_text(
        css("#layout_result"),
        ~r/\{:layout_action_3, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end
  end

  describe "page action" do
    # Covered in preceding (syntax) tests:
    # feature "triggered from page (default target)"

    feature "triggered from layout", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='page_action_6']"))
      |> assert_text(
        css("#page_result"),
        ~r/\{:page_action_6, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "triggered from component", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='page_action_7']"))
      |> assert_text(
        css("#page_result"),
        ~r/\{:page_action_7, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end
  end

  describe "component action" do
    feature "triggered from layout", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='component_1_action_3']"))
      |> assert_text(
        css("#component_1_result"),
        ~r/\{:component_1_action_3, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "triggered from page", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='component_1_action_2']"))
      |> assert_text(
        css("#component_1_result"),
        ~r/\{:component_1_action_2, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "triggered from component (default target)", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='component_1_action_1']"))
      |> assert_text(
        css("#component_1_result"),
        ~r/\{:component_1_action_1, %\{event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end
  end

  describe "component struct mutations" do
    feature "emitted context", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='page_action_8']"))
      |> assert_text(css("#component_1_prop_1"), ":updated_value")
    end

    feature "next action", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='page_action_9']"))
      |> assert_text(css("#page_result"), ~s/{:page_action_10, %{x: 10, y: 20}}/)
    end

    feature "next action executes exactly once", %{session: session} do
      session
      |> visit(Page19)
      |> click(button("Run Page 19 Action A"))
      |> assert_text(css("#page_result"), "{:page_19_action_b, 1}")
      |> click(button("Run Page 19 Action C"))
      |> assert_text(css("#page_result"), "{:page_19_action_c, 1}")
    end

    feature "next command", %{session: session} do
      session
      |> visit(Page1)
      |> click(css("button[id='page_action_11']"))
      |> assert_text(css("#page_result"), ~s/{:page_action_12, %{x: 10, y: 20}}/)
    end

    # Covered in navigation test suite
    # feature "next page"

    # Covered in preceding (syntax) tests:
    # feature "state"
  end

  describe "actions queued in server-side init/3" do
    feature "page init/3, target not specified", %{session: session} do
      session
      |> visit(Page2)
      |> assert_text(css("#page_result"), ~s'{:page_action_result, %{queued_from: :page}}')
    end

    feature "page init/3, target is specified", %{session: session} do
      session
      |> visit(Page3)
      |> assert_text(
        css("#component_1_result"),
        ~s'{:component_1_action_result, %{queued_from: :page}}'
      )
    end

    feature "page init/3 action executes exactly once", %{session: session} do
      session
      |> visit(Page16)
      |> assert_text(css("#page_result"), "{:page_16_action_a, 1}")
      |> click(button("Run Page 16 Action B"))
      |> assert_text(css("#page_result"), "{:page_16_action_b, 1}")
    end

    feature "component init/3, target not specified", %{session: session} do
      session
      |> visit(Page4)
      |> assert_text(
        css("#component_2_result"),
        ~s'{:component_2_action_result, %{queued_from: :component_2}}'
      )
    end

    feature "component init/3, target is specified", %{session: session} do
      session
      |> visit(Page5)
      |> assert_text(
        css("#component_4_result"),
        ~s'{:component_4_action_result, %{queued_from: :component_3}}'
      )
    end

    feature "component init/3 action executes exactly once", %{session: session} do
      session
      |> visit(Page17)
      |> assert_text(css("#component_19_result"), "{:component_19_action_a, 1}")
      |> click(button("Run Component 19 Action B"))
      |> assert_text(css("#component_19_result"), "{:component_19_action_b, 1}")
    end

    # The order of execution is based on CIDs in ascending alphabetical order
    # (page's CID is "page", layout's CID is "layout")
    feature "all actions queued in server-side inits are executed in deterministic order", %{
      session: session
    } do
      session
      |> visit(Page6)
      |> assert_text(
        css("#combined_result"),
        "[:component_5_action_executed, :component_9_action_executed, :layout_action_executed, :component_7_action_executed, :page_action_executed, :component_6_action_executed]"
      )
    end
  end

  describe "actions queued in component client-side init/2" do
    feature "target not specified", %{session: session} do
      session
      |> visit(Page8)
      |> assert_text("Component11 is hidden")
      |> click(button("Show component"))
      |> assert_text(
        css("#component_11_result"),
        ~s'{:component_11_action_result, %{queued_from: :component_11}}'
      )
    end

    feature "target specified", %{session: session} do
      session
      |> visit(Page7)
      |> assert_text(css("#page_result"), "nil")
      |> assert_text("Component10 is hidden")
      |> click(button("Show component"))
      |> assert_text(
        css("#page_result"),
        ~s'{:page_action_result, %{queued_from: :component_10}}'
      )
    end

    feature "component init/2 action executes exactly once", %{session: session} do
      session
      |> visit(Page18)
      |> assert_text("Component20 is hidden")
      |> click(button("Show component"))
      |> assert_text(css("#component_20_result"), "{:component_20_action_a, 1}")
      |> click(button("Run Component 20 Action B"))
      |> assert_text(css("#component_20_result"), "{:component_20_action_b, 1}")
    end

    # The order of execution is based on queued order (not on CIDs in ascending alphabetical order as for init/3)
    feature "all actions queued in client-side inits are executed in deterministic order", %{
      session: session
    } do
      session
      |> visit(Page9)
      |> assert_text(css("#combined_result"), "[]")
      |> assert_text("Components are hidden")
      |> click(button("Show components"))
      |> assert_text(
        css("#combined_result"),
        "[:component_12_action_executed, :component_14_action_executed, :component_16_action_executed, :component_13_action_executed]"
      )
    end
  end

  describe "with delay" do
    feature "queued in page init/3", %{session: session} do
      session
      |> visit(Page10)
      |> assert_text(css("#result"), "nil")
      |> sleep(2_000)
      |> assert_text(css("#result"), "nil")
      |> sleep(1_000)
      |> assert_text(css("#result"), ":delayed_action_10_executed")
    end

    feature "queued in component init/3", %{session: session} do
      session
      |> visit(Page11)
      |> assert_text(css("#result"), "nil")
      |> sleep(2_000)
      |> assert_text(css("#result"), "nil")
      |> sleep(1_000)
      |> assert_text(css("#result"), ":delayed_action_11_executed")
    end

    feature "queued in component init/2", %{session: session} do
      session
      |> visit(Page12)
      |> assert_text(css("#result"), "nil")
      |> click(button("Show component"))
      |> assert_text(css("#result"), "nil")
      |> sleep(2_000)
      |> assert_text(css("#result"), "nil")
      |> sleep(1_000)
      |> assert_text(css("#result"), ":delayed_action_12_executed")
    end

    feature "queued in another action", %{session: session} do
      session
      |> visit(Page14)
      |> assert_text(css("#result"), "nil")
      |> click(button("Run instant action"))
      |> assert_text(css("#result"), "nil")
      |> sleep(2_000)
      |> assert_text(css("#result"), "nil")
      |> sleep(1_000)
      |> assert_text(css("#result"), ":delayed_action_14_executed")
    end

    feature "queued in command", %{session: session} do
      session
      |> visit(Page13)
      |> assert_text(css("#result"), "nil")
      |> click(button("Push command"))
      |> assert_text(css("#result"), "nil")
      |> sleep(2_000)
      |> assert_text(css("#result"), "nil")
      |> sleep(1_000)
      |> assert_text(css("#result"), ":delayed_action_13_executed")
    end

    feature "queued in template", %{session: session} do
      session
      |> visit(Page15)
      |> assert_text(css("#result"), "nil")
      |> click(button("Run delayed action"))
      |> assert_text(css("#result"), "nil")
      |> sleep(2_000)
      |> assert_text(css("#result"), "nil")
      |> sleep(1_000)
      |> assert_text(css("#result"), ":delayed_action_15_executed")
    end
  end

  describe "pending actions and navigation" do
    # Positive control for the cancellation scenarios that follow: the same click schedules a
    # dispatch that fires when the user stays put.
    feature "a pending delayed action fires when the user stays on the page", %{session: session} do
      session
      |> visit(Page20)
      |> assert_text(css("#layout_result"), "nil")
      |> click(button("Run delayed layout action"))
      |> assert_text(css("#layout_result"), "nil")
      |> sleep(2_000)
      |> assert_text(css("#layout_result"), "nil")
      |> sleep(1_500)
      |> assert_text(css("#layout_result"), ~s/"layout_action_ran"/)
    end

    # The layout's cid is the same string on both pages, so the destination's registry answers
    # for it - a target that still resolves is no evidence the dispatch is still valid. Waiting
    # out the rest of the delay on the destination proves the dispatch was cancelled rather than
    # merely deferred: the layout is re-rendered there, so a post-navigation fire would show up
    # in its result.
    feature "navigating to another page cancels a pending action targeting the layout",
            %{session: session} do
      session
      |> visit(Page20)
      |> click(button("Run delayed layout action"))
      |> click(link("Page 21 link"))
      |> assert_page(Page21)
      |> assert_text("Page 21 title")
      |> sleep(3_500)
      |> assert_text(css("#layout_result"), "nil")
    end

    # The component is mounted on one page only, so after the navigation its cid is registered
    # nowhere and the dispatch resolves to nothing at all. Interacting with the destination
    # afterwards is what reads the browser log - an uncaught error from the stale dispatch
    # surfaces as a Wallaby.JSError on the next command, whatever the page shows.
    feature "navigating to another page cancels a pending action whose component is gone",
            %{session: session} do
      session
      |> visit(Page20)
      |> click(button("Run delayed component action"))
      |> click(link("Page 21 link"))
      |> assert_page(Page21)
      |> sleep(3_500)
      |> assert_text("Page 21 title")
    end

    # Going back restores the registry from a snapshot rather than from mount data, reaching the
    # cancellation down a different path than a forward navigation does.
    feature "going back to another page cancels a pending action targeting the layout",
            %{session: session} do
      session
      |> visit(Page21)
      |> click(link("Page 20 link"))
      |> assert_page(Page20)
      |> click(button("Run delayed layout action"))
      |> go_back()
      |> assert_page(Page21)
      |> sleep(3_500)
      |> assert_text(css("#layout_result"), "nil")
    end

    # The page cid resolves on the destination too, but to a different module - one with no
    # clause for the action the previous page scheduled. A dispatch that survives the navigation
    # raises there rather than merely doing the wrong thing.
    feature "navigating to another page cancels a pending action targeting the page",
            %{session: session} do
      session
      |> visit(Page20)
      |> click(button("Run delayed page action"))
      |> click(link("Page 21 link"))
      |> assert_page(Page21)
      |> sleep(3_500)
      |> assert_text("Page 21 title")
    end

    # A snapshot takes along the actions its page still waits for. Back comes well within the delay
    # here, so they run on the restored page once the rest of it has passed.
    feature "going back before the delay runs out runs the pending actions on the restored page",
            %{session: session} do
      session
      |> visit(Page20)
      |> click_delayed_action_buttons()
      |> click(link("Page 21 link"))
      |> assert_page(Page21)
      |> go_back()
      |> assert_page(Page20)
      |> assert_delayed_actions_ran()
    end

    # The delay keeps running while the user is away, so the actions are overdue by the time of
    # Back. The nil on the destination shows that the layout action has not run there instead.
    feature "going back after the delay ran out runs the pending actions on the restored page",
            %{session: session} do
      session
      |> visit(Page20)
      |> click_delayed_action_buttons()
      |> click(link("Page 21 link"))
      |> assert_page(Page21)
      |> sleep(3_500)
      |> assert_text(css("#layout_result"), "nil")
      |> go_back()
      |> assert_page(Page20)
      |> assert_delayed_actions_ran()
    end

    feature "going forward runs the pending actions on the restored page", %{session: session} do
      session
      |> visit(Page21)
      |> click(link("Page 20 link"))
      |> assert_page(Page20)
      |> click_delayed_action_buttons()
      |> go_back()
      |> assert_page(Page21)
      |> go_forward()
      |> assert_page(Page20)
      |> assert_delayed_actions_ran()
    end

    # The test's session runs Chrome with the back/forward cache turned off, so Back loads a new
    # document, which has none of the old one's timers and finds the actions in the stored snapshot.
    # The mark makes the test fail if the browser still brings the old document back.
    @sessions [[capabilities: capabilities_without_back_forward_cache()]]
    feature "going back from a page outside the app runs the pending actions on the restored page",
            %{session: session} do
      session
      |> visit(Page20)
      |> mark_document()
      |> click_delayed_action_buttons()
      |> click(link("External link"))
      |> assert_text("External Page")
      |> go_back()
      |> assert_page(Page20)
      |> wait_for_unmarked_document()
      |> assert_delayed_actions_ran()
    end

    # Positive control for the continuation drop below: the same click arms a continuation that
    # fires when the user stays put, proving the fixture schedules a real one.
    feature "an async action's continuation fires when the user stays on the page",
            %{session: session} do
      session
      |> visit(Page22)
      |> click(button("Run async continuation action"))
      |> assert_text(css("#result"), "nil")
      |> sleep(3_000)
      |> assert_text(css("#result"), ":async_continuation_ran")
    end

    # The await spans the navigation, so the parent settles only after the swap - a window the
    # timer cancellation never covered, no timer being armed yet when it ran. The parent settles on
    # a page that has been left, so its whole result is dropped before the continuation is ever
    # put; on the destination the continuation would raise, Page21 having no action clause for it,
    # which the post-sleep command would surface from the browser log as a Wallaby.JSError.
    feature "navigating to another page drops the continuation of an async action",
            %{session: session} do
      session
      |> visit(Page22)
      |> click(button("Run async continuation action"))
      |> click(link("Page 21 link"))
      |> assert_page(Page21)
      |> sleep(3_000)
      |> assert_text("Page 21 title")
    end
  end

  # Each slow action awaits 3 seconds before producing its result, and each drop test waits 3.5
  # after navigating, so the result settles on the page navigated to. A surviving component result
  # faults on the registry write there, and a surviving command fails on the server and raises on
  # the client; both surface as a Wallaby.JSError on the first Wallaby call after the wait. A
  # surviving layout or page result raises nothing, so those tests read the result the destination
  # renders. A surviving navigation pulls the browser off the destination.
  describe "result after navigation" do
    # Positive control for the component drop below: the same button's result lands when the user
    # stays put, proving the fixture runs a real slow action whose result is written.
    feature "a slow component action's result lands when the user stays on the page",
            %{session: session} do
      session
      |> visit(LateResultPage)
      |> click(button("Run slow component action"))
      |> assert_text(css("#component_result"), "nil")
      |> assert_text(css("#component_result"), ~s/"component_result_ran"/)
    end

    # Positive control for the layout drops below, which read the same result: without it, an
    # action that never wrote would leave "nil" there too.
    feature "a slow layout action's result lands when the user stays on the page",
            %{session: session} do
      session
      |> visit(LateResultPage)
      |> click(button("Run slow layout action"))
      |> assert_text(css("#layout_result"), "nil")
      |> assert_text(css("#layout_result"), ~s/"layout_result_ran"/)
    end

    # Positive control for the page drop below, which reads the same result: without it, an action
    # that never wrote would leave "nil" there too.
    feature "a slow page action's result lands when the user stays on the page",
            %{session: session} do
      session
      |> visit(LateResultPage)
      |> click(button("Run slow page action"))
      |> assert_text(css("#page_result"), "nil")
      |> assert_text(css("#page_result"), ~s/"page_result_ran"/)
    end

    # Positive control for the command drop: the command the result puts is sent and its reply
    # lands when the user stays put.
    feature "a slow action's command lands when the user stays on the page",
            %{session: session} do
      session
      |> visit(LateResultPage)
      |> click(button("Run slow command action"))
      |> assert_text(css("#page_result"), "nil")
      |> assert_text(css("#page_result"), ~s/"page_command_ran"/)
    end

    # Positive control for the navigation drop: the navigation the result puts happens when the
    # user stays put.
    feature "a slow action's navigation lands when the user stays on the page",
            %{session: session} do
      session
      |> visit(LateResultPage)
      |> click(button("Run slow navigating action"))
      |> assert_page(Page21)
      |> assert_text("Page 21 title")
    end

    # The component is mounted on the late result page only, so a surviving result targets a cid
    # the destination's registry does not hold and faults there.
    feature "navigating to another page drops the result of an action targeting a component",
            %{session: session} do
      session
      |> visit(LateResultPage)
      |> click(button("Run slow component action"))
      |> click(link("Destination link"))
      |> assert_page(LateResultDestinationPage)
      |> sleep(3_500)
      |> assert_text("Late result destination title")
    end

    # The layout cid resolves on the destination too, to a new instance of the same module, so a
    # surviving result would not raise: it would show on the destination's layout.
    feature "navigating to another page drops the result of an action targeting the layout",
            %{session: session} do
      session
      |> visit(LateResultPage)
      |> click(button("Run slow layout action"))
      |> click(link("Destination link"))
      |> assert_page(LateResultDestinationPage)
      |> sleep(3_500)
      |> assert_text(css("#layout_result"), "nil")
    end

    # The page cid resolves on the destination too, to a module that renders the same key, so a
    # surviving result would show there.
    feature "navigating to another page drops the result of an action targeting the page",
            %{session: session} do
      session
      |> visit(LateResultPage)
      |> click(button("Run slow page action"))
      |> click(link("Destination link"))
      |> assert_page(LateResultDestinationPage)
      |> sleep(3_500)
      |> assert_text(css("#page_result"), "nil")
    end

    # The destination has no command clause, so a surviving command fails on the server and the
    # client raises on its reply.
    feature "navigating to another page drops the command an action's result puts",
            %{session: session} do
      session
      |> visit(LateResultPage)
      |> click(button("Run slow command action"))
      |> click(link("Destination link"))
      |> assert_page(LateResultDestinationPage)
      |> sleep(3_500)
      |> assert_text("Late result destination title")
    end

    # A surviving navigation would take the browser to Page21.
    feature "navigating to another page drops the navigation an action's result puts",
            %{session: session} do
      session
      |> visit(LateResultPage)
      |> click(button("Run slow navigating action"))
      |> click(link("Destination link"))
      |> assert_page(LateResultDestinationPage)
      |> sleep(3_500)
      |> assert_page(LateResultDestinationPage)
      |> assert_text("Late result destination title")
    end

    # Going back restores the registry from a snapshot rather than from mount data, so the result
    # settles after a transition that reached the epoch bump down a different path.
    feature "going back to another page drops the result of an action targeting the layout",
            %{session: session} do
      session
      |> visit(LateResultDestinationPage)
      |> click(link("Late result link"))
      |> assert_page(LateResultPage)
      |> click(button("Run slow layout action"))
      |> go_back()
      |> assert_page(LateResultDestinationPage)
      |> sleep(3_500)
      |> assert_text(css("#layout_result"), "nil")
    end

    # The actions settle only once the page is restored.
    feature "going back before the slow actions settle lands their results on the restored page",
            %{session: session} do
      session
      |> visit(LateResultPage)
      |> hold_slow_actions()
      |> click_slow_action_buttons()
      |> click(link("Destination link"))
      |> assert_page(LateResultDestinationPage)
      |> go_back()
      |> assert_page(LateResultPage)
      |> assert_text(css("#page_busy"), "true")
      |> settle_slow_actions(3)
      |> assert_slow_results_ran()
    end

    # The actions settle while the user is away, so their results wait for the page. The nils on the
    # destination show that they have not landed there instead.
    feature "going back after the slow actions settled lands their results on the restored page",
            %{session: session} do
      session
      |> visit(LateResultPage)
      |> hold_slow_actions()
      |> click_slow_action_buttons()
      |> click(link("Destination link"))
      |> assert_page(LateResultDestinationPage)
      |> settle_slow_actions(3)
      |> assert_text(css("#layout_result"), "nil")
      |> assert_text(css("#page_result"), "nil")
      |> go_back()
      |> assert_page(LateResultPage)
      |> assert_slow_results_ran()
    end

    feature "going back lands the command a slow action's result puts", %{session: session} do
      session
      |> visit(LateResultPage)
      |> click(button("Run slow command action"))
      |> click(link("Destination link"))
      |> assert_page(LateResultDestinationPage)
      |> go_back()
      |> assert_page(LateResultPage)
      |> assert_text(css("#page_result"), ~s/"page_command_ran"/)
    end

    feature "going back lands the navigation a slow action's result puts", %{session: session} do
      session
      |> visit(LateResultPage)
      |> click(button("Run slow navigating action"))
      |> click(link("Destination link"))
      |> assert_page(LateResultDestinationPage)
      |> go_back()
      |> assert_page(LateResultPage)
      |> assert_page(Page21)
      |> assert_text("Page 21 title")
    end

    # The second action waits for the first one, which awaits on the same component. It keeps the
    # result it finds, so the pair shows that it ran after the first one's result landed.
    feature "going back runs the action that waited for a slow one after its result",
            %{session: session} do
      session
      |> visit(LateResultPage)
      |> click(button("Run slow page action"))
      |> assert_text(css("#page_busy"), "true")
      |> click(button("Run waiting action"))
      |> click(link("Destination link"))
      |> assert_page(LateResultDestinationPage)
      |> go_back()
      |> assert_page(LateResultPage)
      |> assert_text(css("#page_result"), ~s/{"page_result_ran", "waiting_action_ran"}/)
      |> assert_text(css("#page_busy"), "false")
    end

    # The test's session runs Chrome with the back/forward cache turned off, so Back loads a new
    # document, where the action can't settle any more. The page loads fresh there, neither busy nor
    # held by the action. The mark makes the test fail if the browser still brings the old document
    # back.
    @sessions [[capabilities: capabilities_without_back_forward_cache()]]
    feature "going back from a page outside the app loads the page fresh", %{session: session} do
      session
      |> visit(LateResultPage)
      |> mark_document()
      |> click(button("Run slow page action"))
      |> assert_text(css("#page_busy"), "true")
      |> click(link("External link"))
      |> assert_text("External Page")
      |> go_back()
      |> assert_page(LateResultPage)
      |> wait_for_unmarked_document()
      |> assert_text(css("#page_busy"), "false")
      |> assert_text(css("#page_result"), "nil")
      |> click(button("Run waiting action"))
      |> assert_text(css("#page_result"), ~s/{nil, "waiting_action_ran"}/)
    end
  end

  describe "one action at a time" do
    # A burst of events dispatched faster than a microtask tick, the way fast keyboard repeat
    # dispatches them. Each one must read the state the one before it wrote. The page's action/3
    # has a clause that awaits, which makes every clause of it commit its result a tick after
    # reading the state - the increment clause included.
    feature "every dispatch of a burst lands", %{session: session} do
      session
      |> visit(Page23)
      |> execute_script("""
      const button = document.getElementById("increment");

      for (let i = 0; i < 30; i++) {
        button.dispatchEvent(new MouseEvent("click", {bubbles: true}));
      }
      """)
      |> assert_text(css("#count"), "30")
    end

    # The slow action is still awaiting when the fast one is dispatched. Run side by side, the
    # fast one would read the log before the slow one wrote to it, and the slow one's write would
    # then replace the fast one's.
    feature "an action dispatched behind an asynchronous one waits for it", %{session: session} do
      session
      |> visit(Page23)
      |> execute_script("""
      for (const id of ["append_slow", "append_fast"]) {
        document.getElementById(id).dispatchEvent(new MouseEvent("click", {bubbles: true}));
      }
      """)
      |> assert_text(css("#log"), "[:slow, :fast]")
    end
  end

  # A page can start an action in two ways: by queueing one in init/3, and by dispatching one from
  # a script in its template. The script's dispatch is buffered on a document load and waits for
  # the page's code after a client-side navigation, and the order of the two actions is the same
  # either way.
  describe "actions a page starts with" do
    feature "run in the same order on a document load", %{session: session} do
      session
      |> visit(Page24, via: "load")
      |> assert_text(css("#log"), ~s/[init: "load", script: "load"]/)
    end

    feature "run in the same order after a client-side navigation", %{session: session} do
      session
      |> visit(Page25)
      |> click(link("Page 24 link"))
      |> assert_page(Page24, via: "link")
      |> assert_text(css("#log"), ~s/[init: "link", script: "link"]/)
    end
  end

  describe "one action at a time, per component" do
    # The page's action is still awaiting when the component's is dispatched. Only the page is
    # held: the component's action writes the component's state, which nothing is about to
    # overwrite.
    feature "another component's action runs while one awaits", %{session: session} do
      session
      |> visit(Page26)
      |> click(button("Await slowly"))
      |> click(button("Increment component 22"))
      |> assert_text(css("#component_22_count"), "1")
      |> assert_text(css("#page_result"), "nil")
    end

    feature "another component's action finishes while one awaits in a callback",
            %{session: session} do
      session
      |> visit(Page26)
      |> hold_slow_actions()
      |> click(button("Await in callback"))
      |> click(button("Increment component 22"))
      |> assert_text(css("#component_22_count"), "1")
      |> assert_text(css("#page_result"), "nil")
      |> settle_slow_actions(1)
      |> assert_text(css("#page_result"), "[1, 20, 3]")
      |> assert_text(css("#component_22_count"), "1")
    end

    # The awaiting action belongs to the page being left. The destination's page actions share
    # its cid and must not inherit its wait.
    feature "the destination is not held by an action awaiting on the page left",
            %{session: session} do
      session
      |> visit(Page26)
      |> click(button("Await forever"))
      |> click(link("Page 27 link"))
      |> assert_page(Page27)
      |> click(button("Put page 27 result"))
      |> assert_text(css("#page_result"), ~s/"Page 27 result"/)
    end
  end

  describe "a next action with no delay" do
    # The submit action's render is the only thing that shows "loading": the next action awaits,
    # and renders nothing until its promise resolves. A next action that ran before the browser
    # paints must not take that paint away.
    feature "leaves the result of its parent on screen while it awaits", %{session: session} do
      session
      |> visit(Page29)
      |> click(button("Submit Page 29 Form"))
      |> assert_text(css("#status"), "loading")
      |> assert_text(css("#status"), "done")
    end

    # The editor shows its draft while editing and the owner's value otherwise. The commit leaves
    # editing and forwards the draft to the owner in a next action, so a frame painted between the
    # two would show the owner's old value in the editor. The text is sampled on every animation
    # frame, since a mutation observer would also record the DOM change of the editor's own render,
    # which still happens before the owner's.
    feature "runs before the browser paints", %{session: session} do
      session
      |> visit(Page28)
      |> assert_text(css("#component_24_shown"), "ORIGINAL")
      |> click(button("Edit Component 24 Draft"))
      |> assert_text(css("#component_24_shown"), "NEW")
      |> execute_script("""
      globalThis.shownSamples = [];

      const sample = () => {
        globalThis.shownSamples.push(document.getElementById("component_24_shown").textContent);
        requestAnimationFrame(sample);
      };

      requestAnimationFrame(sample);
      """)
      |> click(button("Commit Component 24 Draft"))
      |> assert_text(css("#component_24_shown"), "NEW")
      # Gives the sampler a few frames past the commit's last render. The real bound is one frame,
      # the rest is margin.
      |> sleep(200)
      |> execute_script("return globalThis.shownSamples;", [], fn samples ->
        assert samples != []
        assert Enum.uniq(samples) == ["NEW"]
      end)
    end
  end
end
