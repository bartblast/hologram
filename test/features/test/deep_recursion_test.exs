defmodule HologramFeatureTests.DeepRecursionTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.DeepRecursionPage

  feature "Enum functions give the server's results on 50,000 items", %{session: session} do
    session
    |> visit(DeepRecursionPage)
    |> click(button("Run Enum"))
    |> assert_text(css("#result"), DeepRecursionPage.enum_result())
  end

  feature "Enum.filter/2 gives the server's result on 50,000 items with a callback that awaits a task for each",
          %{session: session} do
    expected = DeepRecursionPage.filter_result(&(rem(&1, 3) == 0))

    session
    |> visit(DeepRecursionPage)
    |> click(button("Run awaiting filter"))
    |> assert_text(css("#result"), expected)
  end

  feature "List functions give the server's results on 50,000 items", %{session: session} do
    session
    |> visit(DeepRecursionPage)
    |> click(button("Run List"))
    |> assert_text(css("#result"), DeepRecursionPage.list_result())
  end

  feature "Map functions give the server's results on 50,000 items", %{session: session} do
    session
    |> visit(DeepRecursionPage)
    |> click(button("Run Map"))
    |> assert_text(css("#result"), DeepRecursionPage.map_result())
  end

  feature "the page's own recursive functions give the server's results on 50,000 items", %{
    session: session
  } do
    session
    |> visit(DeepRecursionPage)
    |> click(button("Run own functions"))
    |> assert_text(css("#result"), DeepRecursionPage.own_functions_result())
  end

  feature "String functions give the server's results on 50,000 characters", %{session: session} do
    session
    |> visit(DeepRecursionPage)
    |> click(button("Run String"))
    |> assert_text(css("#result"), DeepRecursionPage.string_result())
  end

  feature "a template renders a list of 5,000 items", %{session: session} do
    # The selector checks the number of the elements too.
    session
    |> visit(DeepRecursionPage)
    |> click(button("Render list"))
    |> assert_text(css("#items li:nth-child(5000):last-child"), "Item 5000")
  end
end
