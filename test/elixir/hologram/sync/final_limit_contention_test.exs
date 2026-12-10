defmodule Hologram.Sync.FinalLimitContentionTest do
  # The limit reads which saves are running from PostgreSQL's lock table, so what it answers depends
  # on real sessions committing, rolling back and dying, which the sandboxed suite can't give.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection, so the
  # tier's modules run one at a time to keep the server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import ExUnit.CaptureLog, only: [with_log: 1]

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Oplog
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Sync.FinalLimit

  @append ~s|INSERT INTO "hologram_system"."oplog" ("op", "entity_type", "entity_id", "data_model_id", "authority", "written_at", "server_written_at") | <>
            ~s|VALUES ('delete', 'Hologram.Test.Fixtures.Entity.Module2', gen_random_uuid(), 0, 'framework', now(), now()) | <>
            ~s|RETURNING "seq"|

  defp advance(scratch, state), do: route(scratch, fn -> FinalLimit.advance(state) end)

  defp committed_serial(scratch) do
    {:ok, %Postgrex.Result{rows: [[serial]]}} =
      route(scratch, fn -> Connection.query(@append) end)

    serial
  end

  defp flip_token(session) do
    Postgrex.query!(
      session,
      ~s|UPDATE "hologram_system"."sync_token_renewed_on_write_loss" SET "value" = gen_random_uuid()|,
      []
    )

    receive do
      :stop -> :ok
    after
      0 -> flip_token(session)
    end
  end

  defp limit_after(scratch, state) do
    scratch
    |> advance(state)
    |> FinalLimit.limit()
  end

  # One save on the given session: it runs the given statements, tells the given process its serial
  # and its backend, and ends the way that process says.
  defp run_save(session, statements, test_pid) do
    Postgrex.transaction(
      session,
      fn tx ->
        results = Enum.map(statements, &Postgrex.query!(tx, &1, []))
        %Postgrex.Result{rows: [[backend]]} = Postgrex.query!(tx, "SELECT pg_backend_pid()", [])

        send(test_pid, {:save, last_value(results), backend})

        receive do
          :commit -> :committed
          :roll_back -> Postgrex.rollback(tx, :rolled_back)
        end
      end,
      timeout: :infinity
    )
  end

  # A save on a session of its own.
  defp start_save(scratch_opts, statements \\ [@append]) do
    test_pid = self()

    Task.async(fn ->
      {:ok, session} = Postgrex.start_link(scratch_opts)

      run_save(session, statements, test_pid)
    end)
  end

  defp last_value(results) do
    case List.last(results) do
      %Postgrex.Result{rows: [[value]]} -> value
      _no_value -> nil
    end
  end

  defp await_save do
    assert_receive {:save, serial, backend}, 5_000

    {serial, backend}
  end

  # Whether a read named no run while the row kept moving, within the given number of tries.
  defp reads_a_moving_run?(0), do: false

  defp reads_a_moving_run?(tries) do
    case Oplog.serials_in_flight() do
      {_high, _running, nil} -> true
      _same_run -> reads_a_moving_run?(tries - 1)
    end
  end

  setup %{scratch: scratch} do
    route(scratch, fn -> SchemaReconciler.reconcile(DB.reconciliation_context()) end)

    :ok
  end

  test "starts from 0 on a log that has handed out nothing", %{scratch: scratch} do
    assert limit_after(scratch, FinalLimit.new()) == 0
  end

  test "reaches a serial whose save committed", %{scratch: scratch} do
    serial = committed_serial(scratch)

    assert limit_after(scratch, FinalLimit.new()) == serial
  end

  test "stays below a running save until it commits", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    before = committed_serial(scratch)
    state = advance(scratch, FinalLimit.new())

    save = start_save(scratch_opts)
    {serial, _backend} = await_save()

    waiting = advance(scratch, state)

    assert FinalLimit.limit(waiting) == before
    assert FinalLimit.waiting?(waiting)

    send(save.pid, :commit)
    assert {:ok, :committed} = Task.await(save)

    finished = advance(scratch, waiting)

    assert FinalLimit.limit(finished) == serial
    refute FinalLimit.waiting?(finished)
  end

  # Serials commit out of order, so a later save that committed proves nothing about an earlier one.
  test "stays below an earlier save still running when a later one commits", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    before = committed_serial(scratch)
    state = advance(scratch, FinalLimit.new())

    earlier = start_save(scratch_opts)
    {earlier_serial, _backend} = await_save()

    later = start_save(scratch_opts)
    {later_serial, _backend} = await_save()

    assert later_serial > earlier_serial

    send(later.pid, :commit)
    assert {:ok, :committed} = Task.await(later)

    waiting = advance(scratch, state)

    assert FinalLimit.limit(waiting) == before
    assert FinalLimit.waiting?(waiting)

    send(earlier.pid, :commit)
    assert {:ok, :committed} = Task.await(earlier)

    finished = advance(scratch, waiting)

    assert FinalLimit.limit(finished) == later_serial
    refute FinalLimit.waiting?(finished)
  end

  test "doesn't wait for a save that rolled back, and stays at the last entry", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    before = committed_serial(scratch)
    state = advance(scratch, FinalLimit.new())

    save = start_save(scratch_opts)
    {_serial, _backend} = await_save()

    waiting = advance(scratch, state)
    assert FinalLimit.waiting?(waiting)

    send(save.pid, :roll_back)
    assert {:error, :rolled_back} = Task.await(save)

    finished = advance(scratch, waiting)

    assert FinalLimit.limit(finished) == before
    refute FinalLimit.waiting?(finished)
  end

  test "doesn't wait for a save whose connection was killed, and stays at the last entry", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    before = committed_serial(scratch)
    state = advance(scratch, FinalLimit.new())

    save = start_save(scratch_opts)
    {_serial, backend} = await_save()

    waiting = advance(scratch, state)
    assert FinalLimit.waiting?(waiting)

    {:ok, _result} =
      route(scratch, fn -> Connection.query("SELECT pg_terminate_backend($1)", [backend]) end)

    wait_until(fn ->
      settled = advance(scratch, waiting)

      not FinalLimit.waiting?(settled)
    end)

    assert limit_after(scratch, waiting) == before

    Task.shutdown(save, :brutal_kill)
  end

  test "doesn't wait for a save whose only serial was in a savepoint it rolled back", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    before = committed_serial(scratch)

    save =
      start_save(scratch_opts, [
        "SAVEPOINT undone",
        @append,
        "ROLLBACK TO SAVEPOINT undone",
        "SELECT 1"
      ])

    await_save()

    finished = advance(scratch, FinalLimit.new())

    assert FinalLimit.limit(finished) == before
    refute FinalLimit.waiting?(finished)

    send(save.pid, :commit)
    assert {:ok, :committed} = Task.await(save)
  end

  test "waits for a save that took a serial again after rolling a savepoint back", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    save =
      start_save(scratch_opts, [
        "SAVEPOINT undone",
        @append,
        "ROLLBACK TO SAVEPOINT undone",
        @append
      ])

    {serial, _backend} = await_save()

    waiting = advance(scratch, FinalLimit.new())

    assert FinalLimit.limit(waiting) == nil

    send(save.pid, :commit)
    assert {:ok, :committed} = Task.await(save)

    assert limit_after(scratch, waiting) == serial
  end

  test "tells a save from the next one on the same connection", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    test_pid = self()

    saves =
      Task.async(fn ->
        {:ok, session} = Postgrex.start_link(scratch_opts)

        {:ok, :committed} = run_save(session, [@append], test_pid)
        {:ok, :committed} = run_save(session, [@append], test_pid)
      end)

    {first, backend} = await_save()

    waiting = advance(scratch, FinalLimit.new())
    assert FinalLimit.limit(waiting) == nil

    send(saves.pid, :commit)
    {_second, ^backend} = await_save()

    assert limit_after(scratch, waiting) == first

    send(saves.pid, :commit)
    Task.await(saves)
  end

  test "refuses to run inside a transaction", %{scratch: scratch} do
    assert_raise ArgumentError, ~r/inside a transaction/, fn ->
      route(scratch, fn ->
        Connection.transaction(fn -> FinalLimit.advance(FinalLimit.new()) end)
      end)
    end
  end

  test "puts the token renewed on write loss back, and takes the new run as a restart", %{
    scratch: scratch
  } do
    serial = committed_serial(scratch)
    state = advance(scratch, FinalLimit.new())

    {:ok, _result} =
      route(scratch, fn ->
        Connection.query(~s|DELETE FROM "hologram_system"."sync_token_renewed_on_write_loss"|)
      end)

    after_empty = advance(scratch, state)

    assert after_empty == %{state | counted: false}

    moved = advance(scratch, after_empty)

    assert moved.run != state.run
    assert FinalLimit.limit(moved) == serial
  end

  test "fills the view of the token renewed on a dump restore once a restore left it empty", %{
    scratch: scratch
  } do
    serial = committed_serial(scratch)

    {:ok, _result} =
      route(scratch, fn ->
        Connection.query(
          ~s|REFRESH MATERIALIZED VIEW "hologram_system"."sync_token_renewed_on_dump_restore" WITH NO DATA|
        )
      end)

    state = FinalLimit.new()

    assert advance(scratch, %{state | counted: true}) == state
    assert limit_after(scratch, state) == serial
  end

  test "adds no token row while a restore has the table without its index", %{
    scratch: scratch
  } do
    route(scratch, fn ->
      {:ok, _result} =
        Connection.query(
          ~s|DROP INDEX "hologram_system"."sync_token_renewed_on_write_loss_$uidx"|
        )

      {:ok, _result} =
        Connection.query(~s|DELETE FROM "hologram_system"."sync_token_renewed_on_write_loss"|)

      assert Oplog.ensure_sync_token_renewed_on_write_loss() == :no_index

      assert {:ok, %Postgrex.Result{rows: [[0]]}} =
               Connection.query(
                 ~s|SELECT count(*) FROM "hologram_system"."sync_token_renewed_on_write_loss"|
               )
    end)
  end

  test "warns once while the token's index stays missing, and again after it's back", %{
    scratch: scratch
  } do
    drop_index = ~s|DROP INDEX "hologram_system"."sync_token_renewed_on_write_loss_$uidx"|

    create_index =
      ~s|CREATE UNIQUE INDEX "sync_token_renewed_on_write_loss_$uidx" ON "hologram_system"."sync_token_renewed_on_write_loss" ((true))|

    empty = ~s|DELETE FROM "hologram_system"."sync_token_renewed_on_write_loss"|

    run = fn statement ->
      {:ok, _result} = route(scratch, fn -> Connection.query(statement) end)
    end

    warnings = fn log -> length(String.split(log, "has no unique index")) - 1 end

    run.(drop_index)
    run.(empty)

    {state, log} =
      with_log(fn ->
        scratch
        |> advance(FinalLimit.new())
        |> then(&advance(scratch, &1))
        |> then(&advance(scratch, &1))
      end)

    assert warnings.(log) == 1
    assert log =~ ~s(table "sync_token_renewed_on_write_loss" has no unique index)
    assert state.token_index_missing

    run.(create_index)

    # The first round puts the row back, and the next reads it.
    recovered =
      scratch
      |> advance(state)
      |> then(&advance(scratch, &1))

    refute recovered.token_index_missing

    run.(drop_index)
    run.(empty)

    {_state, second_log} = with_log(fn -> advance(scratch, recovered) end)

    assert warnings.(second_log) == 1
  end

  # Every node finding the table empty puts the row back, and the ones after the first find it
  # there.
  test "puts one token row back between sessions finding the table empty at once", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    select_tokens = ~s|SELECT "value" FROM "hologram_system"."sync_token_renewed_on_write_loss"|
    test_pid = self()

    {:ok, _result} =
      route(scratch, fn ->
        Connection.query(~s|DELETE FROM "hologram_system"."sync_token_renewed_on_write_loss"|)
      end)

    first =
      Task.async(fn ->
        {:ok, session} = Postgrex.start_link(scratch_opts)

        Postgrex.transaction(session, fn tx ->
          result =
            Connection.with_connection(tx, &Oplog.ensure_sync_token_renewed_on_write_loss/0)

          %Postgrex.Result{rows: [[token]]} = Postgrex.query!(tx, select_tokens, [])

          send(test_pid, {:put_back, token})

          receive do
            :commit -> result
          end
        end)
      end)

    assert_receive {:put_back, token}, 5_000

    second =
      Task.async(fn ->
        {:ok, session} = Postgrex.start_link(scratch_opts)

        Connection.with_connection(session, &Oplog.ensure_sync_token_renewed_on_write_loss/0)
      end)

    :ok = wait_for_blocked_sessions(scratch_opts, 1)

    send(first.pid, :commit)
    assert Task.await(first) == {:ok, :ok}
    assert Task.await(second) == :ok

    assert {:ok, %Postgrex.Result{rows: [[^token]]}} =
             route(scratch, fn -> Connection.query(select_tokens) end)
  end

  test "keeps the table of the token renewed on write loss unlogged, so a crash empties it", %{
    scratch: scratch
  } do
    statement = """
    SELECT c.relpersistence FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'hologram_system' AND c.relname = 'sync_token_renewed_on_write_loss'
    """

    assert {:ok, %Postgrex.Result{rows: [["u"]]}} =
             route(scratch, fn -> Connection.query(statement) end)
  end

  test "names the server's start time in the run, whatever the session's settings", %{
    scratch: scratch
  } do
    start_time = ~s|SELECT (extract(epoch FROM pg_postmaster_start_time()) * 1000000)::bigint|

    route(scratch, fn ->
      {:ok, %Postgrex.Result{rows: [[started]]}} = Connection.query(start_time)
      {_high, _running, run} = Oplog.serials_in_flight()

      {:ok, _result} = Connection.query("SET TimeZone = 'Asia/Tokyo'")
      {:ok, _result} = Connection.query("SET DateStyle = 'German'")

      assert {_high, _running, ^run} = Oplog.serials_in_flight()
      assert [_sync_tokens_digest, started_text] = String.split(run, "/")
      assert started_text == Integer.to_string(started)
    end)
  end

  test "reads a new run once the log's file is replaced, as restoring a dump does", %{
    scratch: scratch
  } do
    route(scratch, fn ->
      {_high, _running, run} = Oplog.serials_in_flight()

      {:ok, _result} = Connection.query(~s|TRUNCATE "hologram_system"."oplog"|)

      {_high, _running, replaced} = Oplog.serials_in_flight()

      assert Oplog.run_sync_tokens_digest(replaced) != Oplog.run_sync_tokens_digest(run)
    end)
  end

  # A clean restart moves only the start time, so the run names the digest of the sync tokens apart
  # from it. The scratch server can't be restarted here, so this reads the two within one run.
  test "names the run by the digest of the sync tokens and the start time apart", %{
    scratch: scratch
  } do
    route(scratch, fn ->
      {_high, _running, run} = Oplog.serials_in_flight()

      assert Oplog.run_sync_tokens_digest(run) == Oplog.sync_tokens_digest()
    end)
  end

  # Every node finding the same loss rotates it, and the ones after the first find it changed.
  test "rotates the digest of the sync tokens once between nodes finding the same loss", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    sync_tokens_digest = route(scratch, &Oplog.sync_tokens_digest/0)
    test_pid = self()

    first =
      Task.async(fn ->
        {:ok, session} = Postgrex.start_link(scratch_opts)

        Postgrex.transaction(session, fn tx ->
          rotated =
            Connection.with_connection(tx, fn ->
              :ok = Oplog.rotate_sync_tokens_digest(sync_tokens_digest)
              Oplog.sync_tokens_digest()
            end)

          send(test_pid, {:rotated, rotated})

          receive do
            :commit -> :committed
          end
        end)
      end)

    assert_receive {:rotated, rotated}, 5_000

    second =
      Task.async(fn ->
        {:ok, session} = Postgrex.start_link(scratch_opts)

        Connection.with_connection(session, fn ->
          Oplog.rotate_sync_tokens_digest(sync_tokens_digest)
        end)
      end)

    :ok = wait_for_blocked_sessions(scratch_opts, 1)

    send(first.pid, :commit)
    assert {:ok, :committed} = Task.await(first)
    assert Task.await(second) == :ok

    assert route(scratch, &Oplog.sync_tokens_digest/0) == rotated
    refute rotated == sync_tokens_digest
  end

  test "names no run when the two reads were in different ones", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    flipper =
      Task.async(fn ->
        {:ok, session} = Postgrex.start_link(scratch_opts)

        flip_token(session)
      end)

    assert route(scratch, fn -> reads_a_moving_run?(2_000) end)

    send(flipper.pid, :stop)
    Task.await(flipper)
  end

  test "reads the highest serial before the saves running", %{scratch: scratch} do
    reader =
      Task.async(fn ->
        receive do
          :read -> route(scratch, fn -> Oplog.serials_in_flight() end)
        end
      end)

    :erlang.trace(reader.pid, true, [:call])
    :erlang.trace_pattern({Connection, :query, 3}, true, [:local])

    # The pattern is global, so a failed read mustn't leave it tracing other tests' queries.
    try do
      send(reader.pid, :read)
      Task.await(reader)
    after
      :erlang.trace_pattern({Connection, :query, 3}, false, [:local])
    end

    # Trace messages can still be on their way when the reader is done.
    ref = :erlang.trace_delivered(reader.pid)
    assert_receive {:trace_delivered, _pid, ^ref}

    assert_received {:trace, _pid, :call, {Connection, :query, [first | _args]}}
    assert_received {:trace, _pid, :call, {Connection, :query, [second | _args]}}

    assert first =~ "oplog_seq_$seq"
    assert second =~ "pg_locks"
  end

  test "reads no lowest serial in flight while no save runs", %{scratch: scratch} do
    serial = committed_serial(scratch)

    assert {^serial, nil, run} = route(scratch, &Oplog.lowest_serial_in_flight/0)
    assert is_binary(run)
  end

  test "reads the lowest first serial of the running saves, and drops a save once it commits", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    first = start_save(scratch_opts, [@append, @append])
    {first_last, _backend} = await_save()

    second = start_save(scratch_opts)
    {second_serial, _backend} = await_save()

    first_serial = first_last - 1

    assert {^second_serial, ^first_serial, _run} =
             route(scratch, &Oplog.lowest_serial_in_flight/0)

    send(first.pid, :commit)
    assert {:ok, :committed} = Task.await(first)

    assert {^second_serial, ^second_serial, _run} =
             route(scratch, &Oplog.lowest_serial_in_flight/0)

    send(second.pid, :commit)
    assert {:ok, :committed} = Task.await(second)

    assert {^second_serial, nil, _run} = route(scratch, &Oplog.lowest_serial_in_flight/0)
  end

  test "reads the lowest serial in flight as unknown while a save holds only the serial lock", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    holder =
      start_save(scratch_opts, [
        "SELECT pg_advisory_xact_lock_shared(#{Oplog.serial_lock_key()})"
      ])

    await_save()

    assert {_high, :unknown, _run} = route(scratch, &Oplog.lowest_serial_in_flight/0)

    send(holder.pid, :commit)
    assert {:ok, :committed} = Task.await(holder)
  end

  test "reads the highest serial before the lowest serial in flight", %{scratch: scratch} do
    reader =
      Task.async(fn ->
        receive do
          :read -> route(scratch, fn -> Oplog.lowest_serial_in_flight() end)
        end
      end)

    :erlang.trace(reader.pid, true, [:call])
    :erlang.trace_pattern({Connection, :query, 3}, true, [:local])

    # The pattern is global, so a failed read mustn't leave it tracing other tests' queries.
    try do
      send(reader.pid, :read)
      Task.await(reader)
    after
      :erlang.trace_pattern({Connection, :query, 3}, false, [:local])
    end

    # Trace messages can still be on their way when the reader is done.
    ref = :erlang.trace_delivered(reader.pid)
    assert_receive {:trace_delivered, _pid, ^ref}

    assert_received {:trace, _pid, :call, {Connection, :query, [first | _args]}}
    assert_received {:trace, _pid, :call, {Connection, :query, [second | _args]}}

    assert first =~ "oplog_seq_$seq"
    assert second =~ "pg_locks"
  end

  test "starts at the last committed entry while no save runs", %{scratch: scratch} do
    serial = committed_serial(scratch)

    assert {{^serial, _transaction_id, _written_at}, run} =
             route(scratch, &FinalLimit.start_place/0)

    assert is_binary(run)
  end

  # A node started while a save runs can't wait for it to end, which is what the first limit does.
  test "starts below a running save's serial without waiting for it, whatever committed above", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    before = committed_serial(scratch)

    save = start_save(scratch_opts)
    {serial, _backend} = await_save()

    later = committed_serial(scratch)

    assert later > serial
    assert limit_after(scratch, FinalLimit.new()) == nil

    assert {{^before, _transaction_id, _written_at}, _run} =
             route(scratch, &FinalLimit.start_place/0)

    send(save.pid, :commit)
    assert {:ok, :committed} = Task.await(save)

    assert {{^later, _transaction_id, _written_at}, _run} =
             route(scratch, &FinalLimit.start_place/0)
  end

  test "takes no start place while a save holds only the serial lock", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    holder =
      start_save(scratch_opts, [
        "SELECT pg_advisory_xact_lock_shared(#{Oplog.serial_lock_key()})"
      ])

    await_save()

    assert route(scratch, &FinalLimit.start_place/0) == nil

    send(holder.pid, :commit)
    assert {:ok, :committed} = Task.await(holder)
  end

  test "refuses to work out a start place inside a transaction", %{scratch: scratch} do
    assert_raise ArgumentError, ~r/inside a transaction/, fn ->
      route(scratch, fn -> Connection.transaction(fn -> FinalLimit.start_place() end) end)
    end
  end

  test "doesn't wait for a transaction that never touches the log", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    foreign = start_save(scratch_opts, ["SELECT pg_current_xact_id()::text"])
    {_xact_id, _backend} = await_save()

    serial = committed_serial(scratch)

    assert limit_after(scratch, FinalLimit.new()) == serial

    send(foreign.pid, :commit)
    assert {:ok, :committed} = Task.await(foreign)
  end

  test "leaves out the saves of another database", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    other_opts = Keyword.put(scratch_opts, :database, "postgres")
    {:ok, other} = Postgrex.start_link(other_opts)
    test_pid = self()

    holder =
      Task.async(fn ->
        Postgrex.transaction(
          other,
          fn tx ->
            Postgrex.query!(tx, "SELECT pg_advisory_xact_lock_shared($1)", [
              Oplog.serial_lock_key()
            ])

            send(test_pid, :holding)

            receive do
              :release -> :ok
            end
          end,
          timeout: :infinity
        )
      end)

    assert_receive :holding, 5_000

    serial = committed_serial(scratch)

    assert limit_after(scratch, FinalLimit.new()) == serial

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)
  end
end
