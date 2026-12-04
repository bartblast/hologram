defmodule HologramFeatureTests.UpdatedAtTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Journal
  alias HologramFeatureTests.UpdatedAtPage

  setup do
    truncate_every_entity_table()

    journal_a = create_journal("a")

    # A coarse clock can give both rows the same created_at, and the order before any edit would then
    # fall to their ids.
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

    # The browser's edit is stamped from a clock that counts milliseconds, and the server's clock can
    # be coarse, so each edit is made a little later than the one before.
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

  # The browser's clock stands still for its two edits, so the second one's stamp is a microsecond
  # above the first's. The server's own edit is made in the same test, at a later time.
  feature "shows the same microseconds in the browser and on the server",
          %{journal_a: journal, session: session} do
    session =
      session
      |> visit(UpdatedAtPage)
      |> await_local_fill()

    frozen_ms =
      script_result(session, "const now = Date.now(); Date.now = () => now; return now;")

    session
    |> click(button("Write notes"))
    |> click(button("Write title"))
    |> await_pending_writes(0)

    landed = DB.read(Journal, journal.id)

    assert %Journal{notes: "mine", title: "a2"} = landed
    assert landed.updated_at == DateTime.from_unix!(frozen_ms * 1_000 + 1, :microsecond)

    await_shown_updated_at(session, landed)

    Process.sleep(2)
    DB.update!(Journal, journal.id, title: "a3")

    edited = DB.read(Journal, journal.id)

    assert DateTime.compare(edited.updated_at, landed.updated_at) == :gt

    await_shown_updated_at(session, edited)
  end

  defp await_shown_updated_at(session, journal) do
    expected = DateTime.to_iso8601(journal.updated_at)

    await_local_read(session, "Show updated at", "updated_at", expected)
  end

  defp create_journal(title) do
    %{notes: "none", title: title}
    |> Journal.new()
    |> DB.create!()
  end
end
