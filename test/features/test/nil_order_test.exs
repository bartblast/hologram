defmodule HologramFeatureTests.NilOrderTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  require Hologram.Query

  alias Hologram.DB
  alias Hologram.Query
  alias HologramFeatureTests.Entities.Event
  alias HologramFeatureTests.NilOrderPage

  setup do
    truncate_every_entity_table()

    :ok
  end

  # Two of the four events have no day. A descending sort still puts them last, so the newest two
  # days are the two dated events - on the server and over the browser's own rows alike.
  feature "sorts events with no day last in a descending sort", %{session: session} do
    for {name, held_on} <- [
          {"undated_1", nil},
          {"early", ~D[2026-01-01]},
          {"undated_2", nil},
          {"late", ~D[2026-02-01]}
        ] do
      %{held_on: held_on, name: name}
      |> Event.new()
      |> DB.create!()
    end

    assert [%Event{name: "late"}, %Event{name: "early"}] =
             Event
             |> Query.sort(held_on: :desc)
             |> Query.take(2)
             |> DB.read()

    session
    |> visit(NilOrderPage)
    |> assert_text(css("#top_days"), ~r/^late,early$/)
    |> assert_text(css("#events"), ~r/^early,late,undated_1,undated_2$/)
    |> await_local_fill()
    |> await_local_read("Read top days", "local_top_days", "late,early")
  end
end
