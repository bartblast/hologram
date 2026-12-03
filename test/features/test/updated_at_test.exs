defmodule HologramFeatureTests.UpdatedAtTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Journal
  alias HologramFeatureTests.UpdatedAtPage

  setup do
    truncate_every_entity_table()

    journal_a = create_journal("a")

    # Both rows' created_at hold milliseconds, so b is made a millisecond on at least - in the same
    # one, the order before any edit would fall to their ids.
    Process.sleep(2)

    journal_b = create_journal("b")

    {:ok, journal_a: journal_a, journal_b: journal_b}
  end

  # The notes of a are written while their batch is held, then the server edits b and then a, then
  # the batch reaches the server - the order of an offline edit and the edits others made meanwhile.
  # The newest edit of a is the server's, so a stays the one edited last, both while the older edit
  # waits and once it lands.
  feature "keeps updated_at at the newest edit when an older edit to another field lands late",
          %{journal_a: journal_a, journal_b: journal_b, session: session} do
    session
    |> visit(UpdatedAtPage)
    |> await_local_fill()
    |> await_local_read("Show order", "order", "b(none), a(none)")
    |> hold_mutation_requests()
    |> click(button("Write notes"))
    |> await_pending_writes(1)

    # updated_at holds milliseconds, so each edit is made a millisecond on at least.
    Process.sleep(2)
    DB.update!(Journal, journal_b.id, title: "b2")

    Process.sleep(2)
    DB.update!(Journal, journal_a.id, title: "a2")

    edited = DB.read(Journal, journal_a.id)

    session
    |> await_local_read("Show order", "order", "a2(mine), b2(none)")
    |> release_mutations()
    |> await_pending_writes(0)
    |> await_local_read("Show order", "order", "a2(mine), b2(none)")

    landed = DB.read(Journal, journal_a.id)

    assert %Journal{notes: "mine", title: "a2"} = landed
    assert landed.updated_at == edited.updated_at
    assert DateTime.compare(landed.server_updated_at, edited.server_updated_at) == :gt
  end

  defp create_journal(title) do
    %{notes: "none", title: title}
    |> Journal.new()
    |> DB.create!()
  end
end
