defmodule HologramPagesBenchmark.Browser do
  @moduledoc false

  # Runs the browser part, benchmarks/javascript/pages/browser.mjs, against both sides' servers.
  # It runs under the shell's keeper like the builds, so Chrome, which it starts in its own process
  # group, never outlives the run. Its output goes to a log, and what it measured to a JSON file.

  alias HologramPagesBenchmark.Scenario
  alias HologramPagesBenchmark.Shell

  # Chrome's throwaway profile, in the bench folder. The browser part removes it when it ends, and
  # the next run when this one is interrupted.
  @profile "chrome-profile"

  @doc """
  Measures the given scenario pages on each side's server, given as the side and the server's URL:
  every page's bundle sizes, then the timed pages' timings, the given warm-up loads per side, then
  two passes of the given runs per side. Returns what the browser part wrote: Chrome's and Node's
  versions, per page each side's bundle files with their sizes, and the timings, per timed page
  the measurements taken once per load and each counted load's side, pass and samples, or the
  reason they were skipped. Raises with the end
  of its log when it fails.
  """
  @spec measure!([{atom, String.t()}], [map], keyword, String.t(), String.t()) :: map
  def measure!(sides, pages, opts, repo_path, bench_path) do
    spec_path = Path.join(bench_path, "browser-spec.json")
    output_path = Path.join(bench_path, "browser-output.json")
    log = Path.join(bench_path, "browser.log")

    File.rm_rf!(output_path)
    File.rm_rf!(log)

    timed =
      pages
      |> Enum.filter(&Scenario.timed?/1)
      |> Enum.map(fn page ->
        steps = Map.get(page, :steps, [])

        %{
          navLink: Map.get(page, :nav_link),
          oneRun: Map.get(page, :one_run, []),
          path: page.path,
          steps: Enum.map(steps, &Scenario.encode_step/1)
        }
      end)

    spec = %{
      output: output_path,
      pages: Enum.map(pages, & &1.path),
      profile: Path.join(bench_path, @profile),
      runs: Keyword.fetch!(opts, :runs),
      sides: Enum.map(sides, fn {name, url} -> %{name: name, url: url} end),
      timed: timed,
      warmup: Keyword.fetch!(opts, :warmup)
    }

    File.write!(spec_path, Jason.encode!(spec))

    # From the repo's root, so the Node its .tool-versions names runs it.
    script = Path.join(repo_path, "benchmarks/javascript/pages/browser.mjs")
    Shell.run!("node", [script, spec_path], repo_path, log)

    output_path
    |> File.read!()
    |> Jason.decode!()
  end

  @doc """
  Removes the Chrome profile an interrupted run left in the given bench folder, and returns :ok.
  """
  @spec remove_profile!(String.t()) :: :ok
  def remove_profile!(bench_path) do
    bench_path
    |> Path.join(@profile)
    |> File.rm_rf!()

    :ok
  end
end
