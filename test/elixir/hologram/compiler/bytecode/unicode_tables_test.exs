defmodule Hologram.Compiler.Bytecode.UnicodeTablesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.UnicodeTables
  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1]

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.CompiledErlang

  # A copy of unicode_util with every function exported, which the tests compare the tables with.
  # Its name differs from the one the build loads, so a build can run at the same time.
  @copy_module :holo_uu_test

  @max_code_point 0x10FFFF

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

  defp call(module, name, args), do: apply(module, name, args)

  defp call_copy(name, args), do: call(@copy_module, name, args)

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

  describe "function_js/3" do
    test "a unary lookup" do
      assert function_js({:is_wide_cp, 1}, "{L}", "f3") == {
               "let f3Table;\n",
               "return ERTS.unicodeTables.lookup(f3Table ??= ERTS.unicodeTables.decode({L}), x0);\n"
             }
    end

    test "compose_pair/2" do
      assert function_js({:compose_pair, 2}, "{L}", "f12") == {
               "let f12Table;\n",
               "return ERTS.unicodeTables.compose(f12Table ??= ERTS.unicodeTables.decode({L}), " <>
                 "x0, x1);\n"
             }
    end

    test "raises for a function that isn't a table lookup" do
      assert_raise ArgumentError,
                   "{:subcat_letter, 1} isn't a table lookup of :unicode_util",
                   fn ->
                     function_js({:subcat_letter, 1}, "{L}", "f3")
                   end
    end
  end

  describe "literal/1" do
    test "a table of constant values" do
      table = %{runs: [{0, false}, {10, true}, {15, false}], out_of_range: false}

      assert literal(table) == ~S|{k:["false","true"],s:[0,10,5],v:[0,1,0],o:[0]}|
    end

    test "relative integers are holes with their offsets after the skeleton index" do
      table = %{
        runs: [
          {0, {{:relative, 0}, {:relative, 0}}},
          {65, {{:relative, 0}, {:relative, 32}}},
          {91, {3, [{0, {:relative, -10}}, {230, {:relative, 7}}], [], {:other, :control}}}
        ],
        out_of_range: {{:relative, 0}, {:relative, 0}}
      }

      assert literal(table) ==
               ~S|{k:["{@,@}","{3,[{0,@},{230,@}],[],{other,control}}"],s:[0,65,26],| <>
                 ~S|v:[0,0,0,0,0,32,1,-10,7],o:[0,0,0]}|
    end

    test "an out-of-range value no run has gets its own skeleton" do
      table = %{runs: [{0, true}], out_of_range: {0, [], [], :lookup_category}}

      assert literal(table) == ~S|{k:["true","{0,[],[],lookup_category}"],s:[0],v:[0],o:[1]}|
    end

    test "quotes atoms that aren't bare, escaping backslashes and quotes" do
      table = %{
        runs: [{0, {:"Quoted atom", :"it's", :"a\\b", :noBreak, :x@y, :""}}],
        out_of_range: false
      }

      assert literal(table) ==
               ~S|{k:["{'Quoted atom','it\\'s','a\\\\b',noBreak,x@y,''}","false"],| <>
                 ~S|s:[0],v:[0],o:[1]}|
    end

    test "compose_pair/2's pairs with the first code points as differences, then the flags" do
      table = %{
        pairs: [{0x41, 0x300, 0xC0}, {0x41, 0x301, 0xC1}, {0x45, 0x301, 0xC9}],
        hangul: %{lv: true, lvt: false},
        out_of_range: false
      }

      assert literal(table) == "{p:[65,768,192,0,769,193,4,769,201],h:[true,false]}"
    end
  end

  describe "literals/1" do
    test "the literal of each table of :unicode_util", %{binary: binary, tables: tables} do
      expected = Map.new(tables, fn {function, table} -> {function, literal(table)} end)

      assert literals(BeamFile.read(binary)) == expected
    end

    test "none for :unicode_util without the table lookups", %{binary: binary} do
      beam_file = BeamFile.read(binary)
      functions = Enum.reject(beam_file.functions, &Map.has_key?(tables(), {&1.name, &1.arity}))

      assert literals(%{beam_file | functions: functions}) == %{}
    end

    test "none for a :unicode_util other than the one the tables are built from" do
      binary =
        compile_erlang("""
        -module(unicode_util).
        -export([is_control/1]).
        is_control(_) -> true.
        """)

      assert literals(BeamFile.read(binary)) == %{}
    end

    test "none for a :unicode_util BeamFile built by hand", %{binary: binary} do
      assert literals(%{BeamFile.read(binary) | md5: nil}) == %{}
    end

    test "none for another module with a function named like a table lookup" do
      binary =
        compile_erlang("""
        -module(unicode_tables_test_other).
        -export([case_table/1]).
        case_table(X) -> X.
        """)

      assert literals(BeamFile.read(binary)) == %{}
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
