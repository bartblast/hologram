defmodule HologramFeatureTests.UnicodeRegexesTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.UnicodeRegexesPage

  feature "ASCII option", %{session: session} do
    session
    |> visit(UnicodeRegexesPage)
    |> click(button("ASCII option"))
    |> assert_text(css("#result"), inspect({["cafe"], nil}))
  end

  feature "POSIX classes", %{session: session} do
    session
    |> visit(UnicodeRegexesPage)
    |> click(button("POSIX classes"))
    |> assert_text(css("#result"), inspect([{0, 25}]))
  end

  feature "shorthand", %{session: session} do
    session
    |> visit(UnicodeRegexesPage)
    |> click(button("Shorthand"))
    |> assert_text(css("#result"), inspect(["café"]))
  end

  feature "word boundary", %{session: session} do
    session
    |> visit(UnicodeRegexesPage)
    |> click(button("Word boundary"))
    |> assert_text(css("#result"), inspect([{4, 2}]))
  end
end
