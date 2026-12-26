defmodule Hologram.Compiler.Bytecode.Instructions.MovesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions.Calls
  alias Hologram.Compiler.Bytecode.Instructions.Moves
  alias Hologram.Compiler.Bytecode.UnsupportedError

  @families [Moves, Calls]

  # A fun needs a module in its context, or Interpreter.inspect/1 crashes on it.
  @context_js ~s/Interpreter.buildContext({module: Type.alias("MovesTest")})/

  @fun_js "Type.anonymousFunction(2, [], #{@context_js})"
  @pid_js ~s/Type.pid("nonode@nohost", [11, 222, 0])/
  @port_js ~s/Type.port("nonode@nohost", [11, 0])/
  @ref_js ~s/Type.reference("nonode@nohost", 0, [3, 2, 1])/

  defp beam_file(module, functions) do
    %BeamFile{
      module: module,
      exports: MapSet.new(functions, &{&1.name, &1.arity}),
      functions: functions
    }
  end

  # f/arity with entry label 2, fail label 1 and a local label 3 at the end.
  defp function(body, arity) do
    %{
      name: :f,
      arity: arity,
      entry: 2,
      fail: 1,
      location: nil,
      body: body ++ [{:label, 3}, :return]
    }
  end

  defp compile(body, arity \\ 1) do
    :m
    |> beam_file([function(body, arity)])
    |> Bytecode.compile(@families)
  end

  defp assert_keys(binary, keys) do
    used = instruction_keys(binary)
    assert Enum.all?(keys, &(&1 in used)), "#{inspect(keys)} not all in #{inspect(used)}"
  end

  describe "encoding" do
    test "move" do
      assert compile([
               {:move, {:x, 0}, {:x, 1}},
               {:move, {:tr, {:x, 1}, {:t_integer, :any}}, {:y, 0}},
               {:move, {:atom, :a}, {:x, 0}},
               {:move, nil, {:x, 2}}
             ]) ==
               normalize_newlines("""
               (() => {
               const m = "m";
               const c0 = Type.atom("a"), c1 = Type.list([]);
               const f0 = Interpreter.defineErlangFunction(m, "f", 1, (x0) => {
               let x1, x2, y0;
               let label = 2;
               body: for (;;) {
               switch (label) {
               case 2:
               x1 = x0;
               y0 = x1;
               x0 = c0;
               x2 = c1;
               case 3:
               return x0;
               }
               }
               });
               })();
               """)
    end

    test "swap declares its temporary in a block" do
      assert compile([{:swap, {:x, 0}, {:y, 1}}]) =~ "\n{const t = x0; x0 = y1; y1 = t;}\n"
    end

    test "jump to a local label and to the fail label" do
      js = compile([{:jump, {:f, 3}}, {:jump, {:f, 1}}], 2)

      assert js =~ "\n{label = 3; continue body;}\n"
      assert js =~ ~s/\nreturn Interpreter.raiseFunctionClause(m, "f", [x0, x1]);\n/
    end

    test "one-operand type tests" do
      for {name, predicate} <- [
            is_atom: "Type.isAtom(x0)",
            is_binary: "Type.isBinary(x0)",
            is_bitstr: "Type.isBitstring(x0)",
            is_boolean: "Type.isBoolean(x0)",
            is_float: "Type.isFloat(x0)",
            is_function: "Type.isAnonymousFunction(x0)",
            is_integer: "Type.isInteger(x0)",
            is_list: "Type.isList(x0)",
            is_map: "Type.isMap(x0)",
            is_nil: "Type.isEmptyList(x0)",
            is_nonempty_list: "Type.isNonemptyList(x0)",
            is_number: "Type.isNumber(x0)",
            is_pid: "Type.isPid(x0)",
            is_port: "Type.isPort(x0)",
            is_reference: "Type.isReference(x0)",
            is_tuple: "Type.isTuple(x0)"
          ] do
        assert compile([{:test, name, {:f, 3}, [{:tr, {:x, 0}, :any}]}]) =~
                 "\nif (!(#{predicate})) {label = 3; continue body;}\n"
      end
    end

    test "a failing test jumps to the fail label" do
      assert compile([{:test, :is_atom, {:f, 1}, [{:x, 0}]}]) =~
               ~s/\nif (!(Type.isAtom(x0))) return Interpreter.raiseFunctionClause(m, "f", [x0]);\n/
    end

    test "is_function2 with a literal arity" do
      assert compile([{:test, :is_function2, {:f, 3}, [{:x, 0}, {:integer, 2}]}]) =~
               "\nif (!(Type.isAnonymousFunction(x0) && x0.arity === 2)) " <>
                 "{label = 3; continue body;}\n"
    end

    test "is_function2 with a register arity" do
      assert compile([{:test, :is_function2, {:f, 3}, [{:x, 0}, {:x, 1}]}], 2) =~
               "\nif (!(Type.isAnonymousFunction(x0) && Type.isInteger(x1) && " <>
                 "x0.arity === Type.integerToNumber(x1))) {label = 3; continue body;}\n"
    end

    test "test_arity" do
      assert compile([{:test, :test_arity, {:f, 3}, [{:x, 0}, 2]}]) =~
               "\nif (!(Type.tupleSize(x0) === 2)) {label = 3; continue body;}\n"
    end

    test "is_tuple followed by test_arity becomes one test" do
      for {term, tuple} <- [
            {{:x, 0}, {:x, 0}},
            {{:x, 0}, {:tr, {:x, 0}, {:t_tuple, 2, true, %{}}}},
            {{:tr, {:x, 0}, :any}, {:x, 0}}
          ] do
        js =
          compile([
            {:test, :is_tuple, {:f, 3}, [term]},
            {:test, :test_arity, {:f, 3}, [tuple, 2]}
          ])

        assert js =~
                 "case 2:\nif (!(Type.isTupleOfSize(x0, 2))) {label = 3; continue body;}\ncase 3:"
      end
    end

    test "is_tuple and test_arity stay two tests unless they are adjacent, of one operand and label" do
      is_tuple = {:test, :is_tuple, {:f, 3}, [{:x, 0}]}

      for tests <- [
            [is_tuple, {:test, :test_arity, {:f, 3}, [{:x, 1}, 2]}],
            [is_tuple, {:test, :test_arity, {:f, 4}, [{:x, 0}, 2]}],
            [is_tuple, {:label, 5}, {:test, :test_arity, {:f, 3}, [{:x, 0}, 2]}],
            [is_tuple, {:move, {:x, 1}, {:x, 0}}, {:test, :test_arity, {:f, 3}, [{:x, 0}, 2]}]
          ] do
        js = compile(Enum.concat(tests, [{:label, 4}]), 2)

        assert js =~ "if (!(Type.isTuple(x0))) {label = 3; continue body;}\n"

        assert js =~
                 ~r/if \(!\(Type\.tupleSize\(x[01]\) === 2\)\) \{label = [34]; continue body;\}\n/

        refute js =~ "isTupleOfSize"
      end
    end

    test "is_tagged_tuple" do
      assert compile([{:test, :is_tagged_tuple, {:f, 3}, [{:x, 0}, 3, {:atom, :"it's \"ok\""}]}]) =~
               ~s/\nif (!(Type.isRecordTuple(x0, "it's \\"ok\\"", 3))) {label = 3; continue body;}\n/
    end

    test "comparisons" do
      for {name, condition} <- [
            is_eq: "Interpreter.isEqual(x0, c0)",
            is_eq_exact: "Interpreter.isStrictlyEqual(x0, c0)",
            is_ge: "Interpreter.isAtLeast(x0, c0)",
            is_lt: "Interpreter.isLess(x0, c0)",
            is_ne: "!Interpreter.isEqual(x0, c0)",
            is_ne_exact: "!Interpreter.isStrictlyEqual(x0, c0)"
          ] do
        assert compile([{:test, name, {:f, 3}, [{:x, 0}, {:literal, "a"}]}]) =~
                 "\nif (!(#{condition})) {label = 3; continue body;}\n"
      end
    end

    test "exact comparisons with an atom compare in place" do
      for {name, op} <- [is_eq_exact: "===", is_ne_exact: "!=="] do
        assert compile([{:test, name, {:f, 3}, [{:x, 0}, {:atom, :a}]}]) =~
                 "\nif (!(x0 #{op} c0)) {label = 3; continue body;}\n"
      end
    end

    test "exact comparisons with nonode@nohost match the client's node name too" do
      for {name, condition} <- [
            is_eq_exact: "(x0 === c0 || x0 === c1)",
            is_ne_exact: "(x0 !== c0 && x0 !== c1)"
          ] do
        assert compile([{:test, name, {:f, 3}, [{:x, 0}, {:atom, :nonode@nohost}]}]) =~
                 "\nif (!(#{condition})) {label = 3; continue body;}\n"
      end
    end

    test "exact comparisons with a small tuple compare in place" do
      check =
        "Type.isTupleOfSize(x0, 2) && " <>
          "Type.tupleGet(x0, 0) === c0 && Type.tupleGet(x0, 1) === 0"

      for {name, condition} <- [is_eq_exact: check, is_ne_exact: "!(#{check})"] do
        assert compile([{:test, name, {:f, 3}, [{:x, 0}, {:literal, {:num, 0}}]}]) =~
                 "\nif (!(#{condition})) {label = 3; continue body;}\n"
      end
    end

    test "exact comparisons with an integer literal compare in place" do
      for {name, op} <- [is_eq_exact: "===", is_ne_exact: "!=="],
          {args, left, right} <- [
            {[{:x, 0}, {:integer, 0}], "x0", "0"},
            {[{:tr, {:y, 1}, :any}, {:integer, -5}], "y1", "-5"},
            {[{:integer, 5}, {:x, 0}], "x0", "5"},
            {[{:x, 0}, {:integer, 9_007_199_254_740_992}], "x0", "9007199254740992n"}
          ] do
        js = compile([{:test, name, {:f, 3}, args}])

        assert js =~ "\nif (!(#{left} #{op} #{right})) {label = 3; continue body;}\n"
        refute js =~ "const c0"
      end
    end

    test "ordering comparisons take small integer literals in place" do
      for {name, helper} <- [is_ge: "isAtLeast", is_lt: "isLess"],
          {args, args_js} <- [
            {[{:x, 0}, {:y, 1}], "x0, y1"},
            {[{:tr, {:x, 0}, :any}, {:integer, 5}], "x0, 5"},
            {[{:integer, 5}, {:x, 0}], "5, x0"},
            {[{:x, 0}, {:integer, -5}], "x0, -5"}
          ] do
        js = compile([{:test, name, {:f, 3}, args}])

        assert js =~
                 "\nif (!(Interpreter.#{helper}(#{args_js}))) {label = 3; continue body;}\n"

        refute js =~ "const c0"
      end
    end

    test "ordering comparisons with a literal that isn't a small integer take a constant" do
      for {name, helper} <- [is_ge: "isAtLeast", is_lt: "isLess"],
          literal <- [{:integer, 9_007_199_254_740_992}, {:float, 1.5}] do
        assert compile([{:test, name, {:f, 3}, [{:x, 0}, literal]}]) =~
                 "\nif (!(Interpreter.#{helper}(x0, c0))) {label = 3; continue body;}\n"
      end
    end

    test "select_val on atoms, to a local label and the fail label" do
      list = [{:atom, :a}, {:f, 3}, {:atom, :"b\"c"}, {:f, 4}]

      assert compile([{:select_val, {:x, 0}, {:f, 1}, {:list, list}}, {:label, 4}]) =~
               ~s/\nswitch (Type.atomText(x0)) {\n/ <>
                 ~s/case "a": label = 3; continue body;\n/ <>
                 ~s/case "b\\"c": label = 4; continue body;\n/ <>
                 ~s/default: return Interpreter.raiseFunctionClause(m, "f", [x0]);\n}\n/
    end

    test "select_val on nonode@nohost matches the client's node name too" do
      list = [{:atom, :nonode@nohost}, {:f, 3}, {:atom, :a}, {:f, 4}]

      assert compile([{:select_val, {:x, 0}, {:f, 1}, {:list, list}}, {:label, 4}]) =~
               ~s/\nswitch (Type.atomText(x0)) {\n/ <>
                 ~s/case "nonode@nohost": case "hologram_client": label = 3; continue body;\n/ <>
                 ~s/case "a": label = 4; continue body;\n/ <>
                 "default: "
    end

    test "select_val on nonode@nohost in an Elixir module matches only that name" do
      list = [{:atom, :nonode@nohost}, {:f, 3}, {:atom, :a}, {:f, 4}]
      body = [{:select_val, {:x, 0}, {:f, 1}, {:list, list}}, {:label, 4}]

      js =
        MyModule
        |> beam_file([function(body, 1)])
        |> Bytecode.compile(@families)

      assert js =~ ~s/case "nonode@nohost": label = 3; continue body;\n/
      refute js =~ "hologram_client"
    end

    test "select_val on nonode@nohost and the client's node name keeps their cases apart" do
      list = [{:atom, :nonode@nohost}, {:f, 3}, {:atom, :hologram_client}, {:f, 4}]

      assert compile([{:select_val, {:x, 0}, {:f, 1}, {:list, list}}, {:label, 4}]) =~
               ~s/\nswitch (Type.atomText(x0)) {\n/ <>
                 ~s/case "nonode@nohost": label = 3; continue body;\n/ <>
                 ~s/case "hologram_client": label = 4; continue body;\n/ <>
                 "default: "
    end

    test "select_val on integers" do
      list = [
        {:integer, -5},
        {:f, 3},
        {:integer, 9_007_199_254_740_991},
        {:f, 3},
        {:integer, 9_007_199_254_740_992},
        {:f, 3},
        {:integer, -9_007_199_254_740_991},
        {:f, 3},
        {:integer, -9_007_199_254_740_992},
        {:f, 3},
        {:integer, 100_000_000_000_000_000_000},
        {:f, 1}
      ]

      assert compile([{:select_val, {:tr, {:x, 0}, :any}, {:f, 3}, {:list, list}}]) =~
               "\nswitch (x0) {\n" <>
                 "case -5: label = 3; continue body;\n" <>
                 "case 9007199254740991: label = 3; continue body;\n" <>
                 "case 9007199254740992n: label = 3; continue body;\n" <>
                 "case -9007199254740991: label = 3; continue body;\n" <>
                 "case -9007199254740992n: label = 3; continue body;\n" <>
                 "case 100000000000000000000n: " <>
                 ~s/return Interpreter.raiseFunctionClause(m, "f", [x0]);\n/ <>
                 "default: label = 3; continue body;\n}\n"
    end

    test "select_val on integers past 128 bits, which are literals" do
      list = [
        {:integer, 1},
        {:f, 3},
        {:literal, 340_282_366_920_938_463_463_374_607_431_768_211_456},
        {:f, 3},
        {:literal, -340_282_366_920_938_463_463_374_607_431_768_211_456},
        {:f, 3}
      ]

      assert compile([{:select_val, {:x, 0}, {:f, 3}, {:list, list}}]) =~
               "\nswitch (x0) {\n" <>
                 "case 1: label = 3; continue body;\n" <>
                 "case 340282366920938463463374607431768211456n: label = 3; continue body;\n" <>
                 "case -340282366920938463463374607431768211456n: label = 3; continue body;\n" <>
                 "default: label = 3; continue body;\n}\n"
    end

    test "select_val on floats is an if-chain that tells -0.0 from 0.0" do
      list = [{:float, -0.0}, {:f, 3}, {:float, 0.0}, {:f, 4}, {:float, 1.0e20}, {:f, 4}]

      assert compile([{:select_val, {:x, 0}, {:f, 1}, {:list, list}}, {:label, 4}]) =~
               "\nif (Type.isFloat(x0) && Object.is(Type.floatToNumber(x0), -0.0)) " <>
                 "{label = 3; continue body;}\n" <>
                 "if (Type.isFloat(x0) && Object.is(Type.floatToNumber(x0), 0.0)) " <>
                 "{label = 4; continue body;}\n" <>
                 "if (Type.isFloat(x0) && Object.is(Type.floatToNumber(x0), 1.0e20)) " <>
                 "{label = 4; continue body;}\n" <>
                 ~s/return Interpreter.raiseFunctionClause(m, "f", [x0]);\n/
    end

    test "select_val on mixed values raises" do
      list = [{:atom, :a}, {:f, 3}, {:integer, 1}, {:f, 3}]

      assert_raise UnsupportedError, ~r/can't compile \{:select_val, .* in :m\.f\/1/, fn ->
        compile([{:select_val, {:x, 0}, {:f, 1}, {:list, list}}])
      end
    end

    test "select_val on literals that aren't integers raises" do
      list = [{:literal, {1, 2}}, {:f, 3}, {:literal, "a"}, {:f, 3}]

      assert_raise UnsupportedError, ~r/can't compile \{:select_val, .* in :m\.f\/1/, fn ->
        compile([{:select_val, {:x, 0}, {:f, 1}, {:list, list}}])
      end
    end

    test "select_tuple_arity" do
      list = [1, {:f, 3}, 2, {:f, 4}]

      assert compile([{:select_tuple_arity, {:x, 0}, {:f, 1}, {:list, list}}, {:label, 4}]) =~
               "\nswitch (Type.tupleSize(x0)) {\n" <>
                 "case 1: label = 3; continue body;\n" <>
                 "case 2: label = 4; continue body;\n" <>
                 ~s/default: return Interpreter.raiseFunctionClause(m, "f", [x0]);\n}\n/
    end
  end

  describe "running" do
    @moduletag :tmp_dir

    test "type tests", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_types).
      -export([types/1, list_or_number/1]).
      types(X) when is_integer(X) -> integer;
      types(X) when is_float(X) -> float;
      types(X) when is_boolean(X) -> boolean;
      types(X) when is_atom(X) -> atom;
      types(X) when is_binary(X) -> binary;
      types(X) when is_bitstring(X) -> bitstring;
      types([]) -> nil;
      types([_ | _]) -> nonempty_list;
      types(X) when is_tuple(X) -> tuple;
      types(X) when is_map(X) -> map;
      types(X) when is_pid(X) -> pid;
      types(X) when is_port(X) -> port;
      types(X) when is_reference(X) -> reference;
      types(X) when is_function(X) -> function.
      list_or_number(X) when is_list(X) -> list;
      list_or_number(X) when is_number(X) -> number.
      """

      binary = compile_erlang(source)

      tests = [:is_integer, :is_float, :is_boolean, :is_atom, :is_binary, :is_bitstr, :is_nil]

      more_tests =
        [:is_nonempty_list, :is_tuple, :is_map, :is_pid, :is_port, :is_reference] ++
          [:is_function, :is_list, :is_number]

      assert_keys(binary, Enum.map(tests ++ more_tests, &{:test, &1}))

      values = [5, -1.5, true, false, :a, "b", <<1::3>>, [], [1, 2], [1 | 2], {}, {1}, %{a: 1}]

      list_or_number = [
        {:list_or_number, [[]]},
        {:list_or_number, [[1 | 2]]},
        {:list_or_number, [7]},
        {:list_or_number, [7.0]},
        {:list_or_number, [:a]}
      ]

      assert_runs_like_beam(source, Enum.map(values, &{:types, [&1]}) ++ list_or_number, tmp_dir)

      js_calls = for js <- [@pid_js, @port_js, @ref_js, @fun_js], do: {:types, [{:js, js}]}

      assert run_js(binary, js_calls, tmp_dir) == [
               {:ok, :pid},
               {:ok, :port},
               {:ok, :reference},
               {:ok, :function}
             ]
    end

    test "is_function2 with a literal arity", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_fun2).
      -export([fun2/1]).
      fun2(F) when is_function(F, 2) -> yes;
      fun2(_) -> no.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [{:test, :is_function2}])

      assert_runs_like_beam(source, [{:fun2, [:a]}, {:fun2, [{1, 2}]}], tmp_dir)

      fun1_js = "Type.anonymousFunction(1, [], #{@context_js})"

      assert run_js(binary, [{:fun2, [{:js, @fun_js}]}, {:fun2, [{:js, fun1_js}]}], tmp_dir) ==
               [{:ok, :yes}, {:ok, :no}]
    end

    # Real functions never give is_function2 a register arity: is_function(F, N) compiles to a
    # bif and is_eq_exact.
    test "is_function2 with a register arity", %{tmp_dir: tmp_dir} do
      body = [
        {:test, :is_function2, {:f, 4}, [{:x, 0}, {:x, 1}]},
        {:move, {:atom, :yes}, {:x, 0}},
        :return,
        {:label, 4},
        {:move, {:atom, :no}, {:x, 0}}
      ]

      calls = [
        {:f, [:a, 2]},
        {:f, [{:js, @fun_js}, 2]},
        {:f, [{:js, @fun_js}, 1]},
        {:f, [{:js, @fun_js}, 2.0]},
        {:f, [{:js, @fun_js}, :a]}
      ]

      assert run_js(beam_file(:moves_test_fun2_reg, [function(body, 2)]), calls, tmp_dir) == [
               {:ok, :no},
               {:ok, :yes},
               {:ok, :no},
               {:ok, :no},
               {:ok, :no}
             ]
    end

    test "is_tagged_tuple", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_tagged).
      -export([tagged/1]).
      tagged({ok, _}) -> yes;
      tagged(_) -> no.
      """

      assert_keys(compile_erlang(source), [{:test, :is_tagged_tuple}])

      calls =
        for arg <- [
              {:ok, 1},
              {:ok, :ok},
              {:ok},
              {:ok, 1, 2},
              {:error, 1},
              {1, :ok},
              :ok,
              [:ok, 1]
            ],
            do: {:tagged, [arg]}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "test_arity", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_pair).
      -export([pair/1]).
      pair({_, _}) -> two;
      pair(_) -> other.
      """

      assert_keys(compile_erlang(source), [{:test, :is_tuple}, {:test, :test_arity}])

      calls = for arg <- [{1, 2}, {}, {1}, {1, 2, 3}, :a, [1, 2]], do: {:pair, [arg]}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "jump and move", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_orf).
      -export([orf/2]).
      orf(X, Y) when is_integer(X); is_atom(Y) -> yes;
      orf(_, _) -> no.
      """

      assert_keys(compile_erlang(source), [:jump, :move])

      calls =
        for args <- [[1, 2], [1, :a], [:a, :b], [:a, 1], [1.0, 2]], do: {:orf, args}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "no matching clause raises function_clause", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_clause).
      -export([int/2]).
      int(X, Y) when is_integer(X), is_integer(Y) -> ok.
      """

      assert_runs_like_beam(source, [{:int, [1, 2]}, {:int, [1, :a]}, {:int, [:a, 2]}], tmp_dir)
    end

    # A boolean result folds into a bif, which calls_test.exs covers, so the comparisons return yes
    # or no. Local funs other than made-up ones, pids, ports and refs are left out: they can't be
    # encoded as JS args.
    test "comparisons", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_compare).
      -export([eq/2, eqx/2, lt/2, ge/2]).
      eq(X, Y) when X == Y -> yes; eq(_, _) -> no.
      eqx(X, Y) when X =:= Y -> yes; eqx(_, _) -> no.
      lt(X, Y) when X < Y -> yes; lt(_, _) -> no.
      ge(X, Y) when X >= Y -> yes; ge(_, _) -> no.
      """

      assert_keys(compile_erlang(source), [
        {:test, :is_eq},
        {:test, :is_eq_exact},
        {:test, :is_lt},
        {:test, :is_ge}
      ])

      pairs = [
        [1, 1],
        [1, 1.0],
        [1.0, 1],
        [1, 2],
        [2, 1.5],
        [:a, :a],
        [:a, :b],
        [1, :a],
        [:a, {}],
        [{1, :a}, {1.0, :a}],
        [{1, 2}, {1, 3}],
        [{1}, {1, 2}],
        [[1, 2], [1.0, 2]],
        [[1], [1 | 2]],
        [[], [1]],
        [{}, []],
        ["ab", "ab"],
        ["ab", "b"],
        [<<1::3>>, <<1::4>>],
        [%{}, %{}],
        [%{a: 1, b: 2}, %{a: 1, b: 2}],
        [%{b: 1}, %{a: 1, c: 1}],
        [%{a: 2}, %{b: 1}],
        [%{a: 1, b: 2}, %{a: 2, b: 1}],
        [%{1 => :a}, %{1.0 => :a}],
        [%{a: 1}, %{a: 1.0}],
        [%{}, 1],
        [%{}, :a],
        [%{a: 1}, {1, 2}],
        [%{a: 1}, []],
        [%{a: 1}, [1]],
        [%{a: 1}, "ab"],
        [&:lists.map/2, &:lists.map/2],
        [&:lists.map/2, &:lists.filter/2],
        [&:lists.seq/2, &:lists.seq/3],
        [&:lists.map/2, &:maps.map/2],
        [&:lists.map/2, :a],
        [&:lists.map/2, {}],
        [&:lists.map/2, %{a: 1}]
      ]

      calls = for name <- [:eq, :eqx, :lt, :ge], args <- pairs, do: {name, args}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "ordering comparisons of integers", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_order).
      -export([lt/2, gt/2, le/2, ge/2, lt_five/1, gt_five/1, le_neg/1, ge_neg/1]).
      -export([lt_max/1, gt_max/1, le_big/1, ge_big/1]).
      lt(X, Y) when X < Y -> yes; lt(_, _) -> no.
      gt(X, Y) when X > Y -> yes; gt(_, _) -> no.
      le(X, Y) when X =< Y -> yes; le(_, _) -> no.
      ge(X, Y) when X >= Y -> yes; ge(_, _) -> no.
      lt_five(X) when X < 5 -> yes; lt_five(_) -> no.
      gt_five(X) when X > 5 -> yes; gt_five(_) -> no.
      le_neg(X) when X =< -5 -> yes; le_neg(_) -> no.
      ge_neg(X) when X >= -5 -> yes; ge_neg(_) -> no.
      lt_max(X) when X < 9007199254740991 -> yes; lt_max(_) -> no.
      gt_max(X) when X > 9007199254740991 -> yes; gt_max(_) -> no.
      le_big(X) when X =< 9007199254740992 -> yes; le_big(_) -> no.
      ge_big(X) when X >= 9007199254740992 -> yes; ge_big(_) -> no.
      """

      assert_keys(compile_erlang(source), [{:test, :is_lt}, {:test, :is_ge}])

      assert_runs_like_beam(
        source,
        ordering_calls(
          [:lt, :gt, :le, :ge],
          [:lt_five, :gt_five, :le_neg, :ge_neg, :lt_max, :gt_max, :le_big, :ge_big]
        ),
        tmp_dir
      )
    end

    # A lone =/= compiles to is_eq_exact with swapped branches, so the ne functions need a second
    # guard.
    test "exact comparisons with an integer literal", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_exact).
      -export([zero/1, one/1, neg/1, max/1, big/1, neg_big/1, ne_one/1, ne_big/1]).
      -export([next_zero/1, next_big/1, prev_max/1]).
      zero(0) -> yes; zero(_) -> no.
      one(X) when 1 =:= X -> yes; one(_) -> no.
      neg(-5) -> yes; neg(_) -> no.
      max(9007199254740991) -> yes; max(_) -> no.
      big(9007199254740992) -> yes; big(_) -> no.
      neg_big(-9007199254740992) -> yes; neg_big(_) -> no.
      ne_one(X) when X =/= 1, X =/= a -> yes; ne_one(_) -> no.
      ne_big(X) when X =/= 9007199254740992, X =/= a -> yes; ne_big(_) -> no.
      next_zero(X) when X + 1 =:= 0 -> yes; next_zero(_) -> no.
      next_big(X) when X + 1 =:= 9007199254740992 -> yes; next_big(_) -> no.
      prev_max(X) when X - 1 =:= 9007199254740991 -> yes; prev_max(_) -> no.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [{:test, :is_eq_exact}, {:test, :is_ne_exact}])
      refute :select_val in instruction_keys(binary)

      names =
        [:zero, :one, :neg, :max, :big, :neg_big, :ne_one, :ne_big] ++
          [:next_zero, :next_big, :prev_max]

      assert_runs_like_beam(source, ordering_calls([], names), tmp_dir)
    end

    # Each constant has a function of its own: several tuple clauses in one function compile to
    # is_tagged_tuple and select_val. A lone =/= compiles to is_eq_exact with swapped branches, so
    # the ne functions need a second guard.
    test "exact comparisons with an atom, [] or a small tuple", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_exact_constants).
      -export([atom/1, zero/1, big/1, nil_atom/1, empty_list/1, empty/1, ip/1]).
      -export([guard_atom/1, guard_zero/1, guard_big/1, guard_nil_atom/1]).
      -export([guard_empty_list/1, guard_empty/1]).
      -export([ne_atom/1, ne_nil/1, ne_zero/1, ne_big/1, ne_nil_atom/1, ne_empty_list/1, ne_empty/1]).
      atom(a) -> yes; atom(_) -> no.
      zero({num, 0}) -> yes; zero(_) -> no.
      big({num, 9007199254740992}) -> yes; big(_) -> no.
      nil_atom({ok, nil}) -> yes; nil_atom(_) -> no.
      empty_list({ok, []}) -> yes; empty_list(_) -> no.
      empty({}) -> yes; empty(_) -> no.
      ip({127, 0, 0, 1}) -> yes; ip(_) -> no.
      guard_atom(X) when a =:= X -> yes; guard_atom(_) -> no.
      guard_zero(X) when X =:= {num, 0} -> yes; guard_zero(_) -> no.
      guard_big(X) when X =:= {num, 9007199254740992} -> yes; guard_big(_) -> no.
      guard_nil_atom(X) when X =:= {ok, nil} -> yes; guard_nil_atom(_) -> no.
      guard_empty_list(X) when X =:= {ok, []} -> yes; guard_empty_list(_) -> no.
      guard_empty(X) when X =:= {} -> yes; guard_empty(_) -> no.
      ne_atom(X) when X =/= a, X =/= 1 -> yes; ne_atom(_) -> no.
      ne_nil(X) when X =/= [], X =/= a -> yes; ne_nil(_) -> no.
      ne_zero(X) when X =/= {num, 0}, X =/= a -> yes; ne_zero(_) -> no.
      ne_big(X) when X =/= {num, 9007199254740992}, X =/= a -> yes; ne_big(_) -> no.
      ne_nil_atom(X) when X =/= {ok, nil}, X =/= a -> yes; ne_nil_atom(_) -> no.
      ne_empty_list(X) when X =/= {ok, []}, X =/= a -> yes; ne_empty_list(_) -> no.
      ne_empty(X) when X =/= {}, X =/= a -> yes; ne_empty(_) -> no.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [{:test, :is_eq_exact}, {:test, :is_ne_exact}])

      for key <- [:select_val, {:test, :is_nil}, {:test, :is_tagged_tuple}, {:test, :test_arity}] do
        refute key in instruction_keys(binary)
      end

      names =
        [:atom, :zero, :big, :nil_atom, :empty_list, :empty, :guard_atom, :guard_zero] ++
          [:guard_big, :guard_nil_atom, :guard_empty_list, :guard_empty, :ne_atom, :ne_nil] ++
          [:ne_zero, :ne_big, :ne_nil_atom, :ne_empty_list, :ne_empty, :ip]

      assert_runs_like_beam(source, exact_constant_calls(names), tmp_dir)
    end

    # A lone /= compiles to is_eq with swapped branches, so ne needs a second guard.
    test "is_ne and is_ne_exact", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_ne).
      -export([ne/2, nex/2]).
      ne(X, Y) when X /= Y, is_atom(X) -> yes; ne(_, Y) when is_atom(Y) -> y; ne(_, _) -> no.
      nex(X, Y) when X =/= Y, is_atom(X) -> yes; nex(_, Y) when is_atom(Y) -> y; nex(_, _) -> no.
      """

      assert_keys(compile_erlang(source), [{:test, :is_ne}, {:test, :is_ne_exact}])

      pairs = [[:a, :a], [:a, :b], [:a, 1], [1, 1.0], [1, :a], [1.0, 1], [[1], [1.0]]]
      calls = for name <- [:ne, :nex], args <- pairs, do: {name, args}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "select_val on atoms and integers", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_select).
      -export([sel/1, sel_int/1, next/1, prev/1]).
      sel(a) -> 1; sel(b) -> 2; sel(c) -> 3.
      sel_int(-5) -> neg; sel_int(0) -> zero; sel_int(1) -> one;
      sel_int(9007199254740991) -> max_safe; sel_int(9007199254740992) -> above_safe;
      sel_int(-9007199254740991) -> min_safe; sel_int(-9007199254740992) -> below_safe;
      sel_int(100000000000000000000) -> big; sel_int(_) -> other.
      next(X) -> sel_int(X + 1).
      prev(X) -> sel_int(X - 1).
      """

      assert_keys(compile_erlang(source), [:select_val])

      sel = for arg <- [:a, :b, :c, :d, 1, "a"], do: {:sel, [arg]}

      matched = [
        -5,
        0,
        1,
        9_007_199_254_740_991,
        9_007_199_254_740_992,
        -9_007_199_254_740_991,
        -9_007_199_254_740_992,
        100_000_000_000_000_000_000
      ]

      unmatched = [2, 9_007_199_254_740_993, -9_007_199_254_740_993]
      floats = [0.0, -0.0, 1.0, -5.0, 9_007_199_254_740_992.0]

      sel_int = for arg <- [:a | matched ++ unmatched ++ floats], do: {:sel_int, [arg]}

      # Integers made at run time, crossing the safe limit in both directions.
      next =
        for arg <- [
              -1,
              9_007_199_254_740_990,
              9_007_199_254_740_991,
              9_007_199_254_740_992,
              -9_007_199_254_740_992,
              -9_007_199_254_740_993
            ],
            do: {:next, [arg]}

      prev =
        for arg <- [
              1,
              -9_007_199_254_740_990,
              -9_007_199_254_740_991,
              -9_007_199_254_740_992,
              9_007_199_254_740_992,
              9_007_199_254_740_993
            ],
            do: {:prev, [arg]}

      assert_runs_like_beam(source, sel ++ sel_int ++ next ++ prev, tmp_dir)
    end

    test "select_val on integers past 128 bits", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_select_big).
      -export([big/1, mixed/1, next/1]).
      big(340282366920938463463374607431768211456) -> a;
      big(340282366920938463463374607431768211457) -> b;
      big(-340282366920938463463374607431768211456) -> neg_a;
      big(-340282366920938463463374607431768211457) -> neg_b;
      big(_) -> other.
      mixed(-1) -> neg_one; mixed(0) -> zero; mixed(9007199254740992) -> above_safe;
      mixed(340282366920938463463374607431768211456) -> big;
      mixed(-340282366920938463463374607431768211456) -> neg_big;
      mixed(_) -> other.
      next(X) -> big(X + 1).
      """

      binary = compile_erlang(source)
      assert_keys(binary, [:select_val])

      {:beam_file, _module, _exports, _attributes, _info, functions} = :beam_disasm.file(binary)

      # Shows that both functions switch on literals, the case this test is for.
      for name <- [:big, :mixed] do
        {:function, ^name, 1, _entry, code} = List.keyfind(functions, name, 1)
        {:select_val, _selector, _fail, {:list, list}} = List.keyfind(code, :select_val, 0)
        assert {:literal, 340_282_366_920_938_463_463_374_607_431_768_211_456} in list
      end

      args = [
        340_282_366_920_938_463_463_374_607_431_768_211_456,
        340_282_366_920_938_463_463_374_607_431_768_211_457,
        -340_282_366_920_938_463_463_374_607_431_768_211_456,
        -340_282_366_920_938_463_463_374_607_431_768_211_457,
        340_282_366_920_938_463_463_374_607_431_768_211_455,
        340_282_366_920_938_463_463_374_607_431_768_211_458,
        -340_282_366_920_938_463_463_374_607_431_768_211_458,
        9_007_199_254_740_992,
        -1,
        0,
        1,
        3.402_823_669_209_385e38,
        -3.402_823_669_209_385e38,
        :a
      ]

      calls = for name <- [:big, :mixed], arg <- args, do: {name, [arg]}

      # Integers made at run time.
      next =
        for arg <- [340_282_366_920_938_463_463_374_607_431_768_211_455, 1], do: {:next, [arg]}

      assert_runs_like_beam(source, calls ++ next, tmp_dir)
    end

    test "select_val on floats", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_select_float).
      -export([f/1, zero/1]).
      f(1.0) -> a; f(2.0) -> b; f(_) -> c.
      zero(+0.0) -> pos; zero(-0.0) -> neg; zero(_) -> other.
      """

      assert_keys(compile_erlang(source), [:select_val])

      f = for arg <- [1.0, 2.0, 3.0, 1, :a], do: {:f, [arg]}
      zero = for arg <- [0.0, -0.0, 0, 1.0], do: {:zero, [arg]}

      assert_runs_like_beam(source, f ++ zero, tmp_dir)
    end

    test "select_tuple_arity", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_tuple_arity).
      -export([tup/1]).
      tup({_}) -> one; tup({_, _}) -> two; tup({_, _, _}) -> three; tup(_) -> other.
      """

      assert_keys(compile_erlang(source), [:select_tuple_arity])

      calls = for arg <- [{1}, {1, 2}, {1, 2, 3}, {}, {1, 2, 3, 4}, :a, [1]], do: {:tup, [arg]}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    # The catch-all clause keeps it from ending in case_end (#2282), and no clause binds a tuple
    # element, which would need get_tuple_element (#2280).
    test "nested case", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_case).
      -export([nested/1]).
      nested(X) -> case X of a -> 1; {_, _} -> 2; Y when is_integer(Y) -> int; _ -> other end.
      """

      assert_keys(compile_erlang(source), [{:test, :is_eq_exact}, {:test, :test_arity}])

      calls = for arg <- [:a, {1, 2}, {1}, 5, 5.0, :b], do: {:nested, [arg]}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    # The compiler emits swap only before calls, so the apply test in calls_test.exs runs real ones.
    test "swap", %{tmp_dir: tmp_dir} do
      first = %{function([{:swap, {:x, 0}, {:x, 1}}], 2) | name: :first}
      moved = [{:swap, {:x, 0}, {:x, 1}}, {:move, {:x, 1}, {:x, 0}}]

      second = %{
        name: :second,
        arity: 2,
        entry: 5,
        fail: 4,
        location: nil,
        body: moved ++ [{:label, 6}, :return]
      }

      assert run_js(
               beam_file(:moves_test_swap, [first, second]),
               [{:first, [:a, :b]}, {:second, [:a, :b]}],
               tmp_dir
             ) == [{:ok, :b}, {:ok, :a}]
    end
  end
end
