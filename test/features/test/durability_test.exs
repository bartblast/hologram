defmodule HologramFeatureTests.DurabilityTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.ActionWritesPage
  alias HologramFeatureTests.DurabilityPage
  alias HologramFeatureTests.Entities.Product
  alias HologramFeatureTests.Entities.Todo

  # What the client held in memory until now it keeps between page loads, so these read the SECOND
  # visit rather than the first.
  #
  # The lever is emptying the SERVER between the two: a TRUNCATE writes nothing to the operations
  # log, so a returning client is never told the rows are gone and the stream has nothing to send
  # it. Anything on screen after that came out of the browser's own store. (Holding the stream open
  # instead does not work: `visit/3` blocks until the client reports a connection, so a page whose
  # stream never attaches never finishes visiting.)
  #
  # The lever holds only for a browser that left with a place, and one past the rows' own changes
  # in the log, so the first visit waits for both. The place comes with the marker ending the fill,
  # after the rows are on screen, and rows stored with no place are dropped by the next page load.
  # And a place below the rows' changes has them replayed from the emptied tables, or reads as one
  # from before the log (see `await_log_settled/0`).
  #
  # Every one of these leans on a Wallaby session being a fresh Chrome profile, and so an empty
  # store to begin with - nothing truncates a browser's database.

  # Every table, not only the products: the client's pot is app-wide, so a row left in any synced
  # table could stand in for what the browser is supposed to have kept.
  setup do
    truncate_every_entity_table()

    :ok
  end

  feature "shows rows the page did not carry, out of what the browser kept", %{session: session} do
    %{name: "abacus"}
    |> Product.new()
    |> DB.create!()

    %{name: "armchair"}
    |> Product.new()
    |> DB.create!()

    await_log_settled()

    session
    |> visit(DurabilityPage)
    |> click(button("Show products"))
    |> assert_text(css("#live_products"), ~r/^abacus,armchair$/)
    |> await_local_fill()
    |> await_durable_writes()

    truncate_every_entity_table()

    session
    |> visit(DurabilityPage)
    |> click(button("Show products"))
    |> assert_text(css("#live_products"), ~r/^abacus,armchair$/)
    |> assert_script_result(
      "return globalThis.Hologram.durability.mode();",
      "indexeddb"
    )
  end

  # The page offers a fresh pair on every load and a browser already holding one ignores it -
  # re-minting per load would abandon the numbering its batches are identified by.
  feature "keeps the identity it was given across a page load", %{session: session} do
    session
    |> visit(DurabilityPage)
    |> await_durable_writes()

    held = script_result(session, "return globalThis.Hologram.durability.replicaId();")

    session
    |> reload()
    |> assert_page(DurabilityPage)
    |> await_durable_writes()

    kept = script_result(session, "return globalThis.Hologram.durability.replicaId();")
    minted = script_result(session, "return globalThis.Hologram.replicaId;")

    # Every comparison below has two halves that can be nil - the client presents no identity until
    # one is adopted - and nil == nil would pass while proving neither that a pair was kept nor
    # that the page offered a different one. So each is pinned as a real id first.
    assert is_binary(held) and held != ""
    assert is_binary(kept) and kept != ""
    assert is_binary(minted) and minted != ""

    assert kept == held

    # The page did mint a fresh one, and the client is not presenting it.
    refute minted == held
  end

  # The first vote is in the store and on its way when the second one's filing fails, and the store
  # refuses to let go of it once it's answered. So the next load sends it again, and only under the
  # identity it was first sent with does the server answer it from its record instead of counting
  # it a second time.
  feature "applies a write once when its answer arrives after the store failed", %{
    session: session
  } do
    visited =
      session
      |> visit(ActionWritesPage)
      |> click(button("Add one todo"))
      |> assert_text(css("#todos"), "alpha 0")

    assert [%Todo{votes: 0}] = await_server_todos(1)

    failed =
      visited
      |> await_pending_writes(0)
      |> hold_mutation_requests()
      |> click(button("Vote"))
      |> assert_text(css("#todos"), "alpha 1")
      |> await_durable_writes()
      |> fail_store_writes()
      |> click(button("Vote"))
      |> assert_text(css("#todos"), "alpha 2")
      |> await_memory_mode()
      |> release_mutations()

    assert %Todo{votes: 2} = await_server_votes(2)

    reloaded =
      failed
      |> await_pending_writes(0)
      |> mark_document()
      |> reload()
      |> wait_for_unmarked_document()
      |> assert_page(ActionWritesPage)

    assert script_result(reloaded, "return globalThis.Hologram.durability.storedBatches();") == 1

    reloaded
    |> await_pending_writes(0)
    |> assert_text(css("#todos"), "alpha 2")

    assert [%Todo{votes: 2}] = DB.read(Todo)
  end

  # The batch's delete is lost, so a tab loading later takes it up again, and the frame carrying
  # its move is stored only after the tab that sent it let go of it. What keeps the later tab from
  # folding the move over a row that already holds it is the mark that frame stores on the batch's
  # record, in the same transaction as the row.
  #
  # The gate is armed on a fresh stream, and the vote's frame is held behind the reconnect's marker
  # until the answer is in. The later tab is a second one rather than a reload, so the batch it
  # takes up goes out through the first tab, which holds it unanswered: the server's answer to it
  # would correct what the later tab shows.
  feature "counts a moved counter once when its delete is lost and its frame lands after the answer",
          %{session: session} do
    filled =
      session
      |> visit(ActionWritesPage)
      |> click(button("Add one todo"))
      |> assert_text(css("#todos"), "alpha 0")

    assert [%Todo{votes: 0}] = await_server_todos(1)

    held =
      filled
      |> await_pending_writes(0)
      |> await_durable_writes()
      |> hold_sync_frames()

    simulate_sse_disconnect(current_instance_id(held))

    answered =
      held
      |> await_held_all_marker()
      |> drop_queue_deletes()
      |> click(button("Vote"))
      |> assert_text(css("#todos"), "alpha 1")
      |> await_pending_writes(0)

    assert %Todo{votes: 1} = await_server_votes(1)

    first = tab_handle(answered)

    later =
      answered
      |> await_held(~s(event.type === "sync_deltas"))
      |> release_sync_frames()
      |> await_durable_writes()
      |> hold_mutation_requests()
      |> open_tab(ActionWritesPage)
      |> await_pending_writes(1)
      |> assert_text(css("#todos"), "alpha 1")

    later
    |> focus_tab(first)
    |> release_mutations()

    later
    |> await_pending_writes(0)
    |> assert_text(css("#todos"), "alpha 1")

    assert [%Todo{votes: 1}] = DB.read(Todo)
  end

  # There is deliberately no feature here for the place a returning client resumes from, and the
  # reason is worth keeping: nothing a browser can be asked would discriminate. The completeness
  # marker now hands over a place on every connect, a first arrival included, so a client that
  # restored nothing still reports one - and the only honest signal, the `cursor` the greeting
  # carries, is not readable from a driven browser. A feature asserting it would pass whether or
  # not anything was restored, which is worse than not having one.
  #
  # What covers the claim instead: `durability_test.mjs`'s "fills the database with the stored rows
  # and answers the place they are dated at" for the round trip, and `sse_test.mjs`'s "keeps the
  # place the completeness marker names" for the frame that supplies it.
end
