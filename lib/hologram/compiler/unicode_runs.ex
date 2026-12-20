defmodule Hologram.Compiler.UnicodeRuns do
  @moduledoc false

  # Writes the values of character runs as a compact JS literal. The module comment of
  # assets/js/erts/unicode/runs.mjs specifies the format.

  @typedoc """
  The first and the last code point of a run, and the text of the value its characters have.
  """
  @type run :: {non_neg_integer, non_neg_integer, String.t()}

  @doc """
  Returns the JS literal of the given runs, which must be sorted and not overlap. Runs next to each
  other with equal texts are merged.
  """
  @spec literal([run]) :: String.t()
  # Texts are numbered in the order they first appear.
  def literal(runs) do
    merged_runs = merge(runs)

    texts =
      merged_runs
      |> Enum.map(fn {_first, _last, text} -> text end)
      |> Enum.uniq()

    indexes =
      texts
      |> Enum.with_index()
      |> Map.new()

    {ranges, _last} =
      Enum.map_reduce(merged_runs, 0, fn {first, last, _text}, previous_last ->
        {range_text(first - previous_last, last - first + 1), last}
      end)

    values = Enum.map(merged_runs, fn {_first, _last, text} -> base36(indexes[text]) end)

    ~s'{k:#{Jason.encode!(texts)},r:"#{Enum.join(ranges, " ")}",v:"#{Enum.join(values, " ")}"}'
  end

  @doc """
  Returns the value text of a list of code points, each written relative to the given one, so that
  characters mapped by the same distance have equal texts.
  """
  @spec relative([non_neg_integer], non_neg_integer) :: String.t()
  def relative(code_points, code_point) do
    Enum.map_join(code_points, ",", &"@#{&1 - code_point}")
  end

  defp base36(integer) do
    integer
    |> Integer.to_string(36)
    |> String.downcase()
  end

  defp merge(runs) do
    runs
    |> Enum.reduce([], fn
      {first, last, text}, [{merged_first, merged_last, text} | rest]
      when first == merged_last + 1 ->
        [{merged_first, last, text} | rest]

      run, merged_runs ->
        [run | merged_runs]
    end)
    |> Enum.reverse()
  end

  defp range_text(gap, 1), do: base36(gap)

  defp range_text(gap, length), do: "#{base36(gap)}.#{base36(length)}"
end
