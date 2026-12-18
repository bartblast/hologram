defmodule HologramPagesBenchmark.Report do
  @moduledoc false

  # The Markdown report of a run: the setup each side built and ran with, then per page the sizes
  # of the Hologram bundles it loads, and per timed page its timings with the verdict on each,
  # side b against side a.

  alias HologramPagesBenchmark.Side
  alias HologramPagesBenchmark.Verdict

  @type run :: %{
          app: String.t(),
          browser: map,
          date: Date.t(),
          load_average: String.t(),
          machine: String.t(),
          runs: pos_integer,
          scenario: String.t(),
          sides: [Side.t()],
          warmup: non_neg_integer
        }

  @type measurement :: %{
          missing: [atom],
          name: String.t(),
          verdict: verdict | nil
        }

  # A measurement that runs once per load isn't judged, so whether side b is slower is nil.
  @type verdict :: %{
          a: Verdict.side_stats(),
          b: Verdict.side_stats(),
          ratio: float | nil,
          slower?: boolean | nil,
          threshold: float
        }

  @doc """
  Returns the report's file name, given the run's date and both sides.
  """
  @spec file_name(Date.t(), [Side.t()]) :: String.t()
  def file_name(date, [side_a, side_b]) do
    "#{Date.to_iso8601(date)}-#{short(side_a.sha)}-#{short(side_b.sha)}.md"
  end

  @doc """
  Returns the report of the given run as Markdown.
  """
  @spec render(run) :: String.t()
  def render(run) do
    [side_a, side_b] = run.sides

    Enum.join(
      [
        "# Pages benchmark: #{side_a.ref} vs #{side_b.ref}\n",
        "Run on #{Date.to_iso8601(run.date)}, app #{run.app}, scenario #{run.scenario}. " <>
          "Side a is the baseline, side b is compared against it.\n",
        render_setup(run),
        render_sizes(run.browser["sizes"], run.sides),
        render_timings(run)
      ],
      "\n"
    )
  end

  @doc """
  Returns a row per page of the given sizes, as the browser part wrote them: the page's path, the
  sum of the Brotli sizes of the bundles it loads on side a and on side b, and b's sum over a's.
  """
  @spec size_rows([map], [Side.t()]) :: [
          %{path: String.t(), a: non_neg_integer, b: non_neg_integer, ratio: float}
        ]
  def size_rows(sizes, [side_a, side_b]) do
    Enum.map(sizes, fn page ->
      a = brotli_total(page, side_a)
      b = brotli_total(page, side_b)

      %{path: page["path"], a: a, b: b, ratio: b / a}
    end)
  end

  @doc """
  Returns a row per timed page of the given timings, as the browser part wrote them: the page's
  path and its measurements in the order they first came, each with its verdict, or with the
  sides that lack it in any load, which then has no verdict. A measurement the scenario says runs
  once per load has its figures, with nil for whether side b is slower.
  """
  @spec timing_rows([map], [Side.t()]) :: [%{path: String.t(), measurements: [measurement]}]
  def timing_rows(pages, sides) do
    Enum.map(pages, fn page ->
      loads = page["loads"]

      names =
        loads
        |> Enum.flat_map(fn load -> Enum.map(load["samples"], &hd/1) end)
        |> Enum.uniq()

      measurements =
        Enum.map(names, &measurement(&1, loads, sides, &1 in page["oneRun"]))

      %{path: page["path"], measurements: measurements}
    end)
  end

  defp measurement(name, loads, sides, one_run?) do
    passes =
      Map.new(sides, fn side ->
        {side.name, {load_means(loads, side, 1, name), load_means(loads, side, 2, name)}}
      end)

    missing =
      sides
      |> Enum.reject(fn side ->
        Enum.all?([1, 2], fn pass ->
          side_loads = side_loads(loads, side, pass)
          side_loads != [] and Enum.all?(side_loads, &load_samples(&1, name))
        end)
      end)
      |> Enum.map(& &1.name)

    judged = if missing == [], do: Verdict.judge(passes[:a], passes[:b])
    verdict = if judged && one_run?, do: %{judged | slower?: nil}, else: judged

    %{missing: missing, name: name, verdict: verdict}
  end

  # The side's per-load means of the measurement in the pass, from the loads that have it.
  defp load_means(loads, side, pass, name) do
    loads
    |> side_loads(side, pass)
    |> Enum.flat_map(fn load ->
      case load_samples(load, name) do
        nil -> []
        samples -> [Verdict.load_mean(samples)]
      end
    end)
  end

  defp side_loads(loads, side, pass) do
    side_name = Atom.to_string(side.name)
    Enum.filter(loads, &(&1["side"] == side_name and &1["pass"] == pass))
  end

  # The load's samples of the measurement, or nil when it has none.
  defp load_samples(load, name) do
    case Enum.find(load["samples"], &match?([^name, _samples], &1)) do
      [_name, [_sample | _rest] = samples] -> samples
      _other -> nil
    end
  end

  defp brotli_total(page, side) do
    page["sizes"]
    |> Map.fetch!(Atom.to_string(side.name))
    |> Enum.map(& &1["brotli"])
    |> Enum.sum()
  end

  # An integer with a comma between each group of three digits.
  defp format_bytes(bytes) do
    bytes
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  defp format_ratio(ratio), do: :erlang.float_to_binary(ratio, decimals: 2)

  defp render_files(page, sides) do
    rows =
      Enum.flat_map(sides, fn side ->
        page["sizes"]
        |> Map.fetch!(Atom.to_string(side.name))
        |> Enum.map(fn file ->
          "| #{side.name} | `#{file["path"]}` | #{format_bytes(file["raw"])} | " <>
            "#{format_bytes(file["gzip"])} | #{format_bytes(file["brotli"])} |"
        end)
      end)

    Enum.join(
      [
        "#### #{page["path"]}\n",
        "| Side | File | Raw | Gzip | Brotli |",
        "| --- | --- | ---: | ---: | ---: |"
        | rows
      ],
      "\n"
    ) <> "\n"
  end

  defp render_setup(run) do
    [side_a, side_b] = run.sides

    rows = [
      {"Ref", side_a.ref, side_b.ref},
      {"Commit", short(side_a.sha), short(side_b.sha)},
      {"Elixir", side_a.elixir, side_b.elixir},
      {"OTP", side_a.otp, side_b.otp},
      {"Build time", format_seconds(side_a.build_ms), format_seconds(side_b.build_ms)}
    ]

    table =
      Enum.map(rows, fn {label, a, b} -> "| #{label} | #{a} | #{b} |" end)

    Enum.join(
      [
        "## Setup\n",
        "| | Side a | Side b |",
        "| --- | --- | --- |"
        | table
      ] ++
        [
          "",
          "1. Machine: #{run.machine}",
          "2. Load average before measuring: #{run.load_average}",
          "3. Chrome: #{run.browser["chrome"]}",
          "4. Node: #{run.browser["node"]}",
          "",
          "Each side fetched its deps fresh, so deps other than Hologram may be on newer patch " <>
            "versions than the app's lock has, and may differ between the sides."
        ],
      "\n"
    ) <> "\n"
  end

  defp render_sizes(sizes, sides) do
    rows = size_rows(sizes, sides)

    table =
      Enum.map(rows, fn row ->
        "| #{row.path} | #{format_bytes(row.a)} | #{format_bytes(row.b)} | " <>
          "#{format_ratio(row.ratio)} |"
      end)

    largest =
      case Enum.max_by(rows, & &1.ratio, fn -> nil end) do
        nil -> "No pages measured."
        row -> "Largest ratio: #{format_ratio(row.ratio)}, on #{row.path}."
      end

    Enum.join(
      [
        "## Sizes\n",
        "Per page, the sum of the Brotli sizes (quality 11) in bytes of the Hologram bundles it " <>
          "loads: the runtime, the page bundle and any chunk bundles. The ratio is side b's sum " <>
          "over side a's.\n",
        "| Page | Side a | Side b | b / a |",
        "| --- | ---: | ---: | ---: |"
        | table
      ] ++
        [
          "",
          largest,
          "",
          "### Files\n",
          "Each bundle a page loads, in bytes: as served, then compressed with gzip (level 9) " <>
            "and Brotli (quality 11).\n"
          | Enum.map(sizes, &render_files(&1, sides))
        ],
      "\n"
    )
  end

  defp render_timings(%{browser: %{"timings" => %{"skipped" => reason}}}) do
    "## Timings\n\nSkipped: #{reason}.\n"
  end

  defp render_timings(%{browser: %{"timings" => %{"pages" => []}}}) do
    "## Timings\n\nThe scenario times no pages.\n"
  end

  defp render_timings(run) do
    rows = timing_rows(run.browser["timings"]["pages"], run.sides)
    measurements = Enum.flat_map(rows, fn row -> Enum.map(row.measurements, &{row.path, &1}) end)
    floor = format_percent(Verdict.noise_floor())

    Enum.join(
      [
        "## Timings\n",
        "Each timed page loaded #{warm_up(run.warmup)}#{times(run.runs)} per side in each " <>
          "of two passes, the sides taking turns, which one goes first switching every load. " <>
          "Per load, a measurement's figure is the mean of its samples. Below, per measurement " <>
          "in milliseconds, each side's median of those figures over both passes, with the " <>
          "25th and 75th percentiles, side b's median over side a's, and each side's noise gap: " <>
          "how far apart its two passes' medians are, over its median. Side b is slower when its " <>
          "median is above side a's by more than the larger gap, and by more than #{floor}.\n",
        "Without cross-origin isolation, the browser coarsens its timer to 0.1 ms, so a figure " <>
          "under about a millisecond moves in steps. Means over many samples smooth that out, " <>
          "but the ratio of two such small medians says less than a larger one.\n",
        render_timing_summary(measurements, floor)
        | Enum.map(rows, &render_timing_table/1)
      ],
      "\n"
    )
  end

  defp render_timing_summary(measurements, floor) do
    {one_run, judged} =
      Enum.split_with(measurements, fn {_path, m} -> match?(%{slower?: nil}, m.verdict) end)

    passed = Enum.count(judged, fn {_path, m} -> match?(%{slower?: false}, m.verdict) end)

    slower =
      for {path, %{verdict: %{slower?: true} = verdict} = m} <- measurements do
        "#{path} #{m.name}: #{format_optional_ratio(verdict.ratio)}, over a limit of " <>
          "#{format_ratio(1 + verdict.threshold)}"
      end

    missing =
      for {path, %{missing: [_side | _rest] = sides} = m} <- measurements do
        "#{path} #{m.name}: missing in some loads on #{Enum.join(sides, " and ")}"
      end

    Enum.join(
      [
        "#{passed} of #{length(judged)} measurements pass: side b isn't slower at them " <>
          "by more than the larger noise gap, or #{floor}.\n"
      ] ++
        one_run_note(length(one_run)) ++
        numbered("Slower on side b:", slower) ++ numbered("Missing in some loads:", missing),
      "\n"
    )
  end

  defp one_run_note(0), do: []

  defp one_run_note(count) do
    [
      "Not counted there: #{count} that can run only once per load, too small to judge. " <>
        "Their rows have times but no verdict.\n"
    ]
  end

  defp warm_up(0), do: ""
  defp warm_up(count), do: "#{times(count)} per side to warm up, then "

  defp times(1), do: "once"
  defp times(count), do: "#{count} times"

  defp numbered(_title, []), do: []

  defp numbered(title, lines) do
    items =
      lines
      |> Enum.with_index(1)
      |> Enum.map(fn {line, index} -> "#{index}. #{line}" end)

    [title <> "\n" | items] ++ [""]
  end

  defp render_timing_table(row) do
    lines =
      Enum.map(row.measurements, fn
        %{verdict: nil} = m ->
          "| #{m.name} | | | | | | | | missing in some loads on #{Enum.join(m.missing, " and ")} |"

        %{verdict: verdict} = m ->
          "| #{m.name} | #{format_ms(verdict.a.median)} | #{format_spread(verdict.a)} | " <>
            "#{format_ms(verdict.b.median)} | #{format_spread(verdict.b)} | " <>
            "#{format_optional_ratio(verdict.ratio)} | #{format_percent(verdict.a.gap)} | " <>
            "#{format_percent(verdict.b.gap)} | #{format_verdict(verdict.slower?)} |"
      end)

    Enum.join(
      [
        "### #{row.path}\n",
        "| Measurement | a median | a p25 to p75 | b median | b p25 to p75 | b / a | a gap | " <>
          "b gap | Verdict |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |"
        | lines
      ],
      "\n"
    ) <> "\n"
  end

  defp format_ms(ms), do: :erlang.float_to_binary(ms / 1, decimals: 2)

  defp format_optional_ratio(nil), do: "n/a"

  defp format_optional_ratio(ratio), do: format_ratio(ratio)

  defp format_percent(fraction), do: "#{:erlang.float_to_binary(fraction * 100, decimals: 1)}%"

  defp format_spread(stats), do: "#{format_ms(stats.p25)} to #{format_ms(stats.p75)}"

  defp format_seconds(ms), do: "#{:erlang.float_to_binary(ms / 1_000, decimals: 1)} s"

  defp format_verdict(nil), do: "one run per load, too small to judge"
  defp format_verdict(true), do: "slower"
  defp format_verdict(false), do: "pass"

  defp short(sha), do: String.slice(sha, 0, 7)
end
