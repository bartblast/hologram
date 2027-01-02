defmodule Hologram.Compiler.Bytecode.UndefinedFunctionsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Commons.PLT
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.PausableFunctions
  alias Hologram.Reflection

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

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

    for pausable <- [:listed, :all] do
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

  describe "error handler that the process sets" do
    @handled_module :undefined_functions_test_handled
    @loaded_module :undefined_functions_test_loaded
    @missing_module :undefined_functions_test_missing

    @loaded_source """
    -module(undefined_functions_test_loaded).
    -export([f/1]).
    f(X) -> priv(X).
    priv(X) -> {priv, X}.
    """

    # Its own handler can't wait.
    @handled_source """
    -module(undefined_functions_test_handled).
    -export(['$handle_undefined_function'/2, f/1]).
    '$handle_undefined_function'(F, Args) -> {handled, F, Args}.
    f(X) -> {priv(X)}.
    priv(X) -> {priv, X}.
    """

    # Each function sets the handler it's given, makes one call and sets back the handler that the
    # process had. fun_top/3 gives only the top of the stacktrace, since the JIT of some CPUs drops the
    # frame below the caller's when a tail call of a fun fails.
    @flag_source """
    -module(undefined_functions_test_flag).
    -export([fun_call/3, fun_top/3, function_call/3, inherited/1, restored/1, set_back/1]).

    fun_call(Handler, Kind, {Bin, Args}) ->
      with_handler(Handler, fun() -> call_fun(Kind, binary_to_term(Bin), Args) end, fun(St) -> St end).

    fun_top(Handler, Kind, {Bin, Args}) ->
      with_handler(Handler, fun() -> call_fun(Kind, binary_to_term(Bin), Args) end, fun(St) -> [hd(St)] end).

    function_call(Handler, Kind, {M, F, Args}) ->
      with_handler(Handler, fun() -> call(Kind, M, F, Args) end, fun(St) -> St end).

    inherited(Handler) ->
      Old = process_flag(error_handler, Handler),
      Parent = self(),
      Ref = make_ref(),
      spawn(fun() -> Parent ! {Ref, catch_undef(fun() -> undefined_functions_test_missing:f(1) end)} end),
      Result = receive {Ref, X} -> X end,
      {Result, process_flag(error_handler, Old)}.

    restored(Handler) ->
      Old = process_flag(error_handler, Handler),
      Handled = undefined_functions_test_missing:f(1),
      Handler = process_flag(error_handler, Old),
      {Handled, catch_undef(fun() -> undefined_functions_test_missing:f(1) end)}.

    set_back(Handler) ->
      Old = process_flag(error_handler, Handler),
      Handled = undefined_functions_test_missing:f(1),
      Handler = process_flag(error_handler, error_handler),
      Undefined = catch_undef(fun() -> undefined_functions_test_missing:f(1) end),
      {Handled, Undefined, process_flag(error_handler, Old)}.

    catch_undef(Fun) ->
      try Fun() catch error:undef -> undef end.

    with_handler(Handler, Fun, Cut) ->
      Old = process_flag(error_handler, Handler),
      Result =
        try outer(Fun) of
          R -> {returned, plain(R)}
        catch C:E:St -> {C, plain(E), [entry(I) || I <- Cut(St), element(1, I) =/= 'Elixir.Hologram.Test.BytecodeRunner']}
        end,
      process_flag(error_handler, Old),
      Result.

    outer(Fun) -> R = Fun(), {R}.

    call(direct_handled, _, _, [X]) -> R = undefined_functions_test_handled:f(X), {R};
    call(direct_handled_private, _, _, [X]) -> R = undefined_functions_test_handled:priv(X), {R};
    call(direct_private, _, _, [X]) -> R = undefined_functions_test_loaded:priv(X), {R};
    call(tail_handled_private, _, _, [X]) -> undefined_functions_test_handled:priv(X);
    call(tail_private, _, _, [X]) -> undefined_functions_test_loaded:priv(X);
    call(direct_loaded, _, _, [X]) -> R = undefined_functions_test_loaded:missing(X), {R};
    call(direct_missing, _, _, [X]) -> R = undefined_functions_test_missing:f(X), {R};
    call(tail_loaded, _, _, [X]) -> undefined_functions_test_loaded:missing(X);
    call(tail_missing, _, _, [X]) -> undefined_functions_test_missing:f(X);
    call(applied, M, F, Args) -> R = apply(M, F, Args), {R};
    call(tail_applied, M, F, Args) -> apply(M, F, Args);
    call(captured, M, F, Args) -> Fun = fun M:F/1, R = apply(Fun, Args), {R};
    call(captured_literal, _, _, [X]) -> Fun = fun undefined_functions_test_loaded:missing/1, R = Fun(X), {R}.

    call_fun(called, Fun, [X]) -> R = Fun(X), {R};
    call_fun(called, Fun, [X, Y]) -> R = Fun(X, Y), {R};
    call_fun(applied, Fun, Args) -> R = apply(Fun, Args), {R};
    call_fun(mapped, Fun, Args) -> R = lists:map(Fun, Args), {R};
    call_fun(tail_called, Fun, [X]) -> Fun(X);
    call_fun(tail_applied, Fun, Args) -> apply(Fun, Args).

    entry({M, F, A, _}) -> {M, F, plain(A)};
    entry({F, A, _}) -> {plain(F), A}.

    plain(X) when is_function(X) -> a_fun;
    plain(X) when is_tuple(X) -> list_to_tuple(plain(tuple_to_list(X)));
    plain([H | T]) -> [plain(H) | plain(T)];
    plain(X) -> X.
    """

    @answering_handler """
    -module(undefined_functions_test_answering).
    -export([undefined_function/3, undefined_lambda/3]).
    undefined_function(M, F, Args) -> {function, M, F, Args}.
    undefined_lambda(M, Fun, Args) -> {lambda, M, Fun, Args}.
    """

    @delegating_handler """
    -module(undefined_functions_test_delegating).
    -export([undefined_function/3, undefined_lambda/3]).
    undefined_function(M, F, Args) -> error_handler:undefined_function(M, F, Args).
    undefined_lambda(M, Fun, Args) -> error_handler:undefined_lambda(M, Fun, Args).
    """

    # Has neither function.
    @lacking_handler """
    -module(undefined_functions_test_lacking).
    -export([other/0]).
    other() -> ok.
    """

    @waiting_handler """
    -module(undefined_functions_test_waiting).
    -export([undefined_function/3, undefined_lambda/3]).
    undefined_function(M, F, Args) -> wait({function, M, F, Args}).
    undefined_lambda(M, Fun, Args) -> wait({lambda, M, Fun, Args}).
    wait(X) ->
      Parent = self(),
      Ref = make_ref(),
      spawn(fun() -> erlang:yield(), Parent ! {Ref, X} end),
      receive {Ref, Y} -> Y end.
    """

    @answering :undefined_functions_test_answering
    @delegating :undefined_functions_test_delegating
    @lacking :undefined_functions_test_lacking
    @waiting :undefined_functions_test_waiting
    @not_loaded :undefined_functions_test_not_loaded

    # Runs the calls with the pausable functions of a build and with all of them, or only with the given
    # pausable functions, and returns their results on the BEAM.
    defp assert_flag_like_beam(calls, tmp_dir, pausables \\ [:listed, :all]) do
      binary = compile_erlang(@flag_source)

      sources = [
        @handled_source,
        @loaded_source,
        @answering_handler,
        @delegating_handler,
        @lacking_handler,
        @waiting_handler
      ]

      other_modules = Enum.map(sources, &compile_erlang/1)

      expected =
        binary
        |> run_beam(calls, other_modules: other_modules)
        |> Enum.map(&drop_repeated_frame/1)

      # For the funs that lists:map/2 calls. The BEAM has the module already.
      {:lists, lists, _lists_file} = :code.get_object_code(:lists)

      for pausable <- pausables do
        results =
          run_js(binary, calls, tmp_dir,
            other_modules: [lists | other_modules],
            pausable: pausable,
            setup_js: @port_frames_js,
            stacktraces: true
          )

        for {call, result, expected_result} <- Enum.zip([calls, results, expected]) do
          assert {pausable, call, result} == {pausable, call, expected_result}
        end
      end

      Enum.map(expected, fn {:ok, result} -> result end)
    end

    # The x86 JIT lists the caller's frame twice when a call of a fun fails before the fun runs.
    # Hologram follows the BEAM's interpreter, which lists it once.
    defp drop_repeated_frame({:ok, {class, reason, [frame, frame | callers]}} = result) do
      if x86_jit?(), do: {:ok, {class, reason, [frame | callers]}}, else: result
    end

    defp drop_repeated_frame(result), do: result

    # Writes the BEAM files of the modules to the dir and puts it on the code path.
    defp add_to_code_path(binaries, dir) do
      for {module, binary} <- binaries do
        dir
        |> Path.join("#{module}.beam")
        |> File.write!(binary)
      end

      path = String.to_charlist(dir)
      true = :code.add_patha(path)
      on_exit(fn -> :code.del_path(path) end)
    end

    # The pausable functions a build lists for a page whose template calls the given functions and the
    # error handler that waits, with the infos of the modules the call graph asks for.
    defp list_built_pausables(called_mfas) do
      page = Hologram.Test.Fixtures.Compiler.NotExistingPage
      layout = Hologram.Test.Fixtures.Compiler.NotExistingLayout

      page_info = %{page?: true, layout_module: layout}
      erlang_info_plt = PLT.start()

      call_graph =
        CallGraph.start(
          erlang_info_plt: erlang_info_plt,
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: PLT.start(items: [{page, page_info}])
        )

      build_modules = fn modules ->
        for module <- modules do
          info = CompiledErlang.info(module, @erlang_js_dir)
          CallGraph.build_beam_module(call_graph, module, info, nil)
          PLT.put(erlang_info_plt, module, info)
        end
      end

      for mfa <- [{@waiting, :undefined_function, 3} | called_mfas] do
        CallGraph.add_edge(call_graph, {page, :template, 0}, mfa)
      end

      CallGraph.build_reach(call_graph, build_modules)

      erlang_info_plt
      |> PausableFunctions.list()
      |> Enum.to_list()
    end

    # A fun of a module that neither the BEAM nor the client has the code of, in the external term
    # format. The BEAM has the module only while it makes the fun.
    defp encoded_fun do
      module = :undefined_functions_test_purged

      loaded_module =
        """
        -module(#{module}).
        -export([f/1]).
        f(X) -> fun(Y) -> {X, Y} end.
        """
        |> compile_erlang()
        |> load_beam()

      fun = loaded_module.f(1)
      binary = :erlang.term_to_binary(fun)

      :code.delete(module)
      :code.purge(module)

      binary
    end

    defp function_calls(handler) do
      kinds = [
        :direct_loaded,
        :direct_missing,
        :tail_loaded,
        :tail_missing,
        :captured_literal
      ]

      literal_calls =
        for kind <- kinds,
            do: {:function_call, [handler, kind, {@loaded_module, :missing, [1]}]}

      targets = [
        {@loaded_module, :f, [1]},
        {@loaded_module, :missing, [1]},
        {@loaded_module, :priv, [1]},
        {@missing_module, :f, [1]}
      ]

      given_calls =
        for kind <- [:applied, :tail_applied, :captured],
            target <- targets,
            do: {:function_call, [handler, kind, target]}

      private_kinds = [
        :direct_private,
        :tail_private,
        :direct_handled_private,
        :tail_handled_private,
        :direct_handled
      ]

      private_calls =
        for kind <- private_kinds,
            do: {:function_call, [handler, kind, {@handled_module, :priv, [1]}]}

      literal_calls ++ given_calls ++ private_calls
    end

    defp fun_calls(handler, fun_binary) do
      calls =
        for kind <- [:called, :applied, :mapped],
            do: {:fun_call, [handler, kind, {fun_binary, [1]}]}

      tail_calls =
        for kind <- [:tail_called, :tail_applied],
            do: {:fun_top, [handler, kind, {fun_binary, [1]}]}

      calls ++ tail_calls
    end

    # Windows reports no chip, so any JIT that isn't ARM's is taken as x86's.
    defp x86_jit? do
      arm? =
        :system_architecture
        |> :erlang.system_info()
        |> to_string()
        |> String.starts_with?("aarch64")

      :erlang.system_info(:emu_flavor) == :jit and not arm?
    end

    test "answers for calls of missing functions", %{tmp_dir: tmp_dir} do
      results = assert_flag_like_beam(function_calls(@answering), tmp_dir)

      assert hd(results) == {:returned, {{{:function, @loaded_module, :missing, [1]}}}}

      # The module exports f/1, so the handler isn't asked.
      assert Enum.at(results, 5) == {:returned, {{{:priv, 1}}}}

      # Nor for the local call of a private function.
      assert List.last(results) == {:returned, {{{{:priv, 1}}}}}
    end

    test "waits for a message", %{tmp_dir: tmp_dir} do
      calls = function_calls(@waiting) ++ fun_calls(@waiting, encoded_fun())

      # Only a build's own list has the missing functions, whose calls run the handler.
      results = assert_flag_like_beam(calls, tmp_dir, [:listed])

      assert hd(results) == {:returned, {{{:function, @loaded_module, :missing, [1]}}}}
    end

    # The pausable functions come from the infos a build reads, which has to know that the module is
    # missing.
    test "waits for a message in a call of a missing Elixir module", %{tmp_dir: tmp_dir} do
      module = :undefined_functions_test_elixir_caller
      missing_module = Hologram.Test.Fixtures.Compiler.NotExisting

      binary =
        compile_erlang("""
        -module(#{module}).
        -export([call/1, tail_call/1]).
        call(Handler) -> process_flag(error_handler, Handler), R = '#{missing_module}':f(1), {R}.
        tail_call(Handler) -> process_flag(error_handler, Handler), '#{missing_module}':f(1).
        """)

      handler_binary = compile_erlang(@waiting_handler)

      add_to_code_path([{module, binary}, {@waiting, handler_binary}], tmp_dir)

      calls = [call: [@waiting], tail_call: [@waiting]]
      result = {:function, missing_module, :f, [1]}

      assert run_beam(binary, calls, other_modules: [handler_binary]) == [
               {:ok, {result}},
               {:ok, result}
             ]

      assert run_js(binary, calls, tmp_dir,
               other_modules: [handler_binary],
               pausable: list_built_pausables([{module, :call, 1}, {module, :tail_call, 1}])
             ) == [{:ok, {result}}, {:ok, result}]
    end

    test "delegates to error_handler", %{tmp_dir: tmp_dir} do
      calls = function_calls(@delegating) ++ fun_calls(@delegating, encoded_fun())

      assert {:error, :undef, [{@loaded_module, :missing, [1]} | _callers]} =
               hd(assert_flag_like_beam(calls, tmp_dir))
    end

    test "has no undefined_function/3 or isn't loaded", %{tmp_dir: tmp_dir} do
      calls = function_calls(@lacking) ++ function_calls(@not_loaded)

      assert {:error, :undef, [{@loaded_module, :missing, [1]} | _callers]} =
               hd(assert_flag_like_beam(calls, tmp_dir))
    end

    test "answers for calls of a fun without code", %{tmp_dir: tmp_dir} do
      results = assert_flag_like_beam(fun_calls(@answering, encoded_fun()), tmp_dir)

      assert hd(results) ==
               {:returned, {{{:lambda, :undefined_functions_test_purged, :a_fun, [1]}}}}
    end

    test "has no undefined_lambda/3 or isn't loaded", %{tmp_dir: tmp_dir} do
      fun_binary = encoded_fun()
      calls = fun_calls(@lacking, fun_binary) ++ fun_calls(@not_loaded, fun_binary)

      assert {:error, :undef, [{:undefined_functions_test_flag, :call_fun, 3} | _callers]} =
               hd(assert_flag_like_beam(calls, tmp_dir))
    end

    test "a fun without code and the default error handler", %{tmp_dir: tmp_dir} do
      assert {:error, :undef, [{:a_fun, [1]} | _callers]} =
               :error_handler
               |> fun_calls(encoded_fun())
               |> assert_flag_like_beam(tmp_dir)
               |> hd()
    end

    test "isn't asked for a fun called with a wrong number of args", %{tmp_dir: tmp_dir} do
      for_handlers = [:error_handler, @answering, @lacking]
      fun_binary = encoded_fun()

      calls =
        for handler <- for_handlers,
            kind <- [:called, :applied],
            do: {:fun_call, [handler, kind, {fun_binary, [1, 2]}]}

      for result <- assert_flag_like_beam(calls, tmp_dir) do
        assert {:error, {:badarity, {:a_fun, [1, 2]}}, _stacktrace} = result
      end
    end

    test "is set back to the default one or restored", %{tmp_dir: tmp_dir} do
      handled = {:function, @missing_module, :f, [1]}

      assert assert_flag_like_beam(
               [restored: [@answering], set_back: [@answering]],
               tmp_dir
             ) == [{handled, :undef}, {handled, :undef, :error_handler}]
    end

    test "isn't inherited by a process that the process spawns", %{tmp_dir: tmp_dir} do
      assert assert_flag_like_beam([inherited: [@answering]], tmp_dir, [:all]) ==
               [{:undef, @answering}]
    end
  end
end
