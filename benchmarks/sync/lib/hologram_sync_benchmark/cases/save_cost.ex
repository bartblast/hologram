defmodule HologramSyncBenchmark.Cases.SaveCost do
  @moduledoc false

  # credo:disable-for-this-file Credo.Check.Refactor.IoPuts

  use Hologram.DB

  # What the server sequence numbers add to the cost of a save, with many writers at once. The
  # target is at most 5% more (#1784).
  #
  # The statements of one `DB.update!` are traced on the server node, so they're always the ones the
  # library runs, and the driver replays them over connections of its own, each writer on cards of
  # its own. Three variants take turns in short slices (see `Paired`):
  #
  # - shipped: the statements as they are, with one reader working the final limit out,
  # - base: the same statements without the numbers, edited as text, against a copy of the card
  #   table without the two number columns, and no reader,
  # - base again: a second base, on connections and a copy of its own, which shows how far two equal
  #   variants come out apart.
  #
  # The reader stands in for the dispatcher of one node: it runs a round of the final limit per wake
  # and looks again while a save it saw is running. It leaves out what a round does with the limit,
  # like reading the effects. The connection hearing the wakes listens during the base slices too,
  # since a node listened for writes before there were numbers.
  #
  # CPU is that of the Postgres backends serving the variant. The replay leaves out the work Hologram
  # does in Elixir, which is the same with and without the numbers, so the share the numbers add to a
  # whole save is smaller than the one measured.

  alias Hologram.DB.Codec
  alias Hologram.DB.Config
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.Sync.FinalLimit
  alias HologramSyncBenchmark.Cases.Lock
  alias HologramSyncBenchmark.Clients
  alias HologramSyncBenchmark.DB
  alias HologramSyncBenchmark.Entities.Card
  alias HologramSyncBenchmark.Measure
  alias HologramSyncBenchmark.Paired
  alias HologramSyncBenchmark.Peer
  alias HologramSyncBenchmark.ProcessCost
  alias HologramSyncBenchmark.Report
  alias HologramSyncBenchmark.Seeding
  alias HologramSyncBenchmark.Writer

  @bases [:base, :base_again]

  # A writer goes through its cards in turn, so it doesn't rewrite one row over and over.
  @cards_per_writer 10

  @default_writers 50

  @listener_name "bench_save_cost_listener"

  # How soon the dispatcher looks again while a round waits for a save (see
  # `Hologram.Sync.Dispatcher`).
  @recheck_interval_ms 10

  # The copies of the card table go in a schema of their own, since a booting server node raises on a
  # table it doesn't know in the data schema.
  @schema "bench_save_cost"

  # As long as the titles `new_title/0` makes, which take its place in the replay.
  @traced_title "0123456789abcdef"

  # How much more a save may cost with the numbers.
  @target 0.05

  @variants [:base, :shipped, :base_again]

  @doc """
  Runs the save cost case with the given options, writes its section into the README, and returns
  :ok.
  """
  @spec run(pid, keyword) :: :ok
  def run(conn, opts) do
    # In a process of its own, since the writers and the reader are linked to it: one that fails
    # takes it down without running an `after`.
    {pid, ref} = spawn_monitor(fn -> measure(conn, opts) end)

    reason =
      receive do
        {:DOWN, ^ref, :process, ^pid, reason} -> reason
      end

    clean_up(conn)

    if reason != :normal, do: exit(reason)

    :ok
  end

  @doc """
  Updates the card with the given id and returns the statements it ran in its transaction, in
  order, each with its result. Runs on the server node.

  Raises when the update ran anything else through the driver, since the replay would leave it out.
  """
  @spec trace_update!(String.t()) :: [
          %{params: list, result: Postgrex.Result.t(), sql: String.t()}
        ]
  def trace_update!(id) do
    # What a node does only on its first write isn't part of a save, so that one isn't traced.
    _written_at = Writer.update(Card, id, :title, "warm-up")

    card =
      Card
      |> filter(id == ^id)
      |> one()
      |> Hologram.DB.read()
      |> put_attribute(:title, @traced_title)

    fn -> Hologram.DB.update!(card) end
    |> trace_driver_calls()
    |> transaction_statements!()
  end

  defp measure(conn, opts) do
    writers = Clients.single_count!(opts[:clients], @default_writers)

    # Started before the seeding, so a machine it can't run on fails at once.
    process_cost = ProcessCost.start!()
    :ok = Lock.check_connections!(conn, writers * length(@variants))
    :ok = Report.check_readme!()
    run_line = Report.run_line(conn)

    {_seeding, nil} = Seeding.board!(conn, Card, writers * @cards_per_writer)

    {statements, table} = Peer.with_peer(&trace_update/1)
    card_ids = card_ids(conn, table)
    server_pids = server_pids!(conn)
    node = start_node(conn)

    variants =
      Map.new(@variants, fn name ->
        {name, start_variant(conn, name, statements, table, card_ids, node)}
      end)

    tables = [log_table() | Enum.map(@variants, &variants[&1].table)]
    context = %{node: node, process_cost: process_cost, server_pids: server_pids}
    cycles = run_cycles(conn, variants, tables, context, opts)

    write_section!(cycles, writers, run_line, opts)
    ProcessCost.stop(process_cost)
  end

  defp trace_driver_calls(fun) do
    caller = self()
    tracer = spawn_link(fn -> collect_trace(caller, []) end)

    for function <- [execute: 4, prepare: 4, query: 4, transaction: 3] do
      {name, arity} = function
      match_spec = [{:_, [], [{:return_trace}]}]

      1 = :erlang.trace_pattern({Postgrex, name, arity}, match_spec, [:local])
    end

    :erlang.trace(caller, true, [:call, {:tracer, tracer}])
    fun.()
    :erlang.trace(caller, false, [:call])

    ref = :erlang.trace_delivered(caller)

    receive do
      {:trace_delivered, ^caller, ^ref} -> send(tracer, {:stop, caller})
    end

    receive do
      {:traced, ^tracer, events} -> events
    end
  end

  defp collect_trace(caller, events) do
    receive do
      {:stop, ^caller} ->
        send(caller, {:traced, self(), Enum.reverse(events)})

      {:trace, ^caller, :call, {Postgrex, name, args}} ->
        collect_trace(caller, [{:call, name, args} | events])

      {:trace, ^caller, :return_from, {Postgrex, name, _arity}, result} ->
        collect_trace(caller, [{:return, name, result} | events])
    end
  end

  defp transaction_statements!([{:call, :transaction, _args} | events]) do
    {inside, last} = Enum.split(events, -1)
    [{:return, :transaction, {:ok, _result}}] = last

    inside
    |> Enum.chunk_every(2)
    |> Enum.map(fn
      [{:call, :query, [_conn, sql, params, _opts]}, {:return, :query, {:ok, result}}] ->
        %{params: params, result: result, sql: sql}

      other ->
        raise "the traced save made a call the replay doesn't know: #{inspect(other)}"
    end)
  end

  defp transaction_statements!(events) do
    raise "the traced save isn't one transaction: #{inspect(events)}"
  end

  defp trace_update(peer) do
    id =
      peer
      |> Peer.rpc(Writer, :ids, [Card])
      |> elem(0)

    traced = Peer.rpc(peer, __MODULE__, :trace_update!, [id])

    {to_templates!(traced, Codec.encode(id, :id)), Seeding.table_name(peer, Card)}
  end

  # The traced statements with what differs between saves marked in their params, for each save to put
  # its own in: the row's id, the number the row's statement returned, the title and the time. They're
  # found by value, so a value that's there another number of times than expected raises rather than
  # have the wrong one swapped.
  defp to_templates!(traced, id) do
    [[[number]]] =
      for %{result: %{columns: ["server_updated_seq"], rows: rows}} <- traced, do: rows

    params = Enum.map(traced, & &1.params)

    [saved_at] =
      params
      |> leaves()
      |> Enum.filter(&is_struct(&1, DateTime))
      |> Enum.uniq()

    revision = DateTime.to_unix(saved_at, :microsecond)

    # The read that locks the row, the update, the log entry and the read of the result.
    expect_count!(params, id, 4, "the row's id")
    expect_count!(params, number, 1, "the row's number")

    # The title, its sort key and the log entry's data.
    expect_count!(params, @traced_title, 3, "the title")

    # When the row was updated, on the client's and the server's clock, in the row and in the log.
    expect_count!(params, saved_at, 4, "the time of the save")
    expect_count!(params, revision, 1, "the title's revision")

    markers = %{
      id => :card_id,
      number => :row_number,
      revision => :revision,
      saved_at => :saved_at,
      @traced_title => :title
    }

    Enum.map(traced, fn statement ->
      %{
        num_rows: statement.result.num_rows,
        params: swap(statement.params, markers),
        sql: statement.sql
      }
    end)
  end

  defp expect_count!(params, value, expected, title) do
    count =
      params
      |> leaves()
      |> Enum.count(&(&1 === value))

    if count != expected do
      raise "expected #{title} #{expected} times in the params of a save, found it #{count} times"
    end
  end

  # Every single value in the given params, the ones inside lists and JSON objects too.
  defp leaves(param) when is_list(param), do: Enum.flat_map(param, &leaves/1)

  defp leaves(param) when is_non_struct_map(param), do: leaves(Map.values(param))

  defp leaves(param), do: [param]

  # The given params with every value that's a key of the given map replaced, inside lists and JSON
  # objects too.
  defp swap(param, replacements) when is_list(param), do: Enum.map(param, &swap(&1, replacements))

  defp swap(param, replacements) when is_non_struct_map(param) do
    Map.new(param, fn {key, value} -> {key, swap(value, replacements)} end)
  end

  defp swap(param, replacements), do: Map.get(replacements, param, param)

  # The statements as they'd be without the numbers, writing to the given copy of the card table.
  # An edit that finds another number of places than expected raises: the library's statements changed
  # then, and both sides would run the same or the base would run something else.
  defp base_statements!(statements, table, copy) do
    number_set = ~s|, "server_updated_seq" = #{Oplog.next_seq_sql()}|
    sequence = ~s|'"#{Mapper.system_schema()}"."oplog_seq_$seq"'::pg_catalog.regclass|

    statements
    |> edit!(number_set, "", 1)
    |> edit!(~s| RETURNING "server_updated_seq"|, "", 1)
    |> edit!(Oplog.next_seq_sql(), "pg_catalog.nextval(#{sequence})", 1)
    # The two reads of the row, and those and the update.
    |> edit!(~s|, "server_created_seq"|, "", 2)
    |> edit!(~s|, "server_updated_seq"|, "", 2)
    |> edit!(table, copy, 3)
    |> Enum.map(&%{&1 | params: swap(&1.params, %{row_number: nil})})
  end

  defp edit!(statements, text, replacement, expected) do
    places = Enum.sum_by(statements, &(length(String.split(&1.sql, text)) - 1))

    if places != expected do
      raise "expected #{text} #{expected} times in the statements of a save, " <>
              "found it #{places} times"
    end

    Enum.map(statements, &%{&1 | sql: String.replace(&1.sql, text, replacement)})
  end

  defp card_ids(conn, table) do
    %{rows: rows} =
      Postgrex.query!(conn, ~s(SELECT "id" FROM #{card_table(table)} ORDER BY "position"), [])

    List.flatten(rows)
  end

  defp card_table(table) do
    "#{Mapper.quote_identifier(Mapper.data_schema())}.#{Mapper.quote_identifier(table)}"
  end

  defp log_table, do: ~s("#{Mapper.system_schema()}"."oplog")

  defp start_variant(conn, name, statements, table, card_ids, node) do
    shipped_table = card_table(table)

    {variant_table, variant_statements} =
      if name in @bases do
        copy = create_copy!(conn, name, shipped_table)

        {copy, base_statements!(statements, shipped_table, copy)}
      else
        {shipped_table, statements}
      end

    writers =
      card_ids
      |> Enum.chunk_every(@cards_per_writer)
      |> Enum.map(&start_writer/1)

    rounds? = name not in @bases
    writer_pids = Enum.map(writers, & &1.backend)
    node_pids = if rounds?, do: [node.listener, node.reader], else: [node.listener]

    %{
      pids: writer_pids ++ node_pids,
      rounds?: rounds?,
      statements: variant_statements,
      table: variant_table,
      writers: writers
    }
  end

  # A dropped column stays in the table's layout, and each row then carries a map of its nulls. LIKE
  # leaves dropped columns out, so the table used is a copy of the one they were dropped from.
  defp create_copy!(conn, name, table) do
    copy = "#{@schema}.card_#{name}"
    draft = "#{copy}_draft"

    if name == hd(@bases), do: create_schema!(conn)

    for statement <- [
          "CREATE TABLE #{draft} (LIKE #{table} INCLUDING ALL)",
          "ALTER TABLE #{draft} DROP COLUMN server_created_seq, DROP COLUMN server_updated_seq",
          "CREATE TABLE #{copy} (LIKE #{draft} INCLUDING ALL) WITH (autovacuum_enabled = false)",
          "DROP TABLE #{draft}"
        ] do
      Postgrex.query!(conn, statement, [])
    end

    %{columns: columns} = Postgrex.query!(conn, "SELECT * FROM #{copy} LIMIT 0", [])
    column_list = Enum.map_join(columns, ", ", &Mapper.quote_identifier/1)

    Postgrex.query!(
      conn,
      "INSERT INTO #{copy} (#{column_list}) SELECT #{column_list} FROM #{table}",
      []
    )

    copy
  end

  # One left behind by a run that was killed goes first.
  defp create_schema!(conn) do
    drop_schema!(conn)
    Postgrex.query!(conn, "CREATE SCHEMA #{@schema}", [])
  end

  defp drop_schema!(conn) do
    Postgrex.query!(conn, "DROP SCHEMA IF EXISTS #{@schema} CASCADE", [])
  end

  defp clean_up(conn) do
    attempt("dropping the schema #{@schema}", fn -> drop_schema!(conn) end)
    attempt("turning autovacuum back on", fn -> DB.reset_autovacuum!(conn) end)
  end

  # Never raises: a cleanup that fails, like one on a connection that's gone, mustn't hide the error
  # that ended the run, or keep the next step from running.
  defp attempt(title, fun) do
    fun.()
  catch
    kind, reason -> IO.puts("#{title} failed: #{Report.short_reason(kind, reason)}")
  end

  defp start_writer(card_ids) do
    connection = connect!()

    %{
      backend: backend_pid(connection),
      card_ids: List.to_tuple(card_ids),
      connection: connection
    }
  end

  defp connect! do
    {:ok, connection} = Postgrex.start_link(connection_opts())

    connection
  end

  defp connection_opts do
    Keyword.merge(Config.connection_opts(), backoff_type: :stop, sync_connect: true)
  end

  defp backend_pid(connection) do
    %{rows: [[pid]]} = Postgrex.query!(connection, "SELECT pg_backend_pid()", [])

    pid
  end

  # The processes that work for every backend at once, so no slice can say which variant's work they
  # did.
  defp server_pids!(conn) do
    %{rows: rows} =
      Postgrex.query!(
        conn,
        """
        SELECT backend_type, pid FROM pg_stat_activity
        WHERE backend_type IN ('checkpointer', 'walwriter')
        """,
        []
      )

    if length(rows) != 2 do
      raise "expected one checkpointer and one WAL writer, found: #{inspect(rows)}"
    end

    Map.new(rows, fn [type, pid] -> {type, pid} end)
  end

  # The stand-in for a node: hears the wakes all the time and works the final limit out while it's
  # told to.
  defp start_node(conn) do
    owner = self()

    process =
      spawn_link(fn ->
        reader = connect!()

        {:ok, notifications} =
          connection_opts()
          |> Keyword.put(:parameters, application_name: @listener_name)
          |> Postgrex.Notifications.start_link()

        {:ok, _ref} = Postgrex.Notifications.listen(notifications, Oplog.channel())
        send(owner, {:listening, self(), backend_pid(reader)})

        node_loop(%{
          limit: FinalLimit.new(),
          reader: reader,
          recheck_scheduled?: false,
          rounds: 0,
          rounds?: false
        })
      end)

    reader =
      receive do
        {:listening, ^process, reader} -> reader
      end

    # This connection takes no queries, so it can't be asked for its backend.
    %{rows: [[listener]]} =
      Postgrex.query!(
        conn,
        """
        SELECT pid FROM pg_stat_activity
        WHERE application_name = $1 AND datname = current_database()
        """,
        [@listener_name]
      )

    %{listener: listener, process: process, reader: reader}
  end

  defp node_loop(state) do
    receive do
      {:set_rounds, from, rounds?} ->
        send(from, {:rounds, self(), state.rounds})
        node_loop(%{state | rounds: 0, rounds?: rounds?})

      :recheck ->
        node_loop(wake_up(%{state | recheck_scheduled?: false}))

      {:notification, _connection, _ref, _channel, _payload} ->
        node_loop(wake_up(state))
    end
  end

  # As the dispatcher does it: the wakes that queued up meanwhile share one round, and one more look
  # is due while a round waits for a save.
  defp wake_up(state) do
    drain_wakes()

    if state.rounds?, do: run_round(state), else: state
  end

  defp drain_wakes do
    receive do
      {:notification, _connection, _ref, _channel, _payload} -> drain_wakes()
    after
      0 -> :ok
    end
  end

  defp run_round(state) do
    limit = Connection.with_connection(state.reader, fn -> FinalLimit.advance(state.limit) end)
    recheck? = FinalLimit.waiting?(limit)

    if recheck? and not state.recheck_scheduled? do
      Process.send_after(self(), :recheck, @recheck_interval_ms)
    end

    %{
      state
      | limit: limit,
        recheck_scheduled?: state.recheck_scheduled? or recheck?,
        rounds: state.rounds + 1
    }
  end

  # Turns the node's rounds on or off and returns how many it ran since the last time, once the one
  # under way is over.
  defp set_rounds(node, rounds?) do
    send(node.process, {:set_rounds, self(), rounds?})

    process = node.process

    receive do
      {:rounds, ^process, rounds} -> rounds
    end
  end

  # One cycle more than asked for: the first one warms the connections up and isn't counted.
  defp run_cycles(conn, variants, tables, context, opts) do
    slice_ms = opts[:save_slice] * 1_000

    _warm_up = run_cycle(conn, 0, variants, tables, context, slice_ms)

    Enum.map(1..opts[:save_cycles], fn number ->
      cycle = run_cycle(conn, number, variants, tables, context, slice_ms)
      IO.puts("  cycle #{number}: #{cycle_summary(cycle)}")

      cycle
    end)
  end

  # Vacuumed between cycles rather than slices, so the rows a slice leaves dead count against the
  # variant that left them.
  defp run_cycle(conn, number, variants, tables, context, slice_ms) do
    Postgrex.query!(conn, "VACUUM ANALYZE #{Enum.join(tables, ", ")}", [], timeout: :infinity)

    @variants
    |> Paired.order(number)
    |> Map.new(&{&1, run_slice(variants[&1], context, slice_ms)})
  end

  defp run_slice(variant, context, slice_ms) do
    pids = variant.pids ++ Map.values(context.server_pids)

    # Every count is per slice, so the ones from before it go.
    set_rounds(context.node, variant.rounds?)
    before = ProcessCost.read!(context.process_cost, pids)

    {{latencies, elapsed_ms}, lock} =
      Lock.with_sampler(fn ->
        started_at = System.monotonic_time(:microsecond)
        latencies = save_all(variant, slice_ms)

        {latencies, (System.monotonic_time(:microsecond) - started_at) / 1_000}
      end)

    rounds = set_rounds(context.node, false)
    later = ProcessCost.read!(context.process_cost, pids)

    saves = length(latencies)
    cost = cost(before, later, variant.pids)

    %{
      cpu: cost.cpu_ms / saves,
      instructions: cost.instructions / saves,
      latencies: latencies,
      lock: lock,
      per_second: saves * 1_000 / elapsed_ms,
      rounds_per_second: rounds * 1_000 / elapsed_ms,
      server_cpu: server_cpu(before, later, context.server_pids, saves),
      wait_ratio: ProcessCost.wait_ratio(cost),
      wall: elapsed_ms * length(variant.writers) / saves
    }
  end

  defp server_cpu(before, later, server_pids, saves) do
    Map.new(server_pids, fn {type, pid} ->
      {type, cost(before, later, [pid]).cpu_ms / saves}
    end)
  end

  defp cost(before, later, pids) do
    before_pids = Map.take(before, pids)
    later_pids = Map.take(later, pids)

    ProcessCost.cost(before_pids, later_pids)
  end

  # Runs every writer of the variant for the given time and returns how long each save took, in
  # milliseconds.
  defp save_all(variant, slice_ms) do
    deadline = System.monotonic_time(:millisecond) + slice_ms

    variant.writers
    |> Task.async_stream(&save_until(&1, variant.statements, deadline, []),
      max_concurrency: length(variant.writers),
      timeout: :infinity
    )
    |> Enum.flat_map(fn {:ok, latencies} -> latencies end)
  end

  defp save_until(writer, statements, deadline, latencies) do
    if System.monotonic_time(:millisecond) >= deadline do
      latencies
    else
      card_id = elem(writer.card_ids, rem(length(latencies), tuple_size(writer.card_ids)))
      started_at = System.monotonic_time(:microsecond)
      :ok = save(writer.connection, statements, card_id)
      latency = (System.monotonic_time(:microsecond) - started_at) / 1_000

      save_until(writer, statements, deadline, [latency | latencies])
    end
  end

  defp save(connection, statements, card_id) do
    saved_at = DateTime.utc_now()

    # As in a real save, so Postgres logs as much of the row as it would for one.
    values = %{
      card_id: card_id,
      revision: DateTime.to_unix(saved_at, :microsecond),
      saved_at: saved_at,
      title: new_title()
    }

    {:ok, _number} =
      Postgrex.transaction(connection, fn transaction ->
        Enum.reduce(statements, nil, &run_statement(transaction, &1, values, &2))
      end)

    :ok
  end

  defp new_title do
    bytes = :crypto.strong_rand_bytes(8)

    Base.encode16(bytes, case: :lower)
  end

  # Returns the number the row was given, once the row's statement has run. A statement touching
  # another number of rows than the traced one did fails the match, since it did other work.
  defp run_statement(transaction, statement, values, number) do
    %{num_rows: num_rows} = statement
    params = swap(statement.params, Map.put(values, :row_number, number))

    case Postgrex.query(transaction, statement.sql, params) do
      {:ok, %{columns: ["server_updated_seq"], num_rows: ^num_rows, rows: [[number]]}} -> number
      {:ok, %{num_rows: ^num_rows}} -> number
    end
  end

  defp cycle_summary(cycle) do
    ratios =
      for name <- [:shipped, :base_again] do
        wall = cycle[name].wall / cycle.base.wall
        cpu = cycle[name].cpu / cycle.base.cpu

        "#{label(name)} wall x#{Float.round(wall, 3)} CPU x#{Float.round(cpu, 3)}"
      end

    waits =
      Enum.map_join(@variants, ", ", &"#{label(&1)} #{Float.round(cycle[&1].wait_ratio, 2)}")

    "#{Enum.join(ratios, ", ")}, wait per CPU: #{waits}"
  end

  defp label(:base), do: "base"

  defp label(:base_again), do: "base again"

  defp label(:shipped), do: "shipped"

  defp write_section!(cycles, writers, run_line, opts) do
    comparison = Paired.compare(cycles, :shipped, :base, :base_again)
    {_verdict, line} = Paired.verdict(comparison, @target)
    figure = "An update with the numbers, against one without: #{line}."

    IO.puts(figure)
    IO.puts("  #{comparison.dropped} of #{comparison.cycles} cycles dropped")

    Report.write_case!(
      "save_cost",
      "The cost of the sequence numbers in a save",
      run_line,
      options(comparison, writers, opts) ++ foreign_lock_option(cycles),
      figure,
      [
        {"An update against base", ratio_columns(), ratio_rows(comparison)},
        {"An update by variant", variant_columns(),
         Enum.map(@variants, &variant_row(&1, cycles, comparison, writers))}
      ],
      figure_label: "Verdict"
    )
  end

  defp options(comparison, writers, opts) do
    [
      "#{writers} #{if writers == 1, do: "writer", else: "writers"} at once, each on " <>
        "#{@cards_per_writer} cards of its own, replaying the statements of one `DB.update!`",
      "#{comparison.cycles} cycles of one #{opts[:save_slice]} s slice per variant, " <>
        "#{comparison.dropped} dropped because the wait for a core differed between their slices",
      ~s("base" saves without the numbers, "base again" is the same on connections and a table of ) <>
        ~s(its own, and "shipped" is what the library runs, with one reader working the final limit ) <>
        "out as a node does",
      "the target is at most #{round(@target * 100)}% more, for wall time and CPU time both"
    ]
  end

  # The lock is one for the whole server, so writers of another database would take it too.
  defp foreign_lock_option(cycles) do
    foreign =
      cycles
      |> Enum.flat_map(&Map.values/1)
      |> mean(& &1.lock.foreign)

    percent = Float.round(foreign * 100, 1)

    if percent > 0 do
      [
        "**another database held the notify lock in #{percent}% of the samples, so other work " <>
          "was in the way**"
      ]
    else
      []
    end
  end

  defp ratio_columns do
    [
      "Figure",
      "Median",
      "Mean",
      "95% interval of the mean",
      "Mean over all cycles"
    ]
  end

  defp ratio_rows(comparison) do
    for {name, kept, all} <- [
          {:shipped, comparison.kept, comparison.all},
          {:base_again, comparison.null, comparison.null_all}
        ],
        {figure, title} <- [wall: "wall time", cpu: "CPU time"] do
      %{high: high, low: low, mean: mean, median: median} = kept[figure]

      [
        "#{label(name)}, #{title}",
        ratio(median),
        ratio(mean),
        low && "#{ratio(low)} to #{ratio(high)}",
        ratio(all[figure].mean)
      ]
    end
  end

  # Three decimals, since the target is 5% and `Report.cell/1` keeps two.
  defp ratio(nil), do: nil

  defp ratio(value), do: :erlang.float_to_binary(value, decimals: 3)

  defp variant_columns do
    [
      "Variant",
      "Saves/s",
      "p50 ms",
      "p99 ms",
      "CPU ms per save",
      "Thousand instructions per save",
      "Wait for a core per CPU time",
      "Notify lock held",
      "Writers queued on it",
      "Limit rounds/s",
      "WAL writer CPU µs per save",
      "Checkpointer CPU µs per save"
    ]
  end

  defp variant_row(name, cycles, comparison, writers) do
    slices = Enum.map(cycles, & &1[name])
    latencies = Enum.flat_map(slices, & &1.latencies)

    [
      label(name),
      mean(slices, & &1.per_second),
      Measure.percentile(latencies, 50),
      Measure.percentile(latencies, 99),
      ratio(mean(slices, & &1.cpu)),
      mean(slices, & &1.instructions) / 1_000,
      comparison.median_loads[name] - 1,
      percent(mean(slices, & &1.lock.held)),
      percent(mean(slices, & &1.lock.queued) / writers),
      mean(slices, & &1.rounds_per_second),
      server_cell(slices, "walwriter"),
      server_cell(slices, "checkpointer")
    ]
  end

  defp server_cell(slices, type), do: mean(slices, & &1.server_cpu[type]) * 1_000

  defp mean(slices, figure), do: Enum.sum_by(slices, figure) / length(slices)

  defp percent(share), do: "#{round(share * 100)}%"
end
