defmodule HologramPagesBenchmark.Browser do
  @moduledoc false

  # Runs the browser part, benchmarks/javascript/pages/browser.mjs, against both sides' servers.
  # It runs under the shell's keeper like the builds, so Chrome, which it starts in its own process
  # group, never outlives the run. Its output goes to a log, and what it measured to a JSON file.

  alias HologramPagesBenchmark.Shell

  @doc """
  Measures the bundle sizes of the given pages on each side's server, given as the side and the
  server's URL, and returns what the browser part wrote: Chrome's and Node's versions and, per
  page, each side's bundle files with their sizes. Raises with the end of its log when it fails.
  """
  @spec measure!([{atom, String.t()}], [String.t()], String.t(), String.t()) :: map
  def measure!(sides, paths, repo_path, bench_path) do
    spec_path = Path.join(bench_path, "browser-spec.json")
    output_path = Path.join(bench_path, "browser-output.json")
    log = Path.join(bench_path, "browser.log")

    File.rm_rf!(output_path)
    File.rm_rf!(log)

    spec = %{
      output: output_path,
      pages: paths,
      sides: Enum.map(sides, fn {name, url} -> %{name: name, url: url} end)
    }

    File.write!(spec_path, Jason.encode!(spec))

    # From the repo's root, so the Node its .tool-versions names runs it.
    script = Path.join(repo_path, "benchmarks/javascript/pages/browser.mjs")
    Shell.run!("node", [script, spec_path], repo_path, log)

    output_path
    |> File.read!()
    |> Jason.decode!()
  end
end
