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

    test "puts files in place of a symlinked mix.exs and mix.lock", %{tmp_dir: tmp_dir} do
      source = Path.join(tmp_dir, "source")
      destination = Path.join([tmp_dir, "bench", "copy"])
      File.mkdir_p!(source)

      exs_original_path = Path.join(tmp_dir, "mix.exs")
      File.write!(exs_original_path, "exs")
      File.ln_s!(exs_original_path, Path.join(source, "mix.exs"))

      lock_original_path = Path.join(tmp_dir, "mix.lock")
      File.write!(lock_original_path, "lock")
      File.ln_s!("../mix.lock", Path.join(source, "mix.lock"))

      log = Path.join(tmp_dir, "copy.log")

      assert Side.copy_app!(source, destination, log) == :ok

      for {name, content} <- [{"mix.exs", "exs"}, {"mix.lock", "lock"}] do
        path = Path.join(destination, name)

        assert File.lstat!(path).type == :regular
        assert File.read!(path) == content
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
  end

  # Makes the folder a Git repo with everything in it committed, and returns the short sha.
  defp commit_all!(dir) do
    git!(dir, ["init", "--quiet"])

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
      "--no-verify",
      "--message=test"
    ])

    git!(dir, ["rev-parse", "--short", "HEAD"])
  end

  defp git!(dir, args) do
    {output, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    String.trim(output)
  end
end
