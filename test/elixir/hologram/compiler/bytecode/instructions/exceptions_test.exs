defmodule Hologram.Compiler.Bytecode.Instructions.ExceptionsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions.Calls
  alias Hologram.Compiler.Bytecode.Instructions.Exceptions
  alias Hologram.Compiler.Bytecode.Instructions.Moves

  @families [Moves, Calls, Exceptions]

  defp beam_file(module, functions) do
    %BeamFile{
      module: module,
      exports: MapSet.new(functions, &{&1.name, &1.arity}),
      functions: functions
    }
  end

  # f/arity with entry label 2, fail label 1 and a local label 3 at the end.
  defp function(body, arity, location) do
    %{
      name: :f,
      arity: arity,
      entry: 2,
      fail: 1,
      location: location,
      body: body ++ [{:label, 3}, :return]
    }
  end

  defp compile(body, arity \\ 1, location \\ nil) do
    :m
    |> beam_file([function(body, arity, location)])
    |> Bytecode.compile(@families)
  end

  defp assert_keys(binary, keys) do
    used = instruction_keys(binary)
    assert Enum.all?(keys, &(&1 in used)), "#{inspect(keys)} not all in #{inspect(used)}"
  end

  describe "encoding" do
    test "badmatch" do
      js = compile([{:badmatch, {:x, 0}}])

      assert js =~ ~s/\nconst c0 = Type.atom("badmatch");\n/
      assert js =~ ~s/\nErlang["error\/1"](Type.tuple([c0, x0]));\n/
    end

    test "badmatch writes the location first when it is set" do
      assert compile([{:badmatch, {:x, 0}}], 1, {~c"m.erl", 4}) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 4);\n/ <>
                 ~s/Erlang["error\/1"](Type.tuple([c0, x0]));\n/
    end

    test "badmatch with a literal source interns it" do
      js = compile([{:badmatch, {:literal, {1}}}])

      assert js =~ ~s/\nconst c0 = Type.atom("badmatch"), c1 = /
      assert js =~ ~s/\nErlang["error\/1"](Type.tuple([c0, c1]));\n/
    end

    test "case_end" do
      js = compile([{:case_end, {:tr, {:y, 1}, :any}}])

      assert js =~ ~s/\nconst c0 = Type.atom("case_clause");\n/
      assert js =~ ~s/\nErlang["error\/1"](Type.tuple([c0, y1]));\n/
    end

    test "case_end writes the location first when it is set" do
      assert compile([{:case_end, {:x, 0}}], 1, {~c"m.erl", 4}) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 4);\n/ <>
                 ~s/Erlang["error\/1"](Type.tuple([c0, x0]));\n/
    end

    test "case_end with a literal source interns it" do
      assert compile([{:case_end, {:atom, :a}}]) =~
               ~s/\nErlang["error\/1"](Type.tuple([c0, c1]));\n/
    end

    test "if_end" do
      js = compile([:if_end])

      assert js =~ ~s/\nconst c0 = Type.atom("if_clause");\n/
      assert js =~ ~s/\nErlang["error\/1"](c0);\n/
    end

    test "if_end writes the location first when it is set" do
      assert compile([:if_end], 1, {~c"m.erl", 4}) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 4);\nErlang["error\/1"](c0);\n/
    end

    test "badrecord" do
      js = compile([{:badrecord, {:x, 0}}])

      assert js =~ ~s/\nconst c0 = Type.atom("badrecord");\n/
      assert js =~ ~s/\nErlang["error\/1"](Type.tuple([c0, x0]));\n/
    end

    test "badrecord writes the location first when it is set" do
      assert compile([{:badrecord, {:x, 0}}], 1, {~c"m.erl", 4}) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 4);\n/ <>
                 ~s/Erlang["error\/1"](Type.tuple([c0, x0]));\n/
    end

    test "badrecord with a literal source interns it" do
      assert compile([{:badrecord, {:integer, 7}}]) =~
               ~s/\nErlang["error\/1"](Type.tuple([c0, c1]));\n/
    end

    test "try_case_end" do
      js = compile([{:try_case_end, {:x, 0}}])

      assert js =~ ~s/\nconst c0 = Type.atom("try_clause");\n/
      assert js =~ ~s/\nErlang["error\/1"](Type.tuple([c0, x0]));\n/
    end

    test "try_case_end writes the location first when it is set" do
      assert compile([{:try_case_end, {:x, 0}}], 1, {~c"m.erl", 4}) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 4);\n/ <>
                 ~s/Erlang["error\/1"](Type.tuple([c0, x0]));\n/
    end

    test "try_case_end with a literal source interns it" do
      assert compile([{:try_case_end, {:literal, [1]}}]) =~
               ~s/\nErlang["error\/1"](Type.tuple([c0, c1]));\n/
    end

    test "a raise writes the location of the last line instruction" do
      assert compile(
               [{:line, [{:location, ~c"m.erl", 7}]}, {:badmatch, {:x, 0}}],
               1,
               {~c"m.erl", 4}
             ) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 7);\n/ <>
                 ~s/Erlang["error\/1"](Type.tuple([c0, x0]));\n/
    end
  end

  describe "running" do
    @moduletag :tmp_dir

    test "badmatch", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_badmatch).
      -export([m/1]).
      m(X) -> {ok, Y} = X, Y.
      """

      assert_keys(compile_erlang(source), [:badmatch])
      assert_runs_like_beam(source, [{:m, [{:ok, 1}]}, {:m, [{:error, 1}]}, {:m, [[1]]}], tmp_dir)
    end

    test "case_clause", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_case_clause).
      -export([c/1]).
      c(X) -> case X of 1 -> one; {a, _} -> a end.
      """

      assert_keys(compile_erlang(source), [:case_end])
      assert_runs_like_beam(source, [{:c, [1]}, {:c, [{:a, 2}]}, {:c, [{:b, 2}]}], tmp_dir)
    end

    test "if_clause", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_if_clause).
      -export([i/1]).
      i(X) -> if X > 1 -> big; X < -1 -> small end.
      """

      assert_keys(compile_erlang(source), [:if_end])
      assert_runs_like_beam(source, [{:i, [2]}, {:i, [-2]}, {:i, [0]}], tmp_dir)
    end

    test "badrecord", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_badrecord).
      -export([u/1]).
      -record(r, {a, b}).
      u(R) -> R#r{a = 1}.
      """

      assert_keys(compile_erlang(source), [:badrecord])

      assert_runs_like_beam(
        source,
        [{:u, [{:r, :x, :y}]}, {:u, [{:s, :x, :y}]}, {:u, [{:r, :x}]}, {:u, [:r]}],
        tmp_dir
      )
    end
  end
end
