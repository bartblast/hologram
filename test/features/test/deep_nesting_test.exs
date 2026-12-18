defmodule HologramFeatureTests.DeepNestingTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.DeepNestingPage

  feature "== on two deeply nested terms built apart", %{session: session} do
    session
    |> visit(DeepNestingPage)
    |> click(button("Equal"))
    |> assert_text(css("#result"), "true")
  end

  feature "< on two deeply nested terms that differ at the bottom", %{session: session} do
    session
    |> visit(DeepNestingPage)
    |> click(button("Less than"))
    |> assert_text(css("#result"), "true")
  end

  feature "Enum.sort/1 on deeply nested terms", %{session: session} do
    session
    |> visit(DeepNestingPage)
    |> click(button("Sort"))
    |> assert_text(css("#result"), "true")
  end

  feature "deeply nested term as a map key", %{session: session} do
    session
    |> visit(DeepNestingPage)
    |> click(button("Map key"))
    |> assert_text(css("#result"), "{:ok, :found}")
  end

  feature "inspect/2 on a deeply nested term", %{session: session} do
    # 50,000 pairs of braces around the 1.
    session
    |> visit(DeepNestingPage)
    |> click(button("Inspect"))
    |> assert_text(css("#result"), "100001")
  end

  feature "deeply nested term sent to the server and back", %{session: session} do
    session
    |> visit(DeepNestingPage)
    |> click(button("Send to server"))
    |> assert_text(css("#result"), "{true, true}")
  end
end
