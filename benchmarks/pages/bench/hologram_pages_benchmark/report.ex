defmodule HologramPagesBenchmark.Report do
  @moduledoc false

  # The Markdown report of a run: the setup each side built and ran with, then per page the sizes
  # of the Hologram bundles it loads, side b against side a.

  alias HologramPagesBenchmark.Side

  @type run :: %{
          app: String.t(),
          browser: map,
          date: Date.t(),
          load_average: String.t(),
          machine: String.t(),
          scenario: String.t(),
          sides: [Side.t()]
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
        render_sizes(run.browser["sizes"], run.sides)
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

  defp format_seconds(ms), do: "#{:erlang.float_to_binary(ms / 1_000, decimals: 1)} s"

  defp short(sha), do: String.slice(sha, 0, 7)
end
