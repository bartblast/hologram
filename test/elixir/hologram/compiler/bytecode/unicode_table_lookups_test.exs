defmodule Hologram.Compiler.Bytecode.UnicodeTableLookupsTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner, only: [run_beam: 2, run_js: 4]

  alias Hologram.Compiler.Bytecode.UnicodeTables
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.GraphemeUnicode

  # The table lookups of the real unicode_util, compiled to StringUnicode calls, through the exported
  # functions that reach them, compared with the BEAM. The tests of gc/1 run its hand port, with the
  # character classes read from the server.

  @moduletag :tmp_dir

  @fixtures_dir Path.join([File.cwd!(), "test", "elixir", "support", "fixtures"])

  @max_code_point 0x10FFFF

  defp assert_same_as_beam(calls, tmp_dir, opts \\ []) do
    binary =
      :unicode_util
      |> CompiledErlang.beam_path()
      |> File.read!()

    # Has functions unicode_util calls that have no port, like reverse/1.
    {:lists, lists, _path} = :code.get_object_code(:lists)

    js_results =
      run_js(binary, calls, tmp_dir, [{:other_modules, [lists]}, {:timeout, 120_000} | opts])

    beam_results = run_beam(binary, calls)

    mismatches =
      [calls, beam_results, js_results]
      |> Enum.zip()
      |> Enum.reject(fn {_call, beam_result, js_result} -> beam_result == js_result end)
      |> Enum.take(5)

    assert mismatches == []
  end

  defp assert_gc_same_as_beam(strings, tmp_dir) do
    strings
    |> Enum.map(&{:gc, [&1]})
    |> assert_same_as_beam(tmp_dir, ported: [{:unicode_util, :gc, 1}])
  end

  # Code points around a table's run boundaries: each run's start, the code point before it and the
  # last code point.
  defp boundaries(function) do
    UnicodeTables.tables()
    |> Map.fetch!(function)
    |> Map.fetch!(:runs)
    |> Enum.flat_map(fn {start, _template} -> [start - 1, start] end)
    |> Enum.concat([@max_code_point])
    |> Enum.filter(&(&1 >= 0))
    |> Enum.uniq()
  end

  test "lookup/1 at the boundaries of unicode_table/1 and lookup_category/1", %{tmp_dir: tmp_dir} do
    calls =
      [{:unicode_table, 1}, {:lookup_category, 1}]
      |> Enum.flat_map(&boundaries/1)
      |> Enum.uniq()
      |> Enum.map(&{:lookup, [&1]})

    assert_same_as_beam(calls, tmp_dir)
  end

  test "get_case/1 at the boundaries of case_table/1", %{tmp_dir: tmp_dir} do
    calls =
      {:case_table, 1}
      |> boundaries()
      |> Enum.map(&{:get_case, [&1]})

    assert_same_as_beam(calls, tmp_dir)
  end

  test "is_wide/1 at the boundaries of is_wide_cp/1", %{tmp_dir: tmp_dir} do
    calls =
      {:is_wide_cp, 1}
      |> boundaries()
      |> Enum.map(&{:is_wide, [&1]})

    assert_same_as_beam(calls, tmp_dir)
  end

  test "gc/1", %{tmp_dir: tmp_dir} do
    strings = [
      # a family emoji joined by ZWJs, with a skin tone
      [0x1F468, 0x1F3FD, 0x200D, 0x1F469, 0x200D, 0x1F467, ?a],
      "👨🏽‍👩‍👧a",
      # an emoji flag
      [0x1F1F5, 0x1F1F1, ?a],
      # Devanagari ki: a consonant and a spacing mark
      [0x915, 0x93F, ?a],
      # Devanagari ksha: a conjunct of two consonants joined by a virama
      [0x915, 0x94D, 0x937, ?a],
      "क्षa",
      # a letter with a combining mark
      [?e, 0x301, ?a],
      # control characters
      [?\r, ?\n, ?a],
      [0x7, 0x301, ?a],
      [0x85, ?a],
      # a Hangul L+V+T sequence
      [0x1100, 0x1161, 0x11A8, ?a]
    ]

    assert_gc_same_as_beam(strings, tmp_dir)
  end

  # The first character of each class the server has, and of the three classes it doesn't list: a Hangul
  # syllable without and with a trailing consonant, and a letter.
  defp class_characters do
    listed =
      GraphemeUnicode.classes()
      |> Enum.uniq_by(fn {_code_point, class} -> class end)
      |> Enum.map(fn {code_point, _class} -> code_point end)

    listed ++ [0xAC00, 0xAC01, 0x100]
  end

  # The code points on both sides of each place where the class changes.
  defp class_boundaries do
    classes = Map.new(GraphemeUnicode.classes())

    listed =
      for {code_point, class} <- classes,
          neighbor <- [code_point - 1, code_point + 1],
          neighbor in 0..@max_code_point,
          classes[neighbor] != class,
          boundary <- [code_point, neighbor],
          do: boundary

    # The first Hangul syllables, the ones around the next one without a trailing consonant, the last
    # ones, and the characters around them all.
    hangul_syllables = [0xABFF, 0xAC00, 0xAC01, 0xAC1B, 0xAC1C, 0xAC1D, 0xD7A3, 0xD7A4]

    Enum.uniq([@max_code_point | listed ++ hangul_syllables])
  end

  # The data and what the server leaves of it after each grapheme.
  defp rests(data) do
    Stream.unfold(data, fn data ->
      case :unicode_util.gc(data) do
        [_grapheme | rest] -> {data, rest}
        [] -> nil
      end
    end)
  end

  test "gc/1 with a character of each class after each kind of grapheme", %{tmp_dir: tmp_dir} do
    characters = class_characters()

    # Everything a grapheme can be joined by, see the states in
    # assets/js/erts/unicode/grapheme_unicode.mjs.
    graphemes = [
      # a letter
      [0x100],
      # a control character
      [0x7],
      # an Indic consonant, without and with a linker
      [0x915],
      [0x915, 0x94D],
      # a leading, a vowel and a trailing part of a Hangul syllable
      [0x1100],
      [0x1160],
      [0x11A8],
      # a character that joins the next one
      [0x600],
      # a regional indicator
      [0x1F1E6],
      # a pictograph, without and with a zero width joiner
      [0x2764],
      [0x2764, 0x200D]
    ]

    # The character after shows what the one of the class leaves the grapheme joinable by.
    strings =
      for grapheme <- graphemes,
          character <- characters,
          next <- characters,
          do: grapheme ++ [character, next]

    assert_gc_same_as_beam(strings, tmp_dir)
  end

  # Whether the mark joins depends on the OTP version.
  test "gc/1 with a mark after a pictograph and a zero width joiner", %{tmp_dir: tmp_dir} do
    strings = [
      [0x2764, 0x200D, 0x300],
      [0x2764, 0x200D, 0x300, 0x2764],
      [0x2764, 0x300, 0x200D, 0x300],
      [0x2764, 0x200D, 0x200D, 0x2764]
    ]

    assert_gc_same_as_beam(strings, tmp_dir)
  end

  # The strings tell every class from the others.
  test "gc/1 at the boundaries of the grapheme classes", %{tmp_dir: tmp_dir} do
    strings =
      for cp <- class_boundaries(),
          string <- [
            [0x100, cp, ?a],
            [cp, 0x301, ?a],
            [cp, 0x1F1E6],
            [cp, 0x1161],
            [0x1161, cp],
            [cp, 0x11A8],
            [cp, 0x200D, 0x2764],
            [0x2764, cp, 0x2764],
            [0x2764, cp, 0x200D, 0x2764],
            [0x915, cp, 0x915],
            [0x915, 0x94D, cp, 0x915]
          ],
          do: string

    assert_gc_same_as_beam(strings, tmp_dir)
  end

  test "gc/1 on Unicode's break cases", %{tmp_dir: tmp_dir} do
    cases =
      [@fixtures_dir, "compiler", "bytecode", "grapheme_break_cases.txt"]
      |> Path.join()
      |> File.stream!()
      |> Stream.map(&String.trim/1)
      |> Stream.reject(&(&1 == "" or String.starts_with?(&1, "#")))
      |> Enum.map(fn line ->
        line
        |> String.split()
        |> Enum.map(&String.to_integer(&1, 16))
      end)

    assert length(cases) == 766

    strings =
      for code_points <- cases,
          data <- [
            List.to_string(code_points),
            code_points,
            Enum.map(code_points, &[&1])
          ],
          rest <- rests(data),
          do: rest

    strings
    |> Enum.uniq()
    |> assert_gc_same_as_beam(tmp_dir)
  end

  test "nfc/1", %{tmp_dir: tmp_dir} do
    calls = [
      {:nfc, [[?e, 0x301]]},
      {:nfc, [[0x1100, 0x1161, 0x11A8]]},
      {:nfc, [[0x1100, 0x1161]]}
    ]

    assert_same_as_beam(calls, tmp_dir)
  end

  test "nfc/1 on each pair of compose_pair/2's table", %{tmp_dir: tmp_dir} do
    calls =
      for {first, second, _composed} <- UnicodeTables.tables()[{:compose_pair, 2}].pairs,
          do: {:nfc, [[first, second]]}

    assert_same_as_beam(calls, tmp_dir)
  end
end
