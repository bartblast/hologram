defmodule HologramPagesBenchmark.MathPage do
  use Hologram.Page

  alias HologramPagesBenchmark.Series

  route "/math"

  layout HologramPagesBenchmark.Components.Layout

  # A row of number crunching per series, each series enumerated through the Enumerable protocol
  # and printed through String.Chars: a float mean and deviation, and a count of coprime pairs from
  # a comprehension with two generators and filters. Recomputing shifts every series and redoes
  # every row and the histogram of all their terms, rebucketing redoes only the histogram, with
  # comprehensions over the series and into a map.
  @row_count 20
  @term_count 30

  # Pairs of numbers up to this one are tested per row.
  @pair_limit 13

  state :bucket_count, :integer, default: 5
  state :histogram, :list
  state :rows, :list
  state :seed, :integer, default: 1

  def init(_params, component, _server) do
    component
    |> compute_rows()
    |> compute_histogram()
  end

  def template do
    ~HOLO"""
    <p>
      <button id="recompute" $click="recompute">Shift every series</button>
      <button id="rebucket" $click="rebucket">Change the buckets</button>
    </p>
    <table>
      <tbody>
        {%for row <- @rows}
          <tr>
            <td>{row.id}</td>
            <td>{row.series}</td>
            <td>{row.mean}</td>
            <td>{row.deviation}</td>
            <td>{row.squares}</td>
            <td>{row.coprime}</td>
          </tr>
        {/for}
      </tbody>
    </table>
    <ul>
      {%for {start, bar} <- @histogram}
        <li>{start}: {bar}</li>
      {/for}
    </ul>
    """
  end

  def action(:recompute, _params, component) do
    component
    |> put_state(:seed, component.state.seed + 1)
    |> compute_rows()
    |> compute_histogram()
  end

  # Cycles through 5 to 24 buckets.
  def action(:rebucket, _params, component) do
    component
    |> put_state(:bucket_count, rem(component.state.bucket_count - 4, 20) + 5)
    |> compute_histogram()
  end

  defp compute_rows(component) do
    seed = component.state.seed
    rows = for id <- 1..@row_count//1, do: compute_row(id, seed)

    put_state(component, :rows, rows)
  end

  defp compute_row(id, seed) do
    series = series(id, seed)
    mean = Enum.sum(series) / @term_count
    variance = Enum.reduce(series, 0.0, &(:math.pow(&1 - mean, 2) + &2)) / @term_count

    coprime =
      for a <- 1..@pair_limit//1,
          b <- a..@pair_limit//1,
          Integer.gcd(a, b) == 1,
          rem(a * b + seed, id + 1) == 0,
          reduce: 0 do
        count -> count + 1
      end

    deviation =
      variance
      |> :math.sqrt()
      |> Float.round(3)

    %{
      coprime: coprime,
      deviation: deviation,
      id: id,
      mean: Float.round(mean, 2),
      series: "#{series}",
      squares: Enum.sum(for value <- series, do: rem(trunc(value) * trunc(value), 1_000))
    }
  end

  # Every term of every series, counted into equal-width buckets between the smallest and the
  # largest term, each bucket shown as a bar of one mark per 20 terms.
  defp compute_histogram(component) do
    %{bucket_count: bucket_count, seed: seed} = component.state
    values = for id <- 1..@row_count//1, value <- series(id, seed), do: value
    {low, high} = Enum.min_max(values)
    width = (high - low) / bucket_count

    counts =
      Enum.reduce(values, %{}, fn value, counts ->
        bucket = min(trunc((value - low) / width), bucket_count - 1)
        Map.update(counts, bucket, 1, &(&1 + 1))
      end)

    histogram =
      for bucket <- 0..(bucket_count - 1)//1, into: %{} do
        start = Float.round(low + bucket * width, 1)
        {bucket, {start, String.duplicate("#", div(Map.get(counts, bucket, 0), 20))}}
      end

    bars = for {_bucket, {start, bar}} <- Enum.sort(histogram), do: {start, bar}

    put_state(component, :histogram, bars)
  end

  # Starts at an integer and steps by a float, so every term after the first is a float.
  defp series(id, seed), do: Series.new(id * seed, id / 4 + 0.5, @term_count)
end
