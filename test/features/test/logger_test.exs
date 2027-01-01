defmodule HologramFeatureTests.LoggerTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.LoggerPage

  feature "a message function that raises logs its error", %{session: session} do
    text = logged_text(session, "Log raising fun")

    assert text =~ "[error] LAZY_FUN CRASH: {#Function<"
    assert String.ends_with?(text, ~s'Reason: {:error, %RuntimeError{message: "my fun error"}}')
  end

  feature "a message function waits for another process", %{session: session} do
    assert logged_text(session, "Log waiting fun") == ~s'[error] my prefix: "my text"'
  end

  # The error itself is logged at the debug level, and the app logs at the warning level.
  feature "a report whose callback raises is logged as an Erlang term", %{session: session} do
    assert logged_text(session, "Log raising callback") ==
             ~s'[error] FORMATTER CRASH: {report,\#{my_key => <<"my value">>}}'
  end

  # The only text in the console after the click. It's there before the action ends.
  defp logged_text(session, button_text) do
    session =
      session
      |> visit(LoggerPage)
      |> record_console("error")
      |> click(button(button_text))
      |> assert_text(css("#result"), ":ok")

    assert [[text]] = script_result(session, "return globalThis.__printed;")

    text
  end
end
