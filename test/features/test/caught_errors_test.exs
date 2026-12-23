defmodule HologramFeatureTests.CaughtErrorsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CaughtErrorsPage

  @page inspect(CaughtErrorsPage)

  @page_file ~s(~c"app/pages/caught_errors_page.ex")

  # The lines the pinned frames point at, in app/pages/caught_errors_page.ex.
  @raise_line 95
  @rescued_call_line 81

  # An error raised where code may catch it builds its report only once it leaves that code. The
  # browser takes the report when the error is last thrown, and passes it to the listeners of the
  # window's error event. The overlay and the browser's log can't tell that a report was missing by
  # then, as they're made after the error's message was read, which builds the report.
  defp assert_full_report(session, button_text, message) do
    session =
      session
      |> visit(CaughtErrorsPage)
      |> execute_script("""
      window.addEventListener("error", (event) => {
        window.__reported__ = event.message;
      });
      """)

    assert_client_error session, RuntimeError, message, fn ->
      click(session, button(button_text))
    end

    frame = "app/pages/caught_errors_page.ex:#{@raise_line}: #{@page}.raise_error/1\n"

    execute_script(session, "return window.__reported__;", [], fn reported ->
      assert reported =~ "** (RuntimeError) #{message}\n"
      assert reported =~ frame
      assert reported =~ "#{@page}.action/3\n"
    end)
  end

  describe "full report of an uncaught error" do
    feature "that no rescue clause matches", %{session: session} do
      assert_full_report(session, "No matching clause", "unmatched")
    end

    feature "that no rescue clause of a compiled function matches", %{session: session} do
      assert_full_report(session, "Compiled no matching clause", "compiled")
    end

    feature "that is reraised", %{session: session} do
      assert_full_report(session, "Reraised", "reraised")
    end

    feature "that a listener raises while a try dispatches the event", %{session: session} do
      session
      |> assert_full_report("Listener", "listener")
      |> assert_text(css("#result"), "{:dispatched, true}")
    end
  end

  feature "a rescued error's message and stacktrace", %{session: session} do
    expected =
      ~s/{"rescued", [/ <>
        "{#{@page}, :raise_error, 1, " <>
        "[file: #{@page_file}, line: #{@raise_line}, error_info: %{module: Exception}]}, " <>
        "{#{@page}, :action, 3, [file: #{@page_file}, line: #{@rescued_call_line}]}]}"

    session
    |> visit(CaughtErrorsPage)
    |> click(button("Rescued"))
    |> assert_text(css("#result"), expected)
  end
end
