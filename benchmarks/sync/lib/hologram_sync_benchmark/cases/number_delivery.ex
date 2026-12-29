defmodule HologramSyncBenchmark.Cases.NumberDelivery do
  @moduledoc false

  # credo:disable-for-this-file Credo.Check.Refactor.IoPuts

  # What the server sequence numbers add to the time a write takes to reach the clients, whether a
  # transaction outside Hologram holds the numbers back, how long a long save does, and what the
  # frames sent for the numbers alone cost. Clients sit on the board while a few writers update cards
  # at a steady rate.
  #
  # Before the dispatcher reads and sends new writes, it works out how far the numbers are final, the
  # final limit, so that time comes on top of every frame. Each of those rounds is timed by tracing
  # `FinalLimit.advance/1` in the dispatcher. A frame waits for its own round, and a write that
  # commits while a round is under way can need the next one too before its number is final. So the
  # case takes twice the p99 of a round for what the numbers add, and the target is under 5 ms
  # (#1784).
  #
  # The phases alternate in pairs (see `Paired`): the plain load, and the same load while a
  # connection of the driver's own holds a transaction open that wrote to a table Hologram doesn't
  # know. That transaction opens before the phase's first write and ends once every client was told
  # that every number of the phase is final, or after a wait that gives up on it, so a number held
  # back by it shows as one that became final only after it ended.
  #
  # After the pairs come the long saves: a transaction on the server node creates a card and stays
  # open under the same load. It took its number before the load's writes took theirs, so none of
  # those is final until it ends. Last come writes to rows no client may read. The board's clients
  # see every card write, whose own frame nearly always carries its number, so only these writes show
  # what a client is sent for the numbers alone. #1784 sets no target for the wait under a long save,
  # nor for the traffic, so both are only recorded.

  alias Hologram.DB
  alias Hologram.DB.Config
  alias Hologram.DB.Instance
  alias Hologram.DB.Mapper
  alias Hologram.Sync.FinalLimit
  alias HologramSyncBenchmark.Cases.ReadCost
  alias HologramSyncBenchmark.Client
  alias HologramSyncBenchmark.Clients
  alias HologramSyncBenchmark.Entities.Card
  alias HologramSyncBenchmark.Entities.Doc
  alias HologramSyncBenchmark.Measure
  alias HologramSyncBenchmark.Paired
  alias HologramSyncBenchmark.Peer
  alias HologramSyncBenchmark.ProcessCost
  alias HologramSyncBenchmark.Report
  alias HologramSyncBenchmark.Seed
  alias HologramSyncBenchmark.Seeding
  alias HologramSyncBenchmark.Step
  alias HologramSyncBenchmark.Writer

  @board_page "HologramSyncBenchmark.BoardPage"

  # How long the rounds run back to back for their CPU time.
  @cpu_slice_ms 2_000

  @default_clients 10

  # A marker has 7 digits.
  @max_writes 9_999_999

  # The fewest pairs left for a verdict on the outside write, a floor picked by hand: the fewer the
  # pairs, the wider the interval and the easier it includes 0.
  @min_pairs 5

  # The fewest rounds a p99 is judged on.
  @min_rounds 1_000

  # The mean CPU time of a round above which a slow p99 isn't blamed on the machine's load: twice it
  # is over the target by itself.
  @over_cpu_ms 2.5

  @outside_application_name "bench_outside_write"

  # A second when the server's processes waited for a core at most this long per CPU time counts
  # as quiet.
  @quiet_wait_ratio 0.25

  # Not the schema of the entity tables, where a server node refuses to boot with a table it doesn't
  # know.
  @schema "bench_number_delivery"

  @settle_poll_ms 50

  # How long after a phase's last write its numbers may take to be final in every client. Waited
  # twice at most: with the outside transaction still open, then with it ended.
  @settle_timeout_ms 10_000

  # The most the numbers may add to a frame's time.
  @target_ms 5

  @variants [:plain, :outside]

  # How long the writes no client may read go on for.
  @hidden_seconds 10

  # How long a long save stays open.
  @save_seconds 10

  # The length of the uncounted phases before the first pair.
  @warm_up_seconds 5

  @window_ms 1_000

  @type round :: %{ms: float, started_at: integer}

  @type save_times :: %{committed_at: integer, ending_at: integer, opened_at: integer}

  @doc """
  Creates a card with the given position and title in a transaction that stays open until this
  process is sent `:end_long_save`, and returns when the card was written, when the transaction was
  told to end and when its commit returned, as `:os.system_time(:microsecond)`. Runs on the server
  node.

  The given process is sent `{:long_save_open, pid}` with this process once the card is written.
  """
  @spec hold_save!(pid, non_neg_integer, String.t()) :: save_times
  def hold_save!(caller, position, title) do
    {:ok, times} =
      DB.transaction(
        fn ->
          [position: position, title: title]
          |> Card.new()
          |> DB.create!()

          opened_at = :os.system_time(:microsecond)
          send(caller, {:long_save_open, self()})

          receive do
            # Read before the commit, so a number the commit let go is later.
            :end_long_save ->
              {:ok, %{ending_at: :os.system_time(:microsecond), opened_at: opened_at}}
          end
        end,
        timeout: :infinity
      )

    Map.put(times, :committed_at, :os.system_time(:microsecond))
  end

  @doc """
  Runs the number delivery case with the given options, writes its section into the README, and
  returns :ok.
  """
  @spec run(pid, keyword) :: :ok
  def run(conn, opts) do
    # Started before the seeding, so a machine it can't run on fails at once.
    process_cost = ProcessCost.start!()
    count = Clients.single_count!(opts[:clients], @default_clients)

    :ok = check_options!(opts)
    :ok = Clients.check_limits!(count, Step.connect_concurrency())
    :ok = Report.check_readme!()
    run_line = Report.run_line(conn)

    # The log is kept, since the clients read the cards' numbers, which come from it.
    table =
      Seeding.seed_keeping_log!(conn, fn peer ->
        :ok = Peer.rpc(peer, Seed, :cards, [Card, opts[:cards]])

        # A doc for each write no client may read. Only the project's one member reads them, and the
        # clients aren't signed in.
        {[_user_id], _project_id} =
          Peer.rpc(peer, Seed, :project, [1, opts[:delivery_rate] * @hidden_seconds])

        Seeding.table_name(peer, Card)
      end)

    :ok = Seeding.check_rows!(conn, table, opts[:cards])
    create_schema!(conn)

    {pairs, long_saves, hidden, round_cpu_ms} =
      try do
        Peer.with_peer(&measure(conn, &1, process_cost, count, opts))
      after
        drop_schema!(conn)
      end

    write_section!(pairs, long_saves, hidden, round_cpu_ms, count, run_line, opts)
    ProcessCost.stop(process_cost)
  end

  @doc """
  Works the final limit out over and over for the given milliseconds and returns how many times it
  did. Runs on the server node.

  Each round starts from a limit that knows of nothing, so with no save running it makes every read
  a round after a write makes.
  """
  @spec run_rounds(pos_integer) :: pos_integer
  def run_rounds(duration_ms) do
    run_rounds_until(System.monotonic_time(:millisecond) + duration_ms, 0)
  end

  @doc """
  Starts timing every round of the final limit the node's dispatcher runs, and returns the process
  that does, for `take_rounds!/1`. Runs on the server node, and lasts until `stop_tracer!/1`.
  """
  @spec start_tracer! :: pid
  def start_tracer! do
    caller = self()

    # Not linked, since the call that starts it ends right after.
    {tracer, ref} =
      spawn_monitor(fn ->
        dispatcher = dispatcher!()

        # An exception ends a round too.
        match_spec = [{:_, [], [{:exception_trace}]}]
        1 = :erlang.trace_pattern({FinalLimit, :advance, 1}, match_spec, [:local])

        # The times are taken in the dispatcher, so what this process waits for a core isn't in them.
        flags = [:arity, :call, :monotonic_timestamp, {:tracer, self()}]
        1 = :erlang.trace(dispatcher, true, flags)

        send(caller, {:tracing, self()})
        trace_rounds(dispatcher, nil, [], nil)
      end)

    receive do
      {:tracing, ^tracer} ->
        Process.demonitor(ref, [:flush])
        tracer

      {:DOWN, ^ref, :process, ^tracer, reason} ->
        raise "the dispatcher can't be traced: #{inspect(reason)}"
    end
  end

  @doc """
  Stops the given tracer and returns :ok. Runs on the server node.
  """
  @spec stop_tracer!(pid) :: :ok
  def stop_tracer!(tracer) do
    ref = Process.monitor(tracer)
    send(tracer, :stop)

    receive do
      {:DOWN, ^ref, :process, ^tracer, :normal} -> :ok
      {:DOWN, ^ref, :process, ^tracer, reason} -> raise "the tracer died: #{inspect(reason)}"
    end
  end

  @doc """
  Returns the rounds that ended since the last call, oldest first: how long each took and when it
  started, as `:os.system_time(:microsecond)`, the clock the writes and the clients read. Runs on the
  server node.
  """
  @spec take_rounds!(pid) :: [round]
  def take_rounds!(tracer) do
    ref = Process.monitor(tracer)
    send(tracer, {:take, self(), ref})

    receive do
      {^ref, rounds} ->
        Process.demonitor(ref, [:flush])

        # The trace tells the time by the monotonic clock.
        offset_ns = :os.system_time(:nanosecond) - System.monotonic_time(:nanosecond)

        Enum.map(rounds, fn {started_ns, ended_ns} ->
          %{
            ms: (ended_ns - started_ns) / 1_000_000,
            started_at: div(started_ns + offset_ns, 1_000)
          }
        end)

      {:DOWN, ^ref, :process, ^tracer, reason} ->
        raise "the tracer died: #{inspect(reason)}"
    end
  end

  defp check_options!(opts) do
    # The dispatcher reads a row as it is by then, so a card written twice in a short time can reach
    # the clients with the second write only, and the first would never arrive.
    if opts[:cards] < opts[:delivery_rate] * max(opts[:delivery_phase], @save_seconds) do
      raise ArgumentError,
            "--cards must be at least the writes of a phase and of the #{@save_seconds} s of a " <>
              "long save, a card for each"
    end

    writes = pairs_writes(opts) + opts[:delivery_saves] * save_markers(opts)

    if writes > @max_writes do
      raise ArgumentError, "the case makes #{writes} writes, more than it has markers for"
    end

    :ok
  end

  # The writes of the warm-up and of the pairs.
  defp pairs_writes(opts) do
    seconds = 2 * (warm_up_seconds(opts) + opts[:delivery_pairs] * opts[:delivery_phase])

    opts[:delivery_rate] * seconds
  end

  # The markers a long save takes: one per write made meanwhile, and its own card's.
  defp save_markers(opts), do: opts[:delivery_rate] * @save_seconds + 1

  defp warm_up_seconds(opts), do: min(@warm_up_seconds, opts[:delivery_phase])

  # One left behind by a run that was killed goes first.
  defp create_schema!(conn) do
    drop_schema!(conn)
    Postgrex.query!(conn, "CREATE SCHEMA #{@schema}", [])
    Postgrex.query!(conn, "CREATE TABLE #{@schema}.scratch (value integer NOT NULL)", [])
  end

  defp drop_schema!(conn) do
    Postgrex.query!(conn, "DROP SCHEMA IF EXISTS #{@schema} CASCADE", [])
  end

  defp measure(conn, peer, process_cost, count, opts) do
    :ok = Peer.rpc(peer, ReadCost, :load_modules!, [])
    :ok = Peer.rpc(peer, ReadCost, :settle!, [Card])

    clients =
      peer
      |> Clients.base_opts(@board_page)
      |> Keyword.merge(cookie_path: "/session", record_frames: true)
      |> List.duplicate(count)
      |> Clients.start_all()

    :ok = Clients.fill!(clients, Step.connect_concurrency(), opts[:fill_timeout] * 1_000)
    tracer = Peer.rpc(peer, __MODULE__, :start_tracer!, [])

    context = %{
      clients: clients,
      conn: conn,
      entity_type: Card,
      ids: Peer.rpc(peer, Writer, :ids, [Card]),
      peer: peer,
      process_cost: process_cost,
      rate: opts[:delivery_rate],
      tracer: tracer,
      writers: opts[:delivery_writers]
    }

    pairs = run_pairs(context, opts)

    :ok = Peer.rpc(peer, __MODULE__, :stop_tracer!, [tracer])
    long_saves = run_long_saves(context, opts)
    hidden = run_hidden_phase(context)
    round_cpu_ms = round_cpu_ms(context)
    Clients.close_all(clients)

    {pairs, long_saves, hidden, round_cpu_ms}
  end

  # The first pair warms the node and its connections up and isn't counted.
  defp run_pairs(context, opts) do
    warm_up_seconds = warm_up_seconds(opts)
    _warm_up = run_pair(context, 0, warm_up_seconds, 0)

    first_marker = 2 * context.rate * warm_up_seconds
    pair_writes = 2 * context.rate * opts[:delivery_phase]

    Enum.map(0..(opts[:delivery_pairs] - 1), fn number ->
      pair = run_pair(context, number, opts[:delivery_phase], first_marker + number * pair_writes)
      IO.puts("  pair #{number + 1}: #{pair_summary(pair)}")

      pair
    end)
  end

  defp run_pair(context, number, seconds, first_marker) do
    @variants
    |> Paired.order(number)
    |> Enum.with_index()
    |> Map.new(fn {variant, index} ->
      first_number = first_marker + index * context.rate * seconds

      {variant, run_phase(context, variant, first_number, seconds)}
    end)
  end

  # Run after the pairs, so the cards they create don't change the board the pairs run on.
  defp run_long_saves(context, opts) do
    first_marker = pairs_writes(opts)

    Enum.map(0..(opts[:delivery_saves] - 1), fn number ->
      first_number = first_marker + number * save_markers(opts)
      long_save = run_long_save(context, opts[:cards] + number, first_number)
      IO.puts("  long save #{number + 1}: #{long_save_summary(long_save)}")

      long_save
    end)
  end

  defp run_long_save(context, position, first_number) do
    seq_before = last_seq(context.conn)
    bytes_before = start_recording(context.clients)
    pids = server_pids(context.conn, context.peer)

    card_number = first_number + context.rate * @save_seconds
    {holder, saver} = open_long_save!(context.peer, position, card_number)

    try do
      load = run_load(context, pids, first_number, @save_seconds)
      save = end_long_save!(holder, saver)
      seqs = seqs!(context.conn, seq_before, load.commits)

      if not settled?(context.clients, [card_number | Map.keys(seqs)], highest_seq(seqs)) do
        raise "a write or its number didn't reach every client in #{@settle_timeout_ms} ms " <>
                "after a long save"
      end

      summarize_long_save(context, load, seqs, save, card_number, bytes_before)
    after
      stop_holder(holder)
    end
  end

  # The same load as the pairs', on docs instead of cards.
  defp run_hidden_phase(context) do
    bytes_before = start_recording(context.clients)
    pids = server_pids(context.conn, context.peer)
    ids = Peer.rpc(context.peer, Writer, :ids, [Doc])
    load = run_load(%{context | entity_type: Doc, ids: ids}, pids, 0, @hidden_seconds)

    if not settled?(context.clients, [], last_seq(context.conn)) do
      raise "a number of a write no client may read didn't reach every client in " <>
              "#{@settle_timeout_ms} ms"
    end

    records = take_records(context.clients, bytes_before)

    %{traffic: traffic(records, load)}
  end

  # Returns the driver's process that waits for the save and the server node's that runs it.
  defp open_long_save!(peer, position, card_number) do
    caller = self()
    args = [caller, position, Client.marker(card_number)]

    holder =
      spawn_link(fn ->
        send(caller, {:long_save_ended, self(), Peer.rpc(peer, __MODULE__, :hold_save!, args)})
      end)

    receive do
      {:long_save_open, saver} -> {holder, saver}
    end
  end

  defp end_long_save!(holder, saver) do
    send(saver, :end_long_save)

    receive do
      {:long_save_ended, ^holder, save} -> save
    end
  end

  # Stops the process when a phase failed with its transaction open, and does nothing otherwise. That
  # ends an outside write. A long save ends with the server node, which stops when a phase fails.
  defp stop_holder(holder) do
    Process.unlink(holder)
    Process.exit(holder, :kill)
  end

  # Has the clients forget the frames so far, and returns the bytes each has got.
  defp start_recording(clients) do
    Enum.map(clients, fn client ->
      _frames = Client.take_frames(client)

      Client.report(client).bytes
    end)
  end

  # What each client got since `start_recording/1`.
  defp take_records(clients, bytes_before) do
    Enum.zip_with(clients, bytes_before, fn client, before ->
      report = Client.report(client)

      %{
        bytes: report.bytes - before,
        frames: Client.take_frames(client),
        markers: report.markers
      }
    end)
  end

  defp run_phase(context, variant, first_number, seconds) do
    seq_before = last_seq(context.conn)
    bytes_before = start_recording(context.clients)

    # Read here, so a connection the node opened meanwhile is in.
    pids = server_pids(context.conn, context.peer)
    holder = if variant == :outside, do: open_outside_write!()

    try do
      load = run_load(context, pids, first_number, seconds)
      seqs = seqs!(context.conn, seq_before, load.commits)
      numbers = Map.keys(seqs)
      last_seq = highest_seq(seqs)
      settled? = settled?(context.clients, numbers, last_seq)
      ended_at = if holder, do: end_outside_write!(holder)

      if not settled? and not settled?(context.clients, numbers, last_seq) do
        raise "a write or its number didn't reach every client in #{2 * @settle_timeout_ms} ms"
      end

      summarize_phase(context, load, seqs, ended_at, bytes_before)
    after
      if holder, do: stop_holder(holder)
    end
  end

  # Holds a transaction open that wrote to a table Hologram doesn't know, on a connection of its own.
  defp open_outside_write! do
    caller = self()

    holder =
      spawn_link(fn ->
        {:ok, connection} =
          Config.connection_opts()
          |> Keyword.merge(
            backoff_type: :stop,
            parameters: [application_name: @outside_application_name],
            sync_connect: true
          )
          |> Postgrex.start_link()

        {:ok, ended_at} =
          Postgrex.transaction(connection, &hold_transaction(&1, caller), timeout: :infinity)

        GenServer.stop(connection)
        send(caller, {:outside_write_ended, self(), ended_at})
      end)

    receive do
      {:outside_write_open, ^holder} -> holder
    end
  end

  # Returns when it was told to end, before the commit, so a number the commit let go is later.
  defp hold_transaction(connection, caller) do
    Postgrex.query!(connection, "INSERT INTO #{@schema}.scratch (value) VALUES (1)", [])
    send(caller, {:outside_write_open, self()})

    receive do
      :end_outside_write -> :os.system_time(:microsecond)
    end
  end

  defp end_outside_write!(holder) do
    send(holder, :end_outside_write)

    receive do
      {:outside_write_ended, ^holder, ended_at} -> ended_at
    end
  end

  # Makes the phase's writes, evenly spaced, the writers taking turns, while this process reads what
  # the server node costs once a second.
  defp run_load(context, pids, first_number, seconds) do
    count = context.rate * seconds
    started_at = :os.system_time(:microsecond)
    started_ms = System.monotonic_time(:millisecond)
    first_sample = {started_at, ProcessCost.read!(context.process_cost, pids)}

    writers =
      Enum.map(0..(context.writers - 1), fn writer ->
        offsets = Range.new(writer, count - 1, context.writers)

        Task.async(fn -> write_all(context, offsets, first_number, started_ms) end)
      end)

    samples =
      Enum.map(1..seconds, fn number ->
        sleep_until(started_ms + number * @window_ms)

        {:os.system_time(:microsecond), ProcessCost.read!(context.process_cost, pids)}
      end)

    commits =
      writers
      |> Task.await_many(:infinity)
      |> Enum.concat()
      |> Map.new()

    %{commits: commits, samples: [first_sample | samples]}
  end

  # Returns each write's number with when it was committed.
  defp write_all(context, offsets, first_number, started_ms) do
    Enum.map(offsets, fn offset ->
      sleep_until(started_ms + round(offset * 1_000 / context.rate))

      number = first_number + offset
      id = elem(context.ids, rem(offset, tuple_size(context.ids)))
      args = [context.entity_type, id, :title, Client.marker(number)]

      {number, Peer.rpc(context.peer, Writer, :update, args)}
    end)
  end

  defp sleep_until(due_ms) do
    left_ms = max(due_ms - System.monotonic_time(:millisecond), 0)

    Process.sleep(left_ms)
  end

  defp last_seq(conn) do
    %{rows: [[seq]]} =
      Postgrex.query!(conn, ~s|SELECT coalesce(max("seq"), 0) FROM #{log_table()}|, [])

    seq
  end

  defp log_table, do: "#{Mapper.quote_identifier(Mapper.system_schema())}.oplog"

  # The server sequence number each write gave its card, by the write's number: the seq of its entry
  # in the log, found by the marker it wrote.
  defp seqs!(conn, seq_before, commits) do
    %{rows: rows} =
      Postgrex.query!(
        conn,
        """
        SELECT "new_data"->>'title', "seq" FROM #{log_table()}
        WHERE "seq" > $1 AND "op" = 'update'
        """,
        [seq_before]
      )

    seqs_by_title = Map.new(rows, fn [title, seq] -> {title, seq} end)

    Map.new(commits, fn {number, _committed_at} ->
      {number, Map.fetch!(seqs_by_title, Client.marker(number))}
    end)
  end

  defp highest_seq(seqs) do
    seqs
    |> Map.values()
    |> Enum.max()
  end

  # Waits until every client has every given marker and knows the numbers up to the given one are
  # final, and returns whether that came in time.
  defp settled?(clients, numbers, last_seq) do
    deadline = System.monotonic_time(:millisecond) + @settle_timeout_ms

    await_settled(clients, numbers, last_seq, deadline)
  end

  defp await_settled(clients, numbers, last_seq, deadline) do
    if Enum.any?(clients, &Client.failed?/1), do: raise("a client lost its stream")

    waiting =
      Enum.reject(clients, &(Client.final?(&1, last_seq) and Client.has_markers?(&1, numbers)))

    cond do
      waiting == [] ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        Process.sleep(@settle_poll_ms)
        await_settled(clients, numbers, last_seq, deadline)
    end
  end

  # The OS processes of the server node: its own and those of the connections it holds, which are
  # all there are in the benchmark's database besides the driver's.
  defp server_pids(conn, peer) do
    %{rows: rows} =
      Postgrex.query!(
        conn,
        """
        SELECT pid FROM pg_stat_activity
        WHERE datname = current_database() AND backend_type = 'client backend'
          AND pid <> pg_backend_pid() AND application_name <> $1
        """,
        [@outside_application_name]
      )

    node =
      peer
      |> Peer.rpc(:os, :getpid, [])
      |> List.to_integer()

    [node | List.flatten(rows)]
  end

  defp summarize_phase(context, load, seqs, outside_ended_at, bytes_before) do
    {started_at, first_sample} = hd(load.samples)
    {_read_at, last_sample} = List.last(load.samples)

    last_commit_at = last_commit_at(load)
    records = take_records(context.clients, bytes_before)
    deliveries = Enum.flat_map(records, &deliveries(&1, load.commits, seqs))
    waited = if outside_ended_at, do: held_back(deliveries, outside_ended_at), else: 0

    # The dispatcher's polls between the phases aren't part of the load.
    rounds =
      context.peer
      |> Peer.rpc(__MODULE__, :take_rounds!, [context.tracer])
      |> Enum.filter(&(&1.started_at >= started_at and &1.started_at <= last_commit_at))

    if rounds == [], do: raise("no round of the final limit was traced")

    cost = ProcessCost.cost(first_sample, last_sample)
    arrivals = Enum.map(deliveries, & &1.arrival_ms)
    finals = Enum.map(deliveries, & &1.final_ms)

    %{
      arrival: Measure.percentile(arrivals, 50),
      arrivals: arrivals,
      final: Measure.percentile(finals, 50),
      finals: finals,
      rounds: rounds,
      seconds: load_seconds(load),
      traffic: traffic(records, load),
      wait_ratio: ProcessCost.wait_ratio(cost),
      waited: waited,
      windows: windows(load.samples),
      writes: map_size(load.commits)
    }
  end

  defp summarize_long_save(context, load, seqs, save, card_number, bytes_before) do
    records = take_records(context.clients, bytes_before)
    deliveries = Enum.map(records, &deliveries(&1, load.commits, seqs))
    all = Enum.concat(deliveries)

    %{
      arrivals: Enum.map(all, & &1.arrival_ms),
      card_arrivals:
        Enum.map(records, &ms_between(save.committed_at, Map.fetch!(&1.markers, card_number))),
      finals: Enum.map(all, & &1.final_ms),
      # One per client, since the numbers a save held back become final together.
      last_finals:
        Enum.map(deliveries, fn of_client ->
          last_final_at =
            of_client
            |> Enum.map(& &1.final_at)
            |> Enum.max()

          ms_between(save.committed_at, last_final_at)
        end),
      open_ms: ms_between(save.opened_at, save.ending_at),
      traffic: traffic(records, load),
      waited: held_back(all, save.ending_at),
      writes: map_size(load.commits)
    }
  end

  # How many numbers a client was told are final only after the given time.
  defp held_back(deliveries, ended_at) do
    deliveries
    |> Enum.filter(&(&1.final_at >= ended_at))
    |> Enum.uniq_by(& &1.number)
    |> length()
  end

  defp last_commit_at(load) do
    load.commits
    |> Map.values()
    |> Enum.max()
  end

  defp load_seconds(%{samples: [{started_at, _sample} | _later]} = load) do
    ms_between(started_at, last_commit_at(load)) / 1_000
  end

  defp ms_between(from, to), do: (to - from) / 1_000

  # What the clients got together, and how much of it was frames with no deltas. The seconds are the
  # load's, times the clients.
  defp traffic(records, load) do
    frames = Enum.flat_map(records, & &1.frames)
    empty = Enum.filter(frames, & &1.no_deltas?)

    %{
      bytes: Enum.sum_by(records, & &1.bytes),
      client_seconds: length(records) * load_seconds(load),
      empty_bytes: Enum.sum_by(empty, & &1.bytes),
      empty_frames: length(empty),
      frames: length(frames)
    }
  end

  defp windows(samples) do
    samples
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.map(fn [{from, earlier}, {to, later}] ->
      wait_ratio =
        earlier
        |> ProcessCost.cost(later)
        |> ProcessCost.wait_ratio()

      %{from: from, to: to, wait_ratio: wait_ratio}
    end)
  end

  # How long each write took to reach the given client, and until the client was told its number is
  # final, both from the commit.
  defp deliveries(record, commits, seqs) do
    seqs_in_order = Enum.sort_by(seqs, fn {_number, seq} -> seq end)

    record.frames
    |> final_times(seqs_in_order)
    |> Enum.map(fn {number, final_at} ->
      committed_at = Map.fetch!(commits, number)

      %{
        arrival_ms: ms_between(committed_at, Map.fetch!(record.markers, number)),
        final_at: final_at,
        final_ms: ms_between(committed_at, final_at),
        number: number
      }
    end)
  end

  # When the first frame naming a final seq at or above each number's arrived. The numbers go up, so
  # a frame below one of them is below the rest too.
  defp final_times(_frames, []), do: []

  defp final_times([%{final_seq: final_seq} = frame | _later] = frames, [{number, seq} | rest])
       when final_seq != nil and final_seq >= seq do
    [{number, frame.arrived_at} | final_times(frames, rest)]
  end

  defp final_times([_frame | later], seqs), do: final_times(later, seqs)

  # The CPU time one round takes, the node's and Postgres's, with rounds run back to back by one
  # process while nothing is written. What else the node does meanwhile is in it, so it's a bit high.
  defp round_cpu_ms(context) do
    pids = server_pids(context.conn, context.peer)

    before = ProcessCost.read!(context.process_cost, pids)
    rounds = Peer.rpc(context.peer, __MODULE__, :run_rounds, [@cpu_slice_ms])
    later = ProcessCost.read!(context.process_cost, pids)

    ProcessCost.cost(before, later).cpu_ms / rounds
  end

  defp run_rounds_until(deadline, count) do
    _limit = FinalLimit.advance(FinalLimit.new())

    if System.monotonic_time(:millisecond) >= deadline,
      do: count + 1,
      else: run_rounds_until(deadline, count + 1)
  end

  defp pair_summary(pair) do
    phases =
      Enum.map_join(@variants, ", ", fn variant ->
        phase = pair[variant]

        "#{label(variant)} #{format_ms(phase.arrival)} to arrive and #{format_ms(phase.final)} " <>
          "to be final, wait per CPU #{Float.round(phase.wait_ratio, 2)}"
      end)

    "#{phases}, #{pair.outside.waited} numbers held back"
  end

  defp long_save_summary(long_save) do
    "open for #{format_ms(long_save.open_ms)}, #{long_save.waited} of #{long_save.writes} " <>
      "numbers held back, the last final " <>
      "#{format_ms(Measure.percentile(long_save.last_finals, 50))} after its commit"
  end

  defp label(:outside), do: "with the outside write"

  defp label(:plain), do: "plain"

  defp format_ms(ms), do: "#{Report.cell(ms / 1)} ms"

  defp write_section!(pairs, long_saves, hidden, round_cpu_ms, count, run_line, opts) do
    kept = Paired.steady(pairs)
    median_loads = Paired.median_loads(pairs)
    dropped = length(pairs) - length(kept)
    plain = Enum.map(pairs, & &1.plain)

    rounds = %{
      all: Enum.flat_map(plain, & &1.rounds),
      quiet: Enum.flat_map(plain, &quiet_rounds/1)
    }

    lines = [
      "What the numbers add to a frame: #{rounds_verdict(rounds, round_cpu_ms)}.",
      "An outside write: #{outside_verdict(pairs, kept, dropped)}.",
      "A long save: #{long_saves_text(long_saves)}."
    ]

    Enum.each(lines, &IO.puts/1)
    IO.puts("  #{dropped} of #{length(pairs)} pairs dropped")

    Report.write_case!(
      "number_delivery",
      "What the sequence numbers add to a frame",
      run_line,
      options(count, dropped, round_cpu_ms, opts),
      Enum.join(lines, " "),
      [
        {"From a write's commit, by load", load_columns(),
         Enum.map(@variants, &load_row(&1, pairs, median_loads))},
        {"The outside write against the plain load", difference_columns(),
         [
           difference_row("To arrive", :arrival, kept, pairs),
           difference_row("To be final", :final, kept, pairs)
         ]},
        {"Rounds of the final limit", round_columns(),
         [
           round_row("plain", rounds.all),
           round_row("plain, quiet seconds", rounds.quiet),
           round_row("with the outside write", Enum.flat_map(pairs, & &1.outside.rounds))
         ]},
        {"Under a long save", ["From", "To", "p50 ms", "p99 ms", "Slowest ms"],
         long_save_rows(long_saves)},
        {"Frames with no deltas", traffic_columns(),
         [
           traffic_row("plain", plain),
           traffic_row("with a long save", long_saves),
           traffic_row("writes no client may read", [hidden])
         ]}
      ],
      figure_label: "Verdict"
    )
  end

  # Load only makes a round longer, so a pass holds whatever the load was. A miss can be the load's,
  # so it's looked at again in the quiet seconds, and then against the CPU time.
  defp rounds_verdict(%{all: all, quiet: quiet}, round_cpu_ms) do
    cond do
      length(all) < @min_rounds ->
        "not settled against #{@target_ms} ms: only #{length(all)} rounds, not #{@min_rounds}"

      added_ms(all) < @target_ms ->
        "within #{@target_ms} ms: #{added_text(all)}"

      length(quiet) >= @min_rounds and added_ms(quiet) < @target_ms ->
        "within #{@target_ms} ms in the seconds when the server's processes hardly waited for " <>
          "a core: #{added_text(quiet)}, and #{format_ms(added_ms(all))} over all"

      round_cpu_ms > @over_cpu_ms ->
        "over #{@target_ms} ms: #{added_text(all)}, and a round takes " <>
          "#{format_ms(round_cpu_ms)} of CPU time"

      true ->
        "not settled against #{@target_ms} ms: #{added_text(all)}, but a round takes only " <>
          "#{format_ms(round_cpu_ms)} of CPU time, with #{length(quiet)} rounds in quiet seconds"
    end
  end

  defp added_ms(rounds), do: 2 * round_percentile(rounds, 99)

  defp added_text(rounds) do
    "#{format_ms(added_ms(rounds))}, twice the p99 of #{length(rounds)} rounds"
  end

  defp round_percentile(rounds, p) do
    rounds
    |> Enum.map(& &1.ms)
    |> Measure.percentile(p)
  end

  defp quiet_rounds(phase) do
    quiet = Enum.filter(phase.windows, &(&1.wait_ratio <= @quiet_wait_ratio))

    Enum.filter(phase.rounds, fn round ->
      Enum.any?(quiet, &(round.started_at >= &1.from and round.started_at < &1.to))
    end)
  end

  # A number held back is a delay whatever the load was.
  defp outside_verdict(pairs, kept, dropped) do
    waited = Enum.sum_by(pairs, & &1.outside.waited)
    writes = Enum.sum_by(pairs, & &1.outside.writes)
    differences = Enum.map([:arrival, :final], &summarize_differences(kept, &1))

    cond do
      waited > 0 ->
        "delays the numbers: #{waited} of #{writes} became final only after its transaction ended"

      text = Paired.too_many_dropped(dropped, length(pairs)) ->
        text

      length(kept) < @min_pairs ->
        "not settled: #{length(kept)} pairs are too few, it takes #{@min_pairs}"

      Enum.all?(differences, &(&1.low <= 0 and &1.high >= 0)) ->
        "no delay seen: none of #{writes} numbers waited for its transaction to end, " <>
          differences_text(differences)

      true ->
        "not settled: none of #{writes} numbers waited for its transaction to end, but the times " <>
          "differ, #{differences_text(differences)}"
    end
  end

  # How much later the figure came with the outside write, over the given pairs.
  defp summarize_differences(pairs, figure) do
    pairs
    |> Enum.map(&(Map.fetch!(&1.outside, figure) - Map.fetch!(&1.plain, figure)))
    |> Paired.summarize()
  end

  defp differences_text([arrival, final]) do
    "against the plain load #{difference_text(arrival)} to arrive and " <>
      "#{difference_text(final)} to be final"
  end

  defp difference_text(summary) do
    "#{format_ms(summary.mean)} (#{Report.cell(summary.low)} to #{Report.cell(summary.high)})"
  end

  # No verdict, since there's no target.
  defp long_saves_text(long_saves) do
    waited = Enum.sum_by(long_saves, & &1.waited)
    writes = Enum.sum_by(long_saves, & &1.writes)
    last_finals = Enum.flat_map(long_saves, & &1.last_finals)

    "#{waited} of the #{writes} numbers written while one was open became final only after it " <>
      "ended, the last of them #{format_ms(Measure.percentile(last_finals, 50))} after its " <>
      "commit at the median"
  end

  defp options(count, dropped, round_cpu_ms, opts) do
    [
      "#{count} clients on the board page with #{opts[:cards]} cards",
      "#{opts[:delivery_rate]} card updates a second, evenly spaced, from " <>
        "#{opts[:delivery_writers]} writers",
      "#{opts[:delivery_pairs]} pairs of one #{opts[:delivery_phase]} s phase per load, " <>
        "#{dropped} dropped because the wait for a core differed between their phases",
      "the dropped pairs count only in the tables by load, in the verdict on what the numbers " <>
        "add, and in the numbers held back",
      ~s("with the outside write" is the same load while a connection outside Hologram holds a ) <>
        "transaction open that wrote to a table of its own, from before the phase's first write " <>
        "until every number of the phase is final in every client, or for " <>
        "#{div(@settle_timeout_ms, 1_000)} s after the last write",
      "what the numbers add is taken as twice the p99 of a round of the final limit, " <>
        "which leans high for the frame itself, with a target of under #{@target_ms} ms",
      "a round takes #{Paired.format_ratio(round_cpu_ms)} ms of CPU time, the server node's and " <>
        "Postgres's, over rounds run back to back for #{div(@cpu_slice_ms, 1_000)} s",
      "a quiet second is one when the server's processes waited for a core at most " <>
        "#{@quiet_wait_ratio} of their CPU time",
      "#{opts[:delivery_saves]} long saves after the pairs, each a transaction on the server node " <>
        "that creates a card before the first write of the same load and commits after its last, " <>
        "#{@save_seconds} s later",
      "\"writes no client may read\" is the same rate for #{@hidden_seconds} s after the long " <>
        "saves, on rows of another type that none of the clients may read"
    ]
  end

  defp load_columns do
    [
      "Load",
      "Writes/s",
      "To arrive p50 ms",
      "p99 ms",
      "To be final p50 ms",
      "p99 ms",
      "Numbers held back",
      "Wait for a core per CPU time"
    ]
  end

  defp load_row(variant, pairs, median_loads) do
    phases = Enum.map(pairs, & &1[variant])
    arrivals = Enum.flat_map(phases, & &1.arrivals)
    finals = Enum.flat_map(phases, & &1.finals)

    [
      label(variant),
      Enum.sum_by(phases, & &1.writes) / Enum.sum_by(phases, & &1.seconds),
      Measure.percentile(arrivals, 50),
      Measure.percentile(arrivals, 99),
      Measure.percentile(finals, 50),
      Measure.percentile(finals, 99),
      Enum.sum_by(phases, & &1.waited),
      median_loads[variant] - 1
    ]
  end

  defp difference_columns do
    [
      "Difference of the phases' p50, ms",
      "Median",
      "Mean",
      "95% interval of the mean",
      "Mean over all pairs"
    ]
  end

  defp difference_row(label, figure, kept, pairs) do
    [summary, all] = Enum.map([kept, pairs], &summarize_differences(&1, figure))

    [
      label,
      summary.median,
      summary.mean,
      summary.low && "#{Report.cell(summary.low)} to #{Report.cell(summary.high)}",
      all.mean
    ]
  end

  defp round_columns, do: ["Load", "Rounds", "p50 ms", "p99 ms", "Twice the p99 ms"]

  defp round_row(label, []), do: [label, 0, nil, nil, nil]

  defp round_row(label, rounds) do
    [
      label,
      length(rounds),
      round_percentile(rounds, 50),
      round_percentile(rounds, 99),
      added_ms(rounds)
    ]
  end

  defp long_save_rows(long_saves) do
    for {from, to, key} <- [
          {"a write's commit", "its arrival", :arrivals},
          {"a write's commit", "its number being final", :finals},
          {"the save's commit", "the last of those numbers being final", :last_finals},
          {"the save's commit", "the arrival of its card", :card_arrivals}
        ] do
      times = Enum.flat_map(long_saves, &Map.fetch!(&1, key))

      [from, to, Measure.percentile(times, 50), Measure.percentile(times, 99), Enum.max(times)]
    end
  end

  defp traffic_columns do
    [
      "Load",
      "Frames",
      "With no deltas",
      "Those per client and second",
      "Bytes per client and second",
      "In frames with no deltas",
      "Share of the bytes"
    ]
  end

  defp traffic_row(label, phases) do
    [bytes, client_seconds, empty_bytes, empty_frames, frames] =
      Enum.map([:bytes, :client_seconds, :empty_bytes, :empty_frames, :frames], fn key ->
        Enum.sum_by(phases, &Map.fetch!(&1.traffic, key))
      end)

    [
      label,
      frames,
      empty_frames,
      empty_frames / client_seconds,
      bytes / client_seconds,
      empty_bytes / client_seconds,
      "#{Report.cell(100 * empty_bytes / bytes)}%"
    ]
  end

  defp dispatcher! do
    case GenServer.whereis(Instance.current!().dispatcher) do
      pid when is_pid(pid) -> pid
      other -> raise "the server node runs no dispatcher: #{inspect(other)}"
    end
  end

  # The rounds are kept newest first, each with its start and its end.
  defp trace_rounds(dispatcher, started_ns, rounds, taker) do
    receive do
      {:trace_ts, ^dispatcher, :call, _function, at_ns} ->
        trace_rounds(dispatcher, at_ns, rounds, taker)

      {:trace_ts, ^dispatcher, kind, _function, _result, at_ns}
      when kind in [:exception_from, :return_from] ->
        # A round under way when the trace started has no start.
        ended = if started_ns, do: [{started_ns, at_ns} | rounds], else: rounds
        trace_rounds(dispatcher, nil, ended, taker)

      {:take, from, ref} ->
        # One that was restarted meanwhile isn't traced.
        ^dispatcher = dispatcher!()

        # Answered once every event so far is in.
        _delivered_ref = :erlang.trace_delivered(dispatcher)
        trace_rounds(dispatcher, started_ns, rounds, {from, ref})

      # One caller at a time takes the rounds.
      {:trace_delivered, ^dispatcher, _delivered_ref} ->
        {from, ref} = taker
        send(from, {ref, Enum.reverse(rounds)})
        trace_rounds(dispatcher, started_ns, [], nil)

      :stop ->
        :erlang.trace(dispatcher, false, [:call])
        :erlang.trace_pattern({FinalLimit, :advance, 1}, false, [:local])
    end
  end
end
