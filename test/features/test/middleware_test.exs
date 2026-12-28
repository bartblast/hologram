defmodule HologramFeatureTests.MiddlewareTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.Middleware.Page1
  alias HologramFeatureTests.Middleware.Page13
  alias HologramFeatureTests.Middleware.Page14
  alias HologramFeatureTests.Middleware.Page15
  alias HologramFeatureTests.Middleware.Page16
  alias HologramFeatureTests.Middleware.Page17
  alias HologramFeatureTests.Middleware.Page18
  alias HologramFeatureTests.Middleware.Page19
  alias HologramFeatureTests.Middleware.Page20
  alias HologramFeatureTests.Middleware.Page23
  alias HologramFeatureTests.Middleware.Page3
  alias HologramFeatureTests.Middleware.Page5
  alias HologramFeatureTests.Middleware.Page6
  alias HologramFeatureTests.Middleware.Page7
  alias HologramFeatureTests.Middleware.Page8
  alias HologramFeatureTests.Middleware.Page9
  alias HologramFeatureTestsWeb.Endpoint

  # Counts the page requests that were answered. A new document starts with no counts.
  @page_fetches_script "return globalThis.__pageFetches?.answered ?? null;"

  # Asserts that the middleware and init/3 of page 23 got a GET request for its URL.
  defp assert_clashing_page_request(session) do
    path = "/middleware/22/stats"

    assert_request(session, {:get, path, "", "#{Endpoint.url()}#{path}"})
  end

  # Asserts that the middleware and init/3 of page 20 got a GET request for its URL.
  defp assert_page_request(session, raw_query) do
    path = "/middleware/20/1"

    assert_request(session, {:get, path, raw_query, "#{Endpoint.url()}#{path}?#{raw_query}"})
  end

  defp assert_request(session, expected_request) do
    request = inspect(expected_request)

    session
    |> assert_text(css("#middleware_request"), request)
    |> assert_text(css("#init_request"), request)
  end

  describe "page middleware" do
    feature "enriches the server struct before rendering", %{session: session} do
      session
      |> visit(Page1)
      |> assert_text("enriched by middleware")
    end

    # Visit by explicit path: a redirect mounts a different page, so the page-module
    # form of visit would wait for this page to mount (it never does) until it times out.
    feature "redirects to another page", %{session: session} do
      session
      |> visit("/middleware/2")
      |> assert_text("redirect target reached")
    end

    # Visit by explicit path: a terminal deny response mounts no client runtime, so the
    # page-module form of visit would hang waiting for one until it times out.
    feature "denies the request with a terminal response", %{session: session} do
      session
      |> visit("/middleware/4")
      |> assert_text("access forbidden by middleware")
    end

    feature "folds a module and a function middleware", %{session: session} do
      session
      |> visit(Page5)
      |> assert_text("shared middleware ran / inline middleware")
    end
  end

  describe "middleware redirects reached by navigating" do
    # A navigation is answered with a description of the page, so a redirect has to be described
    # too. Before that, the client followed it inside the fetch: the target's content rendered, but
    # under the clicked page's path.
    feature "lands on the target, with the target's path", %{session: session} do
      session
      |> visit(Page9)
      |> assert_text(css("#result"), "navigation origin")
      |> click(link("Redirecting link"))
      |> assert_page(Page3)
      |> assert_text(css("#result"), "redirect target reached")
    end

    feature "does not reload the document", %{session: session} do
      session
      |> visit(Page9)
      |> assert_text(css("#result"), "navigation origin")
      # The origin's inline script counts its own runs, and a document load would run it again.
      |> assert_script_result("return window.__documentLoads;", 1)
      |> click(link("Redirecting link"))
      |> assert_page(Page3)
      |> assert_script_result("return window.__documentLoads;", 1)
    end

    # The pages passed through on the way are not places to go back to, which is how a browser
    # treats a redirect chain of its own.
    feature "leaves one history entry, holding the target", %{session: session} do
      session
      |> visit(Page9)
      |> assert_text(css("#result"), "navigation origin")
      |> click(link("Redirecting link"))
      |> assert_page(Page3)
      |> go_back()
      |> assert_page(Page9)
      |> assert_text(css("#result"), "navigation origin")
    end

    feature "follows a redirect to a page that redirects again", %{session: session} do
      session
      |> visit(Page9)
      |> assert_text(css("#result"), "navigation origin")
      |> click(link("Redirect chain link"))
      |> assert_page(Page3)
      |> assert_text(css("#result"), "redirect target reached")
    end

    # A target no page owns is one only the browser can reach, so this one does load the document.
    feature "hands a target outside the app to the browser", %{session: session} do
      session
      |> visit(Page9)
      |> assert_text(css("#result"), "navigation origin")
      |> click(link("Non-page redirect link"))
      |> assert_text("pong")
    end

    # A denial is a dead end rather than a navigation, so the browser answers it and shows what a
    # typed-in URL would have shown.
    feature "hands a denying middleware's response to the browser", %{session: session} do
      session
      |> visit(Page9)
      |> assert_text(css("#result"), "navigation origin")
      |> click(link("Denied link"))
      |> assert_text("access forbidden by middleware")
    end
  end

  describe "command middleware" do
    feature "folds a module and a function middleware", %{session: session} do
      session
      |> visit(Page6)
      |> click(css("button[id='run_command']"))
      |> assert_text(css("#result"), "shared middleware ran / inline middleware")
    end

    feature "a redirect lands on the target, with the target's path", %{session: session} do
      session
      |> visit(Page17)
      |> click(css("#redirect_to_page"))
      |> assert_page(Page18)
      |> assert_text(css("#result"), "middleware runs: 1, init runs: 1")
    end

    feature "a redirect does not reload the document", %{session: session} do
      session
      |> visit(Page17)
      # The origin's inline script counts its own runs, and a document load would run it again.
      |> assert_script_result("return window.__documentLoads;", 1)
      |> click(css("#redirect_to_page"))
      |> assert_page(Page18)
      |> assert_script_result("return window.__documentLoads;", 1)
    end

    feature "a redirect leaves one history entry, holding the target", %{session: session} do
      session
      |> visit(Page17)
      |> click(css("#redirect_to_page"))
      |> assert_page(Page18)
      |> go_back()
      |> assert_page(Page17)
      |> assert_text(css("#result"), "command origin")
    end

    feature "a component's middleware redirects the component's command", %{session: session} do
      session
      |> visit(Page17)
      |> click(css("#run_gated_command"))
      |> assert_page(Page3)
      |> assert_text(css("#result"), "redirect target reached")
    end

    feature "a redirect passes the params to the target page", %{session: session} do
      session
      |> visit(Page17)
      |> click(css("#redirect_to_page_with_params"))
      |> assert_page(Page13, a: 5, b: "command_redirect")
      |> assert_text(css("#result"), inspect(%{a: 5, b: "command_redirect"}))
    end

    # A target no page owns is one only the browser can reach, so this one does load the document.
    feature "a redirect to a path no page owns goes to the browser", %{session: session} do
      session
      |> visit(Page17)
      |> click(css("#redirect_to_non_page"))
      |> assert_text("pong")
      |> assert_script_result("return window.location.pathname;", "/hologram/ping")
    end

    feature "a redirect to another origin goes to the browser", %{session: session} do
      session
      |> visit(Page17)
      |> assert_script_result("return window.location.hostname;", "localhost")
      |> click(css("#redirect_to_other_origin"))
      |> assert_text("pong")
      |> assert_script_result("return window.location.hostname;", "127.0.0.1")
    end

    # Wallaby raises when the browser logs an uncaught JavaScript error, so the steps after the
    # first click also check that the 204 left none.
    feature "a 204 leaves the page as it is, and its next command works", %{session: session} do
      session
      |> visit(Page17)
      |> click(css("#no_content"))
      |> assert_text(css("#result"), "command origin")
      |> click(css("#pass"))
      |> assert_text(css("#result"), "command ran")
      |> assert_page(Page17)
    end

    feature "a 403 fails the command, and the page stays", %{session: session} do
      visit(session, Page17)

      assert_js_error(session, "command failed: 403", fn ->
        click(session, css("#forbidden"))
      end)

      session
      |> assert_page(Page17)
      |> assert_text(css("#result"), "command origin")
    end
  end

  describe "params in page middleware" do
    # Visit by explicit path: a redirect mounts a different page, so the page-module
    # form of visit would wait for this page to mount (it never does) until it times out.
    feature "redirects by route params on a full page load", %{session: session} do
      session
      |> visit("/middleware/12/1/load_redirect")
      |> assert_page(Page13, a: 1, b: "load_redirect")
      |> assert_text(css("#result"), inspect(%{a: 1, b: "load_redirect"}))
    end

    feature "redirects by route params on navigation", %{session: session} do
      session
      |> visit(Page14)
      |> assert_text(css("#result"), "navigation origin")
      |> click(link("Redirecting link"))
      |> assert_page(Page13, a: 2, b: "link_redirect")
      |> assert_text(css("#result"), inspect(%{a: 2, b: "link_redirect"}))
    end

    feature "passes cast route params to the page on a full page load", %{session: session} do
      session
      |> visit(Page15, a: 3, b: "load_stash")
      |> assert_text(css("#result"), inspect(%{a: 3, b: "load_stash"}))
    end

    feature "passes cast route params to the page on navigation", %{session: session} do
      session
      |> visit(Page14)
      |> assert_text(css("#result"), "navigation origin")
      |> click(link("Rendered link"))
      |> assert_page(Page15, a: 4, b: "link_stash")
      |> assert_text(css("#result"), inspect(%{a: 4, b: "link_stash"}))
    end
  end

  describe "page URL in page middleware and init/3" do
    feature "on a full page load", %{session: session} do
      session
      |> visit(Page20, a: 1, b: "my value")
      |> assert_page_request("b=my%20value")
    end

    feature "after a link click", %{session: session} do
      session
      |> visit(Page19)
      |> click(link("Page link"))
      |> assert_page(Page20, a: 1, b: "my value")
      |> assert_page_request("b=my%20value")
    end

    feature "after put_page", %{session: session} do
      session
      |> visit(Page19)
      |> click(css("#put_page"))
      |> assert_page(Page20, a: 1, b: "my value")
      |> assert_page_request("b=my%20value")
    end

    # Visit by explicit path: a redirect mounts a different page, so the page-module
    # form of visit would wait for this page to mount (it never does) until it times out.
    feature "after a redirect on a full page load", %{session: session} do
      session
      |> visit("/middleware/21")
      |> assert_page(Page20, a: 1, b: "my value")
      |> assert_page_request("b=my+value&c=undeclared")
    end

    feature "after a redirect on navigation", %{session: session} do
      session
      |> visit(Page19)
      |> click(link("Redirecting link"))
      |> assert_page(Page20, a: 1, b: "my value")
      |> assert_page_request("b=my+value&c=undeclared")
    end
  end

  # The link names page 22, with the param value that makes its address the one of page 23.
  describe "link to an address that belongs to another page" do
    # element.click() fires click with no pointerdown before it, so nothing is prefetched.
    feature "opens the page a reload opens", %{session: session} do
      session
      |> visit(Page19)
      |> count_page_fetches()
      |> execute_script("""
      Array.from(document.querySelectorAll("a"))
        .find((link) => link.textContent === "Clashing link")
        .click();
      """)
      |> assert_page(Page23)
      |> assert_clashing_page_request()
      |> assert_script_result(@page_fetches_script, 1)
      |> mark_document()
      |> reload()
      |> wait_for_unmarked_document()
      |> assert_page(Page23)
      |> assert_clashing_page_request()
    end

    # The press prefetches the page, and the click waits until the prefetch has finished.
    feature "opens the page a reload opens when it was prefetched", %{session: session} do
      session
      |> visit(Page19)
      |> count_page_fetches()
      |> hover(link("Clashing link"))
      |> button_down(:left)
      |> await_script_result(@page_fetches_script, 1)
      |> assert_text("Middleware / Page 19")
      |> button_up(:left)
      |> assert_page(Page23)
      |> assert_clashing_page_request()
      |> assert_script_result(@page_fetches_script, 1)
    end
  end

  describe "params in command middleware" do
    feature "reads the params of a page command", %{session: session} do
      session
      |> visit(Page16)
      |> click(css("#run_page_command"))
      |> assert_text(css("#page_result"), inspect("page_command"))
    end

    feature "reads the params of a component command", %{session: session} do
      session
      |> visit(Page16)
      |> click(css("#run_component_command"))
      |> assert_text(css("#component_result"), inspect("component_command"))
    end
  end

  describe "composition" do
    feature "accumulates base-module middleware ahead of the page's own", %{session: session} do
      session
      |> visit(Page7)
      |> assert_text("shared middleware ran / own middleware")
    end

    feature "runs a composite middleware attached to a page", %{session: session} do
      session
      |> visit(Page8)
      |> assert_text("shared middleware ran / nested middleware")
    end
  end
end
