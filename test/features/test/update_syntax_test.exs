defmodule HologramFeatureTests.UpdateSyntaxTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.UpdateSyntaxPage

  feature "missing key", %{session: session} do
    assert_client_error session, KeyError, "key :x not found", fn ->
      session
      |> visit(UpdateSyntaxPage)
      |> click(css("button[id='missing key']"))
    end
  end

  feature "struct update", %{session: session} do
    session
    |> visit(UpdateSyntaxPage)
    |> click(css("button[id='struct update']"))
    |> assert_text(
      css("#result"),
      "%HologramFeatureTests.UpdateSyntaxStructFixture{limit: 3, other: 99}"
    )
  end
end
