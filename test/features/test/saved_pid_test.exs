defmodule HologramFeatureTests.SavedPidTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.SavedPid.Page1
  alias HologramFeatureTests.SavedPid.Page2

  # A PID is saved only by the button, so Back shows it as saved only by restoring page 1 as it was
  # left.

  feature "a PID in the state is still the current one after a client-side navigation and back",
          %{
            session: session
          } do
    session
    |> visit(Page1)
    |> assert_text(css("#pid_saved"), "false")
    |> click(button("Save PID"))
    |> assert_text(css("#pid_saved"), "true")
    |> click(link("Page 2 link"))
    |> assert_page(Page2)
    |> go_back()
    |> assert_page(Page1)
    |> assert_text(css("#pid_saved"), "true")
    |> click(button("Compare PIDs"))
    |> assert_text(css("#result"), ~s({true, "#PID<0.0.0>"}))
  end

  # The reload starts a new page load, whose root process has the same number as the saved PID.
  feature "a PID in the state isn't the current one after a page load and back", %{
    session: session
  } do
    session
    |> visit(Page1)
    |> assert_text(css("#pid_saved"), "false")
    |> click(button("Save PID"))
    |> assert_text(css("#pid_saved"), "true")
    |> click(link("Page 2 link"))
    |> assert_page(Page2)
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(Page2)
    |> go_back()
    |> assert_page(Page1)
    |> assert_text(css("#pid_saved"), "true")
    |> click(button("Compare PIDs"))
    |> assert_text(css("#result"), ~s({false, "#PID<0.0.0>"}))
  end
end
