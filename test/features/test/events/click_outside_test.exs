defmodule HologramFeatureTests.Events.ClickOutsideTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.Events.ClickOutsideMenuPage
  alias HologramFeatureTests.Events.ClickOutsidePage

  feature "opening the element does not immediately close it", %{session: session} do
    session
    |> visit(ClickOutsidePage)
    |> click(css("#open"))
    |> assert_has(css("#panel"))
    # The opening click must not register as an outside click - the document listener is installed
    # during that click, by the open re-render, but in the capture phase, which the click is past by
    # then. The inside click is a happens-after barrier: the opening click is queued before it, so
    # once the note lands the opening click has been processed and a zero close count is reliable.
    |> click(css("#inside"))
    |> assert_text(css("#note_result"), "1")
    |> assert_text(css("#close_result"), "0")
    |> assert_has(css("#panel"))
  end

  feature "a click inside the element keeps it open", %{session: session} do
    session
    |> visit(ClickOutsidePage)
    |> click(css("#open"))
    |> assert_has(css("#panel"))
    # Two inside clicks. An inside click's own close would be queued during that same click, so the
    # second click's note is the happens-after barrier: once the note count reaches 2, the first
    # inside click has been fully processed and a zero close count proves it did not close.
    |> click(css("#inside"))
    |> click(css("#inside"))
    |> assert_text(css("#note_result"), "2")
    |> assert_text(css("#close_result"), "0")
    |> assert_has(css("#panel"))
  end

  feature "a click outside the element closes it", %{session: session} do
    session
    |> visit(ClickOutsidePage)
    |> click(css("#open"))
    |> assert_has(css("#panel"))
    |> click(css("#outside"))
    |> assert_text(css("#close_result"), "1")
    |> refute_has(css("#panel"))
  end

  feature "a link removed by the outside click navigates without a page load", %{
    session: session
  } do
    session
    |> visit(ClickOutsideMenuPage)
    |> mark_this_page_load()
    |> click(css("#menu"))
    |> click(link("Click outside page"))
    |> assert_page(ClickOutsidePage)
    |> assert_same_page_load()
    |> go_back()
    |> assert_page(ClickOutsideMenuPage)
    |> refute_has(css("#list"))
  end

  feature "a button removed by the outside click runs its action, and so does its ancestor", %{
    session: session
  } do
    session
    |> visit(ClickOutsideMenuPage)
    |> click(css("#menu"))
    |> click(css("#list_button"))
    |> assert_text(css("#log"), "[:close, :button, :list]")
    |> refute_has(css("#list"))
  end

  feature "a form removed by the outside click is submitted", %{session: session} do
    session
    |> visit(ClickOutsideMenuPage)
    |> click(css("#menu"))
    |> click(css("#list_submit"))
    |> assert_text(css("#log"), "[:close, :list, :submit]")
    |> refute_has(css("#list"))
  end

  feature "a checkbox removed by the outside click runs its change action", %{session: session} do
    session
    |> visit(ClickOutsideMenuPage)
    |> click(css("#menu"))
    |> click(css("#list_checkbox"))
    |> assert_text(css("#log"), "[:close, :list, :change]")
    |> refute_has(css("#list"))
  end

  feature "a button removed by the outside click opens its popover", %{session: session} do
    session
    |> visit(ClickOutsideMenuPage)
    |> click(css("#menu"))
    |> click(css("#list_popover_button"))
    |> assert_has(css("#popover", text: "Popover content"))
    |> assert_text(css("#log"), "[:close, :list]")
    |> refute_has(css("#list"))
  end

  feature "a click stopped with stop_propagation outside the element closes it", %{
    session: session
  } do
    session
    |> visit(ClickOutsideMenuPage)
    |> click(css("#menu"))
    |> assert_has(css("#list"))
    |> click(css("#stopped"))
    |> assert_text(css("#log"), "[:close, :stopped]")
    |> refute_has(css("#list"))
  end

  feature "the clicked element's params hold the values from before the outside click's action",
          %{
            session: session
          } do
    session
    |> visit(ClickOutsideMenuPage)
    |> click(css("#menu"))
    |> assert_has(css("#list"))
    |> click(css("#set_open"))
    |> assert_text(css("#log"), "[:close, :set_open]")
    |> refute_has(css("#list"))
  end

  # The browser follows the click on the label with a click on its checkbox, which is also outside
  # the element.
  feature "a click on a label outside the element runs its action once", %{session: session} do
    session
    |> visit(ClickOutsideMenuPage)
    |> click(css("#outside_label"))
    |> assert_text(css("#log"), "[:close, :change]")
  end
end
