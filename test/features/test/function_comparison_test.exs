defmodule HologramFeatureTests.FunctionComparisonTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.EmptyPage
  alias HologramFeatureTests.FunctionComparisonPage

  # Live reload counts as on in the test env, and where it's on, Back checks a snapshot against the
  # server's code on its own. Turned off in the document, so that it checks it as in production.
  # Lasts until the next full page load.
  defp disable_live_reload(session) do
    execute_script(session, "globalThis.Hologram.config.liveReload = false;")
  end

  feature "anonymous function < function capture", %{session: session} do
    session
    |> visit(FunctionComparisonPage)
    |> click(button("Function less than capture"))
    |> assert_text(css("#result"), "true")
  end

  feature "Enum.sort/1 on functions", %{session: session} do
    session
    |> visit(FunctionComparisonPage)
    |> click(button("Sort functions"))
    |> assert_text(css("#result"), "true")
  end

  feature "function capture < function capture", %{session: session} do
    session
    |> visit(FunctionComparisonPage)
    |> click(button("Capture less than capture"))
    |> assert_text(css("#result"), "true")
  end

  feature "max/2 on functions", %{session: session} do
    session
    |> visit(FunctionComparisonPage)
    |> click(button("Max of two functions"))
    |> assert_text(css("#result"), "true")
  end

  feature "Enum.sort/1 orders two anonymous functions the same way whatever the input order",
          %{session: session} do
    session
    |> visit(FunctionComparisonPage)
    |> click(button("Sort two closures the same way"))
    |> assert_text(css("#result"), "true")
  end

  # A reload keeps the earlier entries in the tab's history, and going back restores the page from
  # its snapshot in storage, in a new page load. The same code makes both lists of functions from the
  # same values, so each restored function equals a new one, as on the server.
  feature "functions restored from a snapshot after a reload equal the ones the same code makes after it",
          %{session: session} do
    server_result =
      FunctionComparisonPage.compare_funs(
        FunctionComparisonPage.make_funs(),
        FunctionComparisonPage.make_funs()
      )

    assert server_result == {100, true}

    session
    |> visit(FunctionComparisonPage)
    |> click(button("Put functions"))
    |> assert_text(css("#fun-count"), "100")
    |> click(link("Empty page link"))
    |> assert_page(EmptyPage)
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(EmptyPage)
    |> disable_live_reload()
    |> go_back()
    |> assert_page(FunctionComparisonPage)
    |> assert_text(css("#fun-count"), "100")
    |> click(button("Compare with new functions"))
    |> assert_text(css("#result"), inspect(server_result))
  end
end
