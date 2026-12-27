defmodule HologramFeatureTests.WritesTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  import Hologram.Test, only: [as_user: 2]

  alias Hologram.Auth
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Oplog
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Entity.Validator
  alias Hologram.Job
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Runtime.ReplicaIdentity
  alias Hologram.Runtime.Serializer
  alias HologramFeatureTests.Entities.Item
  alias HologramFeatureTests.Entities.Note
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.Jobs.FlakyRun
  alias HologramFeatureTests.Jobs.HoldRun
  alias HologramFeatureTests.Jobs.KillRun
  alias HologramFeatureTests.Jobs.RestockItem
  alias HologramFeatureTests.Jobs.SlowRun
  alias HologramFeatureTests.WritesPage

  # Other tables reference the user table, so every table truncates with it.
  setup do
    truncate_every_entity_table()
  end

  # Polls for the answer the posted batch left behind, and clears it so a second post in the same
  # test cannot read the first one's.
  defp await_response(session) do
    Enum.reduce_while(1..100, nil, fn _attempt, _acc ->
      case script_result(session, "return globalThis.__writeResponse;") do
        nil ->
          Process.sleep(50)
          {:cont, nil}

        response ->
          execute_script(session, "globalThis.__writeResponse = null;")
          {:halt, response}
      end
    end)
  end

  # The answer to a batch that landed whole, naming the digest of the sync tokens its numbers
  # were taken under.
  defp confirmed_answer do
    %{
      "status" => "confirmed",
      "overridden_values" => %{},
      "replacement_values" => %{},
      "sync_tokens_digest" => Oplog.sync_tokens_digest()
    }
  end

  defp create_item(stock) do
    %{name: "widget", stock: stock}
    |> Item.new()
    |> DB.create!()
  end

  # A create of a job, spelled as an ordinary create - which is what a job is on the wire.
  defp create_restock_write(item_id, amount) do
    %{
      "op" => "create",
      "entity_type" => inspect(RestockItem),
      "entity_id" => Entity.generate_id(),
      "new_data" => %{"amount" => amount, "item_id" => item_id},
      "stamp" => System.os_time(:microsecond)
    }
  end

  # The row reads running once the claim commits, a moment before run/1 registers its process.
  defp await_hold_run(label) do
    Enum.reduce_while(1..100, nil, fn _attempt, _acc ->
      case :global.whereis_name({HoldRun, label}) do
        :undefined ->
          Process.sleep(50)
          {:cont, nil}

        pid ->
          {:halt, pid}
      end
    end) || flunk("the held run #{label} never registered")
  end

  defp create_hold_run_write(label) do
    %{
      "op" => "create",
      "entity_type" => inspect(HoldRun),
      "entity_id" => Entity.generate_id(),
      "new_data" => %{"label" => label},
      "stamp" => System.os_time(:microsecond)
    }
  end

  defp create_kill_run_write(label) do
    %{
      "op" => "create",
      "entity_type" => inspect(KillRun),
      "entity_id" => Entity.generate_id(),
      "new_data" => %{"label" => label},
      "stamp" => System.os_time(:microsecond)
    }
  end

  defp create_flaky_run_write(label, succeeds_on) do
    %{
      "op" => "create",
      "entity_type" => inspect(FlakyRun),
      "entity_id" => Entity.generate_id(),
      "new_data" => %{"label" => label, "succeeds_on" => succeeds_on},
      "stamp" => System.os_time(:microsecond)
    }
  end

  defp create_slow_run_write(label) do
    %{
      "op" => "create",
      "entity_type" => inspect(SlowRun),
      "entity_id" => Entity.generate_id(),
      "new_data" => %{"label" => label},
      "stamp" => System.os_time(:microsecond)
    }
  end

  defp delete_user_write(id) do
    %{
      "op" => "delete",
      "entity_type" => inspect(User),
      "entity_id" => id,
      "base_revisions" => %{},
      "stamp" => System.os_time(:microsecond)
    }
  end

  # Ends the job's wait for its next attempt, so the test doesn't sit out the backoff. The write
  # announces itself, which wakes the worker.
  defp end_retry_wait(job_type) do
    [job] = DB.read(job_type)

    :ok =
      EntityOperations.update(job_type, job.id, %{
        scheduled_at: DateTime.add(DateTime.utc_now(), -1)
      })
  end

  defp create_note_write(author_id, body) do
    %{
      "op" => "create",
      "entity_type" => inspect(Note),
      "entity_id" => Entity.generate_id(),
      "new_data" => %{"body" => body, "author_id" => author_id},
      "stamp" => System.os_time(:microsecond)
    }
  end

  defp log_in(session) do
    session
    |> visit(WritesPage)
    |> click(button("Log in"))
    |> assert_text(css("#result"), "logged_in")
    |> await_stream_of_session_user()
  end

  # The command's reply comes before the stream records the login, and a batch the stream still
  # holds for the previous user is answered 409 ahead of any token check.
  defp await_stream_of_session_user(session, attempts_left \\ 100) do
    instance_id = script_result(session, "return globalThis.Hologram.instanceId;")
    user_id = session_user().id

    case SubscriptionRegistry.identity_of(instance_id) do
      {_session_id, ^user_id} ->
        session

      _other when attempts_left > 0 ->
        Process.sleep(50)
        await_stream_of_session_user(session, attempts_left - 1)

      other ->
        raise "The stream never recorded the login, it holds #{inspect(other)}"
    end
  end

  # What the page sends as its replica_id, and so what the record is keyed by.
  defp page_replica_id(session) do
    script_result(session, "return globalThis.Hologram.replicaId;")
  end

  # The signed statement the page was given beside its replica id.
  defp page_replica_token(session) do
    script_result(session, "return globalThis.Hologram.replicaToken;")
  end

  # A move carries no new_data and no base_revisions: an increment is never merged, so there is no
  # revision for it to be based on, and a wall-clock stamp is enough.
  defp move_stock_write(id, amount) do
    %{
      "op" => "update",
      "entity_type" => inspect(Item),
      "entity_id" => id,
      "attribute_ops" => %{"stock" => %{"increment" => amount}},
      "stamp" => System.os_time(:microsecond)
    }
  end

  defp pin_note_write(id) do
    %{
      "op" => "update",
      "entity_type" => inspect(Note),
      "entity_id" => id,
      "new_data" => %{"pinned" => true},
      "base_revisions" => %{},
      "stamp" => System.os_time(:microsecond)
    }
  end

  # Creates the job on the server as the session's user. A batch posted by hand would take a number
  # the page's own queue is about to use, and these tests send writes through that queue.
  defp create_own_job(job_type, values) do
    as_user(session_user(), fn -> Job.create!(job_type, values) end)
  end

  # The batch is built and sent IN THE BROWSER, from the identity and the data model digest the
  # runtime already holds - so what this exercises is the endpoint a client will really reach,
  # headers included, rather than a request assembled in the test process.
  #
  # A number posted again from the same document is the same batch sent again, so it keeps its id.
  defp post_batch(session, seq, writes, identity \\ nil) do
    {replica_id_js, replica_token_js} =
      case identity do
        nil ->
          {"globalThis.Hologram.replicaId", "globalThis.Hologram.replicaToken"}

        %{replica_id: replica_id, replica_token: replica_token} ->
          {Jason.encode!(replica_id), Jason.encode!(replica_token)}
      end

    script = """
    globalThis.__batchIds ??= {};
    globalThis.__batchIds[#{seq}] ??= #{Jason.encode!(Entity.generate_id())};

    const payload = {
      actor_key: #{Jason.encode!(session_actor_key())},
      batch_id: globalThis.__batchIds[#{seq}],
      instance_id: globalThis.Hologram.instanceId,
      instance_token: globalThis.Hologram.instanceToken,
      replica_id: #{replica_id_js},
      replica_token: #{replica_token_js},
      seq: #{seq},
      data_model_digest: globalThis.Hologram.sync.dataModelDigest,
      writes: #{Jason.encode!(writes)}
    };

    fetch("/hologram/write", {
      method: "POST",
      headers: {"X-Csrf-Token": globalThis.Hologram.csrfToken},
      body: new TextEncoder().encode(JSON.stringify(payload))
    })
      .then((response) => response.ok ? response.json() : {status: response.status})
      .then((json) => { globalThis.__writeResponse = json; });
    """

    execute_script(session, script)
  end

  # What the server kept of this browser's batches, scoped to the browser that sent them - the
  # record is a shared table, and each of these features asks only about its own page's batches.
  defp record_rows(replica_id) do
    statement = """
    SELECT "actor_id", "status", "rejection_write_index", "rejection_reason", "rejected_writes"
    FROM "hologram_system"."write_batch"
    WHERE "replica_id" = $1 ORDER BY "seq"
    """

    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(statement, [Codec.encode(replica_id, :uuid)])

    Enum.map(rows, fn [actor_id, status, write_index, reason, writes] ->
      %{
        actor_id: Codec.decode(actor_id, :id),
        rejected_writes: writes,
        rejection_reason: reason,
        rejection_write_index: write_index,
        status: status
      }
    end)
  end

  # Whose batch this is, as the page of the session's user names it. A hand-built batch has to say
  # so too, since the server refuses one made for anyone else.
  defp session_actor_key do
    case session_user() do
      nil -> nil
      user -> Auth.actor_key(user.id)
    end
  end

  defp session_user do
    User
    |> DB.read()
    |> Enum.find(&(&1.email == "session@example.com"))
  end

  # The user's row as stored. DB.read reads a sequence number as nil until it's final, so two reads
  # of an unchanged row can differ.
  defp stored_user(id) do
    EntityOperations.get(User, id)
  end

  feature "applies a batch posted from the page and shows its row through the stream, not a reload",
          %{session: session} do
    session = log_in(session)

    mark_this_page_load(session)

    post_batch(session, 1, [create_note_write(session_user().id, "posted")])

    assert await_response(session) == confirmed_answer()

    session
    |> assert_text(css("#notes"), "posted")
    |> assert_same_page_load()

    assert [%Note{body: "posted"}] = DB.read(Note)
  end

  feature "refuses a batch the acting user's policies deny", %{session: session} do
    session = log_in(session)

    other_author =
      %{email: "other@example.com"}
      |> User.new()
      |> DB.create!()

    post_batch(session, 1, [create_note_write(other_author.id, "denied")])

    response = await_response(session)

    assert response["status"] == "rejected"
    assert response["rejection_write_index"] == 0
    assert response["rejection_reason"] =~ "not allowed to create"

    assert DB.read(Note) == []
  end

  feature "refuses a batch that deletes the session's user", %{session: session} do
    session = log_in(session)
    user = stored_user(session_user().id)

    post_batch(session, 1, [delete_user_write(user.id)])

    response = await_response(session)

    assert response["status"] == "rejected"
    assert response["rejection_write_index"] == 0
    assert response["rejection_reason"] =~ Validator.user_delete_message(User)

    assert stored_user(user.id) == user
  end

  feature "applies a batch that arrives twice once", %{session: session} do
    session = log_in(session)

    writes = [create_note_write(session_user().id, "once")]

    post_batch(session, 1, writes)
    first_response = await_response(session)

    post_batch(session, 1, writes)
    second_response = await_response(session)

    assert first_response == confirmed_answer()
    assert second_response == first_response

    assert [%Note{body: "once"}] = DB.read(Note)
  end

  feature "refuses a batch built against a model the history can't place", %{session: session} do
    session = log_in(session)

    script = """
    globalThis.Hologram.sync.dataModelDigest = "0123456789abcdef0123456789abcdef";
    """

    execute_script(session, script)

    post_batch(session, 1, [create_note_write(session_user().id, "stale")])

    response = await_response(session)

    assert response["status"] == "rejected"
    assert response["rejection_write_index"] == nil
    assert response["rejection_reason"] == Serializer.serialize!(:unknown_data_model)

    assert DB.read(Note) == []
    assert Model.digest() != "0123456789abcdef0123456789abcdef"
  end

  feature "keeps a batch the acting user's policies deny, with its writes and the reason", %{
    session: session
  } do
    session = log_in(session)
    replica_id = page_replica_id(session)

    other_author =
      %{email: "other@example.com"}
      |> User.new()
      |> DB.create!()

    writes = [create_note_write(other_author.id, "kept")]

    post_batch(session, 1, writes)

    response = await_response(session)

    assert response["status"] == "rejected"

    assert [row] = record_rows(replica_id)
    assert row.actor_id == session_user().id

    # What the browser was told is what the table holds.
    assert row.status == response["status"]
    assert row.rejection_write_index == response["rejection_write_index"]
    assert row.rejection_reason == response["rejection_reason"]

    assert row.rejected_writes == writes

    assert DB.read(Note) == []
  end

  feature "answers a refused batch posted again from its record", %{session: session} do
    session = log_in(session)
    replica_id = page_replica_id(session)
    id = Entity.generate_id()

    post_batch(session, 1, [pin_note_write(id)])

    first = await_response(session)

    assert first["status"] == "rejected"
    assert first["rejection_reason"] == Serializer.serialize!(:entity_not_found)

    # The world changes between the two posts: the row the write names now exists, so a second
    # evaluation would answer something else - a denial, since a row created from the test process
    # has no acting user to grant its creator role. An answer that still says :entity_not_found is
    # one the record replayed.
    %{id: id, body: "late", author_id: session_user().id}
    |> Note.new()
    |> DB.create!()

    post_batch(session, 1, [pin_note_write(id)])

    assert await_response(session) == first

    assert [%Note{pinned: false}] = DB.read(Note)
    assert length(record_rows(replica_id)) == 1
  end

  feature "keeps nothing of a batch refused before anyone is logged in", %{session: session} do
    session = visit(session, WritesPage)
    replica_id = page_replica_id(session)

    author =
      %{email: "nobody@example.com"}
      |> User.new()
      |> DB.create!()

    post_batch(session, 1, [create_note_write(author.id, "anonymous")])

    assert await_response(session)["status"] == "rejected"

    assert record_rows(replica_id) == []
    assert DB.read(Note) == []
  end

  feature "refuses a batch whose identity token was tampered with", %{session: session} do
    session = log_in(session)

    identity = %{
      replica_id: page_replica_id(session),
      replica_token: page_replica_token(session) <> "x"
    }

    post_batch(session, 1, [create_note_write(session_user().id, "tampered")], identity)

    assert await_response(session) == %{"status" => 403}

    assert DB.read(Note) == []
  end

  feature "refuses a batch sent under another replica's identity", %{session: session} do
    session = log_in(session)

    victim_id = UUID.uuid4()

    # Minted from the test process with the framework's own key, bound to a session this browser
    # does not have - what a stranger would hold after learning an id and forging the rest.
    identity = %{
      replica_id: victim_id,
      replica_token: ReplicaIdentity.issue(victim_id, "another-session", nil)
    }

    post_batch(session, 1, [create_note_write(session_user().id, "stolen")], identity)

    assert await_response(session) == %{"status" => 403}

    assert record_rows(victim_id) == []
    assert DB.read(Note) == []
  end

  feature "adds up two increments posted against the same starting value", %{session: session} do
    item = create_item(0)

    session = log_in(session)

    mark_this_page_load(session)

    assert_text(session, css("#items"), "widget: 0")

    post_batch(session, 1, [move_stock_write(item.id, 1)])

    assert await_response(session) == confirmed_answer()

    post_batch(session, 2, [move_stock_write(item.id, 1)])

    assert await_response(session) == confirmed_answer()

    session
    |> assert_text(css("#items"), "widget: 2")
    |> assert_same_page_load()

    assert [%Item{stock: 2}] = DB.read(Item)
  end

  feature "refuses a decrement that would cross the attribute's minimum", %{session: session} do
    item = create_item(1)

    session = log_in(session)

    post_batch(session, 1, [move_stock_write(item.id, -2)])

    response = await_response(session)

    assert response["status"] == "rejected"
    assert response["rejection_write_index"] == 0

    assert response["rejection_reason"] == Serializer.serialize!(%{stock: [{:min, 0}]})

    assert [%Item{stock: 1}] = DB.read(Item)
  end

  feature "moves a counter on the server through a command", %{session: session} do
    create_item(0)

    session = log_in(session)

    mark_this_page_load(session)

    session
    |> click(button("Restock item"))
    |> assert_text(css("#result"), "restocked_item")
    |> assert_text(css("#items"), "widget: 1")
    |> assert_same_page_load()

    assert [%Item{stock: 1}] = DB.read(Item)
  end

  feature "runs a job created by a batch once the batch commits", %{session: session} do
    item = create_item(0)

    session = log_in(session)

    mark_this_page_load(session)

    assert_text(session, css("#items"), "widget: 0")

    post_batch(session, 1, [create_restock_write(item.id, 1)])

    assert await_response(session) == confirmed_answer()

    session
    |> assert_text(css("#items"), "widget: 1")
    |> assert_text(css("#jobs"), "1:done")
    |> assert_same_page_load()

    assert [%RestockItem{status: :done, error: nil, actor_id: actor_id, actor_kind: :user}] =
             DB.read(RestockItem)

    assert actor_id == session_user().id
  end

  feature "creates no job when the batch it rode in is refused", %{session: session} do
    item = create_item(0)

    session = log_in(session)

    other_author =
      %{email: "other@example.com"}
      |> User.new()
      |> DB.create!()

    writes = [create_restock_write(item.id, 1), create_note_write(other_author.id, "denied")]

    post_batch(session, 1, writes)

    assert await_response(session)["status"] == "rejected"

    assert DB.read(RestockItem) == []
    assert [%Item{stock: 0}] = DB.read(Item)
  end

  feature "records a job that fails, with the error on its own row", %{session: session} do
    item = create_item(0)

    session = log_in(session)

    # Moving the stock below the item's declared minimum is refused by the write, and the refusal
    # raises out of the job's run/1.
    post_batch(session, 1, [create_restock_write(item.id, -5)])

    assert await_response(session) == confirmed_answer()

    assert_text(session, css("#jobs"), "-5:failed")

    assert [%RestockItem{status: :failed, error: error}] = DB.read(RestockItem)
    assert error =~ "cannot update"
    assert [%Item{stock: 0}] = DB.read(Item)
  end

  # The job kills the process running it, so nothing records its outcome. The worker hears the run
  # go down, gives up its lock, and fails the row as cut short.
  feature "fails a job whose run was killed mid-run", %{session: session} do
    session = log_in(session)

    post_batch(session, 1, [create_kill_run_write("x")])

    assert await_response(session) == confirmed_answer()

    assert_text(session, css("#killed_jobs"), "x:failed")

    assert [%KillRun{status: :failed, error: error}] = DB.read(KillRun)
    assert error =~ "the run was cut short before its outcome was recorded"
  end

  feature "retries a job that failed, and runs it to done", %{session: session} do
    session = log_in(session)

    post_batch(session, 1, [create_flaky_run_write("x", 2)])

    assert await_response(session) == confirmed_answer()

    assert_text(session, css("#flaky_jobs"), "x:queued:1")

    assert [%FlakyRun{error: error}] = DB.read(FlakyRun)
    assert error =~ "target_down"

    end_retry_wait(FlakyRun)

    assert_text(session, css("#flaky_jobs"), "x:done:2")

    assert [%FlakyRun{status: :done, error: nil}] = DB.read(FlakyRun)
  end

  feature "leaves a job failed once it is out of attempts", %{session: session} do
    session = log_in(session)

    post_batch(session, 1, [create_flaky_run_write("x", 3)])

    assert await_response(session) == confirmed_answer()

    assert_text(session, css("#flaky_jobs"), "x:queued:1")

    end_retry_wait(FlakyRun)

    assert_text(session, css("#flaky_jobs"), "x:failed:2")

    assert [%FlakyRun{status: :failed, error: error}] = DB.read(FlakyRun)
    assert error =~ "target_down"
  end

  feature "cuts off a run that passes its time limit", %{session: session} do
    session = log_in(session)

    post_batch(session, 1, [create_slow_run_write("x")])

    assert await_response(session) == confirmed_answer()

    assert_text(session, css("#slow_jobs"), "x:failed")

    assert [%SlowRun{status: :failed, attempt: 1, error: error}] = DB.read(SlowRun)
    assert error =~ "the run passed its time limit of 1000 ms and was killed"
  end

  # The held runs stand for slow jobs, like web pushes waiting on a remote service. Two of one type
  # run at once, and the restock created in the same batch runs and finishes while they're still
  # running.
  feature "runs jobs while others are still running", %{session: session} do
    item = create_item(0)

    session = log_in(session)

    writes = [
      create_hold_run_write("a"),
      create_hold_run_write("b"),
      create_restock_write(item.id, 1)
    ]

    post_batch(session, 1, writes)

    assert await_response(session) == confirmed_answer()

    session
    |> assert_text(css("#held_jobs"), "a:running,b:running")
    |> assert_text(css("#jobs"), "1:done")
    |> assert_text(css("#held_jobs"), "a:running,b:running")

    send(await_hold_run("a"), :go)
    send(await_hold_run("b"), :go)

    assert_text(session, css("#held_jobs"), "a:done,b:done")
  end

  feature "cancels a running job in a command and stops its run", %{session: session} do
    session = log_in(session)

    mark_this_page_load(session)

    job = create_own_job(HoldRun, label: "by_command")

    assert_text(session, css("#held_jobs"), "by_command:running")

    run_ref =
      "by_command"
      |> await_hold_run()
      |> Process.monitor()

    session
    |> click(button("Cancel held by_command in command"))
    |> assert_text(css("#result"), "cancelled_in_command")
    |> assert_text(css("#held_jobs"), "by_command:cancelled")
    |> assert_same_page_load()

    # A run that was let end by itself would end normally.
    assert_receive {:DOWN, ^run_ref, :process, _run, :killed}, 10_000

    assert %HoldRun{attempt: 1, ended_at: %DateTime{}, error: nil, status: :cancelled} =
             DB.read(HoldRun, job.id)
  end

  # The second job is created once the first one's wait is over, so when it's done the worker has
  # looked at the jobs of this type again and left the cancelled one alone.
  feature "cancels a job waiting for its retry, which never runs again", %{session: session} do
    session = log_in(session)

    job = create_own_job(FlakyRun, label: "x", succeeds_on: 2)

    session
    |> assert_text(css("#flaky_jobs"), "x:queued:1")
    |> click(button("Cancel flaky x in command"))
    |> assert_text(css("#result"), "cancelled_in_command")
    |> assert_text(css("#flaky_jobs"), "x:cancelled:1")

    end_retry_wait(FlakyRun)

    create_own_job(FlakyRun, label: "y", succeeds_on: 1)

    assert_text(session, css("#flaky_jobs"), "x:cancelled:1,y:done:1")

    assert %FlakyRun{attempt: 1, error: error, status: :cancelled} = DB.read(FlakyRun, job.id)
    assert error =~ "target_down"
  end

  feature "refuses cancelling a job the rules don't let the user cancel", %{session: session} do
    session = log_in(session)

    locked_job = create_own_job(HoldRun, label: "locked")
    create_own_job(HoldRun, label: "open")

    session
    |> assert_text(css("#held_jobs"), "locked:running,open:running")
    |> assert_has(button("Cancel held open in command"))
    |> assert_has(button("Cancel held open in action"))
    |> refute_has(button("Cancel held locked in command"))
    |> refute_has(button("Cancel held locked in action"))

    locked_run = await_hold_run("locked")

    session
    |> execute_script(
      "Hologram.dispatchAction('send_cancel_command', 'page', {id: arguments[0], kind: 'held'});",
      [locked_job.id]
    )
    |> assert_text(css("#result"), "not allowed to cancel #{inspect(HoldRun)}")

    assert %HoldRun{status: :running} = DB.read(HoldRun, locked_job.id)

    # Only a run that is still going can be let go of and end as done.
    send(locked_run, :go)
    send(await_hold_run("open"), :go)

    assert_text(session, css("#held_jobs"), "locked:done,open:done")
  end

  # The request is held, so what the page shows first is its own pending cancel.
  feature "cancels a running job in an action, shown before the server has it", %{
    session: session
  } do
    session = log_in(session)

    mark_this_page_load(session)

    job = create_own_job(HoldRun, label: "by_action")

    assert_text(session, css("#held_jobs"), "by_action:running")

    run = await_hold_run("by_action")
    run_ref = Process.monitor(run)

    session
    |> hold_write_requests()
    |> click(button("Cancel held by_action in action"))
    |> assert_text(css("#result"), "cancelled_in_action")
    |> assert_text(css("#held_jobs"), "by_action:cancelled")
    |> await_pending_writes(1)

    assert %HoldRun{status: :running} = DB.read(HoldRun, job.id)
    assert Process.alive?(run)

    session
    |> release_writes()
    |> await_pending_writes(0)
    |> assert_text(css("#held_jobs"), "by_action:cancelled")
    |> assert_same_page_load()

    assert_receive {:DOWN, ^run_ref, :process, _run, :killed}, 10_000

    assert %HoldRun{attempt: 1, ended_at: %DateTime{}, error: nil, status: :cancelled} =
             DB.read(HoldRun, job.id)
  end

  feature "shows a job as done when it ended before its pending cancel arrived", %{
    session: session
  } do
    session = log_in(session)

    job = create_own_job(HoldRun, label: "ended_first")

    assert_text(session, css("#held_jobs"), "ended_first:running")

    run = await_hold_run("ended_first")

    session
    |> hold_write_requests()
    |> click(button("Cancel held ended_first in action"))
    |> assert_text(css("#held_jobs"), "ended_first:cancelled")
    |> await_pending_writes(1)

    send(run, :go)

    session
    |> assert_text(css("#held_jobs"), "ended_first:done")
    |> await_pending_writes(1)
    |> release_writes()
    |> await_pending_writes(0)
    |> assert_text(css("#held_jobs"), "ended_first:done")

    assert script_result(session, "return globalThis.Hologram.writes.rejected();") == []

    assert %HoldRun{status: :done} = DB.read(HoldRun, job.id)
  end

  feature "runs a job created by a command, as the session's user", %{session: session} do
    create_item(0)

    session = log_in(session)

    mark_this_page_load(session)

    session
    |> click(button("Create restock job"))
    |> assert_text(css("#result"), "created_restock_job")
    |> assert_text(css("#items"), "widget: 1")
    |> assert_text(css("#jobs"), "1:done")
    |> assert_same_page_load()

    assert [%RestockItem{status: :done, actor_id: actor_id, actor_kind: :user}] =
             DB.read(RestockItem)

    assert actor_id == session_user().id
  end

  feature "refuses deleting a user in the browser", %{session: session} do
    # The browser's message is a copy of the server's, so it's compared with the server's here.
    assert_client_error session, Hologram.MisuseError, Validator.user_delete_message(User), fn ->
      session
      |> visit(WritesPage)
      |> click(button("Delete user"))
    end
  end

  feature "refuses deleting the session's user in a command", %{session: session} do
    session = log_in(session)
    user = stored_user(session_user().id)

    session
    |> click(button("Delete own user"))
    |> assert_text(css("#result"), Validator.user_delete_message(User))

    assert stored_user(user.id) == user
  end

  feature "refuses deleting a trusted user in a command", %{session: session} do
    session = log_in(session)
    user = stored_user(session_user().id)

    session
    |> click(button("Delete trusted user"))
    |> assert_text(css("#result"), Validator.user_delete_message(User))

    assert stored_user(user.id) == user
  end

  feature "refuses putting a relationship as an attribute in the browser", %{session: session} do
    expected_msg =
      ":author is a relationship in HologramFeatureTests.Entities.Note - only attributes can be " <>
        "put - set its reference via :author_id"

    assert_client_error session, Hologram.MisuseError, expected_msg, fn ->
      session
      |> visit(WritesPage)
      |> click(button("Put author"))
    end
  end

  feature "names the pin a variable's name forgot in a filter in the browser", %{session: session} do
    expected_msg =
      "unknown attribute :search in HologramFeatureTests.Entities.Note - known attributes: :author_id, :body, :created_at, :id, :pinned, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - a value from the surrounding code is pinned: ^search"

    assert_client_error session, Hologram.MisuseError, expected_msg, fn ->
      session
      |> visit(WritesPage)
      |> click(button("Read forgotten pin"))
    end
  end

  feature "names how to read a field of a quantifier's row in the browser", %{session: session} do
    expected_msg =
      "unknown attribute :position in HologramFeatureTests.Entities.Channel - known attributes: :created_at, :id, :message_count, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - HologramFeatureTests.Entities.Message declares position, read as message.position"

    assert_client_error session, Hologram.MisuseError, expected_msg, fn ->
      session
      |> visit(WritesPage)
      |> click(button("Read bound row field"))
    end
  end

  feature "refuses a filter value that doesn't fit the attribute's type in the browser", %{
    session: session
  } do
    expected_msg =
      ~s("yes" is not a value of attribute :pinned in HologramFeatureTests.Entities.Note - ) <>
        "the attribute has type :boolean, which takes true or false"

    assert_client_error session, Hologram.MisuseError, expected_msg, fn ->
      session
      |> visit(WritesPage)
      |> click(button("Read mistyped filter"))
    end
  end

  # The browser holds a query as a plain object and prints it as its JSON - its type and bound are
  # matched, not the whole shape, which may still change.
  feature "prints the query a by-id read was handed in the browser", %{session: session} do
    expected_msg =
      ~r/^\{"cardinality":"set","entity":"HologramFeatureTests\.Entities\.Note",.*"take":10.*\} is not an entity type module - a by-id read takes the entity type, a query term is read with read\/1$/

    assert_client_error session, Hologram.MisuseError, expected_msg, fn ->
      session
      |> visit(WritesPage)
      |> click(button("Read query by id"))
    end
  end
end
