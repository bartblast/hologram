defmodule HologramFeatureTests.HistoryUrlTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.HistoryUrl.BackBeforeRuntimePage
  alias HologramFeatureTests.HistoryUrl.CounterPage
  alias HologramFeatureTests.HistoryUrl.OtherPage
  alias HologramFeatureTestsWeb.Plugs.SlowHeadScript
  alias HologramFeatureTestsWeb.Plugs.SlowPageBundle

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

  # The reloaded document's own head script presses Back while the head script after it is held,
  # so the browser is on the counter page's entry before the runtime's inline script runs (see
  # BackBeforeRuntimeLayout). The script marks the document it runs in, which is the one the
  # counter page must be restored in.
  feature "a Back made before a document's scripts restores the entry's page without a reload", %{
    session: session
  } do
    session
    |> visit(CounterPage)
    |> click(button("Increment"))
    |> assert_count(1)
    |> click(link("Back before runtime link"))
    |> assert_page(BackBeforeRuntimePage)
    |> set_cookie(SlowHeadScript.cookie(), "2000")
    |> execute_script(~s/sessionStorage.setItem("history_url_back_before_runtime", "true");/)
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(CounterPage)
    |> assert_count(1)
    |> assert_same_page_load()
    |> assert_script_result("return globalThis.__backBeforeInlineScript;", true)
  end

  # The reloaded document's own script presses Back and holds its socket from opening until the
  # browser has gone back (see BackBeforeSocketPage). The page's bundle is held back from the
  # navigation on, so the reload fetches it afresh rather than finding it in the browser's cache,
  # and the page doesn't mount before that. The script marks the document it runs in, which is the
  # one the counter page must be restored in.
  feature "Back before the socket opens restores the entry's page without a reload", %{
    session: session
  } do
    session
    |> visit(CounterPage)
    |> click(button("Increment"))
    |> assert_count(1)
    |> set_cookie(SlowPageBundle.cookie(), "4000")
    |> click(link("Back before socket link"))
    |> assert_has(css("#back_before_socket_title"))
    |> execute_script(~s/sessionStorage.setItem("history_url_back_before_socket", "true");/)
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(CounterPage)
    |> assert_count(1)
    |> assert_same_page_load()
    |> assert_script_result("return globalThis.__mountedBeforeBack;", false)
  end

  # The other page's bundle is held back, so the page is on screen before it mounts, while the
  # runtime still holds the counter page it was left from. Back is pressed in that stretch.
  feature "Forward after a Back made while a page first loads shows that page", %{
    session: session
  } do
    session
    |> visit(CounterPage)
    |> click(button("Increment"))
    |> assert_count(1)
    |> set_cookie(SlowPageBundle.cookie(), "4000")
    |> click(link("Other page link"))
    |> assert_text("History URL / Other Page")
    |> go_back()
    |> assert_page(CounterPage)
    |> assert_count(1)
    |> set_cookie(SlowPageBundle.cookie(), "0")
    |> go_forward()
    |> assert_text("History URL / Other Page")
    |> refute_has(css("#count"))
  end

  # The other page's bundle is held back, so the page is on screen before it mounts, while the
  # runtime still holds the counter page it was left from. The app is left in that stretch, and its
  # session runs Chrome with the back/forward cache turned off, so going back past the external
  # page loads a new document for the counter page, in which Forward is an in-document navigation.
  @sessions [[capabilities: capabilities_without_back_forward_cache()]]
  feature "Forward to a page left while it first loads shows that page in a later document", %{
    session: session
  } do
    session
    |> visit(CounterPage)
    |> click(button("Increment"))
    |> assert_count(1)
    |> set_cookie(SlowPageBundle.cookie(), "4000")
    |> click(link("Other page link"))
    |> assert_text("History URL / Other Page")
    |> visit("/external")
    |> assert_text("External Page")
    |> set_cookie(SlowPageBundle.cookie(), "0")
    |> mark_document()
    |> execute_script("history.go(-2);")
    |> wait_for_unmarked_document()
    |> assert_page(CounterPage)
    |> assert_count(1)
    |> go_forward()
    |> assert_text("History URL / Other Page")
    |> refute_has(css("#count"))
  end
end
