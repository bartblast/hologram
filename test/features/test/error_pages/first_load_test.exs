defmodule HologramFeatureTests.ErrorPages.FirstLoadTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ErrorPages.ErrorPage1
  alias HologramFeatureTests.ErrorPages.ErrorPage2
  alias HologramFeatureTests.ErrorPages.Page2
  alias HologramFeatureTests.ErrorPages.Page3
  alias HologramFeatureTests.ErrorPages.Page4

  # Pages that answer with an error page are visited by explicit path: the error page is mounted
  # instead of them, so the page-module form of visit would time out waiting for them.

  @response_status_script "return performance.getEntriesByType('navigation')[0].responseStatus;"

  feature "shows the error page for a status set in middleware", %{session: session} do
    session
    |> visit("/error-pages/2")
    |> assert_error_page(ErrorPage1, Page2)
    |> assert_text("Error Pages / Error Page 1")
    |> assert_text(css("#status"), "403")
    |> assert_script_result(@response_status_script, 403)
  end

  feature "shows the error page for a status set in init/3", %{session: session} do
    session
    |> visit("/error-pages/4/2")
    |> assert_error_page(ErrorPage2, Page4, id: 2)
    |> assert_text("Error Pages / Error Page 2")
    |> assert_text(css("#status"), "404")
    |> assert_script_result(@response_status_script, 404)
  end

  feature "shows the requested page when it sets no status", %{session: session} do
    session
    |> visit(Page4, id: 1)
    |> assert_text(css("#result"), "record 1 found")
    |> assert_script_result(@response_status_script, 200)
  end

  feature "shows the same error page for another status it names", %{session: session} do
    session
    |> visit("/error-pages/3")
    |> assert_error_page(ErrorPage1, Page3)
    |> assert_text(css("#status"), "401")
    |> assert_script_result(@response_status_script, 401)
  end

  feature "shows the error page after a redirect to a denied page", %{session: session} do
    session
    |> visit("/error-pages/5")
    |> assert_error_page(ErrorPage1, Page2)
    |> assert_text(css("#status"), "403")
    |> assert_script_result(@response_status_script, 403)
  end

  feature "runs an action on the error page", %{session: session} do
    session
    |> visit("/error-pages/2")
    |> assert_error_page(ErrorPage1, Page2)
    |> click(button("Run action"))
    |> assert_text(css("#result"), "action ran on 403")
  end

  feature "runs a command on the error page", %{session: session} do
    session
    |> visit("/error-pages/2")
    |> assert_error_page(ErrorPage1, Page2)
    |> click(button("Run command"))
    |> assert_text(css("#result"), "command ran on 403")
  end
end
