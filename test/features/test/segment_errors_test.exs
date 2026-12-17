defmodule HologramFeatureTests.SegmentErrorsTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.SegmentErrorsPage

  feature "string in a float segment", %{session: session} do
    session
    |> visit(SegmentErrorsPage)
    |> click(button("String in float segment"))
    |> assert_text(
      css("#result"),
      ~s(construction of binary failed: segment 1 of type 'float': expected a float or an integer but got: "abc")
    )
  end

  feature "float in an integer segment", %{session: session} do
    session
    |> visit(SegmentErrorsPage)
    |> click(button("Float in integer segment"))
    |> assert_text(
      css("#result"),
      "construction of binary failed: segment 1 of type 'integer': expected an integer but got: 1.5"
    )
  end
end
