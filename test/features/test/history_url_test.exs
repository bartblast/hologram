defmodule HologramFeatureTests.HistoryUrlTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.HistoryUrl.CounterPage
  alias HologramFeatureTests.HistoryUrl.OtherPage

  # The count is state only the counter page holds, so a page left with one shows it again only by
  # being restored.

  defp assert_count(session, count) do
    assert_text(session, css("#count"), ~r/\A#{count}\z/)
  end

  defp assert_query_string(session, query_string) do
    assert_script_result(session, "return location.search;", query_string)
  end

  # The page is left by a full page load, and its session runs Chrome with the back/forward cache
  # turned off, so Back asks the server for the page, which now redirects.
  @sessions [[capabilities: capabilities_without_back_forward_cache()]]
  feature "Back to a page that redirects now shows the redirect's target", %{session: session} do
    session
    |> visit(CounterPage)
    |> click(button("Increment"))
    |> assert_count(1)
    |> click(link("External link"))
    |> assert_text("External Page")
    |> set_cookie(CounterPage.redirect_cookie(), "true")
    |> mark_document()
    |> go_back()
    |> wait_for_unmarked_document()
    |> assert_page(OtherPage)
    |> assert_text("History URL / Other Page")
    |> refute_has(css("#count"))
  end

  feature "Forward restores the page under the query string app code gave its entry", %{
    session: session
  } do
    session
    |> visit(OtherPage)
    |> mark_this_page_load()
    |> click(link("Counter page link"))
    |> assert_page(CounterPage)
    |> click(button("Increment"))
    |> assert_count(1)
    |> execute_script(~s/history.replaceState(history.state, "", "?filter=x");/)
    |> go_back()
    |> assert_page(OtherPage)
    |> go_forward()
    |> assert_page(CounterPage)
    |> assert_count(1)
    |> assert_query_string("?filter=x")
    |> assert_same_page_load()
  end

  # The reload saves the page under the URL of the entry app code pushed, which Back leaves for the
  # entry the page was opened under. The count put on the reloaded page tells it from a fresh one.
  feature "Back doesn't show the state of a query string app code pushed", %{session: session} do
    session
    |> visit("#{CounterPage.__route__()}?tab=1")
    |> assert_page(CounterPage)
    |> click(button("Increment"))
    |> assert_count(1)
    |> execute_script(~s/history.pushState(null, "", "?tab=2");/)
    |> click(button("Increment"))
    |> assert_count(2)
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(CounterPage)
    |> assert_count(0)
    |> assert_query_string("?tab=2")
    |> click(button("Increment"))
    |> assert_count(1)
    |> go_back()
    |> await_script(~s/return location.search === "?tab=1";/)
    |> assert_page(CounterPage)
    |> assert_count(0)
  end

  # App code pushed the second entry with the id of the first, so the two entries share an id. The
  # page is left by a full page load, and Back goes past the second entry to a document loaded for
  # the first, which has no snapshot of its own.
  @sessions [[capabilities: capabilities_without_back_forward_cache()]]
  feature "a loaded page doesn't show the state of another entry that shares its id", %{
    session: session
  } do
    session
    |> visit("#{CounterPage.__route__()}?tab=1")
    |> assert_page(CounterPage)
    |> execute_script(~s/history.pushState(history.state, "", "?tab=2");/)
    |> click(button("Increment"))
    |> assert_count(1)
    |> click(link("External link"))
    |> assert_text("External Page")
    |> mark_document()
    |> execute_script("history.go(-2);")
    |> wait_for_unmarked_document()
    |> assert_page(CounterPage)
    |> assert_query_string("?tab=1")
    |> assert_count(0)
  end
end
