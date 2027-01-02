defmodule HologramFeatureTests.LogHandlersTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.LogHandlersPage

  feature "a handler added in an action gets the events, and the console still does", %{
    session: session
  } do
    session =
      session
      |> visit_with_handler()
      |> log_in_action()
      |> click(button("Read texts"))
      |> assert_text(css("#result"), ~s'["my action text"]')

    assert printed_texts(session) == ["[error] my action text"]
  end

  feature "a removed handler gets no more events", %{session: session} do
    session =
      session
      |> visit_with_handler()
      |> log_in_action()
      |> click(button("Remove handler"))
      |> assert_text(css("#result"), "{:removed, :ok}")
      |> log_in_action()
      |> click(button("Read texts"))
      |> assert_text(css("#result"), ~s'["my action text"]')

    assert printed_texts(session) == ["[error] my action text", "[error] my action text"]
  end

  feature "a handler gets the crash of a GenServer with the text the console gets", %{
    session: session
  } do
    session =
      session
      |> visit_with_handler()
      |> click(button("Crash GenServer"))
      |> assert_text(css("#result"), ":crashed")
      |> click(button("Read texts"))
      |> assert_text(css("#result"), ~r/^\["GenServer #PID<.+> terminating/)

    assert ["[error] " <> text] = printed_texts(session)
    assert text =~ "** (HologramFeatureTests.SelfExceptionFixture) raised in #PID<"

    assert script_result(session, "return document.querySelector('#result').textContent;") ==
             inspect([text])
  end

  # A template can't wait for a message, and the handler waits for its agent. The sync stream can render
  # the page more times, and each render logs the text again.
  feature "a handler that waits gets an event logged in a template", %{session: session} do
    session =
      session
      |> visit_with_handler()
      |> click(button("Log in template"))
      |> assert_text(css("#logged_in_template"), ":ok")
      |> click(button("Read texts"))
      |> assert_text(css("#result"), ~r/^\["my template text"/)

    unique_printed_texts =
      session
      |> printed_texts()
      |> Enum.uniq()

    assert unique_printed_texts == ["[error] my template text"]
  end

  defp log_in_action(session) do
    session
    |> click(button("Log in action"))
    |> assert_text(css("#result"), "{:logged, :ok}")
  end

  # Every recorded call of console.error has the text as its only argument.
  defp printed_texts(session) do
    for [text] <- script_result(session, "return globalThis.__printed;"), do: text
  end

  defp visit_with_handler(session) do
    session
    |> visit(LogHandlersPage)
    |> record_console("error")
    |> click(button("Add handler"))
    |> assert_text(css("#result"), "{:added, :ok}")
  end
end
