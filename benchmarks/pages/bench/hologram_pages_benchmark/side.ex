defmodule HologramPagesBenchmark.Side do
  @moduledoc false

  # One side of a run, a or b: Hologram at one Git ref, exported into a folder of its own, and a
  # copy of the app built against it in prod, from scratch.
  #
  # A ref is exported read-only with git archive, so the run never checks anything out or changes
  # the repo. WORKTREE instead copies the working tree as it is, uncommitted changes included.
  # Folders are named by side, so two refs on one commit don't collide.

  alias HologramPagesBenchmark.Shell

  defstruct [
    :app_path,
    :build_ms,
    :elixir,
    :hologram_path,
    :log_dir,
    :name,
    :otp,
    :ref,
    :sha
  ]

  @type t :: %__MODULE__{
          app_path: String.t(),
          build_ms: non_neg_integer | nil,
          elixir: String.t() | nil,
          hologram_path: String.t(),
          log_dir: String.t(),
          name: :a | :b,
          otp: String.t() | nil,
          ref: String.t(),
          sha: String.t()
        }

  # What a copy of the app leaves out: build output, fetched deps, the app's own Git data, its
  # scratch folders and benchmark reports, and env files, which hold secrets a local run mustn't
  # use. A leading slash anchors a name to the app's root, so only the copy's own folders go.
  @app_excludes ["/.git", "/_build", "/deps", "/results", "/tmp", "node_modules", "*.env"]

  # What a WORKTREE export leaves out, at any depth: build output, fetched deps, and scratch
  # folders, which hold this run's own folders too.
  @worktree_excludes [".git", "_build", "deps", "node_modules", "tmp"]

  @worktree "WORKTREE"

  @doc """
  Returns the exclude patterns of a copy of the app.
  """
  @spec app_excludes :: [String.t()]
  def app_excludes, do: @app_excludes

  @doc """
  Returns the commit the app at the given path is at, as a short sha, and whether the app's folder
  has uncommitted changes, untracked files included. Returns nil when the folder isn't in Git.
  """
  @spec app_version(String.t()) :: %{changed?: boolean, sha: String.t()} | nil
  def app_version(app_path) do
    case System.cmd("git", ["rev-parse", "--short", "HEAD"], cd: app_path, stderr_to_stdout: true) do
      {sha, 0} ->
        # Asked for by name, since Git's own settings can leave untracked files out.
        args = ["status", "--porcelain", "--untracked-files=normal", "--", "."]
        {changes, 0} = System.cmd("git", args, cd: app_path)

        %{changed?: changes != "", sha: String.trim(sha)}

      _error ->
        nil
    end
  end

  @doc """
  Copies the app at the source path to the destination, which must not exist yet, leaving out what
  app_excludes/0 lists, appending rsync's output to the log, and returns :ok.
  """
  @spec copy_app!(String.t(), String.t(), String.t()) :: :ok
  def copy_app!(source, destination, log) do
    rsync!(source, destination, @app_excludes, log)
  end

  @doc """
  Returns the side for the given name and ref, with the folders it exports and builds into under
  the given bench folder. Raises when the ref names no commit.
  """
  @spec new(:a | :b, String.t(), String.t(), String.t()) :: t
  def new(name, ref, repo_path, bench_path) do
    %__MODULE__{
      app_path: Path.join(bench_path, "#{name}-app"),
      hologram_path: Path.join(bench_path, "#{name}-hologram"),
      log_dir: bench_path,
      name: name,
      ref: ref,
      sha: resolve!(ref, repo_path)
    }
  end

  @doc """
  Exports the side's Hologram, copies the app at the given path against it, applies the scenario's
  prepare, then fetches the deps and runs the scenario's build steps in prod. Returns the side with
  its build's wall time and the Elixir and OTP versions the copy built with.
  """
  @spec build!(t, String.t(), String.t(), map) :: t
  def build!(side, repo_path, app_source, scenario) do
    File.rm_rf!(side.hologram_path)
    File.rm_rf!(side.app_path)
    log = build_log(side)
    File.rm_rf!(log)

    export!(side, repo_path)

    copy_app!(app_source, side.app_path, log)

    mix_exs_path = Path.join(side.app_path, "mix.exs")

    mix_exs_path
    |> File.read!()
    |> rewrite_hologram_dep(side.hologram_path)
    |> then(&File.write!(mix_exs_path, &1))

    # An app may read Hologram's files through deps/hologram, like an asset build importing from it,
    # which a path dep alone doesn't give it. Mix leaves deps/ alone for a path dep.
    deps_path = Path.join(side.app_path, "deps")
    File.mkdir_p!(deps_path)
    File.ln_s!(side.hologram_path, Path.join(deps_path, "hologram"))

    scenario.prepare.(side.app_path)

    prod = [{"MIX_ENV", "prod"}]

    Shell.run!("mix", ["deps.get"], side.app_path, build_log(side), prod)

    {build_us, :ok} =
      :timer.tc(fn ->
        Enum.each(scenario.build, &Shell.run!("mix", &1, side.app_path, build_log(side), prod))
      end)

    {elixir, otp} = versions!(side)

    %{side | build_ms: div(build_us, 1_000), elixir: elixir, otp: otp}
  end

  @doc """
  Returns the path of the side's build log.
  """
  @spec build_log(t) :: String.t()
  def build_log(side), do: Path.join(side.log_dir, "#{side.name}-build.log")

  @doc """
  Returns the given mix.exs text with its Hologram dep, whatever form it takes, replaced by a path
  dep on the given folder. The new dep overrides, so other deps that depend on Hologram take it
  too. Raises unless the text has exactly one Hologram dep.
  """
  @spec rewrite_hologram_dep(String.t(), String.t()) :: String.t()
  def rewrite_hologram_dep(mix_exs, hologram_path) do
    case Regex.scan(~r/\{\s*:hologram\s*,/, mix_exs, return: :index) do
      [[{start, _length}]] ->
        stop = closing_brace!(mix_exs, start)
        before = binary_part(mix_exs, 0, start)
        rest = binary_part(mix_exs, stop + 1, byte_size(mix_exs) - stop - 1)

        before <> "{:hologram, path: #{inspect(hologram_path)}, override: true}" <> rest

      [] ->
        raise ArgumentError, "the app's mix.exs has no Hologram dep"

      _matches ->
        raise ArgumentError, "the app's mix.exs has more than one Hologram dep"
    end
  end

  @doc """
  Returns the worktree ref, which stands for the working tree as it is.
  """
  @spec worktree :: String.t()
  def worktree, do: @worktree

  # The index of the brace closing the tuple that opens at the given index. Braces inside strings
  # and charlists don't count, and neither do escaped quotes.
  defp closing_brace!(text, start) do
    text
    |> binary_part(start, byte_size(text) - start)
    |> String.to_charlist()
    |> scan_braces(start, 0, nil)
  end

  defp scan_braces([], _index, _depth, _quote) do
    raise ArgumentError, "the app's Hologram dep has no closing brace"
  end

  defp scan_braces([?\\, char | rest], index, depth, quote) when quote != nil do
    scan_braces(rest, index + 1 + byte_size(<<char::utf8>>), depth, quote)
  end

  defp scan_braces([quote | rest], index, depth, quote) do
    scan_braces(rest, index + 1, depth, nil)
  end

  defp scan_braces([char | rest], index, depth, quote) when quote != nil do
    scan_braces(rest, index + byte_size(<<char::utf8>>), depth, quote)
  end

  defp scan_braces([char | rest], index, depth, nil) when char in [?", ?'] do
    scan_braces(rest, index + 1, depth, char)
  end

  defp scan_braces([?{ | rest], index, depth, nil) do
    scan_braces(rest, index + 1, depth + 1, nil)
  end

  defp scan_braces([?} | _rest], index, 1, nil), do: index

  defp scan_braces([?} | rest], index, depth, nil) do
    scan_braces(rest, index + 1, depth - 1, nil)
  end

  defp scan_braces([char | rest], index, depth, nil) do
    scan_braces(rest, index + byte_size(<<char::utf8>>), depth, nil)
  end

  defp export!(%{ref: @worktree} = side, repo_path) do
    rsync!(repo_path, side.hologram_path, @worktree_excludes, build_log(side))
  end

  defp export!(side, repo_path) do
    File.mkdir_p!(side.hologram_path)

    # The command's own arguments go in as the script's positional ones, so no quoting is needed.
    script = ~s(set -o pipefail; git archive "$1" | tar -x -C "$2")

    Shell.run!(
      "bash",
      ["-c", script, "bash", side.sha, side.hologram_path],
      repo_path,
      build_log(side)
    )
  end

  defp resolve!(ref, repo_path) do
    commit = if ref == @worktree, do: "HEAD", else: ref

    case System.cmd("git", ["rev-parse", "--verify", "--quiet", commit <> "^{commit}"],
           cd: repo_path
         ) do
      {sha, 0} -> String.trim(sha)
      _error -> raise ArgumentError, "#{ref} names no commit"
    end
  end

  # Under the keeper like the builds, so a killed run never leaves a copy writing into a folder
  # the next run deletes.
  defp rsync!(source, destination, excludes, log) do
    destination_parent = Path.dirname(destination)
    File.mkdir_p!(destination_parent)

    source_contents = String.trim_trailing(source, "/") <> "/"
    args = ["-a" | Enum.map(excludes, &"--exclude=#{&1}")] ++ [source_contents, destination]

    Shell.run!("rsync", args, destination_parent, log)
  end

  # The Elixir and OTP versions the copy builds with, which its own .tool-versions may pin.
  defp versions!(side) do
    script =
      ~s|otp = :erlang.system_info(:otp_release); | <>
        ~s|path = Path.join([:code.root_dir(), "releases", otp, "OTP_VERSION"]); | <>
        ~s|IO.puts(System.version() <> " " <> String.trim(File.read!(path)))|

    {output, status} =
      "elixir"
      |> Shell.executable!()
      |> System.cmd(["-e", script], cd: side.app_path, env: Shell.env(), stderr_to_stdout: true)

    if status != 0 do
      raise "reading the Elixir and OTP versions in #{side.app_path} failed:\n\n#{output}"
    end

    # The last line, since a version manager may print notes before it.
    [elixir, otp] =
      output
      |> String.trim()
      |> String.split("\n")
      |> List.last()
      |> String.split(" ")

    {elixir, otp}
  end
end
