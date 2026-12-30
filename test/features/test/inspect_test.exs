defmodule HologramFeatureTests.InspectTest do
  use HologramFeatureTests.TestCase, async: true

  import Hologram.Query, only: [filter: 2, include: 2, sort: 2, take: 2]

  alias Hologram.DB
  alias Hologram.Entity.ServerOnly
  alias HologramFeatureTests.Entities.Album
  alias HologramFeatureTests.Entities.Event
  alias HologramFeatureTests.Entities.Track
  alias HologramFeatureTests.InspectFixtures.DerivedStruct
  alias HologramFeatureTests.InspectFixtures.ImplementedStruct
  alias HologramFeatureTests.InspectFixtures.PlainStruct
  alias HologramFeatureTests.InspectFixtures.RaisingStruct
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

  feature "a query with a date in its filter", %{session: session} do
    expected_text =
      Event
      |> filter(held_on: ^~D[2026-03-01])
      |> inspect()

    assert expected_text =~ "~D[2026-03-01]"

    session
    |> visit(InspectPage)
    |> click(button("Date query"))
    |> await_result(expected_text)
  end

  feature "a struct with its own implementation", %{session: session} do
    expected_text = inspect([%ImplementedStruct{amount: 5, currency: "EUR"}])

    assert expected_text == "[#Price<5 EUR>]"

    session
    |> visit(InspectPage)
    |> click(button("Own implementation"))
    |> await_result(expected_text)
  end

  feature "a struct with a derived implementation that hides a field", %{session: session} do
    expected_text = inspect(%DerivedStruct{name: "abc", secret: "my_secret"})

    assert expected_text ==
             ~s(#HologramFeatureTests.InspectFixtures.DerivedStruct<name: "abc", ...>)

    session
    |> visit(InspectPage)
    |> click(button("Derived implementation"))
    |> await_result(expected_text)
  end

  feature "a struct without an implementation", %{session: session} do
    expected_text = inspect(%PlainStruct{size: 1, label: "abc", held_on: ~D[2026-03-01]})

    assert expected_text ==
             ~s(%HologramFeatureTests.InspectFixtures.PlainStruct{size: 1, label: "abc", held_on: ~D[2026-03-01]})

    session
    |> visit(InspectPage)
    |> click(button("Without implementation"))
    |> await_result(expected_text)
  end

  feature "a struct built in the browser", %{session: session} do
    expected_text = inspect(MapSet.new([3, 1, 2]))

    assert expected_text == "MapSet.new([1, 2, 3])"

    session
    |> visit(InspectPage)
    |> click(button("Map set"))
    |> await_result(expected_text)
  end

  feature "a struct whose implementation raises", %{session: session} do
    # The order of a map's atom keys on the server depends on the VM. The stack frames of the browser
    # and the server differ, so both texts are cut before them.
    [expected_text, _stacktrace] =
      %RaisingStruct{value: 1}
      |> inspect(custom_options: [sort_maps: true])
      |> String.split("\n\n  Stacktrace:")

    assert expected_text =~ "#Inspect.Error<"
    assert expected_text =~ "my message"

    session
    |> visit(InspectPage)
    |> click(button("Raising implementation"))
    |> await_script_result(
      "return document.querySelector('#result').textContent.split('\\n\\n  Stacktrace:')[0];",
      expected_text
    )
  end

  feature "a synced entity with a relationship that isn't included", %{session: session} do
    album =
      [name: "my_album"]
      |> Album.new()
      |> DB.create!()

    [album_id: album.id, tag: "my_tag", title: "abc"]
    |> Track.new()
    |> DB.create!()

    [track] = DB.read(Track)

    expected_text =
      track
      |> browser_copy()
      |> inspect()

    assert expected_text =~ "album: %Hologram.Entity.NotIncluded{"

    session
    |> visit(InspectPage)
    |> click(button("Entity"))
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

  feature "the inspect_fun option", %{session: session} do
    struct = %PlainStruct{size: 1, label: "abc", held_on: ~D[2026-03-01]}

    expected_text =
      inspect({1, [2, "abc"], struct}, inspect_fun: &InspectPage.mark_integers/2)

    assert expected_text =~ ~s({<1>, [<2>, "abc"])
    assert expected_text =~ "size: <1>"

    session
    |> visit(InspectPage)
    |> click(button("Custom function"))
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

  # The row as the browser gets it: with the sequence numbers a server read leaves waiting, and
  # without the value and the revision of the server-only attribute.
  defp browser_copy(track) do
    {waiting, metadata} = Map.get_and_update!(track.__meta__, :waiting, &{&1, %{}})
    revisions = Map.delete(metadata.revisions, :tag)

    track
    |> Map.merge(waiting)
    |> Map.merge(%{
      __meta__: %{metadata | revisions: revisions},
      tag: %ServerOnly{__meta__: %{field: :tag}}
    })
  end
end
