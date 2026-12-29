defmodule Hologram.Compiler.GraphemeUnicode do
  @moduledoc false

  # The server's answers to how characters join into graphemes, for the client's port of
  # :unicode_util.gc/1. They are read by calling the server's own gc/1 on short lists of code points,
  # not from the module's lookup tables, because OTP releases differ in the rules too, not only in
  # the tables, and what gc/1 returns depends on both.
  #
  # They are read when an app is built and not when Hologram is compiled, because Mix doesn't compile
  # Hologram again for a new OTP patch, which can change them.

  alias Hologram.Commons.TaskUtils
  alias Hologram.Compiler.UnicodeRuns

  @chunk_size 0x4000

  @max_code_point 0x10FFFF

  # The client tells the classes of these characters by arithmetic, so they aren't listed.
  @hangul_syllables 0xAC00..0xD7A3

  # The characters every other one is tried with, named after their kind in the Unicode rules (UAX 29).
  @combining_mark 0x0300
  @indic_consonant 0x0915
  @indic_linker 0x094D
  @leading_jamo 0x1100
  @pictograph 0x2764
  @regional_indicator 0x1F1E6
  @trailing_jamo 0x11A8
  @vowel_jamo 0x1160
  @zero_width_joiner 0x200D

  # The characters that join after a character of each class. The first match counts: a "p" also
  # joins the parts of a Hangul syllable and a regional indicator, an "L" also joins a vowel part and
  # a "V" a trailing one.
  @starting_classes [
    {"p", [?b]},
    {"L", [@leading_jamo]},
    {"V", [@vowel_jamo]},
    {"T", [@trailing_jamo]},
    {"r", [@regional_indicator]},
    {"x", [@zero_width_joiner, @pictograph]},
    {"i", [@indic_linker, @indic_consonant]}
  ]

  @doc """
  Returns the characters that don't join the way a letter does, except the Hangul syllables, as
  sorted `{code_point, class}` tuples. The module comment of
  assets/js/erts/unicode/grapheme_unicode.mjs describes the classes.
  """
  @spec classes() :: [{non_neg_integer, String.t()}]
  def classes do
    0..@max_code_point//@chunk_size
    |> TaskUtils.map_concurrently(fn first ->
      for code_point <- first..(first + @chunk_size - 1),
          class = class(code_point),
          do: {code_point, class}
    end)
    |> Enum.concat()
  end

  @doc """
  Returns the JS literal with the answers, which the client's `GraphemeUnicode` class takes. It's
  built once for each `:unicode_util`, which takes about 0.2 s.
  """
  @spec literal() :: String.t()
  def literal do
    md5s = Enum.map([:unicode_util, __MODULE__, UnicodeRuns], & &1.module_info(:md5))
    key = {__MODULE__, :literal, md5s}

    case :persistent_term.get(key, nil) do
      nil ->
        literal = build_literal()
        :persistent_term.put(key, literal)
        literal

      literal ->
        literal
    end
  end

  @doc """
  Tells whether a mark after a pictograph and a zero width joiner still joins them, which depends on
  the OTP version.
  """
  @spec zwj_joins?() :: boolean
  def zwj_joins?, do: one_grapheme?([@pictograph, @zero_width_joiner, @combining_mark])

  defp build_literal do
    classes_js =
      classes()
      |> Enum.map(fn {code_point, class} -> {code_point, code_point, class} end)
      |> UnicodeRuns.literal()

    "{classes:#{classes_js},zwjJoins:#{zwj_joins?()}}"
  end

  # Returns nil for a character that joins the way a letter does.
  defp class(code_point) when code_point in @hangul_syllables, do: nil

  defp class(code_point) do
    cond do
      not one_grapheme?([code_point, @combining_mark]) -> "c"
      one_grapheme?([?a, code_point]) -> extending_class(code_point)
      true -> starting_class(code_point)
    end
  end

  # The class of a character that joins the one before it, by what can still join after it.
  defp extending_class(code_point) do
    cond do
      one_grapheme?([@pictograph, code_point, @pictograph]) ->
        "z"

      one_grapheme?([@indic_consonant, code_point, @indic_consonant]) ->
        "k"

      not one_grapheme?([@pictograph, code_point, @zero_width_joiner, @pictograph]) ->
        "s"

      not one_grapheme?([@indic_consonant, @indic_linker, code_point, @indic_consonant]) ->
        "n"

      true ->
        "e"
    end
  end

  defp one_grapheme?(code_points), do: :unicode_util.gc(code_points) == [code_points]

  # The class of a character that doesn't join a letter before it, by what joins after it.
  defp starting_class(code_point) do
    Enum.find_value(@starting_classes, fn {class, next_code_points} ->
      if one_grapheme?([code_point | next_code_points]), do: class
    end)
  end
end
