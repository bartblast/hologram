defmodule HologramSyncBenchmark.Cases.Backlog do
  @moduledoc false

  # credo:disable-for-this-file Credo.Check.Refactor.IoPuts

  # A backlog of committed writes the dispatcher delivers in one window, while many clients wait.
  #
  # Each round, the dispatcher reads every committed effect it hasn't sent yet, with no limit on how
  # many (`Hologram.DB.Oplog.read_unsent/2`), and hands them to the sessions together. A save still
  # running builds no backlog: the ones committed above it are sent without waiting for it. A window
  # grows when the dispatcher itself falls behind or restarts, or when one save is huge.
  #
  # This case builds one by pausing the dispatcher:
  #
  # 1. The dispatcher is suspended.
  # 2. Writers commit batches for many replicas, then one marked write, which pile up in the log.
  # 3. The dispatcher is resumed. The commits' announcements wait in its mailbox, so it reads at
  #    once, and takes the whole backlog in one round.

  alias Hologram.DB
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.Sync.Dispatcher
  alias Hologram.WriteBatch.Ref
  alias HologramSyncBenchmark.Client
  alias HologramSyncBenchmark.Clients
  alias HologramSyncBenchmark.DB, as: BenchDB
  alias HologramSyncBenchmark.Entities.Card
  alias HologramSyncBenchmark.Measure
  alias HologramSyncBenchmark.Peer
  alias HologramSyncBenchmark.Report
  alias HologramSyncBenchmark.Seeding
  alias HologramSyncBenchmark.Step
  alias HologramSyncBenchmark.Sweep
  alias HologramSyncBenchmark.Writer

  # Effects per batch a replica commits, each a card of its own.
  @batch_size 10

  @default_clients 100

  @default_sizes [30_000, 300_000]

  # How long a delivery may take before the step stops waiting and reports it as unfinished.
  @delivery_limit_ms 120_000

  @ordinary_writes 3

  @page "HologramSyncBenchmark.BoardPage"

  # Cards kept out of the writers' way: the timed writes' markers must not be overwritten.
  @reserved_cards 10

  @writers 8

  @doc """
  Runs the case with the given options, writes its section into the README, and returns :ok.
  """
  @spec run(pid, keyword) :: :ok
  def run(conn, opts) do
    sizes = opts[:backlog_rows] || @default_sizes
    clients = Clients.single_count!(opts[:clients], @default_clients)
    memory_limit = opts[:memory_limit] * 1_073_741_824

    :ok = check_cards!(opts)
    :ok = check_replicas!(opts)
    :ok = Clients.check_limits!(clients, Step.connect_concurrency())
    :ok = Report.check_readme!()
    run_line = Report.run_line(conn)

    {_seeding, nil} = Seeding.board!(conn, Card, opts[:cards])

    {results, stopped} = measure_all(conn, sizes, clients, memory_limit, opts)

    # With nothing measured there's nothing to write, and writing would replace an earlier run's
    # good section with an empty one.
    if results == [] do
      raise "no backlog size was measured: #{inspect(stopped)}"
    end

    figure = figure(results, stopped, opts)
    IO.puts("Backlog: #{figure}")

    Report.write_case!(
      "backlog",
      "A backlog delivered in one window",
      run_line,
      options(clients, opts),
      figure,
      [{"Per backlog size", columns(), Enum.map(results, &row/1)}],
      figure_label: "Whole backlog delivered"
    )
  end

  @doc """
  Commits batches of `@batch_size` effects for the given number of replicas, on the given cards,
  from several writers at once, until they've written at least the given number of effects, and
  returns :ok. Runs on the server node.
  """
  @spec write_backlog(tuple, pos_integer, pos_integer) :: :ok
  def write_backlog(ids, effects, replicas) do
    slice = div(tuple_size(ids) - @reserved_cards, @writers)
    batches = batches_per_writer(effects)

    0..(@writers - 1)
    |> Task.async_stream(&write_batches(ids, &1, slice, batches, replicas),
      max_concurrency: @writers,
      timeout: :infinity
    )
    |> Stream.run()
  end

  @doc """
  Returns the pid of the node's dispatcher. Runs on the server node.
  """
  @spec dispatcher :: pid
  def dispatcher do
    {Dispatcher, pid, _type, _modules} =
      Hologram.Sync.Supervisor
      |> Supervisor.which_children()
      |> List.keyfind(Dispatcher, 0)

    pid
  end

  defp batches_per_writer(effects) do
    div(effects + @writers * @batch_size - 1, @writers * @batch_size)
  end

  # How many replicas wrote: the batches go round them, so with fewer batches some never do.
  defp replicas_written(effects, replicas) do
    min(replicas, @writers * batches_per_writer(effects))
  end

  # Each writer on cards of its own, in ascending order within a batch, so row locks can't
  # deadlock them.
  defp write_batches(ids, writer, slice, batches, replicas) do
    first_card = @reserved_cards + writer * slice

    for batch <- 0..(batches - 1) do
      offset = rem(batch * @batch_size, slice - @batch_size + 1)
      replica = rem(batch * @writers + writer, replicas)
      ref = %{replica_id: replica_id(replica), seq: batch + 1}
      positions = (first_card + offset)..(first_card + offset + @batch_size - 1)

      :ok = Ref.with_ref(ref, fn -> write_batch(ids, positions, batch) end)
    end

    :ok
  end

  # A UUID, as a browser's is.
  defp replica_id(replica) do
    suffix =
      replica
      |> Integer.to_string()
      |> String.pad_leading(12, "0")

    "00000000-0000-4000-8000-" <> suffix
  end

  defp write_batch(ids, positions, batch) do
    DB.transaction(fn ->
      Enum.each(positions, &Writer.update(Card, elem(ids, &1), :title, "b#{batch}"))
    end)
  end

  defp check_cards!(opts) do
    needed = @reserved_cards + @writers * @batch_size

    if opts[:cards] < needed do
      raise ArgumentError, "the backlog case needs at least #{needed} cards"
    end

    :ok
  end

  # A replica's sequence numbers rise in commit order, as a browser's do, which takes one writer
  # per replica. `write_batches/5` gives that only for a multiple of the writers.
  defp check_replicas!(opts) do
    if rem(opts[:replicas], @writers) != 0 do
      raise ArgumentError,
            "--replicas must be a multiple of #{@writers}, so each replica has one writer"
    end

    :ok
  end

  # Numbered apart per size: the cards keep the markers an earlier size wrote, and a client filling
  # them would take one as this size's write arriving before it was made.
  defp measure_all(conn, sizes, clients, memory_limit, opts) do
    Sweep.over_sizes(
      sizes,
      &"Backlog: #{&1} log rows",
      &measure_size(conn, {&1, &2}, clients, memory_limit, opts),
      &summary/1
    )
  end

  # A failure at one size leaves the figures of the ones before it to be written.
  defp measure_size(conn, sized, clients, memory_limit, opts) do
    :ok = BenchDB.truncate_log!(conn)
    :ok = BenchDB.vacuum_analyze!(conn)

    Sweep.with_guarded_peer(memory_limit, &measure(&1, conn, sized, clients, opts))
  catch
    kind, reason -> {:failed, Report.short_reason(kind, reason)}
  end

  defp measure(peer, conn, {size, first_marker}, count, opts) do
    ids = Peer.rpc(peer, Writer, :ids, [Card])
    :ok = Peer.rpc(peer, Writer, :warm_up, [Card, elem(ids, @reserved_cards - 1), :title, "up"])

    clients =
      peer
      |> Clients.base_opts(@page)
      |> Keyword.put(:cookie_path, "/session")
      |> List.duplicate(count)
      |> Clients.start_all()

    try do
      :ok = Clients.fill!(clients, Step.connect_concurrency(), opts[:fill_timeout] * 1_000)

      ordinary_ms = ordinary_write_ms(peer, clients, ids, first_marker)
      backlog = deliver_backlog(peer, conn, {ids, clients}, {size, first_marker}, opts)

      Map.merge(backlog, %{clients: count, ordinary_ms: ordinary_ms})
    after
      Clients.close_all(clients)
    end
  end

  # What a write costs to reach everyone with no backlog, to set the backlog's delivery against.
  defp ordinary_write_ms(peer, clients, ids, first_marker) do
    0..(@ordinary_writes - 1)
    |> Enum.map(fn offset ->
      number = first_marker + offset
      args = [Card, elem(ids, offset), :title, Client.marker(number)]
      committed_at = Peer.rpc(peer, Writer, :update, args)

      Clients.delivery_ms(clients, number, committed_at, @delivery_limit_ms)
    end)
    |> Enum.reject(&is_nil/1)
    |> Measure.percentile(50)
  end

  # The last write's marker goes past the ordinary writes', on a card of its own.
  defp deliver_backlog(peer, conn, {ids, clients}, {size, first_marker}, opts) do
    last_card = @ordinary_writes
    last_number = first_marker + last_card
    dispatcher = Peer.rpc(peer, __MODULE__, :dispatcher, [])

    # Suspended inside the try, since a suspend that timed out can still take effect after it.
    try do
      :ok = :sys.suspend(dispatcher)

      seq_before = Peer.rpc(peer, Oplog, :last_seq, [])

      :ok = Peer.rpc(peer, __MODULE__, :write_backlog, [ids, size, opts[:replicas]])

      args = [Card, elem(ids, last_card), :title, Client.marker(last_number)]
      _committed_at = Peer.rpc(peer, Writer, :update, args)

      # The planner's figures for the log are from when it was empty, and a long-lived log has
      # recent ones, so the backlog is read with the plan a real one would be.
      :ok = analyze_log(conn)

      log_rows = log_rows_above(conn, seq_before)

      :ok = check_held!(clients, last_number)

      rise = Measure.start_memory_peak(peer)
      resumed_at = :os.system_time(:microsecond)
      :ok = :sys.resume(dispatcher)

      backlog_ms = Clients.delivery_ms(clients, last_number, resumed_at, @delivery_limit_ms)
      rise_bytes = Measure.stop_memory_peak(rise)

      :ok = Peer.sync_log(peer)

      %{
        backlog_ms: backlog_ms,
        dispatcher_restarted: Peer.rpc(peer, __MODULE__, :dispatcher, []) != dispatcher,
        heap_kills: Measure.heap_kills(peer.log_path),
        log_rows: log_rows,
        replicas: replicas_written(size, opts[:replicas]),
        rise_bytes: rise_bytes,
        session_cuts: Measure.session_cuts(peer.log_path),
        streams_lost: Enum.count(clients, &Client.failed?/1)
      }
    after
      # Resumed whatever happened, so it isn't left suspended while the clients close.
      ensure_resumed(dispatcher)
    end
  end

  # Resuming a dispatcher that already runs changes nothing. One that's gone has nothing to resume,
  # and mustn't hide the failure that brought the step here.
  defp ensure_resumed(dispatcher) do
    :sys.resume(dispatcher)
  catch
    :exit, _reason -> :ok
  end

  # A client that has the last write already was sent it by a dispatcher that wasn't suspended, like
  # one started in its place, so the time measured wouldn't be the backlog's. One started too late to
  # have sent it by now is caught by the resume, which exits when the suspended one is gone.
  defp check_held!(clients, last_number) do
    if Enum.any?(clients, &Client.has_marker?(&1, last_number)) do
      raise "a client got the backlog's last write before the dispatcher was resumed"
    end

    :ok
  end

  defp analyze_log(conn) do
    Postgrex.query!(conn, ~s|ANALYZE "#{Mapper.system_schema()}"."oplog"|, [], timeout: :infinity)

    :ok
  end

  defp log_rows_above(conn, seq) do
    %{rows: [[count]]} =
      Postgrex.query!(
        conn,
        ~s|SELECT count(*) FROM "#{Mapper.system_schema()}"."oplog" WHERE "seq" > $1|,
        [seq],
        timeout: :infinity
      )

    count
  end

  defp options(clients, opts) do
    [
      "#{opts[:cards]} cards read with a bare `allow :read`, #{clients} anonymous clients " <>
        "connected",
      "#{@writers} writers commit batches of #{@batch_size} effects for up to " <>
        "#{opts[:replicas]} replicas while the dispatcher is suspended, then it's resumed",
      "each size runs on a fresh log and a fresh server node",
      "a delivery is waited on for at most #{div(@delivery_limit_ms, 1_000)} s, and a dash means " <>
        "it didn't reach every client in that time, or a client lost its stream first",
      "a run stops when the server node's memory passes #{opts[:memory_limit]} GB"
    ]
  end

  defp figure(results, stopped, opts) do
    last = List.last(results)

    text =
      "#{Report.cell(last.backlog_ms)} ms to the last client with #{last.log_rows} log rows, " <>
        "the server node's memory rising by #{Report.cell(last.rise_bytes / 1_048_576)} MB"

    case stopped do
      nil ->
        text

      %{reason: :memory, size: size} ->
        "#{text} (#{size} log rows stopped at the #{opts[:memory_limit]} GB memory limit)"

      %{reason: message, size: size} ->
        "#{text} (#{size} log rows failed: #{message})"
    end
  end

  defp summary(result) do
    "  #{result.log_rows} log rows from #{result.replicas} replicas, ordinary write " <>
      "#{Report.cell(result.ordinary_ms)} ms, whole backlog #{Report.cell(result.backlog_ms)} ms, " <>
      "memory rise #{Report.cell(result.rise_bytes / 1_048_576)} MB, " <>
      "#{result.streams_lost} streams lost, #{result.heap_kills} heap kills, " <>
      "#{result.session_cuts} sessions cut, dispatcher restarted: #{result.dispatcher_restarted}"
  end

  defp columns do
    [
      "Log rows",
      "Replicas",
      "Clients",
      "Ordinary write ms",
      "Whole backlog ms",
      "Memory rise MB",
      "Streams lost",
      "Heap kills",
      "Sessions cut",
      "Dispatcher restarted"
    ]
  end

  defp row(result) do
    [
      result.log_rows,
      result.replicas,
      result.clients,
      result.ordinary_ms,
      result.backlog_ms,
      result.rise_bytes / 1_048_576,
      result.streams_lost,
      result.heap_kills,
      result.session_cuts,
      if(result.dispatcher_restarted, do: "yes", else: "no")
    ]
  end
end
