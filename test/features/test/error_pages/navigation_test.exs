defmodule HologramFeatureTests.ErrorPages.NavigationTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ErrorPages.ErrorPage1
  alias HologramFeatureTests.ErrorPages.ErrorPage2
  alias HologramFeatureTests.ErrorPages.Page1
  alias HologramFeatureTests.ErrorPages.Page2
  alias HologramFeatureTests.ErrorPages.Page3
  alias HologramFeatureTests.ErrorPages.Page4

  # The origin's inline script counts its own runs, and a document load would reset the count.
  @document_loads_script "return window.__documentLoads;"

  @page_fetches_script """
  return performance
    .getEntriesByType("resource")
    .filter((entry) => new URL(entry.name).pathname.startsWith("/hologram/page/"))
    .length;
  """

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

    # The press prefetches the page, and the pause lets the prefetch finish before the click.
    feature "shows the error page that was prefetched", %{session: session} do
      session
      |> visit(Page1)
      |> hover(link("Forbidden link"))
      |> button_down(:left)
      |> sleep(1_000)
      |> assert_script_result(@page_fetches_script, 1)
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
