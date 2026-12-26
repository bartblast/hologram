defmodule HologramFeatureTests.InspectTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.InspectPage

  feature "a keyword list with a nil key", %{session: session} do
    session
    |> visit(InspectPage)
    |> click(button("Keyword list"))
    |> await_result(inspect(nil: 1, true: 2, "a b": 3))
  end

  feature "a descending range", %{session: session} do
    session
    |> visit(InspectPage)
    |> click(button("Descending range"))
    |> await_result(inspect({10..1//-1, 10..1//-2}))
  end

  feature "the limit option", %{session: session} do
    expected_text = inspect([[1, 2, 3], {4, 5}, %{a: 6}, 7], limit: 5)

    assert expected_text =~ "..."

    session
    |> visit(InspectPage)
    |> click(button("Limit"))
    |> await_result(expected_text)
  end

  feature "the pretty and width options", %{session: session} do
    term = %{name: "abc", tags: [:first, :second, :third], size: {1.5, 20}}
    expected_text = inspect(term, pretty: true, width: 30)

    assert expected_text =~ "\n"

    session
    |> visit(InspectPage)
    |> click(button("Pretty"))
    |> await_result(expected_text)
  end

  # Reads the raw text, since the browser driver trims the text it gives.
  defp await_result(session, expected_text) do
    await_script_result(
      session,
      "return document.querySelector('#result').textContent;",
      expected_text
    )
  end
end
