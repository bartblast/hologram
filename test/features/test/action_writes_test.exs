defmodule HologramFeatureTests.ActionWritesTest do
  # async: false - each test truncates the shared table.
  use HologramFeatureTests.TestCase, async: false

  import Hologram.DB.EntityOperations, only: [update: 3, update: 4]

  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias HologramFeatureTests.ActionWritesPage
  alias HologramFeatureTests.Entities.Placard
  alias HologramFeatureTests.Entities.Todo

  # Todo and Placard reference nothing, so they truncate alone - no other table's foreign keys reach
  # them.
  setup do
    truncate_entity_tables([Placard, Todo])
  end

  defp await_server_placards(expected_count) do
    Enum.reduce_while(1..100, [], fn _attempt, _acc ->
      placards = DB.read(Placard)

      if length(placards) == expected_count do
        {:halt, placards}
      else
        Process.sleep(50)
        {:cont, placards}
      end
    end)
  end

  # The todo is on the server before its later writes are, so its title says whether they landed.
  defp await_server_todo_title(expected_title) do
    Enum.reduce_while(1..100, [], fn _attempt, _acc ->
      todos = DB.read(Todo)

      if Enum.map(todos, & &1.title) == [expected_title] do
        {:halt, todos}
      else
        Process.sleep(50)
        {:cont, todos}
      end
    end)
  end

  defp page_replica_id(session) do
    script_result(session, "return globalThis.Hologram.replicaId;")
  end

  defp rejected_writes(replica_id, seq) do
    {:ok, %Postgrex.Result{rows: [[writes]]}} =
      Connection.query(
        ~s|SELECT "rejected_writes" FROM "hologram_system"."write_batch" WHERE "replica_id" = $1 AND "seq" = $2|,
        [Codec.encode(replica_id, :uuid), seq]
      )

    writes
  end

  defp await_stored_title_rewritten(session) do
    rewritten? =
      Enum.reduce_while(1..100, false, fn _attempt, _acc ->
        if script_result(session, "return globalThis.__storedTitleRewritten === true;") do
          {:halt, true}
        else
          Process.sleep(50)
          {:cont, false}
        end
      end)

    assert rewritten?

    session
  end

  # Puts a NUL into the title of the write in this browser's stored queue, the shape of a batch
  # queued before the browser's validator refused such a value. Waits for both batches to be filed,
  # since the reload that follows would lose one that wasn't.
  defp put_nul_in_stored_title(session) do
    execute_script(session, """
    globalThis.__storedTitleRewritten = false;

    const dataModelDigest = globalThis.Hologram.sync.dataModelDigest;

    indexedDB.databases().then((databases) => {
      const name = databases
        .map((database) => database.name)
        .find((name) => name.startsWith("hologram.") && name.endsWith(dataModelDigest));

      const attempt = () => {
        const opening = indexedDB.open(name);

        opening.onsuccess = () => {
          const db = opening.result;
          const transaction = db.transaction("queue", "readwrite");
          const queue = transaction.objectStore("queue");
          let rewritten = false;

          queue.getAll().onsuccess = (event) => {
            const records = event.target.result;

            if (records.length !== 2) {
              return;
            }

            for (const record of records) {
              const write = record.writes.find(
                (each) => each.new_data?.title === "corrupt-me",
              );

              if (write) {
                write.new_data.title = "corrupt\\u0000me";
                queue.put(record);
                rewritten = true;
              }
            }
          };

          transaction.oncomplete = () => {
            db.close();

            if (rewritten) {
              globalThis.__storedTitleRewritten = true;
            } else {
              setTimeout(attempt, 50);
            }
          };
        };
      };

      attempt();
    });
    """)

    await_stored_title_rewritten(session)
  end

  defp reload_page(session) do
    session
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(ActionWritesPage)
  end

  # A command changes the session and not the page already mounted, so the page is reloaded.
  defp sign_in(session) do
    session
    |> visit(ActionWritesPage)
    |> click(button("Log in"))
    |> assert_text(css("#result"), "logged_in")
    |> reload_page()
  end

  feature "writes a row into the list before it is sent, and the server receives it", %{
    session: session
  } do
    session =
      session
      |> visit(ActionWritesPage)
      |> mark_this_page_load()

    session
    |> click(button("Add one todo"))
    |> assert_text(css("#result"), "created_alpha")
    |> assert_text(css("#todos"), "alpha 0")
    |> assert_same_page_load()

    assert [%Todo{title: "alpha", done: false, votes: 0}] = await_server_todos(1)
  end

  feature "refuses a value the database can't store, and the next write lands", %{
    session: session
  } do
    session = visit(session, ActionWritesPage)

    session
    |> click(button("Add a todo holding a NUL"))
    |> assert_text(css("#result"), "refused_nul")

    await_pending_writes(session, 0)

    session
    |> click(button("Add one todo"))
    |> assert_text(css("#result"), "created_alpha")

    assert [%Todo{title: "alpha"}] = await_server_todos(1)

    # The refused write took no number, so it was never queued.
    assert [%{seq: 1}] = write_batch_rows(page_replica_id(session))
  end

  # The bug this guards: the server answered such a batch with a 500, the browser kept it at the
  # head of its queue, and nothing from that device ever reached the server again.
  feature "a stored write the database can't store is refused, and the write behind it lands", %{
    session: session
  } do
    truncate_every_entity_table()

    session = sign_in(session)

    session
    |> hold_write_requests()
    |> click(button("Add a todo the test corrupts"))
    |> assert_text(css("#result"), "created_to_corrupt")
    |> click(button("Add one todo"))
    |> assert_text(css("#result"), "created_alpha")
    |> await_pending_writes(2)
    |> put_nul_in_stored_title()
    |> reload_page()

    assert [%{"rejectionWriteIndex" => 0, "seq" => seq}] = await_rejected_writes(session)

    refute_text(session, css("#todos"), "corrupt")

    assert [%Todo{title: "alpha"}] = await_server_todos(1)

    replica_id = script_result(session, "return globalThis.Hologram.durability.replicaId();")

    assert [%{"new_data" => %{"title" => "corrupt\uFFFDme"}}] = rejected_writes(replica_id, seq)
  end

  feature "ships the writes of one action as a single batch", %{session: session} do
    session = visit(session, ActionWritesPage)

    session
    |> click(button("Add two todos"))
    |> assert_text(css("#result"), "created_two")

    assert [%Todo{title: "alpha"}, %Todo{title: "beta"}] = await_server_todos(2)

    assert [%{seq: 1}] = write_batch_rows(page_replica_id(session))
  end

  feature "reads its own write inside the action that made it", %{session: session} do
    session
    |> visit(ActionWritesPage)
    |> click(button("Read own write"))
    |> assert_text(css("#result"), "read_alpha")

    assert [%Todo{title: "alpha"}] = await_server_todos(1)
  end

  feature "refuses a value the declarations reject without sending anything", %{session: session} do
    session = visit(session, ActionWritesPage)

    session
    |> click(button("Refuse an empty title"))
    |> assert_text(css("#result"), "refused_min_length_1")

    assert DB.read(Todo) == []
    assert write_batch_rows(page_replica_id(session)) == []
  end

  feature "refuses empty text in a required attribute that declares no length rule", %{
    session: session
  } do
    session = visit(session, ActionWritesPage)

    session
    |> click(button("Refuse an empty heading"))
    |> assert_text(css("#result"), "refused_heading_1_1")

    assert DB.read(Placard) == []
    assert write_batch_rows(page_replica_id(session)) == []
  end

  feature "refuses empty text in an optional attribute that declares no length rule", %{
    session: session
  } do
    session = visit(session, ActionWritesPage)

    session
    |> click(button("Refuse an empty subtitle"))
    |> assert_text(css("#result"), "refused_subtitle_1_1")

    assert DB.read(Placard) == []
    assert write_batch_rows(page_replica_id(session)) == []
  end

  feature "saves empty text in an attribute declaring min_length 0", %{session: session} do
    session
    |> visit(ActionWritesPage)
    |> click(button("Save an empty footnote"))
    |> assert_text(css("#result"), "saved_footnote_of_size_0")

    assert [%Placard{footnote: "", heading: "a", subtitle: nil}] = await_server_placards(1)
  end

  feature "puts a value and moves a counter", %{session: session} do
    session = visit(session, ActionWritesPage)

    session
    |> click(button("Add one todo"))
    |> assert_text(css("#todos"), "alpha 0")
    |> click(button("Vote"))
    |> assert_text(css("#result"), "voted_1")
    |> click(button("Rename the todo"))
    |> assert_text(css("#result"), "renamed_beta")
    |> assert_text(css("#todos"), "beta 1")

    assert [%Todo{title: "beta", votes: 1}] = await_server_todo_title("beta")
  end

  feature "deletes a row", %{session: session} do
    session = visit(session, ActionWritesPage)

    session
    |> click(button("Add one todo"))
    |> assert_text(css("#todos"), "alpha 0")

    assert [%Todo{title: "alpha"}] = await_server_todos(1)

    session
    |> click(button("Delete the todo"))
    |> assert_text(css("#result"), "deleted")
    |> refute_has(css("#todos li"))

    assert await_server_todos(0) == []
  end

  feature "answers an update with the row as the client now holds it", %{session: session} do
    session = visit(session, ActionWritesPage)

    session
    |> click(button("Add one todo"))
    |> assert_text(css("#todos"), "alpha 0")
    |> click(button("Update and show the answer"))
    |> assert_text(css("#result"), "answered_gamma_2")

    assert %Todo{title: "gamma", votes: 2} = await_server_votes(2)
  end

  feature "answers an update of a row the client doesn't hold with entity_not_found", %{
    session: session
  } do
    session
    |> visit(ActionWritesPage)
    |> click(button("Update an unheld todo"))
    |> assert_text(css("#result"), "updated_unheld_{:error, :entity_not_found}")
  end

  feature "answers a delete of a row the client doesn't hold with entity_not_found", %{
    session: session
  } do
    session
    |> visit(ActionWritesPage)
    |> click(button("Delete an unheld todo"))
    |> assert_text(css("#result"), "deleted_unheld_{:error, :entity_not_found}")
  end

  feature "discards the writes of an action that raises", %{session: session} do
    session = visit(session, ActionWritesPage)

    assert_js_error(session, "boom", fn ->
      click(session, button("Raise after adding"))
    end)

    refute_has(session, css("#todos li"))

    assert DB.read(Todo) == []
    assert write_batch_rows(page_replica_id(session)) == []
  end

  # A batch cut back to nothing is never sent, so the rolled-back action alone leaves nothing to
  # wait on. The committed one after it is what the test waits for: its batch landing shows the
  # first one never shipped.
  feature "rolls back a transaction whose function returns an error", %{session: session} do
    session = visit(session, ActionWritesPage)

    session
    |> click(button("Roll back by its result"))
    |> assert_text(css("#result"), "rolled_back_{:error, :kept_out}")
    |> click(button("Commit a transaction"))
    |> assert_text(css("#result"), "committed_kept")
    |> assert_text(css("#todos"), "kept 0")

    assert [%Todo{title: "kept"}] = await_server_todos(1)

    refute_text(session, css("#todos"), "dropped")

    assert [%{seq: 1}] = write_batch_rows(page_replica_id(session))
  end

  feature "rolls a refused batch back and keeps what the server said", %{session: session} do
    %{slug: "taken", title: "seeded"}
    |> Todo.new()
    |> DB.create!()

    session =
      session
      |> visit(ActionWritesPage)
      |> assert_text(css("#todos"), "seeded 0")

    session
    |> click(button("Add a todo with a taken slug"))
    |> assert_text(css("#result"), "created_dup")

    assert [%{"rejectionWriteIndex" => 0, "seq" => 1}] = await_rejected_writes(session)

    refute_text(session, css("#todos"), "dup")

    assert [%Todo{title: "seeded"}] = DB.read(Todo)
  end

  # A write made elsewhere reaches the row while this browser holds an unsent write of its own.
  # The two name different columns, so both stand - the frame writes the base underneath and the
  # pending write folds over it, neither taking the other's column.
  #
  # Both writes here set a VALUE, which is what makes this the stable case: applying a value twice
  # leaves what applying it once leaves, so nothing about the outcome depends on whether the
  # answer or the frame arrives first. A moved counter is the case where that stops being true,
  # and it is the next test.
  feature "keeps a pending write on top of a row the server changed meanwhile", %{
    session: session
  } do
    session =
      session
      |> visit(ActionWritesPage)
      |> click(button("Add one todo"))
      |> assert_text(css("#todos"), "alpha 0")

    [%Todo{id: todo_id}] = await_server_todos(1)

    session
    |> hold_write_requests()
    |> click(button("Rename the todo"))
    |> assert_text(css("#result"), "renamed_beta")
    |> assert_text(css("#todos"), "beta 0")

    :ok = update(Todo, todo_id, %{votes: 5})

    session
    |> assert_text(css("#todos"), "beta 5")
    |> release_writes()
    |> await_pending_writes(0)
    |> assert_text(css("#todos"), "beta 5")

    assert [%Todo{title: "beta", votes: 5}] = await_server_todos(1)
  end

  # One write reaches this browser twice: as the answer to the request that made it, and as a
  # frame on the stream. Nothing orders the two, and when the frame wins the base already holds
  # the move - so folding the pending move on top again shows one more than the server has, and
  # promoting it afterwards writes that number down for good, with no later frame to correct it.
  #
  # Holding the ANSWER is what puts the frame first on purpose. The foreign rename that follows is
  # the clock: it is written only once the server holds the vote, and frames arrive in order, so
  # the renamed title showing means the vote's own frame has already been applied underneath.
  feature "counts a moved counter once when its frame lands before its answer", %{
    session: session
  } do
    session =
      session
      |> visit(ActionWritesPage)
      |> click(button("Add one todo"))
      |> assert_text(css("#todos"), "alpha 0")

    [%Todo{id: todo_id}] = await_server_todos(1)

    session
    |> hold_write_answers()
    |> click(button("Vote"))
    |> assert_text(css("#result"), "voted_1")
    |> assert_text(css("#todos"), "alpha 1")

    await_server_votes(1)

    :ok = update(Todo, todo_id, %{title: "beta"})

    session
    |> assert_text(css("#todos"), "beta 1")
    |> release_writes()
    |> await_pending_writes(0)
    |> assert_text(css("#todos"), "beta 1")

    assert [%Todo{title: "beta", votes: 1}] = await_server_todos(1)
  end

  # A newer edit from elsewhere reaches the SAME column this browser holds an unsent write to. The
  # server will rule for the newer edit, and the browser can tell that from the row it already
  # has: the arriving value carries a revision above the pending write's stamp, which is the very
  # comparison the server's merge makes. So the winner shows as soon as its frame lands, rather
  # than after the round trip, and the pending value is never put back on top of it.
  #
  # A column that loses is not a refusal - the batch is confirmed and the lost value is named on
  # the answer - so nothing reaches the rejected queue.
  feature "shows a newer edit from elsewhere through a pending one", %{session: session} do
    session =
      session
      |> visit(ActionWritesPage)
      |> click(button("Add one todo"))
      |> assert_text(css("#todos"), "alpha 0")

    [%Todo{id: todo_id}] = await_server_todos(1)

    session
    |> hold_write_requests()
    |> click(button("Rename the todo"))
    |> assert_text(css("#result"), "renamed_beta")
    |> assert_text(css("#todos"), "beta 0")

    :ok = update(Todo, todo_id, %{title: "gamma"})

    session
    |> assert_text(css("#todos"), "gamma 0")
    |> release_writes()
    |> await_pending_writes(0)
    |> assert_text(css("#todos"), "gamma 0")

    assert script_result(session, "return globalThis.Hologram.writes.rejected();") == []

    assert [%Todo{title: "gamma"}] = await_server_todos(1)
  end

  # A delete is judged like any other write: it takes the row only when nothing has moved past the
  # stamp it was made at. A newer edit from elsewhere is such a move, so the server keeps the row -
  # and the browser, already holding the arriving revision, can tell that before the answer comes
  # back. The row the user deleted reappears, which is the server's ruling shown early rather than
  # a write being undone.
  #
  # The failure this pins is the worst of the three, because it outlives the round trip: a delete
  # that loses but is promoted anyway takes the row out of the base, and a later patch for a row
  # the client no longer holds is passed over - so nothing ever puts it back.
  feature "keeps a row whose delete lost to a newer edit", %{session: session} do
    session =
      session
      |> visit(ActionWritesPage)
      |> click(button("Add one todo"))
      |> assert_text(css("#todos"), "alpha 0")

    [%Todo{id: todo_id}] = await_server_todos(1)

    session
    |> hold_write_requests()
    |> click(button("Delete the todo"))
    |> assert_text(css("#result"), "deleted")
    |> refute_has(css("#todos li"))

    :ok = update(Todo, todo_id, %{title: "gamma"})

    session
    |> assert_text(css("#todos"), "gamma 0")
    |> release_writes()
    |> await_pending_writes(0)
    |> assert_text(css("#todos"), "gamma 0")

    assert [%Todo{title: "gamma"}] = await_server_todos(1)
  end

  # Two writers move the same counter, and neither move is a claim about the value, so both count -
  # which is the whole of what makes a move different from a value. The move from elsewhere here is
  # NEWER than this browser's, and the pending one still shows on top of it: five from elsewhere
  # plus one of our own reads as six, before ours has been sent at all.
  #
  # Why the row's own revisions cannot answer whether our move is already in the base: when the
  # server applies a move whose stamp is below the revision the row holds, it advances that
  # revision by one rather than to the stamp - so a moved counter's revision is never the mover's
  # own stamp, and the question cannot be asked of it. What answers it is the number of the last
  # batch of THIS browser that the frame includes.
  feature "keeps its own move on top of a newer move from elsewhere", %{session: session} do
    session =
      session
      |> visit(ActionWritesPage)
      |> click(button("Add one todo"))
      |> assert_text(css("#todos"), "alpha 0")

    [%Todo{id: todo_id}] = await_server_todos(1)

    session
    |> hold_write_requests()
    |> click(button("Vote"))
    |> assert_text(css("#result"), "voted_1")
    |> assert_text(css("#todos"), "alpha 1")

    :ok = update(Todo, todo_id, %{}, deltas: %{votes: 5})

    session
    |> assert_text(css("#todos"), "alpha 6")
    |> release_writes()
    |> await_pending_writes(0)
    |> assert_text(css("#todos"), "alpha 6")

    assert [%Todo{votes: 6}] = await_server_todos(1)
  end

  # The browser holds 0 votes while the server holds 6, so the move looks like it crosses the
  # floor from here and doesn't from there. The server's answer carries no moved value, so the
  # browser keeps its estimate until the move's frame arrives.
  feature "sends a move the value it holds would refuse, and the server lands it", %{
    session: session
  } do
    session =
      session
      |> visit(ActionWritesPage)
      |> click(button("Add one todo"))
      |> assert_text(css("#todos"), "alpha 0")
      |> await_pending_writes(0)

    [%Todo{id: todo_id}] = await_server_todos(1)

    hold_sync_frames(session)

    session
    |> current_instance_id()
    |> simulate_sse_disconnect()

    :ok = update(Todo, todo_id, %{votes: 6})

    session
    |> click(button("Retract a vote"))
    |> assert_text(css("#result"), "retracted_1")
    |> assert_text(css("#todos"), "alpha -1")

    await_server_votes(5)

    await_pending_writes(session, 0)

    # The answer's render waits for an animation frame, so the value read next is the promoted one.
    assert script_result(session, """
           return new Promise((resolve) =>
             requestAnimationFrame(() => requestAnimationFrame(() => resolve(true)))
           );
           """)

    session
    |> assert_text(css("#todos"), "alpha -1")
    |> release_sync_frames()
    |> assert_text(css("#todos"), "alpha 5")

    assert script_result(session, "return globalThis.Hologram.writes.rejected();") == []

    assert [%Todo{votes: 5}] = await_server_todos(1)
  end

  feature "rolls back a move the server refuses", %{session: session} do
    session =
      session
      |> visit(ActionWritesPage)
      |> click(button("Add one todo"))
      |> assert_text(css("#todos"), "alpha 0")
      |> await_pending_writes(0)

    session
    |> hold_write_requests()
    |> click(button("Retract a vote"))
    |> assert_text(css("#result"), "retracted_1")
    |> assert_text(css("#todos"), "alpha -1")
    |> release_writes()

    assert [%{"rejectionWriteIndex" => 0, "seq" => 2}] = await_rejected_writes(session)

    assert_text(session, css("#todos"), "alpha 0")

    assert [%Todo{votes: 0}] = DB.read(Todo)
  end
end
