defmodule HologramPagesBenchmark.SideTest do
  use ExUnit.Case, async: true

  alias HologramPagesBenchmark.Side

  @export "/bench/a-hologram"

  describe "rewrite_hologram_dep/2" do
    test "a Hex dep" do
      mix_exs = """
      [
          {:bandit, "~> 1.5"},
          {:hologram, "~> 0.13"},
          {:jason, "~> 1.0"}
      ]
      """

      assert Side.rewrite_hologram_dep(mix_exs, @export) == """
             [
                 {:bandit, "~> 1.5"},
                 {:hologram, path: "/bench/a-hologram", override: true},
                 {:jason, "~> 1.0"}
             ]
             """
    end

    test "a git dep" do
      mix_exs = """
      [
          {:hologram, github: "bartblast/hologram", ref: "403d0f2df523347f485aacdc8eec55a29e0cbacb"},
          {:sentry, "~> 10.2.0"}
      ]
      """

      assert Side.rewrite_hologram_dep(mix_exs, @export) == """
             [
                 {:hologram, path: "/bench/a-hologram", override: true},
                 {:sentry, "~> 10.2.0"}
             ]
             """
    end

    test "a path dep" do
      mix_exs = ~s|[{:hologram, path: "../.."}, {:phoenix, "~> 1.7"}]|

      assert Side.rewrite_hologram_dep(mix_exs, @export) ==
               ~s|[{:hologram, path: "/bench/a-hologram", override: true}, {:phoenix, "~> 1.7"}]|
    end

    test "a dep over several lines, with nested terms and braces in strings" do
      mix_exs = """
      [
          {
            :hologram,
            git: "https://example.com/{fork}.git",
            branch: "a\\"}",
            only: [:dev, :prod],
            system_env: %{"KEY" => "}"}
          },
          {:jason, "~> 1.0"}
      ]
      """

      assert Side.rewrite_hologram_dep(mix_exs, @export) == """
             [
                 {:hologram, path: "/bench/a-hologram", override: true},
                 {:jason, "~> 1.0"}
             ]
             """
    end

    test "leaves deps named with a hologram prefix alone" do
      mix_exs = ~s|[{:hologram_extra, "~> 1.0"}, {:hologram, "~> 0.13"}]|

      assert Side.rewrite_hologram_dep(mix_exs, @export) ==
               ~s|[{:hologram_extra, "~> 1.0"}, {:hologram, path: "/bench/a-hologram", override: true}]|
    end

    test "leaves a dep in a comment alone" do
      mix_exs = """
      [
        # Żółw: {:hologram, "~> 0.12"},
        {:hologram, # not {:hologram, path: "}"}
         "~> 0.13"},
        {:jason, "~> 1.0"}
      ]
      """

      assert Side.rewrite_hologram_dep(mix_exs, @export) == """
             [
               # Żółw: {:hologram, "~> 0.12"},
               {:hologram, path: "/bench/a-hologram", override: true},
               {:jason, "~> 1.0"}
             ]
             """
    end

    test "counts the bytes of other letters on the dep's line" do
      assert Side.rewrite_hologram_dep(~s|[{:żółw, "ż"}, {:hologram, "~> 0.13"}]|, @export) ==
               ~s|[{:żółw, "ż"}, {:hologram, path: "/bench/a-hologram", override: true}]|
    end

    test "raises when a string before the dep on its line shifts the parser's columns" do
      assert_raise ArgumentError,
                   "the app's Hologram dep needs a line of its own in mix.exs",
                   fn ->
                     mix_exs = ~s|[{:a, "🇵🇱"}, {:hologram, "~> 0.13"}, {:b, "1"}]|
                     Side.rewrite_hologram_dep(mix_exs, @export)
                   end
    end

    test "raises with only a commented-out Hologram dep" do
      assert_raise ArgumentError, "the app's mix.exs has no Hologram dep", fn ->
        Side.rewrite_hologram_dep(~s|[\n# {:hologram, "~> 0.13"}\n]|, @export)
      end
    end

    test "raises without a Hologram dep" do
      assert_raise ArgumentError, "the app's mix.exs has no Hologram dep", fn ->
        Side.rewrite_hologram_dep(~s|[{:jason, "~> 1.0"}]|, @export)
      end
    end

    test "raises with two Hologram deps" do
      assert_raise ArgumentError, "the app's mix.exs has more than one Hologram dep", fn ->
        Side.rewrite_hologram_dep(~s|[{:hologram, "~> 0.13"}, {:hologram, path: ".."}]|, @export)
      end
    end
  end

  describe "app_version/1" do
    @describetag :tmp_dir

    setup %{tmp_dir: tmp_dir} do
      app_path = Path.join(tmp_dir, "app")
      app_file = Path.join(app_path, "mix.exs")

      File.mkdir_p!(app_path)
      File.write!(app_file, "app")

      %{app_file: app_file, app_path: app_path}
    end

    test "gives the short sha of an app without changes, whatever changed outside it", %{
      app_path: app_path,
      tmp_dir: tmp_dir
    } do
      sha = commit_all!(tmp_dir)

      tmp_dir
      |> Path.join("outside.txt")
      |> File.write!("new")

      assert Side.app_version(app_path) == %{changed?: false, sha: sha}
    end

    test "says that a committed file changed", %{
      app_file: app_file,
      app_path: app_path,
      tmp_dir: tmp_dir
    } do
      sha = commit_all!(tmp_dir)
      File.write!(app_file, "changed")

      assert Side.app_version(app_path) == %{changed?: true, sha: sha}
    end

    test "counts an untracked file as a change", %{app_path: app_path, tmp_dir: tmp_dir} do
      sha = commit_all!(tmp_dir)

      app_path
      |> Path.join("new.ex")
      |> File.write!("new")

      assert Side.app_version(app_path) == %{changed?: true, sha: sha}
    end

    test "counts an untracked file when Git is set to leave them out", %{
      app_path: app_path,
      tmp_dir: tmp_dir
    } do
      sha = commit_all!(tmp_dir)
      git!(tmp_dir, ["config", "status.showUntrackedFiles", "no"])

      app_path
      |> Path.join("new.ex")
      |> File.write!("new")

      assert Side.app_version(app_path) == %{changed?: true, sha: sha}
    end

    test "returns nil outside Git", %{app_path: app_path, tmp_dir: tmp_dir} do
      # The test's folder is inside this repo, so a broken .git file stops Git's search there.
      tmp_dir
      |> Path.join(".git")
      |> File.write!("not a repo")

      assert Side.app_version(app_path) == nil
    end
  end

  describe "copy_app!/3" do
    @describetag :tmp_dir

    test "copies the app without what the exclude list names", %{tmp_dir: tmp_dir} do
      source = Path.join(tmp_dir, "app")
      destination = Path.join(tmp_dir, "copy")

      kept = [
        "mix.exs",
        "lib/app.ex",
        "lib/tmp/kept.ex",
        "lib/deps/kept.ex",
        "config/config.exs",
        "assets/js/app.js",
        ".tool-versions"
      ]

      left_out = [
        ".git/HEAD",
        "_build/prod/lib/app.beam",
        "deps/jason/mix.exs",
        "tmp/scratch.txt",
        "results/report.md",
        "node_modules/a/index.js",
        "assets/node_modules/b/index.js",
        "config/prod.env",
        ".env"
      ]

      Enum.each(kept ++ left_out, fn file ->
        path = Path.join(source, file)
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, file)
      end)

      log = Path.join(tmp_dir, "copy.log")

      assert Side.copy_app!(source, destination, log) == :ok

      copied =
        destination
        |> Path.join("**")
        |> Path.wildcard(match_dot: true)
        |> Enum.filter(&File.regular?/1)
        |> Enum.map(&Path.relative_to(&1, destination))
        |> Enum.sort()

      assert copied == Enum.sort(kept)
    end

    test "puts files in place of symlinks to files outside the app", %{tmp_dir: tmp_dir} do
      source = Path.join(tmp_dir, "source")
      destination = Path.join([tmp_dir, "bench", "copy"])

      source
      |> Path.join("config")
      |> File.mkdir_p!()

      for name <- ["mix.exs", "mix.lock", "prod.exs"] do
        tmp_dir
        |> Path.join(name)
        |> File.write!(name)
      end

      tmp_dir
      |> Path.join("mix.exs")
      |> File.ln_s!(Path.join(source, "mix.exs"))

      File.ln_s!("../mix.lock", Path.join(source, "mix.lock"))
      File.ln_s!("../../prod.exs", Path.join([source, "config", "prod.exs"]))

      tmp_dir
      |> Path.join("prod.exs")
      |> File.chmod!(0o555)

      log = Path.join(tmp_dir, "copy.log")

      assert Side.copy_app!(source, destination, log) == :ok

      for copied <- ["mix.exs", "mix.lock", "config/prod.exs"] do
        path = Path.join(destination, copied)

        assert File.lstat!(path).type == :regular
        assert File.read!(path) == Path.basename(copied)
      end

      # Executable as the original, and writable unlike it.
      prod_path = Path.join(destination, "config/prod.exs")
      assert Bitwise.band(File.stat!(prod_path).mode, 0o777) == 0o755
    end

    test "keeps symlinks inside the app, and ones that lead to no file", %{tmp_dir: tmp_dir} do
      source = Path.join(tmp_dir, "source")
      destination = Path.join([tmp_dir, "bench", "copy"])

      # Read through the original, deps would hold another Hologram than the one measured.
      [source, "deps", "hologram"]
      |> Path.join()
      |> File.mkdir_p!()

      [source, "deps", "hologram", "a.css"]
      |> Path.join()
      |> File.write!("original")

      links = %{
        "a.css" => "deps/hologram/a.css",
        "folder" => tmp_dir,
        "missing" => Path.join(tmp_dir, "missing")
      }

      for {name, target} <- links do
        File.ln_s!(target, Path.join(source, name))
      end

      log = Path.join(tmp_dir, "copy.log")

      assert Side.copy_app!(source, destination, log) == :ok

      for {name, target} <- links do
        path = Path.join(destination, name)

        assert File.read_link!(path) == target
      end
    end
  end

  describe "export!/2" do
    @describetag :tmp_dir

    setup %{tmp_dir: tmp_dir} do
      repo_path = Path.join(tmp_dir, "repo")
      repo_file = Path.join(repo_path, "file.txt")

      File.mkdir_p!(repo_path)
      File.write!(repo_file, "committed")
      commit_all!(repo_path)

      %{bench_path: Path.join(tmp_dir, "bench"), repo_file: repo_file, repo_path: repo_path}
    end

    test "exports a ref's own files, in place of an earlier run's", %{
      bench_path: bench_path,
      repo_file: repo_file,
      repo_path: repo_path
    } do
      side = Side.new(:a, "HEAD", repo_path, bench_path)
      File.write!(repo_file, "changed")

      File.mkdir_p!(side.hologram_path)
      old_path = Path.join(side.hologram_path, "old.txt")
      File.write!(old_path, "old")

      assert Side.export!(side, repo_path) == :ok

      assert File.ls!(side.hologram_path) == ["file.txt"]
      assert read_export!(side) == "committed"
    end

    test "copies the working tree with its changes", %{
      bench_path: bench_path,
      repo_file: repo_file,
      repo_path: repo_path
    } do
      side = Side.new(:b, Side.worktree(), repo_path, bench_path)
      File.write!(repo_file, "changed")

      assert Side.export!(side, repo_path) == :ok
      assert read_export!(side) == "changed"
    end

    test "raises when the working tree moved to another commit", %{
      bench_path: bench_path,
      repo_file: repo_file,
      repo_path: repo_path
    } do
      side = Side.new(:b, Side.worktree(), repo_path, bench_path)
      File.write!(repo_file, "changed")
      commit_all!(repo_path)

      assert_raise RuntimeError, ~r/the repo moved to another commit/, fn ->
        Side.export!(side, repo_path)
      end
    end
  end

  describe "point_app_at_hologram!/2" do
    @describetag :tmp_dir

    @mix_exs ~s|[{:hologram, "~> 0.1"}]|
    @rewritten ~s|[{:hologram, path: "/side/hologram", override: true}]|

    test "rewrites the dep in the copy's mix.exs", %{tmp_dir: tmp_dir} do
      mix_exs_path = Path.join(tmp_dir, "mix.exs")
      File.write!(mix_exs_path, @mix_exs)

      assert Side.point_app_at_hologram!(tmp_dir, "/side/hologram") == :ok
      assert File.read!(mix_exs_path) == @rewritten
    end

    test "rewrites a read-only mix.exs", %{tmp_dir: tmp_dir} do
      mix_exs_path = Path.join(tmp_dir, "mix.exs")
      File.write!(mix_exs_path, @mix_exs)
      File.chmod!(mix_exs_path, 0o444)

      assert Side.point_app_at_hologram!(tmp_dir, "/side/hologram") == :ok
      assert File.read!(mix_exs_path) == @rewritten
    end
  end

  # Makes the folder a Git repo with everything in it committed, and returns the short sha.
  defp commit_all!(dir) do
    # Without the developer's own template, which could bring an ignore list too.
    git!(dir, ["init", "--quiet", "--template="])

    # The developer's own ignore list could hide a file that a test adds.
    git!(dir, ["config", "core.excludesFile", "/dev/null"])

    git!(dir, ["add", "."])

    git!(dir, [
      "-c",
      "user.name=test",
      "-c",
      "user.email=test@example.com",
      "-c",
      "commit.gpgsign=false",
      "commit",
      "--quiet",
      "--message=test"
    ])

    git!(dir, ["rev-parse", "--short", "HEAD"])
  end

  defp read_export!(side) do
    side.hologram_path
    |> Path.join("file.txt")
    |> File.read!()
  end

  defp git!(dir, args) do
    # The developer's own hooks would run here too.
    args = ["-c", "core.hooksPath=/dev/null" | args]

    {output, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    String.trim(output)
  end
end
