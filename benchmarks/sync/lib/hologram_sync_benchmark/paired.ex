defmodule HologramSyncBenchmark.Paired do
  @moduledoc false

  # Compares variants of the same work on a machine that's busy with other things. The variants
  # run in short slices, one of each per cycle, and a variant's figure is divided by the base's
  # from the same cycle, so load that lasts longer than a cycle hits both sides alike.
  #
  # Three guards keep noise from passing as a result:
  #
  # - a null variant, a second base, runs in every cycle. When the two bases don't come out the
  #   same, the figure can't tell a small difference from noise and carries no verdict,
  # - a cycle where one slice was held up more than another is dropped, judged by how long the
  #   benchmark's processes waited for a core, against what's usual for the variant. Against
  #   the usual, since the processes also wait behind each other, so a variant can wait more than
  #   another in every cycle with nothing disturbing it. Dividing by the usual takes load from
  #   outside to multiply that wait. Where it adds to it instead, load that drifts over the run
  #   drops more cycles than it should. The rule never reads a result, but a variant that queues
  #   behind itself only now and then has those slower cycles dropped too, so once a cycle was
  #   dropped, "within" has to hold for the mean over all cycles as well,
  # - a run that dropped over half its cycles gives no verdict.
  #
  # Load pulls the ratio of wall times toward 1, since waiting for a core adds to both sides, and
  # CPU time misses waiting on locks and disk. So a verdict of "within" needs both.

  @figures [:wall, :cpu]

  # How far 1 + the wait ratio, over the variant's median of it, may differ between the slices of a
  # cycle that's kept.
  @max_load_change 0.10

  # How far from 1 the null variant's interval may reach.
  @max_null_deviation 0.02

  # The 97.5th percentile of the normal distribution.
  @normal_quantile 1.959964

  # The same of Student's t distribution for 1 to 4 degrees of freedom, where the expansion in
  # t_quantile/1 is off.
  @small_t_quantiles {12.706, 4.303, 3.182, 2.776}

  @typedoc """
  What one slice cost: wall and CPU time per operation, in any unit that's the same in every slice,
  and the wait ratio of the benchmark's processes (see `ProcessCost.wait_ratio/1`).
  """
  @type slice :: %{
          required(:cpu) => number,
          required(:wait_ratio) => number,
          required(:wall) => number,
          optional(atom) => term
        }

  @type cycle :: %{atom => slice}

  @typedoc """
  A cycle of slices that hold the wait ratio and whatever else the case measures.
  """
  @type gauged_cycle :: %{atom => %{required(:wait_ratio) => number, optional(atom) => term}}

  @type summary :: %{
          count: non_neg_integer,
          high: float | nil,
          low: float | nil,
          mean: float | nil,
          median: float | nil
        }

  @type comparison :: %{
          all: %{cpu: summary, wall: summary},
          cycles: non_neg_integer,
          dropped: non_neg_integer,
          kept: %{cpu: summary, wall: summary},
          median_loads: %{atom => float},
          null: %{cpu: summary, wall: summary},
          null_all: %{cpu: summary, wall: summary}
        }

  @doc """
  Returns the given variants in the order to run them in the given cycle, counted from 0: each
  cycle starts one variant further, so none always runs first, and every other round of cycles goes
  through them backwards, so none always runs after the same one.
  """
  @spec order([atom], non_neg_integer) :: [atom]
  def order(variants, cycle) do
    count = length(variants)
    backwards? = rem(div(cycle, count), 2) == 1
    variants = if backwards?, do: Enum.reverse(variants), else: variants
    {later, first} = Enum.split(variants, rem(cycle, count))

    first ++ later
  end

  @doc """
  Returns how the given variant's figures compare with the base's over the given cycles: the ratios
  over the cycles that were kept and over all of them, and the null variant's over the same two.

  A cycle is kept when 1 + the wait ratio, divided by the variant's own median of it over the run,
  is within 10% between all its slices. `:median_loads` holds those medians by variant, for a case
  to show: a variant that steadily waits more than the base is a finding itself. With only a few
  cycles a disturbed slice moves its own median and passes, so a figure to rely on takes at least
  ten.
  """
  @spec compare([cycle], atom, atom, atom) :: comparison
  def compare(cycles, variant, base, null) do
    {kept, median_loads} = steady(cycles)

    %{
      all: summarize_ratios(cycles, variant, base),
      cycles: length(cycles),
      dropped: length(cycles) - length(kept),
      kept: summarize_ratios(kept, variant, base),
      median_loads: median_loads,
      null: summarize_ratios(kept, null, base),
      null_all: summarize_ratios(cycles, null, base)
    }
  end

  @doc """
  Returns how the given comparison's variant differs from the base, as text, for a case with no
  target. A run that dropped over half its cycles tells nothing, nor does a figure whose null
  variant strayed, and the text says so instead.
  """
  @spec difference(comparison) :: String.t()
  def difference(comparison) do
    too_many_dropped(comparison.dropped, comparison.cycles) ||
      Enum.map_join(@figures, ", ", fn figure ->
        state = figure_state(comparison.kept[figure], comparison.null[figure])

        describe_figure({figure, state}, comparison)
      end)
  end

  @doc """
  Formats a ratio for a table cell with three decimals, since the differences are a few percent and
  `Report.cell/1` keeps two. A missing one stays nil.
  """
  @spec format_ratio(float | nil) :: String.t() | nil
  def format_ratio(nil), do: nil

  def format_ratio(value), do: :erlang.float_to_binary(value, decimals: 3)

  @doc """
  The columns of `ratio_rows/2`.
  """
  @spec ratio_columns :: [String.t()]
  def ratio_columns do
    [
      "Figure",
      "Median",
      "Mean",
      "95% interval of the mean",
      "Mean over all cycles"
    ]
  end

  @doc """
  Returns the ratios of the given comparisons as table rows, each comparison with its variant's
  label, and those of the null variant, with the given label, last. The comparisons have to share
  their cycles, base and null variant.
  """
  @spec ratio_rows([{String.t(), comparison}], String.t()) :: [[String.t() | nil]]
  def ratio_rows(comparisons, null_label) do
    [{_label, comparison} | _more] = comparisons

    variants =
      Enum.map(comparisons, fn {label, %{all: all, kept: kept}} -> {label, kept, all} end)

    null = {null_label, comparison.null, comparison.null_all}

    for {label, kept, all} <- Enum.concat(variants, [null]), figure <- @figures do
      %{high: high, low: low, mean: mean, median: median} = kept[figure]

      [
        "#{label}, #{figure_name(figure)}",
        format_ratio(median),
        format_ratio(mean),
        low && "#{format_ratio(low)} to #{format_ratio(high)}",
        format_ratio(all[figure].mean)
      ]
    end
  end

  @doc """
  Returns the given cycles without the ones where one slice was held up more than another, by the
  rule of `compare/4`, and each variant's median of 1 + the wait ratio over all of them. For a case
  that compares something else than ratios of wall and CPU time.
  """
  @spec steady([gauged_cycle]) :: {[gauged_cycle], %{atom => float}}
  def steady(cycles) do
    median_loads = median_loads(cycles)

    {Enum.filter(cycles, &steady_load?(&1, median_loads)), median_loads}
  end

  @doc """
  Returns the median and the mean of the given values and the 95% interval of the mean, by
  Student's t. The interval is nil for fewer than two values, and everything is for none.
  """
  @spec summarize([number]) :: summary
  def summarize([]), do: %{count: 0, high: nil, low: nil, mean: nil, median: nil}

  def summarize(values) do
    count = length(values)
    mean = Enum.sum(values) / count
    margin = margin(values, count, mean)

    %{
      count: count,
      high: margin && mean + margin,
      low: margin && mean - margin,
      mean: mean,
      median: median(values)
    }
  end

  @doc """
  Returns why a run that dropped the given number of its cycles tells nothing, as text, or nil when
  it dropped at most half of them.
  """
  @spec too_many_dropped(non_neg_integer, non_neg_integer) :: String.t() | nil
  def too_many_dropped(dropped, cycles) do
    if dropped * 2 > cycles do
      "not settled: in #{dropped} of #{cycles} cycles the measured processes waited for a " <>
        "core unevenly, behind other programs or each other"
    end
  end

  @doc """
  Returns whether the given comparison's variant costs at most the given share more than the base,
  like 0.05, and a line saying which figure that rests on.

  `:within` only when the wall and the CPU time's intervals both end at or below the target, `:over`
  when either starts above it, `:not_settled` otherwise. A figure whose null variant strayed says
  nothing either way.

  When any cycle was dropped, `:within` also needs both figures' means over all cycles, each divided
  by the null variant's, to be at or below the target. Otherwise the cost may sit in the dropped
  cycles, and it's `:not_settled`.
  """
  @spec verdict(comparison, float) :: {:not_settled | :over | :within, String.t()}
  def verdict(comparison, target) do
    if text = too_many_dropped(comparison.dropped, comparison.cycles) do
      {:not_settled, text}
    else
      @figures
      |> Enum.map(&{&1, figure_verdict(comparison.kept[&1], comparison.null[&1], target)})
      |> join_verdicts(comparison, target)
    end
  end

  defp describe(comparison, figure) do
    "#{figure_name(figure)} #{interval_text(comparison.kept[figure])}"
  end

  defp describe_hidden(comparison, figure) do
    "#{figure_name(figure)} #{percent(comparison.kept[figure].mean)} over the kept cycles but " <>
      "#{percent(comparison.all[figure].mean)} over all, base against base " <>
      percent(comparison.null_all[figure].mean)
  end

  defp describe_figure({figure, :too_few_cycles}, _comparison) do
    "#{figure_name(figure)} has too few cycles"
  end

  defp describe_figure({figure, :null_strayed}, comparison) do
    "#{figure_name(figure)} can't tell, base against base came out " <>
      interval_text(comparison.null[figure])
  end

  defp describe_figure({figure, _verdict}, comparison), do: describe(comparison, figure)

  defp figure_name(:cpu), do: "CPU time"

  defp figure_name(:wall), do: "wall time"

  # Whether the figure can tell a difference at all.
  defp figure_state(kept, null) do
    cond do
      kept.count < 2 -> :too_few_cycles
      not null_holds?(null) -> :null_strayed
      true -> :usable
    end
  end

  defp figure_verdict(kept, null, target) do
    case figure_state(kept, null) do
      :usable when kept.high <= 1 + target -> :within
      :usable when kept.low > 1 + target -> :over
      :usable -> :not_settled
      unusable -> unusable
    end
  end

  # The figures that came out over the target once the dropped cycles are counted in.
  defp hidden_figures(%{dropped: 0}, _target), do: []

  defp hidden_figures(comparison, target) do
    Enum.filter(@figures, fn figure ->
      comparison.all[figure].mean / comparison.null_all[figure].mean > 1 + target
    end)
  end

  defp interval_text(summary) do
    "#{percent(summary.mean)} (#{percent(summary.low)} to #{percent(summary.high)})"
  end

  defp join_verdicts(verdicts, comparison, target) do
    over = for {figure, :over} <- verdicts, do: figure
    unsettled = Enum.reject(verdicts, fn {_figure, verdict} -> verdict == :within end)
    hidden = hidden_figures(comparison, target)
    target_text = "#{Float.round(target * 100, 1)}%"

    cond do
      over != [] ->
        {:over, "over #{target_text}: #{Enum.map_join(over, ", ", &describe(comparison, &1))}"}

      unsettled == [] and hidden != [] ->
        {:not_settled,
         "not settled against #{target_text}, #{comparison.dropped} of #{comparison.cycles} " <>
           "cycles dropped: #{Enum.map_join(hidden, ", ", &describe_hidden(comparison, &1))}"}

      unsettled == [] ->
        {:within,
         "within #{target_text}: #{Enum.map_join(@figures, ", ", &describe(comparison, &1))}"}

      true ->
        {:not_settled,
         "not settled against #{target_text}: " <>
           Enum.map_join(unsettled, ", ", &describe_figure(&1, comparison))}
    end
  end

  defp margin(_values, 1, _mean), do: nil

  defp margin(values, count, mean) do
    variance = Enum.sum_by(values, &((&1 - mean) ** 2)) / (count - 1)

    t_quantile(count - 1) * :math.sqrt(variance / count)
  end

  defp median(values) do
    count = length(values)
    sorted = Enum.sort(values)

    (Enum.at(sorted, div(count - 1, 2)) + Enum.at(sorted, div(count, 2))) / 2
  end

  defp median_loads(cycles) do
    cycles
    |> Enum.flat_map(&Map.to_list/1)
    |> Enum.group_by(&elem(&1, 0), fn {_variant, slice} -> 1 + slice.wait_ratio end)
    |> Map.new(fn {variant, loads} -> {variant, median(loads)} end)
  end

  defp null_holds?(null) do
    null.low >= 1 - @max_null_deviation and null.high <= 1 + @max_null_deviation
  end

  defp percent(ratio) do
    value = Float.round((ratio - 1) * 100, 1)

    "#{if value > 0, do: "+"}#{value}%"
  end

  defp ratios(cycles, variant, base, figure) do
    Enum.map(cycles, fn cycle ->
      Map.fetch!(cycle[variant], figure) / Map.fetch!(cycle[base], figure)
    end)
  end

  defp steady_load?(cycle, median_loads) do
    {lowest, highest} =
      cycle
      |> Enum.map(fn {variant, slice} -> (1 + slice.wait_ratio) / median_loads[variant] end)
      |> Enum.min_max()

    highest / lowest <= 1 + @max_load_change
  end

  defp summarize_ratios(cycles, variant, base) do
    Map.new(@figures, fn figure ->
      summary =
        cycles
        |> ratios(variant, base, figure)
        |> summarize()

      {figure, summary}
    end)
  end

  # The 97.5th percentile of Student's t distribution, by its expansion around the normal one,
  # within 0.2% of the exact value from 5 degrees of freedom up.
  defp t_quantile(freedom) when freedom <= tuple_size(@small_t_quantiles) do
    elem(@small_t_quantiles, freedom - 1)
  end

  defp t_quantile(freedom) do
    z = @normal_quantile

    z + (z ** 3 + z) / (4 * freedom) +
      (5 * z ** 5 + 16 * z ** 3 + 3 * z) / (96 * freedom ** 2) +
      (3 * z ** 7 + 19 * z ** 5 + 17 * z ** 3 - 15 * z) / (384 * freedom ** 3)
  end
end
