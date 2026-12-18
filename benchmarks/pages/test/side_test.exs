defmodule HologramPagesBenchmark.SideTest do
  use ExUnit.Case, async: true

  alias HologramPagesBenchmark.Side

  @export "/bench/a-hologram"

  describe "rewrite_hologram_dep/2" do
    test "a Hex dep" do
      mix_exs = """
          {:bandit, "~> 1.5"},
          {:hologram, "~> 0.13"},
          {:jason, "~> 1.0"}
      """

      assert Side.rewrite_hologram_dep(mix_exs, @export) == """
                 {:bandit, "~> 1.5"},
                 {:hologram, path: "/bench/a-hologram", override: true},
                 {:jason, "~> 1.0"}
             """
    end

    test "a git dep" do
      mix_exs = """
          {:hologram, github: "bartblast/hologram", ref: "403d0f2df523347f485aacdc8eec55a29e0cbacb"},
          {:sentry, "~> 10.2.0"}
      """

      assert Side.rewrite_hologram_dep(mix_exs, @export) == """
                 {:hologram, path: "/bench/a-hologram", override: true},
                 {:sentry, "~> 10.2.0"}
             """
    end

    test "a path dep" do
      mix_exs = ~s|[{:hologram, path: "../.."}, {:phoenix, "~> 1.7"}]|

      assert Side.rewrite_hologram_dep(mix_exs, @export) ==
               ~s|[{:hologram, path: "/bench/a-hologram", override: true}, {:phoenix, "~> 1.7"}]|
    end

    test "a dep over several lines, with nested terms and braces in strings" do
      mix_exs = """
          {
            :hologram,
            git: "https://example.com/{fork}.git",
            branch: "a\\"}",
            only: [:dev, :prod],
            system_env: %{"KEY" => "}"}
          },
          {:jason, "~> 1.0"}
      """

      assert Side.rewrite_hologram_dep(mix_exs, @export) == """
                 {:hologram, path: "/bench/a-hologram", override: true},
                 {:jason, "~> 1.0"}
             """
    end

    test "leaves deps named with a hologram prefix alone" do
      mix_exs = ~s|[{:hologram_extra, "~> 1.0"}, {:hologram, "~> 0.13"}]|

      assert Side.rewrite_hologram_dep(mix_exs, @export) ==
               ~s|[{:hologram_extra, "~> 1.0"}, {:hologram, path: "/bench/a-hologram", override: true}]|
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
  end
end
