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

  # Without a location the function is compiled with client stacktraces off, which leaves only the
  # instructions' own JS.
  defp compile(body, arity \\ 1, location \\ nil) do
    :m
    |> beam_file([function(body, arity, location)])
    |> Bytecode.compile(@families, stacktraces?: location != nil)
  end

  # f/1 with the given body, compiled in pausable mode, and g/1, a pausable function it can call.
  # Client stacktraces are off, like in compile/3.
  defp compile_pausable(body) do
    f = %{name: :f, arity: 1, entry: 2, fail: 1, location: nil, body: body}
    g = %{name: :g, arity: 1, entry: 5, fail: 4, location: nil, body: [:return]}

    :m
    |> beam_file([f, g])
    |> Bytecode.compile(@families,
      pausable_mfas: MapSet.new([{:m, :f, 1}, {:m, :g, 1}]),
      stacktraces?: false
    )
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
               normalize_newlines("""
               (() => {
               const m = "m";
               const f0 = Interpreter.defineErlangFunction(m, "f", 1, (x0) => {
               let y0, caught, handler;
               let label = 2;
               const previous = HologramBoxedError.deferring;
               HologramBoxedError.deferring = true;
               try {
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
               } catch (error) {
               throw HologramBoxedError.settle(error, previous);
               } finally {
               HologramBoxedError.deferring = previous;
               }
               });
               })();
               """)
    end

    test "a try in waiting mode doesn't put off error reports" do
      functions = [function([{:try, {:y, 0}, {:f, 3}}], 1, nil)]

      js =
        :m
        |> beam_file(functions)
        |> Bytecode.compile(@families, async_mfas: MapSet.new([{:m, :f, 1}]))

      assert js =~
               "async (x0) => {\nlet y0, caught, handler;\nlet label = 2;\nbody: for (;;) try {\n"

      assert js =~ "\ncontinue body;\n}\n});\n"
      refute js =~ "deferring"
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

    test "bif raise" do
      js = compile([{:bif, :raise, {:f, 0}, [{:x, 2}, {:x, 1}], {:x, 0}}], 0)

      assert js =~ ~s/\nlet x0, x1, x2;\n/
      assert js =~ ~s/\nInterpreter.reraise(x2, x1);\n/
    end

    test "bif raise with y registers writes no location" do
      js = compile([{:bif, :raise, {:f, 0}, [{:y, 0}, {:y, 1}], {:x, 0}}], 1, {~c"m.erl", 4})

      assert js =~ ~s/\nInterpreter.reraise(y0, y1);\n/
      refute js =~ "setFrameLocation"
    end

    test "raw_raise" do
      js = compile([:raw_raise])

      assert js =~ ~s/\nlet x1, x2;\n/
      assert js =~ ~s/\nx0 = Interpreter.rawRaise(x0, x1, x2);\n/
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

  describe "encoding in pausable mode" do
    test "a split call in a try saves the handler and throws the callee's error again" do
      js =
        compile_pausable([
          {:allocate, 2, 1},
          {:move, {:x, 0}, {:y, 0}},
          {:try, {:y, 1}, {:f, 3}},
          {:call, 1, {:m, :g, 1}},
          {:try_end, {:y, 1}},
          {:deallocate, 2},
          :return,
          {:label, 3},
          {:try_case, {:y, 1}},
          {:deallocate, 2},
          :return
        ])

      assert js =~
               normalize_newlines("""
               const f0 = Interpreter.definePausableFunction(m, "f", 1, function p(S, label = 2, thrown) {
               let x0 = X[0], x1, x2, y0, y1, caught, handler;
               body: for (;;) try {
               switch (label) {
               case 2:
               y0 = x0;
               y1 = handler; handler = 3;
               X[0] = x0; S.push(handler, y0, y1, p, 4); return f1.entry;
               case 4:
               y1 = S.pop();
               y0 = S.pop();
               handler = S.pop();
               if (thrown !== undefined) throw thrown;
               handler = y1;
               X[0] = x0; return S.pop();
               case 3:
               handler = y1; x0 = caught.kind; x1 = caught.value; x2 = caught; caught = undefined;
               X[0] = x0; return S.pop();
               }
               } catch (error) {
               if (handler === undefined || !(error instanceof HologramBoxedError)) throw error;
               caught = Interpreter.catchError(error);
               label = handler;
               continue body;
               }
               }, true, true);
               """)
    end

    test "a split call before the catch in the code saves the handler too" do
      js =
        compile_pausable([
          {:allocate, 1, 1},
          {:call, 1, {:m, :g, 1}},
          {:catch, {:y, 0}, {:f, 3}},
          {:call, 1, {:m, :g, 1}},
          {:label, 3},
          {:catch_end, {:y, 0}},
          {:deallocate, 1},
          :return
        ])

      for label <- [4, 5] do
        assert js =~
                 "S.push(handler, y0, p, #{label}); return f1.entry;\ncase #{label}:\n" <>
                   "y0 = S.pop();\nhandler = S.pop();\nif (thrown !== undefined) throw thrown;\n"
      end
    end

    test "a plain call of an apply without y registers skips the code that restores the handler" do
      js =
        compile_pausable([
          {:apply, 0},
          {:allocate, 1, 1},
          {:try, {:y, 0}, {:f, 3}},
          {:label, 3},
          {:try_case, {:y, 0}},
          {:deallocate, 1},
          :return
        ])

      assert js =~
               normalize_newlines("""
               { const next = $.applyEntry(x0, x1, Type.list([])); if (next !== null) { S.push(handler, p, 4); return next; } }
               x0 = Interpreter.applySync(x0, x1, Type.list([]));
               {label = 5; continue body;}
               case 4:
               handler = S.pop();
               if (thrown !== undefined) throw thrown;
               case 5:
               """)
    end

    test "a function with a try and no split call takes no error and isn't marked to get one" do
      js =
        compile_pausable([
          {:allocate, 1, 1},
          {:try, {:y, 0}, {:f, 3}},
          {:label, 3},
          {:try_case, {:y, 0}},
          {:deallocate, 1},
          :return
        ])

      assert js =~ ~s/"f", 1, function p(S, label = 2) {\nlet x0 = X[0], /
      assert js =~ "\ncontinue body;\n}\n});\n"
      refute js =~ "thrown"
      refute js =~ "deferring"
    end
  end

  describe "running pausable functions" do
    @describetag :tmp_dir

    test "an error reaches the try through the functions above it", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_pausable_callee).
      -export([t/3]).
      t(C, N, Y) ->
          Z = id(Y),
          V = try deep(C, N) of R -> {ok, R, Y} catch Class:Reason -> {Class, Reason, Y} end,
          {id(V), Y, Z}.
      deep(C, 0) -> raise(C);
      deep(C, N) -> [N | deep(C, N - 1)].
      raise(throw) -> throw(r);
      raise(error) -> error(r);
      raise(exit) -> exit(r);
      raise(none) -> [].
      id(X) -> X.
      """

      calls = for class <- [:throw, :error, :exit, :none], do: {:t, [class, 3, :y]}
      assert_runs_like_beam(source, calls, tmp_dir)

      # Plain functions run out of the JS stack here, so only the pausable ones run.
      assert run_js(compile_erlang(source), [{:t, [:throw, 100_000, :y]}], tmp_dir,
               pausable: :all
             ) == [{:ok, {{:throw, :r, :y}, :y, :y}}]
    end

    test "nested tries in several functions", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_pausable_nested).
      -export([a/1]).
      a(X) ->
          V = try [a, b(X)] catch C:R -> {a, C, R} end,
          W = try [a, id(X), b(X)] catch _:R2 -> {a2, id(R2)} end,
          {V, W}.
      b(X) ->
          V = try [b, c(X)] catch throw:R -> {b, id(R)} end,
          [V, raise_if(X, exit)].
      c(X) ->
          V = try [c, raise_if(X, error), raise_if(X, throw)] catch error:R -> {c, id(R)} end,
          [V, raise_if(X, throw_late)].
      raise_if(throw, throw) -> throw(t);
      raise_if(throw_late, throw_late) -> throw(l);
      raise_if(error, error) -> error(e);
      raise_if(exit, exit) -> exit(x);
      raise_if(_, _) -> none.
      id(X) -> X.
      """

      calls = for arg <- [:none, :throw, :throw_late, :error, :exit], do: {:a, [arg]}
      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "a raise in a handler, before and after a call", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_pausable_handler).
      -export([inner/2, outer/2]).
      outer(When, X) -> try [inner(When, X)] catch C:R -> {outer, C, R, X} end.
      inner(When, X) ->
          try
              try [g(X)] catch _:R -> [handle(When, R), throw({late, id(R)})] end
          catch
              throw:{late, R2} when When =/= escape -> {inner, R2, X}
          end.
      handle(early, R) -> error({early, R});
      handle(_, R) -> R.
      g(ok) -> ok;
      g(X) -> exit(X).
      id(X) -> X.
      """

      calls =
        for name <- [:inner, :outer],
            time <- [:early, :late, :escape],
            arg <- [:ok, :bad],
            do: {name, [time, arg]}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "a callee that handles its own error leaves the caller's try alone", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_pausable_own).
      -export([t/1]).
      t(X) ->
          try
              A = own(X),
              B = own(ok),
              [A, B, g(X)]
          catch
              C:R -> {outer, C, R, own(X)}
          end.
      own(X) -> try [g(X)] catch _:R -> {own, R} end.
      g(ok) -> ok;
      g(X) -> throw(X).
      """

      assert_runs_like_beam(source, [{:t, [:ok]}, {:t, [:bad]}], tmp_dir)
    end

    test "catch, with calls in and after it", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_pausable_catch).
      -export([c/2]).
      c(C, Y) ->
          V = case catch [id(Y), raise(C)] of
              {'EXIT', {Reason, St}} when is_list(St) -> {error, Reason};
              Other -> Other
          end,
          {id(V), catch raise(C, id(Y)), Y}.
      raise(C) -> raise(C, r).
      raise(throw, R) -> throw(R);
      raise(error, R) -> error({R, 1});
      raise(exit, R) -> exit(R);
      raise(none, R) -> R.
      id(X) -> X.
      """

      assert_keys(compile_erlang(source), [:catch, :catch_end])

      calls = for class <- [:throw, :exit, :none], do: {:c, [class, :y]}
      assert_runs_like_beam(source, calls, tmp_dir)

      # The second catch gives the stacktrace, which differs, so only the first one is compared.
      assert [{:ok, {{:error, {:r, 1}}, {:EXIT, {{:y, 1}, stacktrace}}, :y}}] =
               run_js(compile_erlang(source), [{:c, [:error, :y]}], tmp_dir, pausable: :all)

      assert is_list(stacktrace)
    end

    test "a try in a long loop of self tail calls", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_pausable_loop).
      -export([l/2]).
      l(0, Acc) -> Acc;
      l(N, Acc) ->
          V = try g(N rem 3) catch throw:R -> R; error:_ -> 10 end,
          l(N - 1, Acc + V).
      g(0) -> 0;
      g(1) -> throw(1);
      g(2) -> error(e).
      """

      assert_runs_like_beam(source, [{:l, [100_000, 0]}], tmp_dir)
    end

    test "a JS error isn't caught", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_pausable_js_error).
      -export([h/1]).
      h(X) -> try [g(X)] catch _:_ -> caught end.
      g(X) -> [erlang:process_info(X, status)].
      """

      setup_js = ~s/Interpreter.defineNotImplementedErlangFunction("erlang", "process_info", 2);/

      assert [{:crash, message}] =
               run_js(compile_erlang(source), [{:h, ["a"]}], tmp_dir,
                 setup_js: setup_js,
                 pausable: :all
               )

      assert message =~ "is not yet ported"
    end

    # A plain target runs in the block of the try, with nothing pushed for it when it raises.
    test "bad fun calls and applies and raising plain targets, followed by another call", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(exceptions_test_pausable_dynamic).
      -export([call/2, plain/1, applied/4, throws/1]).
      call(F, Y) ->
          V = try [F(Y)] catch C:R -> {C, R, Y} end,
          {id(V), id(Y)}.
      plain(Y) -> {call(fun throws/1, Y), call(fun(X) -> error({X, Y}) end, Y)}.
      applied(M, F, A, Y) ->
          V = try [apply(M, F, A)] catch C:R -> {C, R, Y} end,
          {id(V), id(Y)}.
      throws(X) -> throw({thrown, X}).
      id(X) -> X.
      """

      module = :exceptions_test_pausable_dynamic

      calls = [
        {:call, [:not_a_fun, 1]},
        {:call, [&:erlang.+/2, 1]},
        {:call, [&:erlang.atom_to_list/1, 1]},
        {:plain, [1]},
        {:applied, [module, :nofun, [1], :y]},
        {:applied, [module, :throws, [1], :y]},
        {:applied, [module, :throws, :not_a_list, :y]},
        {:applied, [:erlang, :atom_to_list, [1], :y]},
        {:applied, [1, :throws, [1], :y]}
      ]

      # Once with the funs and throws/1 pausable, once with them plain.
      assert_runs_like_beam(source, calls, tmp_dir)

      assert_runs_like_beam(source, calls, tmp_dir,
        pausable: [
          {module, :call, 2},
          {module, :plain, 1},
          {module, :applied, 4},
          {module, :id, 1}
        ]
      )
    end

    test "a rethrow keeps the stacktrace of the caught error", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_pausable_rethrow).
      -export([t/1]).
      t(Kind) ->
          try
              R = again(Kind),
              {R}
          catch
              C:Reason:St ->
                  {C, Reason, [{F, L} || {exceptions_test_pausable_rethrow, F, _, [_, {line, L}]} <- St]}
          end.
      again('after') ->
          try
              R = g(a),
              {R}
          after
              g(ok)
          end;
      again(clause) ->
          try
              R = g(a),
              {R}
          catch
              exit:_ -> ok
          end;
      again(raise) ->
          try
              R = g(a),
              {R}
          catch
              C:R2:St -> g(ok), erlang:raise(C, R2, St)
          end.
      g(ok) ->
          ok;
      g(X) ->
          error(X).
      """

      assert_runs_like_beam(
        source,
        for(kind <- [:after, :clause, :raise], do: {:t, [kind]}),
        tmp_dir,
        stacktraces: true
      )
    end

    test "the call stack is right after an error is caught", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_pausable_frames).
      -export([f/1]).
      f(X) ->
          R = t(X),
          [R, frames()].
      t(X) ->
          V =
              try
                  [deep(X)]
              catch
                  _:_ ->
                      frames()
              end,
          [V, frames()].
      deep(0) ->
          throw(a);
      deep(N) ->
          [deep(N - 1)].
      frames() ->
          [bytecode_runner_js:frames()].
      """

      module = :exceptions_test_pausable_frames

      for pausable <- [nil, :all] do
        assert run_js(compile_erlang(source), [{:f, [3]}], tmp_dir,
                 stacktraces: true,
                 setup_js: frames_js(module),
                 pausable: pausable
               ) == [
                 {:ok,
                  [
                    [[[frames: 20, t: 12, f: 4]], [[frames: 20, t: 14, f: 4]]],
                    [[frames: 20, f: 5]]
                  ]}
               ]
      end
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
      -export([u/1, g/1]).
      -record(r, {a, b}).
      u(R) -> R#r{a = 1}.
      g(R) -> R#r.a.
      """

      assert_keys(compile_erlang(source), [:badrecord])

      calls =
        for fun <- [:u, :g],
            arg <- [{:r, :x, :y}, {:s, :x, :y}, {:r, :x}, :r],
            do: {fun, [arg]}

      assert_runs_like_beam(source, calls, tmp_dir)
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
      h(X) -> try erlang:process_info(X, status) catch _:_ -> caught end.
      """

      setup_js = ~s/Interpreter.defineNotImplementedErlangFunction("erlang", "process_info", 2);/

      assert [{:crash, message}] =
               run_js(compile_erlang(source), [{:h, ["a"]}], tmp_dir, setup_js: setup_js)

      assert message =~ "is not yet ported"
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

    test "a try whose catch clauses don't match rethrows", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_rethrow).
      -export([t/1]).
      t(X) -> try g(X) catch throw:T -> {thrown, T} end.
      g(ok) -> ok;
      g({throw, R}) -> throw(R);
      g({exit, R}) -> exit(R);
      g(R) -> error(R).
      """

      assert_keys(compile_erlang(source), [{:bif, :raise}])

      assert_runs_like_beam(
        source,
        [{:t, [:ok]}, {:t, [{:throw, :a}]}, {:t, [{:exit, :b}]}, {:t, [:c]}],
        tmp_dir
      )
    end

    test "try after rethrows after the after body", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_after).
      -export([a/1]).
      a(X) -> try try g(X) after h(X) end catch C:R -> {C, R} end.
      g(ok) -> ok;
      g(X) -> throw(X).
      h(after_fails) -> error(from_after);
      h(_) -> ok.
      """

      assert_keys(compile_erlang(source), [{:bif, :raise}])

      assert_runs_like_beam(
        source,
        [{:a, [:ok]}, {:a, [:bad]}, {:a, [:after_fails]}],
        tmp_dir
      )
    end

    test "a rethrow after an after body keeps the line of the caught trace", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_rethrow_trace).
      -export([t/1]).
      t(X) ->
          try
              try
                  g(X)
              after
                  h()
              end
          catch
              _:_:St -> [L || {exceptions_test_rethrow_trace, t, 1, Loc} <- St, {line, L} <- Loc]
          end.
      g(X) -> throw(X).
      h() -> ok.
      """

      assert_keys(compile_erlang(source), [{:bif, :raise}])

      assert_runs_like_beam(source, [{:t, [:a]}], tmp_dir, stacktraces: true)
    end

    test "erlang:raise/3 with the caught stacktrace", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_raw_raise).
      -export([same/1, reason/1, class/1, invalid/2, trace/1]).
      same(X) -> try g(X) catch C:R:St -> erlang:raise(C, R, St) end.
      reason(X) -> try g(X) catch C:_:St -> erlang:raise(C, other, St) end.
      class(X) -> try g(X) catch _:R:St -> erlang:raise(error, R, St) end.
      invalid(C, X) -> try g(X) catch _:R:St -> erlang:raise(C, R, St) end.
      trace(X) -> try reason(X) catch _:_:St -> St end.
      g(ok) -> ok;
      g({throw, R}) -> throw(R);
      g({exit, R}) -> exit(R);
      g({raised, R}) -> erlang:raise(error, R, [{m, f, 1, [{line, 42}]}]);
      g(R) -> error(R).
      """

      assert_keys(compile_erlang(source), [:raw_raise])

      args = [:ok, {:throw, :a}, {:exit, :b}, {:raised, :d}, :c]

      calls =
        for(name <- [:same, :reason, :class], arg <- args, do: {name, [arg]}) ++
          [
            {:invalid, [:other, {:throw, :a}]},
            {:invalid, [1, :c]},
            {:invalid, [:exit, :c]},
            {:trace, [{:raised, :d}]}
          ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "a rethrow out of a nested try is caught by the outer one", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_nested_rethrow).
      -export([n/1]).
      n(X) ->
          try
              try g(X) catch throw:T -> {inner, T} end
          catch
              C:R -> {outer, C, R}
          end.
      g(ok) -> ok;
      g({throw, R}) -> throw(R);
      g(R) -> exit(R).
      """

      assert_keys(compile_erlang(source), [{:bif, :raise}])
      assert_runs_like_beam(source, [{:n, [:ok]}, {:n, [{:throw, :a}]}, {:n, [:b]}], tmp_dir)
    end

    test "a rethrow from a try in a handler", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_handler_rethrow).
      -export([h/1]).
      h(X) ->
          try
              try g(X) catch throw:T -> try g(T) catch throw:T2 -> {inner, T2} end end
          catch
              C:R -> {outer, C, R}
          end.
      g(ok) -> ok;
      g({throw, R}) -> throw(R);
      g(R) -> exit(R).
      """

      assert_keys(compile_erlang(source), [{:bif, :raise}])

      calls =
        for arg <- [:ok, {:throw, :ok}, {:throw, {:throw, :a}}, {:throw, :b}, :c], do: {:h, [arg]}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    # Both frames come whole: module, function, arity or args, file and line. A module compiled
    # from forms has no source file, which the BEAM names exceptions_test_frames.erl.
    test "stacktrace frames name the function, file and line", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_frames).
      -export([t/2]).
      t(F, X) ->
          try
              R =
                  case F of
                      match -> match(X);
                      clause -> clause(X);
                      error -> err(X)
                  end,
              {ok, R}
          catch
              error:Reason:St ->
                  [F1, F2 | _] = St,
                  {Reason, F1, F2}
          end.
      match(X) ->
          {ok, Y} = X,
          Y.
      clause(X)
          when is_integer(X) -> X;
      clause(X)
          when is_atom(X) -> X.
      err(X) ->
          erlang:error({foo, X}).
      """

      calls = for {kind, arg} <- [match: :a, clause: "b", error: :c], do: {:t, [kind, arg]}

      assert_runs_like_beam(source, calls, tmp_dir, stacktraces: true)
    end

    # The functions of the next two tests can return, or the compiler would make their calls tail
    # calls, which have no frames.
    test "a recursion gives one stacktrace entry", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_recursion_trace).
      -export([bound/2, caught/2]).
      bound(N, X) ->
          try r(N, X) catch _:_:St -> places(St) end.
      caught(N, X) ->
          {'EXIT', {oops, St}} = (catch r(N, X)),
          places(St).
      r(0, ok) ->
          [];
      r(0, X) ->
          error(X);
      r(N, X) ->
          [N | r(N - 1, X)].
      places(St) ->
          [{F, L} || {exceptions_test_recursion_trace, F, _, Loc} <- St, {line, L} <- Loc].
      """

      calls = [{:bound, [0, :oops]}, {:bound, [5, :oops]}, {:caught, [5, :oops]}]

      assert_runs_like_beam(source, calls, tmp_dir, stacktraces: true)

      assert run_js(compile_erlang(source), calls, tmp_dir, stacktraces: true) == [
               {:ok, [r: 11, bound: 4]},
               {:ok, [r: 11, r: 13, bound: 4]},
               {:ok, [r: 11, r: 13, caught: 6]}
             ]
    end

    # Runs only on the client, as ExUnit raises the limit.
    test "a stacktrace has at most 8 entries", %{tmp_dir: tmp_dir} do
      chain = Enum.map_join(1..10, "\n", &"f#{&1}(X) -> [a | f#{&1 + 1}(X)].")

      source = """
      -module(exceptions_test_trace_depth).
      -export([bound/1, caught/1]).
      bound(X) -> try f1(X) catch _:_:St -> names(St) end.
      caught(X) -> {'EXIT', {oops, St}} = (catch f1(X)), names(St).
      #{chain}
      f11(ok) -> [];
      f11(X) -> error(X).
      names(St) -> [F || {_, F, _, _} <- St].
      """

      names = [:f11, :f10, :f9, :f8, :f7, :f6, :f5, :f4]
      calls = [{:bound, [:oops]}, {:caught, [:oops]}]

      assert run_js(compile_erlang(source), calls, tmp_dir, stacktraces: true) ==
               [{:ok, names}, {:ok, names}]
    end

    test "compiled code catches function_clause by its atom", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_clause_catch).
      -export([t/1]).
      t(X) -> try f(X) catch error:function_clause -> clause end.
      f(X) when is_integer(X) -> X.
      """

      assert_runs_like_beam(source, [{:t, [1]}, {:t, [:a]}], tmp_dir)
    end

    test "compiled code catches function_clause from a ported function by its atom", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(exceptions_test_ported_clause_catch).
      -export([t/1, s/1]).
      t(X) ->
          try lists:sort(X)
          catch
              error:function_clause:St ->
                  [{M, F, A, _} | _] = St,
                  {clause, M, F, A}
          end.
      s(X) -> lists:sort(X).
      """

      assert_runs_like_beam(source, [{:t, [[2, 1]]}, {:t, [:a]}, {:s, [:a]}], tmp_dir)
    end

    # The log has what built a part of an error report, and for each error that passes observe/1,
    # whether it has its own message by then. The calls run one after another in one JS process.
    test "an error builds its report only when no catcher is left", %{tmp_dir: tmp_dir} do
      source = """
      -module(exceptions_test_reports).
      -export([caught/1, old_catch/1, reraised/1, observed/1, observed_in_catcher/1, log/0]).
      caught(X) -> try g(X) catch C:R -> {C, R} end.
      old_catch(X) -> catch g(X).
      reraised(X) -> try (try g(X) after ok(X) end) catch C:R -> {C, R} end.
      escaping(X) -> try g(X) catch exit:R -> R end.
      observed(X) -> bytecode_runner_js:observe(fun() -> escaping(X) end).
      observed_in_catcher(X) -> try observed(X) catch C:R -> {C, R} end.
      log() -> bytecode_runner_js:log().
      ok(X) -> X.
      g({throw, R}) -> throw(R);
      g({error, R}) -> error(R);
      g(X) -> X.
      """

      setup_js = """
      let log = [];

      for (const name of ["normalizeError", "blameError", "formatBoxedError"]) {
        const original = Interpreter[name];

        Interpreter[name] = (...args) => {
          log.push(Type.atom(name));
          return original(...args);
        };
      }

      Interpreter.defineErlangFunction("bytecode_runner_js", "observe", 1, (fun) => {
        try {
          return Interpreter.callAnonymousFunction(fun, []);
        } catch (error) {
          log.push(Type.boolean(Object.hasOwn(error, "message")));
          throw error;
        }
      });

      Interpreter.defineErlangFunction("bytecode_runner_js", "log", 0, () => {
        const result = Type.tuple([Type.boolean(HologramBoxedError.deferring), Type.list(log)]);
        log = [];

        return result;
      });
      """

      calls = [
        caught: [{:error, :a}],
        caught: [{:throw, :a}],
        old_catch: [{:throw, :a}],
        reraised: [{:error, :a}],
        observed_in_catcher: [{:error, :a}],
        observed_in_catcher: [{:throw, :a}],
        log: [],
        observed: [{:error, :a}],
        log: [],
        observed: [{:throw, :a}],
        log: [],
        observed: [:a],
        log: []
      ]

      assert run_js(compile_erlang(source), calls, tmp_dir, setup_js: setup_js) == [
               {:ok, {:error, :a}},
               {:ok, {:throw, :a}},
               {:ok, :a},
               {:ok, {:error, :a}},
               {:ok, {:error, :a}},
               {:ok, {:throw, :a}},
               {:ok, {false, [false, false]}},
               {:error, :error, :a},
               {:ok, {false, [:normalizeError, :blameError, :formatBoxedError, true]}},
               {:error, :throw, :a},
               {:ok, {false, [:formatBoxedError, true]}},
               {:ok, :a},
               {:ok, {false, []}}
             ]
    end
  end
end
