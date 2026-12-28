defmodule HologramFeatureTests.InspectTest do
  use HologramFeatureTests.TestCase, async: true

  import Hologram.Query, only: [filter: 2, include: 2, sort: 2, take: 2]

  alias HologramFeatureTests.Entities.Track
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

  feature "a query built in the browser", %{session: session} do
    query =
      Track
      |> filter(title: "abc")
      |> include(album)
      |> sort(title)
      |> take(10)

    expected_text = inspect(query)

    assert expected_text =~ "%Hologram.Query{entity: HologramFeatureTests.Entities.Track, filter:"

    session
    |> visit(InspectPage)
    |> click(button("Browser query"))
    |> await_result(expected_text)
  end

  feature "a query the server put in state", %{session: session} do
    query =
      Track
      |> filter(title != "abc")
      |> include(album)
      |> sort(title: :desc)
      |> take(5)

    expected_text = inspect(query)

    assert expected_text =~ "%Hologram.Query{entity: HologramFeatureTests.Entities.Track, filter:"

    session
    |> visit(InspectPage)
    |> click(button("Server query"))
    |> await_result(expected_text)
  end

  feature "the base option", %{session: session} do
    expected_text = inspect({255, -10, 1..20, <<1, 171>>}, base: :hex)

    assert expected_text =~ "0xFF"

    session
    |> visit(InspectPage)
    |> click(button("Base"))
    |> await_result(expected_text)
  end

  feature "the binaries option", %{session: session} do
    expected_text = inspect({"abc", ["żó"]}, binaries: :as_binaries)

    assert expected_text =~ "<<97, 98, 99>>"

    session
    |> visit(InspectPage)
    |> click(button("Binaries"))
    |> await_result(expected_text)
  end

  feature "the charlists option", %{session: session} do
    expected_text = inspect({~c"abc", [~c"def"]}, charlists: :as_lists)

    assert expected_text =~ "[97, 98, 99]"

    session
    |> visit(InspectPage)
    |> click(button("Charlists"))
    |> await_result(expected_text)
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
    term = [name: "abc", tags: [:first, :second, :third], size: {1.5, 20}]
    expected_text = inspect(term, pretty: true, width: 30)

    assert expected_text =~ "\n"

    session
    |> visit(InspectPage)
    |> click(button("Pretty"))
    |> await_result(expected_text)
  end

  feature "the printable_limit option", %{session: session} do
    expected_text = inspect({"abcdef", ~c"abcdef"}, printable_limit: 3)

    assert expected_text =~ ~s("abc" <> ...)

    session
    |> visit(InspectPage)
    |> click(button("Cut text"))
    |> await_result(expected_text)
  end

  feature "the structs option", %{session: session} do
    # The order of a map's atom keys on the server depends on the VM.
    opts = [structs: false, custom_options: [sort_maps: true]]
    expected_text = inspect({1..10//2}, opts)

    assert expected_text =~ "__struct__: Range"

    session
    |> visit(InspectPage)
    |> click(button("Structs"))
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
