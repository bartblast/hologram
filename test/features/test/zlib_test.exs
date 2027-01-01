defmodule HologramFeatureTests.ZlibTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ZlibPage

  feature "the browser unpacks what the server packed", %{session: session} do
    session
    |> visit(ZlibPage)
    |> click(button("Unpack intact"))
    |> assert_text(css("#result"), "[true, true, true]")
  end

  feature "the server and the browser unpack what the browser packed", %{session: session} do
    session
    |> visit(ZlibPage)
    |> click(button("Pack"))
    |> assert_text(
      css("#result"),
      "%{browser: [true, true, true], server: [true, true, true]}"
    )
  end

  feature "the browser rescues the error of damaged data", %{session: session} do
    session
    |> visit(ZlibPage)
    |> click(button("Unpack damaged"))
    |> assert_text(css("#result"), "[:data_error, :data_error, :data_error]")
  end
end
