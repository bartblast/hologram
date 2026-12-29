defmodule HologramFeatureTests.ErrorPages.HistoryTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ErrorPages.ErrorPage1
  alias HologramFeatureTests.ErrorPages.Page1
  alias HologramFeatureTests.ErrorPages.Page2
  alias HologramFeatureTests.ErrorPages.Page6
  alias HologramFeatureTests.ErrorPages.Page7

  # The result is state only the page on screen holds, so Back and Forward show it only by
  # restoring the page as it was left. Each command's result is waited for before the next step, so
  # that what the command changed is what the next request finds.

  # Null in a document a full page load has put in place of the marked one.
  @marked_document_script "return globalThis.__hologramMarkedDocument ?? null;"

  # Live reload counts as on in the test env, and where it's on, Back and Forward ask for the page an
  # error page stands in for again. Turned off in the document, so that they restore the error page as
  # in production. Lasts until the next full page load.
  defp disable_live_reload(session) do
    execute_script(session, "globalThis.Hologram.config.liveReload = false;")
  end

  # Makes each page this document fetches from here on fail, as with the connection gone. A page the
  # browser loads itself still comes, and the document it loads fetches pages again.
  defp fail_page_fetches(session) do
    execute_script(session, """
    const send = window.fetch;

    window.fetch = (resource, options) => {
      if (new Headers(options?.headers).has("hologram-page-request")) {
        return Promise.reject(new TypeError("Failed to fetch"));
      }

      return send(resource, options);
    };
    """)
  end

  # The driver raises on an error the page logs, whichever step it happens to come up in. The page
  # doesn't log the uncaught ones past this.
  defp keep_js_errors_from_the_driver(session) do
    execute_script(session, """
    for (const type of ["error", "unhandledrejection"]) {
      addEventListener(type, (event) => event.preventDefault());
    }
    """)
  end

  defp log_in(session) do
    session
    |> click(button("Log in"))
    |> assert_text(css("#result"), "logged in")
  end

  defp log_out(session) do
    session
    |> click(button("Log out"))
    |> assert_text(css("#result"), "logged out")
  end

  # Leaves the app through a full page load and comes back. The session runs Chrome with the
  # back/forward cache turned off, so Back loads a new document, and the mark makes the test fail if
  # the browser still brings the old one back. The user is logged in, as the browser can otherwise
  # load that document from its HTTP cache, without asking the server.
  defp go_back_from_external_page(session) do
    session
    |> mark_document()
    |> click(link("External link"))
    |> assert_text("External Page")
    |> go_back()
    |> wait_for_unmarked_document()
  end

  # Opens page 7 as a logged-in user and gets the session denied from it, which page 7 itself
  # doesn't notice.
  defp visit_page_7_and_deny(session) do
    session
    |> visit(Page1)
    |> log_in()
    |> visit(Page7)
    |> click(button("Deny"))
    |> assert_text(css("#result"), "denied with 403")
  end

  describe "the user did not change" do
    feature "restores an error page as it was left on Back", %{session: session} do
      session
      |> visit(Page1)
      |> mark_document()
      |> disable_live_reload()
      |> click(link("Forbidden link"))
      |> assert_error_page(ErrorPage1, Page2)
      |> click(button("Run action"))
      |> assert_text(css("#result"), "action ran on 403")
      |> click(link("Origin link"))
      |> assert_page(Page1)
      |> go_back()
      |> assert_error_page(ErrorPage1, Page2)
      |> assert_text(css("#status"), "403")
      |> assert_text(css("#result"), "action ran on 403")
      |> assert_script_result(@marked_document_script, true)
    end

    feature "restores an error page left after a full page load as it was left", %{
      session: session
    } do
      session
      |> visit("/error-pages/2")
      |> assert_error_page(ErrorPage1, Page2)
      |> mark_document()
      |> disable_live_reload()
      |> click(button("Run action"))
      |> assert_text(css("#result"), "action ran on 403")
      |> click(link("Origin link"))
      |> assert_page(Page1)
      |> go_back()
      |> assert_error_page(ErrorPage1, Page2)
      |> assert_text(css("#status"), "403")
      |> assert_text(css("#result"), "action ran on 403")
      |> assert_script_result(@marked_document_script, true)
    end

    feature "restores the pages on both sides on Back from an error page and Forward to it", %{
      session: session
    } do
      session
      |> visit(Page1)
      |> mark_document()
      |> disable_live_reload()
      |> click(button("Run action"))
      |> assert_text(css("#result"), "action ran on page 1")
      |> click(link("Forbidden link"))
      |> assert_error_page(ErrorPage1, Page2)
      |> click(button("Run action"))
      |> assert_text(css("#result"), "action ran on 403")
      |> go_back()
      |> assert_page(Page1)
      |> assert_text(css("#result"), "action ran on page 1")
      |> go_forward()
      |> assert_error_page(ErrorPage1, Page2)
      |> assert_text(css("#status"), "403")
      |> assert_text(css("#result"), "action ran on 403")
      |> assert_script_result(@marked_document_script, true)
    end
  end

  describe "the user changed" do
    feature "shows the requested page on Back to an error page after a login", %{
      session: session
    } do
      session
      |> visit(Page1)
      |> mark_document()
      |> click(link("Login required link"))
      |> assert_error_page(ErrorPage1, Page6)
      |> assert_text(css("#status"), "401")
      |> click(link("Origin link"))
      |> assert_page(Page1)
      |> log_in()
      |> go_back()
      |> assert_page(Page6)
      |> assert_text(css("#user"), "alice")
      |> assert_script_result(@marked_document_script, true)
    end

    # The requested page comes from the document's boot data here.
    feature "shows the requested page on Back to an error page the browser loaded", %{
      session: session
    } do
      session
      |> visit("/error-pages/6")
      |> assert_error_page(ErrorPage1, Page6)
      |> mark_document()
      |> click(link("Origin link"))
      |> assert_page(Page1)
      |> log_in()
      |> go_back()
      |> assert_page(Page6)
      |> assert_text(css("#user"), "alice")
      |> assert_script_result(@marked_document_script, true)
    end

    # The requested page comes from the snapshot the error page was restored from here. The action
    # makes sure that the error page is on screen again before it is left.
    feature "shows the requested page on Back to an error page that was restored before", %{
      session: session
    } do
      session
      |> visit(Page1)
      |> mark_document()
      |> disable_live_reload()
      |> click(link("Login required link"))
      |> assert_error_page(ErrorPage1, Page6)
      |> click(link("Origin link"))
      |> assert_page(Page1)
      |> go_back()
      |> assert_error_page(ErrorPage1, Page6)
      |> click(button("Run action"))
      |> assert_text(css("#result"), "action ran on 401")
      |> click(link("Origin link"))
      |> assert_page(Page1)
      |> log_in()
      |> go_back()
      |> assert_page(Page6)
      |> assert_text(css("#user"), "alice")
      |> assert_script_result(@marked_document_script, true)
    end

    # The error page put into the entry on the first Back carries the requested page as well.
    feature "shows an error page on Back to a page after a logout, and the page after a login", %{
      session: session
    } do
      session
      |> visit(Page1)
      |> mark_document()
      |> log_in()
      |> click(link("Login required link"))
      |> assert_page(Page6)
      |> assert_text(css("#user"), "alice")
      |> click(link("Origin link"))
      |> assert_page(Page1)
      |> log_out()
      |> go_back()
      |> assert_error_page(ErrorPage1, Page6)
      |> assert_text(css("#status"), "401")
      |> click(link("Origin link"))
      |> assert_page(Page1)
      |> log_in()
      |> go_back()
      |> assert_page(Page6)
      |> assert_text(css("#user"), "alice")
      |> assert_script_result(@marked_document_script, true)
    end

    # The login makes the browser ask for the page again rather than restore it. The action makes
    # sure that the page shown works, since the one being left runs no actions any more.
    feature "loads the page afresh when its request fails on Back after a login", %{
      session: session
    } do
      session
      |> visit(Page1)
      |> click(link("Login required link"))
      |> assert_error_page(ErrorPage1, Page6)
      |> click(link("Origin link"))
      |> assert_page(Page1)
      |> log_in()
      |> mark_document()
      |> keep_js_errors_from_the_driver()
      |> fail_page_fetches()
      |> execute_script("history.go(-2);")
      |> wait_for_unmarked_document()
      |> assert_page(Page1)
      |> click(button("Run action"))
      |> assert_text(css("#result"), "action ran on page 1")
    end
  end

  describe "back from a page outside the app" do
    @sessions [[capabilities: capabilities_without_back_forward_cache()]]
    feature "restores an error page the server still answers with", %{session: session} do
      session
      |> visit(Page1)
      |> log_in()
      |> visit("/error-pages/2")
      |> assert_error_page(ErrorPage1, Page2)
      |> click(button("Run action"))
      |> assert_text(css("#result"), "action ran on 403")
      |> go_back_from_external_page()
      |> assert_error_page(ErrorPage1, Page2)
      |> assert_text(css("#status"), "403")
      |> assert_text(css("#result"), "action ran on 403")
    end

    @sessions [[capabilities: capabilities_without_back_forward_cache()]]
    feature "shows the error page the server now answers with in place of a page", %{
      session: session
    } do
      session
      |> visit_page_7_and_deny()
      |> go_back_from_external_page()
      |> assert_error_page(ErrorPage1, Page7)
      |> assert_text(css("#status"), "403")
      |> assert_text(css("#result"), "none")
      |> click(button("Run action"))
      |> assert_text(css("#result"), "action ran on 403")
    end

    @sessions [[capabilities: capabilities_without_back_forward_cache()]]
    feature "shows the page the server now answers with in place of an error page", %{
      session: session
    } do
      session
      |> visit_page_7_and_deny()
      |> visit("/error-pages/7")
      |> assert_error_page(ErrorPage1, Page7)
      |> click(button("Allow page 7"))
      |> assert_text(css("#result"), "page 7 allowed")
      |> go_back_from_external_page()
      |> assert_page(Page7)
      |> assert_text(css("#result"), "none")
    end

    @sessions [[capabilities: capabilities_without_back_forward_cache()]]
    feature "shows the error page the server now answers with for another status", %{
      session: session
    } do
      session
      |> visit_page_7_and_deny()
      |> visit("/error-pages/7")
      |> assert_error_page(ErrorPage1, Page7)
      |> assert_text(css("#status"), "403")
      |> click(button("Deny page 7 with 401"))
      |> assert_text(css("#result"), "page 7 denied with 401")
      |> go_back_from_external_page()
      |> assert_error_page(ErrorPage1, Page7)
      |> assert_text(css("#status"), "401")
      |> assert_text(css("#result"), "none")
    end
  end
end
