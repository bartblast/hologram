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
  end
end
