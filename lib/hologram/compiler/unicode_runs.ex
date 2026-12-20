defmodule Hologram.Compiler.UnicodeRuns do
  @moduledoc false

  # Writes the values of character runs as a compact JS literal. The module comment of
  # assets/js/erts/unicode/runs.mjs specifies the format.

  # The numbers below this one are written as one letter.
  @letter_count 52

  @typedoc """
  The first and the last code point of a run, and the text of the value its characters have.
  """
  @type run :: {non_neg_integer, non_neg_integer, String.t()}

  @doc """
  Returns the JS literal of the given runs, which must be sorted and not overlap. Runs next to each
  other with equal texts are merged. Raises an error when a text has a semicolon or a space, which
  separate the parts of the literal.
  """
  @spec literal([run]) :: String.t()
  # Texts are numbered in the order they first appear.
  def literal(runs) do
    merged_runs = merge(runs)

    texts =
      merged_runs
      |> Enum.map(fn {_first, _last, text} -> text end)
      |> Enum.uniq()

    Enum.each(texts, &validate_text!/1)

    indexes =
      texts
      |> Enum.with_index()
      |> Map.new()

    {gaps, _last} =
      Enum.map_reduce(merged_runs, 0, fn {first, last, _text}, previous_last ->
        {first - previous_last, last}
      end)

    extra_lengths = Enum.map(merged_runs, fn {first, last, _text} -> last - first end)
    text_indexes = Enum.map(merged_runs, fn {_first, _last, text} -> indexes[text] end)

    Jason.encode!("#{Enum.join(texts, ";")} #{numbers(gaps ++ extra_lengths ++ text_indexes)}")
  end

  @doc """
  Returns the number text of the given integers.
  """
  @spec numbers([non_neg_integer]) :: String.t()
  def numbers(integers), do: Enum.map_join(integers, &number_text/1)

  @doc """
  Returns the value text of a list of code points, each written relative to the given one, so that
  characters mapped by the same distance have equal texts.
  """
  @spec relative([non_neg_integer], non_neg_integer) :: String.t()
  def relative(code_points, code_point) do
    Enum.map_join(code_points, ",", &Integer.to_string(&1 - code_point))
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

  defp number_text(integer) when integer < 26, do: <<?a + integer>>

  defp number_text(integer) when integer < @letter_count, do: <<?A + integer - 26>>

  defp number_text(integer) do
    rest = integer - @letter_count

    number_text(div(rest, 10)) <> <<?0 + rem(rest, 10)>>
  end

  defp validate_text!(text) do
    if String.contains?(text, [";", " "]) do
      raise ArgumentError, "a run's text can't have a semicolon or a space: #{inspect(text)}"
    end
  end
end
