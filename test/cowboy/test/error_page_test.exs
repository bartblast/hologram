defmodule HologramCowboyTests.ErrorPageTest do
  use HologramCowboyTests.TestCase, async: false

  @overlay css("#hologram-server-error-overlay")

  @response_status_script "return performance.getEntriesByType('navigation')[0].responseStatus;"

  # The server logs the exception that is raised again once the error page is sent.
  @tag :capture_log
  feature "the error page is served for an exception", %{session: session} do
    # The raising page is visited by path: the error page is mounted instead of it, so the
    # page-module form of visit would time out waiting for it.
    visit(session, "/raising")

    assert_text(session, css("#status"), "500")

    # The client shows the overlay once it has mounted the error page.
    assert_text(session, @overlay, "** (RuntimeError) raised in init/3")

    execute_script(session, @response_status_script, [], fn status -> assert status == 500 end)
  end
end
