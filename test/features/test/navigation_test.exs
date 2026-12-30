defmodule HologramFeatureTests.NavigationTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.Navigation.Page1
  alias HologramFeatureTests.Navigation.Page10
  alias HologramFeatureTests.Navigation.Page2
  alias HologramFeatureTests.Navigation.Page3
  alias HologramFeatureTests.Navigation.Page4
  alias HologramFeatureTests.Navigation.Page5
  alias HologramFeatureTests.Navigation.Page6
  alias HologramFeatureTests.Navigation.Page7
  alias HologramFeatureTests.Navigation.Page8
  alias HologramFeatureTests.Navigation.Page9
  alias HologramFeatureTests.Routing.RouteWithPercentEncodedParamsPage
  alias HologramFeatureTests.Routing.RouteWithPrefixedParamNamesPage
  alias Wallaby.Browser

  # A fetch is counted when it is sent, so the count is right as soon as the press that sends it is
  # over.
  @page_fetches_script "return globalThis.__pageFetches.sent;"

  # Whether OPFS holds a snapshot of the history entry the browser is on.
  @stored_in_opfs_script """
  return (async () => {
    const root = await navigator.storage.getDirectory();

    for await (const name of root.keys()) {
      if (name.startsWith(`hologram_page_snapshot_${history.state}_`)) return true;
    }

    return false;
  })().catch(() => false);
  """

  describe "link component" do
    feature "without params", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> assert_text("Page 2 title")
      |> click(button("Put page 2 result A"))
      |> assert_text("Page 2 result A")
    end

    feature "with params", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Page 3 link"))
      |> assert_page(Page3, s: "abc", i: "123")
      |> assert_text("Page 3 title")
      |> assert_text(~s'%{i: 123, s: "abc"}')
      |> click(button("Put page 3 result"))
      |> assert_text("Page 3 result")
    end

    feature "with percent-encoded params", %{session: session} do
      session
      |> visit(Page5)
      |> click(link("Link with percent-encoded params"))
      |> assert_page(RouteWithPercentEncodedParamsPage, a: "hello world", b: "foo/bar")
      |> assert_text("Route With Percent Encoded Params Page")
      |> assert_text(css("#param_a"), ~s'"hello world"')
      |> assert_text(css("#param_b"), ~s'"foo/bar"')
    end

    # assert_page/3 builds the path it expects with page_path/2 itself, so the path is also checked
    # as written out. The reload has the server read the URL the client wrote.
    feature "with params that browsers would drop from the path", %{session: session} do
      pathname_script = "return window.location.pathname;"
      expected_pathname = "/routing/route-with-percent-encoded-params/~../~."

      session
      |> visit(Page5)
      |> click(link("Link with dot params"))
      |> assert_page(RouteWithPercentEncodedParamsPage, a: "..", b: ".")
      |> assert_script_result(pathname_script, expected_pathname)
      |> assert_text(css("#param_a"), ~s'".."')
      |> assert_text(css("#param_b"), ~s'"."')
      |> mark_document()
      |> reload()
      |> wait_for_unmarked_document()
      |> assert_page(RouteWithPercentEncodedParamsPage, a: "..", b: ".")
      |> assert_script_result(pathname_script, expected_pathname)
      |> assert_text(css("#param_a"), ~s'".."')
      |> assert_text(css("#param_b"), ~s'"."')
    end

    # The path is checked as written out, and after a reload, for the same reasons as above.
    feature "with a param name that starts with another param's name", %{session: session} do
      session
      |> visit(Page9)
      |> click(link("Link with prefixed param names"))
      |> assert_page(RouteWithPrefixedParamNamesPage, id: 1, id_slug: "journey")
      |> assert_script_result(
        "return window.location.pathname;",
        "/routing/route-with-prefixed-param-names/1/journey"
      )
      |> mark_document()
      |> reload()
      |> wait_for_unmarked_document()
      |> assert_page(RouteWithPrefixedParamNamesPage, id: 1, id_slug: "journey")
      |> assert_text(css("#param_id"), "1")
      |> assert_text(css("#param_id_slug"), ~s'"journey"')
    end

    # Enter on a focused link fires click with no pointerdown before it.
    feature "activated with the keyboard", %{session: session} do
      session
      |> visit(Page1)
      |> send_keys(link("Page 2 link"), [:enter])
      |> assert_page(Page2)
      |> assert_text("Page 2 title")
      |> click(button("Put page 2 result A"))
      |> assert_text("Page 2 result A")
    end

    # element.click() fires click with no pointerdown before it, the way screen readers often
    # activate a link.
    feature "clicked from a script", %{session: session} do
      session
      |> visit(Page1)
      |> execute_script("""
      Array.from(document.querySelectorAll("a"))
        .find((link) => link.textContent === "Page 2 link")
        .click();
      """)
      |> assert_page(Page2)
      |> assert_text("Page 2 title")
      |> click(button("Put page 2 result A"))
      |> assert_text("Page 2 result A")
    end

    feature "pressed with the right button", %{session: session} do
      session
      |> visit(Page1)
      |> count_page_fetches()
      |> hover(link("Page 2 link"))
      |> button_down(:right)
      |> button_up(:right)
      |> assert_script_result(@page_fetches_script, 0)
      |> assert_page(Page1)
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> assert_text("Page 2 title")
      |> assert_script_result(@page_fetches_script, 1)
    end

    # Browser.send_keys/2 keeps the key held, unlike the send_keys/2 helper. The mouse leaves the
    # link before the button is released, or the click would open a new window.
    feature "pressed with a modifier key held", %{session: session} do
      session
      |> visit(Page1)
      |> count_page_fetches()
      |> hover(link("Page 2 link"))
      |> Browser.send_keys([:shift])
      |> button_down(:left)
      |> assert_script_result(@page_fetches_script, 0)
      |> hover(css("h1"))
      |> button_up(:left)
      |> Browser.send_keys([:shift])
      |> assert_script_result(@page_fetches_script, 0)
      |> assert_page(Page1)
    end

    feature "tapped", %{session: session} do
      session
      |> visit(Page1)
      |> count_page_fetches()
      |> tap(link("Page 2 link"))
      |> assert_page(Page2)
      |> assert_text("Page 2 title")
      |> assert_script_result(@page_fetches_script, 1)
    end
  end

  describe "history" do
    feature "go back", %{session: session} do
      session
      |> visit(Page1)
      |> click(button("Put page 1 result A"))
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> go_back()
      |> assert_page(Page1)
      |> assert_text("Page 1 title")
      |> assert_text("Page 1 result A")
      |> click(button("Put page 1 result B"))
      |> assert_text("Page 1 result B")
    end

    # A navigation started by the last action lands after the action's result shows, so the test
    # looks for the page request, which goes out together with the action.
    feature "go back to a page left with put_page", %{session: session} do
      session
      |> visit(Page1)
      |> click(button("Put page 1 result A"))
      |> assert_text("Page 1 result A")
      |> click(button("Change page"))
      |> assert_page(Page2)
      |> assert_text("Page 2 title")
      |> go_back()
      |> assert_page(Page1)
      |> assert_text("Page 1 result A")
      |> count_page_fetches()
      |> click(button("Put page 1 result B"))
      |> assert_text("Page 1 result B")
      |> assert_script_result(@page_fetches_script, 0)
    end

    feature "go back after reload", %{session: session} do
      session
      |> visit(Page1)
      |> click(button("Put page 1 result A"))
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> reload()
      |> assert_page(Page2)
      |> go_back()
      |> assert_page(Page1)
      |> assert_text("Page 1 title")
      |> assert_text("Page 1 result A")
      |> click(button("Put page 1 result B"))
      |> assert_text("Page 1 result B")
    end

    # Only the page's snapshot can bring the result back in a new document. The session runs Chrome
    # with the back/forward cache turned off, and the mark makes the test fail if the browser still
    # brings the old document back.
    @sessions [[capabilities: capabilities_without_back_forward_cache()]]
    feature "go back to Hologram page from non-Hologram page, in a new document", %{
      session: session
    } do
      session
      |> visit(Page1)
      |> click(button("Put page 1 result A"))
      |> assert_text("Page 1 result A")
      |> mark_document()
      |> click(link("External link"))
      |> assert_text("External Page")
      |> go_back()
      |> assert_page(Page1)
      |> wait_for_unmarked_document()
      |> assert_text("Page 1 title")
      |> assert_text("Page 1 result A")
      |> click(button("Put page 1 result B"))
      |> assert_text("Page 1 result B")
    end

    feature "go forward", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> click(button("Put page 2 result A"))
      |> go_back()
      |> assert_page(Page1)
      |> go_forward()
      |> assert_page(Page2)
      |> assert_text("Page 2 title")
      |> assert_text("Page 2 result A")
      |> click(button("Put page 2 result B"))
      |> assert_text("Page 2 result B")
    end

    feature "go forward after reload", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> click(button("Put page 2 result A"))
      |> go_back()
      |> assert_page(Page1)
      |> reload()
      |> assert_page(Page1)
      |> go_forward()
      |> assert_page(Page2)
      |> assert_text("Page 2 title")
      |> assert_text("Page 2 result A")
      |> click(button("Put page 2 result B"))
      |> assert_text("Page 2 result B")
    end

    # Loads a new document the same way as the test for Back from a non-Hologram page.
    @sessions [[capabilities: capabilities_without_back_forward_cache()]]
    feature "go forward to Hologram page from non-Hologram page, in a new document", %{
      session: session
    } do
      session
      |> visit("/external")
      |> assert_text("External Page")
      |> visit(Page1)
      |> click(button("Put page 1 result A"))
      |> assert_text("Page 1 result A")
      |> mark_document()
      |> go_back()
      |> assert_text("External Page")
      |> go_forward()
      |> assert_page(Page1)
      |> wait_for_unmarked_document()
      |> assert_text("Page 1 title")
      |> assert_text("Page 1 result A")
      |> click(button("Put page 1 result B"))
      |> assert_text("Page 1 result B")
    end
  end

  describe "navigation to the current page" do
    # A page the browser already holds is fetched and patched like any other - the marker
    # survives, which a document load would have cleared.
    feature "patches the page instead of loading it", %{session: session} do
      session = visit(session, Page1)

      execute_script(session, "window.__hologramNavigationMarker__ = 'kept';")

      session
      |> click(link("Page 1 link"))
      |> assert_page(Page1)

      assert script_result(session, "return window.__hologramNavigationMarker__;") == "kept"
    end

    feature "remounts the page put by an action", %{session: session} do
      session
      |> visit(Page1)
      |> click(button("Put page 1 result A"))
      |> assert_text("Page 1 result A")
      |> click(button("Put current page"))
      |> assert_page(Page1)
      |> assert_text("Page result: nil")
    end
  end

  describe "first load" do
    # The runtime tags the document's history entry with its id on boot. The tag must leave the
    # entry's URL as opened, so the query string and fragment stay in the address bar.
    feature "keeps the query string and fragment of the opened URL", %{session: session} do
      session
      |> visit("/navigation/1?view=grid#row-42")
      |> assert_page(Page1)
      |> assert_script_result(
        "return window.location.search + window.location.hash;",
        "?view=grid#row-42"
      )
    end
  end

  feature "put page in action", %{session: session} do
    session
    |> visit(Page1)
    |> click(button("Change page"))
    |> assert_page(Page2)
    |> assert_text("Page 2 title")
    |> click(button("Put page 2 result A"))
    |> assert_text("Page 2 result A")
  end

  # The component's action after Back would open the page again if the page its init put was still
  # in the restored state. The request for it would go out together with the action.
  feature "put page in the init of a component shown later", %{session: session} do
    session
    |> visit(Page10)
    |> click(button("Show component"))
    |> assert_page(Page3, s: "abc", i: 123)
    |> assert_text("Page 3 title")
    |> assert_text(css("#page_result"), ~s/%{i: 123, s: "abc"}/)
    |> go_back()
    |> assert_page(Page10)
    |> assert_text(css("#component_result"), "none")
    |> count_page_fetches()
    |> click(button("Put component result"))
    |> assert_text(css("#component_result"), "Component result")
    |> assert_script_result(@page_fetches_script, 0)
    |> assert_page(Page10)
  end

  describe "hydration state beside the render" do
    # A navigated page carries its mount data as payload fields, never in a boot data block, which
    # only a first page's markup has. The click is what proves the state got through: it can only
    # change what is on screen if the component registry was populated, and the registry is what
    # the mount data carries.
    #
    # The document cannot show the difference on its own. The first page's block is transient - the
    # page's own render sets page_mounted?, so the patch that follows the mount removes it - which
    # is why the absence is also asserted where it is deterministic: the tree the controller sends
    # holds no block (controller_test.exs), and the component renders none off the initial page
    # (ui/runtime_test.exs).
    feature "a navigated page hydrates without a boot data block", %{session: session} do
      no_boot_data_block = ~s|return document.querySelector("#hologram-boot-data") === null;|

      session
      |> visit(Page1)
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> assert_text("Page 2 title")
      |> assert_script_result(no_boot_data_block, true)
      |> click(button("Put page 2 result A"))
      |> assert_text("Page 2 result A")
      |> assert_script_result(no_boot_data_block, true)
    end
  end

  describe "component state management" do
    feature "page reload resets component state", %{session: session} do
      session
      |> visit(Page1)
      |> click(button("Put page 1 result A"))
      |> assert_text("Page 1 result A")
      |> reload()
      |> assert_page(Page1)
      |> assert_text("Page result: nil")
    end

    feature "navigation to the current page resets component state", %{session: session} do
      session
      |> visit(Page1)
      |> click(button("Put page 1 result A"))
      |> assert_text("Page 1 result A")
      |> click(link("Page 1 link"))
      |> assert_page(Page1)
      |> assert_text("Page result: nil")
    end

    # The mark makes the asserts wait for the new document: the old one shows the same page, and
    # the new one shows the server's HTML until the client has mounted, snapshot or not.
    feature "full load of the same page resets component state", %{session: session} do
      session
      |> visit(Page1)
      |> click(button("Put page 1 result A"))
      |> assert_text("Page 1 result A")
      |> mark_document()
      |> click(link("Page 1 plain link"))
      |> wait_for_unmarked_document()
      |> assert_page(Page1)
      |> assert_text("Page result: nil")
    end

    # The page is left through a client-side navigation first, which stores its snapshot in OPFS,
    # and then by a full page load, which stores a newer one in session storage. The test's session
    # runs Chrome with the back/forward cache turned off, so Back loads a new document, which
    # restores the newer one. The script checks that the older one is in OPFS, and the mark makes
    # the test fail if the browser still brings the page back from its back/forward cache.
    @sessions [[capabilities: capabilities_without_back_forward_cache()]]
    feature "back from a page outside the app restores the state the page was last left in", %{
      session: session
    } do
      session
      |> visit(Page1)
      |> click(button("Put page 1 result A"))
      |> assert_text("Page 1 result A")
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> go_back()
      |> assert_page(Page1)
      |> assert_text("Page 1 result A")
      |> click(button("Put page 1 result B"))
      |> assert_text("Page 1 result B")
      |> assert_script_result(@stored_in_opfs_script, true)
      |> mark_document()
      |> click(link("External link"))
      |> assert_text("External Page")
      |> go_back()
      |> assert_page(Page1)
      |> wait_for_unmarked_document()
      |> assert_text("Page 1 result B")
    end

    feature "back navigation preserves component state", %{session: session} do
      session
      |> visit(Page1)
      |> click(button("Put page 1 result A"))
      |> assert_text("Page 1 result A")
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> go_back()
      |> assert_page(Page1)
      |> assert_text("Page 1 result A")
    end

    feature "forward navigation preserves component state", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> click(button("Put page 2 result A"))
      |> assert_text("Page 2 result A")
      |> go_back()
      |> assert_page(Page1)
      |> go_forward()
      |> assert_page(Page2)
      |> assert_text("Page 2 result A")
    end

    feature "page reload after navigation resets component state", %{session: session} do
      session
      |> visit(Page1)
      |> click(button("Put page 1 result A"))
      |> assert_text("Page 1 result A")
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> click(button("Put page 2 result A"))
      |> assert_text("Page 2 result A")
      |> reload()
      |> assert_page(Page2)
      # Reloaded page state should be reset after reload
      |> assert_text("Page result: nil")
      |> go_back()
      |> assert_page(Page1)
      # Previous page state should still be preserved
      |> assert_text("Page 1 result A")
    end
  end

  describe "scroll position" do
    feature "when navigating to a new page", %{session: session} do
      session
      |> visit(Page4)
      |> scroll_to(10, 20)
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> assert_scroll_position(0, 0)
    end

    feature "when using history navigation without reload, within Hologram app", %{
      session: session
    } do
      session
      |> visit(Page4)
      |> scroll_to(10, 20)
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> go_back()
      |> assert_page(Page4)
      |> assert_scroll_position(10, 20)
    end

    feature "when using history navigation with reload, within Hologram app", %{session: session} do
      session
      |> visit(Page4)
      |> scroll_to(10, 20)
      |> click(link("Page 2 link"))
      |> assert_page(Page2)
      |> reload()
      |> assert_page(Page2)
      |> go_back()
      |> assert_page(Page4)
      |> assert_scroll_position(10, 20)
    end

    # Chrome can restore the scroll position of a new document by itself, so the test turns that
    # off, which leaves the page's snapshot as the only thing that can bring the position back.
    @sessions [[capabilities: capabilities_without_back_forward_cache()]]
    feature "when using history navigation coming from non-Hologram page, in a new document", %{
      session: session
    } do
      session
      |> visit(Page4)
      |> execute_script(~s/history.scrollRestoration = "manual";/)
      |> scroll_to(10, 20)
      |> mark_document()
      |> click(link("External link"))
      |> assert_text("External Page")
      |> go_back()
      |> assert_page(Page4)
      |> wait_for_unmarked_document()
      |> assert_scroll_position(10, 20)
    end
  end

  describe "layout state across navigation" do
    # The layout's nodes are the same on both pages, so a navigation must leave them alone: the
    # container's scroll position lives only in its DOM node and would not survive a rebuild.
    # The click on the new page proves the mount completed on those same adopted nodes.
    feature "a scrolled layout container holds its place", %{session: session} do
      scroll = ~s|document.getElementById("shell").scrollTop = 30;|
      scroll_top = ~s|return document.getElementById("shell").scrollTop;|

      session = visit(session, Page6)

      script_result(session, scroll)

      session
      |> assert_script_result(scroll_top, 30)
      |> click(link("Page 7 link"))
      |> assert_page(Page7)
      |> assert_text("Page 7 title")
      |> assert_script_result(scroll_top, 30)
      |> click(button("Put page 7 result"))
      |> assert_text("Page 7 result")
      |> assert_script_result(scroll_top, 30)
    end
  end

  describe "navigation to a page whose code is already loaded" do
    # A page's bundle is keyed by the source it loads, so a navigation landing back on it adopts
    # that script rather than creating it, and an adopted script never runs again to announce
    # itself. Nothing would mount if the mount waited to be announced.
    #
    # The rendered param alone would not catch that: the patch draws it either way. The click is
    # what needs a mount to have happened, and what it reports is the param the mount ran with.
    feature "mounts without the page's bundle announcing itself", %{session: session} do
      session
      |> visit(Page8, n: 1)
      |> assert_text(css("#param_n"), "1")
      |> click(link("Page 8 next link"))
      |> assert_page(Page8, n: 2)
      |> assert_text(css("#param_n"), "2")
      |> click(button("Put page 8 result"))
      |> assert_text(css("#page_result"), "2")
    end
  end
end
