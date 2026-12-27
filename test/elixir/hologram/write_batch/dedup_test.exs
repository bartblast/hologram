defmodule Hologram.WriteBatch.DedupTest do
  # Two arrivals of ONE batch, at the same moment, on two sessions - a client that retried before
  # the first answer came back, or two nodes handed the same request.
  #
  # What makes the answer a single one is the record's two keys, the replica's number and the batch's
  # id: the first arrival claims them inside its transaction, and a second sharing either BLOCKS on
  # it until the first commits, then finds the row there and answers from it. Neither half of that
  # can be seen under the sandboxed case, where every test is one never-committed transaction on one
  # connection - so this test lives in the scratch tier, with a database of its own and a real
  # session per actor.
  #
  # async: false - the tier's modules run one at a time, since each opens raw sessions beside its
  # scratch connection.
  use Hologram.Test.ScratchDatabaseCase, async: false

  alias Hologram.DB.Connection
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Runtime.Serializer
  alias Hologram.Server
  alias Hologram.Test.Fixtures.WriteBatch.Module8
  alias Hologram.WriteBatch
  alias Hologram.WriteBatch.Record

  @context %{
    otp_app: "hologram",
    env: "test"
  }

  @confirmed %{"status" => "confirmed", "overridden_values" => %{}, "replacement_values" => %{}}

  defp batch(opts \\ []) do
    %{
      "batch_id" => Keyword.get(opts, :batch_id, Entity.generate_id()),
      "instance_id" => "i1",
      "replica_id" => Keyword.get(opts, :replica_id, UUID.uuid4()),
      "data_model_digest" => Model.digest(),
      "seq" => Keyword.get(opts, :seq, 1),
      # A batch of no writes: what is under test is the claim rather than anything the writes do, so
      # nothing here needs an entity table.
      "writes" => Keyword.get(opts, :writes, [])
    }
  end

  defp claim_holder(batch, actor_id, test_pid) do
    fn -> Connection.transaction(fn -> hold_claim(batch, actor_id, test_pid) end) end
  end

  # A virgin database claims itself: both schemas, every system table and the marker.
  defp claim_database(scratch) do
    route(scratch, fn ->
      Connection.transaction(fn -> SchemaReconciler.ensure_managed!(@context) end)
    end)
  end

  defp find(batch), do: Record.find(batch["replica_id"], batch["seq"], batch["batch_id"])

  defp hold_claim(batch, actor_id, test_pid) do
    Record.claim!(batch["replica_id"], batch["seq"], batch["batch_id"], actor_id, Model.digest())

    send(test_pid, :claimed)

    receive do
      :go -> Record.complete!(batch["replica_id"], batch["seq"], @confirmed)
      :roll_back -> Connection.rollback(:gave_up)
    end
  end

  defp on_own_session(scratch_opts, fun) do
    {:ok, session} = Postgrex.start_link(scratch_opts)

    route(session, fun)
  end

  defp record_row_count do
    {:ok, %Postgrex.Result{rows: [[count]]}} =
      Connection.query(~s|SELECT count(*) FROM "hologram_system"."write_batch"|)

    count
  end

  defp rejected(index, reason) do
    %{
      "rejection_reason" => Serializer.serialize!(reason),
      "rejection_write_index" => index,
      "status" => "rejected"
    }
  end

  defp start_arrival(batch, scratch_opts, user_id \\ nil) do
    Task.async(fn ->
      on_own_session(scratch_opts, fn -> WriteBatch.run(batch, %Server{user_id: user_id}) end)
    end)
  end

  # The first arrival, holding its claim open until the test lets it finish - so the second really
  # does meet a claim in flight rather than one already committed.
  defp start_first_arrival(batch, scratch_opts, test_pid, actor_id \\ nil) do
    Task.async(fn ->
      on_own_session(scratch_opts, claim_holder(batch, actor_id, test_pid))
    end)
  end

  # Refused while being read, so a batch of it never takes a claim of its own and goes straight to
  # keeping the refusal, which is where it meets the first arrival's claim.
  defp unread_write do
    %{
      "op" => "create",
      "entity_type" => inspect(Module8),
      "entity_id" => "not-an-entity-id",
      "new_data" => %{"title" => "x"},
      "stamp" => System.os_time(:microsecond)
    }
  end

  # A poller and a session parked on a lock look the same to a task that has not returned, so the
  # wait is asserted where it is visible: Postgres itself, naming what is being waited for. A second
  # arrival blocked on the record's key waits on the FIRST ARRIVAL'S TRANSACTION ID - the key is
  # taken by a row nobody else can see yet, so there is nothing to wait on but the transaction that
  # wrote it.
  #
  # Scoped to this database and excluding the observer, because pg_stat_activity is the whole
  # server: the rest of the suite runs against another database at the same moment.
  defp wait_for_blocked_claim(scratch_opts) do
    {:ok, observer} = Postgrex.start_link(scratch_opts)

    statement = """
    SELECT count(*) FROM pg_catalog.pg_stat_activity
    WHERE "datname" = current_database() AND "wait_event_type" = 'Lock'
      AND "wait_event" = 'transactionid' AND "pid" <> pg_backend_pid()
    """

    wait_until(fn ->
      %Postgrex.Result{rows: [[count]]} = Postgrex.query!(observer, statement, [])

      count == 1
    end)
  end

  setup %{scratch: scratch} do
    claim_database(scratch)

    :ok
  end

  test "a concurrent duplicate waits for the first arrival and answers from its record", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    batch = batch()

    first = start_first_arrival(batch, scratch_opts, self())
    assert_receive :claimed, 5_000

    second = start_arrival(batch, scratch_opts)

    wait_for_blocked_claim(scratch_opts)

    send(first.pid, :go)

    assert Task.await(first) == {:ok, :ok}

    assert Task.await(second) == {:ok, @confirmed}

    assert route(scratch, fn -> find(batch) end) == %{
             actor_id: nil,
             matched_by: :batch_id,
             replica_id: batch["replica_id"],
             result: @confirmed,
             seq: 1,
             translation: nil
           }

    assert route(scratch, fn -> record_row_count() end) == 1
  end

  test "a resend under another replica waits for the first arrival and answers from its record",
       %{
         scratch: scratch,
         scratch_opts: scratch_opts
       } do
    batch = batch()
    resent = batch(batch_id: batch["batch_id"], seq: 7)

    first = start_first_arrival(batch, scratch_opts, self())
    assert_receive :claimed, 5_000

    second = start_arrival(resent, scratch_opts)

    wait_for_blocked_claim(scratch_opts)

    send(first.pid, :go)

    assert Task.await(first) == {:ok, :ok}
    assert Task.await(second) == {:ok, Map.put(@confirmed, "other_replica", true)}

    assert route(scratch, fn -> find(resent) end).replica_id == batch["replica_id"]
    assert route(scratch, fn -> record_row_count() end) == 1
  end

  test "a resend under another replica is applied when the first arrival rolls back", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    batch = batch()
    resent = batch(batch_id: batch["batch_id"], seq: 7)

    first = start_first_arrival(batch, scratch_opts, self())
    assert_receive :claimed, 5_000

    second = start_arrival(resent, scratch_opts)

    wait_for_blocked_claim(scratch_opts)

    send(first.pid, :roll_back)

    assert Task.await(first) == {:error, :gave_up}
    assert Task.await(second) == {:ok, @confirmed}

    assert route(scratch, fn -> find(resent) end).replica_id == resent["replica_id"]
    assert route(scratch, fn -> record_row_count() end) == 1
  end

  test "another actor's resend waits for the first arrival and is refused", %{
    scratch_opts: scratch_opts
  } do
    batch = batch()
    resent = batch(batch_id: batch["batch_id"], seq: 7)

    first = start_first_arrival(batch, scratch_opts, self(), Entity.generate_id())
    assert_receive :claimed, 5_000

    second = start_arrival(resent, scratch_opts)

    wait_for_blocked_claim(scratch_opts)

    send(first.pid, :go)

    assert Task.await(first) == {:ok, :ok}
    assert Task.await(second) == {:ok, rejected(nil, :taken_by_another_actor)}
  end

  test "another batch under the same number waits for the first arrival and is refused", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    batch = batch()
    other = batch(replica_id: batch["replica_id"])

    first = start_first_arrival(batch, scratch_opts, self())
    assert_receive :claimed, 5_000

    second = start_arrival(other, scratch_opts)

    wait_for_blocked_claim(scratch_opts)

    send(first.pid, :go)

    assert Task.await(first) == {:ok, :ok}
    assert Task.await(second) == {:ok, rejected(nil, :seq_taken)}

    assert route(scratch, fn -> find(batch) end).result == @confirmed
    assert route(scratch, fn -> record_row_count() end) == 1
  end

  test "a refused arrival answers what the record holds when another arrival landed the batch", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    user_id = Entity.generate_id()
    batch = batch(writes: [unread_write()])

    landing = start_first_arrival(batch, scratch_opts, self(), user_id)
    assert_receive :claimed, 5_000

    refused = start_arrival(batch, scratch_opts, user_id)

    wait_for_blocked_claim(scratch_opts)

    send(landing.pid, :go)

    assert Task.await(landing) == {:ok, :ok}
    assert Task.await(refused) == {:ok, @confirmed}

    assert route(scratch, fn -> find(batch) end) == %{
             actor_id: user_id,
             matched_by: :batch_id,
             replica_id: batch["replica_id"],
             result: @confirmed,
             seq: 1,
             translation: nil
           }

    assert route(scratch, fn -> record_row_count() end) == 1
  end

  test "a refused arrival under another replica answers what the record holds when the batch landed",
       %{scratch: scratch, scratch_opts: scratch_opts} do
    user_id = Entity.generate_id()
    batch = batch()
    resent = batch(batch_id: batch["batch_id"], seq: 7, writes: [unread_write()])

    landing = start_first_arrival(batch, scratch_opts, self(), user_id)
    assert_receive :claimed, 5_000

    refused = start_arrival(resent, scratch_opts, user_id)

    wait_for_blocked_claim(scratch_opts)

    send(landing.pid, :go)

    assert Task.await(landing) == {:ok, :ok}
    assert Task.await(refused) == {:ok, Map.put(@confirmed, "other_replica", true)}

    assert route(scratch, fn -> record_row_count() end) == 1
  end

  test "a refused arrival of another batch under the same number is told the number is taken", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    user_id = Entity.generate_id()
    batch = batch()
    other = batch(replica_id: batch["replica_id"], writes: [unread_write()])

    landing = start_first_arrival(batch, scratch_opts, self(), user_id)
    assert_receive :claimed, 5_000

    refused = start_arrival(other, scratch_opts, user_id)

    wait_for_blocked_claim(scratch_opts)

    send(landing.pid, :go)

    assert Task.await(landing) == {:ok, :ok}
    assert Task.await(refused) == {:ok, rejected(nil, :seq_taken)}

    assert route(scratch, fn -> find(batch) end).result == @confirmed
    assert route(scratch, fn -> record_row_count() end) == 1
  end
end
