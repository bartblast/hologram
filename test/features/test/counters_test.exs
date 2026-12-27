defmodule HologramFeatureTests.CountersTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CountersPage

  feature "an array kept in the state keeps its values between actions", %{session: session} do
    session
    |> visit(CountersPage)
    |> click(button("Create array"))
    |> assert_text(css("#result"), "created")
    |> click(button("Add to array"))
    |> assert_text(css("#result"), "0, 15")
    |> click(button("Add to array"))
    |> assert_text(css("#result"), "0, 20")
  end

  feature "values wrap at 64 bits", %{session: session} do
    session
    |> visit(CountersPage)
    |> click(button("Wrap at 64 bits"))
    |> assert_text(css("#result"), "-9223372036854775808, 9223372036854775807")
  end

  feature "an index out of range raises an error with a message", %{session: session} do
    session
    |> visit(CountersPage)
    |> click(button("Index out of range"))
    |> assert_text(css("#result"), "2nd argument: out of range")
  end
end
