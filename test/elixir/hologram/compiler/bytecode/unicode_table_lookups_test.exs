defmodule Hologram.Compiler.Bytecode.UnicodeTableLookupsTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner, only: [run_beam: 2, run_js: 4]

  alias Hologram.Compiler.Bytecode.UnicodeTables
  alias Hologram.Compiler.CompiledErlang

  # The table lookups of the real unicode_util, compiled to StringUnicode calls, through the exported
  # functions that reach them, compared with the BEAM.

  @moduletag :tmp_dir

  @max_code_point 0x10FFFF

  defp assert_same_as_beam(calls, tmp_dir) do
    binary =
      :unicode_util
      |> CompiledErlang.beam_path()
      |> File.read!()

    # Has functions unicode_util calls that have no port, like reverse/1.
    {:lists, lists, _path} = :code.get_object_code(:lists)

    js_results = run_js(binary, calls, tmp_dir, other_modules: [lists], timeout: 120_000)
    beam_results = run_beam(binary, calls)

    mismatches =
      [calls, beam_results, js_results]
      |> Enum.zip()
      |> Enum.reject(fn {_call, beam_result, js_result} -> beam_result == js_result end)
      |> Enum.take(5)

    assert mismatches == []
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

    assert_same_as_beam(Enum.map(strings, &{:gc, [&1]}), tmp_dir)
  end

  # Each code point follows a letter, starts a cluster before a combining mark, comes before a ZWJ
  # and an emoji, and follows a Devanagari consonant and virama, which reaches every grapheme
  # table.
  test "gc/1 at the boundaries of the grapheme tables", %{tmp_dir: tmp_dir} do
    grapheme_tables =
      Enum.filter(
        [
          {:is_control, 1},
          {:is_ext_pict, 1},
          {:is_extend, 1},
          {:is_indic_consonant, 1},
          {:is_spacing_mark, 1}
        ],
        &Map.has_key?(UnicodeTables.tables(), &1)
      )

    code_points =
      grapheme_tables
      |> Enum.flat_map(&boundaries/1)
      |> Enum.uniq()

    calls =
      for cp <- code_points,
          string <- [
            [0x100, cp, ?a],
            [cp, 0x301, ?a],
            [cp, 0x200D, 0x1F468],
            [0x915, 0x94D, cp, ?a]
          ],
          do: {:gc, [string]}

    assert_same_as_beam(calls, tmp_dir)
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
