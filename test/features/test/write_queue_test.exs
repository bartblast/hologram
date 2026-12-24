defmodule HologramFeatureTests.WriteQueueTest do
  # async: false - each test truncates the shared table.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias HologramFeatureTests.Entities.Todo
  alias HologramFeatureTests.WriteQueuePage

  # What the browser does with a write it could not deliver, or whose answer it never got, across a
  # page load. The lever in every scenario but the resent writes, which hold the answer instead, is
  # `hold_write_requests/1`: it parks the batch's request on the page that made it, and a reload
  # takes that page - and the parked request - with it. Whatever reaches the server afterwards was
  # taken up by the NEXT page load, out of the browser's own store.
  #
  # Todo references nothing, so it truncates alone. User is deliberately NOT truncated: it is
  # referenced by other tables, and the sign-in commands find their user by email, so one left by
  # an earlier run is exactly the row they want.
  setup do
    table = ~s("hologram_data"."#{Mapper.table_name(Todo)}")

    {:ok, _result} = Connection.query("TRUNCATE #{table}", [])

    :ok
  end

  # What changed before this is on the screen after the next animation frame. Without the wait, the
  # page's HTML, or what was shown before, could pass for it.
  defp await_next_render(session) do
    await_script(session, """
    return new Promise((resolve) => {
      requestAnimationFrame(() => requestAnimationFrame(() => resolve(true)));
    });
    """)
  end

  # The create and the rename are two batches, so the row exists before the rename lands, and
  # waiting for one row can read it between them.
  defp await_server_title(title) do
    Enum.reduce_while(1..100, [], fn _attempt, _acc ->
      todos = DB.read(Todo)

      if match?([%Todo{title: ^title}], todos) do
        {:halt, todos}
      else
        Process.sleep(50)
        {:cont, todos}
      end
    end)
  end

  # The resend went out under another identity than the first send, and was answered. Only a mounted
  # page counts: before its mount a page presents the pair it was rendered with, and only the mount
  # takes up the stored one, so that a page presenting another pair then had the stored one refused.
  defp await_resent(session, first_replica_id) do
    session
    |> await_script("""
    return globalThis.Hologram?.mountedPage === "#{inspect(WriteQueuePage)}" &&
      globalThis.Hologram.durability.replicaId() !== "#{first_replica_id}";
    """)
    |> await_pending_writes(0)
  end

  # A create applied a second time names a row the server holds already, so it would be refused.
  defp assert_created_once(session, first_replica_id) do
    session
    |> assert_has(css("#todos li", count: 1))
    |> assert_text(css("#todos"), "alpha 0")

    assert [%Todo{title: "alpha", votes: 0}] = DB.read(Todo)

    assert_recorded_once(session, first_replica_id)
  end

  defp assert_recorded_once(session, first_replica_id) do
    assert_script_result(session, "return globalThis.Hologram.writes.rejected();", [])

    assert [%{seq: 1, status: "confirmed"}] = write_batch_rows(first_replica_id)

    assert write_batch_rows(replica_id(session)) == []
  end

  # Every vote is a move, so one applied or shown a second time reads as 2.
  defp assert_voted_once(session, first_replica_id) do
    assert_text(session, css("#todos"), "alpha 1")

    assert [%Todo{votes: 1}] = DB.read(Todo)

    assert_recorded_once(session, first_replica_id)
  end

  defp create_alpha do
    %{title: "alpha"}
    |> Todo.new()
    |> DB.create!()
  end

  # Records the console lines that say what a proxy has to let through for a batch it refused.
  defp record_too_large_warnings(session) do
    execute_script(session, """
    globalThis.__tooLargeWarnings = [];
    const warn = console.warn;

    console.warn = (...args) => {
      if (String(args[0]).includes("was refused as too big")) {
        globalThis.__tooLargeWarnings.push(String(args[0]));
      }

      warn(...args);
    };
    """)
  end

  # Reloads the page while the browser's store holds the vote's batch and no row, and blocks until
  # the new page shows what it made of the two.
  defp reload_with_vote_only_queued(session) do
    session
    |> await_pending_writes(1)
    |> await_stored_rows(Todo, [])
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(WriteQueuePage)
    |> await_write_on_hold()
    |> await_pending_writes(1)
    |> await_next_render()
  end

  defp replica_id(session) do
    script_result(session, "return globalThis.Hologram.durability.replicaId();")
  end

  defp stored_batches(session) do
    script_result(session, "return globalThis.Hologram.durability.storedBatches();")
  end

  # A batch is applied by the server under the user of the session that SENDS it, so a page
  # somebody else has signed in on must not send it - and must not drop it either. The negative
  # half (Bob's page sends nothing) is pinned by the positive halves around it: the batch is still
  # STORED while Bob is signed in, and it LANDS once Alice is back. A run in which Bob's page sent
  # it fails `DB.read(Todo) == []`, and a run in which it was dropped fails the final
  # `await_server_todos(1)`.
  #
  # Each sign-in is followed by a reload, because a command changes the session and not the page
  # already mounted - the owner a page's batches are sealed under is the one it was MOUNTED under.
  feature "keeps a write made by another user waiting for that user", %{session: session} do
    session
    |> visit(WriteQueuePage)
    |> click(button("Log in as Alice"))
    |> assert_text(css("#result"), "logged_in_alice")
    |> reload()
    |> assert_page(WriteQueuePage)
    |> hold_write_requests()
    |> click(button("Create alpha"))
    |> assert_text(css("#todos"), "alpha 0")
    |> await_pending_writes(1)
    |> await_durable_writes()
    |> click(button("Log in as Bob"))
    |> assert_text(css("#result"), "logged_in_bob")
    |> reload()
    |> assert_page(WriteQueuePage)
    |> await_pending_writes(0)

    assert stored_batches(session) == 1

    refute_text(session, css("#todos"), "alpha")

    assert DB.read(Todo) == []

    session
    |> click(button("Log in as Alice"))
    |> assert_text(css("#result"), "logged_in_alice")
    |> reload()
    |> assert_page(WriteQueuePage)
    |> assert_text(css("#todos"), "alpha 0")

    assert [%Todo{title: "alpha"}] = await_server_todos(1)
  end

  # A proxy in front of the server can have a limit lower than the server's, and answers for it. The
  # writes behind the refused batch must still go out, so the second one is made while the first is
  # held.
  feature "refuses a batch answered with a 413 and sends the writes behind it", %{
    session: session
  } do
    session =
      session
      |> visit(WriteQueuePage)
      |> await_local_fill()
      |> record_too_large_warnings()
      |> refuse_next_batch_as_too_large()
      |> hold_write_requests()
      |> click(button("Create alpha"))
      |> assert_text(css("#todos"), "alpha 0")
      |> click(button("Create gamma"))
      |> assert_text(css("#todos"), "gamma 0")
      |> await_pending_writes(2)
      |> release_writes()

    assert [%{"rejectionReason" => ":batch_too_large", "rejectionWriteIndex" => nil, "seq" => 1}] =
             await_rejected_writes(session)

    session
    |> await_pending_writes(0)
    |> assert_text(css("#todos"), "gamma 0")

    refute_text(session, css("#todos"), "alpha")

    assert [%Todo{title: "gamma"}] = await_server_todos(1)

    # The bytes to let through are the app's max_write_batch_size under :sync plus the 64,000 the
    # request adds around the writes.
    assert [warning] = script_result(session, "return globalThis.__tooLargeWarnings;")

    assert warning =~
             ~r"^Hologram: batch 1 was refused as too big: its request was \d+ bytes\. Let request bodies of at least 2064000 bytes through to /hologram/write, or lower max_write_batch_size under :sync\.$"
  end

  # The action's only write is over the limit, so nothing of it is kept: no row, and no batch to send.
  feature "refuses a write over the batch limit in the action and sends the next one", %{
    session: session
  } do
    session
    |> visit(WriteQueuePage)
    |> await_local_fill()
    |> click(button("Create oversized"))
    |> assert_text(css("#result"), ~r/^this action's writes are too big to send: \d+ bytes/)
    |> refute_has(css("#todos li"))
    |> await_pending_writes(0)
    |> click(button("Create alpha"))
    |> assert_text(css("#todos"), "alpha 0")

    assert [%Todo{title: "alpha"}] = await_server_todos(1)
  end

  # A refusal that lands on a page that did not make the write. Uniqueness is a question about rows
  # the client does not hold, so the create passes in the browser, is stored, and is refused only
  # when the NEXT page load sends it - and that page has to roll back a row it restored from the
  # store rather than one an action of its own put there.
  #
  # Signed in throughout, and not incidentally: the server keeps a refused batch only when it has
  # an actor to keep it FOR (`keep_refused/5` writes the record inside `if actor_id`), so the
  # record assertion at the end is only true under a user. `writes_test.exs`'s "keeps nothing of
  # a batch refused before anyone is logged in" is the feature that pins the other half.
  feature "rolls back a write refused after a reload", %{session: session} do
    %{slug: "taken", title: "taken"}
    |> Todo.new()
    |> DB.create!()

    session =
      session
      |> visit(WriteQueuePage)
      |> click(button("Log in as Alice"))
      |> assert_text(css("#result"), "logged_in_alice")
      |> reload()
      |> assert_page(WriteQueuePage)
      |> assert_text(css("#todos"), "taken 0")
      |> hold_write_requests()
      |> click(button("Create a duplicate slug"))
      |> assert_text(css("#todos"), "dup 0")
      |> await_pending_writes(1)
      |> await_durable_writes()
      |> reload()
      |> assert_page(WriteQueuePage)

    assert [%{"rejectionWriteIndex" => 0, "seq" => 1}] = await_rejected_writes(session)

    refute_text(session, css("#todos"), "dup")

    assert [%Todo{title: "taken"}] = DB.read(Todo)

    assert [%{seq: 1, status: "rejected"}] = write_batch_rows(replica_id(session))
  end

  # A batch the server applied, resent under a new identity because the answer never came and the
  # old identity is refused. A visitor's identity is bound to the session, so it goes with the
  # session's cookie.
  feature "counts a visitor's vote once when the session is gone by its resend", %{
    session: session
  } do
    create_alpha()

    session =
      session
      |> visit(WriteQueuePage)
      |> await_local_fill()
      |> assert_text(css("#todos"), "alpha 0")
      |> hold_write_answers()
      |> click(button("Vote"))
      |> assert_text(css("#todos"), "alpha 1")

    await_server_votes(1)

    first_replica_id = replica_id(session)

    session
    |> await_pending_writes(1)
    |> await_durable_writes()
    |> delete_session_cookie()
    |> reload()
    |> await_resent(first_replica_id)
    |> assert_voted_once(first_replica_id)
  end

  # The same for a signed-in user, whose identity stops being accepted when the server's secret key
  # changes. The spoiled token stands in for that: the server refuses both the same way.
  feature "counts a user's vote once when the identity is refused by its resend", %{
    session: session
  } do
    create_alpha()

    session =
      session
      |> visit(WriteQueuePage)
      |> click(button("Log in as Alice"))
      |> assert_text(css("#result"), "logged_in_alice")
      |> reload()
      |> assert_page(WriteQueuePage)
      |> await_local_fill()
      |> assert_text(css("#todos"), "alpha 0")
      |> hold_write_answers()
      |> click(button("Vote"))
      |> assert_text(css("#todos"), "alpha 1")

    await_server_votes(1)

    first_replica_id = replica_id(session)

    session
    |> await_pending_writes(1)
    |> await_durable_writes()
    |> corrupt_stored_replica_token()
    |> reload()
    |> await_resent(first_replica_id)
    |> assert_voted_once(first_replica_id)
  end

  # The page of the reload is rendered with the vote in it, and nothing but that page says so: no
  # frame ever reached the browser, so its store holds the batch and no row.
  feature "counts a vote once when the page of a reload includes it", %{session: session} do
    create_alpha()

    session =
      session
      |> hold_traffic_on_load(:answers)
      |> visit(WriteQueuePage)
      |> assert_text(css("#todos"), "alpha 0")
      |> click(button("Vote"))
      |> assert_text(css("#todos"), "alpha 1")

    await_server_votes(1)

    session
    |> reload_with_vote_only_queued()
    |> assert_text(css("#todos"), "alpha 1")
    |> release_writes()
    |> await_pending_writes(0)
    |> await_next_render()
    |> assert_text(css("#todos"), "alpha 1")

    assert [%Todo{votes: 1}] = DB.read(Todo)
  end

  # The other side of the one above: the server never got the vote, so the page is rendered without
  # it, and it has to stay on top of the page's value.
  feature "shows a vote the page of a reload doesn't include", %{session: session} do
    create_alpha()

    session
    |> hold_traffic_on_load(:requests)
    |> visit(WriteQueuePage)
    |> assert_text(css("#todos"), "alpha 0")
    |> click(button("Vote"))
    |> assert_text(css("#todos"), "alpha 1")
    |> reload_with_vote_only_queued()
    |> assert_text(css("#todos"), "alpha 1")

    assert [%Todo{votes: 0}] = DB.read(Todo)

    session
    |> release_writes()
    |> await_pending_writes(0)
    |> await_next_render()
    |> assert_text(css("#todos"), "alpha 1")

    assert [%Todo{votes: 1}] = DB.read(Todo)
  end

  # The answer to the resend must not put the write into rows that hold it already, when nothing
  # ever told the page that the batch landed. The first page's stream is cut before the vote, so no
  # frame of the first identity marks the stored batch. The second page gets the voted row from its
  # render or its stream while the answer is held, and then shows the vote twice, which is accepted
  # until the answer comes - and proves the row was there first.
  feature "counts a vote once when its row arrives before the answer to its resend", %{
    session: session
  } do
    create_alpha()

    session =
      session
      |> visit(WriteQueuePage)
      |> await_local_fill()
      |> assert_text(css("#todos"), "alpha 0")
      |> await_durable_writes()
      |> hold_sync_frames()

    session
    |> current_instance_id()
    |> simulate_sse_disconnect()

    session
    |> hold_write_answers()
    |> click(button("Vote"))
    |> assert_text(css("#todos"), "alpha 1")

    await_server_votes(1)

    first_replica_id = replica_id(session)

    session
    |> await_pending_writes(1)
    |> await_durable_writes()
    |> hold_resent_answers_on_load(first_replica_id)
    |> delete_session_cookie()
    |> reload()
    |> await_script("return globalThis.__hologramWriteGate?.holding === true;")
    |> assert_text(css("#todos"), "alpha 2")
    |> release_writes()
    |> await_resent(first_replica_id)
    |> assert_voted_once(first_replica_id)
  end

  # A create resent like the visitor's vote. Applied again, it would be refused, its row being there.
  feature "keeps a visitor's create when the session is gone by its resend", %{session: session} do
    session =
      session
      |> visit(WriteQueuePage)
      |> await_local_fill()
      |> hold_write_answers()
      |> click(button("Create alpha"))
      |> assert_text(css("#todos"), "alpha 0")

    assert [%Todo{title: "alpha"}] = await_server_todos(1)

    first_replica_id = replica_id(session)

    session
    |> await_pending_writes(1)
    |> await_durable_writes()
    |> delete_session_cookie()
    |> reload()
    |> await_resent(first_replica_id)
    |> assert_created_once(first_replica_id)
  end

  # The whole point of the queue, in one round trip: the write outlives the page that made it, is
  # on screen again before anything is sent, and reaches the server under the identity the browser
  # KEPT - which is what lets the server's record of it stay in one place.
  feature "sends a write the previous page load could not", %{session: session} do
    session =
      session
      |> visit(WriteQueuePage)
      |> hold_write_requests()
      |> click(button("Create alpha"))
      |> assert_text(css("#todos"), "alpha 0")
      |> await_pending_writes(1)
      |> await_durable_writes()

    held = replica_id(session)

    session
    |> reload()
    |> assert_page(WriteQueuePage)
    |> assert_text(css("#todos"), "alpha 0")

    assert [%Todo{title: "alpha", votes: 0}] = await_server_todos(1)

    session
    |> await_pending_writes(0)
    |> assert_script_result("return globalThis.Hologram.writes.pendingCount();", 0)

    assert [%{seq: 1, status: "confirmed"}] = write_batch_rows(held)
  end

  # The second batch names the row the first one created, so the order is load-bearing: were the
  # rename sent first it would be refused for naming a row the server does not hold, and the
  # server would end up with `alpha`. The record's two confirmed numbers are what pin it.
  feature "sends the writes in the order they were made", %{session: session} do
    session =
      session
      |> visit(WriteQueuePage)
      |> hold_write_requests()
      |> click(button("Create alpha"))
      |> assert_text(css("#todos"), "alpha 0")
      |> click(button("Rename alpha"))
      |> assert_text(css("#todos"), "beta 0")
      |> await_pending_writes(2)
      |> await_durable_writes()
      |> reload()
      |> assert_page(WriteQueuePage)

    assert [%Todo{title: "beta"}] = await_server_title("beta")

    assert [
             %{seq: 1, status: "confirmed"},
             %{seq: 2, status: "confirmed"}
           ] = write_batch_rows(replica_id(session))
  end
end
