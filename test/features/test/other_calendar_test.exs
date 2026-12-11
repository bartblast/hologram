defmodule HologramFeatureTests.OtherCalendarTest do
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Kiosk
  alias HologramFeatureTests.OtherCalendarPage

  setup do
    truncate_every_entity_table()

    %{name: "the kiosk"}
    |> Kiosk.new()
    |> DB.create!()

    :ok
  end

  defp visit_with_kiosk(session) do
    session
    |> visit(OtherCalendarPage)
    |> assert_text(css("#kiosks"), "the kiosk")
    |> await_local_fill()
  end

  feature "reads a date in another calendar with a field that isn't an integer as stored", %{
    session: session
  } do
    session
    |> visit_with_kiosk()
    |> click(button("Ask about a malformed date"))
    |> assert_text(css("#result"), "malformed_date_true")
  end

  feature "reads a date in another calendar as stored", %{session: session} do
    session
    |> visit_with_kiosk()
    |> click(button("Ask about a well-formed date"))
    |> assert_text(css("#result"), "other_date_true")
  end

  feature "reads a time in another calendar as stored", %{session: session} do
    session
    |> visit_with_kiosk()
    |> click(button("Ask about a well-formed time"))
    |> assert_text(css("#result"), "other_time_true")
  end
end
