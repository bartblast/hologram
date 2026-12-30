defmodule HologramFeatureTests.ErrorPages.NavigationTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ErrorPages.ErrorPage1
  alias HologramFeatureTests.ErrorPages.ErrorPage2
  alias HologramFeatureTests.ErrorPages.ErrorPage3
  alias HologramFeatureTests.ErrorPages.Page1
  alias HologramFeatureTests.ErrorPages.Page10
  alias HologramFeatureTests.ErrorPages.Page2
  alias HologramFeatureTests.ErrorPages.Page3
  alias HologramFeatureTests.ErrorPages.Page4
  alias HologramFeatureTests.ErrorPages.Page8
  alias HologramFeatureTests.ErrorPages.Page9

  # The origin's inline script counts its own runs, and a document load would reset the count.
  @document_loads_script "return window.__documentLoads;"

  # Null in a document a full page load has put in place of the marked one.
  @marked_document_script "return globalThis.__hologramMarkedDocument ?? null;"

  @overlay css("#hologram-server-error-overlay")
  @overlay_dismiss_button css("#hologram-server-error-overlay button[aria-label='Dismiss']")

  @page_fetches_script "return globalThis.__pageFetches.answered;"

  describe "link component" do
    feature "shows the error page for a status set in middleware", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Forbidden link"))
      |> assert_error_page(ErrorPage1, Page2)
      |> assert_text("Error Pages / Error Page 1")
      |> assert_text(css("#status"), "403")
      |> assert_script_result(@document_loads_script, 1)
    end

    feature "shows the error page for a status set in init/3", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Not found link"))
      |> assert_error_page(ErrorPage2, Page4, id: 2)
      |> assert_text("Error Pages / Error Page 2")
      |> assert_text(css("#status"), "404")
      |> assert_script_result(@document_loads_script, 1)
    end

    # The press prefetches the page, and the click waits until the prefetch has finished.
    feature "shows the error page that was prefetched", %{session: session} do
      session
      |> visit(Page1)
      |> count_page_fetches()
      |> hover(link("Forbidden link"))
      |> button_down(:left)
      |> await_script_result(@page_fetches_script, 1)
      |> assert_text("Error Pages / Page 1")
      |> button_up(:left)
      |> assert_error_page(ErrorPage1, Page2)
      |> assert_text(css("#status"), "403")
      |> assert_script_result(@page_fetches_script, 1)
      |> assert_script_result(@document_loads_script, 1)
    end

    # element.click() fires click with no pointerdown before it, so nothing is prefetched.
    feature "shows the error page that was not prefetched", %{session: session} do
      session
      |> visit(Page1)
      |> execute_script("""
      Array.from(document.querySelectorAll("a"))
        .find((link) => link.textContent === "Forbidden link")
        .click();
      """)
      |> assert_error_page(ErrorPage1, Page2)
      |> assert_text(css("#status"), "403")
      |> assert_script_result(@document_loads_script, 1)
    end
  end

  describe "put_page" do
    feature "shows the error page for a status set in middleware", %{session: session} do
      session
      |> visit(Page1)
      |> click(button("Put forbidden page"))
      |> assert_error_page(ErrorPage1, Page2)
      |> assert_text(css("#status"), "403")
      |> assert_script_result(@document_loads_script, 1)
    end

    feature "shows the error page for a status set in init/3", %{session: session} do
      session
      |> visit(Page1)
      |> click(button("Put not found page"))
      |> assert_error_page(ErrorPage2, Page4, id: 2)
      |> assert_text(css("#status"), "404")
      |> assert_script_result(@document_loads_script, 1)
    end
  end

  describe "redirect" do
    feature "shows the error page at the path of the denied target", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Redirecting link"))
      |> assert_error_page(ErrorPage1, Page2)
      |> assert_text(css("#status"), "403")
      |> assert_script_result(@document_loads_script, 1)
    end
  end

  describe "navigated-to error page" do
    feature "runs an action", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Forbidden link"))
      |> assert_error_page(ErrorPage1, Page2)
      |> click(button("Run action"))
      |> assert_text(css("#result"), "action ran on 403")
    end

    feature "runs a command", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Forbidden link"))
      |> assert_error_page(ErrorPage1, Page2)
      |> click(button("Run command"))
      |> assert_text(css("#result"), "command ran on 403")
    end

    feature "navigates to a page that renders", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Forbidden link"))
      |> assert_error_page(ErrorPage1, Page2)
      |> click(link("Origin link"))
      |> assert_page(Page1)
      |> assert_text(css("#result"), "navigation origin")
    end

    # The same error page is mounted again, now for the other status it names.
    feature "navigates to a page denied with another status", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Forbidden link"))
      |> assert_error_page(ErrorPage1, Page2)
      |> click(button("Run action"))
      |> assert_text(css("#result"), "action ran on 403")
      |> click(link("Unauthorized link"))
      |> assert_error_page(ErrorPage1, Page3)
      |> assert_text(css("#status"), "401")
      |> assert_text(css("#result"), "none")
      |> click(button("Run action"))
      |> assert_text(css("#result"), "action ran on 401")
      |> assert_script_result(@document_loads_script, 1)
    end
  end

  describe "exception" do
    # The server logs the exception that is raised again once the error page is sent.
    @describetag :capture_log

    feature "shows the error page and the overlay for one raised in middleware", %{
      session: session
    } do
      session
      |> visit(Page1)
      |> count_page_fetches()
      |> click(link("Raising in middleware link"))
      |> assert_error_page(ErrorPage3, Page8)
      |> assert_text("Error Pages / Error Page 3")
      |> assert_text(css("#status"), "500")
      |> assert_text(@overlay, "Server Error")
      |> assert_text(@overlay, "** (RuntimeError) raised in middleware")
      |> assert_script_result(@page_fetches_script, 1)
      |> assert_script_result(@document_loads_script, 1)
    end

    feature "shows the error page and the overlay for one raised in init/3", %{session: session} do
      session
      |> visit(Page1)
      |> count_page_fetches()
      |> click(link("Raising in init link"))
      |> assert_error_page(ErrorPage3, Page9)
      |> assert_text("Error Pages / Error Page 3")
      |> assert_text(css("#status"), "500")
      |> assert_text(@overlay, "Server Error")
      |> assert_text(@overlay, "** (RuntimeError) raised in init/3")
      |> assert_script_result(@page_fetches_script, 1)
      |> assert_script_result(@document_loads_script, 1)
    end

    feature "shows the error page and the overlay for one raised in template", %{session: session} do
      session
      |> visit(Page1)
      |> count_page_fetches()
      |> click(link("Raising in template link"))
      |> assert_error_page(ErrorPage3, Page10)
      |> assert_text("Error Pages / Error Page 3")
      |> assert_text(css("#status"), "500")
      |> assert_text(@overlay, "Server Error")
      |> assert_text(@overlay, "** (RuntimeError) raised in template")
      |> assert_script_result(@page_fetches_script, 1)
      |> assert_script_result(@document_loads_script, 1)
    end

    feature "leaves the error page usable once the overlay is dismissed", %{session: session} do
      session
      |> visit(Page1)
      |> click(link("Raising in middleware link"))
      |> assert_error_page(ErrorPage3, Page8)
      |> click(@overlay_dismiss_button)
      |> refute_has(@overlay)
      |> click(button("Run action"))
      |> assert_text(css("#result"), "action ran on error page 3")
    end

    # The overlay covers the link, so the click is made by a script.
    feature "hides the overlay on navigation to another page", %{session: session} do
      session
      |> visit(Page1)
      |> mark_document()
      |> click(link("Raising in middleware link"))
      |> assert_error_page(ErrorPage3, Page8)
      |> assert_has(@overlay)
      |> execute_script("""
      Array.from(document.querySelectorAll("a"))
        .find((link) => link.textContent === "Origin link")
        .click();
      """)
      |> assert_page(Page1)
      |> refute_has(@overlay)
      |> assert_script_result(@marked_document_script, true)
    end

    feature "hides the overlay on Back", %{session: session} do
      session
      |> visit(Page1)
      |> mark_document()
      |> click(link("Raising in middleware link"))
      |> assert_error_page(ErrorPage3, Page8)
      |> assert_has(@overlay)
      |> go_back()
      |> assert_page(Page1)
      |> refute_has(@overlay)
      |> assert_script_result(@marked_document_script, true)
    end
  end

  describe "page_path" do
    feature "raises for an error page", %{session: session} do
      assert_client_error session,
                          ArgumentError,
                          ~s'error page "HologramFeatureTests.ErrorPages.ErrorPage1" has no route',
                          fn ->
                            session
                            |> visit(Page1)
                            |> click(button("Build error page path"))
                          end
    end
  end
end
