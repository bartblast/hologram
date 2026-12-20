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

  # Two loads per side and pass. On /big-list, b's change_row is 50% slower, its render the same,
  # and the navigation was missed on side b in pass 2.
  @timings %{
    "pages" => [
      %{
        "path" => "/big-list",
        "loads" =>
          for pass <- [1, 2], side <- ["a", "b"], _load <- 1..2 do
            factor = if side == "b", do: 1.5, else: 1.0

            samples = [
              ["first load", [100.0]],
              ["change_row", [10.0 * factor, 20.0 * factor]],
              ["change_row render", [5.0, 5.0]]
            ]

            navigation = if side == "b" and pass == 2, do: [], else: [["navigation", [30.0]]]

            %{"pass" => pass, "samples" => samples ++ navigation, "side" => side}
          end,
        "oneRun" => []
      }
    ]
  }

  @run %{
    app: "/apps/pages",
    app_version: %{changed?: false, sha: "abc1234"},
    browser: %{
      "chrome" => "Chrome/159.0",
      "node" => "v24.13.0",
      "sizes" => @sizes,
      "timings" => @timings
    },
    date: ~D[2026-12-18],
    load_average: "1.50 1.20 1.00",
    machine: "Darwin 25.6.0 arm64",
    runs: 2,
    scenario: "pages",
    sides: @sides,
    warmup: 1
  }

  describe "file_name/3" do
    test "names the report by the date, the scenario and both sides' short shas" do
      assert Report.file_name(~D[2026-12-18], "hologram_website", @sides) ==
               "2026-12-18-hologram_website-1234567-fedcba0.md"
    end

    test "puts a dash for what a file name can't hold in the scenario's name" do
      assert Report.file_name(~D[2026-12-18], "apps/my shop", @sides) ==
               "2026-12-18-apps-my-shop-1234567-fedcba0.md"
    end
  end

  describe "save!/3" do
    @describetag :tmp_dir

    test "writes the report, creating the folder, and returns its path", %{tmp_dir: tmp_dir} do
      dir = Path.join(tmp_dir, "results")

      assert Report.save!("first", dir, "run.md") == Path.join(dir, "run.md")

      report_path = Path.join(dir, "run.md")
      assert File.read!(report_path) == "first"
    end

    test "gives a name that's taken a counter and leaves the earlier reports alone", %{
      tmp_dir: tmp_dir
    } do
      paths = Enum.map(["first", "second", "third"], &Report.save!(&1, tmp_dir, "run.md"))

      assert Enum.map(paths, &Path.basename/1) == ["run.md", "run-2.md", "run-3.md"]
      assert Enum.map(paths, &File.read!/1) == ["first", "second", "third"]
    end
  end

  test "size_rows/2 sums each side's Brotli sizes per page and divides b's sum by a's" do
    assert Report.size_rows(@sizes, @sides) == [
             %{path: "/big-list", a: 208_000, b: 225_000, ratio: 225_000 / 208_000},
             %{path: "/strings", a: 400, b: 1_000, ratio: 2.5}
           ]
  end

  test "timing_rows/2 judges each measurement of a page from its per-load means" do
    assert [%{path: "/big-list", measurements: measurements}] =
             Report.timing_rows(@timings["pages"], @sides)

    assert Enum.map(measurements, & &1.name) == [
             "first load",
             "change_row",
             "change_row render",
             "navigation"
           ]

    change_row = Enum.find(measurements, &(&1.name == "change_row"))

    assert change_row.missing == []
    assert change_row.verdict.a.median == 15.0
    assert change_row.verdict.b.median == 22.5
    assert change_row.verdict.slower?
  end

  test "timing_rows/2 gives a measurement a side lacks in a pass no verdict" do
    [%{measurements: measurements}] = Report.timing_rows(@timings["pages"], @sides)

    assert %{missing: [:b], verdict: nil} = Enum.find(measurements, &(&1.name == "navigation"))
  end

  test "timing_rows/2 gives a measurement a side lacks in only one load no verdict" do
    [page] = @timings["pages"]
    [load | loads] = page["loads"]
    samples = Enum.reject(load["samples"], fn [name, _samples] -> name == "first load" end)
    pages = [%{page | "loads" => [%{load | "samples" => samples} | loads]}]

    [%{measurements: measurements}] = Report.timing_rows(pages, @sides)

    assert %{missing: [:a], verdict: nil} = Enum.find(measurements, &(&1.name == "first load"))
  end

  test "timing_rows/2 gives a measurement that runs once per load its figures but no verdict" do
    [%{measurements: measurements}] = Report.timing_rows(one_run_pages(), @sides)

    change_row = Enum.find(measurements, &(&1.name == "change_row"))

    assert change_row.missing == []
    assert change_row.verdict.a.median == 15.0
    assert change_row.verdict.b.median == 22.5
    assert change_row.verdict.slower? == nil
  end

  test "timing_rows/2 still judges the render of an action whose own time runs once per load" do
    [%{measurements: measurements}] = Report.timing_rows(one_run_pages(), @sides)

    render = Enum.find(measurements, &(&1.name == "change_row render"))

    assert render.verdict.slower? == false
  end

  describe "render/1" do
    setup do
      %{report: Report.render(@run)}
    end

    test "names the app by its folder, without the local path", %{report: report} do
      assert report =~ "Run on 2026-12-18, app pages, scenario pages."
      refute report =~ "/apps"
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

    test "lists the pages over the size limit", %{report: report} do
      assert report =~
               """
               More than 2 times side a's sum on side b, by the exact bytes:

               1. /strings: 1,000 bytes over 400, 200 past the limit

               """

      refute report =~ "1. /big-list: 225,000 bytes"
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

    test "names the commit the app was copied from", %{report: report} do
      assert report =~ "5. App copied from: abc1234, no uncommitted changes\n"
    end

    test "the timing table has a row per measurement with both sides and the verdict", %{
      report: report
    } do
      assert report =~
               """
               ### /big-list

               | Measurement | a median | a p25 to p75 | b median | b p25 to p75 | b / a | a gap | b gap | Verdict |
               | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
               | first load | 100.00 | 100.00 to 100.00 | 100.00 | 100.00 to 100.00 | 1.00 | 0.0% | 0.0% | pass |
               | change_row | 15.00 | 15.00 to 15.00 | 22.50 | 22.50 to 22.50 | 1.50 | 0.0% | 0.0% | slower |
               | change_row render | 5.00 | 5.00 to 5.00 | 5.00 | 5.00 to 5.00 | 1.00 | 0.0% | 0.0% | pass |
               | navigation | | | | | | | | missing in some loads on b |
               """
    end

    test "sums up the verdicts and lists the slower and missing measurements", %{report: report} do
      assert report =~ "2 of 4 measurements pass"
      assert report =~ "Slower on side b:\n\n1. /big-list change_row: 1.50, over a limit of 1.03"

      assert report =~
               "Missing in some loads:\n\n1. /big-list navigation: missing in some loads on b"
    end

    test "names the warm-up loads and the counted loads per pass", %{report: report} do
      assert report =~
               "loaded once per side to warm up, then 2 times per side in each of two passes"
    end
  end

  test "render/1 says that the app had uncommitted changes" do
    report = Report.render(%{@run | app_version: %{changed?: true, sha: "abc1234"}})

    assert report =~ "5. App copied from: abc1234, with uncommitted changes\n"
  end

  test "render/1 says that the app isn't in Git" do
    report = Report.render(%{@run | app_version: nil})

    assert report =~ "5. App copied from: a folder not in Git\n"
  end

  test "render/1 lists a page over the size limit by less than the ratio shows" do
    run = with_brotli_sizes(1_000, 2_004)
    report = Report.render(run)

    assert report =~ "| /strings | 1,000 | 2,004 | 2.00 |"
    assert report =~ "1. /strings: 2,004 bytes over 1,000, 4 past the limit"
  end

  test "render/1 says that no page is over the size limit when one is right at it" do
    run = with_brotli_sizes(1_000, 2_000)
    report = Report.render(run)

    assert report =~ "No page's sum on side b is more than 2 times side a's."
    refute report =~ "past the limit"
  end

  test "render/1 shows the times of a measurement that runs once per load and leaves it uncounted" do
    run = put_in(@run.browser["timings"], %{"pages" => one_run_pages()})
    report = Report.render(run)

    assert report =~
             "| change_row | 15.00 | 15.00 to 15.00 | 22.50 | 22.50 to 22.50 | 1.50 | 0.0% | 0.0% | " <>
               "one run per load, too small to judge |"

    assert report =~ "2 of 3 measurements pass"
    assert report =~ "Not counted there: 1 that can run only once per load, too small to judge."
    refute report =~ "Slower on side b"
  end

  test "render/1 says nothing about measurements that run once per load when there are none" do
    refute Report.render(@run) =~ "once per load"
  end

  test "render/1 leaves the warm-up out when there was none" do
    report = Report.render(%{@run | runs: 1, warmup: 0})

    assert report =~ "Each timed page loaded once per side in each of two passes"
  end

  test "render/1 says why the timings were skipped" do
    run = put_in(@run.browser["timings"], %{"skipped" => "side b has no recorder"})

    assert Report.render(run) =~ "## Timings\n\nSkipped: side b has no recorder.\n"
  end

  # The run with one page, whose only bundle has the given Brotli sizes on side a and side b.
  defp with_brotli_sizes(a, b) do
    file = %{"path" => "/hologram/s.js", "raw" => 9_000, "gzip" => 3_000}

    sizes = %{
      "a" => [Map.put(file, "brotli", a)],
      "b" => [Map.put(file, "brotli", b)]
    }

    put_in(@run.browser["sizes"], [%{"path" => "/strings", "sizes" => sizes}])
  end

  # The timings with the scenario saying change_row runs once per load.
  defp one_run_pages do
    Enum.map(@timings["pages"], &%{&1 | "oneRun" => ["change_row"]})
  end
end
