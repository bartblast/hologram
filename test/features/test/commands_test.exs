defmodule HologramFeatureTests.CommandsTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.Commands.BigCommandPage
  alias HologramFeatureTests.Commands.InitCommandPage
  alias HologramFeatureTests.Commands.LateReplyDestinationPage
  alias HologramFeatureTests.Commands.LateReplyPage
  alias HologramFeatureTests.CommandsPage

  defp assert_replies_ran(session) do
    session
    |> assert_text(css("#layout_result"), ~s/"layout_reply_ran"/)
    |> assert_text(css("#component_result"), ~s/"component_reply_ran"/)
    |> assert_text(css("#page_result"), ~s/"page_reply_ran"/)
  end

  defp click_slow_command_buttons(session) do
    session
    |> click(button("Run slow layout command"))
    |> click(button("Run slow component command"))
    |> click(button("Run slow page command"))
  end

  describe "layout command" do
    feature "triggered from layout (default target)", %{session: session} do
      session
      |> visit(CommandsPage)
      |> click(css("button[id='layout_command_1']"))
      |> assert_text(
        css("#layout_result"),
        ~r/\{:layout_command_1, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "triggered from page", %{session: session} do
      session
      |> visit(CommandsPage)
      |> click(css("button[id='layout_command_2']"))
      |> assert_text(
        css("#layout_result"),
        ~r/\{:layout_command_2, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "triggered from component", %{session: session} do
      session
      |> visit(CommandsPage)
      |> click(css("button[id='layout_command_3']"))
      |> assert_text(
        css("#layout_result"),
        ~r/\{:layout_command_3, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end
  end

  describe "page command" do
    feature "triggered from layout", %{session: session} do
      session
      |> visit(CommandsPage)
      |> click(css("button[id='page_command_1']"))
      |> assert_text(
        css("#page_result"),
        ~r/\{:page_command_1, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "triggered from page (default target)", %{session: session} do
      session
      |> visit(CommandsPage)
      |> click(css("button[id='page_command_2']"))
      |> assert_text(
        css("#page_result"),
        ~r/\{:page_command_2, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "triggered from component", %{session: session} do
      session
      |> visit(CommandsPage)
      |> click(css("button[id='page_command_3']"))
      |> assert_text(
        css("#page_result"),
        ~r/\{:page_command_3, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end
  end

  describe "component command" do
    feature "triggered from layout", %{session: session} do
      session
      |> visit(CommandsPage)
      |> click(css("button[id='component_2_command_1']"))
      |> assert_text(
        css("#component_2_result"),
        ~r/\{:component_2_command_1, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "triggered from page", %{session: session} do
      session
      |> visit(CommandsPage)
      |> click(css("button[id='component_2_command_2']"))
      |> assert_text(
        css("#component_2_result"),
        ~r/\{:component_2_command_2, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end

    feature "triggered from component (default target)", %{session: session} do
      session
      |> visit(CommandsPage)
      |> click(css("button[id='component_2_command_3']"))
      |> assert_text(
        css("#component_2_result"),
        ~r/\{:component_2_command_3, %\{a: 1, b: 2, event: %\{.*page_x: [0-9]+\.[0-9]+.*\}\}\}/
      )
    end
  end

  describe "command put in init" do
    # A command sent again by the later action would come back within the wait.
    feature "of a page runs once the page is mounted, and only once", %{session: session} do
      session
      |> visit(InitCommandPage)
      |> assert_text(css("#page_results"), ~r/^page got page$/)
      |> click(button("Show client component"))
      |> assert_text("Client component result:")
      |> sleep(500)
      |> assert_text(css("#page_results"), ~r/^page got page$/)
    end

    feature "of a component on the server goes to that component", %{session: session} do
      session
      |> visit(InitCommandPage)
      |> assert_text(css("#component_result"), ~r/^component got component$/)
    end

    feature "of a layout goes to the layout", %{session: session} do
      session
      |> visit(InitCommandPage)
      |> assert_text(css("#layout_result"), ~r/^layout got layout$/)
    end

    feature "of a component on the client runs when the component is shown", %{session: session} do
      session
      |> visit(InitCommandPage)
      |> click(button("Show client component"))
      |> assert_text(css("#client_component_result"), ~r/^client component got client component$/)
    end
  end

  describe "server struct mutations" do
    # Covered in preceding (layout command, page command, component command) tests:
    # feature "next_action"
  end

  # The endpoint's Plug.Parsers takes at most 1,000,000 bytes of JSON.
  describe "big command" do
    feature "runs when it's over the JSON limit of the endpoint", %{session: session} do
      session
      |> visit(BigCommandPage)
      |> click(button("Send 1.5 MB"))
      |> assert_text(css("#received_size"), ~r/^1500000$/)
    end

    feature "raises an error that names the limit when it's over the limit of commands",
            %{session: session} do
      visit(session, BigCommandPage)

      assert_js_error session,
                      "command failed: the command takes more than the limit of 8000000 bytes",
                      fn -> click(session, button("Send 8.1 MB")) end
    end
  end

  # Each slow command sleeps 3 seconds before replying, and each drop test waits 3.5 after
  # navigating, so the reply arrives on the page navigated to. A component or page reply that
  # survives raises there, which surfaces as a Wallaby.JSError on the first Wallaby call after the
  # wait. A layout reply that survives raises nothing, so its tests read the layout's result.
  describe "reply after navigation" do
    # Positive control for the drops below: the same button's reply lands when the user stays put,
    # proving the fixture sends a real command whose reply arrives.
    feature "a slow command's reply lands when the user stays on the page", %{session: session} do
      session
      |> visit(LateReplyPage)
      |> click(button("Run slow component command"))
      |> assert_text(css("#component_result"), "nil")
      |> assert_text(css("#component_result"), ~s/"component_reply_ran"/)
    end

    # The component is mounted on the late reply page only, so a surviving reply targets a cid the
    # destination's registry does not hold and raises there.
    feature "navigating to another page drops the reply of a command targeting a component",
            %{session: session} do
      session
      |> visit(LateReplyPage)
      |> click(button("Run slow component command"))
      |> click(link("Destination link"))
      |> assert_page(LateReplyDestinationPage)
      |> sleep(3_500)
      |> assert_text("Late reply destination title")
    end

    # The layout cid resolves on the destination too, to a new instance of the same module, so a
    # surviving reply would not raise: it would write the destination layout's result.
    feature "navigating to another page drops the reply of a command targeting the layout",
            %{session: session} do
      session
      |> visit(LateReplyPage)
      |> click(button("Run slow layout command"))
      |> click(link("Destination link"))
      |> assert_page(LateReplyDestinationPage)
      |> sleep(3_500)
      |> assert_text(css("#layout_result"), "nil")
    end

    # The page cid resolves on the destination too, but to a module that defines no action at all,
    # so a surviving reply raises there.
    feature "navigating to another page drops the reply of a command targeting the page",
            %{session: session} do
      session
      |> visit(LateReplyPage)
      |> click(button("Run slow page command"))
      |> click(link("Destination link"))
      |> assert_page(LateReplyDestinationPage)
      |> sleep(3_500)
      |> assert_text("Late reply destination title")
    end

    # Going back restores the registry from a snapshot rather than from mount data, so the reply
    # arrives after a transition that reached the epoch bump down a different path.
    feature "going back to another page drops the reply of a command targeting the layout",
            %{session: session} do
      session
      |> visit(LateReplyDestinationPage)
      |> click(link("Late reply link"))
      |> assert_page(LateReplyPage)
      |> click(button("Run slow layout command"))
      |> go_back()
      |> assert_page(LateReplyDestinationPage)
      |> sleep(3_500)
      |> assert_text(css("#layout_result"), "nil")
    end

    # Leaving and coming back takes well under the time the commands sleep, so their replies land
    # on the restored page, which is the page they were sent from.
    feature "the replies of commands land on their page when Back restored it before",
            %{session: session} do
      session
      |> visit(LateReplyPage)
      |> click_slow_command_buttons()
      |> click(link("Destination link"))
      |> assert_page(LateReplyDestinationPage)
      |> go_back()
      |> assert_page(LateReplyPage)
      |> assert_replies_ran()
    end

    # The replies land on the destination and wait for their own page there. The nil shows that the
    # layout reply has not run on the destination's layout instead.
    feature "the replies of commands that land on another page run once Back restores their own",
            %{session: session} do
      session
      |> visit(LateReplyPage)
      |> click_slow_command_buttons()
      |> click(link("Destination link"))
      |> assert_page(LateReplyDestinationPage)
      |> sleep(3_500)
      |> assert_text(css("#layout_result"), "nil")
      |> go_back()
      |> assert_page(LateReplyPage)
      |> assert_replies_ran()
    end

    # The test's session runs Chrome with the back/forward cache turned off, so Back loads a new
    # document, where the reply can't come any more. The page loads fresh there, rather than saving
    # for good. The mark makes the test fail if the browser still brings the old document back.
    @sessions [[capabilities: capabilities_without_back_forward_cache()]]
    feature "going back from a page outside the app before the reply loads the page fresh",
            %{session: session} do
      session
      |> visit(LateReplyPage)
      |> mark_document()
      |> click(button("Save"))
      |> assert_text(css("#page_status"), ~s/"saving"/)
      |> click(link("External link"))
      |> assert_text("External Page")
      |> go_back()
      |> assert_page(LateReplyPage)
      |> wait_for_unmarked_document()
      |> await_page_mount(LateReplyPage)
      |> assert_text(css("#page_status"), ~s/"idle"/)
    end

    # A reply that came before the page was left is in its state, so nothing stops another document
    # from restoring it.
    @sessions [[capabilities: capabilities_without_back_forward_cache()]]
    feature "going back from a page outside the app after the reply restores the page",
            %{session: session} do
      session
      |> visit(LateReplyPage)
      |> mark_document()
      |> click(button("Save"))
      |> assert_text(css("#page_status"), ~s/"saved"/)
      |> click(link("External link"))
      |> assert_text("External Page")
      |> go_back()
      |> assert_page(LateReplyPage)
      |> wait_for_unmarked_document()
      |> assert_text(css("#page_status"), ~s/"saved"/)
    end
  end
end
