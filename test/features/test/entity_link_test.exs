defmodule HologramFeatureTests.EntityLinkTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  require Hologram.Query

  alias Hologram.DB
  alias Hologram.Query
  alias HologramFeatureTests.Entities.Docket
  alias HologramFeatureTests.Entities.Sticker
  alias HologramFeatureTests.EntityLinkPage

  setup do
    truncate_every_entity_table()

    %{status: "open"}
    |> Docket.new()
    |> DB.create!()

    sticker =
      %{name: "urgent"}
      |> Sticker.new()
      |> DB.create!()

    {:ok, sticker: sticker}
  end

  feature "adds and deletes a to-many link given the linked entity in the browser", %{
    session: session,
    sticker: sticker
  } do
    session
    |> visit(EntityLinkPage)
    |> await_local_fill()
    |> click(button("Add sticker"))
    |> assert_text(css("#result"), "added")
    |> await_pending_writes(0)

    assert [%Docket{stickers: [%Sticker{id: sticker_id}]}] = read_dockets()
    assert sticker_id == sticker.id

    session
    |> click(button("Delete sticker"))
    |> assert_text(css("#result"), "deleted")
    |> await_pending_writes(0)

    assert [%Docket{stickers: []}] = read_dockets()
  end

  feature "creates an entity with a to-many link in the browser", %{
    session: session,
    sticker: sticker
  } do
    session
    |> visit(EntityLinkPage)
    |> await_local_fill()
    |> click(button("Create with sticker"))
    |> assert_text(css("#result"), "created")
    |> await_pending_writes(0)

    assert %Docket{stickers: [%Sticker{id: sticker_id}]} =
             Enum.find(read_dockets(), &(&1.status == "draft"))

    assert sticker_id == sticker.id
  end

  # The clock step comes last: the browser keeps its clock, so every later write would be refused too.
  feature "refuses a to-many link added by a browser whose clock runs too far ahead", %{
    session: session
  } do
    session
    |> visit(EntityLinkPage)
    |> await_local_fill()
    |> execute_script("const now = Date.now; Date.now = () => now() + 3_600_000;")
    |> click(button("Add sticker"))
    |> assert_text(css("#result"), "added")

    assert [%{"rejectionReason" => ":invalid_stamp", "rejectionWriteIndex" => 0}] =
             await_rejected_writes(session)

    assert [%Docket{stickers: []}] = read_dockets()
  end

  defp read_dockets do
    Docket
    |> Query.include(stickers)
    |> DB.read()
  end
end
