defmodule Hologram.Compiler.Bytecode.UnicodeTablesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.UnicodeTables
  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1, run_beam: 2, run_js: 4]

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.CompiledErlang

  # A copy of unicode_util with every function exported, which the tests compare the tables with.
  # Its name differs from the one the build loads, so a build can run at the same time.
  @copy_module :holo_uu_test

  @max_code_point 0x10FFFF

  @grapheme_lookups [
    :is_control,
    :is_ext_pict,
    :is_extend,
    :is_indic_consonant,
    :is_spacing_mark,
    :is_wide_cp
  ]

  @lv_corners [{0x1100, 0x1161}, {0x1100, 0x1175}, {0x1112, 0x1161}, {0x1112, 0x1175}]

  @lvt_corners [{0xAC00, 0x11A8}, {0xAC00, 0x11C2}, {0xD788, 0x11A8}, {0xD788, 0x11C2}]

  @unicode_util_source :unicode_util
                       |> CompiledErlang.beam_path()
                       |> Path.dirname()
                       |> Path.dirname()
                       |> Path.join("src/unicode_util.erl")

  setup_all do
    binary =
      :unicode_util
      |> CompiledErlang.beam_path()
      |> File.read!()

    copy_binary = exported_copy(binary, @copy_module)
    {:module, @copy_module} = :code.load_binary(@copy_module, ~c"#{@copy_module}", copy_binary)

    on_exit(fn ->
      :code.delete(@copy_module)
      :code.purge(@copy_module)
    end)

    [binary: binary, tables: tables()]
  end

  defp assert_same_as_beam(binary, calls, tmp_dir, opts \\ []) do
    # Has functions unicode_util calls that have no port, like reverse/1.
    {:lists, lists, _path} = :code.get_object_code(:lists)

    js_results = run_js(binary, calls, tmp_dir, [other_modules: [lists]] ++ opts)

    assert js_results == run_beam(binary, calls)
  end

  defp call(module, name, args), do: apply(module, name, args)

  defp call_copy(name, args), do: call(@copy_module, name, args)

  # The functions of the module with an instruction that names the given function, sorted.
  defp callers(binary, {name, arity} = function) do
    mfa = {:unicode_util, name, arity}

    callers =
      for caller <- BeamFile.read(binary).functions,
          {caller.name, caller.arity} != function,
          Enum.any?(caller.body, &(is_tuple(&1) and mfa in Tuple.to_list(&1))),
          do: {caller.name, caller.arity}

    Enum.sort(callers)
  end

  defp compose(pairs, hangul, a, b), do: Map.get(pairs, {a, b}) || hangul_compose(hangul, a, b)

  # Every candidate pair: a code point with a canonical decomposition or in one, then a code point
  # after the first in one. Hangul syllables have no table decomposition.
  defp composition_candidates do
    decompositions =
      for cp <- 0..@max_code_point,
          {_ccc, [_first | _rest] = decomposition, _compat, _category} <-
            [call_copy(:unicode_table, [cp])],
          do: {cp, Enum.map(decomposition, fn {_ccc, part} -> part end)}

    firsts = Enum.flat_map(decompositions, fn {cp, [first | _rest]} -> [cp, first] end)
    seconds = Enum.flat_map(decompositions, fn {_cp, [_first | rest]} -> rest end)

    {Enum.uniq(firsts), Enum.uniq(seconds)}
  end

  defp decode({:relative, offset}, cp), do: cp + offset

  defp decode(template, cp) when is_tuple(template) do
    template
    |> Tuple.to_list()
    |> decode(cp)
    |> List.to_tuple()
  end

  defp decode(template, cp) when is_list(template), do: Enum.map(template, &decode(&1, cp))

  defp decode(template, _cp), do: template

  # The names of the fields the instance of the given lookups gets.
  defp fields(lookups, lookup_compiled? \\ false) do
    js = instance_js(lookups, lookup_compiled?)

    assert [_js, fields_js] =
             Regex.run(~r/\Aconst unicode = new ERTS\.StringUnicode\(\{(.*)\}\);\n\z/, js)

    # The strings are cut first, since the text in them can look like a field.
    fields_js
    |> String.replace(~r/"[^"]*"/, "")
    |> then(&Regex.scan(~r/(?:\A|,)(\w+):/, &1, capture: :all_but_first))
    |> List.flatten()
    |> Enum.map(&String.to_existing_atom/1)
    |> List.delete(:h)
  end

  defp hangul_compose(%{lv: true}, l, v) when l in 0x1100..0x1112 and v in 0x1161..0x1175 do
    0xAC00 + (l - 0x1100) * 588 + (v - 0x1161) * 28
  end

  defp hangul_compose(%{lvt: true}, lv, t)
       when lv in 0xAC00..0xD7A3 and rem(lv - 0xAC00, 28) == 0 and t in 0x11A8..0x11C2 do
    lv + t - 0x11A7
  end

  defp hangul_compose(_hangul, _a, _b), do: false

  # The code points from each run's start up to the next run's start whose decoded value differs
  # from the copy's value, as {code point, decoded, copy's}.
  defp mismatches(name, runs) do
    runs
    |> Enum.chunk_every(2, 1, [{@max_code_point + 1, nil}])
    |> Enum.flat_map(fn [{start, template}, {next, _template}] ->
      for cp <- start..(next - 1)//1,
          decoded <- [decode(template, cp)],
          actual <- [call_copy(name, [cp])],
          decoded !== actual,
          do: {cp, decoded, actual}
    end)
    |> Enum.take(5)
  end

  defp sorted_exports(module) do
    :exports
    |> module.module_info()
    |> Enum.sort()
  end

  describe "build/1" do
    test "leaves no copy loaded", %{binary: binary} do
      build(binary)

      refute :code.is_loaded(:holo_uu_tabs)
    end

    test "raises on a value that doesn't fit the function's shape and leaves no copy loaded" do
      text = """
      -module(unicode_util).
      -export([is_control/1]).
      is_control(_) -> 42.
      """

      forms = :merl.quote(1, String.to_charlist(text))
      {:ok, :unicode_util, binary} = :compile.forms(forms, [:binary])

      assert_raise ArgumentError,
                   "is_control/1 gives 42 for 0, which doesn't fit its boolean shape",
                   fn -> build(binary) end

      refute :code.is_loaded(:holo_uu_tabs)
    end
  end

  describe "exported_copy/2" do
    test "exports every function", %{binary: binary} do
      functions =
        for %{name: name, arity: arity} <- BeamFile.read(binary).functions, do: {name, arity}

      assert sorted_exports(@copy_module) == Enum.sort(functions)
    end

    test "exports every function of a stripped BEAM file", %{binary: binary} do
      {:ok, {:unicode_util, stripped}} = :beam_lib.strip(binary)
      stripped_copy = :holo_uu_strp
      copy_binary = exported_copy(stripped, stripped_copy)
      {:module, ^stripped_copy} = :code.load_binary(stripped_copy, ~c"holo_uu_strp", copy_binary)

      try do
        assert sorted_exports(stripped_copy) == sorted_exports(@copy_module)
        assert call(stripped_copy, :is_wide_cp, [0x1F600])
      after
        :code.delete(stripped_copy)
        :code.purge(stripped_copy)
      end
    end

    test "raises when the copy's name isn't as long as unicode_util", %{binary: binary} do
      assert_raise ArgumentError, "the copy's name must have 12 bytes, got: :short", fn ->
        exported_copy(binary, :short)
      end
    end
  end

  describe "function_js/1" do
    test "each lookup" do
      assert function_js({:case_table, 1}) == "return unicode.caseTable(x0);\n"
      assert function_js({:compose_pair, 2}) == "return unicode.composePair(x0, x1);\n"
      assert function_js({:lookup_category, 1}) == "return unicode.lookupCategory(x0);\n"
      assert function_js({:unicode_table, 1}) == "return unicode.unicodeTable(x0);\n"

      for name <- @grapheme_lookups do
        assert function_js({name, 1}) == ~s'return unicode.is("#{name}", x0);\n'
      end
    end

    test "raises for a function that isn't a table lookup" do
      assert_raise KeyError, fn -> function_js({:subcat_letter, 1}) end
    end
  end

  describe "instance_js/2" do
    test "no instance without a lookup" do
      assert instance_js([], false) == ""
      assert instance_js([], true) == ""
    end

    test "the fields of each lookup" do
      assert fields(case_table: 1) == [
               :casefold,
               :lowercase,
               :titlecase,
               :unassigned,
               :uppercase
             ]

      assert fields(compose_pair: 2) == [:compose, :unassigned]
      assert fields(lookup_category: 1) == [:categories, :category, :unassigned]
      assert fields(unicode_table: 1) == [:canonical, :ccc, :compat, :unassigned]
    end

    test "only its own field for a grapheme lookup", %{tables: tables} do
      for name <- @grapheme_lookups, Map.has_key?(tables, {name, 1}) do
        assert fields([{name, 1}]) == [name]
      end
    end

    test "the tags of compatibility decompositions only for unicode_table/1 with lookup/1" do
      assert fields([unicode_table: 1], true) == [
               :canonical,
               :ccc,
               :compat,
               :compat_tag,
               :unassigned
             ]

      assert fields([case_table: 1, lookup_category: 1], true) ==
               fields([case_table: 1, lookup_category: 1], false)
    end

    test "each field once for more lookups" do
      assert fields(lookup_category: 1, unicode_table: 1) == [
               :canonical,
               :categories,
               :category,
               :ccc,
               :compat,
               :unassigned
             ]
    end
  end

  describe "lookups/1" do
    test "the table lookups :unicode_util defines", %{binary: binary, tables: tables} do
      assert lookups(BeamFile.read(binary)) ==
               MapSet.new(tables, fn {function, _table} -> function end)
    end

    test "only the ones the given functions have", %{binary: binary} do
      beam_file = BeamFile.read(binary)
      functions = Enum.filter(beam_file.functions, &(&1.name in [:gc, :is_control]))

      assert lookups(%{beam_file | functions: functions}) == MapSet.new(is_control: 1)
    end

    test "none for :unicode_util without the table lookups", %{binary: binary} do
      beam_file = BeamFile.read(binary)
      functions = Enum.reject(beam_file.functions, &Map.has_key?(tables(), {&1.name, &1.arity}))

      assert lookups(%{beam_file | functions: functions}) == MapSet.new()
    end

    test "none for a :unicode_util other than the one the tables are built from" do
      binary =
        compile_erlang("""
        -module(unicode_util).
        -export([is_control/1]).
        is_control(_) -> true.
        """)

      assert lookups(BeamFile.read(binary)) == MapSet.new()
    end

    test "none for a :unicode_util BeamFile built by hand", %{binary: binary} do
      assert lookups(%{BeamFile.read(binary) | md5: nil}) == MapSet.new()
    end

    test "none for another module with a function named like a table lookup" do
      binary =
        compile_erlang("""
        -module(unicode_tables_test_other).
        -export([case_table/1]).
        case_table(X) -> X.
        """)

      assert lookups(BeamFile.read(binary)) == MapSet.new()
    end
  end

  # The client's unicode_table/1 gives the right tag of a compatibility decomposition only when
  # lookup/1 is compiled, and its category slot is always lookup_category, which lookup_category/1
  # then answers. Its case_table/1 always gives a 4-tuple, which subcat_letter/1 misreads, so only
  # lookup_category/1, which the client answers itself, may call that one. A new function that calls
  # one of them can read more, so check what it reads before adding it here.
  describe "callers in :unicode_util" do
    test "case_table/1", %{binary: binary} do
      assert callers(binary, {:case_table, 1}) == [
               casefold: 1,
               get_case: 1,
               lowercase: 1,
               subcat_letter: 1,
               titlecase: 1,
               uppercase: 1
             ]
    end

    test "subcat_letter/1", %{binary: binary} do
      assert callers(binary, {:subcat_letter, 1}) == [lookup_category: 1]
    end

    test "unicode_table/1", %{binary: binary} do
      callers = callers(binary, {:unicode_table, 1})

      # category/1 is new in OTP 29. It reads the category only.
      assert List.delete(callers, {:category, 1}) == [
               compose: 1,
               compose_compat: 1,
               compose_compat_many: 4,
               compose_many: 4,
               decompose: 1,
               decompose_1: 1,
               decompose_compat: 1,
               decompose_compat_1: 1,
               lookup: 1
             ]
    end

    test "lookup_category/1", %{binary: binary} do
      assert callers(binary, {:lookup_category, 1}) == [category: 2]
    end
  end

  describe "in compiled code" do
    @describetag :tmp_dir

    test "the whole module", %{binary: binary, tmp_dir: tmp_dir} do
      js =
        binary
        |> BeamFile.read()
        |> Bytecode.compile()

      assert [instance_js] = Regex.run(~r/^const unicode = .*$/m, js)
      assert instance_js =~ "compat_tag:"
      refute js =~ "unicodeTables"

      # A letter with a canonical decomposition, one with a tagged compatibility decomposition, an
      # unassigned character and an emoji.
      calls =
        Enum.map([0xE9, 0xFB01, 0xB2, 0x378, 0x1F600], &{:lookup, [&1]}) ++
          [{:nfkd, [[0xFB01, 0xB2]]}, {:uppercase, [[?a]]}, {:gc, [[?e, 0x301, ?a]]}]

      assert_same_as_beam(binary, calls, tmp_dir)
    end

    test "a module with only some functions", %{binary: binary, tmp_dir: tmp_dir} do
      beam_file = BeamFile.read(binary)
      functions = MapSet.new(nfd: 1, uppercase: 1)
      js = Bytecode.compile(beam_file, Bytecode.families(), functions: functions)

      assert [instance_js] = Regex.run(~r/^const unicode = .*$/m, js)
      assert instance_js =~ "canonical:"
      assert instance_js =~ "uppercase:"
      refute instance_js =~ "compat_tag:"
      refute instance_js =~ "categories:"

      calls = [{:nfd, [[0xE9, ?a]]}, {:nfd, [[0xAC01]]}, {:uppercase, [[?a, 0xDF]]}]

      assert_same_as_beam(binary, calls, tmp_dir, functions: functions)
    end

    test "a module without a lookup", %{binary: binary} do
      js =
        binary
        |> BeamFile.read()
        |> Bytecode.compile(Bytecode.families(), functions: MapSet.new(spec_version: 0))

      refute js =~ "StringUnicode"
    end

    test "another module with functions named like table lookups" do
      js =
        """
        -module(unicode_tables_test_named).
        -export([lookup/1, unicode_table/1]).
        lookup(X) -> unicode_table(X).
        unicode_table(X) -> {X}.
        """
        |> compile_erlang()
        |> BeamFile.read()
        |> Bytecode.compile()

      refute js =~ "unicode."
      refute js =~ "StringUnicode"
    end
  end

  describe "tables/0" do
    test "has a table for every lookup the module defines", %{tables: tables} do
      exports = @copy_module.module_info(:exports)

      expected =
        Enum.filter(
          [
            case_table: 1,
            compose_pair: 2,
            is_control: 1,
            is_ext_pict: 1,
            is_extend: 1,
            is_indic_consonant: 1,
            is_spacing_mark: 1,
            is_wide_cp: 1,
            lookup_category: 1,
            unicode_table: 1
          ],
          &(&1 in exports)
        )

      functions =
        tables
        |> Map.keys()
        |> Enum.sort()

      assert functions == expected
    end

    test "each unary table gives the copy's value at every code point", %{tables: tables} do
      for {{name, 1}, table} <- tables do
        assert {name, mismatches(name, table.runs)} == {name, []}
      end
    end

    test "each unary table's runs are sorted, start at 0 and differ from their neighbours", %{
      tables: tables
    } do
      for {{name, 1}, %{runs: runs}} <- tables do
        assert {name, elem(hd(runs), 0)} == {name, 0}

        for [{start, template}, {next, next_template}] <- Enum.chunk_every(runs, 2, 1, :discard) do
          assert start < next
          assert {name, next, template != next_template} == {name, next, true}
        end
      end
    end

    test "compose_pair/2's table pairs match the copy", %{tables: tables} do
      for {a, b, composed} <- tables[{:compose_pair, 2}].pairs do
        assert {a, b, call_copy(:compose_pair, [a, b])} == {a, b, composed}
      end
    end

    # The candidates are the build's own, so the source's clauses check that none is missed. Some
    # OTP installs ship without the sources, like Debian's without its erlang-src package.
    @tag skip: !File.exists?(@unicode_util_source) && "OTP is installed without its sources"
    test "compose_pair/2's table pairs are the literal clauses of its source", %{tables: tables} do
      source = File.read!(@unicode_util_source)

      clauses =
        ~r/^compose_pair\((\d+),(\d+)\) -> (\d+);\r?$/m
        |> Regex.scan(source, capture: :all_but_first)
        |> Enum.map(fn [a, b, composed] ->
          {String.to_integer(a), String.to_integer(b), String.to_integer(composed)}
        end)
        |> Enum.sort()

      assert tables[{:compose_pair, 2}].pairs == clauses

      # Besides them, only the catch-all and, when Hangul composes, its two clause groups.
      %{lv: lv?, lvt: lvt?} = tables[{:compose_pair, 2}].hangul
      heads = Regex.scan(~r/^compose_pair\(/m, source)

      assert length(heads) == length(clauses) + 1 + if(lv? and lvt?, do: 2, else: 0)
    end

    test "compose_pair/2 gives false for every candidate pair not in the table", %{
      tables: tables
    } do
      table = tables[{:compose_pair, 2}]
      table_pairs = MapSet.new(table.pairs, fn {a, b, _composed} -> {a, b} end)
      {firsts, seconds} = composition_candidates()

      for a <- firsts,
          b <- seconds,
          not MapSet.member?(table_pairs, {a, b}) do
        assert {a, b, hangul_compose(table.hangul, a, b)} ==
                 {a, b, call_copy(:compose_pair, [a, b])}
      end
    end

    test "compose_pair/2 agrees with the copy on random pairs", %{tables: tables} do
      %{pairs: table_pairs, hangul: hangul} = tables[{:compose_pair, 2}]
      pairs = Map.new(table_pairs, fn {a, b, composed} -> {{a, b}, composed} end)

      :rand.seed(:exsss, {2288, 1, 1})

      for _i <- 1..10_000 do
        a = :rand.uniform(@max_code_point + 1) - 1
        b = :rand.uniform(@max_code_point + 1) - 1

        assert {a, b, compose(pairs, hangul, a, b)} == {a, b, call_copy(:compose_pair, [a, b])}
      end
    end

    test "compose_pair/2's Hangul flags match the copy at each group's corners", %{
      tables: tables
    } do
      hangul = tables[{:compose_pair, 2}].hangul

      for {a, b} <- @lv_corners ++ @lvt_corners do
        assert {a, b, hangul_compose(hangul, a, b)} == {a, b, call_copy(:compose_pair, [a, b])}
      end
    end

    # The setup copies the tables into the test process, so they're fetched twice here.
    test "returns the same term twice" do
      assert :erts_debug.same(tables(), tables())
    end
  end
end
