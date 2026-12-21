defmodule HologramFeatureTests.ParserRescuesTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ParserRescuesPage

  feature "the exceptions Elixir's parser raises are rescued by name", %{session: session} do
    session
    |> visit(ParserRescuesPage)
    |> click(button("Run"))
    |> assert_text(
      css("#result"),
      "[:syntax_error, :token_missing_error, :mismatched_delimiter_error]"
    )
  end
end
