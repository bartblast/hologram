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

    test "try" do
      js = compile([{:allocate, 1, 1}, {:try, {:y, 0}, {:f, 3}}])

      assert js =~ ~s/\nlet y0, caught, handler;\n/
      assert js =~ ~s/\ny0 = handler; handler = 3;\n/
    end

    test "try lays out the function in a try with the catch block" do
      assert compile([{:try, {:y, 0}, {:f, 3}}]) ==
               """
               (() => {
               const f0 = Interpreter.defineErlangFunction("m", "f", 1, (x0) => {
               let y0, caught, handler;
               let label = 2;
               body: for (;;) try {
               switch (label) {
               case 2:
               y0 = handler; handler = 3;
               case 3:
               return x0;
               }
               } catch (error) {
               if (handler === undefined || !(error instanceof HologramBoxedError)) throw error;
               caught = Interpreter.catchError(error);
               label = handler;
               continue body;
               }
               });
               })();
               """
    end

    test "try_end" do
      js = compile([{:try_end, {:y, 2}}])

      assert js =~ ~s/\nlet y2;\n/
      assert js =~ ~s/\nhandler = y2;\n/
    end

    test "try_case" do
      js = compile([{:try_case, {:y, 1}}])

      assert js =~ ~s/\nlet x1, x2, y1;\n/

      assert js =~
               ~s/\nhandler = y1; x0 = caught.kind; x1 = caught.value; x2 = caught; / <>
                 ~s/caught = undefined;\n/
    end

    test "build_stacktrace" do
      assert compile([:build_stacktrace], 0) =~
               ~s/\nlet x0;\n/ <> ~s/let label = 2;\n/

      assert compile([:build_stacktrace]) =~ ~s/\nx0 = Interpreter.boxStacktrace(x0);\n/
    end

    test "catch" do
      js = compile([{:allocate, 1, 1}, {:catch, {:y, 0}, {:f, 3}}])

      assert js =~ ~s/\nlet y0, caught, handler;\n/
      assert js =~ ~s/\ny0 = handler; handler = 3;\n/
      assert js =~ ~s/\n} catch (error) {\nif (handler === undefined || /
    end

    test "catch_end" do
      js = compile([{:catch_end, {:y, 1}}], 0)

      assert js =~ ~s/\nlet x0, y1;\n/

      assert js =~
               ~s/\nhandler = y1; if (caught !== undefined) {x0 = Interpreter.catchValue(caught); / <>
                 ~s/caught = undefined;}\n/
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

    test "try_clause", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_try_clause).
      -export([t/1]).
      t(X) -> try id(X) of 1 -> one catch _:_ -> caught end.
      id(X) -> X.
      """

      assert_keys(compile_erlang(source), [:try, :try_end, :try_case, :try_case_end])
      assert_runs_like_beam(source, [{:t, [1]}, {:t, [2]}], tmp_dir)
    end

    test "try catches each class", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_try_classes).
      -export([cr/2, any/2, st/2]).
      cr(C, R) -> try raise(C, R) of V -> {ok, V} catch Class:Reason -> {Class, Reason} end.
      any(C, R) -> try raise(C, R) catch _:_ -> caught end.
      st(C, R) -> try raise(C, R) catch Class:Reason:St -> {Class, Reason, is_list(St)} end.
      raise(throw, R) -> throw(R);
      raise(error, R) -> error(R);
      raise(exit, R) -> exit(R);
      raise(none, R) -> R.
      """

      assert_keys(compile_erlang(source), [:try, :try_end, :try_case, :build_stacktrace])

      calls =
        for name <- [:cr, :any, :st],
            class <- [:throw, :error, :exit, :none],
            do: {name, [class, {:r, 1}]}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "nested tries", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_nested_tries).
      -export([n/1]).
      n(X) ->
          A = try try g(X) catch _:R1 -> {inner, R1} end catch _:_ -> outer end,
          B = try g(X) catch _:R2 -> {second, R2} end,
          {A, B}.
      g(ok) -> ok;
      g(X) -> throw(X).
      """

      assert_runs_like_beam(source, [{:n, [:ok]}, {:n, [:bad]}], tmp_dir)
    end

    test "a raise in a handler goes to the enclosing try", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_handler_raise).
      -export([h/1]).
      h(X) ->
          try
              try g(X) catch _:R -> error({inner, R}) end
          catch
              C:R2 -> {C, R2}
          end.
      g(ok) -> ok;
      g(X) -> exit(X).
      """

      assert_runs_like_beam(source, [{:h, [:ok]}, {:h, [:bad]}], tmp_dir)
    end

    test "a raise in a handler without an enclosing try leaves the function",
         %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_handler_escape).
      -export([h/1]).
      h(X) -> try g(X) catch _:R -> throw({handled, R}) end.
      g(ok) -> ok;
      g(X) -> error(X).
      """

      assert_runs_like_beam(source, [{:h, [:ok]}, {:h, [:bad]}], tmp_dir)
    end

    test "a try in a loop of self tail calls", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_try_loop).
      -export([l/2]).
      l([], Acc) -> Acc;
      l([H | T], Acc) ->
          V = try g(H) catch throw:R -> {thrown, R}; error:R -> {failed, R}; _:_ -> other end,
          l(T, [V | Acc]).
      g(X) when is_integer(X) -> X;
      g(X) when is_atom(X) -> throw(X);
      g(X) -> error(X).
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})
      assert Enum.any?(bodies.l, &match?({:call_last, 2, {_module, :l, 2}, _n}, &1))

      assert_runs_like_beam(source, [{:l, [[1, :a, "b", 2], []]}], tmp_dir)
    end

    test "a JS error isn't caught", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_js_error).
      -export([h/1]).
      h(X) -> try erlang:md5(X) catch _:_ -> caught end.
      """

      setup_js = ~s/Interpreter.defineNotImplementedErlangFunction("erlang", "md5", 1);/

      assert_raise RuntimeError, ~r/is not yet ported/, fn ->
        run_js(compile_erlang(source), [{:h, ["a"]}], tmp_dir, setup_js: setup_js)
      end
    end

    test "catch", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_catch).
      -export([c/2]).
      c(C, R) ->
          case catch raise(C, R) of
              {'EXIT', {Reason, St}} when is_list(St) -> {error, Reason};
              V -> V
          end.
      raise(throw, R) -> throw(R);
      raise(error, R) -> error(R);
      raise(exit, R) -> exit(R);
      raise(none, R) -> R.
      """

      assert_keys(compile_erlang(source), [:catch, :catch_end])

      calls = for class <- [:throw, :error, :exit, :none], do: {:c, [class, {:r, 1}]}
      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "a catch in a try", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_catch_in_try).
      -export([t/1]).
      t(X) -> try {catch g(X), g(X)} catch C:R -> {C, R} end.
      g(ok) -> ok;
      g(X) -> throw(X).
      """

      assert_keys(compile_erlang(source), [:try, :catch, :catch_end])
      assert_runs_like_beam(source, [{:t, [:ok]}, {:t, [:bad]}], tmp_dir)
    end

    test "a try in a catch", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_try_in_catch).
      -export([c/1]).
      c(X) -> catch {try g(X) catch C:R -> {C, R} end, g(X)}.
      g(ok) -> ok;
      g(X) -> throw(X).
      """

      assert_keys(compile_erlang(source), [:try, :catch, :catch_end])
      assert_runs_like_beam(source, [{:c, [:ok]}, {:c, [:bad]}], tmp_dir)
    end
  end
end
