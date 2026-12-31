defmodule Hologram.Compiler.Bytecode.UndefinedFunctionsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # A module whose handler returns what it's called with. f/1 is exported and priv/1 is private.
  defp handler_source(module) do
    """
    -module(#{module}).
    -export([
      '$handle_undefined_function'/2, applied/3, applied_missing/0, applied_private/0,
      captured_missing/0, captured_private/0, exported/0, f/1, local_private/0, missing/0,
      missing_without_args/0, private/0
    ]).
    '$handle_undefined_function'(Name, Args) -> {handled, Name, Args}.
    applied(M, F, Args) -> apply(M, F, Args).
    applied_missing() -> apply(#{module}, missing, [1]).
    applied_private() -> apply(#{module}, priv, [1]).
    captured_missing() -> F = fun #{module}:missing/1, F(1).
    captured_private() -> F = fun #{module}:priv/1, F(1).
    exported() ->
      [erlang:function_exported(#{module}, F, 1) || F <- [f, missing, priv]].
    f(X) -> {f, X}.
    local_private() -> priv(1).
    missing() -> #{module}:missing(1).
    missing_without_args() -> #{module}:absent().
    priv(X) -> {priv, X}.
    private() -> #{module}:priv(1).
    """
  end

  test "calls of missing and private functions run the module's handler", %{tmp_dir: tmp_dir} do
    source = handler_source(:undefined_functions_test_own)

    calls = [
      applied_missing: [],
      applied_private: [],
      captured_missing: [],
      captured_private: [],
      exported: [],
      local_private: [],
      missing: [],
      missing_without_args: [],
      private: []
    ]

    assert run_beam(compile_erlang(source), calls) == [
             {:ok, {:handled, :missing, [1]}},
             {:ok, {:handled, :priv, [1]}},
             {:ok, {:handled, :missing, [1]}},
             {:ok, {:handled, :priv, [1]}},
             {:ok, [true, false, false]},
             {:ok, {:priv, 1}},
             {:ok, {:handled, :missing, [1]}},
             {:ok, {:handled, :absent, []}},
             {:ok, {:handled, :priv, [1]}}
           ]

    assert_runs_like_beam(source, calls, tmp_dir)
  end

  test "calls from another module run the handler", %{tmp_dir: tmp_dir} do
    module = :undefined_functions_test_called

    source = """
    -module(undefined_functions_test_caller).
    -export([applied/3, captured/0, exported/0, missing/0, private/0]).
    applied(M, F, Args) -> apply(M, F, Args).
    captured() -> F = fun #{module}:missing/1, [F(1), F(2)].
    exported() -> #{module}:f(1).
    missing() -> #{module}:missing(1).
    private() -> #{module}:priv(1).
    """

    calls = [
      applied: [module, :f, [1]],
      applied: [module, :f, [1, 2]],
      applied: [module, :missing, [1]],
      applied: [module, :priv, [1]],
      captured: [],
      exported: [],
      missing: [],
      private: []
    ]

    other_modules = [compile_erlang(handler_source(module))]

    assert run_beam(compile_erlang(source), calls, other_modules: other_modules) == [
             {:ok, {:f, 1}},
             {:ok, {:handled, :f, [1, 2]}},
             {:ok, {:handled, :missing, [1]}},
             {:ok, {:handled, :priv, [1]}},
             {:ok, [{:handled, :missing, [1]}, {:handled, :missing, [2]}]},
             {:ok, {:f, 1}},
             {:ok, {:handled, :missing, [1]}},
             {:ok, {:handled, :priv, [1]}}
           ]

    assert_runs_like_beam(source, calls, tmp_dir, other_modules: other_modules)
  end

  test "a handler that raises, and a module whose handler isn't exported", %{tmp_dir: tmp_dir} do
    raising_source = """
    -module(undefined_functions_test_raising).
    -export(['$handle_undefined_function'/2, f/0]).
    '$handle_undefined_function'(known, []) -> ok;
    '$handle_undefined_function'(Name, Args) -> error({unknown, Name, Args}).
    f() -> undefined_functions_test_raising:missing(1).
    """

    private_source = """
    -module(undefined_functions_test_private_handler).
    -export([f/0, g/0]).
    '$handle_undefined_function'(Name, Args) -> {handled, Name, Args}.
    f() -> undefined_functions_test_private_handler:missing(1).
    g() -> '$handle_undefined_function'(a, []).
    """

    assert run_beam(compile_erlang(raising_source), f: []) ==
             [{:error, :error, {:unknown, :missing, [1]}}]

    assert run_beam(compile_erlang(private_source), f: [], g: []) ==
             [{:error, :error, :undef}, {:ok, {:handled, :a, []}}]

    assert_runs_like_beam(raising_source, [f: []], tmp_dir)
    assert_runs_like_beam(private_source, [f: [], g: []], tmp_dir)
  end

  # The BEAM has the function, so only the client can lack it.
  test "an exported function left out of the bundle raises undef", %{tmp_dir: tmp_dir} do
    module = :undefined_functions_test_left_out
    binary = compile_erlang(handler_source(module))
    functions = MapSet.new("$handle_undefined_function": 2, applied: 3)
    calls = [applied: [module, :f, [1]], applied: [module, :missing, [1]]]

    for pausable <- [nil, :all] do
      assert run_js(binary, calls, tmp_dir, functions: functions, pausable: pausable) ==
               [{:error, :error, :undef}, {:ok, {:handled, :missing, [1]}}]
    end
  end

  describe "error_handler called by name" do
    @caller_module :undefined_functions_test_error_handler
    @target_module :undefined_functions_test_target

    # The target of the calls: f/1 waits for a message, and so does the handler.
    @target_source """
    -module(undefined_functions_test_target).
    -export(['$handle_undefined_function'/2, f/1, fun_of/1, raise/1]).
    '$handle_undefined_function'(raise, Args) -> error(wait({raised, Args}));
    '$handle_undefined_function'(Name, Args) -> wait({handled, Name, Args}).
    f(X) -> wait({f, X}).
    fun_of(X) -> fun(Y) -> wait({X, Y}) end.
    priv(X) -> {priv, X}.
    raise(X) -> error(wait({raised, X, fun priv/1 =:= X})).

    wait(X) ->
      Parent = self(),
      Ref = make_ref(),
      spawn(fun() -> erlang:yield(), Parent ! {Ref, X} end),
      receive {Ref, Y} -> Y end.
    """

    # The same target without the waiting, for code that can't pause.
    @plain_target_source Regex.replace(~r/^wait\(X\) ->.*\z/ms, @target_source, "wait(X) -> X.\n")

    # Each call is made as a tail call and as a call that something comes after.
    @caller_source """
    -module(undefined_functions_test_error_handler).
    -export([applied/2, fun_called/3, top/2, traced/2]).

    applied(F, Args) -> {apply(error_handler, F, Args), F}.

    fun_called(M, X, Args) -> {error_handler:undefined_lambda(M, undefined_functions_test_target:fun_of(X), Args), X}.

    top(F, Args) ->
      try apply(error_handler, F, Args) of
        R -> {returned, R}
      catch C:E:St -> {C, plain(E), entry(hd(St))}
      end.

    traced(Kind, {F, Args}) ->
      try outer(Kind, F, Args) of
        R -> {returned, R}
      catch C:E:St -> {C, plain(E), [entry(I) || I <- St, element(1, I) =/= 'Elixir.Hologram.Test.BytecodeRunner']}
      end.

    outer(Kind, F, Args) -> R = inner(Kind, F, Args), {R}.

    inner(0, F, Args) -> inner(direct, F, Args);
    inner(N, F, Args) when is_integer(N) -> R = inner(N - 1, F, Args), {R};
    inner(direct, undefined_function, [M, F, A]) -> R = error_handler:undefined_function(M, F, A), {R};
    inner(direct, undefined_lambda, [M, F, A]) -> R = error_handler:undefined_lambda(M, F, A), {R};
    inner(direct, raise_undef_exception, [M, F, A]) -> R = error_handler:raise_undef_exception(M, F, A), {R};
    inner(tail, undefined_function, [M, F, A]) -> error_handler:undefined_function(M, F, A);
    inner(tail, undefined_lambda, [M, F, A]) -> error_handler:undefined_lambda(M, F, A);
    inner(tail, raise_undef_exception, [M, F, A]) -> error_handler:raise_undef_exception(M, F, A).

    entry({M, F, A, _}) -> {M, F, plain(A)};
    entry({F, A, _}) -> {plain(F), A}.

    plain(X) when is_function(X) -> a_fun;
    plain(X) when is_tuple(X) -> list_to_tuple(plain(tuple_to_list(X)));
    plain([H | T]) -> [plain(H) | plain(T)];
    plain(X) -> X.
    """

    # The runner defines the ports without their frames, which a build gives them.
    @port_frames_js """
    for (const [module, keys] of [
      ["code", ["ensure_loaded/1"]],
      ["erlang", ["apply/2", "apply/3", "function_exported/3", "length/1", "raise/3"]],
      ["error_handler", ["_raise_undef/1", "raise_undef_exception/3", "undefined_function/3", "undefined_lambda/3"]],
    ]) {
      for (const key of keys) {
        const [name, arity] = key.split("/");
        const port = globalThis[Interpreter.moduleJsName(module)][key];
        Interpreter.defineErlangFunction(module, name, Number(arity), port);
      }
    }
    """

    # Runs the calls with the options of run_js/4, and returns their results on the BEAM.
    defp assert_error_handler_like_beam(calls, tmp_dir, target_source, opts) do
      binary = compile_erlang(@caller_source)
      other_modules = [compile_erlang(target_source)]
      expected = run_beam(binary, calls, other_modules: other_modules)

      results =
        run_js(
          binary,
          calls,
          tmp_dir,
          [other_modules: other_modules, setup_js: @port_frames_js] ++ opts
        )

      for {call, result, expected_result} <- Enum.zip([calls, results, expected]) do
        assert {call, result} == {call, expected_result}
      end

      expected
    end

    test "functions, funs and handlers, waiting ones too", %{tmp_dir: tmp_dir} do
      calls = [
        applied: [:undefined_function, [@target_module, :f, [1]]],
        applied: [:undefined_function, [@target_module, :missing, [1]]],
        applied: [:undefined_function, [@target_module, :priv, [1]]],
        applied: [:undefined_function, [@target_module, :f, []]],
        fun_called: [@target_module, 1, [2]],
        fun_called: [@caller_module, 1, [2]],
        applied: [
          :undefined_lambda,
          [@target_module, Function.capture(@target_module, :f, 1), [1]]
        ],
        applied: [
          :undefined_lambda,
          [@target_module, Function.capture(@target_module, :missing, 1), [1]]
        ],
        traced: [:tail, {:undefined_function, [@target_module, :missing, [1]]}],
        traced: [:direct, {:undefined_function, [@target_module, :missing, [1]]}]
      ]

      [expected, expected] =
        for stacktraces? <- [false, true] do
          assert_error_handler_like_beam(calls, tmp_dir, @target_source,
            pausable: :all,
            stacktraces: stacktraces?
          )
        end

      assert assert_error_handler_like_beam(calls, tmp_dir, @plain_target_source, []) == expected

      assert Enum.at(expected, 1) ==
               {:ok, {{:handled, :missing, [1]}, :undefined_function}}

      assert Enum.at(expected, 4) == {:ok, {{1, 2}, 1}}
    end

    test "the errors and their stacktraces", %{tmp_dir: tmp_dir} do
      missing = :undefined_functions_test_no_such_module

      error_calls =
        for {function, args_lists} <- [
              undefined_function: [
                [@target_module, :raise, [1]],
                [@target_module, :raise, []],
                [@target_module, 1, [1]],
                [@target_module, :missing, :a],
                [@target_module, :missing, [1 | 2]],
                [@caller_module, :missing, [1]],
                [missing, :f, [1]],
                [missing, :f, :a],
                [missing, 1, [1]],
                [1, :f, [1]]
              ],
              undefined_lambda: [
                [@target_module, &:lists.reverse/1, :a],
                [@target_module, &:lists.reverse/1, [1 | 2]],
                [missing, &:lists.reverse/1, [[1]]],
                [missing, &:lists.reverse/1, :a],
                [missing, :not_a_fun, [1]],
                [1, &:lists.reverse/1, [1]]
              ],
              raise_undef_exception: [
                [@target_module, :f, [1]],
                [@target_module, :f, 3],
                [@target_module, :f, -3],
                [@target_module, :f, :a],
                [@target_module, :f, [1 | 2]],
                [1, :f, [1]],
                [@target_module, 1, [1]]
              ]
            ],
            args <- args_lists,
            do: {function, args}

      # The JIT of some CPUs drops the caller's frame when a tail call of a fun fails, so only the top of
      # these stacktraces is compared.
      failed_fun_calls = [
        top: [:undefined_lambda, [@target_module, :not_a_fun, [1]]],
        top: [:undefined_lambda, [@target_module, &:lists.reverse/1, [1, 2]]]
      ]

      traced_calls =
        for kind <- [:direct, :tail],
            call <- error_calls,
            do: {:traced, [kind, call]}

      # Deep enough for the trace to be cut at its largest depth.
      deep_calls =
        for depth <- 4..9, function <- [:undefined_function, :raise_undef_exception] do
          {:traced, [depth, {function, [missing, :f, [1]]}]}
        end

      calls = failed_fun_calls ++ traced_calls ++ deep_calls

      # In code that can pause, the scheduler's blocks make the calls, and in plain code the ports do.
      for {target_source, opts} <- [
            {@target_source, [pausable: :all, stacktraces: true]},
            {@plain_target_source, [stacktraces: true]}
          ] do
        assert_error_handler_like_beam(calls, tmp_dir, target_source, opts)
      end
    end
  end
end
