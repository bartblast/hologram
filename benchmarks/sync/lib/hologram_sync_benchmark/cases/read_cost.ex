defmodule HologramSyncBenchmark.Cases.ReadCost do
  @moduledoc false

  # credo:disable-for-this-file Credo.Check.Refactor.IoPuts

  use Hologram.DB

  # What a query sorted by a server sequence number costs, against the same query sorted by an
  # integer attribute. #1784 sets no target for it, so the case reports the ratios and no verdict.
  #
  # Each query takes the first rows of a big table by one of three sort keys, and each key has an
  # index of its own, which the build makes from the queries of `EntriesPage`. The build reads every
  # query in the app, this module's too, and an index covering more than its sort key would make
  # that variant cheaper, so a query added here must not need one. One process on the
  # server node reads through `DB.read`, and four variants take turns in short slices (see
  # `Paired`): the sort by position, the base, twice, which shows how far two equal variants come
  # out apart, and the sorts by the two numbers.
  #
  # The rows are written one after another, so all three keys follow the order the rows are stored
  # in, and none of the indexes has it easier. A number above the final limit reads as nil and its
  # row isn't in a query sorted by it, so the log keeps the seeding's entries, which the limit is
  # worked out from, and the slices wait until a write made after the seeding is final.
  #
  # CPU is that of the server node and of its Postgres backends.

  alias Hologram.DB.Connection
  alias Hologram.DB.QueryCompiler
  alias Hologram.Query.Stage
  alias Hologram.Sync.FinalSeq
  alias HologramSyncBenchmark.Entities.Entry
  alias HologramSyncBenchmark.Measure
  alias HologramSyncBenchmark.Paired
  alias HologramSyncBenchmark.Peer
  alias HologramSyncBenchmark.ProcessCost
  alias HologramSyncBenchmark.Report
  alias HologramSyncBenchmark.Seed
  alias HologramSyncBenchmark.Seeding
  alias HologramSyncBenchmark.Writer

  @final_poll_ms 10

  # How long the write made after the seeding may take to be final.
  @final_wait_ms 30_000

  # With only a few pages of rows Postgres can find it cheaper to read and sort the whole table than
  # to use an index.
  @min_entries 500

  # How many rows each query takes.
  @page_size 50

  @variants [:position, :created_seq, :position_again, :updated_seq]

  @doc """
  Raises unless the given variant's query returns a full page of rows with numbers, in the order of
  its sort key, and reads them from an index on that key alone, and returns :ok. Runs on the server
  node.

  Every query sorts by the id last, to break ties, which none of the indexes holds, so each plan
  sorts the rows of the index again, a few at a time (an incremental sort).
  """
  @spec check_query!(atom) :: :ok
  def check_query!(name) do
    key = sort_key(name)
    rows = read_page!(name)
    values = Enum.map(rows, &Map.fetch!(&1, key))

    if not Enum.all?(rows, &numbered?/1) do
      raise "the query sorted by #{key} returned rows whose numbers aren't final"
    end

    if values != Enum.sort(values), do: raise("the query sorted by #{key} is out of order")

    nodes =
      name
      |> explain!()
      |> plan_nodes()

    scans = for %{"Index Name" => index} <- nodes, do: index
    sorts = for %{"Node Type" => type} <- nodes, String.ends_with?(type, "Sort"), do: type

    if sorts != ["Incremental Sort"] or length(scans) != 1 or hd(scans) not in indexes_on(key) do
      raise "the query sorted by #{key} doesn't read an index on it alone: #{inspect(nodes)}"
    end

    :ok
  end

  @doc """
  Runs the given variant's query over and over for the given time, and returns how long each read
  took and all of them together, in milliseconds. Runs on the server node.
  """
  @spec read_for(atom, pos_integer) :: {[float], float}
  def read_for(name, slice_ms) do
    started_at = System.monotonic_time(:microsecond)
    latencies = read_until(name, started_at + slice_ms * 1_000, [])

    {latencies, (System.monotonic_time(:microsecond) - started_at) / 1_000}
  end

  @doc """
  Runs the read cost case with the given options, writes its section into the README, and returns
  :ok.
  """
  @spec run(pid, keyword) :: :ok
  def run(conn, opts) do
    # Started before the seeding, so a machine it can't run on fails at once.
    process_cost = ProcessCost.start!()
    :ok = Report.check_readme!()
    run_line = Report.run_line(conn)

    count = opts[:entries]

    if count < @min_entries do
      raise ArgumentError,
            "--entries must be at least #{@min_entries}, or Postgres may not use the indexes"
    end

    table =
      Seeding.seed_keeping_log!(conn, fn peer ->
        :ok = Peer.rpc(peer, Seed, :entries, [count])

        Seeding.table_name(peer, Entry)
      end)

    :ok = Seeding.check_rows!(conn, table, count)

    cycles =
      Peer.with_peer(fn peer ->
        :ok = Peer.rpc(peer, __MODULE__, :settle!, [])
        check_queries!(peer)
        cycles = run_cycles(conn, peer, process_cost, opts)
        check_queries!(peer)

        cycles
      end)

    write_section!(cycles, run_line, opts)
    ProcessCost.stop(process_cost)
  end

  @doc """
  Writes to the last entry and waits until that write, and so every one before it, is final on this
  node, and returns :ok. Runs on the server node.

  The last one, since the write gives it a new number, which leaves it last by every sort key.
  """
  @spec settle! :: :ok
  def settle! do
    %{id: id} =
      Entry
      |> sort(position: :desc)
      |> one()
      |> Hologram.DB.read()

    :ok = Writer.warm_up(Entry, id, :title, "warm-up")

    await_final!(id, System.monotonic_time(:millisecond) + @final_wait_ms)
  end

  defp await_final!(id, deadline) do
    cond do
      numbered?(Hologram.DB.read(Entry, id)) ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        raise "the numbers of a write weren't final after #{@final_wait_ms} ms, which a save " <>
                "still running in the same database can cause"

      true ->
        Process.sleep(@final_poll_ms)
        await_final!(id, deadline)
    end
  end

  defp numbered?(row) do
    is_integer(row.server_created_seq) and is_integer(row.server_updated_seq)
  end

  defp check_queries!(peer) do
    Enum.each(@variants, &(:ok = Peer.rpc(peer, __MODULE__, :check_query!, [&1])))
  end

  # The same queries as the page's, which the indexes are made for.
  defp query(:created_seq) do
    Entry
    |> sort(server_created_seq)
    |> take(50)
  end

  defp query(:updated_seq) do
    Entry
    |> sort(server_updated_seq)
    |> take(50)
  end

  defp query(_position) do
    Entry
    |> sort(position)
    |> take(50)
  end

  defp sort_key(:created_seq), do: :server_created_seq

  defp sort_key(:updated_seq), do: :server_updated_seq

  defp sort_key(_position), do: :position

  # Checked on every read, since a limit in doubt (see `Hologram.Sync.FinalSeq`) reads as 0 for a
  # while, and a query sorted by a number then returns nothing, very fast.
  defp read_page!(name) do
    rows =
      name
      |> query()
      |> Hologram.DB.read()

    if length(rows) != @page_size or not numbered?(hd(rows)) do
      raise "the query sorted by #{sort_key(name)} returned #{length(rows)} rows, or rows whose " <>
              "numbers aren't final"
    end

    rows
  end

  defp read_until(name, deadline, latencies) do
    started_at = System.monotonic_time(:microsecond)

    if started_at >= deadline do
      latencies
    else
      _rows = read_page!(name)
      latency = (System.monotonic_time(:microsecond) - started_at) / 1_000

      read_until(name, deadline, [latency | latencies])
    end
  end

  # The plan of the statement `DB.read` runs for the query, compiled the way it does.
  defp explain!(name) do
    term =
      name
      |> query()
      |> Stage.normalize()

    compiled = QueryCompiler.compile(term, Hologram.DB.mapping())

    params =
      Enum.map(compiled.params, fn
        :final_seq -> FinalSeq.current()
        {:value, value} -> value
      end)

    %{rows: [[[%{"Plan" => plan}]]]} =
      Connection.query!("EXPLAIN (FORMAT JSON) #{compiled.sql}", params)

    plan
  end

  defp plan_nodes(plan) do
    {children, node} = Map.pop(plan, "Plans", [])

    [node | Enum.flat_map(children, &plan_nodes/1)]
  end

  defp indexes_on(key) do
    statement = """
    SELECT index_class.relname
    FROM pg_index
    JOIN pg_class index_class ON index_class.oid = pg_index.indexrelid
    JOIN pg_class table_class ON table_class.oid = pg_index.indrelid
    JOIN pg_namespace ON pg_namespace.oid = table_class.relnamespace
    JOIN pg_attribute
      ON pg_attribute.attrelid = table_class.oid AND pg_attribute.attnum = pg_index.indkey[0]
    WHERE pg_namespace.nspname = $1 AND table_class.relname = $2 AND pg_attribute.attname = $3
      AND pg_index.indnatts = 1
    """

    params = [
      Hologram.DB.schema_name(),
      Hologram.DB.table_name(Entry),
      Atom.to_string(key)
    ]

    %{rows: rows} = Connection.query!(statement, params)

    List.flatten(rows)
  end

  # One cycle more than asked for: the first one warms the node and its connections up and isn't
  # counted.
  defp run_cycles(conn, peer, process_cost, opts) do
    slice_ms = opts[:read_slice] * 1_000
    run_slice = &run_slice(peer, process_cost, &1, &2, slice_ms)

    _warm_up = run_cycle(0, run_slice, processes(conn, peer))

    # Read after the warm-up, so a connection the node opened meanwhile is in.
    processes = processes(conn, peer)

    Enum.map(1..opts[:read_cycles], fn number ->
      cycle = run_cycle(number, run_slice, processes)
      IO.puts("  cycle #{number}: #{cycle_summary(cycle)}")

      cycle
    end)
  end

  defp run_cycle(number, run_slice, processes) do
    @variants
    |> Paired.order(number)
    |> Map.new(&{&1, run_slice.(&1, processes)})
  end

  # The OS processes of the server node: its own and those of every connection it holds, which are
  # all there are in the benchmark's database besides the driver's.
  defp processes(conn, peer) do
    %{rows: rows} =
      Postgrex.query!(
        conn,
        """
        SELECT pid FROM pg_stat_activity
        WHERE datname = current_database() AND backend_type = 'client backend'
          AND pid <> pg_backend_pid()
        """,
        []
      )

    node =
      peer
      |> Peer.rpc(:os, :getpid, [])
      |> List.to_integer()

    %{backends: List.flatten(rows), node: node}
  end

  defp run_slice(peer, process_cost, name, processes, slice_ms) do
    pids = [processes.node | processes.backends]

    before = ProcessCost.read!(process_cost, pids)
    {latencies, elapsed_ms} = Peer.rpc(peer, __MODULE__, :read_for, [name, slice_ms])
    later = ProcessCost.read!(process_cost, pids)

    reads = length(latencies)
    cost = ProcessCost.cost(before, later)

    backends_before = Map.take(before, processes.backends)
    backends_later = Map.take(later, processes.backends)
    backends_cost = ProcessCost.cost(backends_before, backends_later)

    %{
      backends_cpu: backends_cost.cpu_ms / reads,
      cpu: cost.cpu_ms / reads,
      instructions: cost.instructions / reads,
      latencies: latencies,
      per_second: reads * 1_000 / elapsed_ms,
      wait_ratio: ProcessCost.wait_ratio(cost),
      wall: elapsed_ms / reads
    }
  end

  defp cycle_summary(cycle) do
    ratios =
      for name <- [:created_seq, :updated_seq, :position_again] do
        wall = cycle[name].wall / cycle.position.wall
        cpu = cycle[name].cpu / cycle.position.cpu

        "#{label(name)} wall x#{Float.round(wall, 3)} CPU x#{Float.round(cpu, 3)}"
      end

    waits =
      Enum.map_join(@variants, ", ", &"#{label(&1)} #{Float.round(cycle[&1].wait_ratio, 2)}")

    "#{Enum.join(ratios, ", ")}, wait per CPU: #{waits}"
  end

  defp label(:position_again), do: "position again"

  defp label(name) do
    name
    |> sort_key()
    |> Atom.to_string()
  end

  defp write_section!(cycles, run_line, opts) do
    comparisons =
      for name <- [:created_seq, :updated_seq] do
        {label(name), Paired.compare(cycles, name, :position, :position_again)}
      end

    # Which cycles are dropped and the second base's figures are the same in both.
    [{_label, comparison} | _more] = comparisons

    lines =
      Enum.map(comparisons, fn {label, number_comparison} ->
        "Sorted by `#{label}`, against by `position`: #{Paired.difference(number_comparison)}."
      end)

    dropped = "#{comparison.dropped} of #{comparison.cycles} cycles dropped"

    Enum.each(lines, &IO.puts/1)
    IO.puts("  #{dropped}")

    Report.write_case!(
      "read_cost",
      "Queries sorted by the sequence numbers",
      run_line,
      options(dropped, opts),
      Enum.join(lines, " "),
      [
        {"Against the sort by position", Paired.ratio_columns(),
         Paired.ratio_rows(comparisons, label(:position_again))},
        {"By sort key", variant_columns(),
         Enum.map(@variants, &variant_row(&1, cycles, comparison))}
      ],
      figure_label: "Difference"
    )
  end

  defp options(dropped, opts) do
    [
      "#{opts[:entries]} rows, each query taking the first #{@page_size} by its sort key, from " <>
        "an index on it",
      "one process on the server node reading with `DB.read`, with no client connected",
      "#{opts[:read_cycles]} cycles of one #{opts[:read_slice]} s slice per sort key, " <>
        "#{dropped} because the wait for a core differed between their slices",
      ~s("position again" is a second run of the sort by position in every cycle),
      "there's no target, so no verdict"
    ]
  end

  defp variant_columns do
    [
      "Sorted by",
      "Reads/s",
      "p50 ms",
      "p99 ms",
      "CPU ms per read",
      "Of which Postgres",
      "Thousand instructions per read",
      "Wait for a core per CPU time"
    ]
  end

  defp variant_row(name, cycles, comparison) do
    slices = Enum.map(cycles, & &1[name])
    latencies = Enum.flat_map(slices, & &1.latencies)

    cpu =
      slices
      |> mean(& &1.cpu)
      |> Paired.format_ratio()

    backends_cpu =
      slices
      |> mean(& &1.backends_cpu)
      |> Paired.format_ratio()

    [
      label(name),
      mean(slices, & &1.per_second),
      Measure.percentile(latencies, 50),
      Measure.percentile(latencies, 99),
      cpu,
      backends_cpu,
      mean(slices, & &1.instructions) / 1_000,
      comparison.median_loads[name] - 1
    ]
  end

  defp mean(slices, figure), do: Enum.sum_by(slices, figure) / length(slices)
end
