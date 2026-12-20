defmodule HologramPagesBenchmark.Verdict do
  @moduledoc false

  # Whether side b is slower than side a at one measurement. Each load gives the measurement's mean
  # over its samples, since performance.now() is coarsened to 100 µs and a mean over many samples
  # moves in finer steps than one. A side's figure is the median of its per-load means over both
  # passes. Its noise gap is how far apart its two passes' medians are, over its figure. Side b is
  # slower when its figure is above side a's by more than the larger of the two gaps, and never by
  # less than the floor.

  @floor 0.03

  @type side_stats :: %{
          gap: float,
          median: float,
          p25: float,
          p75: float
        }

  @type t :: %{
          a: side_stats,
          b: side_stats,
          ratio: float | nil,
          slower?: boolean,
          threshold: float
        }

  @doc """
  Returns the smallest excess over side a's figure that counts as slower, as a fraction.
  """
  @spec noise_floor() :: float
  def noise_floor, do: @floor

  @doc """
  Returns the mean of the given samples of one load.
  """
  @spec load_mean([number]) :: float
  def load_mean([_sample | _rest] = samples), do: Enum.sum(samples) / length(samples)

  @doc """
  Returns the median of the given values.
  """
  @spec median([number]) :: float
  def median(values), do: percentile(values, 50)

  @doc """
  Returns the given percentile of the given values, interpolated linearly between the two
  nearest ranks.
  """
  @spec percentile([number], number) :: float
  def percentile([_value | _rest] = values, percentile) do
    sorted = Enum.sort(values)
    rank = (length(sorted) - 1) * percentile / 100
    lower = floor(rank)
    upper = ceil(rank)
    low = Enum.at(sorted, lower)
    high = Enum.at(sorted, upper)

    low + (high - low) * (rank - lower)
  end

  @doc """
  Returns a side's figures, given its per-load means in pass 1 and in pass 2: the median,
  25th and 75th percentiles over both passes, and the noise gap.
  """
  @spec side_stats([number], [number]) :: side_stats
  def side_stats(pass_1, pass_2) do
    all = pass_1 ++ pass_2
    median = median(all)

    %{
      gap: gap(median(pass_1), median(pass_2), median),
      median: median,
      p25: percentile(all, 25),
      p75: percentile(all, 75)
    }
  end

  @doc """
  Judges one measurement, given each side's per-load means in pass 1 and in pass 2, as
  `{pass_1, pass_2}`. Every pass needs at least one load.
  """
  @spec judge({[number], [number]}, {[number], [number]}) :: t
  def judge({a_pass_1, a_pass_2}, {b_pass_1, b_pass_2}) do
    a = side_stats(a_pass_1, a_pass_2)
    b = side_stats(b_pass_1, b_pass_2)
    threshold = Enum.max([a.gap, b.gap, @floor])

    %{
      a: a,
      b: b,
      ratio: if(a.median > 0, do: b.median / a.median),
      slower?: b.median > a.median * (1 + threshold),
      threshold: threshold
    }
  end

  # Both passes at 0 have no gap. One at 0 and the other not is a gap of the whole figure or more.
  defp gap(pass_1, pass_2, median) when median > 0, do: abs(pass_1 - pass_2) / median

  defp gap(pass_1, pass_2, _median) when pass_1 == pass_2, do: 0.0

  defp gap(_pass_1, _pass_2, _median), do: 1.0
end
