defmodule HologramCowboyTests.RegexEngineTest do
  use HologramCowboyTests.TestCase, async: false

  alias HologramCowboyTests.InterpolatedRegexPage
  alias HologramCowboyTests.PlainPage
  alias HologramCowboyTests.PushedRegexPage
  alias HologramCowboyTests.RegexFromStringPage
  alias HologramCowboyTests.RegexInStatePage
  alias HologramCowboyTests.RegexPage

  @pushed_channel :pushed_regex

  feature "a page with no regex loads no engine", %{session: session} do
    session
    |> visit(PlainPage)
    |> refute_regex_engine()
    |> refute_regex_compiler()
  end

  feature "a page whose client code makes a regex loads the engine", %{session: session} do
    session
    |> visit(RegexPage)
    |> assert_regex_engine()
    |> click(css("#run"))
    |> assert_text(css("#result"), "found 42")
    |> refute_regex_compiler()
  end

  feature "a page whose client code compiles a string loads the compiler too", %{session: session} do
    session
    |> visit(RegexFromStringPage)
    |> assert_regex_engine()
    |> assert_regex_compiler()
    |> click(css("#run"))
    |> assert_text(css("#result"), "found 42")
  end

  feature "a page whose client code interpolates a regex loads the compiler too", %{
    session: session
  } do
    session
    |> visit(InterpolatedRegexPage)
    |> assert_regex_engine()
    |> assert_regex_compiler()
    |> click(css("#run"))
    |> assert_text(css("#result"), "found 42")
  end

  feature "a regex in the initial state of a page that makes none runs", %{session: session} do
    session
    |> visit(RegexInStatePage)
    |> assert_regex_engine()
    |> click(css("#run"))
    |> assert_text(css("#result"), "found 42")
    |> refute_regex_compiler()
  end

  feature "a regex from a command runs on a page that makes none", %{session: session} do
    session
    |> visit(PushedRegexPage)
    |> refute_regex_engine()
    |> click(css("#send"))
    |> assert_text(css("#result"), "found 42")
    |> assert_regex_engine()
    |> refute_regex_compiler()
  end

  feature "a regex from a command brings the data of its Unicode property", %{session: session} do
    session
    |> visit(PushedRegexPage)
    |> refute_regex_engine()
    |> click(css("#send_property"))
    |> assert_text(css("#result"), "found 42")
    |> assert_regex_engine()
    |> refute_regex_compiler()
  end

  @sessions 2
  feature "a regex from a broadcast runs on a page that makes none",
          %{sessions: [session_1, session_2]} do
    session_1 = visit(session_1, PushedRegexPage)
    session_2 = visit(session_2, PushedRegexPage)

    # Both connections must be subscribed before the broadcast.
    wait_for_subscription(session_2, @pushed_channel, 2)

    refute_regex_engine(session_1)
    refute_regex_engine(session_2)

    click(session_1, css("#broadcast"))

    # The originating tab gets the action as a self-echo in the command's reply, the other one as
    # an event on its stream.
    for session <- [session_1, session_2] do
      session
      |> assert_text(css("#result"), "found 42")
      |> assert_regex_engine()
      |> refute_regex_compiler()
    end
  end
end
