defmodule Hologram.Compiler.Bytecode.Instructions.MovesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions.Moves
  alias Hologram.Test.BytecodeRunner

  @families [Moves, BytecodeRunner.Return]

  @fun_js "Type.anonymousFunction(2, [], Interpreter.buildContext())"
  @pid_js ~s/Type.pid("nonode@nohost", [0, 11, 222], "server")/
  @port_js ~s/Type.port("nonode@nohost", [0, 11], "server")/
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
               const c0 = Type.atom("a"), c1 = Type.list([]);
               const f0 = Interpreter.defineErlangFunction("m", "f", 1, (x0) => {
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
      assert js =~ ~s/\nreturn Interpreter.raiseFunctionClauseError("m", "f", 2, [x0, x1]);\n/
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
            is_nonempty_list: "Type.isList(x0) && !Type.isEmptyList(x0)",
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
               ~s/\nif (!(Type.isAtom(x0))) return Interpreter.raiseFunctionClauseError("m", "f", 1, [x0]);\n/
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

    test "is_tagged_tuple" do
      assert compile([{:test, :is_tagged_tuple, {:f, 3}, [{:x, 0}, 3, {:atom, :"it's \"ok\""}]}]) =~
               ~s/\nif (!(Type.isRecordTuple(x0, "it's \\"ok\\"", 3))) {label = 3; continue body;}\n/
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

      fun1_js = "Type.anonymousFunction(1, [], Interpreter.buildContext())"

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

    test "no matching clause raises FunctionClauseError", %{tmp_dir: tmp_dir} do
      source = """
      -module(moves_test_clause).
      -export([int/2]).
      int(X, Y) when is_integer(X), is_integer(Y) -> ok.
      """

      assert_runs_like_beam(source, [{:int, [1, 2]}, {:int, [1, :a]}, {:int, [:a, 2]}], tmp_dir)
    end

    # The compiler emits swap only before calls (#2279).
    test "swap", %{tmp_dir: tmp_dir} do
      first = %{function([{:swap, {:x, 0}, {:x, 1}}], 2) | name: :first}
      moved = [{:swap, {:x, 0}, {:x, 1}}, {:move, {:x, 1}, {:x, 0}}]
      second = %{function(moved, 2) | name: :second, entry: 5, fail: 4}

      assert run_js(
               beam_file(:moves_test_swap, [first, second]),
               [{:first, [:a, :b]}, {:second, [:a, :b]}],
               tmp_dir
             ) == [{:ok, :b}, {:ok, :a}]
    end
  end
end
