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
  app_excludes/0 lists, appending rsync's output to the log, and returns :ok. A symlink to
  a file outside the app becomes a file of the copy's own. So both sides build from the same content
  when that file changes during a run, and changing the copy of it never touches it. A symlink to a
  folder stays as it is, so an absolute one still leads to the original folder, and a relative one
  that leaves the app leads nowhere.
  """
  @spec copy_app!(String.t(), String.t(), String.t()) :: :ok
  def copy_app!(source, destination, log) do
    rsync!(source, destination, @app_excludes, log)

    destination
    |> links()
    |> Enum.each(&replace_link!(source, destination, &1))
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
  Copies the app at the given path against the side's Hologram, which export!/2 puts in place,
  applies the scenario's prepare, then fetches the deps and runs the scenario's build steps in prod.
  Returns the side with its build's wall time and the Elixir and OTP versions the copy built with.
  """
  @spec build!(t, String.t(), map) :: t
  def build!(side, app_source, scenario) do
    File.rm_rf!(side.app_path)

    copy_app!(app_source, side.app_path, build_log(side))

    point_app_at_hologram!(side.app_path, side.hologram_path)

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
  Exports the side's Hologram from the repo at the given path, in place of an earlier run's, with a
  new build log, and returns :ok. Raises when WORKTREE is no longer at the side's commit.
  """
  @spec export!(t, String.t()) :: :ok
  def export!(side, repo_path) do
    File.rm_rf!(side.hologram_path)

    side
    |> build_log()
    |> File.rm_rf!()

    export_files!(side, repo_path)

    # The report names the commit, so the copy must be of it.
    if side.ref == @worktree and resolve!(side.ref, repo_path) != side.sha do
      raise "the repo moved to another commit before its working tree was copied, start the run again"
    end

    :ok
  end

  @doc """
  Rewrites the Hologram dep in the mix.exs of the app's copy to a path dep on the given folder, see
  `rewrite_hologram_dep/2`.
  """
  @spec point_app_at_hologram!(String.t(), String.t()) :: :ok
  def point_app_at_hologram!(app_path, hologram_path) do
    mix_exs_path = Path.join(app_path, "mix.exs")

    mix_exs =
      mix_exs_path
      |> File.read!()
      |> rewrite_hologram_dep(hologram_path)

    # A read-only one stays read-only in the copy.
    File.chmod!(mix_exs_path, Bitwise.bor(File.stat!(mix_exs_path).mode, 0o200))
    File.write!(mix_exs_path, mix_exs)
  end

  @doc """
  Returns the given mix.exs text with its Hologram dep, whatever form it takes, replaced by a path
  dep on the given folder. The new dep overrides, so other deps that depend on Hologram take it
  too. Raises unless the text has exactly one Hologram dep.
  """
  @spec rewrite_hologram_dep(String.t(), String.t()) :: String.t()
  def rewrite_hologram_dep(mix_exs, hologram_path) do
    case hologram_deps(mix_exs) do
      [{start, stop}] ->
        before = binary_part(mix_exs, 0, start)
        rest = binary_part(mix_exs, stop, byte_size(mix_exs) - stop)
        dep = binary_part(mix_exs, start, stop - start)

        # The parser counts a string's columns in graphemes, so letters or emoji made of several
        # codepoints in a string before the dep on its line would shift it.
        if not (String.starts_with?(dep, "{") and String.ends_with?(dep, "}")) do
          raise ArgumentError, "the app's Hologram dep needs a line of its own in mix.exs"
        end

        before <> "{:hologram, path: #{inspect(hologram_path)}, override: true}" <> rest

      [] ->
        raise ArgumentError, "the app's mix.exs has no Hologram dep"

      _deps ->
        raise ArgumentError, "the app's mix.exs has more than one Hologram dep"
    end
  end

  @doc """
  Returns the worktree ref, which stands for the working tree as it is.
  """
  @spec worktree :: String.t()
  def worktree, do: @worktree

  # The byte offset of the given line and column, which Elixir's parser counts in codepoints from 1.
  defp byte_offset(text, line, column) do
    {lines_before, [current | _lines_after]} =
      text
      |> String.split("\n")
      |> Enum.split(line - 1)

    before_column =
      current
      |> String.codepoints()
      |> Enum.take(column - 1)

    # Each line before it ends in a newline.
    IO.iodata_length(lines_before) + length(lines_before) + IO.iodata_length(before_column)
  end

  defp export_files!(%{ref: @worktree} = side, repo_path) do
    rsync!(repo_path, side.hologram_path, @worktree_excludes, build_log(side))
  end

  defp export_files!(side, repo_path) do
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

  # Where each Hologram dep in the given mix.exs text starts and ends, in bytes. They're found in the
  # parsed code, so one in a comment or a string doesn't count.
  defp hologram_deps(mix_exs) do
    {_ast, deps} =
      mix_exs
      |> Code.string_to_quoted!(
        columns: true,
        emit_warnings: false,
        literal_encoder: fn literal, meta -> {:ok, {:__block__, meta, [literal]}} end,
        token_metadata: true
      )
      |> Macro.prewalk([], fn node, deps ->
        if hologram_dep?(node), do: {node, [elem(node, 1) | deps]}, else: {node, deps}
      end)

    Enum.map(deps, fn meta ->
      closing = meta[:closing]

      {byte_offset(mix_exs, meta[:line], meta[:column]),
       byte_offset(mix_exs, closing[:line], closing[:column] + 1)}
    end)
  end

  # A tuple of two is a literal, which the literal encoder wraps in a block, and a longer one has a
  # node of its own.
  defp hologram_dep?({:__block__, _meta, [{{:__block__, _name_meta, [:hologram]}, _opts}]}),
    do: true

  defp hologram_dep?({:{}, _meta, [{:__block__, _name_meta, [:hologram]} | _rest]}), do: true

  defp hologram_dep?(_node), do: false

  # Puts a file with the same content in place of the copy's symlink at the given path, relative to
  # the copy, when it leads to a file outside the copy. One that stays inside is left alone, since it
  # may lead to what the run puts there, like deps/hologram. The content is read through the source's
  # link, since a relative one leads elsewhere from the copy.
  defp replace_link!(source, destination, link) do
    path = Path.join(destination, link)
    source_path = Path.join(source, link)

    if leads_outside?(link, File.read_link!(path), destination) and File.regular?(source_path) do
      content = File.read!(source_path)

      File.rm!(path)
      File.write!(path, content)

      # A linked script stays executable, and the run can write to a file that was read-only.
      File.chmod!(path, Bitwise.bor(File.stat!(source_path).mode, 0o200))
    end
  end

  # Whether the symlink at the given path, relative to the folder, leads out of it. An absolute target
  # does, even one inside the app, since it's in the original.
  defp leads_outside?(link, target, dir) do
    Path.type(target) == :absolute or
      link
      |> Path.dirname()
      |> Path.join(target)
      |> Path.safe_relative(dir) == :error
  end

  # The paths of the symlinks in the folder, relative to it.
  defp links(dir) do
    {output, 0} = System.cmd("find", [".", "-type", "l", "-print0"], cd: dir)

    String.split(output, "\0", trim: true)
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
