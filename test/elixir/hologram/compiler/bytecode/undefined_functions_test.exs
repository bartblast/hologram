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
end
