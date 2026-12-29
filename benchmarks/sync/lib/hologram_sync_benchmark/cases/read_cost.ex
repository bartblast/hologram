defmodule HologramSyncBenchmark.Cases.ReadCost do
  @moduledoc false

  # credo:disable-for-this-file Credo.Check.Refactor.IoPuts

  use Hologram.DB

  # What the server sequence numbers cost when rows are read: in a query sorted by one, and in a page
  # that shows rows.
  #
  # First, a query sorted by a number, against the same query sorted by an integer attribute. #1784
  # sets no target for it, so the case reports the ratios and no verdict. Each query takes the first
  # rows of a big table by one of three sort keys, and each key has an index of its own, which the
  # build makes from the queries of `EntriesPage`. The build reads every query in the app, this
  # module's too, and an index covering more than its sort key would make that variant cheaper, so a
  # query added here must not need one. One process on the
  # server node reads through `DB.read`, and four variants take turns in short slices (see
  # `Paired`): the sort by position, the base, twice, which shows how far two equal variants come
  # out apart, and the sorts by the two numbers.
  #
  # The rows are written one after another, so all three keys follow the order the rows are stored
  # in, and none of the indexes has it easier. A number above the final limit reads as nil and its
  # row isn't in a query sorted by it, so the log keeps the seeding's entries, which the limit is
  # worked out from, and the slices wait until a write made after the seeding is final.
  #
  # Then, loads of the board page with a few and with many cards, against the same loads without the
  # numbers, where the target is at most 5% more (#1784). The base takes the two columns out of the
  # server node's mapping, which every query is compiled from and every row decoded by, so its
  # queries don't select them and its rows hold nil. Three variants take turns: the base, twice, and
  # what the library runs.
  #
  # CPU is that of the server node and of its Postgres backends.

  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.QueryCompiler
  alias Hologram.Entity
  alias Hologram.Query.Stage
  alias Hologram.Sync.FinalSeq
  alias HologramSyncBenchmark.Entities.Card
  alias HologramSyncBenchmark.Entities.Entry
  alias HologramSyncBenchmark.Measure
  alias HologramSyncBenchmark.Paired
  alias HologramSyncBenchmark.Peer
  alias HologramSyncBenchmark.ProcessCost
  alias HologramSyncBenchmark.Report
  alias HologramSyncBenchmark.Seed
  alias HologramSyncBenchmark.Seeding
  alias HologramSyncBenchmark.Writer

  @board_path "/board"

  @final_poll_ms 10

  # How long the write made after the seeding may take to be final.
  @final_wait_ms 30_000

  @http_timeout_ms 30_000

  # With only a few pages of rows Postgres can find it cheaper to read and sort the whole table than
  # to use an index.
  @min_entries 500

  # How many rows each query takes.
  @page_size 50

  @page_variants [:base, :shipped, :base_again]

  @sequence_keys [~s("server_created_seq":), ~s("server_updated_seq":)]

  @sort_variants [:position, :created_seq, :position_again, :updated_seq]

  # The most the numbers may add to a page load.
  @target 0.05

  # Page loads of a slice made before it's measured, since the first ones after the mapping changed
  # and on a new connection cost more.
  @untimed_loads 2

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
    :ok = ProcessCost.check_instructions!(process_cost)
    :ok = Report.check_readme!()
    run_line = Report.run_line(conn)

    if opts[:entries] < @min_entries do
      raise ArgumentError,
            "--entries must be at least #{@min_entries}, or Postgres may not use the indexes"
    end

    sorted = summarize_sorted(run_sorted(conn, process_cost, opts))

    pages =
      Enum.map(opts[:page_cards], fn count ->
        summarize_pages(count, run_pages(conn, process_cost, count, opts))
      end)

    write_section!(sorted, pages, run_line, opts)
    ProcessCost.stop(process_cost)
  end

  @doc """
  Loads every module of the node's applications, as a release does at boot, and returns :ok. Runs on
  the server node.

  The node loads a module at its first call, and some that rows are made of are never called, like
  the struct of a row's metadata. Hologram asks every struct it renders whether it's an entity, and
  for a module that isn't loaded the answer comes from its file, found anew for every row. That took
  30 times as long as the rest of a page with 2,000 cards, and hid what the numbers add.
  """
  @spec load_modules! :: :ok
  def load_modules! do
    modules =
      Enum.flat_map(Application.loaded_applications(), fn {app, _description, _version} ->
        Application.spec(app, :modules)
      end)

    :ok = :code.ensure_modules_loaded(modules)
  end

  @doc """
  Writes to the given entity type's last row by position and waits until that write, and so every
  one before it, is final on this node, and returns :ok. Runs on the server node.

  The last one, since the write gives it a new number, which leaves it last by every sort key.
  """
  @spec settle!(module) :: :ok
  def settle!(entity_type) do
    table = Hologram.DB.table_name(entity_type)

    # In SQL, since the build can't read a query whose entity type is a variable.
    %{rows: [[uuid]]} =
      Hologram.DB.sql!(
        ~s(SELECT "id" FROM "#{Hologram.DB.schema_name()}"."#{table}" ORDER BY "position" DESC LIMIT 1)
      )

    id = Entity.uuid_to_id(uuid)
    :ok = Writer.warm_up(entity_type, id, :title, "warm-up")

    await_final!(entity_type, id, System.monotonic_time(:millisecond) + @final_wait_ms)
  end

  defp await_final!(entity_type, id, deadline) do
    cond do
      numbered?(Hologram.DB.read(entity_type, id)) ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        raise "the numbers of a write weren't final after #{@final_wait_ms} ms, which a save " <>
                "still running in the same database can cause"

      true ->
        Process.sleep(@final_poll_ms)
        await_final!(entity_type, id, deadline)
    end
  end

  defp numbered?(row) do
    is_integer(row.server_created_seq) and is_integer(row.server_updated_seq)
  end

  defp check_queries!(peer) do
    Enum.each(@sort_variants, &(:ok = Peer.rpc(peer, __MODULE__, :check_query!, [&1])))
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

  defp run_sorted(conn, process_cost, opts) do
    count = opts[:entries]
    slice_ms = opts[:read_slice] * 1_000

    table =
      Seeding.seed_keeping_log!(conn, fn peer ->
        :ok = Peer.rpc(peer, Seed, :entries, [count])

        Seeding.table_name(peer, Entry)
      end)

    :ok = Seeding.check_rows!(conn, table, count)

    Peer.with_peer(fn peer ->
      :ok = Peer.rpc(peer, __MODULE__, :load_modules!, [])
      :ok = Peer.rpc(peer, __MODULE__, :settle!, [Entry])
      check_queries!(peer)

      run_slice = &sorted_slice(peer, process_cost, &2, &1, slice_ms)
      cycles = run_cycles(conn, peer, @sort_variants, opts[:read_cycles], run_slice)
      check_queries!(peer)

      cycles
    end)
  end

  defp sorted_slice(peer, process_cost, processes, name, slice_ms) do
    measure_slice(process_cost, processes, fn ->
      {latencies, elapsed_ms} = Peer.rpc(peer, __MODULE__, :read_for, [name, slice_ms])

      {latencies, elapsed_ms, nil}
    end)
  end

  defp run_pages(conn, process_cost, count, opts) do
    slice_ms = opts[:read_slice] * 1_000

    table =
      Seeding.seed_keeping_log!(conn, fn peer ->
        :ok = Peer.rpc(peer, Seed, :cards, [Card, count])

        Seeding.table_name(peer, Card)
      end)

    :ok = Seeding.check_rows!(conn, table, count)

    IO.puts("A page with #{count} cards")

    Peer.with_peer(fn peer ->
      :ok = Peer.rpc(peer, __MODULE__, :load_modules!, [])
      :ok = Peer.rpc(peer, __MODULE__, :settle!, [Card])

      mapping_key = Peer.rpc(peer, Hologram.DB, :mapping_key, [])
      shipped = Peer.rpc(peer, Hologram.DB, :mapping, [])
      base = without_numbers(shipped)
      mappings = %{base: base, base_again: base, shipped: shipped}
      put_mapping = &(:ok = Peer.rpc(peer, :persistent_term, :put, [mapping_key, &1]))

      headers = session_headers!(peer)

      run_slice = fn name, processes ->
        put_mapping.(mappings[name])
        page_slice(peer, process_cost, processes, headers, {name, count}, slice_ms)
      end

      try do
        run_cycles(conn, peer, @page_variants, opts[:page_cycles], run_slice)
      after
        put_mapping.(shipped)
      end
    end)
  end

  defp without_numbers(mapping) do
    Map.new(mapping, fn {entity_type, entity_mapping} ->
      columns = Enum.reject(entity_mapping.columns, &Mapper.sequence?/1)

      {entity_type, %{entity_mapping | columns: columns}}
    end)
  end

  # Loads the page over and over on one connection for the slice's length. The pages are kept and
  # checked only after the slice, so checking them isn't in its time.
  defp page_slice(peer, process_cost, processes, headers, {name, count}, slice_ms) do
    http =
      Enum.reduce(1..@untimed_loads, open_connection!(peer), fn _number, http ->
        {http, _response} = load_page!(http, headers)

        http
      end)

    measured =
      measure_slice(process_cost, processes, fn ->
        started_at = System.monotonic_time(:microsecond)
        {loads, last_http} = load_until(http, headers, started_at + slice_ms * 1_000, [])
        elapsed_ms = (System.monotonic_time(:microsecond) - started_at) / 1_000
        {latencies, pages} = Enum.unzip(loads)

        {latencies, elapsed_ms, %{http: last_http, pages: pages}}
      end)

    {%{http: last_http, pages: pages}, slice} = Map.pop!(measured, :extra)
    {:ok, _closed} = Mint.HTTP.close(last_http)

    bodies = Enum.map(pages, &IO.iodata_to_binary/1)
    Enum.each(bodies, &check_page!(&1, name, count))

    Map.put(slice, :bytes, Enum.sum_by(bodies, &byte_size/1) / length(bodies))
  end

  # Every card is on the page, with both its numbers in a shipped one, and neither in a base one,
  # which still spells the two keys, as null. A limit in doubt (see `Hologram.Sync.FinalSeq`) hides
  # the numbers for a while, which this catches too.
  defp check_page!(body, name, count) do
    keys = count_matches(body, @sequence_keys)
    nulls = count_matches(body, Enum.map(@sequence_keys, &(&1 <> "null")))
    expected_nulls = if name == :shipped, do: 0, else: 2 * count

    if keys != 2 * count or nulls != expected_nulls do
      raise "a page of the variant #{label(name)} with #{count} cards spelled #{keys} numbers, " <>
              "#{nulls} of them null, not #{2 * count} and #{expected_nulls}"
    end
  end

  defp count_matches(body, patterns) do
    body
    |> :binary.matches(patterns)
    |> length()
  end

  defp load_until(http, headers, deadline, loads) do
    started_at = System.monotonic_time(:microsecond)

    if started_at >= deadline do
      {loads, http}
    else
      {next_http, response} = load_page!(http, headers)
      latency = (System.monotonic_time(:microsecond) - started_at) / 1_000

      load_until(next_http, headers, deadline, [{latency, response.body} | loads])
    end
  end

  # The session cookie of a first load, sent with every other one, as a browser does.
  defp session_headers!(peer) do
    {http, response} =
      peer
      |> open_connection!()
      |> load_page!([])

    {:ok, _closed} = Mint.HTTP.close(http)

    cookies =
      for {"set-cookie", value} <- response.headers do
        value
        |> String.split(";")
        |> hd()
      end

    if cookies == [], do: raise("the page set no session cookie")

    [{"cookie", Enum.join(cookies, "; ")}]
  end

  defp open_connection!(peer) do
    uri =
      peer
      |> Peer.base_url()
      |> URI.parse()

    {:ok, http} =
      Mint.HTTP.connect(:http, uri.host, uri.port,
        mode: :passive,
        transport_opts: [timeout: @http_timeout_ms]
      )

    http
  end

  # The body comes as the chunks it arrived in, so putting them together isn't in the page's time.
  defp load_page!(http, headers) do
    {:ok, requested_http, ref} = Mint.HTTP.request(http, "GET", @board_path, headers, nil)

    receive_page!(requested_http, ref, %{body: [], headers: [], status: nil})
  end

  defp receive_page!(http, ref, response) do
    {:ok, next_http, parts} = Mint.HTTP.recv(http, 0, @http_timeout_ms)

    received =
      Enum.reduce(parts, response, fn
        {:data, ^ref, data}, response -> %{response | body: [response.body, data]}
        {:headers, ^ref, headers}, response -> %{response | headers: headers}
        {:status, ^ref, status}, response -> %{response | status: status}
        {:done, ^ref}, response -> response
      end)

    cond do
      {:done, ref} not in parts -> receive_page!(next_http, ref, received)
      received.status == 200 -> {next_http, received}
      true -> raise "the page answered with status #{received.status}"
    end
  end

  # One cycle more than asked for: the first one warms the node and its connections up and isn't
  # counted.
  defp run_cycles(conn, peer, variants, count, run_slice) do
    _warm_up = run_cycle(variants, 0, run_slice, processes(conn, peer))

    # Read after the warm-up, so a connection the node opened meanwhile is in.
    processes = processes(conn, peer)

    Enum.map(1..count, fn number ->
      cycle = run_cycle(variants, number, run_slice, processes)
      IO.puts("  cycle #{number}: #{cycle_summary(variants, cycle)}")

      cycle
    end)
  end

  defp run_cycle(variants, number, run_slice, processes) do
    variants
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

  # Runs the given function and returns what each operation it did cost. It returns how long each took
  # and all of them together, in milliseconds, and what the slice should keep under `:extra`.
  defp measure_slice(process_cost, processes, fun) do
    pids = [processes.node | processes.backends]

    before = ProcessCost.read!(process_cost, pids)
    {latencies, elapsed_ms, extra} = fun.()
    later = ProcessCost.read!(process_cost, pids)

    operations = length(latencies)
    cost = ProcessCost.cost(before, later)

    backends_before = Map.take(before, processes.backends)
    backends_later = Map.take(later, processes.backends)
    backends_cost = ProcessCost.cost(backends_before, backends_later)

    %{
      backends_cpu: backends_cost.cpu_ms / operations,
      cpu: cost.cpu_ms / operations,
      extra: extra,
      instructions: cost.instructions / operations,
      latencies: latencies,
      per_second: operations * 1_000 / elapsed_ms,
      wait_ratio: ProcessCost.wait_ratio(cost),
      wall: elapsed_ms / operations
    }
  end

  # The base is the first of the variants.
  defp cycle_summary([base | others] = variants, cycle) do
    ratios =
      Enum.map_join(others, ", ", fn name ->
        wall = cycle[name].wall / cycle[base].wall
        cpu = cycle[name].cpu / cycle[base].cpu

        "#{label(name)} wall x#{Float.round(wall, 3)} CPU x#{Float.round(cpu, 3)}"
      end)

    waits =
      Enum.map_join(variants, ", ", &"#{label(&1)} #{Float.round(cycle[&1].wait_ratio, 2)}")

    "#{ratios}, wait per CPU: #{waits}"
  end

  defp label(:base), do: "base"

  defp label(:base_again), do: "base again"

  defp label(:position_again), do: "position again"

  defp label(:shipped), do: "shipped"

  defp label(name) do
    name
    |> sort_key()
    |> Atom.to_string()
  end

  defp summarize_pages(count, cycles) do
    comparison = Paired.compare(cycles, :shipped, :base, :base_again)
    {_verdict, verdict} = Paired.verdict(comparison, @target)
    title = "A page with #{count} cards"
    line = "#{title}, against one without the numbers: #{verdict}."
    dropped = "#{comparison.dropped} of #{comparison.cycles} with #{count} cards"
    median_loads = Paired.median_loads(cycles)

    IO.puts(line)
    IO.puts("  cycles dropped: #{dropped}")

    columns =
      "Variant"
      |> variant_columns("Loads", "load")
      |> Enum.concat(["Page bytes"])

    rows =
      Enum.map(@page_variants, fn name ->
        bytes = mean(Enum.map(cycles, & &1[name]), & &1.bytes)

        Enum.concat(variant_row(name, cycles, median_loads), [round(bytes)])
      end)

    %{
      dropped: dropped,
      figure: line,
      tables: [
        {"#{title}, against base", Paired.ratio_columns(),
         Paired.ratio_rows([{label(:shipped), comparison}], label(:base_again))},
        {"#{title}, by variant", columns, rows}
      ]
    }
  end

  defp summarize_sorted(cycles) do
    comparisons =
      for name <- [:created_seq, :updated_seq] do
        {label(name), Paired.compare(cycles, name, :position, :position_again)}
      end

    lines =
      Enum.map(comparisons, fn {label, comparison} ->
        "Sorted by `#{label}`, against by `position`: #{Paired.difference(comparison)}."
      end)

    dropped = Paired.dropped_text(comparisons)
    median_loads = Paired.median_loads(cycles)

    Enum.each(lines, &IO.puts/1)
    IO.puts("  cycles dropped: #{dropped}")

    %{
      dropped: dropped,
      figure: Enum.join(lines, " "),
      tables: [
        {"Against the sort by position", Paired.ratio_columns(),
         Paired.ratio_rows(comparisons, label(:position_again))},
        {"By sort key", variant_columns("Sorted by", "Reads", "read"),
         Enum.map(@sort_variants, &variant_row(&1, cycles, median_loads))}
      ]
    }
  end

  defp write_section!(sorted, pages, run_line, opts) do
    summaries = [sorted | pages]

    Report.write_case!(
      "read_cost",
      "The cost of the sequence numbers in reads",
      run_line,
      options(sorted, pages, opts),
      Enum.map_join(summaries, " ", & &1.figure),
      Enum.flat_map(summaries, & &1.tables),
      figure_label: "Difference"
    )
  end

  defp options(sorted, pages, opts) do
    page_counts = Enum.join(opts[:page_cards], " and ")

    [
      "sorted queries: #{opts[:entries]} rows, each query taking the first #{@page_size} by its " <>
        "sort key, from an index on it, read with `DB.read` by one process on the server node",
      "#{opts[:read_cycles]} cycles of one #{opts[:read_slice]} s slice per sort key",
      "cycles dropped from a comparison because the wait for a core differed between the slices " <>
        "it compares: #{sorted.dropped}",
      ~s("position again" is a second run of the sort by position in every cycle),
      "there's no target for the sorted queries, so no verdict",
      "page loads: `#{@board_path}` with #{page_counts} cards, loaded one after another on a " <>
        "kept-alive connection",
      "#{opts[:page_cycles]} cycles of one #{opts[:read_slice]} s slice per variant for each, " <>
        "dropped for the same reason: #{Enum.map_join(pages, " and ", & &1.dropped)}",
      ~s("base" is the page without the numbers read, "base again" a second run of it in every ) <>
        ~s(cycle, and "shipped" what the library runs),
      "the target for a page load is at most #{round(@target * 100)}% more, for wall time and " <>
        "CPU time both",
      "no client is connected and nothing is written during the slices"
    ]
  end

  defp variant_columns(first, operations, operation) do
    [
      first,
      "#{operations}/s",
      "p50 ms",
      "p99 ms",
      "CPU ms per #{operation}",
      "Of which Postgres",
      "Thousand instructions per #{operation}",
      "Wait for a core per CPU time"
    ]
  end

  defp variant_row(name, cycles, median_loads) do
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
      median_loads[name] - 1
    ]
  end

  defp mean(slices, figure), do: Enum.sum_by(slices, figure) / length(slices)
end
