defmodule HologramSyncTests.Consistency.Run do
  @moduledoc false

  # One randomized run of a plan: the data written first, then the writers' transactions, the
  # clients' schedules and the paired writes all at once, then every client connected again, its
  # write batches answered, and the five checks. Answers what each check found, with what the report
  # needs to explain it.
  #
  # Every write batch the server lands joins the history the way a writer's transaction does, from
  # the hook the run installs in the write path for as long as it runs.
  #
  # The run traps exits while it goes, so a client, writer or schedule that crashes is a failure in
  # the report, with the seed and the trace, rather than one that takes the test down without them.

  import HologramSyncTests.Helpers, only: [create!: 2, read_seq: 0, truncate_tables: 0]

  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Oplog
  alias Hologram.Entity.Model, as: EntityModel
  alias Hologram.Sync.Catchup
  alias Hologram.Sync.Cursor
  alias Hologram.Sync.Sessions
  alias HologramSyncTests.Consistency.Checks
  alias HologramSyncTests.Consistency.Client
  alias HologramSyncTests.Consistency.History
  alias HologramSyncTests.Consistency.Model
  alias HologramSyncTests.Consistency.Plan
  alias HologramSyncTests.Consistency.Writer
  alias HologramSyncTests.Entities.Tag

  # How long every client has to converge once the writes stop, how long the server has to read
  # the last commit off the log and its sessions to tell their clients, and how long the stores
  # must then stay as they are for a late frame moving one away to be seen.
  @converge_ms 20_000

  # The app env key of the write path's hook that runs as a batch's last step before its commit.
  @hook_key :__write_batch_before_commit__
  @read_ms 10_000
  @quiet_ms 500

  # How long a client has to close its stream when the run stops it.
  @stop_ms 5_000

  @typedoc """
  What a run found: the differences check 1 left in each client's store, the records check 2
  flagged, the rows check 3 found missing below a final limit, the landings check 4 and the batches
  check 5 found, the clients' failures and the run's own, and the clients whose gap outgrew a
  replay and who weren't told to start over - with the history and each client's batches, events
  and records for the report.
  """
  @type outcome :: %{
          batches: list(map),
          below_final: list(map),
          clients: list(map),
          differences: list(map),
          failures: list(map),
          history: %{aborted: list(map), entries: list(map)},
          landings: list(map),
          leaks: list(map),
          missed_resyncs: list(String.t())
        }

  @doc """
  Runs the given plan against the app served at the given base URL and answers what it found.
  Stops every client it started before it returns.
  """
  @spec run(Plan.t(), String.t()) :: outcome
  def run(plan, base_url) do
    trapping = Process.flag(:trap_exit, true)
    {:ok, history} = History.start_link()
    Application.put_env(:hologram, @hook_key, Writer.batch_hook(history))

    try do
      run_with(plan, base_url, history)
    after
      # The hook first, so a batch landing late finds none rather than a history gone.
      Application.delete_env(:hologram, @hook_key)
      Agent.stop(history)
      Process.flag(:trap_exit, trapping)
    end
  end

  defp run_with(plan, base_url, history) do
    warm_up_log()
    truncate_tables()

    {:committed, _seed} = Writer.commit(history, :seed, writes(plan.seed_ops, [0]))

    clients = Enum.map(plan.clients, &start_client(&1, base_url, history))

    try do
      Enum.each(clients, &guarded(fn -> Client.connect(&1.pid) end))

      # The first connect loads each page, which gives the client its replica id: a client dying
      # later still has its batches told apart from those no client sealed.
      {connected, _unknown} = fetch_batches(clients)

      crashes = run_writers_and_schedules(plan, history, connected)

      Enum.each(connected, &guarded(fn -> Client.connect(&1.pid) end))
      await_settled(connected)

      {settled, unknown} = fetch_batches(connected)

      outcome(settled, history, crashes, unknown)
    after
      Enum.each(clients, &stop_client/1)
    end
  end

  # The writers, the schedules and the paired writes run at once. A schedule waiting for the
  # writers is told once they've all returned. Answers what crashed, or what a schedule had to give
  # up on.
  defp run_writers_and_schedules(plan, history, clients) do
    schedules =
      Enum.map(clients, fn client -> {client.name, Task.async(fn -> run_schedule(client) end)} end)

    pairs = {"paired writes", Task.async(fn -> run_pairs(plan.pairs, clients) end)}

    writers =
      Enum.map(plan.writers, fn writer ->
        {writer.name, Task.async(fn -> run_writer(writer, history) end)}
      end)

    writer_crashes = await_tasks(writers)

    Enum.each(schedules, fn {_name, task} -> send(task.pid, :writers_done) end)

    writer_crashes ++ await_tasks([pairs | schedules])
  end

  defp await_tasks(named_tasks) do
    Enum.flat_map(named_tasks, fn {name, task} ->
      case Task.yield(task, :infinity) do
        {:ok, :ok} ->
          []

        {:ok, {:gave_up, step}} ->
          [%{client: name, failure: "gave up waiting at #{inspect(step)}"}]

        {:exit, reason} ->
          [%{client: name, failure: "crashed: #{inspect(reason)}"}]
      end
    end)
  end

  defp run_writer(writer, history) do
    Enum.each(writer.transactions, fn transaction ->
      Writer.commit(history, writer.name, writes(transaction.ops, transaction.holds))
    end)
  end

  defp writes(ops, holds) do
    ops
    |> Enum.zip(Stream.concat(holds, Stream.repeatedly(fn -> 0 end)))
    |> Enum.map(fn {op, hold_ms} ->
      {Plan.describe(op), fn -> Plan.apply_op(op) end, hold_ms}
    end)
  end

  defp run_schedule(client) do
    Enum.reduce_while(client.schedule, :ok, fn step, :ok ->
      case run_step(step, client.pid) do
        :ok -> {:cont, :ok}
        :timeout -> {:halt, {:gave_up, step}}
      end
    end)
  end

  defp run_step({:wait, ms}, _pid), do: Process.sleep(ms)

  defp run_step(:cut, pid), do: Client.cut(pid)

  defp run_step(:connect, pid), do: Client.connect(pid)

  defp run_step(:reload, pid), do: Client.reload(pid)

  defp run_step({:write, specs}, pid) do
    Client.write(pid, specs)

    :ok
  end

  defp run_step({:write_cut, specs}, pid) do
    Client.write(pid, specs, cut: true)

    :ok
  end

  defp run_step(:connect_cut_mid_fill, pid) do
    Client.connect(pid, cut_when: &match?([%{frame: "sync_deltas"} | _events], &1))
  end

  defp run_step(:await_synced, pid), do: await(fn -> Client.complete?(pid) end, @converge_ms)

  defp run_step(:await_writers, _pid) do
    receive do
      :writers_done -> :ok
    end
  end

  # Each pair's writes start from two tasks at once, so they reach the two tabs as close together as
  # the run can make them. Gives up as a schedule does.
  defp run_pairs(pairs, clients) do
    pids = Enum.map(pairs.clients, fn name -> Enum.find(clients, &(&1.name == name)).pid end)

    Enum.reduce_while(pairs.schedule, :ok, fn step, :ok ->
      case run_pair_step(step, pids) do
        :ok -> {:cont, :ok}
        :timeout -> {:halt, {:gave_up, step}}
      end
    end)
  end

  defp run_pair_step(:await_synced, [pid_a, pid_b]) do
    with :ok <- run_step(:await_synced, pid_a), do: run_step(:await_synced, pid_b)
  end

  defp run_pair_step({:wait, ms}, _pids), do: Process.sleep(ms)

  defp run_pair_step({:write_pair, type, id, value_a, value_b}, [pid_a, pid_b]) do
    write_pair([{pid_a, value_a}, {pid_b, value_b}], type, id)
  end

  defp write_pair(writes, type, id) do
    writes
    |> Enum.map(fn {pid, value} ->
      Task.async(fn -> Client.write(pid, [{type, id, value}]) end)
    end)
    |> Task.await_many()

    :ok
  end

  # Every client's batches answered, or the time to converge gone - a batch left without an answer
  # is check 5's to tell. A client that died counts as done: its calls exit.
  defp await_settled(clients) do
    await(
      fn -> Enum.all?(clients, &(guarded(fn -> Client.settled?(&1.pid) end) != false)) end,
      @converge_ms
    )
  end

  # Each client with the batches it sealed, and the replica ids of those that couldn't tell - one
  # that died keeps what it told the last time, its replica id among it.
  defp fetch_batches(clients) do
    Enum.map_reduce(clients, MapSet.new(), fn client, unknown ->
      case guarded(fn -> Client.batches(client.pid) end) do
        :dead -> {client, MapSet.put(unknown, client.batches.replica_id)}
        batches -> {%{client | batches: batches}, unknown}
      end
    end)
  end

  # The server's records of the clients' batches, the status read as the answer's atom.
  defp batch_records(clients) do
    replica_ids =
      for %{batches: %{replica_id: replica_id}} <- clients,
          replica_id != nil,
          do: Codec.encode(replica_id, :uuid)

    {:ok, %{rows: rows}} =
      Connection.query(
        ~s|SELECT "id", "replica_id", "seq", "status"::text | <>
          ~s|FROM "hologram_system"."write_batch" WHERE "replica_id" = ANY($1)|,
        [replica_ids]
      )

    Enum.map(rows, fn [id, replica_id, seq, status] ->
      %{
        batch_id: Codec.decode(id, :id),
        replica_id: Codec.decode(replica_id, :uuid),
        seq: seq,
        status: record_status(status)
      }
    end)
  end

  # Spelled out, as the client's answers are atoms no module may have loaded yet.
  defp record_status("confirmed"), do: :confirmed
  defp record_status("rejected"), do: :rejected
  defp record_status(nil), do: nil

  # A batch of a client that couldn't tell its batches is left out of check 5 - the client is a
  # failure already - rather than taken for a batch no client sealed.
  defp batch_problems(clients, entries, unknown) do
    client_batches =
      Enum.map(clients, fn client ->
        %{
          batches: client.batches.batches,
          client: client.name,
          replica_id: client.batches.replica_id
        }
      end)

    known_entries =
      Enum.reject(entries, fn
        %{batch: {replica_id, _seq}} -> MapSet.member?(unknown, replica_id)
        _writer_entry -> false
      end)

    client_batches
    |> Enum.reject(&MapSet.member?(unknown, &1.replica_id))
    |> Checks.batches(known_entries, batch_records(clients))
  end

  defp outcome(clients, history, crashes, unknown) do
    entries = History.entries(history)
    aborted = History.aborted(history)
    converged = Enum.map(clients, &guarded(fn -> converge(&1) end))

    read_failures =
      case await_log_read(entries) do
        :ok ->
          []

        :timeout ->
          [%{client: "the run", failure: "the server never read the last commit off the log"}]
      end

    Enum.each(Sessions.list(), &session_barrier(elem(&1, 0)))
    Process.sleep(@quiet_ms)

    settled =
      clients
      |> Enum.zip(converged)
      |> Enum.map(fn
        {client, :dead} -> {:dead, client}
        {_client, converged_client} -> guarded(fn -> settle(converged_client, entries) end)
      end)

    {reports, dead} = split_dead(clients, settled)

    %{
      batches: batch_problems(clients, entries, unknown),
      below_final:
        for(
          report <- reports,
          problem <- report.below_final,
          do: Map.put(problem, :client, report.name)
        ),
      clients: reports ++ dead,
      differences:
        for(
          report <- reports,
          difference <- report.differences,
          do: %{client: report.name, difference: difference}
        ),
      failures:
        crashes ++
          unexpected_aborts(aborted) ++
          read_failures ++
          Enum.map(
            dead,
            &%{client: &1.name, failure: dead_failure(&1.pid)}
          ) ++
          unread_batches(reports, unknown) ++
          for(
            report <- reports,
            %{kind: :failure} = failure <- report.events,
            do: Map.put(failure, :client, report.name)
          ),
      history: %{aborted: aborted, entries: entries},
      landings:
        for(
          report <- reports,
          landing <- report.landings,
          do: Map.put(landing, :client, report.name)
        ),
      leaks:
        for(report <- reports, leak <- report.leaks, do: Map.put(leak, :client, report.name)),
      missed_resyncs: for(report <- reports, missed_resync?(report), do: report.name)
    }
  end

  # A transaction rolled back for a conflict its operations met is part of a run. One rolled back for
  # anything else - an operation failing another way, a lost connection among them, or the lock, the
  # state read or the commit failing after them - isn't, and the workload it left out would go
  # unseen.
  defp unexpected_aborts(aborted) do
    for entry <- aborted, not (entry.stage == :ops and Plan.conflict?(entry.error)) do
      %{client: entry.writer, failure: "rolled back (#{entry.stage}): #{inspect(entry.reason)}"}
    end
  end

  # A client that died has its calls exit here, which the run takes as the client having crashed.
  defp guarded(fun) do
    fun.()
  catch
    :exit, _reason -> :dead
  end

  defp split_dead(clients, settled) do
    clients
    |> Enum.zip(settled)
    |> Enum.reduce({[], []}, fn
      {client, :dead}, {reports, dead} -> {reports, [client | dead]}
      {client, {:dead, _client}}, {reports, dead} -> {reports, [client | dead]}
      {_client, report}, {reports, dead} -> {[report | reports], dead}
    end)
    |> then(fn {reports, dead} -> {Enum.reverse(reports), Enum.reverse(dead)} end)
  end

  # A client that came back after failing to tell its batches had them left out of check 5, so it
  # counts as a failure of its own. One that stayed dead is a failure already.
  defp unread_batches(reports, unknown) do
    for %{batches: %{replica_id: replica_id}} = report <- reports,
        replica_id != nil,
        MapSet.member?(unknown, replica_id) do
      %{client: report.name, failure: "stopped answering when its batches were read"}
    end
  end

  # A client still alive stopped answering - stuck in a callback - and one that died says why.
  defp dead_failure(pid) do
    if Process.alive?(pid),
      do: "stopped answering calls",
      else: "crashed: #{inspect(crash_reason(pid))}"
  end

  # Why a linked client died, from the exit signal the run trapped.
  defp crash_reason(pid) do
    receive do
      {:EXIT, ^pid, reason} -> reason
    after
      0 -> :unknown
    end
  end

  defp converge(client) do
    case Checks.await_converged(client.pid, client.user_id, @converge_ms) do
      :ok -> {client, []}
      {:error, differences} -> {client, differences}
    end
  end

  # Once the server has read every commit off the log and the quiet period passed, a store that
  # converged has to still hold the same, still complete, and the records are all in. A store that
  # never converged has its differences told once, as the first poll left them.
  defp settle({client, first_differences}, entries) do
    expected = Model.expected(Model.snapshot(), client.user_id)

    {complete?, store} = Client.view(client.pid)
    settled = Checks.diff(store, expected)
    incomplete = if complete?, do: [], else: [:incomplete]
    records = Client.records(client.pid)
    landings = Client.landings(client.pid)
    {views, final_seq} = Client.final_views(client.pid)

    differences =
      if first_differences == [],
        do: Enum.map(incomplete ++ settled, &{:after_quiet, &1}),
        else: first_differences

    %{
      client
      | below_final: Checks.below_final(views, entries, client.user_id, final_seq),
        differences: differences,
        events: Client.events(client.pid),
        landings: Checks.landings(landings, entries),
        leaks: Checks.leaks(records, entries, client.user_id),
        records: records
    }
  end

  # The server has routed every commit once the dispatcher's read edge reaches the last serial a
  # commit's log entries hold: the edge is the last entry it read.
  defp await_log_read(entries) do
    seqs =
      entries
      |> Enum.map(& &1.max_seq)
      |> Enum.reject(&is_nil/1)

    case seqs do
      [] -> :ok
      seqs -> await(fn -> read_seq() >= Enum.max(seqs) end, @read_ms)
    end
  end

  # Every batch routed is in a session's mailbox once the read edge passes the last commit. A
  # system message is handled after the callback running and every message ahead of it, so once a
  # session answers one it has told its client all it was given. A session gone, or one still
  # waiting on its client past the timeout, is left to the quiet period - its late frames carry the
  # final state, so they can only show a problem, never cause one.
  defp session_barrier(pid) do
    :sys.get_state(pid, @read_ms)
  catch
    :exit, _reason -> :ok
  end

  # A client away until the writers were done has to have been told to start over when its gap
  # outgrew a replay - counted from the place it came back with, in the log as it stands. The
  # server checks the place's log, rebuild, rules and types before the gap, so a start over for any
  # reason answers it.
  @doc false
  # The client's return is the first connect after its cut: nothing reconnects it while it's away,
  # and a reconnect of its own, or the run's last connect, comes later, from a later place. What
  # answers the return comes on a connection from the same place - the return's own, or one after
  # a stream that ended before the start over was written.
  @spec missed_resync?(%{events: list(map), schedule: list}) :: boolean
  def missed_resync?(report) do
    with true <- :await_writers in report.schedule,
         {connect, after_return} <- return(report.events) do
      gap_too_large?(connect) and
        resync_reasons(after_return, connect.cursor) == []
    else
      _no_return -> false
    end
  end

  defp return(events) do
    cut_at =
      events
      |> Enum.with_index()
      |> Enum.filter(fn {event, _index} -> cut?(event) end)
      |> List.last()

    with {_cut, index} <- cut_at,
         {_closed, [connect | rest]} <- split_at_connect(Enum.drop(events, index + 1)) do
      {connect, rest}
    else
      _no_return -> nil
    end
  end

  defp split_at_connect(events), do: Enum.split_while(events, &(&1.kind != :connect))

  defp cut?(event), do: event.kind == :closed and event.cause == :cut

  defp gap_too_large?(%{cursor: cursor}) when is_binary(cursor) do
    case Cursor.decode(cursor) do
      {:ok, {seq, _tx, _at}, _sync_tokens_digest, _policy_digest, _types_digest, _rebuild_seq} ->
        limit = Catchup.gap_limit()
        {count, _other_model?} = Oplog.count_after(seq, limit + 1, EntityModel.digest())

        count > limit

      _no_place ->
        false
    end
  end

  defp gap_too_large?(_no_place), do: false

  # The start overs told on connections from the given place, the first of them already open.
  defp resync_reasons(events, cursor) do
    events
    |> Enum.reduce({cursor, []}, fn
      %{kind: :connect, cursor: from}, {_current, reasons} -> {from, reasons}
      %{frame: "sync_resync", reason: reason}, {^cursor, reasons} -> {cursor, [reason | reasons]}
      _event, acc -> acc
    end)
    |> elem(1)
  end

  # A save left running anywhere on the database server holds the final limit below its serial, and
  # with it every place a session reaches and every number a client is shown - the run would then
  # fail on what that save held back rather than on what it checks. So the log gets a change first,
  # and the run starts once the dispatcher has read past it. The row goes with the truncate after;
  # the change stays in the log.
  #
  # The row's own number, read as stored, rather than the last serial handed out: a save that took
  # one after it and rolled back leaves no entry for the dispatcher to reach.
  defp warm_up_log do
    # Picked by its id: a run stopped before the truncate leaves its own warm-up row behind.
    warm_up = create!(Tag, name: "warm-up")

    %{rows: [[serial]]} =
      DB.sql!(
        ~s(SELECT "server_created_seq" FROM "hologram_data"."#{DB.table_name(Tag)}" WHERE "id" = $1),
        [warm_up.id]
      )

    if await(fn -> read_seq() >= serial end, @read_ms) == :timeout do
      raise "a save elsewhere on the database server kept running for #{@read_ms} ms, " <>
              "so the final limit stayed below the run's first change"
    end
  end

  defp start_client(planned, base_url, history) do
    {:ok, pid} =
      Client.start_link(base_url: base_url, history: history, user_id: planned.user_id)

    Map.merge(planned, %{
      batches: %{batches: [], replica_id: nil},
      below_final: [],
      differences: [],
      events: [],
      landings: [],
      leaks: [],
      pid: pid,
      records: []
    })
  end

  # Every client is stopped, whatever the others do: one that died meanwhile, or one stuck in a
  # callback - a connect whose request the server never answers - is killed rather than waited on.
  defp stop_client(client) do
    Client.stop(client.pid, @stop_ms)
  catch
    :exit, _reason ->
      # Unlinked first, so its exit signal can't reach this process once it no longer traps exits.
      Process.unlink(client.pid)
      Process.exit(client.pid, :kill)
  end

  defp await(condition, timeout_ms) do
    await_until(condition, System.monotonic_time(:millisecond) + timeout_ms)
  end

  defp await_until(condition, deadline) do
    cond do
      condition.() ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        :timeout

      true ->
        Process.sleep(20)
        await_until(condition, deadline)
    end
  end
end
