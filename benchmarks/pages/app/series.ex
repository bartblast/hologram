defmodule HologramPagesBenchmark.Series do
  # An arithmetic series, count terms from first, each step apart, which the math page enumerates
  # and prints through the Enumerable and String.Chars protocols.
  defstruct [:count, :first, :step]

  def new(first, step, count) do
    %__MODULE__{count: count, first: first, step: step}
  end
end

defimpl Enumerable, for: HologramPagesBenchmark.Series do
  def count(series), do: {:ok, series.count}

  def member?(_series, _value), do: {:error, __MODULE__}

  def reduce(_series, {:halt, acc}, _fun), do: {:halted, acc}
  def reduce(series, {:suspend, acc}, fun), do: {:suspended, acc, &reduce(series, &1, fun)}
  def reduce(%{count: 0}, {:cont, acc}, _fun), do: {:done, acc}

  def reduce(series, {:cont, acc}, fun) do
    next = %{series | count: series.count - 1, first: series.first + series.step}

    reduce(next, fun.(series.first, acc), fun)
  end

  def slice(_series), do: {:error, __MODULE__}
end

defimpl String.Chars, for: HologramPagesBenchmark.Series do
  def to_string(series) do
    "#{series.first}, #{series.first + series.step}, ... (#{series.count} terms)"
  end
end
