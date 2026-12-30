defmodule HologramFeatureTests.Navigation.FailedPageCodeTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.Navigation.Page1
  alias HologramFeatureTests.Navigation.Page2
  alias Wallaby.Browser

  @failed_script_message "Failed to load script: /hologram/page-HologramFeatureTests.Navigation."

  @notice_text "This page didn't finish loading, so parts of it may not work."

  @pathname_script "return window.location.pathname;"

  @raised_page_script """
  return {
    notice: document.getElementById("hologram-page-failure-notice")?.textContent ?? null,
    pageLoad: globalThis.__thisPageLoad ?? null,
    pathname: window.location.pathname,
    title: document.querySelector("h1").textContent
  };
  """

  # Waits until the notice says its text, which it does a moment after it appears, then returns what
  # the page shows. Read without checking the browser log, since a page whose render raised raises
  # again in each later render.
  defp await_raised_page_notice(session) do
    {:ok, result} =
      Browser.retry(fn ->
        {:ok, result} =
          session.driver.execute_script(session, @raised_page_script, [], check_logs: false)

        if String.contains?(result["notice"] || "", @notice_text) do
          {:ok, result}
        else
          {:error, result}
        end
      end)

    result
  end

  feature "a page opened with a link works once its code is fetched again", %{session: session} do
    session
    |> visit(Page1)
    |> mark_this_page_load()
    |> simulate_failing_page_bundle(1)

    assert_js_error session, @failed_script_message <> "Page2", fn ->
      click(session, link("Page 2 link"))
    end

    session
    |> assert_page(Page2)
    |> click(button("Put page 2 result A"))
    |> assert_text("Page 2 result A")
    |> assert_same_page_load()
  end

  feature "a page put by an action works once its code is fetched again", %{session: session} do
    session
    |> visit(Page1)
    |> mark_this_page_load()
    |> simulate_failing_page_bundle(1)

    assert_js_error session, @failed_script_message <> "Page2", fn ->
      click(session, button("Change page"))
    end

    session
    |> assert_page(Page2)
    |> click(button("Put page 2 result A"))
    |> assert_text("Page 2 result A")
    |> assert_same_page_load()
  end

  # The reload leaves a document without page 1's code, so that going back has to fetch it. The
  # count of 0 keeps the browser from holding the code in its cache.
  feature "going back to a page whose code can't be fetched loads its document once", %{
    session: session
  } do
    session
    |> visit("/external")
    |> simulate_failing_page_bundle(0)
    |> visit(Page1)
    |> click(button("Put page 1 result A"))
    |> assert_text("Page 1 result A")
    |> click(link("Page 2 link"))
    |> assert_page(Page2)
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(Page2)
    |> mark_document()
    |> simulate_failing_page_bundle(1)

    assert_js_error session, @failed_script_message <> "Page1", fn ->
      go_back(session)
    end

    session
    |> wait_for_unmarked_document()
    |> mark_this_page_load()
    |> assert_page(Page1)
    |> assert_text("Page 1 result A")
    |> click(button("Put page 1 result B"))
    |> assert_text("Page 1 result B")
    |> assert_same_page_load()
  end

  feature "a page whose code keeps failing to load says so and isn't loaded afresh", %{
    session: session
  } do
    session
    |> visit(Page1)
    |> mark_this_page_load()
    |> simulate_failing_page_bundle(1_000)

    assert_js_error session, @failed_script_message <> "Page2", fn ->
      click(session, link("Page 2 link"))
    end

    session
    |> assert_has(css("#hologram-page-failure-notice", text: @notice_text))
    |> assert_text("Page 2 title")
    |> assert_script_result(@pathname_script, "/navigation/2")
    |> assert_same_page_load()
  end

  feature "a page whose render raises in the browser says so under its own URL", %{
    session: session
  } do
    session
    |> visit(Page1)
    |> mark_this_page_load()

    assert_js_error session, "Function :os.getpid/0 is not yet ported", fn ->
      click(session, link("Raising render link"))
    end

    assert %{
             "pageLoad" => "held",
             "pathname" => "/navigation/raising-render",
             "title" => "Raising render title"
           } = await_raised_page_notice(session)
  end
end
