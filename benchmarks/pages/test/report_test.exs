defmodule HologramPagesBenchmark.ReportTest do
  use ExUnit.Case, async: true

  alias HologramPagesBenchmark.Report
  alias HologramPagesBenchmark.Side

  @side_a %Side{
    build_ms: 61_234,
    elixir: "1.19.5",
    name: :a,
    otp: "28.5.0.5",
    ref: "dev",
    sha: "1234567890abcdef"
  }

  @side_b %Side{
    build_ms: 72_090,
    elixir: "1.19.5",
    name: :b,
    otp: "28.5.0.5",
    ref: "WORKTREE",
    sha: "fedcba0987654321"
  }

  @sides [@side_a, @side_b]

  @sizes [
    %{
      "path" => "/big-list",
      "sizes" => %{
        "a" => [
          %{
            "path" => "/hologram/runtime-1.js",
            "raw" => 1_200_000,
            "gzip" => 300_000,
            "brotli" => 200_000
          },
          %{"path" => "/hologram/page-1.js", "raw" => 40_000, "gzip" => 10_000, "brotli" => 8_000}
        ],
        "b" => [
          %{
            "path" => "/hologram/runtime-2.js",
            "raw" => 1_300_000,
            "gzip" => 320_000,
            "brotli" => 210_000
          },
          %{
            "path" => "/hologram/page-2.js",
            "raw" => 80_000,
            "gzip" => 20_000,
            "brotli" => 15_000
          }
        ]
      }
    },
    %{
      "path" => "/strings",
      "sizes" => %{
        "a" => [%{"path" => "/hologram/s-1.js", "raw" => 1_000, "gzip" => 500, "brotli" => 400}],
        "b" => [
          %{"path" => "/hologram/s-2.js", "raw" => 3_000, "gzip" => 1_500, "brotli" => 1_000}
        ]
      }
    }
  ]

  @run %{
    app: "/apps/pages",
    browser: %{"chrome" => "Chrome/159.0", "node" => "v24.13.0", "sizes" => @sizes},
    date: ~D[2026-12-18],
    load_average: "1.50 1.20 1.00",
    machine: "Darwin 25.6.0 arm64",
    scenario: "pages",
    sides: @sides
  }

  test "file_name/2 names the report by the date and both sides' short shas" do
    assert Report.file_name(~D[2026-12-18], @sides) == "2026-12-18-1234567-fedcba0.md"
  end

  test "size_rows/2 sums each side's Brotli sizes per page and divides b's sum by a's" do
    assert Report.size_rows(@sizes, @sides) == [
             %{path: "/big-list", a: 208_000, b: 225_000, ratio: 225_000 / 208_000},
             %{path: "/strings", a: 400, b: 1_000, ratio: 2.5}
           ]
  end

  describe "render/1" do
    setup do
      %{report: Report.render(@run)}
    end

    test "the size table has a row per page with both sums and the ratio", %{report: report} do
      assert report =~
               """
               | Page | Side a | Side b | b / a |
               | --- | ---: | ---: | ---: |
               | /big-list | 208,000 | 225,000 | 1.08 |
               | /strings | 400 | 1,000 | 2.50 |
               """
    end

    test "names the page with the largest ratio", %{report: report} do
      assert report =~ "Largest ratio: 2.50, on /strings."
    end

    test "lists each page's files per side with their sizes", %{report: report} do
      assert report =~
               """
               #### /big-list

               | Side | File | Raw | Gzip | Brotli |
               | --- | --- | ---: | ---: | ---: |
               | a | `/hologram/runtime-1.js` | 1,200,000 | 300,000 | 200,000 |
               | a | `/hologram/page-1.js` | 40,000 | 10,000 | 8,000 |
               | b | `/hologram/runtime-2.js` | 1,300,000 | 320,000 | 210,000 |
               | b | `/hologram/page-2.js` | 80,000 | 20,000 | 15,000 |
               """
    end

    test "the setup table has each side's ref, commit, versions and build time", %{
      report: report
    } do
      assert report =~
               """
               | | Side a | Side b |
               | --- | --- | --- |
               | Ref | dev | WORKTREE |
               | Commit | 1234567 | fedcba0 |
               | Elixir | 1.19.5 | 1.19.5 |
               | OTP | 28.5.0.5 | 28.5.0.5 |
               | Build time | 61.2 s | 72.1 s |
               """
    end

    test "names the machine, its load and the browser's versions", %{report: report} do
      assert report =~ "1. Machine: Darwin 25.6.0 arm64"
      assert report =~ "2. Load average before measuring: 1.50 1.20 1.00"
      assert report =~ "3. Chrome: Chrome/159.0"
      assert report =~ "4. Node: v24.13.0"
    end
  end
end
