defmodule Hologram.Test.DifferentialTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  # Each function raises its reason on the BEAM. The setup JS replaces the ones the compiler can't
  # reach the raise helper through with a JS function raising the helper's struct.
  @errors_source """
  -module(differential_test_errors).
  -export([badmatch/1, case_clause/1, try_clause/1, with_clause/1, badmap/1, badfun/1,
           badarity/1, badarg/1, clause/1, clause_arity/1, clause_bare/1, undef/0]).
  badmatch(X) -> erlang:error({badmatch, X}).
  case_clause(X) -> erlang:error({case_clause, X}).
  try_clause(X) -> erlang:error({try_clause, X}).
  with_clause(X) -> erlang:error({with_clause, X}).
  badmap(X) -> erlang:error({badmap, X}).
  badfun(X) -> erlang:error({badfun, X}).
  badarity(X) -> erlang:error({badarity, {X, [1]}}).
  badarg(_X) -> erlang:error(badarg).
  clause(a) -> ok.
  clause_arity(X) -> lists:last(X).
  clause_bare(X) -> lists:nth(1, X).
  undef() -> differential_test_errors:hidden().
  hidden() -> ok.
  """

  @errors_setup_js """
  const replace = (name, fun) => Interpreter.defineErlangFunction("differential_test_errors", name, 1, fun);
  replace("badmatch", (x) => Interpreter.raiseMatchError(x));
  replace("case_clause", (x) => Interpreter.raiseCaseClauseError(x));
  replace("try_clause", (x) => Interpreter.raiseTryClauseError(x));
  replace("with_clause", (x) => Interpreter.raiseWithClauseError(x));
  replace("badmap", (x) => Interpreter.raiseBadMapError(x));
  replace("badfun", (x) => Interpreter.raiseBadFunctionError(x));
  replace("badarity", (x) => Interpreter.raiseBadArityError(x, [Type.integer(1)]));
  replace("badarg", (x) => Interpreter.raiseArgumentError("boom"));
  Interpreter.defineErlangFunction("lists", "last", 1, (x) => Interpreter.raiseFunctionClauseError("lists", "last", 1));
  Interpreter.defineErlangFunction("lists", "nth", 2, (n, x) => Erlang["error/1"](Type.atom("function_clause")));
  """

  defp compare_errors(calls, tmp_dir, setup_js) do
    binary = compile_erlang(@errors_source)
    beam_results = run_beam_with_stacktrace(binary, calls)
    js_results = run_js(binary, calls, tmp_dir, setup_js: setup_js)

    beam_results
    |> Enum.zip(js_results)
    |> Enum.map(fn {beam_result, js_result} -> compare(beam_result, js_result) end)
  end

  test "each struct the JS runtime raises matches its BEAM reason", %{tmp_dir: tmp_dir} do
    calls = [
      {:badmatch, [1]},
      {:case_clause, [[2]]},
      {:try_clause, [{3}]},
      {:with_clause, [:four]},
      {:badmap, ["five"]},
      {:badfun, [6]},
      {:badarity, [:seven]},
      {:badarg, [8]},
      {:undef, []}
    ]

    assert compare_errors(calls, tmp_dir, @errors_setup_js) ==
             List.duplicate(:same, length(calls))
  end

  test "a struct whose term differs from the BEAM reason's is different", %{tmp_dir: tmp_dir} do
    setup_js = """
    Interpreter.defineErlangFunction("differential_test_errors", "badmatch", 1, (x) => Interpreter.raiseMatchError(Type.integer(2)));
    """

    assert [{:different, {:error, :error, {:badmatch, 1}}, {:error, :error, {:badmatch, 2}}}] =
             compare_errors([{:badmatch, [1]}], tmp_dir, setup_js)
  end

  test "function_clause compares the function and its args", %{tmp_dir: tmp_dir} do
    assert compare_errors([{:clause, [:b]}], tmp_dir, "") == [:same]
  end

  test "function_clause without args on JS compares the arity", %{tmp_dir: tmp_dir} do
    assert compare_errors([{:clause_arity, [[]]}], tmp_dir, @errors_setup_js) == [:same]
  end

  test "a bare function_clause on JS matches any BEAM function_clause", %{tmp_dir: tmp_dir} do
    assert compare_errors([{:clause_bare, [[]]}], tmp_dir, @errors_setup_js) == [:same]
  end

  test "a FunctionClauseError with only a message is a bare function_clause" do
    beam = {:error, :error, :function_clause, [{:lists, :last, [[]], []}]}
    js = {:error, :error, %{__struct__: FunctionClauseError, __exception__: true, message: "x"}}

    assert compare(beam, js) == :same
  end

  test "a struct thrown or exited on JS isn't mapped to a reason" do
    struct = %MatchError{term: 1}

    assert compare({:error, :throw, struct, []}, {:error, :throw, struct}) == :same

    assert {:different, _beam, _js} =
             compare({:error, :exit, {:badmatch, 1}, []}, {:error, :exit, struct})
  end

  test "function_clause of another function is different" do
    beam = {:error, :error, :function_clause, [{:lists, :last, [[]], []}]}
    js = {:error, :error, %FunctionClauseError{module: :lists, function: :nth, arity: 1}}

    assert {:different, _beam, _js} = compare(beam, js)
  end

  test "function_clause with a different arity is different" do
    beam = {:error, :error, :function_clause, [{:lists, :last, [[]], []}]}
    js = {:error, :error, %FunctionClauseError{module: :lists, function: :last, arity: 2}}

    assert {:different, _beam, _js} = compare(beam, js)
  end

  test "errors of different kinds are different" do
    assert {:different, _beam, _js} = compare({:error, :throw, :a, []}, {:error, :error, :a})
  end

  test "equal values are the same" do
    assert compare({:ok, [1, {:a, %{"b" => 2.0}} | :c]}, {:ok, [1, {:a, %{"b" => 2.0}} | :c]}) ==
             :same
  end

  test "-0.0 and 0.0 are different" do
    assert compare({:ok, -0.0}, {:ok, 0.0}) == {:different, {:ok, -0.0}, {:ok, 0.0}}
  end

  test "a pid, port, ref or fun compares by type only" do
    beam = {:ok, %{self() => [make_ref() | &Function.identity/1]}}

    js =
      {:ok,
       %{
         {:js_term, :pid, "#PID<0.1.2>"} => [
           {:js_term, :reference, "#Reference<0.1.2.3>"}
           | {:js_term, :anonymous_function, "&Function.identity/1"}
         ]
       }}

    assert compare(beam, js) == :same

    assert {:different, _beam, _js} =
             compare({:ok, self()}, {:ok, {:js_term, :port, "#Port<0.1>"}})
  end

  test "a call reaching a missing function is skipped" do
    assert compare({:ok, [1]}, {:missing, {:lists, :usort, 1}}) ==
             {:skipped, {:missing, {:lists, :usort, 1}}}
  end

  test "a crash is different" do
    assert compare({:ok, 1}, {:crash, "TypeError: x"}) ==
             {:different, {:ok, 1}, {:crash, "TypeError: x"}}
  end
end
