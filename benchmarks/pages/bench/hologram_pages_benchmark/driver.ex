defmodule HologramPagesBenchmark.Driver do
  @moduledoc false

  # credo:disable-for-this-file Credo.Check.Refactor.IoPuts

  # What `mix run --no-start bench.exs` runs: builds the app against two Git refs of Hologram,
  # side a and side b, serves both in prod at once and measures their pages. See README.md.

  alias Hologram.DB.Mapper
  alias HologramPagesBenchmark.Browser
  alias HologramPagesBenchmark.Report
  alias HologramPagesBenchmark.RunLock
  alias HologramPagesBenchmark.Scenario
  alias HologramPagesBenchmark.Server
  alias HologramPagesBenchmark.Shell
  alias HologramPagesBenchmark.Side
  alias HologramPagesBenchmark.Verdict

  # The options and their defaults: the counted loads per side in each of the two passes, and the
  # warm-up loads per side before them.
  @defaults [dry_run: false, runs: 30, warmup: 5]

  # Every module a run calls.
  @run_modules [Browser, Report, RunLock, Scenario, Server, Shell, Side, Verdict]

  # The port a run holds so that no other can start, see RunLock.
  @lock_port 4099

  # Side a's port, then side b's.
  @server_ports [4100, 4101]

  @switches [app: :string, dry_run: :boolean, runs: :integer, scenario: :string, warmup: :integer]

  @doc """
  Runs the benchmark with the given command line arguments and returns :ok.
  """
  @spec main([String.t()]) :: :ok
  def main(argv) do
    # The app's own processes have no part in a run, and in dev they'd start Hologram's live reload
    # and database work for nothing.
    if List.keymember?(Application.started_applications(), :hologram_pages_benchmark, 0) do
      raise "run with --no-start, see README.md"
    end

    {:ok, _apps} = Application.ensure_all_started([:crypto, :inets, :postgrex])

    # Modules load when first called, so the report's would otherwise load after hours of measuring,
    # from whatever a compile in this folder left meanwhile.
    Code.ensure_all_loaded!(@run_modules)

    {refs, opts} = parse_options!(argv)

    repo_path = repo_path!()
    app_source = Path.expand(opts[:app] || File.cwd!())
    scenario_name = opts[:scenario] || default_scenario(opts[:app])
    scenario_path = Scenario.path(scenario_name)
    scenario = Scenario.load(scenario_path)

    bench_path = Path.expand("tmp/bench")

    new_sides =
      refs
      |> Enum.zip([:a, :b])
      |> Enum.map(fn {ref, name} -> Side.new(name, ref, repo_path, bench_path) end)

    # Cleared before anything else, so a load a run before left half done never carries over, and
    # a database that can't be reached fails the run before its builds.
    RunLock.claim!(@lock_port, @server_ports, &Shell.await_keepers!/0, fn ->
      if scenario.database, do: drop_databases!(scenario.database, new_sides)
      Browser.remove_profile!(bench_path)
    end)

    # Both sides build from one copy, since the app's folder may change during a run.
    app_version = Side.app_version(app_source)
    app_copy = copy_app!(app_source, bench_path)

    # The report names the version, so the copy must hold it.
    if Side.app_version(app_source) != app_version do
      raise "the app's commit or changes moved while it was copied, start the run again"
    end

    # Both before any build, so WORKTREE is what it was when the run started, not after side a's build.
    Enum.each(new_sides, &Side.export!(&1, repo_path))

    sides =
      Enum.map(new_sides, fn side ->
        IO.puts(
          "#{side.name}: building #{side.ref} (#{short(side.sha)}), log #{Side.build_log(side)}"
        )

        side = Side.build!(side, app_copy, scenario)

        IO.puts(
          "#{side.name}: built in #{side.build_ms} ms with Elixir #{side.elixir}, OTP #{side.otp}"
        )

        side
      end)

    servers = serve!(sides, scenario)

    try do
      Enum.each(servers, fn {side, server} ->
        IO.puts("#{side.name}: serving #{side.ref} at #{server.url}, log #{server.log}")
      end)

      if !opts[:dry_run] do
        run = %{
          app: app_source,
          app_version: app_version,
          date: Date.utc_today(),
          runs: opts[:runs],
          scenario: scenario_name,
          sides: sides,
          warmup: opts[:warmup]
        }

        measure!(run, servers, scenario, repo_path, bench_path)
      end

      :ok
    after
      # Both are asked to stop, whatever came of the first, and one that didn't has said so itself.
      results = Enum.map(servers, fn {_side, server} -> Server.stop(server) end)
      if Enum.all?(results, &(&1 == :ok)), do: IO.puts("Stopped both servers.")
    end
  end

  @doc """
  Returns the name of the database the given side's server uses, given the scenario's database.
  """
  @spec database_name(String.t(), Side.t()) :: String.t()
  def database_name(database, side), do: "#{database}_#{side.name}"

  # Copies the app into the bench folder, in place of an earlier run's copy, and returns its path.
  defp copy_app!(app_source, bench_path) do
    app_copy = Path.join(bench_path, "app")
    log = Path.join(bench_path, "app-copy.log")

    File.rm_rf!(app_copy)
    File.rm_rf!(log)

    :ok = Side.copy_app!(app_source, app_copy, log)

    app_copy
  end

  # The benchmark app's default scenario, or for an outside app the one named like its folder.
  defp default_scenario(nil), do: "pages"

  defp default_scenario(app) do
    app
    |> Path.expand()
    |> Path.basename()
  end

  defp drop_databases!(database, sides) do
    # Trapped while connecting, so a server that can't be reached fails the run with its reason
    # rather than the connection's exit signal.
    trap_exit = Process.flag(:trap_exit, true)

    result =
      Postgrex.start_link(
        backoff_type: :stop,
        database: "postgres",
        hostname: "localhost",
        password: "postgres",
        sync_connect: true,
        username: "postgres"
      )

    receive do
      {:EXIT, _pid, _reason} -> :ok
    after
      0 -> :ok
    end

    Process.flag(:trap_exit, trap_exit)

    conn =
      case result do
        {:ok, conn} -> conn
        {:error, error} -> raise "can't reach Postgres on localhost: #{describe(error)}"
      end

    Enum.each(sides, fn side ->
      name = database_name(database, side)

      # FORCE ends any session still connected, like a server a run killed before it closed.
      Postgrex.query!(
        conn,
        "DROP DATABASE IF EXISTS #{Mapper.quote_identifier(name)} WITH (FORCE)",
        []
      )
    end)

    GenServer.stop(conn)
  end

  defp parse_options!(argv) do
    case OptionParser.parse(argv, strict: @switches) do
      {opts, [ref_a, ref_b], []} ->
        opts = Keyword.merge(@defaults, opts)

        if opts[:runs] < 1 or opts[:warmup] < 0 do
          raise ArgumentError, "--runs takes 1 or more, --warmup 0 or more"
        end

        {[ref_a, ref_b], opts}

      {_opts, _refs, []} ->
        raise ArgumentError,
              "give two refs: mix run --no-start bench.exs <ref_a> <ref_b> [options]"

      {_opts, _refs, invalid} ->
        raise ArgumentError, "invalid options: #{inspect(invalid)}"
    end
  end

  defp repo_path! do
    case System.cmd("git", ["rev-parse", "--show-toplevel"], stderr_to_stdout: true) do
      {path, 0} -> String.trim(path)
      {output, _status} -> raise "run it inside the Hologram repo:\n\n#{output}"
    end
  end

  # Starts both sides' servers, stopping the first when the second fails to start.
  defp serve!(sides, scenario) do
    # Not the home page, which an app may not have.
    %{path: page_path} = List.first(scenario.pages, %{path: "/"})

    sides
    |> Enum.zip(@server_ports)
    |> Enum.reduce([], fn {side, port}, started ->
      env =
        if scenario.database,
          do: [{"BENCH_DATABASE", database_name(scenario.database, side)}],
          else: []

      log = Path.join(side.log_dir, "#{side.name}-server.log")

      try do
        [{side, Server.start!(side.app_path, port, page_path, log, env)} | started]
      rescue
        error ->
          Enum.each(started, fn {_side, server} -> Server.stop(server) end)
          reraise error, __STACKTRACE__
      end
    end)
    |> Enum.reverse()
  end

  # The load average is read before the browser starts, as a sign of how busy the machine was.
  defp measure!(run, servers, scenario, repo_path, bench_path) do
    load_average = load_average()
    urls = Enum.map(servers, fn {side, server} -> {side.name, server.url} end)
    timed = Enum.count(scenario.pages, &Scenario.timed?/1)

    IO.puts(
      "Measuring the sizes of #{length(scenario.pages)} pages and the timings of #{timed}, " <>
        "log #{bench_path}/browser.log"
    )

    browser =
      Browser.measure!(
        urls,
        scenario.pages,
        [runs: run.runs, warmup: run.warmup],
        repo_path,
        bench_path
      )

    report =
      run
      |> Map.merge(%{browser: browser, load_average: load_average, machine: machine()})
      |> Report.render()

    file_name = Report.file_name(run.date, run.scenario, run.sides)
    report_path = Report.save!(report, "results", file_name)

    IO.puts("Report: #{Path.expand(report_path)}")
  end

  defp describe(error) when is_exception(error), do: Exception.message(error)

  defp describe(error), do: inspect(error)

  # The 1, 5 and 15 minute load averages, as uptime prints them.
  defp load_average do
    {output, _status} = System.cmd("uptime", [], stderr_to_stdout: true)

    case Regex.run(~r/load averages?: (.+)$/, String.trim(output)) do
      [_match, averages] -> averages
      nil -> "unknown"
    end
  end

  # The OS and architecture, and on macOS the CPU and memory.
  defp machine do
    {os, 0} = System.cmd("uname", ["-srm"])

    details =
      case :os.type() do
        {:unix, :darwin} ->
          cpu = sysctl("machdep.cpu.brand_string")
          memory = sysctl("hw.memsize")
          gib = if memory, do: "#{div(String.to_integer(memory), 1024 ** 3)} GiB", else: nil
          Enum.reject([cpu, gib], &is_nil/1)

        _os ->
          []
      end

    Enum.join([String.trim(os) | details], ", ")
  end

  defp short(sha), do: String.slice(sha, 0, 7)

  defp sysctl(name) do
    case System.cmd("sysctl", ["-n", name], stderr_to_stdout: true) do
      {value, 0} -> String.trim(value)
      _error -> nil
    end
  end
end
