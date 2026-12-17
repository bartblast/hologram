defmodule HologramFeatureTests.ExternalTermFormatTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ExternalTermFormatPage

  feature "the server decodes a term of mixed types the browser encoded", %{session: session} do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Encode mixed term"))
    |> assert_text(css("#result"), "true")
  end

  feature "the browser encodes a large map with :deterministic to the server's bytes", %{
    session: session
  } do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Encode large map"))
    |> assert_text(css("#result"), "true")
  end

  feature "the server decodes a term the browser compressed", %{session: session} do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Encode compressed"))
    |> assert_text(css("#result"), "{true, true}")
  end

  feature "the browser decodes a term the server compressed", %{session: session} do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Decode compressed"))
    |> assert_text(css("#result"), "{true, true}")
  end

  feature "the browser calls a capture it decoded", %{session: session} do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Call decoded capture"))
    |> assert_text(css("#result"), "{2, 42}")
  end

  feature "the server reads a capture the browser decoded", %{session: session} do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Send decoded capture"))
    |> assert_text(css("#result"), "true")
  end
end
