defmodule Hologram.DB.OplogTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.DB.Oplog

  alias Hologram.Auth.Context
  alias Hologram.DB.Authority
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.ModelHistory
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Job.Ref, as: JobRef
  alias Hologram.Sync.Cursor
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module3
  alias Hologram.Test.Fixtures.Job.Module3, as: JobModule3
  alias Hologram.WriteBatch.Record
  alias Hologram.WriteBatch.Ref, as: WriteBatchRef

  @replica_id_1 "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e11"
  @replica_id_2 "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e12"
  @replica_id_3 "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e13"
  @entity_id "02y1zRviSAYGVwSyzxs4q7"
  @server_written_at ~U[2026-03-04 05:06:07.654321Z]
  @target_id "02y1zRviSAYGVwSyzxs4q8"
  @written_at ~U[2026-01-15 10:30:00.123456Z]

  defp next_seq do
    {:ok, %Postgrex.Result{rows: [[seq]]}} =
      Connection.query(~s|SELECT "hologram_system"."next_oplog_seq"()|)

    seq
  end

  defp delete_model_row do
    {:ok, %Postgrex.Result{num_rows: 1}} =
      Connection.query(~s|DELETE FROM "hologram_system"."data_model" WHERE "digest" = $1|, [
        ModelHistory.encode_digest(Model.digest())
      ])
  end

  defp next_seqs(count) do
    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(
        ~s|SELECT "hologram_system"."next_oplog_seq"() FROM generate_series(1, $1)|,
        [count]
      )

    rows
    |> Enum.map(fn [seq] -> seq end)
    |> Enum.sort()
  end

  # Whether this connection holds the serial lock, shared. An advisory key of 64 bits shows in
  # pg_locks as its high and low halves.
  defp holds_serial_lock? do
    <<class_id::32, object_id::32>> = <<serial_lock_key()::signed-64>>

    statement = """
    SELECT EXISTS (
      SELECT 1 FROM pg_locks
      WHERE locktype = 'advisory' AND classid = $1 AND objid = $2 AND objsubid = 1
        AND mode = 'ShareLock' AND granted AND pid = pg_backend_pid()
    )
    """

    {:ok, %Postgrex.Result{rows: [[held?]]}} = Connection.query(statement, [class_id, object_id])

    held?
  end

  # The serials of the lowest-serial locks this connection holds, shared, in order.
  defp lowest_serial_locks do
    <<first_class_id::32, _object_id::32>> = <<lowest_serial_lock_base()::signed-64>>

    statement = """
    SELECT ((classid::bigint & 65535) << 32) | objid::bigint FROM pg_locks
    WHERE locktype = 'advisory' AND classid >= $1 AND classid < $2 AND objsubid = 1
      AND mode = 'ShareLock' AND granted AND pid = pg_backend_pid()
    ORDER BY 1
    """

    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(statement, [first_class_id, first_class_id + 65_536])

    Enum.map(rows, fn [serial] -> serial end)
  end

  defp seqs do
    statement = ~s|SELECT "seq" FROM "hologram_system"."oplog" ORDER BY "seq"|

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement)

    Enum.map(rows, fn [seq] -> seq end)
  end

  defp rows do
    statement = """
    SELECT "op", "entity_type", "entity_id", "new_data", "old_data", "data_model_id", "replica_id",
           "write_batch_seq", "actor_id", "authority", "job_type", "job_id", "job_attempt"
    FROM "hologram_system"."oplog"
    ORDER BY "seq"
    """

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement)

    Enum.map(rows, fn [
                        op,
                        entity_type,
                        entity_id,
                        new_data,
                        old_data,
                        data_model_id,
                        replica_id,
                        write_batch_seq,
                        actor_id,
                        authority,
                        job_type,
                        job_id,
                        job_attempt
                      ] ->
      %{
        actor_id: Codec.decode(actor_id, :id),
        authority: authority,
        data_model_id: data_model_id,
        entity_id: Codec.decode(entity_id, :id),
        entity_type: entity_type,
        job_attempt: job_attempt,
        job_id: Codec.decode(job_id, :id),
        job_type: job_type,
        new_data: new_data,
        old_data: old_data,
        op: op,
        replica_id: Codec.decode(replica_id, :uuid),
        write_batch_seq: write_batch_seq
      }
    end)
  end

  # The given effects with the times every effect has, for a test that isn't about them.
  defp timed(effects) do
    times = %{server_written_at: @server_written_at, written_at: @written_at}

    Enum.map(effects, &Map.merge(times, &1))
  end

  # The log's times, in order, as {written_at, server_written_at}.
  defp times do
    statement =
      ~s|SELECT "written_at", "server_written_at" FROM "hologram_system"."oplog" ORDER BY "seq"|

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement)

    Enum.map(rows, &List.to_tuple/1)
  end

  defp unsent_seqs(sent_through, unsent) do
    sent_through
    |> read_unsent(unsent)
    |> Enum.map(& &1.seq)
  end

  # The given columns are added to the row, keyed like insert_oplog_row/1's.
  defp seed(transaction_id, op, type_label, entity_id, columns \\ %{}) do
    values = %{
      entity_id: entity_id,
      entity_type: type_label,
      op: op,
      transaction_id: transaction_id
    }

    entry =
      values
      |> Map.merge(columns)
      |> insert_oplog_row()

    entry.seq
  end

  describe "next_oplog_seq()" do
    test "holds the serial lock from the first serial on" do
      refute holds_serial_lock?()

      next_seq()

      assert holds_serial_lock?()
    end

    test "hands out rising serials" do
      first = next_seq()

      assert next_seq() > first
    end

    test "takes the lock again after a rolled back savepoint gave it up" do
      {:error, :undone} =
        Connection.transaction(fn ->
          next_seq()

          assert holds_serial_lock?()

          Connection.rollback(:undone)
        end)

      refute holds_serial_lock?()

      next_seq()

      assert holds_serial_lock?()
    end

    test "holds a lowest-serial lock keyed by its first serial" do
      assert lowest_serial_locks() == []

      first = next_seq()

      assert lowest_serial_locks() == [first]
    end

    test "takes no second lowest-serial lock for later serials" do
      first = next_seq()
      next_seqs(3)

      assert lowest_serial_locks() == [first]
    end

    test "takes the lowest-serial lock again after a rolled back savepoint gave it up, keyed by the new serial" do
      {:error, :undone} =
        Connection.transaction(fn ->
          undone = next_seq()

          assert lowest_serial_locks() == [undone]

          Connection.rollback(:undone)
        end)

      assert lowest_serial_locks() == []

      serial = next_seq()

      assert lowest_serial_locks() == [serial]
    end

    test "keeps the lowest-serial lock of a released savepoint" do
      {:ok, first} = Connection.transaction(&next_seq/0)

      next_seq()

      assert lowest_serial_locks() == [first]
    end

    test "numbers an effect appended without one" do
      serial = last_serial()

      refute holds_serial_lock?()

      :ok =
        append(
          timed([%{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{}}])
        )

      assert holds_serial_lock?()
      assert [seq] = seqs()
      assert seq > serial
    end
  end

  describe "head/0" do
    test "returns the digest of the sync tokens with the seq of the last entry" do
      entry = insert_oplog_row()

      assert head() == {sync_tokens_digest(), entry.seq}
    end

    test "returns no digest while the sync token renewed on write loss is missing" do
      entry = insert_oplog_row()

      {:ok, _result} =
        Connection.query(~s|DELETE FROM "hologram_system"."sync_token_renewed_on_write_loss"|)

      assert head() == {nil, entry.seq}
    end
  end

  describe "last_seq/0" do
    test "returns the seq of the last entry" do
      insert_oplog_row()
      last = insert_oplog_row()

      assert last_seq() == last.seq
    end

    test "leaves out a serial above the last entry that no entry holds" do
      entry = insert_oplog_row()
      serial = next_seq()

      assert serial > entry.seq
      assert last_seq() == entry.seq
    end

    test "returns 0 for an empty log" do
      {:ok, _result} = Connection.query(~s|DELETE FROM "hologram_system"."oplog"|)

      assert last_seq() == 0
    end
  end

  describe "last_serial/0" do
    # Other tests take serials meanwhile, so the one handed out here is at or below it, and the next
    # one above it.
    test "returns the highest serial handed out, also one no entry holds" do
      serial = next_seq()
      last = last_serial()

      assert last >= serial
      assert next_seq() > last
    end
  end

  describe "sync_tokens_digest/0" do
    # The test database was claimed when the suite started, so both sync tokens are there.
    test "returns the digest as 32 hex digits" do
      assert sync_tokens_digest() =~ ~r/\A[0-9a-f]{32}\z/
    end

    test "returns the same digest on every read" do
      assert sync_tokens_digest() == sync_tokens_digest()
    end

    # A crash and a promoted standby leave the token's table empty, and the row put back holds a new
    # one.
    test "returns another digest once the sync token renewed on write loss is renewed" do
      sync_tokens_digest = sync_tokens_digest()

      {:ok, _result} =
        Connection.query(
          ~s|UPDATE "hologram_system"."sync_token_renewed_on_write_loss" SET "value" = gen_random_uuid()|
        )

      refute sync_tokens_digest() == sync_tokens_digest
    end

    # A restore runs the view's query again, since a dump carries the query and not the row.
    test "returns another digest once the sync token renewed on a dump restore is renewed" do
      sync_tokens_digest = sync_tokens_digest()

      {:ok, _result} =
        Connection.query(
          ~s|REFRESH MATERIALIZED VIEW "hologram_system"."sync_token_renewed_on_dump_restore"|
        )

      refute sync_tokens_digest() == sync_tokens_digest
    end

    test "returns nil while the sync token renewed on write loss is missing" do
      {:ok, _result} =
        Connection.query(~s|DELETE FROM "hologram_system"."sync_token_renewed_on_write_loss"|)

      assert sync_tokens_digest() == nil
    end

    test "raises the error of a pool that turns the read away" do
      assert_raise DBConnection.ConnectionError, fn ->
        run_on_refusing_pool(fn -> sync_tokens_digest() end)
      end
    end
  end

  describe "entry_at/1" do
    # A restore drops the system tables for a while, and the read fails until they're back.
    test "raises the error a failed read returns" do
      {:ok, _result} =
        Connection.query(
          ~s|ALTER TABLE "hologram_system"."sync_token_renewed_on_write_loss" RENAME TO "sync_token_renewed_on_write_loss_away"|
        )

      assert_raise Postgrex.Error, fn -> entry_at(1) end
    end
  end

  describe "ensure_sync_token_renewed_on_write_loss/0" do
    # A restore drops the system tables for a while, and the insert fails until they're back.
    test "raises the error a failed insert returns" do
      {:ok, _result} =
        Connection.query(
          ~s|ALTER TABLE "hologram_system"."sync_token_renewed_on_write_loss" RENAME TO "sync_token_renewed_on_write_loss_away"|
        )

      assert_raise Postgrex.Error, fn -> ensure_sync_token_renewed_on_write_loss() end
    end
  end

  describe "populate_sync_token_renewed_on_dump_restore/0" do
    test "fills the view a schema-only restore leaves empty" do
      {:ok, _result} =
        Connection.query(
          ~s|REFRESH MATERIALIZED VIEW "hologram_system"."sync_token_renewed_on_dump_restore" WITH NO DATA|
        )

      assert populate_sync_token_renewed_on_dump_restore() == :ok

      assert sync_tokens_digest() =~ ~r/\A[0-9a-f]{32}\z/
    end

    test "leaves a filled view as it is" do
      sync_tokens_digest = sync_tokens_digest()

      assert populate_sync_token_renewed_on_dump_restore() == :ok

      assert sync_tokens_digest() == sync_tokens_digest
    end

    # Two nodes starting together would otherwise both find the view empty, and the second filling
    # would renew the token under the first's cursors. The lock is held for the transaction, which
    # here is the test's own.
    test "checks the view under a lock nodes take turns on" do
      assert populate_sync_token_renewed_on_dump_restore() == :ok

      statement = """
      SELECT EXISTS (
        SELECT 1 FROM pg_locks
        WHERE locktype = 'advisory' AND classid = $1 AND objid = $2 AND objsubid = 1
          AND mode = 'ExclusiveLock' AND granted AND pid = pg_backend_pid()
      )
      """

      <<class_id::32, object_id::32>> = <<2_126_211_436_789_114_366::signed-64>>

      assert {:ok, %Postgrex.Result{rows: [[true]]}} =
               Connection.query(statement, [class_id, object_id])
    end
  end

  describe "rotate_sync_tokens_digest/1" do
    test "changes the digest" do
      sync_tokens_digest = sync_tokens_digest()

      assert rotate_sync_tokens_digest(sync_tokens_digest) == :ok

      assert sync_tokens_digest() =~ ~r/\A[0-9a-f]{32}\z/
      refute sync_tokens_digest() == sync_tokens_digest
    end

    test "leaves a digest that has changed already" do
      sync_tokens_digest = sync_tokens_digest()
      :ok = rotate_sync_tokens_digest(sync_tokens_digest)
      rotated = sync_tokens_digest()

      assert rotate_sync_tokens_digest(sync_tokens_digest) == :ok

      assert sync_tokens_digest() == rotated
    end

    test "leaves a missing sync token missing" do
      sync_tokens_digest = sync_tokens_digest()

      {:ok, _result} =
        Connection.query(~s|DELETE FROM "hologram_system"."sync_token_renewed_on_write_loss"|)

      assert rotate_sync_tokens_digest(sync_tokens_digest) == :ok

      assert sync_tokens_digest() == nil
    end
  end

  describe "run_statement/0" do
    test "reads the run a round reads" do
      {_high, _running, run} = serials_in_flight()

      assert {:ok, %{rows: [[^run]]}} = Connection.query(run_statement(), [])
    end
  end

  describe "run_sync_tokens_digest/1" do
    test "returns the digest of the sync tokens a run was read under" do
      {_high, _running, run} = serials_in_flight()

      assert run_sync_tokens_digest(run) == sync_tokens_digest()
    end
  end

  describe "place/1" do
    test "returns the place before the first entry for no entry" do
      assert place(nil) == {0, 0, 0}
    end

    test "returns the entry's seq, transaction and the server's time in microseconds" do
      seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
        server_written_at: @server_written_at,
        written_at: @written_at
      })

      [entry] = read_after(0, 10)

      assert place(entry) ==
               {entry.seq, 200, DateTime.to_unix(@server_written_at, :microsecond)}
    end
  end

  describe "holds_place?/1" do
    test "holds the place before the first entry" do
      assert holds_place?({0, 0, 0})
    end

    test "holds the place of an entry it holds" do
      seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      [entry] = read_after(0, 10)

      assert holds_place?(place(entry))
    end

    test "holds the place a cursor brings back of an entry it holds" do
      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{}}
      :ok = append(timed([effect]))

      [entry] = read_after(0, 10)
      digest = sync_tokens_digest()

      cursor =
        entry
        |> place()
        |> Cursor.encode(digest, "ab", "cd", 0)

      assert {:ok, place, ^digest, "ab", "cd", 0} = Cursor.decode(cursor)
      assert holds_place?(place)
    end

    test "doesn't hold a place no entry is at" do
      seq = seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      refute holds_place?({seq + 1, 200, 0})
    end

    # Another entry at the place's seq is one a server that lost the first one's commit wrote.
    test "doesn't hold a place another entry is at" do
      seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      [entry] = read_after(0, 10)
      {seq, transaction_id, server_written_at} = place(entry)

      refute holds_place?({seq, transaction_id + 1, server_written_at})
      refute holds_place?({seq, transaction_id, server_written_at + 1})
    end

    test "raises the error of a pool that turns the read away" do
      assert_raise DBConnection.ConnectionError, fn ->
        run_on_refusing_pool(fn -> holds_place?({1, 1, 1}) end)
      end
    end
  end

  describe "committed_after/1" do
    # The ranges between the given seq and the last of the given entries that hold none of them.
    # Tests running at once take serials too, so they can widen the ranges this test made.
    defp ranges_without(seq, entries) do
      (seq + 1)..List.last(entries)
      |> Enum.reject(&(&1 in entries))
      |> Enum.chunk_while(
        [],
        fn
          serial, [] -> {:cont, [serial]}
          serial, [last | _rest] = run when serial == last + 1 -> {:cont, [serial | run]}
          serial, run -> {:cont, {List.last(run), hd(run)}, [serial]}
        end,
        fn
          [] -> {:cont, []}
          run -> {:cont, {List.last(run), hd(run)}, []}
        end
      )
    end

    test "returns the given seq and no ranges when nothing was committed above it" do
      seq = last_serial()

      assert committed_after(seq) == {seq, []}
    end

    test "returns the highest committed seq above the given one and the ranges no entry holds" do
      start = seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)
      next_seqs(1)
      second = seed(201, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)
      third = seed(202, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)
      next_seqs(2)
      fourth = seed(203, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      entries = [second, third, fourth]

      assert {^fourth, ranges} = committed_after(start)
      assert ranges == ranges_without(start, entries)
      assert length(ranges) >= 2

      assert committed_after(second) == {fourth, ranges_without(second, [third, fourth])}
      assert committed_after(third) == {fourth, ranges_without(third, [fourth])}
    end

    test "returns the range between the given seq and the first entry above it" do
      start = last_serial()
      [gap_first, _gap_last] = next_seqs(2)
      seq = seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      assert {^seq, [{first, last}]} = committed_after(start)
      assert first == start + 1
      assert first <= gap_first
      assert last == seq - 1
    end
  end

  describe "replica_seqs_after/2" do
    test "returns each replica's highest batch with an entry above the given seq" do
      entity_id = Hologram.Entity.generate_id()

      first =
        seed(200, "update", "Hologram.Test.Fixtures.Entity.Module2", entity_id, %{
          replica_id: @replica_id_1,
          write_batch_seq: 3
        })

      seed(201, "update", "Hologram.Test.Fixtures.Entity.Module2", entity_id, %{
        replica_id: @replica_id_1,
        write_batch_seq: 5
      })

      seed(202, "update", "Hologram.Test.Fixtures.Entity.Module2", entity_id, %{
        replica_id: @replica_id_1,
        write_batch_seq: 4
      })

      seed(201, "update", "Hologram.Test.Fixtures.Entity.Module2", entity_id, %{
        replica_id: @replica_id_2,
        write_batch_seq: 9
      })

      assert replica_seqs_after(first - 1) == %{@replica_id_1 => 5, @replica_id_2 => 9}
    end

    test "leaves out the batches with entries only at the given seq and below it" do
      entity_id = Hologram.Entity.generate_id()

      first =
        seed(200, "update", "Hologram.Test.Fixtures.Entity.Module2", entity_id, %{
          replica_id: @replica_id_1,
          write_batch_seq: 3
        })

      second =
        seed(201, "update", "Hologram.Test.Fixtures.Entity.Module2", entity_id, %{
          replica_id: @replica_id_2,
          write_batch_seq: 9
        })

      assert replica_seqs_after(first) == %{@replica_id_2 => 9}
      assert replica_seqs_after(second) == %{}
    end

    test "passes over the effects of no batch" do
      seq =
        seed(
          201,
          "update",
          "Hologram.Test.Fixtures.Entity.Module2",
          Hologram.Entity.generate_id()
        )

      assert replica_seqs_after(seq - 1) == %{}
    end

    test "returns the batches with entries in the given ranges, and none of the rest at or below the given seq" do
      entity_id = Hologram.Entity.generate_id()

      in_range =
        seed(200, "update", "Hologram.Test.Fixtures.Entity.Module2", entity_id, %{
          replica_id: @replica_id_1,
          write_batch_seq: 3
        })

      sent =
        seed(201, "update", "Hologram.Test.Fixtures.Entity.Module2", entity_id, %{
          replica_id: @replica_id_2,
          write_batch_seq: 9
        })

      seed(202, "update", "Hologram.Test.Fixtures.Entity.Module2", entity_id, %{
        replica_id: @replica_id_3,
        write_batch_seq: 2
      })

      assert replica_seqs_after(sent, [{in_range, in_range}]) == %{
               @replica_id_1 => 3,
               @replica_id_3 => 2
             }
    end
  end

  describe "data/1" do
    test "returns the new data of an effect that wrote something" do
      for op <- [:create, :update, :add_relationship] do
        assert data(%{new_data: %{"c" => "new"}, old_data: %{"c" => "old"}, op: op}) ==
                 %{"c" => "new"}
      end
    end

    test "returns the old data of an effect that took something away" do
      for op <- [:delete, :delete_relationship] do
        assert data(%{new_data: nil, old_data: %{"c" => "old"}, op: op}) == %{"c" => "old"}
      end
    end

    test "returns nil for an effect read without its data" do
      assert data(%{new_data: nil, old_data: nil, op: :create}) == nil
      assert data(%{new_data: nil, old_data: nil, op: :delete}) == nil

      # An update's old references come with the gap, and aren't what it wrote.
      assert data(%{new_data: nil, old_data: %{"c_id" => "old"}, op: :update}) == nil
    end
  end

  describe "read_after/2" do
    test "returns nothing when the log holds no effects" do
      assert read_after(0, 10) == []
    end

    test "returns the effects written after the given seq" do
      first_seq = seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)
      seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @target_id)

      assert [event] = read_after(first_seq, 10)
      assert event.entity_id == @target_id
    end

    test "returns the server's time of the change" do
      seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
        server_written_at: @server_written_at,
        written_at: @written_at
      })

      assert [%{server_written_at: @server_written_at}] = read_after(0, 10)
    end

    # An old reference names a row the move took this one away from, so it is an id that moved -
    # as fixed in size as an edge's target, and kept for the same reason while the payload is not.
    test "returns the old references the effect was stored with, without the payload" do
      data = %{"c_id" => @target_id}
      old_data = %{"c_id" => @entity_id}

      seed(200, "update", "Hologram.Test.Fixtures.Entity.Module3", @entity_id, %{
        new_data: data,
        old_data: old_data
      })

      assert [event] = read_after(0, 10)
      assert event.old_data == old_data
      assert event.new_data == nil
    end

    test "returns no old references for an effect stored without them" do
      seed(200, "update", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
        new_data: %{"c" => "x"}
      })

      assert [event] = read_after(0, 10)
      assert event.old_data == nil
    end

    # The batch an effect belongs to travels with it, where the payload does not: it is a bounded
    # pair rather than a value of the app's own size, and it is what tells a reader which of the
    # effects it is being told about are its own doing.
    test "returns the batch the effect was written by" do
      batch = %{replica_id: @replica_id_1, write_batch_seq: 7}

      seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, batch)

      assert [event] = read_after(0, 10)
      assert %{replica_id: @replica_id_1, write_batch_seq: 7} = event
    end

    test "returns nothing for the batch of an effect no batch wrote" do
      seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      assert [event] = read_after(0, 10)
      assert %{replica_id: nil, write_batch_seq: nil} = event
    end

    test "leaves out the effect at the given seq, which the reader already has" do
      seq = seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      assert read_after(seq, 10) == []
    end

    # The payload is what makes an effect's size vary - an update of one field carries a few
    # bytes, a wide entity's create or delete carries kilobytes - so leaving it out is what lets the
    # caller bound a gap by counting.
    test "leaves the payload behind, since a replay reads values from the rows" do
      seq =
        seed(200, "update", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
          new_data: %{"c" => "x"}
        })

      assert [event] = read_after(0, 10)
      assert event.new_data == nil

      # The live read, which diffs against values, still carries it.
      assert [windowed] = read_unsent(seq - 1, [])
      assert windowed.new_data == %{"c" => "x"}
    end

    test "leaves behind the row a delete removed" do
      seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
        old_data: %{"c" => "x"}
      })

      assert [%{new_data: nil, old_data: nil}] = read_after(0, 10)
    end

    # An edge names a second row that moved - its target - in two short strings whatever the
    # entity, so its payload stays without making the size vary.
    test "returns the payload of an edge" do
      data = %{"relationship" => "a", "target_id" => @target_id}

      seed(200, "add_relationship", "Hologram.Test.Fixtures.Entity.Module3", @entity_id, %{
        new_data: data
      })

      seed(200, "delete_relationship", "Hologram.Test.Fixtures.Entity.Module3", @entity_id, %{
        old_data: data
      })

      assert [added, removed] = read_after(0, 10)
      assert {added.new_data, added.old_data} == {data, nil}
      assert {removed.new_data, removed.old_data} == {nil, data}
    end

    # Not a page - nothing resumes from where this stopped. It is what keeps a reader from pulling
    # an unbounded tail into memory, and its caller reads one past its own cap to learn there is
    # more rather than to fetch it.
    test "returns no more than the limit asks for" do
      seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)
      seed(201, "delete", "Hologram.Test.Fixtures.Entity.Module2", @target_id)

      assert [event] = read_after(0, 1)
      assert event.transaction_id == 200
    end

    # Serials are handed out as saves write, so the log's order is theirs, whichever transaction
    # wrote what.
    test "returns the effects in seq order, whatever their transactions" do
      seed(201, "delete", "Hologram.Test.Fixtures.Entity.Module2", @target_id)
      seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      assert [first, second] = read_after(0, 10)
      assert first.entity_id == @target_id
      assert second.entity_id == @entity_id
    end
  end

  describe "count_after/3" do
    defp seed_of_model(data_model_id),
      do: insert_oplog_row(%{data_model_id: data_model_id, entity_id: @entity_id}).seq

    defp seed_of_current_model do
      Model.digest()
      |> ModelHistory.model_id()
      |> seed_of_model()
    end

    test "counts the effects written after the given seq" do
      first_seq = seed_of_current_model()
      seed_of_current_model()

      assert count_after(first_seq - 1, 10, Model.digest()) == {2, false}
      assert count_after(first_seq, 10, Model.digest()) == {1, false}
    end

    test "counts no further than the limit" do
      seed_of_current_model()
      seed_of_current_model()

      assert count_after(0, 1, Model.digest()) == {1, false}
    end

    test "answers whether an effect counted was written under another model" do
      seed_of_current_model()
      seed_of_model(0)

      assert count_after(0, 10, Model.digest()) == {2, true}
    end

    test "answers that every effect is of another model when the given one isn't recorded" do
      seq = seed_of_current_model()
      delete_model_row()

      assert count_after(seq - 1, 10, Model.digest()) == {1, true}
      assert count_after(seq, 10, Model.digest()) == {0, false}
    end

    test "answers nothing counted for a seq past every effect" do
      seq = seed_of_current_model()

      assert count_after(seq, 10, Model.digest()) == {0, false}
    end

    test "raises the error of a pool that turns the read away" do
      assert_raise DBConnection.ConnectionError, fn ->
        run_on_refusing_pool(fn -> count_after(0, 10, Model.digest()) end)
      end
    end
  end

  describe "any_old_data_match?/2" do
    test "answers whether the old data of any effect of the given seqs holds the match" do
      seed(200, "delete", "Hologram.Auth.RoleGrant", @entity_id, %{old_data: %{"user_id" => "a"}})
      seed(200, "delete", "Hologram.Auth.RoleGrant", @target_id, %{old_data: %{"user_id" => "b"}})

      [first_seq, second_seq] =
        0
        |> read_after(10)
        |> Enum.map(& &1.seq)

      assert any_old_data_match?([first_seq, second_seq], %{"user_id" => "b"})
      refute any_old_data_match?([first_seq], %{"user_id" => "b"})
    end

    test "matches nothing of a seq the log doesn't hold" do
      seed(200, "delete", "Hologram.Auth.RoleGrant", @entity_id, %{old_data: %{"user_id" => "a"}})

      [%{seq: seq}] = read_after(0, 10)

      refute any_old_data_match?([seq + 1], %{"user_id" => "a"})
    end

    test "matches nothing of what an effect wrote" do
      seq =
        seed(200, "create", "Hologram.Auth.RoleGrant", @entity_id, %{
          new_data: %{"user_id" => "a"}
        })

      refute any_old_data_match?([seq], %{"user_id" => "a"})
    end

    test "matches nothing for no seqs" do
      refute any_old_data_match?([], %{"user_id" => "a"})
    end
  end

  describe "read_data/1" do
    test "returns the payload of each effect by its seq" do
      seed(200, "update", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
        new_data: %{"c" => "x"}
      })

      seed(200, "create", "Hologram.Test.Fixtures.Entity.Module2", @target_id, %{
        new_data: %{"c" => "y"}
      })

      [first_seq, second_seq] =
        0
        |> read_after(10)
        |> Enum.map(& &1.seq)

      assert read_data([first_seq, second_seq]) == %{
               first_seq => %{new_data: %{"c" => "x"}, old_data: nil},
               second_seq => %{new_data: %{"c" => "y"}, old_data: nil}
             }
    end

    test "returns the payload of an edge" do
      data = %{"relationship" => "a", "target_id" => @target_id}

      seed(200, "add_relationship", "Hologram.Test.Fixtures.Entity.Module3", @entity_id, %{
        new_data: data
      })

      [%{seq: seq}] = read_after(0, 10)

      assert read_data([seq]) == %{seq => %{new_data: data, old_data: nil}}
    end

    # What the gap of a returning client is read with: the effects first, then the payloads of the
    # ones read without them.
    test "returns what read_after/2 left behind of each op" do
      pair = %{"relationship" => "a", "target_id" => @target_id}

      written = [
        {"create", %{"c" => "x"}, nil},
        {"update", %{"c_id" => @target_id}, %{"c_id" => @entity_id}},
        {"delete", nil, %{"c" => "x"}},
        {"add_relationship", pair, nil},
        {"delete_relationship", nil, pair}
      ]

      for {op, new_data, old_data} <- written do
        seed(200, op, "Hologram.Test.Fixtures.Entity.Module3", @entity_id, %{
          new_data: new_data,
          old_data: old_data
        })
      end

      gap = read_after(0, 10)

      data =
        gap
        |> Enum.map(& &1.seq)
        |> read_data()

      assert Enum.map(gap, &{&1.op, &1.new_data, &1.old_data}) == [
               {:create, nil, nil},
               {:update, nil, %{"c_id" => @entity_id}},
               {:delete, nil, nil},
               {:add_relationship, pair, nil},
               {:delete_relationship, nil, pair}
             ]

      assert Enum.map(gap, &{Atom.to_string(&1.op), data[&1.seq].new_data, data[&1.seq].old_data}) ==
               written
    end

    test "leaves out a seq the log doesn't hold" do
      seed(200, "update", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
        new_data: %{"c" => "x"}
      })

      [%{seq: seq}] = read_after(0, 10)

      assert read_data([seq, seq + 1]) == %{seq => %{new_data: %{"c" => "x"}, old_data: nil}}
    end

    test "returns nothing for no seqs" do
      assert read_data([]) == %{}
    end
  end

  describe "read_type_after/3" do
    test "returns nothing when the log holds no effects of the given type" do
      seed(200, "create", "Hologram.Test.Fixtures.Entity.Module14", @entity_id, %{
        new_data: %{c: "other"}
      })

      assert read_type_after(Module2, 0, %{}) == []
    end

    test "returns nothing of a type the log can't hold" do
      seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      assert read_type_after(MyApp.NeverCompiled, 0, %{}) == []
    end

    test "returns the effects of the given type since the given seq, in seq order" do
      first_seq =
        seed(200, "create", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
          new_data: %{c: "before"}
        })

      seed(201, "create", "Hologram.Test.Fixtures.Entity.Module14", @target_id, %{
        new_data: %{c: "other"}
      })

      seed(202, "create", "Hologram.Test.Fixtures.Entity.Module2", @target_id, %{
        new_data: %{c: "after"}
      })

      # A smaller transaction id than the create's, so an order by transaction would swap the two.
      seed(199, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
        old_data: %{c: "gone"}
      })

      assert [create, delete] = read_type_after(Module2, first_seq, %{})

      assert create.entity_id == @target_id
      assert create.op == :create
      assert create.new_data == %{"c" => "after"}

      assert delete.entity_id == @entity_id
      assert delete.op == :delete
      assert delete.old_data == %{"c" => "gone"}
    end

    test "returns the old references the effect was stored with" do
      data = %{"c_id" => @target_id}
      old_data = %{"c_id" => @entity_id}

      seed(200, "update", "Hologram.Test.Fixtures.Entity.Module3", @entity_id, %{
        new_data: data,
        old_data: old_data
      })

      assert [effect] = read_type_after(Module3, 0, %{})
      assert effect.old_data == old_data
    end

    test "returns no new data for an effect stored without it" do
      seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
        old_data: %{c: "gone"}
      })

      assert [effect] = read_type_after(Module2, 0, %{})
      assert effect.new_data == nil
    end

    test "returns nothing written at or before the given seq" do
      seq =
        seed(200, "create", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
          new_data: %{c: "before"}
        })

      assert read_type_after(Module2, seq, %{}) == []
    end

    test "returns an effect whose new data or old data holds the given match" do
      seed(200, "create", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
        new_data: %{c: "wanted"}
      })

      seed(201, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
        old_data: %{c: "wanted"}
      })

      seed(202, "delete", "Hologram.Test.Fixtures.Entity.Module2", @target_id, %{
        old_data: %{c: "other"}
      })

      assert [%{op: :create}, %{op: :delete}] = read_type_after(Module2, 0, %{c: "wanted"})
    end

    test "returns only the effects whose data holds every pair of the given match" do
      seed(200, "create", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
        new_data: %{c: "wanted"}
      })

      seed(201, "create", "Hologram.Test.Fixtures.Entity.Module2", @target_id, %{
        new_data: %{c: "other"}
      })

      assert [effect] = read_type_after(Module2, 0, %{c: "wanted"})
      assert effect.entity_id == @entity_id
    end
  end

  # Entries of other rows than the ones a test reads, inside the sandbox's transaction, so the log
  # holds enough rows for the planner to weigh its indexes as it would on a log in use, and the
  # statistics that count them. A log an autovacuum or an ANALYZE has seen with only uncommitted or
  # rolled back rows is known to hold no rows, and over no rows a scan of the primary key costs about
  # the same as one of the index on entity_id and seq.
  defp seed_other_rows(count) do
    statement = """
    INSERT INTO "hologram_system"."oplog"
      ("written_at", "server_written_at", "authority", "data_model_id", "op", "entity_type",
       "entity_id")
    SELECT now(), now(), 'framework', 0, 'update', 'Hologram.Test.Fixtures.Entity.Module2',
      gen_random_uuid()
    FROM generate_series(1, $1)
    """

    {:ok, _result} = Connection.query(statement, [count])
    {:ok, _result} = Connection.query(~s|ANALYZE "hologram_system"."oplog"|)

    :ok
  end

  # How many entries of the index on the log's entity_id and seq this transaction's scans of it have
  # read. A lookup of a row with one entry adds exactly 1: none means it took another plan, more mean
  # its scan wasn't narrowed to the row.
  defp entity_id_seq_index_entries_read do
    statement = """
    SELECT pg_catalog.pg_stat_get_xact_tuples_returned(
      '"hologram_system"."oplog_entity_id_seq_$idx"'::pg_catalog.regclass
    )
    """

    {:ok, %Postgrex.Result{rows: [[entries_read]]}} = Connection.query(statement)

    entries_read
  end

  describe "last_delete_after/5" do
    defp seed_delete(transaction_id, entity_id, columns) do
      model_id = ModelHistory.model_id(Model.digest())

      seed(
        transaction_id,
        "delete",
        "Hologram.Test.Fixtures.Entity.Module2",
        entity_id,
        Map.merge(%{data_model_id: model_id}, columns)
      )
    end

    test "returns the newest delete of the row above the seq" do
      seq = seed_delete(200, @entity_id, %{old_data: %{c: "at the seq"}})

      seed_delete(201, @entity_id, %{old_data: %{c: "older"}})

      newest_seq =
        seed_delete(202, @entity_id, %{old_data: %{c: "newest"}, written_at: @written_at})

      # Newer, but not a delete, of another row and of another type.
      seed(203, "create", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)
      seed_delete(204, @target_id, %{old_data: %{c: "other row"}})
      seed(205, "delete", "Hologram.Test.Fixtures.Entity.Module14", @entity_id)

      assert last_delete_after(Module2, @entity_id, seq, Model.digest(), @replica_id_1) == %{
               old_data: %{"c" => "newest"},
               seq: newest_seq,
               written_at: @written_at
             }
    end

    test "returns nothing for a row deleted only at or below the seq" do
      seed_delete(200, @entity_id, %{old_data: %{c: "below"}})
      seq = seed_delete(201, @entity_id, %{old_data: %{c: "at"}})

      assert last_delete_after(Module2, @entity_id, seq, Model.digest(), @replica_id_1) == nil
    end

    test "returns nothing when the newest delete was written under another model" do
      seed_delete(200, @entity_id, %{old_data: %{c: "older"}})

      seed(201, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{data_model_id: 0})

      assert last_delete_after(Module2, @entity_id, 0, Model.digest(), @replica_id_1) == nil
    end

    test "returns nothing when a batch of the given replica wrote the newest delete" do
      seed_delete(200, @entity_id, %{
        old_data: %{c: "older"},
        replica_id: @replica_id_2,
        write_batch_seq: 1
      })

      seed_delete(201, @entity_id, %{
        old_data: %{c: "own"},
        replica_id: @replica_id_1,
        write_batch_seq: 1
      })

      assert last_delete_after(Module2, @entity_id, 0, Model.digest(), @replica_id_1) == nil
    end

    test "returns a delete another replica wrote" do
      seq =
        seed_delete(200, @entity_id, %{
          old_data: %{c: "theirs"},
          replica_id: @replica_id_2,
          write_batch_seq: 1
        })

      assert %{seq: ^seq} =
               last_delete_after(Module2, @entity_id, 0, Model.digest(), @replica_id_1)
    end

    test "returns nothing of a type the log can't hold" do
      seed_delete(200, @entity_id, %{old_data: %{c: "gone"}})

      assert last_delete_after(MyApp.NeverCompiled, @entity_id, 0, Model.digest(), @replica_id_1) ==
               nil
    end

    test "reads the row's entries through the index on the log's entity_id and seq" do
      # Not @entity_id, whose entries that rolled back tests left in the index would count too.
      entity_id = Hologram.Entity.generate_id()

      seed_other_rows(5_000)
      seed_delete(200, entity_id, %{old_data: %{c: "gone"}})

      entries_read = entity_id_seq_index_entries_read()

      assert %{old_data: %{"c" => "gone"}} =
               last_delete_after(Module2, entity_id, 0, Model.digest(), @replica_id_1)

      assert entity_id_seq_index_entries_read() == entries_read + 1
    end
  end

  describe "last_delete_seq/2" do
    test "returns the seq of the newest delete of the row, whoever wrote it" do
      seed_delete(200, @entity_id, %{written_at: @written_at})

      newest_seq =
        seed(201, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
          data_model_id: 0,
          replica_id: @replica_id_1,
          write_batch_seq: 1,
          written_at: @written_at
        })

      # Newer, but not a delete, of another row and of another type.
      seed(202, "create", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)
      seed_delete(203, @target_id, %{})
      seed(204, "delete", "Hologram.Test.Fixtures.Entity.Module14", @entity_id)

      assert last_delete_seq(Module2, @entity_id) == newest_seq
    end

    test "returns nothing for a row the log holds no delete of" do
      seed(200, "create", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      assert last_delete_seq(Module2, @entity_id) == nil
    end

    test "returns nothing of a type the log can't hold" do
      seed_delete(200, @entity_id, %{})

      assert last_delete_seq(MyApp.NeverCompiled, @entity_id) == nil
    end

    test "reads the row's entries through the index on the log's entity_id and seq" do
      # Not @entity_id, whose entries that rolled back tests left in the index would count too.
      entity_id = Hologram.Entity.generate_id()

      seed_other_rows(5_000)
      seq = seed_delete(200, entity_id, %{})

      entries_read = entity_id_seq_index_entries_read()

      assert last_delete_seq(Module2, entity_id) == seq

      assert entity_id_seq_index_entries_read() == entries_read + 1
    end
  end

  describe "oldest_entry_time/0" do
    test "returns nothing for an empty log" do
      assert oldest_entry_time() == nil
    end

    test "returns the server's time of the entry with the lowest seq, whatever the later ones'" do
      insert_oplog_row(%{server_written_at: @server_written_at})
      insert_oplog_row(%{server_written_at: DateTime.add(@server_written_at, -1, :hour)})

      assert oldest_entry_time() == @server_written_at
    end
  end

  describe "row_entries/2" do
    @labels ["Hologram.Test.Fixtures.Entity.Module2", "Hologram.Test.Fixtures.Entity.Module14"]

    test "returns the row's entries under any of the labels and any model, in seq order" do
      model_id = ModelHistory.model_id(Model.digest())
      migration = %{authority: "migration", data_model_id: model_id}

      create_seq =
        seed(200, "create", "Hologram.Test.Fixtures.Entity.Module14", @entity_id, %{
          authority: "rules",
          new_data: %{b: 1, c: "secret"},
          replica_id: @replica_id_1,
          write_batch_seq: 7,
          written_at: @written_at
        })

      removal_seq =
        seed(
          201,
          "update",
          "Hologram.Test.Fixtures.Entity.Module2",
          @entity_id,
          Map.merge(migration, %{
            new_data: %{},
            old_data: %{c: "gone"},
            written_at: @written_at
          })
        )

      fill_seq =
        seed(
          202,
          "update",
          "Hologram.Test.Fixtures.Entity.Module2",
          @entity_id,
          Map.merge(migration, %{new_data: %{d: "filled"}, written_at: @written_at})
        )

      delete_seq =
        seed(203, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
          authority: "trust",
          data_model_id: model_id,
          old_data: %{d: "secret"},
          written_at: @written_at
        })

      base = %{
        authority: :migration,
        data_model_digest: Model.digest(),
        entity_type: Module2,
        fields: [],
        late_edits: [],
        new_data: nil,
        old_data: nil,
        op: :update,
        replica_id: nil,
        write_batch_seq: nil,
        written_at: @written_at
      }

      assert [create, removal, fill, delete] = row_entries(@labels, @entity_id)

      assert %{create | fields: Enum.sort(create.fields)} ==
               Map.merge(base, %{
                 authority: :rules,
                 data_model_digest: nil,
                 entity_type: Module14,
                 fields: ["b", "c"],
                 op: :create,
                 replica_id: @replica_id_1,
                 seq: create_seq,
                 write_batch_seq: 7
               })

      assert removal ==
               Map.merge(base, %{new_data: %{}, old_data: %{"c" => "gone"}, seq: removal_seq})

      assert fill ==
               Map.merge(base, %{fields: ["d"], new_data: %{"d" => "filled"}, seq: fill_seq})

      assert delete == Map.merge(base, %{authority: :trust, op: :delete, seq: delete_seq})
    end

    test "returns the late edits recorded for the batch of an entry" do
      late_edits = [%{"field" => "title", "sources" => []}]

      for {seq, translation} <- [{7, %{"late_edits" => late_edits}}, {8, nil}] do
        Record.claim!(@replica_id_1, seq, Entity.generate_id(), nil, Model.digest())
        Record.complete!(@replica_id_1, seq, %{"status" => "confirmed"}, translation)

        seed(200 + seq, "update", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
          replica_id: @replica_id_1,
          write_batch_seq: seq
        })
      end

      # Of a number no batch is recorded under.
      seed(209, "update", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
        replica_id: @replica_id_1,
        write_batch_seq: 9
      })

      assert [%{late_edits: ^late_edits}, %{late_edits: []}, %{late_edits: []}] =
               row_entries(@labels, @entity_id)
    end

    test "leaves out other rows, other types and links" do
      seed(200, "update", "Hologram.Test.Fixtures.Entity.Module2", @target_id)
      seed(201, "update", "Hologram.Test.Fixtures.Entity.Module3", @entity_id)

      seed(202, "add_relationship", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
        new_data: %{relationship: "x", target_id: @target_id}
      })

      assert row_entries(@labels, @entity_id) == []
    end

    test "returns nothing of a type the log can't hold" do
      seed(200, "update", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      assert row_entries(["MyApp.NeverCompiled"], @entity_id) == []
    end

    test "reads the row's entries through the index on the log's entity_id and seq" do
      # Not @entity_id, whose entries that rolled back tests left in the index would count too.
      entity_id = Hologram.Entity.generate_id()

      seed_other_rows(5_000)
      seed(200, "update", "Hologram.Test.Fixtures.Entity.Module2", entity_id)

      entries_read = entity_id_seq_index_entries_read()

      assert [_entry] = row_entries(@labels, entity_id)

      assert entity_id_seq_index_entries_read() == entries_read + 1
    end
  end

  describe "left_after?/5" do
    @before_digest "00000000000000000000000000000001"
    @after_digest "00000000000000000000000000000002"
    @type_label "Hologram.Test.Fixtures.Entity.Module2"

    setup do
      ids =
        for digest <- [@before_digest, @after_digest], into: %{} do
          ModelHistory.record_model(digest, Model.empty(), "0.5.0")

          {digest, ModelHistory.model_id(digest)}
        end

      [ids: ids, start: seed(100, "delete", @type_label, Entity.generate_id())]
    end

    defp left?(start, id \\ @target_id) do
      left_after?(
        [%{digest: @before_digest, entity_type: Module2, field: "c_id"}],
        id,
        @written_at,
        start,
        left_file()
      )
    end

    defp left_file do
      %{
        digests_after: [@after_digest],
        digests_before: [@before_digest],
        previous_applied_at: DateTime.add(@written_at, -1, :hour)
      }
    end

    defp seed_left(ids, op, columns \\ %{}) do
      defaults = %{
        authority: "rules",
        data_model_id: ids[@before_digest],
        old_data: %{c_id: @target_id},
        written_at: @written_at
      }

      seed(200, op, @type_label, @entity_id, Map.merge(defaults, columns))
    end

    test "is true after an update or a delete that took the row off the given one", %{
      ids: ids,
      start: start
    } do
      for op <- ["update", "delete"] do
        refute left?(last_serial())

        seq = seed_left(ids, op)

        assert left?(start)
        assert left?(seq - 1)
        refute left?(seq)
        refute left?(start, @entity_id)
      end
    end

    test "leaves out older and migrations' entries, and those of other models, types and fields",
         %{ids: ids, start: start} do
      for columns <- [
            %{written_at: DateTime.add(@written_at, -1, :microsecond)},
            %{authority: "migration"},
            %{data_model_id: ids[@after_digest]},
            %{entity_type: "Hologram.Test.Fixtures.Entity.Module3"},
            %{old_data: %{d_id: @target_id}}
          ] do
        seed_left(ids, "update", columns)

        refute left?(start)
      end
    end

    test "leaves out entries after the first one of the file, its fill's or its removal's", %{
      ids: ids
    } do
      for {digest, op, data} <- [
            {@after_digest, "update", %{new_data: %{a: "filled"}}},
            {@before_digest, "update", %{new_data: %{}, old_data: %{b: 1}}},
            {@before_digest, "delete", %{old_data: %{b: 1}}}
          ] do
        start = last_serial()

        migration = %{
          authority: "migration",
          data_model_id: ids[digest],
          server_written_at: @written_at
        }

        seed(200, op, @type_label, @target_id, Map.merge(migration, data))
        seed_left(ids, "delete")

        refute left?(start)
      end
    end

    test "takes what was logged by the time the file before was applied for an earlier file's", %{
      ids: ids
    } do
      for {digest, op, data} <- [
            {@after_digest, "update", %{new_data: %{a: "filled"}}},
            {@before_digest, "update", %{new_data: %{}, old_data: %{b: 1}}},
            {@before_digest, "delete", %{old_data: %{b: 1}}}
          ] do
        start = last_serial()

        migration = %{
          authority: "migration",
          data_model_id: ids[digest],
          server_written_at: left_file().previous_applied_at
        }

        seed(200, op, @type_label, @target_id, Map.merge(migration, data))
        seed_left(ids, "delete")

        assert left?(start)
      end
    end

    test "takes a fill under the model before the file for an earlier file's", %{
      ids: ids,
      start: start
    } do
      seed(200, "update", @type_label, @target_id, %{
        authority: "migration",
        data_model_id: ids[@before_digest],
        new_data: %{a: "filled"}
      })

      seed_left(ids, "delete")

      assert left?(start)
    end

    test "is false for no references", %{ids: ids, start: start} do
      seed_left(ids, "delete")

      refute left_after?([], @target_id, @written_at, start, left_file())
    end
  end

  describe "reference_writers_after/4" do
    test "returns nothing for no references" do
      assert reference_writers_after([], @target_id, 0, @replica_id_1) == %{}
    end

    test "reads each row's entries through the index on the log's entity_id and seq" do
      reference = {:reference, Module2, :c, Hologram.Entity.generate_id()}
      {:reference, _type, _relationship, referrer_id} = reference

      seed_other_rows(5_000)

      seed(200, "create", "Hologram.Test.Fixtures.Entity.Module2", referrer_id, %{
        new_data: %{c_id: @target_id}
      })

      entries_read = entity_id_seq_index_entries_read()

      assert reference_writers_after([reference], @target_id, 0, @replica_id_1) == %{
               reference => nil
             }

      assert entity_id_seq_index_entries_read() == entries_read + 1
    end

    test "returns the replica of the newest entry above the seq that set each reference" do
      reference = {:reference, Module2, :c, Hologram.Entity.generate_id()}
      {:reference, _type, _relationship, referrer_id} = reference
      edge = {:edge, Module2, :d, Hologram.Entity.generate_id()}
      {:edge, _type, _relationship, edge_source_id} = edge

      seq =
        seed(
          200,
          "update",
          "Hologram.Test.Fixtures.Entity.Module2",
          Hologram.Entity.generate_id()
        )

      seed(201, "create", "Hologram.Test.Fixtures.Entity.Module2", referrer_id, %{
        new_data: %{c_id: @target_id},
        replica_id: @replica_id_2,
        write_batch_seq: 1
      })

      seed(202, "update", "Hologram.Test.Fixtures.Entity.Module2", referrer_id, %{
        new_data: %{c_id: @target_id},
        old_data: %{c_id: nil},
        replica_id: @replica_id_1,
        write_batch_seq: 1
      })

      # Newer, but it sets another field, so it isn't what pointed the row at the target.
      seed(203, "update", "Hologram.Test.Fixtures.Entity.Module2", referrer_id, %{
        new_data: %{a: "edited"},
        replica_id: @replica_id_3,
        write_batch_seq: 1
      })

      # Sets nothing, a removal's pair being its old data.
      seed(204, "delete_relationship", "Hologram.Test.Fixtures.Entity.Module2", edge_source_id, %{
        old_data: %{relationship: "d", target_id: @target_id},
        replica_id: @replica_id_3,
        write_batch_seq: 1
      })

      seed(205, "add_relationship", "Hologram.Test.Fixtures.Entity.Module2", edge_source_id, %{
        new_data: %{relationship: "d", target_id: @target_id}
      })

      # Newer, and holding the pair each reference is matched by, but of the other kind of op.
      seed(206, "update", "Hologram.Test.Fixtures.Entity.Module2", edge_source_id, %{
        new_data: %{relationship: "d", target_id: @target_id},
        replica_id: @replica_id_3,
        write_batch_seq: 1
      })

      seed(207, "add_relationship", "Hologram.Test.Fixtures.Entity.Module2", referrer_id, %{
        new_data: %{c_id: @target_id},
        replica_id: @replica_id_3,
        write_batch_seq: 1
      })

      # Newer, and setting the field, but on a row of another type with the same id.
      seed(208, "update", "Hologram.Test.Fixtures.Entity.Module14", referrer_id, %{
        new_data: %{c_id: @target_id},
        old_data: %{c_id: nil},
        replica_id: @replica_id_3,
        write_batch_seq: 1
      })

      assert reference_writers_after([reference, edge], @target_id, seq, @replica_id_1) == %{
               reference => @replica_id_1,
               edge => nil
             }
    end

    test "passes over an update that sent the reference with the value it held" do
      reference = {:reference, Module2, :c, Hologram.Entity.generate_id()}
      {:reference, _type, _relationship, referrer_id} = reference

      seq =
        seed(
          200,
          "update",
          "Hologram.Test.Fixtures.Entity.Module2",
          Hologram.Entity.generate_id()
        )

      seed(201, "create", "Hologram.Test.Fixtures.Entity.Module2", referrer_id, %{
        new_data: %{c_id: @target_id},
        replica_id: @replica_id_1,
        write_batch_seq: 1
      })

      seed(202, "update", "Hologram.Test.Fixtures.Entity.Module2", referrer_id, %{
        new_data: %{a: "edited", c_id: @target_id},
        replica_id: @replica_id_2,
        write_batch_seq: 1
      })

      # Changed another reference, not this one.
      seed(203, "update", "Hologram.Test.Fixtures.Entity.Module2", referrer_id, %{
        new_data: %{c_id: @target_id, d_id: @entity_id},
        old_data: %{d_id: nil},
        replica_id: @replica_id_3,
        write_batch_seq: 1
      })

      assert reference_writers_after([reference], @target_id, seq, @replica_id_1) == %{
               reference => @replica_id_1
             }
    end

    test "takes an update of the given replica that sent the reference with the value it held" do
      reference = {:reference, Module2, :c, Hologram.Entity.generate_id()}
      {:reference, _type, _relationship, referrer_id} = reference

      seq =
        seed(
          200,
          "update",
          "Hologram.Test.Fixtures.Entity.Module2",
          Hologram.Entity.generate_id()
        )

      seed(201, "update", "Hologram.Test.Fixtures.Entity.Module2", referrer_id, %{
        new_data: %{c_id: @target_id},
        old_data: %{c_id: nil},
        replica_id: @replica_id_2,
        write_batch_seq: 1
      })

      seed(202, "update", "Hologram.Test.Fixtures.Entity.Module2", referrer_id, %{
        new_data: %{c_id: @target_id},
        replica_id: @replica_id_1,
        write_batch_seq: 1
      })

      assert reference_writers_after([reference], @target_id, seq, @replica_id_1) == %{
               reference => @replica_id_1
             }
    end

    test "leaves out a reference set only at or below the seq, or above it to another row" do
      reference = {:reference, Module2, :c, Hologram.Entity.generate_id()}
      {:reference, _type, _relationship, referrer_id} = reference
      edge = {:edge, Module2, :d, Hologram.Entity.generate_id()}
      {:edge, _type, _relationship, edge_source_id} = edge

      seed(200, "create", "Hologram.Test.Fixtures.Entity.Module2", referrer_id, %{
        new_data: %{c_id: @target_id},
        replica_id: @replica_id_1,
        write_batch_seq: 1
      })

      seq =
        seed(201, "add_relationship", "Hologram.Test.Fixtures.Entity.Module2", edge_source_id, %{
          new_data: %{relationship: "d", target_id: @target_id},
          replica_id: @replica_id_1,
          write_batch_seq: 1
        })

      seed(202, "update", "Hologram.Test.Fixtures.Entity.Module2", referrer_id, %{
        new_data: %{c_id: @entity_id},
        replica_id: @replica_id_2,
        write_batch_seq: 1
      })

      seed(203, "add_relationship", "Hologram.Test.Fixtures.Entity.Module2", edge_source_id, %{
        new_data: %{relationship: "d", target_id: @entity_id},
        replica_id: @replica_id_2,
        write_batch_seq: 1
      })

      # The pair of an edge of another relationship, to the same row.
      seed(204, "add_relationship", "Hologram.Test.Fixtures.Entity.Module2", edge_source_id, %{
        new_data: %{relationship: "e", target_id: @target_id},
        replica_id: @replica_id_2,
        write_batch_seq: 1
      })

      assert reference_writers_after([reference, edge], @target_id, seq, @replica_id_1) == %{}
    end
  end

  describe "read_unsent/2" do
    test "returns nothing when nothing was written above the highest sent" do
      assert read_unsent(last_serial(), []) == []
    end

    test "returns the effects above the highest sent" do
      seq = seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      assert [event] = read_unsent(seq - 1, [])
      assert event.op == :delete
      assert event.entity_type == Module2
      assert event.entity_id == @entity_id
      assert event.data_model_id == 0
    end

    test "returns the old references the effect was stored with" do
      old_data = %{"c_id" => @target_id}

      seq =
        seed(200, "update", "Hologram.Test.Fixtures.Entity.Module3", @entity_id, %{
          old_data: old_data
        })

      assert [event] = read_unsent(seq - 1, [])
      assert event.old_data == old_data
    end

    test "returns no old references for an effect stored without them" do
      seq = seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      assert [event] = read_unsent(seq - 1, [])
      assert event.old_data == nil
    end

    test "returns the batch the effect was written under" do
      seq =
        seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
          replica_id: @replica_id_1,
          write_batch_seq: 7
        })

      assert [event] = read_unsent(seq - 1, [])
      assert %{replica_id: @replica_id_1, write_batch_seq: 7} = event
    end

    test "returns no batch for an effect written outside one" do
      seq = seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      assert [event] = read_unsent(seq - 1, [])
      assert %{replica_id: nil, write_batch_seq: nil} = event
    end

    test "leaves out the effect at the highest sent, which the reader already has" do
      seq = seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)

      assert read_unsent(seq, []) == []
    end

    test "returns the effects in the ranges not sent, and none of the rest at or below the highest sent" do
      [first, second, third, fourth, fifth] =
        Enum.map(
          200..204,
          &seed(&1, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)
        )

      assert unsent_seqs(fourth, [{second, third}]) == [second, third, fifth]
      assert unsent_seqs(fifth, [{first, first}, {fourth, fourth}]) == [first, fourth]
    end

    test "returns the effects in many ranges not sent at once" do
      seqs =
        Enum.map(
          1..202,
          &seed(&1, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)
        )

      every_other = Enum.take_every(seqs, 2)
      unsent = Enum.map(every_other, &{&1, &1})

      assert length(unsent) == 101
      assert unsent_seqs(List.last(seqs), unsent) == every_other
    end

    test "returns the effects in seq order, whatever their transactions" do
      first =
        seed(201, "create", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
          new_data: %{"c" => "x"}
        })

      seed(200, "delete", "Hologram.Test.Fixtures.Entity.Module2", @entity_id)
      seed(201, "delete", "Hologram.Test.Fixtures.Entity.Module2", @target_id)

      assert [create, delete, other_delete] = read_unsent(first - 1, [])
      assert {create.op, create.transaction_id} == {:create, 201}
      assert {delete.op, delete.transaction_id} == {:delete, 200}
      assert other_delete.entity_id == @target_id
    end

    test "keeps data keys as they were written" do
      seq =
        seed(200, "update", "Hologram.Test.Fixtures.Entity.Module2", @entity_id, %{
          new_data: %{"never_compiled" => 1}
        })

      assert [event] = read_unsent(seq - 1, [])
      assert event.new_data == %{"never_compiled" => 1}
    end
  end

  describe "append_encoded/2" do
    defp encoded_effect(values) do
      Map.merge(
        %{
          op: :create,
          entity_type: Module2,
          entity_id: @entity_id,
          new_data: %{"at" => "2026-01-02T03:04:05.000000Z", "state" => "live"},
          old_data: nil,
          seq: next_seq(),
          server_written_at: @server_written_at,
          written_at: @written_at
        },
        values
      )
    end

    # A model other than the running one, since a migration can leave an earlier one.
    defp record_migration_model do
      data_model_digest = Model.digest(Model.empty())
      ModelHistory.record_model(data_model_digest, Model.empty(), "0.5.0")

      data_model_digest
    end

    test "appends nothing for no effects" do
      assert append_encoded([], Model.digest(Model.empty())) == :ok
      assert rows() == []
    end

    test "records the writer's time and the server's" do
      data_model_digest = record_migration_model()

      assert append_encoded([encoded_effect(%{})], data_model_digest) == :ok
      assert times() == [{@written_at, @server_written_at}]
    end

    test "appends more effects than one statement takes, in order" do
      data_model_digest = record_migration_model()
      effect = encoded_effect(%{})

      effects =
        7_300
        |> next_seqs()
        |> Enum.with_index(1)
        |> Enum.map(fn {seq, index} -> %{effect | new_data: %{"b" => index}, seq: seq} end)

      assert append_encoded(effects, data_model_digest) == :ok
      assert Enum.map(rows(), & &1.new_data["b"]) == Enum.to_list(1..7_300)
      assert seqs() == Enum.map(effects, & &1.seq)
    end

    test "gives an effect without a serial its own" do
      data_model_digest = record_migration_model()

      effect = %{
        op: :add_relationship,
        entity_type: Module2,
        entity_id: @entity_id,
        new_data: %{relationship: :stops, target_id: "abc"}
      }

      before_seq = next_seq()

      assert append_encoded(timed([effect]), data_model_digest) == :ok
      assert [%{new_data: new_data, old_data: nil, op: "add_relationship"}] = rows()
      assert new_data == %{"relationship" => "stops", "target_id" => "abc"}
      assert [seq] = seqs()
      assert seq > before_seq
    end

    test "raises for a model that isn't recorded, and takes no serial" do
      data_model_digest = Model.digest(Model.empty())

      effect = %{
        op: :add_relationship,
        entity_type: Module2,
        entity_id: @entity_id,
        new_data: %{relationship: :stops, target_id: "abc"}
      }

      expected_msg =
        "can't write a migration's oplog entries - data model #{data_model_digest} isn't recorded"

      assert_raise RuntimeError, expected_msg, fn ->
        append_encoded(timed([effect]), data_model_digest)
      end

      assert rows() == []
      refute holds_serial_lock?()
    end

    test "records the values as given" do
      data_model_digest = record_migration_model()
      effect = encoded_effect(%{op: :update, old_data: %{"owner_id" => nil}})

      assert append_encoded([effect], data_model_digest) == :ok

      assert rows() == [
               %{
                 actor_id: nil,
                 authority: "migration",
                 data_model_id: ModelHistory.model_id(data_model_digest),
                 entity_id: @entity_id,
                 entity_type: "Hologram.Test.Fixtures.Entity.Module2",
                 job_attempt: nil,
                 job_id: nil,
                 job_type: nil,
                 new_data: %{"at" => "2026-01-02T03:04:05.000000Z", "state" => "live"},
                 old_data: %{"owner_id" => nil},
                 op: "update",
                 replica_id: nil,
                 write_batch_seq: nil
               }
             ]

      assert seqs() == [effect.seq]
    end
  end

  describe "append/1" do
    test "appends nothing for no effects" do
      assert append([]) == :ok
      assert rows() == []
    end

    # One statement takes 5,000.
    test "appends more effects than one statement takes, in order" do
      effects =
        Enum.map(1..7_300, fn index ->
          %{op: :update, entity_type: Module2, entity_id: @entity_id, new_data: %{b: index}}
        end)

      assert Authority.with_authority(:trust, fn -> append(timed(effects)) end) == :ok

      rows = rows()

      assert Enum.map(rows, & &1.new_data["b"]) == Enum.to_list(1..7_300)
      assert Enum.all?(rows, &(&1.authority == "trust"))
    end

    test "records the writer's time and the server's of each effect" do
      later_at = DateTime.add(@server_written_at, 1, :hour)
      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{}}

      effects = [
        Map.merge(effect, %{server_written_at: @server_written_at, written_at: @written_at}),
        Map.merge(effect, %{server_written_at: later_at, written_at: later_at})
      ]

      assert append(effects) == :ok
      assert times() == [{@written_at, @server_written_at}, {later_at, later_at}]
    end

    test "writes effects with and without a serial of their own in one append" do
      [first, second] = next_seqs(2)

      effects =
        for {seq, index} <- Enum.with_index([second, nil, first, nil]) do
          effect = %{
            op: :update,
            entity_type: Module2,
            entity_id: @entity_id,
            new_data: %{b: index}
          }

          if seq, do: Map.put(effect, :seq, seq), else: effect
        end

      assert append(timed(effects)) == :ok

      # The given serials stay with their effects, and the taken ones follow in the effects' order.
      assert Enum.map(rows(), & &1.new_data["b"]) == [2, 0, 1, 3]
      assert [^first, ^second, third, fourth] = seqs()
      assert second < third and third < fourth
    end

    test "raises the error a failed insert returns" do
      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}

      assert_raise Postgrex.Error, ~r/in_failed_sql_transaction/, fn ->
        Connection.transaction(fn ->
          {:error, _error} = Connection.query("SELECT 1 / 0")

          append(timed([effect]))
        end)
      end
    end

    test "raises the error a failed announcement returns" do
      refuse_announcements(channel())

      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}

      assert_raise Postgrex.Error, ~r/announcement refused/, fn -> append(timed([effect])) end
    end

    test "records an entity's attributes under the type's declared name" do
      effect = %{
        op: :create,
        entity_type: Module2,
        entity_id: @entity_id,
        new_data: %{a: true, b: 7, c: "xyz"}
      }

      assert append(timed([effect])) == :ok

      assert [row] = rows()
      assert row.op == "create"
      assert row.entity_type == "Hologram.Test.Fixtures.Entity.Module2"
      assert row.entity_id == @entity_id
      assert row.new_data == %{"a" => true, "b" => 7, "c" => "xyz"}
      assert row.old_data == nil
    end

    test "records only the attributes an update changed" do
      effect = %{
        op: :update,
        entity_type: Module2,
        entity_id: @entity_id,
        new_data: %{c: "updated"}
      }

      assert append(timed([effect])) == :ok

      assert [%{new_data: %{"c" => "updated"}, op: "update"}] = rows()
    end

    test "records a deletion with the row it removed" do
      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}

      assert append(timed([effect])) == :ok

      assert [%{new_data: nil, old_data: %{"c" => "gone"}, op: "delete"}] = rows()
    end

    test "records a removed edge as what it took away" do
      effect = %{
        op: :delete_relationship,
        entity_type: Module3,
        entity_id: @entity_id,
        relationship: :a,
        target_id: @target_id
      }

      assert append(timed([effect])) == :ok

      assert [row] = rows()
      assert row.op == "delete_relationship"
      assert row.new_data == nil
      assert row.old_data == %{"relationship" => "a", "target_id" => @target_id}
    end

    test "records an added edge as what it wrote" do
      effect = %{
        op: :add_relationship,
        entity_type: Module3,
        entity_id: @entity_id,
        relationship: :a,
        target_id: @target_id
      }

      assert append(timed([effect])) == :ok

      assert [row] = rows()
      assert row.op == "add_relationship"
      assert row.new_data == %{"relationship" => "a", "target_id" => @target_id}
      assert row.old_data == nil
    end

    test "records each effect of a transaction in the order given" do
      effects = [
        %{op: :update, entity_type: Module2, entity_id: @entity_id, new_data: %{c: "first"}},
        %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}
      ]

      assert append(timed(effects)) == :ok

      assert ["update", "delete"] = Enum.map(rows(), & &1.op)
    end

    test "stamps the model the values were written under" do
      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}

      assert append(timed([effect])) == :ok

      assert [%{data_model_id: data_model_id}] = rows()
      assert is_integer(data_model_id)
      assert data_model_id == ModelHistory.model_id(Model.digest())
    end

    test "records the model the values were written under when it isn't recorded" do
      delete_model_row()

      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}

      assert append(timed([effect])) == :ok

      assert [%{data_model_id: data_model_id}] = rows()
      assert data_model_id == ModelHistory.model_id(Model.digest())

      assert ModelHistory.fetch_model(Model.digest()) ==
               {:ok,
                %{
                  hologram_version: to_string(Application.spec(:hologram, :vsn)),
                  model: Model.current()
                }}
    end

    test "records the model in the caller's transaction" do
      delete_model_row()

      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}

      assert {:error, :undo} =
               Connection.transaction(fn ->
                 append(timed([effect]))
                 assert {:ok, _fetched} = ModelHistory.fetch_model(Model.digest())

                 Connection.rollback(:undo)
               end)

      assert ModelHistory.fetch_model(Model.digest()) == :error
      assert rows() == []

      # The rollback took the row with it, and the next write puts it back.
      assert append(timed([effect])) == :ok
      assert {:ok, _fetched} = ModelHistory.fetch_model(Model.digest())
    end

    test "leaves a recorded model as it is" do
      {:ok, _result} =
        Connection.query(
          ~s|UPDATE "hologram_system"."data_model" SET "hologram_version" = '0.0.1' WHERE "digest" = $1|,
          [ModelHistory.encode_digest(Model.digest())]
        )

      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}

      assert append(timed([effect])) == :ok

      assert {:ok, %{hologram_version: "0.0.1"}} = ModelHistory.fetch_model(Model.digest())
    end

    test "records no model for no effects" do
      delete_model_row()

      assert append([]) == :ok

      assert ModelHistory.fetch_model(Model.digest()) == :error
    end

    test "records the acting user" do
      user_id = "02y1zRviSAYGVwSyzxs4q9"

      Context.with_actor(user_id, fn ->
        effect = %{
          op: :delete,
          entity_type: Module2,
          entity_id: @entity_id,
          old_data: %{c: "gone"}
        }

        assert append(timed([effect])) == :ok
      end)

      assert [%{actor_id: ^user_id}] = rows()
    end

    test "records no actor for a write the framework made itself" do
      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}

      assert append(timed([effect])) == :ok

      assert [%{actor_id: nil}] = rows()
    end

    test "records the authority the write was made under" do
      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}

      assert Authority.with_authority(:rules, fn -> append(timed([effect])) end) == :ok

      assert [%{authority: "rules"}] = rows()
    end

    test "records the framework's authority for a write made under none" do
      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}

      assert append(timed([effect])) == :ok

      assert [%{authority: "framework"}] = rows()
    end

    test "records the authority on every effect of one append" do
      effects = [
        %{op: :create, entity_type: Module2, entity_id: @entity_id, new_data: %{c: "x"}},
        %{
          op: :add_relationship,
          entity_type: Module3,
          entity_id: @entity_id,
          relationship: :a,
          target_id: @target_id
        },
        %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}
      ]

      assert Authority.with_authority(:trust, fn -> append(timed(effects)) end) == :ok

      assert Enum.map(rows(), & &1.authority) == ["trust", "trust", "trust"]
    end

    test "records the batch an effect was written under" do
      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}

      assert WriteBatchRef.with_ref(%{replica_id: @replica_id_1, seq: 7}, fn ->
               append(timed([effect]))
             end) ==
               :ok

      assert [%{replica_id: @replica_id_1, write_batch_seq: 7}] = rows()
    end

    test "records no batch for an effect written outside one" do
      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}

      assert append(timed([effect])) == :ok

      assert [%{replica_id: nil, write_batch_seq: nil}] = rows()
    end

    test "records the job on every effect of one append" do
      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}
      job = %{attempt: 2, id: @target_id, type: JobModule3}

      assert JobRef.with_ref(job, fn -> append(timed([effect, effect])) end) == :ok

      assert [first, second] = rows()

      for row <- [first, second] do
        assert row.job_type == "Hologram.Test.Fixtures.Job.Module3"
        assert row.job_id == @target_id
        assert row.job_attempt == 2
      end
    end

    test "records no job for an effect written outside one" do
      effect = %{op: :delete, entity_type: Module2, entity_id: @entity_id, old_data: %{c: "gone"}}

      assert append(timed([effect])) == :ok

      assert [%{job_attempt: nil, job_id: nil, job_type: nil}] = rows()
    end

    test "stores the old references an update carries, an unset one included" do
      effect = %{
        op: :update,
        entity_type: Module3,
        entity_id: @entity_id,
        new_data: %{b_id: @entity_id, c_id: @target_id},
        old_data: %{b_id: nil, c_id: @entity_id}
      }

      assert append(timed([effect])) == :ok

      assert [%{old_data: old_data}] = rows()
      assert old_data == %{"b_id" => nil, "c_id" => @entity_id}
    end

    test "stores no old references for an effect carrying none" do
      effect = %{op: :update, entity_type: Module2, entity_id: @entity_id, new_data: %{c: "x"}}

      assert append(timed([effect])) == :ok

      assert [%{old_data: nil}] = rows()
    end

    test "stores no old references for an effect whose old references are nil" do
      effect = %{
        op: :update,
        entity_type: Module2,
        entity_id: @entity_id,
        new_data: %{c: "x"},
        old_data: nil
      }

      assert append(timed([effect])) == :ok

      assert [%{old_data: nil}] = rows()
    end

    # Half of a pair. Its twin is wire_data_test.exs's "leaves out a server-only attribute whose
    # real value the row is holding", and together they state the design: the LOG is complete and
    # the WIRE is filtered. Which one is allowed to show a value is a fact about the model now, so
    # only the wire can decide it - a strip at write time would classify a permanent log by a flag
    # that can be added to or removed from an attribute later. Breaking either half names which of
    # the two rules was violated.
    test "stores the value of a server-only attribute" do
      effect = %{
        op: :create,
        entity_type: Module14,
        entity_id: @entity_id,
        new_data: %{email: "user@test.com", password_hash: "hashed_secret_v1"}
      }

      assert append(timed([effect])) == :ok

      assert [%{new_data: new_data}] = rows()
      assert new_data == %{"email" => "user@test.com", "password_hash" => "hashed_secret_v1"}
    end
  end
end
