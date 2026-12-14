defmodule Hologram.Compiler.Bytecode.Instructions.CallsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions.Calls
  alias Hologram.Compiler.Bytecode.Instructions.Moves

  @families [Moves, Calls]

  defp beam_file(module, functions) do
    %BeamFile{
      module: module,
      exports: MapSet.new(functions, &{&1.name, &1.arity}),
      functions: functions
    }
  end

  defp function(name, arity, entry, body, location \\ nil) do
    %{name: name, arity: arity, entry: entry, fail: entry - 1, location: location, body: body}
  end

  # f/1 with the given body, and g/1, which returns its arg.
  defp compile(body, location \\ nil) do
    :m
    |> beam_file([function(:f, 1, 2, body, location), function(:g, 1, 4, [:return])])
    |> Bytecode.compile(@families)
  end

  defp assert_keys(binary, keys) do
    used = instruction_keys(binary)
    assert Enum.all?(keys, &(&1 in used)), "#{inspect(keys)} not all in #{inspect(used)}"
  end

  describe "encoding" do
    test "return" do
      assert compile([:return]) ==
               normalize_newlines("""
               (() => {
               const f0 = Interpreter.defineErlangFunction("m", "f", 1, (x0) => {
               return x0;
               });
               const f1 = Interpreter.defineErlangFunction("m", "g", 1, (x0) => {
               return x0;
               });
               })();
               """)
    end

    test "call to another local function" do
      assert compile([{:call, 1, {:m, :g, 1}}, :return]) =~
               "(x0) => {\nx0 = f1(x0);\nreturn x0;\n});\n"
    end

    test "call_last and call_only to another local function" do
      for instruction <- [{:call_last, 1, {:m, :g, 1}, 2}, {:call_only, 1, {:m, :g, 1}}] do
        assert compile([instruction]) =~ "(x0) => {\nreturn f1(x0);\n});\n"
      end
    end

    test "a call of arity 0 passes no args and records x0" do
      js =
        :m
        |> beam_file([
          function(:f, 0, 2, [{:call, 0, {:m, :g, 0}}, :return]),
          function(:g, 0, 4, [{:move, {:atom, :a}, {:x, 0}}, :return])
        ])
        |> Bytecode.compile(@families)

      assert js =~ "\"f\", 0, () => {\nlet x0;\nx0 = f1();\nreturn x0;\n});\n"
    end

    test "a call with several args records them" do
      js =
        :m
        |> beam_file([
          function(:f, 0, 2, [{:call, 3, {:m, :g, 3}}, :return]),
          function(:g, 3, 4, [:return])
        ])
        |> Bytecode.compile(@families)

      assert js =~ "\"f\", 0, () => {\nlet x0, x1, x2;\nx0 = f1(x0, x1, x2);\n"
    end

    test "a self tail call jumps to the entry label" do
      for instruction <- [{:call_only, 1, {:m, :f, 1}}, {:call_last, 1, {:m, :f, 1}, 1}] do
        assert compile([instruction], {~c"m.erl", 5}) =~
                 normalize_newlines("""
                 (x0) => {
                 let label = 2;
                 body: for (;;) {
                 switch (label) {
                 case 2:
                 {label = 2; continue body;}
                 }
                 }
                 });
                 """)
      end
    end

    test "a tail call to a same-named function of another arity is a plain call" do
      js =
        :m
        |> beam_file([
          function(:f, 1, 2, [{:call_only, 2, {:m, :f, 2}}]),
          function(:f, 2, 4, [:return])
        ])
        |> Bytecode.compile(@families)

      assert js =~ "(x0) => {\nlet x1;\nreturn f1(x0, x1);\n});\n"
    end

    # erlang:is_builtin/3 holds for erts_debug:copy_shared/2, so it has no JS name.
    test "a local call to a function the BEAM implements in C goes through the module proxy" do
      js =
        :erts_debug
        |> beam_file([
          function(:f, 2, 2, [{:call, 2, {:erts_debug, :copy_shared, 2}}, :return]),
          function(:copy_shared, 2, 4, [:return])
        ])
        |> Bytecode.compile(@families)

      assert js =~ ~s/\nx0 = Erlang_Erts_Debug["copy_shared\/2"](x0, x1);\n/
    end

    test "a call writes the location first when it is set" do
      js = compile([{:call, 1, {:m, :g, 1}}, {:call_only, 1, {:m, :g, 1}}], {~c"dir/m.erl", 7})

      assert js =~
               ~s/(x0) => {\nInterpreter.setFrameLocation("dir\/m.erl", 7);\nx0 = f1(x0);\n/ <>
                 ~s/Interpreter.setFrameLocation("dir\/m.erl", 7);\nreturn f1(x0);\n});\n/
    end

    test "a line instruction sets the location of the calls after it" do
      body = [
        {:line, [{:location, ~c"m.erl", 3}]},
        {:call, 1, {:m, :g, 1}},
        {:line, []},
        {:call, 1, {:m, :g, 1}},
        :return
      ]

      assert compile(body) =~
               ~s/(x0) => {\nInterpreter.setFrameLocation("m.erl", 3);\nx0 = f1(x0);\n/ <>
                 "x0 = f1(x0);\nreturn x0;\n});\n"
    end

    test "call_ext" do
      assert compile([{:call_ext, 1, {:extfunc, :lists, :reverse, 1}}, :return]) =~
               ~s/(x0) => {\nx0 = Erlang_Lists["reverse\/1"](x0);\nreturn x0;\n});\n/
    end

    test "call_ext_last and call_ext_only" do
      for instruction <- [
            {:call_ext_last, 1, {:extfunc, :lists, :reverse, 1}, 2},
            {:call_ext_only, 1, {:extfunc, :lists, :reverse, 1}}
          ] do
        assert compile([instruction]) =~
                 ~s/(x0) => {\nreturn Erlang_Lists["reverse\/1"](x0);\n});\n/
      end
    end

    test "an external call to an Elixir module" do
      assert compile([{:call_ext_only, 1, {:extfunc, :"Elixir.Enum", :reverse, 1}}]) =~
               ~s/\nreturn Elixir_Enum["reverse\/1"](x0);\n/
    end

    test "an external call to a function whose name needs escaping, with several args" do
      assert compile([{:call_ext, 2, {:extfunc, :erlang, :"=:=", 2}}, :return]) =~
               ~s/(x0) => {\nlet x1;\nx0 = Erlang["=:=\/2"](x0, x1);\n/
    end

    test "an external call of arity 0 passes no args and records x0" do
      js =
        :m
        |> beam_file([
          function(:f, 0, 2, [{:call_ext, 0, {:extfunc, :erlang, :self, 0}}, :return])
        ])
        |> Bytecode.compile(@families)

      assert js =~ ~s/"f", 0, () => {\nlet x0;\nx0 = Erlang["self\/0"]();\nreturn x0;\n});\n/
    end

    test "an external call writes the location first when it is set" do
      body = [
        {:call_ext, 1, {:extfunc, :lists, :reverse, 1}},
        {:call_ext_only, 1, {:extfunc, :lists, :reverse, 1}}
      ]

      assert compile(body, {~c"m.erl", 9}) =~
               ~s/(x0) => {\nInterpreter.setFrameLocation("m.erl", 9);\n/ <>
                 ~s/x0 = Erlang_Lists["reverse\/1"](x0);\n/ <>
                 ~s/Interpreter.setFrameLocation("m.erl", 9);\n/ <>
                 ~s/return Erlang_Lists["reverse\/1"](x0);\n});\n/
    end

    test "apply" do
      assert compile([{:apply, 1}, :return], {~c"m.erl", 4}) =~
               ~s/(x0) => {\nlet x1, x2;\nInterpreter.setFrameLocation("m.erl", 4);\n/ <>
                 ~s/x0 = Erlang["apply\/3"](x1, x2, Type.list([x0]));\nreturn x0;\n});\n/
    end

    test "apply_last" do
      assert compile([{:apply_last, 1, 2}]) =~
               ~s/(x0) => {\nlet x1, x2;\n/ <>
                 ~s/return Erlang["apply\/3"](x1, x2, Type.list([x0]));\n});\n/
    end

    test "apply with no args" do
      assert compile([{:apply, 0}, :return]) =~
               ~s/\nx0 = Erlang["apply\/3"](x0, x1, Type.list([]));\n/
    end

    test "frame instructions leave no output and no blank line" do
      body = [
        {:allocate, 1, 1},
        {:allocate_zero, 1, 1},
        {:allocate_heap, 1, 2, 1},
        {:allocate_heap_zero, 1, 2, 1},
        {:test_heap, 2, 1},
        {:test_heap, {:alloc, [words: 2, floats: 1]}, 1},
        {:init_yregs, {:list, [{:y, 0}]}},
        {:deallocate, 1},
        :return
      ]

      assert compile(body) =~ "(x0) => {\nreturn x0;\n});\n"
    end

    test "trim moves the remaining y registers down" do
      assert compile([{:trim, 2, 2}, :return]) =~
               "(x0) => {\nlet y0, y1, y2, y3;\ny0 = y2; y1 = y3;\nreturn x0;\n});\n"
    end

    test "trim with nothing remaining leaves no output" do
      assert compile([{:trim, 1, 0}, :return]) =~ "(x0) => {\nreturn x0;\n});\n"
    end
  end

  describe "running" do
    @moduletag :tmp_dir

    test "non-tail and tail local calls with y registers", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_local).
      -export([a/1, z/0]).
      a(X) -> b(X), c(X).
      b(X) -> X.
      c(X) -> X.
      z() -> w().
      w() -> y.
      """

      assert_keys(compile_erlang(source), [:allocate, :call, :call_last, :call_only])

      assert_runs_like_beam(source, [{:a, [:p]}, {:a, [5]}, {:z, []}], tmp_dir)
    end

    test "trim", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_trim).
      -export([tr/3, t0/2]).
      tr(X, Y, Z) -> s(X), s(Z), s(Y), s(Z), Y.
      t0(X, Y) -> s(X), s(Y), ok.
      s(X) -> X.
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})

      # tr keeps Y in y1 and Z in y0, then drops Z, so the return value is Y only when trim
      # moves y1 down to y0.
      assert {:trim, 1, 1} in bodies.tr
      assert {:trim, 1, 0} in bodies.t0

      assert_runs_like_beam(source, [{:tr, [:x, :y, :z]}, {:t0, [:x, :y]}], tmp_dir)
    end

    test "a self tail loop", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_loop).
      -export([s/1]).
      s(a) -> s(b); s(b) -> s(c); s(c) -> done.
      """

      assert_keys(compile_erlang(source), [:select_val, :call_only])

      assert_runs_like_beam(source, [{:s, [:a]}, {:s, [:b]}, {:s, [:c]}, {:s, [:d]}], tmp_dir)
    end

    test "external calls to hand-written functions", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_ext).
      -export([r/1, m/2, a/1, x/2, own/1, id/1]).
      r(L) -> lists:reverse(L).
      m(X, L) -> R = lists:member(X, L), s(R), R.
      a(X) -> atom_to_list(X).
      x(X, L) -> s(X), lists:reverse(L).
      own(X) -> calls_test_ext:id(X).
      id(X) -> X.
      s(X) -> X.
      """

      assert_keys(compile_erlang(source), [:call_ext, :call_ext_last, :call_ext_only])

      calls = [
        {:r, [[1, 2, 3]]},
        {:m, [2, [1, 2]]},
        {:m, [3, [1, 2]]},
        {:a, [:abc]},
        {:x, [:p, [:a, :b]]},
        {:own, [:q]}
      ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "apply", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_apply).
      -export([ap3/3, ap1/3, ap2/2, id/1, b/1]).
      ap3(M, F, A) -> apply(M, F, A).
      ap1(M, F, X) -> M:F(X).
      ap2(F, X) -> b(calls_test_apply:F(X)).
      id(X) -> X.
      b(X) -> X.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [:apply, :apply_last, :swap, :call_ext_only])

      calls = [
        {:ap3, [:calls_test_apply, :id, [:a]]},
        {:ap3, [:lists, :reverse, [[1, 2]]]},
        {:ap1, [:calls_test_apply, :id, 5]},
        {:ap1, [:erlang, :atom_to_list, :abc]},
        {:ap2, [:id, :c]}
      ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "apply with a module or function that isn't an atom", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_apply_badarg).
      -export([ap1/3, id/1]).
      ap1(M, F, X) -> M:F(X).
      id(X) -> X.
      """

      binary = compile_erlang(source)
      calls = [{:ap1, [1, :id, :a]}, {:ap1, [:calls_test_apply_badarg, "id", :a]}]

      assert run_js(binary, calls, tmp_dir) == run_beam(binary, calls)
    end

    test "apply of a local or missing function", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_apply_undef).
      -export([ap1/3, b/0]).
      ap1(M, F, X) -> M:F(X).
      b() -> l(a).
      l(X) -> X.
      """

      binary = compile_erlang(source)

      calls = [
        {:ap1, [:calls_test_apply_undef, :l, :a]},
        {:ap1, [:calls_test_apply_undef, :m, :a]}
      ]

      assert run_beam(binary, calls) == [{:error, :error, :undef}, {:error, :error, :undef}]

      assert [
               {:error, :error,
                %UndefinedFunctionError{module: :calls_test_apply_undef, function: :l, arity: 1}},
               {:error, :error,
                %UndefinedFunctionError{module: :calls_test_apply_undef, function: :m, arity: 1}}
             ] = run_js(binary, calls, tmp_dir)
    end

    test "a remote call to an unexported function", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_hidden).
      -export([own/1, other/1, b/0]).
      own(X) -> calls_test_hidden:h(X).
      other(X) -> calls_test_other:h(X).
      b() -> h(a).
      h(X) -> X.
      """

      # The runner loads one module, so the other module's local function is defined here.
      setup_js =
        ~s/Interpreter.defineErlangFunction("calls_test_other", "h", 1, (x0) => x0, false);/

      binary = compile_erlang(source)
      calls = [{:own, [:a]}, {:other, [:a]}, {:b, []}]

      assert run_beam(binary, calls) == [
               {:error, :error, :undef},
               {:error, :error, :undef},
               {:ok, :a}
             ]

      assert [
               {:error, :error,
                %UndefinedFunctionError{module: :calls_test_hidden, function: :h, arity: 1}},
               {:error, :error,
                %UndefinedFunctionError{module: :calls_test_other, function: :h, arity: 1}},
               {:ok, :a}
             ] = run_js(binary, calls, tmp_dir, setup_js: setup_js)
    end

    test "a call to a function that isn't ported yet fails the run", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_not_ported).
      -export([h/1]).
      h(X) -> erlang:md5(X).
      """

      setup_js = ~s/Interpreter.defineNotImplementedErlangFunction("erlang", "md5", 1);/

      assert_raise RuntimeError, ~r/is not yet ported/, fn ->
        run_js(compile_erlang(source), [{:h, ["a"]}], tmp_dir, setup_js: setup_js)
      end
    end
  end
end
