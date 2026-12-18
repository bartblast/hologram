defmodule HologramPagesBenchmark.Driver do
  @moduledoc false

  # credo:disable-for-this-file Credo.Check.Refactor.IoPuts

  # What `mix run --no-start bench.exs` runs: builds the app against two Git refs of Hologram,
  # side a and side b, serves both in prod at once and measures their pages. See README.md.

  alias Hologram.DB.Mapper
  alias HologramPagesBenchmark.Scenario
  alias HologramPagesBenchmark.Server
  alias HologramPagesBenchmark.Side

  # The options and their defaults: the counted loads per side in each of the two passes, and the
  # warm-up loads per side before them.
  @defaults [dry_run: false, runs: 30, warmup: 5]

  # Side a's port, side b's is the next one.
  @first_port 4100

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

    # Dropped before anything else, so a load a run before left half done never carries over, and
    # a database that can't be reached fails the run before its builds.
    if scenario.database, do: drop_databases!(scenario.database, new_sides)

    sides =
      Enum.map(new_sides, fn side ->
        IO.puts(
          "#{side.name}: building #{side.ref} (#{short(side.sha)}), log #{Side.build_log(side)}"
        )

        side = Side.build!(side, repo_path, app_source, scenario)

        IO.puts(
          "#{side.name}: built in #{side.build_ms} ms with Elixir #{side.elixir}, OTP #{side.otp}"
        )

        side
      end)

    serve(sides, scenario, opts)
  end

  @doc """
  Returns the name of the database the given side's server uses, given the scenario's database.
  """
  @spec database_name(String.t(), Side.t()) :: String.t()
  def database_name(database, side), do: "#{database}_#{side.name}"

  # The benchmark app's own scenario, or for an outside app the one named like its folder.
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
        {[ref_a, ref_b], Keyword.merge(@defaults, opts)}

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

  defp serve(sides, scenario, opts) do
    servers =
      sides
      |> Enum.with_index(@first_port)
      |> Enum.reduce([], fn {side, port}, started ->
        env =
          if scenario.database,
            do: [{"BENCH_DATABASE", database_name(scenario.database, side)}],
            else: []

        log = Path.join(side.log_dir, "#{side.name}-server.log")

        try do
          [{side, Server.start!(side.app_path, port, log, env)} | started]
        rescue
          error ->
            Enum.each(started, fn {_side, server} -> Server.stop(server) end)
            reraise error, __STACKTRACE__
        end
      end)
      |> Enum.reverse()

    try do
      Enum.each(servers, fn {side, server} ->
        IO.puts("#{side.name}: serving #{side.ref} at #{server.url}, log #{server.log}")
      end)

      if !opts[:dry_run] do
        raise ArgumentError, "measuring isn't built yet, run with --dry-run"
      end

      :ok
    after
      Enum.each(servers, fn {_side, server} -> Server.stop(server) end)
      IO.puts("Stopped both servers.")
    end
  end

  defp describe(error) when is_exception(error), do: Exception.message(error)

  defp describe(error), do: inspect(error)

  defp short(sha), do: String.slice(sha, 0, 7)
end
