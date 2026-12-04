defmodule HologramFeatureTests.InitResponsesTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.InitResponses.Page1
  alias HologramFeatureTests.InitResponses.Page4
  alias HologramFeatureTests.InitResponses.Page5

  describe "first load" do
    # Visit by explicit path: a redirect mounts a different page, so the page-module
    # form of visit would wait for this page to mount (it never does) until it times out.
    feature "redirects to another page", %{session: session} do
      session
      |> visit("/init-responses/2")
      |> assert_page(Page4)
      |> assert_text(css("#result"), "redirect target reached")
    end

    # Visit by explicit path: a terminal response with its own body mounts no client runtime,
    # so the page-module form of visit would hang waiting for one until it times out.
    feature "denies the request with its own body", %{session: session} do
      session
      |> visit("/init-responses/3")
      |> assert_text("access forbidden by init")
    end

    feature "renders the page for a param it accepts", %{session: session} do
      session
      |> visit(Page5, id: 1)
      |> assert_text(css("#result"), "record 1 found")
    end

    # Visit by explicit path for the same reason as in the denial test above.
    feature "answers 404 with its own body for a param it rejects", %{session: session} do
      session
      |> visit("/init-responses/5/2")
      |> assert_text("record 2 not found")
      |> assert_script_result(
        "return performance.getEntriesByType('navigation')[0].responseStatus;",
        404
      )
    end
  end

  describe "navigation" do
    feature "lands on the redirect target, with the target's path", %{session: session} do
      session
      |> visit(Page1)
      |> assert_text(css("#result"), "navigation origin")
      |> click(link("Redirecting link"))
      |> assert_page(Page4)
      |> assert_text(css("#result"), "redirect target reached")
    end

    feature "does not reload the document on a redirect", %{session: session} do
      session
      |> visit(Page1)
      |> assert_text(css("#result"), "navigation origin")
      # The origin's inline script counts its own runs, and a document load would run it again.
      |> assert_script_result("return window.__documentLoads;", 1)
      |> click(link("Redirecting link"))
      |> assert_page(Page4)
      |> assert_script_result("return window.__documentLoads;", 1)
    end

    # The page that redirects is not a place to go back to, which is how a browser treats
    # a redirect of its own.
    feature "leaves one history entry on a redirect, holding the target", %{session: session} do
      session
      |> visit(Page1)
      |> assert_text(css("#result"), "navigation origin")
      |> click(link("Redirecting link"))
      |> assert_page(Page4)
      |> go_back()
      |> assert_page(Page1)
      |> assert_text(css("#result"), "navigation origin")
    end

    # A denial is a dead end rather than a navigation, so the browser answers it and shows what
    # a typed-in URL would have shown.
    feature "hands a denial to the browser", %{session: session} do
      session
      |> visit(Page1)
      |> assert_text(css("#result"), "navigation origin")
      |> click(link("Denied link"))
      |> assert_text("access forbidden by init")
    end
  end
end
