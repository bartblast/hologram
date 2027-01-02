defmodule Hologram.Test.DifferentialTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner,
    except: [prepare_other_modules: 1, prepare_other_modules: 2]

  import Hologram.Test.Differential

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions
  alias Hologram.Test.MadeFun

  @moduletag :tmp_dir

  # Each function raises its reason on the BEAM. The setup JS replaces the ones the compiler can't
  # reach the raise helper through with a JS function calling the helper.
  @errors_source """
  -module(differential_test_errors).
  -export([badmatch/1, case_clause/1, try_clause/1, with_clause/1, badmap/1, badfun/1,
           badarity/1, badarg/1, clause/1, clause_arity/1, clause_bare/1, undef/0]).
  badmatch(X) -> erlang:error({badmatch, X}).
  case_clause(X) -> erlang:error({case_clause, X}).
  try_clause(X) -> erlang:error({try_clause, X}).
  with_clause(X) -> erlang:error({else_clause, X}).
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
  replace("badfun", (x) => Interpreter.raiseBadFunctionError(x));
  replace("badarity", (x) => Interpreter.raiseBadArityError(x, [Type.integer(1)]));
  replace("badarg", (x) => Interpreter.raiseArgumentError("boom"));
  Interpreter.defineErlangFunction("lists", "last", 1, (x) => Interpreter.raiseFunctionClauseError("lists", "last", 1));
  Interpreter.defineErlangFunction("lists", "nth", 2, (n, x) => Erlang["error/1"](Type.atom("function_clause")));
  """

  defp compare_errors(calls, tmp_dir, setup_js) do
    binary = compile_erlang(@errors_source)
    beam_results = run_beam_with_stacktrace(binary, calls)
    js_results = run_js_with_stacktrace(binary, calls, tmp_dir, setup_js: setup_js)

    beam_results
    |> Enum.zip(js_results)
    |> Enum.map(fn {beam_result, js_result} -> compare(beam_result, js_result) end)
  end

  test "each error the JS runtime raises matches its BEAM reason", %{tmp_dir: tmp_dir} do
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

  test "a reason whose term differs from the BEAM reason's is different", %{tmp_dir: tmp_dir} do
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

  test "a bare function_clause on JS is different in a strict comparison" do
    beam = {:error, :error, :function_clause, [{:lists, :last, [[]], []}]}
    js = {:error, :error, :function_clause, []}

    assert compare(beam, js, strict: true) ==
             {:different, {:error, :error, {:function_clause, :lists, :last, [[]]}, nil},
              {:error, :error, :function_clause, nil}}
  end

  test "a struct on JS is different from its BEAM reason in a strict comparison" do
    struct = %ArgumentError{message: "a"}
    beam = {:error, :error, :badarg, []}
    js = {:error, :error, struct, []}

    assert compare(beam, js) == :same

    assert compare(beam, js, strict: true) ==
             {:different, {:error, :error, :badarg, nil}, {:error, :error, struct, nil}}
  end

  test "a struct on JS that no raise helper raises in place of a reason is different" do
    struct = %MatchError{term: 1}

    assert compare({:error, :error, {:badmatch, 1}, []}, {:error, :error, struct, []}) ==
             {:different, {:error, :error, {:badmatch, 1}}, {:error, :error, struct}}
  end

  test "only a strict comparison compares the error_info" do
    beam = {:error, :error, :badarg, [{:erlang, :hd, [1], [error_info: %{cause: :a}]}]}
    js = {:error, :error, :badarg, [{:erlang, :hd, [1], [error_info: %{cause: :b}]}]}

    assert compare(beam, beam, strict: true) == :same
    assert compare(beam, js) == :same

    assert compare(beam, js, strict: true) ==
             {:different, {:error, :error, :badarg, %{cause: :a}},
              {:error, :error, :badarg, %{cause: :b}}}
  end

  test "a struct thrown or exited on JS isn't mapped to a reason" do
    struct = %ArgumentError{message: "a"}

    assert compare({:error, :throw, struct, []}, {:error, :throw, struct, []}) == :same

    assert {:different, _beam, _js} =
             compare({:error, :exit, :badarg, []}, {:error, :exit, struct, []})
  end

  test "function_clause of another function is different" do
    beam = {:error, :error, :function_clause, [{:lists, :last, [[]], []}]}
    js = {:error, :error, :function_clause, [{:lists, :nth, 1, []}]}

    assert {:different, _beam, _js} = compare(beam, js)
  end

  test "an exception struct raised on both sides compares whole" do
    beam = {:error, :error, %ArgumentError{message: "a"}, []}
    other = {:error, :error, %ArgumentError{message: "b"}, []}

    assert compare(beam, beam) == :same

    assert compare(beam, other) ==
             {:different, {:error, :error, %ArgumentError{message: "a"}},
              {:error, :error, %ArgumentError{message: "b"}}}

    assert compare({:error, :error, :badarg, []}, other) == :same
  end

  test "function_clause with a different arity is different" do
    beam = {:error, :error, :function_clause, [{:lists, :last, [[]], []}]}
    js = {:error, :error, :function_clause, [{:lists, :last, 2, []}]}

    assert {:different, _beam, _js} = compare(beam, js)
  end

  test "errors of different kinds are different" do
    assert {:different, _beam, _js} = compare({:error, :throw, :a, []}, {:error, :error, :a, []})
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

  test "a call reaching a function the BEAM couldn't call either is compared as undef" do
    beam = {:error, :error, :undef, [{:lists, :usort, [[1]], []}]}

    assert compare(beam, {:missing, {:lists, :usort, 1}}) == :same
  end

  test "undef errors naming different functions are different" do
    beam = {:error, :error, :undef, [{:missing_a, :h, [], []}]}
    js = {:error, :error, :undef, [{:missing_b, :h, [], []}]}

    assert compare(beam, js) ==
             {:different, {:error, :error, {:undef, :missing_a, :h, 0}},
              {:error, :error, {:undef, :missing_b, :h, 0}}}
  end

  test "a raised tuple shaped like an undef or function_clause error matches no such error" do
    undef_js = {:error, :error, :undef, [{:missing_a, :h, [], []}]}

    assert {:different, _beam, _js} =
             compare({:error, :error, {:undef, :missing_a, :h, 0}, []}, undef_js)

    clause_beam = {:error, :error, :function_clause, [{:lists, :last, [[]], []}]}

    assert {:different, _beam, _js} =
             compare(clause_beam, {:error, :error, {:function_clause, :lists, :last, [[]]}, []})

    literal = {:error, :error, {:undef, :missing_a, :h, 0}, []}
    assert compare(literal, literal) == :same
  end

  test "a thrown or exited tuple shaped like an undef or function_clause error matches itself" do
    for kind <- [:throw, :exit],
        value <- [{:undef, :missing_a, :h, 0}, {:function_clause, :lists, :last, [[]]}] do
      assert compare({:error, kind, value, []}, {:error, kind, value, []}) == :same
    end
  end

  test "undef errors naming functions called nil in different modules are different" do
    beam = {:error, :error, :undef, [{:missing_a, nil, [], []}]}
    js = {:error, :error, :undef, [{:missing_b, nil, [], []}]}

    assert {:different, _beam, _js} = compare(beam, js)
  end

  test "an undef error naming a function matches one that names none" do
    beam = {:error, :error, :undef, [{:missing_a, :h, [1], []}]}

    assert compare(beam, {:error, :error, :undef, []}) == :same

    assert compare(
             {:error, :error, :undef, []},
             {:error, :error, :undef, [{:m, :h, [], []}]}
           ) == :same
  end

  test "a call reaching a missing function is skipped when the BEAM raised undef for another one" do
    beam = {:error, :error, :undef, [{:lists, :sort, [[1]], []}]}

    assert compare(beam, {:missing, {:lists, :usort, 1}}) ==
             {:skipped, {:missing, {:lists, :usort, 1}}}
  end

  test "a call reaching a missing function is skipped" do
    assert compare({:ok, [1]}, {:missing, {:lists, :usort, 1}}) ==
             {:skipped, {:missing, {:lists, :usort, 1}}}
  end

  test "a crash is different" do
    assert compare({:ok, 1}, {:crash, "TypeError: x"}) ==
             {:different, {:ok, 1}, {:crash, "TypeError: x"}}
  end

  # Functions for module runs, each picked with :only.
  @run_source """
  -module(differential_test_run).
  -export([id/1, ignore_pid/1, pair/1, dyn/1, anno/1, part/1, rev/1, grow/1, loop/1, die/1]).
  -spec id(integer()) -> integer().
  id(X) -> X.
  -spec ignore_pid(pid()) -> ok.
  ignore_pid(_P) -> ok.
  -spec pair(integer()) -> [integer()].
  pair(X) -> [X, X].
  -spec dyn(pair) -> term().
  dyn(F) -> differential_test_run:F(1).
  -spec anno(integer()) -> term().
  anno(X) -> erl_anno:new(X).
  -spec part(a | b | c | d) -> term().
  part(a) -> erl_anno:new(1);
  part(b) -> erlang:error(b);
  part(c) -> c;
  part(d) -> part(d).
  -spec rev([integer()]) -> [integer()].
  rev(L) -> lists:reverse(L).
  -spec grow(ok) -> non_neg_integer().
  grow(_) -> length(lists:seq(1, 1000000)).
  -spec loop(ok) -> ok.
  loop(X) -> loop(X).
  -spec die(ok) -> ok.
  die(_) -> exit(self(), boom).
  """

  @planted_setup_js """
  Interpreter.defineErlangFunction("lists", "reverse", 1, (list) => Type.atom("planted"));
  """

  @pausable_mfas [{:differential_test_pausable, :f, 1}]

  # Looks only at the processes the caller monitors, the worker among them. Searching all processes
  # can outlast the worker's time limit on a loaded machine. There's no try count since the worker
  # can start late there too, and the caller always ends. It can also monitor a process by name,
  # which Process.info/2 raises on.
  defp await_loop_worker(caller) do
    case Process.info(caller, :monitors) do
      {:monitors, monitors} ->
        case Enum.find(monitors, &loop_worker?/1) do
          {:process, worker} ->
            worker

          nil ->
            Process.sleep(10)
            await_loop_worker(caller)
        end

      nil ->
        flunk("the caller ended before its BEAM call worker was seen running loop/1")
    end
  end

  defp loop_worker?({:process, pid}) when is_pid(pid) do
    Process.info(pid, :current_function) ==
      {:current_function, {:differential_test_run, :loop, 1}}
  end

  defp loop_worker?(_monitor), do: false

  # Runs part/1 with each of the args and nothing generated.
  defp run_part(tmp_dir, args, opts \\ []) do
    run_module(
      run_binary(),
      tmp_dir,
      [only: [{:part, 1}], calls: 0, args: %{{:part, 1} => Enum.map(args, &[&1])}] ++ opts
    )
  end

  defp run_binary, do: compile_erlang(@run_source, [:debug_info])

  # Defines a port of pair/1, returning a list of the given JS items, only when the compiled JS lacks
  # the function, so a run gives the port's result only when the function is left out of it.
  defp ported_setup_js(items_js) do
    """
    if (!("pair/1" in Erlang_Differential_Test_Run)) {
      Interpreter.defineErlangFunction("differential_test_run", "pair", 1, (x) => Type.list(#{items_js}));
    }
    """
  end

  # A module whose f/1 returns its arg on the BEAM, through a function that pausable_setup_js/2
  # replaces on JS.
  defp pausable_binary do
    load_beam(
      compile_erlang("""
      -module(differential_test_pausable_js).
      -export([f/1]).
      f(X) -> X.
      """)
    )

    compile_erlang(
      """
      -module(differential_test_pausable).
      -export([f/1, id/1]).
      f(X) -> differential_test_pausable_js:f(X).
      id(X) -> X.
      """,
      [:debug_info]
    )
  end

  # Makes f/1 of the module give the first JS expression when it's compiled as plain code, and the
  # second when it's compiled as pausable.
  defp pausable_setup_js(plain_js, pausable_js) do
    """
    Interpreter.defineErlangFunction("differential_test_pausable_js", "f", 1, (x) =>
      Erlang_Differential_Test_Pausable["f/1"].entry === undefined ? #{plain_js} : #{pausable_js},
    );
    """
  end

  defp handcrafted_function(name, body),
    do: %{name: name, arity: 1, entry: 2, fail: 1, location: nil, body: body}

  test "compilable/2 skips a function it can't compile and its callers in the module" do
    module = :differential_test_handcrafted

    beam_file = %BeamFile{
      module: module,
      exports:
        MapSet.new([{:f, 1}, {:g, 1}, {:h, 1}, {:j, 1}, {:k, 1}, {:q, 1}, {:module_info, 0}]),
      functions: [
        handcrafted_function(:f, [:made_up, :return]),
        handcrafted_function(:g, [{:call_only, 1, {module, :f, 1}}]),
        handcrafted_function(:h, [{:call_only, 1, {module, :g, 1}}]),
        handcrafted_function(:j, [{:call_ext_only, 1, {:extfunc, module, :f, 1}}]),
        handcrafted_function(:k, [:return]),
        # A private function, which an external call can't reach.
        handcrafted_function(:p, [:made_up, :return]),
        handcrafted_function(:q, [{:call_ext_only, 1, {:extfunc, module, :p, 1}}]),
        %{handcrafted_function(:module_info, [:return]) | arity: 0}
      ]
    }

    assert {kept, skipped} = compilable(beam_file, [Instructions.Calls])

    assert %{
             {:f, 1} => {:cant_compile, message},
             {:g, 1} => {:calls, {:f, 1}},
             {:h, 1} => {:calls, {:g, 1}},
             {:j, 1} => {:calls, {:f, 1}},
             {:p, 1} => {:cant_compile, _message}
           } = skipped

    assert map_size(skipped) == 5
    assert message =~ "made_up"
    assert Enum.map(kept.functions, & &1.name) == [:k, :q]
    assert kept.exports == MapSet.new([{:k, 1}, {:q, 1}])
  end

  test "compilable/2 keeps every function of a module that compiles whole" do
    module = :differential_test_handcrafted

    beam_file = %BeamFile{
      module: module,
      exports: MapSet.new([{:f, 1}, {:g, 1}]),
      functions: [
        handcrafted_function(:f, [{:call_only, 1, {module, :p, 1}}]),
        handcrafted_function(:g, [{:call_ext_only, 1, {:extfunc, module, :f, 1}}]),
        handcrafted_function(:p, [:return])
      ]
    }

    assert compilable(beam_file, [Instructions.Calls]) == {beam_file, %{}}
  end

  test "compilable/2 keeps a function holding a literal that looks like a skipped function" do
    module = :differential_test_handcrafted

    beam_file = %BeamFile{
      module: module,
      exports: MapSet.new([{:f, 1}, {:r, 1}]),
      functions: [
        handcrafted_function(:f, [:made_up, :return]),
        handcrafted_function(:r, [{:move, {:literal, {module, :f, 1}}, {:x, 0}}, :return])
      ]
    }

    {kept, skipped} = compilable(beam_file, [Instructions.Calls, Instructions.Moves])

    assert Map.keys(skipped) == [{:f, 1}]
    assert Enum.map(kept.functions, & &1.name) == [:r]
  end

  test "compilable/3 keeps a ported function it can't compile and its callers" do
    module = :differential_test_handcrafted

    beam_file = %BeamFile{
      module: module,
      exports: MapSet.new([{:f, 1}, {:g, 1}, {:h, 1}]),
      functions: [
        handcrafted_function(:f, [{:call_only, 1, {module, :h, 1}}, :made_up]),
        handcrafted_function(:g, [{:call_only, 1, {module, :f, 1}}]),
        handcrafted_function(:h, [:made_up, :return])
      ]
    }

    ported = [{module, :f, 1}, {:differential_test_other, :h, 1}]
    {kept, skipped} = compilable(beam_file, [Instructions.Calls], ported)

    assert Map.keys(skipped) == [{:h, 1}]
    assert kept.exports == MapSet.new([{:f, 1}, {:g, 1}])
  end

  test "compilable/2 skips C functions and keeps their callers" do
    {:lists, binary, _file} = :code.get_object_code(:lists)

    {kept, skipped} = compilable(BeamFile.read(binary), Bytecode.families())

    assert skipped[{:keysearch, 3}] == :c_function
    assert skipped[{:reverse, 2}] == :c_function
    refute Map.has_key?(skipped, {:reverse, 1})
    assert MapSet.member?(kept.exports, {:reverse, 1})
    refute MapSet.member?(kept.exports, {:keysearch, 3})
  end

  test "a module run loads the other modules given as binaries on the BEAM too", %{
    tmp_dir: tmp_dir
  } do
    helper_binary =
      compile_erlang(
        "-module(differential_test_helper).\n-export([answer/0]).\nanswer() -> 42.",
        [
          :debug_info
        ]
      )

    main_binary =
      compile_erlang(
        "-module(differential_test_main).\n-export([run/0]).\nrun() -> differential_test_helper:answer().",
        [:debug_info]
      )

    run = run_module(main_binary, tmp_dir, other_modules: [helper_binary])

    assert run.passed > 0
    assert run.different == []
  end

  test "a module run counts a call to another module's function it can't compile as missing", %{
    tmp_dir: tmp_dir
  } do
    helper_binary =
      compile_erlang(
        """
        -module(differential_test_partial_helper).
        -export([answer/0, stub/0]).
        -nifs([stub/0]).

        answer() -> 42.

        stub() -> ok.
        """,
        [:debug_info]
      )

    main_binary =
      compile_erlang(
        """
        -module(differential_test_partial_main).
        -export([run/0, stub/0]).

        run() -> differential_test_partial_helper:answer().

        stub() -> differential_test_partial_helper:stub().
        """,
        [:debug_info]
      )

    run = run_module(main_binary, tmp_dir, other_modules: [helper_binary])

    assert run.passed == 1
    assert run.different == []
    assert run.skipped_calls == %{{:missing, {:differential_test_partial_helper, :stub, 0}} => 1}
  end

  test "a module run skips a function whose args need an unsupported type", %{tmp_dir: tmp_dir} do
    run = run_module(run_binary(), tmp_dir, only: [{:id, 1}, {:ignore_pid, 1}])

    assert run.skipped_functions == %{{:ignore_pid, 1} => {:unsupported_arg, :pid}}
    assert run.passed > 0
    assert run.different == []
  end

  test "compilable/2 skips NIFs and keeps their callers" do
    {:crypto, binary, _file} = :code.get_object_code(:crypto)

    {kept, skipped} = compilable(BeamFile.read(binary), Bytecode.families())

    assert skipped[{:hash_nif, 2}] == :c_function
    refute Map.has_key?(skipped, {:hash, 2})
    assert MapSet.member?(kept.exports, {:hash, 2})
  end

  test "a module run counts a call that reaches a NIF the client lacks as missing", %{
    tmp_dir: tmp_dir
  } do
    run =
      run_module(:crypto, tmp_dir,
        only: [{:mod_pow, 3}],
        args: %{{:mod_pow, 3} => [[2, 5, 7]]},
        calls: 0
      )

    assert run.different == []
    assert run.skipped_calls == %{{:missing, {:crypto, :mod_exp_nif, 4}} => 1}
  end

  # lists has no local call to a C function, so a handcrafted lists module makes one.
  test "compilable/2 keeps a function calling a local C function" do
    beam_file = %BeamFile{
      module: :lists,
      exports: MapSet.new([{:keysearch, 3}, {:caller, 3}]),
      functions: [
        %{handcrafted_function(:keysearch, [:made_up]) | arity: 3},
        %{handcrafted_function(:caller, [{:call_only, 3, {:lists, :keysearch, 3}}]) | arity: 3}
      ]
    }

    {kept, skipped} = compilable(beam_file, [Instructions.Calls])

    assert skipped == %{{:keysearch, 3} => :c_function}
    assert kept.exports == MapSet.new([{:caller, 3}])
  end

  test "a module run gives such a function only the hand-picked args", %{tmp_dir: tmp_dir} do
    run =
      run_module(run_binary(), tmp_dir,
        only: [{:ignore_pid, 1}],
        args: %{{:ignore_pid, 1} => [[:a], [:a], [1]]}
      )

    assert run.skipped_functions == %{}
    assert run.passed == 2
  end

  test "a module run sends a {:js, expression} arg to JS as a plain tuple", %{tmp_dir: tmp_dir} do
    run =
      run_module(run_binary(), tmp_dir,
        only: [{:id, 1}],
        calls: 0,
        args: %{{:id, 1} => [[{:js, ~s{Type.atom("a")}}]]}
      )

    assert run.passed == 1
    assert run.different == []
  end

  test "a module run raises on an :only entry the module doesn't export", %{tmp_dir: tmp_dir} do
    assert_raise ArgumentError, ~r/the :only entries \[id: 2\] aren't exports of/, fn ->
      run_module(run_binary(), tmp_dir, only: [{:id, 1}, {:id, 2}])
    end
  end

  test "a module run raises on an :args key the module doesn't export", %{tmp_dir: tmp_dir} do
    assert_raise ArgumentError, ~r/the :args keys \[id: 2\] aren't exports of/, fn ->
      run_module(run_binary(), tmp_dir, only: [{:id, 1}], args: %{{:id, 2} => [[1, 2]]})
    end
  end

  test "a module run raises on an :only entry for module_info", %{tmp_dir: tmp_dir} do
    assert_raise ArgumentError, ~r/the :only entries \[module_info: 0\] aren't exports/, fn ->
      run_module(run_binary(), tmp_dir, only: [{:id, 1}, {:module_info, 0}])
    end
  end

  test "a module run raises on hand-picked args of another arity", %{tmp_dir: tmp_dir} do
    assert_raise ArgumentError, "the :args of id/1 hold [], which isn't 1 args", fn ->
      run_module(run_binary(), tmp_dir, only: [{:id, 1}], args: %{{:id, 1} => [[:a], []]})
    end
  end

  test "a module run raises on hand-picked args of another arity for a skipped function", %{
    tmp_dir: tmp_dir
  } do
    families = Bytecode.families() -- [Instructions.Collections]

    assert_raise ArgumentError, "the :args of pair/1 hold [], which isn't 1 args", fn ->
      run_module(run_binary(), tmp_dir,
        only: [{:id, 1}, {:pair, 1}],
        families: families,
        args: %{{:pair, 1} => [[]]}
      )
    end
  end

  test "a module run skips a function it can't compile", %{tmp_dir: tmp_dir} do
    families = Bytecode.families() -- [Instructions.Collections]
    run = run_module(run_binary(), tmp_dir, only: [{:id, 1}, {:pair, 1}], families: families)

    assert %{{:pair, 1} => {:cant_compile, _message}} = run.skipped_functions
    assert run.passed > 0
  end

  test "a module run counts a dynamic call to an export it can't compile as missing", %{
    tmp_dir: tmp_dir
  } do
    families = Bytecode.families() -- [Instructions.Collections]
    run = run_module(run_binary(), tmp_dir, only: [{:pair, 1}, {:dyn, 1}], families: families)

    assert %{{:pair, 1} => {:cant_compile, _message}} = run.skipped_functions
    assert %{{:missing, {:differential_test_run, :pair, 1}} => count} = run.skipped_calls
    assert count > 0
    assert run.different == []
  end

  test "a module run counts the calls reaching a missing function", %{tmp_dir: tmp_dir} do
    run = run_module(run_binary(), tmp_dir, only: [{:anno, 1}])

    assert %{{:missing, {:erl_anno, :new, 1}} => count} = run.skipped_calls
    assert count > 0
    assert run.passed == 0
  end

  test "a module run skips a function with no passing call, with what its calls hit", %{
    tmp_dir: tmp_dir
  } do
    run = run_module(run_binary(), tmp_dir, only: [{:id, 1}, {:anno, 1}])

    assert %{{:anno, 1} => {:no_passing_value, %{{:missing, {:erl_anno, :new, 1}} => count}}} =
             run.skipped_functions

    assert map_size(run.skipped_functions) == 1
    assert count == run.skipped_calls[{:missing, {:erl_anno, :new, 1}}]
  end

  # part/1 reaches a function the client lacks for a, raises for b, returns for c and never ends for d.
  test "a module run skips a function whose passing calls all raised when some were left out", %{
    tmp_dir: tmp_dir
  } do
    run = run_part(tmp_dir, [:a, :b])

    assert run.skipped_functions == %{
             {:part, 1} =>
               {:no_passing_value, %{{:missing, {:erl_anno, :new, 1}} => 1, :raised => 1}}
           }

    assert run.passed == 1
  end

  test "a module run doesn't skip a function whose calls all ran and raised", %{tmp_dir: tmp_dir} do
    run = run_part(tmp_dir, [:b])

    assert run.skipped_functions == %{}
    assert run.passed == 1
  end

  test "a module run doesn't skip a function with a passing value when some calls were left out",
       %{tmp_dir: tmp_dir} do
    run = run_part(tmp_dir, [:a, :b, :c])

    assert run.skipped_functions == %{}
    assert run.skipped_calls == %{{:missing, {:erl_anno, :new, 1}} => 1}
    assert run.passed == 2
  end

  test "a module run doesn't skip a function that raised when only the BEAM's limit left calls out",
       %{tmp_dir: tmp_dir} do
    run = run_part(tmp_dir, [:b, :d], on_beam_limit: :drop)

    assert run.skipped_functions == %{}
    assert run.skipped_calls == %{beam_limit: 1}
    assert run.passed == 1
  end

  test "a module run still reports the differences of a function skipped for its errors", %{
    tmp_dir: tmp_dir
  } do
    # Reaches the missing function for a, raises for b like the BEAM and returns another value for c.
    setup_js = """
    const part = Erlang_Differential_Test_Run["part/1"];
    Interpreter.defineErlangFunction("differential_test_run", "part", 1, (x) =>
      Interpreter.isEqual(x, Type.atom("c")) ? Type.atom("planted") : part(x));
    """

    run = run_part(tmp_dir, [:a, :b, :c], setup_js: setup_js)

    assert run.different == [{{:part, [:c]}, {:ok, :c}, {:ok, :planted}}]

    assert run.skipped_functions == %{
             {:part, 1} =>
               {:no_passing_value,
                %{{:missing, {:erl_anno, :new, 1}} => 1, :different => 1, :raised => 1}}
           }
  end

  test "a module run doesn't skip a known function whose passing calls all raised", %{
    tmp_dir: tmp_dir
  } do
    run = run_part(tmp_dir, [:a, :b], known: %{{:part, 1} => "#0"})

    assert run.skipped_functions == %{}
  end

  test "a module run reports a known difference as known", %{tmp_dir: tmp_dir} do
    run =
      run_module(run_binary(), tmp_dir,
        only: [{:rev, 1}],
        known: %{{:rev, 1} => "#0"},
        setup_js: @planted_setup_js
      )

    assert run.different == []
    assert [{{:rev, [_list]}, {:ok, _beam}, {:ok, :planted}} | _known] = run.known
    assert run.skipped_functions == %{}
  end

  test "a module run keeps a JS crash of a known function different", %{tmp_dir: tmp_dir} do
    setup_js = """
    Interpreter.defineErlangFunction("lists", "reverse", 1, (list) => {
      throw new TypeError("planted");
    });
    """

    run =
      run_module(run_binary(), tmp_dir,
        only: [{:rev, 1}],
        known: %{{:rev, 1} => "#0"},
        setup_js: setup_js
      )

    assert run.known == []

    assert [{{:rev, [_list]}, {:ok, _beam}, {:crash, "TypeError: planted"}} | _different] =
             run.different
  end

  describe "a module run with ported functions" do
    test "runs the ports in place of the compiled functions", %{tmp_dir: tmp_dir} do
      run =
        run_module(run_binary(), tmp_dir,
          only: [id: 1, pair: 1],
          # So pair/1 can't compile.
          families: Bytecode.families() -- [Instructions.Collections],
          ported: [{:differential_test_run, :pair, 1}],
          setup_js: ported_setup_js("[x, x]")
        )

      assert run.different == []
      assert run.skipped_functions == %{}
      assert run.passed > 0
    end

    test "reports a wrong port, and not the compiled function beside it", %{tmp_dir: tmp_dir} do
      opts = [
        only: [id: 1, pair: 1],
        args: %{{:id, 1} => [[1]], {:pair, 1} => [[1]]},
        calls: 0,
        setup_js: ported_setup_js("[x]")
      ]

      compiled_run = run_module(run_binary(), tmp_dir, opts)

      assert compiled_run.different == []
      assert compiled_run.passed == 2

      ported_run =
        run_module(run_binary(), tmp_dir, [{:ported, [{:differential_test_run, :pair, 1}]} | opts])

      assert ported_run.different == [{{:pair, [1]}, {:ok, [1, 1]}, {:ok, [1]}}]
      assert ported_run.passed == 1
    end

    test "runs the ports of the other modules' functions", %{tmp_dir: tmp_dir} do
      main_binary =
        compile_erlang(
          """
          -module(differential_test_ported_main).
          -export([run/1]).
          run(X) -> {differential_test_run:id(X), differential_test_run:pair(X)}.
          """,
          [:debug_info]
        )

      run =
        run_module(main_binary, tmp_dir,
          args: %{{:run, 1} => [[1]]},
          calls: 0,
          other_modules: [run_binary()],
          ported: [{:differential_test_run, :pair, 1}],
          setup_js: ported_setup_js("[x]")
        )

      assert run.different == [{{:run, [1]}, {:ok, {1, [1, 1]}}, {:ok, {1, [1]}}}]
    end

    test "gives the same with :other_modules and with :prepared_other_modules", %{
      tmp_dir: tmp_dir
    } do
      main_binary =
        compile_erlang(
          """
          -module(differential_test_ported_both).
          -export([pair/1, run/1]).
          pair(X) -> [X, X].
          run(X) -> differential_test_run:pair(pair(X)).
          """,
          [:debug_info]
        )

      # So neither pair/1 can compile, and run/1 is skipped too unless the main module's one counts as
      # ported.
      families = Bytecode.families() -- [Instructions.Collections]
      other_modules = [run_binary()]
      ported = [{:differential_test_ported_both, :pair, 1}, {:differential_test_run, :pair, 1}]

      setup_js = """
      #{ported_setup_js("[x]")}
      if (!("pair/1" in Erlang_Differential_Test_Ported_Both)) {
        Interpreter.defineErlangFunction("differential_test_ported_both", "pair", 1, (x) =>
          Type.list([x, x, x]),
        );
      }
      """

      opts = [
        args: %{{:pair, 1} => [[1]], {:run, 1} => [[1]]},
        calls: 0,
        families: families,
        setup_js: setup_js
      ]

      prepared =
        prepare_other_modules(other_modules,
          families: families,
          main: main_binary,
          ported: ported
        )

      [given_run, prepared_run] =
        for other_modules_opts <- [
              [other_modules: other_modules, ported: ported],
              [prepared_other_modules: prepared]
            ] do
          run_module(main_binary, tmp_dir, other_modules_opts ++ opts)
        end

      assert prepared_run == given_run

      assert prepared_run.different == [
               {{:pair, [1]}, {:ok, [1, 1]}, {:ok, [1, 1, 1]}},
               {{:run, [1]}, {:ok, [[1, 1], [1, 1]]}, {:ok, [[1, 1, 1]]}}
             ]
    end
  end

  test "a module run takes the functions to compile as pausable", %{tmp_dir: tmp_dir} do
    binary = pausable_binary()

    # Gives another value when the module's f/1 is compiled as pausable.
    opts = [
      only: [f: 1],
      args: %{{:f, 1} => [[1]]},
      seed: 7,
      setup_js: pausable_setup_js("x", ~s'Type.atom("pausable")')
    ]

    plain_run = run_module(binary, tmp_dir, opts)
    script_path = Path.join(tmp_dir, "run.mjs")
    script = File.read!(script_path)

    assert plain_run.passed > 0
    assert plain_run.different == []

    # The seed makes the calls, so it has to be the same for the scripts to be.
    assert run_module(binary, tmp_dir, [{:pausable, :listed} | opts]) == plain_run
    assert File.read!(script_path) == script

    pausable_run = run_module(binary, tmp_dir, [{:pausable, @pausable_mfas} | opts])

    assert pausable_run.passed == 0
    assert length(pausable_run.different) == plain_run.passed
    assert {{:f, [1]}, {:ok, 1}, {:ok, :pausable}} in pausable_run.different
  end

  describe "a run of an Elixir module" do
    setup do
      module = random_module()

      [{^module, binary}] =
        Code.compile_string("""
        defmodule #{inspect(module)} do
          @compile :debug_info

          @spec double(integer) :: integer
          def double(x), do: x * 2

          @spec no_cond_clause(integer) :: :ok
          def no_cond_clause(x) do
            cond do
              x == :a -> :ok
            end
          end

          @spec no_else_clause(integer) :: :ok
          def no_else_clause(x) do
            with :a <- x do
              :ok
            else
              :b -> :ok
            end
          end

          defmacro twice(x), do: quote(do: unquote(x) * 2)
        end
        """)

      on_exit(fn ->
        :code.purge(module)
        :code.delete(module)
      end)

      [binary: binary, module: module]
    end

    test "matches a cond and a with no clause of which matched", %{
      binary: binary,
      tmp_dir: tmp_dir
    } do
      run =
        run_module(binary, tmp_dir,
          calls: 0,
          only: [no_cond_clause: 1, no_else_clause: 1],
          args: %{{:no_cond_clause, 1} => [[1]], {:no_else_clause, 1} => [[1]]}
        )

      assert run.different == []
      assert run.passed == 2
    end

    test "names the mode in the failure message", %{
      binary: binary,
      module: module,
      tmp_dir: tmp_dir
    } do
      setup_js = """
      Interpreter.defineManuallyPortedFunction("#{inspect(module)}", "double/1", "public", () => Type.atom("planted"));
      """

      opts = [only: [double: 1], seed: 7, setup_js: setup_js]

      for {mode, text} <- [
            {[], "compiled from bytecode with seed 7"},
            {[pausable: :all], "compiled from bytecode as pausable code with seed 7"},
            {[pausable: :all, stacktraces?: false],
             "compiled from bytecode as pausable code without stacktraces with seed 7"}
          ] do
        error =
          assert_raise ExUnit.AssertionError, fn ->
            assert_module_runs_like_beam(binary, tmp_dir, mode ++ opts)
          end

        assert error.message =~ "#{inspect(module)} #{text}"
      end
    end

    test "leaves out the macros, also those in :only", %{binary: binary, tmp_dir: tmp_dir} do
      macro = {:"MACRO-twice", 2}
      opts = [args: %{macro => [[nil, 1]]}, calls: 1]

      for only_opts <- [[], [only: [macro, {:double, 1}]]] do
        run = run_module(binary, tmp_dir, only_opts ++ opts)

        assert run.different == []
        assert run.passed > 0
        refute Map.has_key?(run.skipped_functions, macro)
      end

      run = run_module(binary, tmp_dir, [{:only, [macro]} | opts])

      assert run.passed == 0
      assert run.skipped_functions == %{}
    end
  end

  test "a run gives the same with :other_modules and with :prepared_other_modules", %{
    tmp_dir: tmp_dir
  } do
    # Only the modules the calls reach, since compiling all of elixir_modules(Enum) twice is slow on CI.
    other_modules = [:lists, :maps, Enumerable, Kernel, Protocol.UndefinedError, Range]

    opts = [
      args: %{{:to_list, 1} => [[1..3], [%{a: 1}], [1]]},
      calls: 5,
      only: [reverse: 1, to_list: 1]
    ]

    [given_run, prepared_run] =
      for other_modules_opt <- [
            {:other_modules, other_modules},
            {:prepared_other_modules, prepare_other_modules(other_modules, main: Enum)}
          ] do
        assert_module_runs_like_beam(Enum, tmp_dir, [other_modules_opt | opts])
      end

    assert prepared_run == given_run
    assert prepared_run.passed > 0
    assert prepared_run.skipped_calls == %{}
  end

  test "a run raises on :other_modules or :ported together with :prepared_other_modules", %{
    tmp_dir: tmp_dir
  } do
    prepared = prepare_other_modules([], main: Enum)

    for {name, value} <- [other_modules: [Range], ported: [{Enum, :map, 2}]],
        run <- [&run_module/3, &assert_module_runs_like_beam/3] do
      assert_raise ArgumentError,
                   ":prepared_other_modules can't be given together with #{inspect(name)}",
                   fn ->
                     run.(Enum, tmp_dir, [{:prepared_other_modules, prepared}, {name, value}])
                   end
    end
  end

  test "a run raises on modules prepared for another main module", %{tmp_dir: tmp_dir} do
    prepared = prepare_other_modules([], main: run_binary())

    assert_raise ArgumentError,
                 ~r/^the modules were prepared for another main module than Enum /,
                 fn ->
                   run_module(Enum, tmp_dir,
                     calls: 1,
                     only: [reverse: 1],
                     prepared_other_modules: prepared
                   )
                 end
  end

  test "prepare_other_modules/2 requires :main" do
    assert_raise KeyError, ~r/key :main not found/, fn -> prepare_other_modules([], []) end
  end

  test "prepare_other_modules/2 loads the modules and leaves out what it can't compile" do
    binary =
      compile_erlang(
        """
        -module(differential_test_prepared).
        -export([answer/0, stub/0]).
        -nifs([stub/0]).

        answer() -> 42.

        stub() -> ok.
        """,
        [:debug_info]
      )

    prepared = prepare_other_modules([binary], main: run_binary())

    assert :code.is_loaded(:differential_test_prepared)
    assert [js] = prepared.js
    assert js =~ "answer"
    refute js =~ "stub"
    assert {:differential_test_prepared, :stub, 0} in prepared.removed_exports
    refute {:differential_test_prepared, :answer, 0} in prepared.removed_exports

    ported = [{:differential_test_prepared, :answer, 0}]
    with_ported = prepare_other_modules([binary], main: run_binary(), ported: ported)

    assert [ported_js] = with_ported.js
    refute ported_js =~ ~s'(m, "answer", 0,'
    assert js =~ ~s'(m, "answer", 0,'
    assert with_ported.removed_exports == prepared.removed_exports
  end

  # grow/1 builds a list of 2 M words in under 100 ms, so it's dropped by the heap limit, not the time
  # limit, which it would finish under.
  test "a module run drops a BEAM call past the heap limit", %{tmp_dir: tmp_dir} do
    run = run_module(run_binary(), tmp_dir, only: [{:grow, 1}], calls: 1)

    assert run.skipped_calls == %{beam_limit: 1}
    assert [{:grow, [_size]}] = run.limited_calls
    assert run.passed == 0
  end

  test "a BEAM call worker dies with the module run's process", %{tmp_dir: tmp_dir} do
    binary = run_binary()
    caller = spawn(fn -> run_module(binary, tmp_dir, only: [{:loop, 1}], calls: 1) end)
    worker = await_loop_worker(caller)

    worker_monitor = Process.monitor(worker)
    Process.exit(caller, :kill)

    assert_receive {:DOWN, ^worker_monitor, :process, ^worker, :killed}, 500
  end

  test "a module run drops a BEAM call past the time limit", %{tmp_dir: tmp_dir} do
    run = run_module(run_binary(), tmp_dir, only: [{:loop, 1}], calls: 1)

    assert run.skipped_calls == %{beam_limit: 1}
    assert run.skipped_functions == %{{:loop, 1} => {:no_passing_value, %{beam_limit: 1}}}
    assert run.passed == 0
  end

  test "a module run with on_beam_limit: :flunk flunks at the first call past a limit", %{
    tmp_dir: tmp_dir
  } do
    binary =
      compile_erlang(
        """
        -module(differential_test_limited).
        -export([f/1]).
        f(grow) -> length(lists:seq(1, 1000000));
        f(X) -> differential_test_limited_counter ! {called, X}, X.
        """,
        [:debug_info]
      )

    Process.register(self(), :differential_test_limited_counter)

    error =
      assert_raise ExUnit.AssertionError, fn ->
        run_module(binary, tmp_dir,
          args: %{{:f, 1} => [[1], [:grow], [2]]},
          on_beam_limit: :flunk,
          only: [f: 1],
          # Raises another error when the JS runs.
          setup_js: ~s'throw new Error("planted");'
        )
      end

    assert error.message == beam_limit_message(:differential_test_limited, {:f, [:grow]}, :killed)

    assert_received {:called, 1}
    refute_received {:called, 2}
  end

  test "a module run with on_beam_limit: :flunk gives a BEAM call more than 1 s", %{
    tmp_dir: tmp_dir
  } do
    binary =
      compile_erlang(
        """
        -module(differential_test_slow).
        -export([f/1]).
        f(X) -> timer:sleep(1200), X.
        """,
        [:debug_info]
      )

    setup_js = """
    Interpreter.defineErlangFunction("differential_test_slow", "f", 1, (x) => x);
    """

    opts = [args: %{{:f, 1} => [[1]]}, calls: 0, setup_js: setup_js]

    assert run_module(binary, tmp_dir, [{:on_beam_limit, :flunk} | opts]).passed == 1

    assert run_module(binary, tmp_dir, [{:on_beam_limit, :drop} | opts]).limited_calls == [
             {:f, [1]}
           ]
  end

  test "a module run with calls: 0 flunks at a call past a limit by default", %{tmp_dir: tmp_dir} do
    assert_raise ExUnit.AssertionError, ~r/it was killed, .*grow\(:ok\)/s, fn ->
      run_module(run_binary(), tmp_dir,
        args: %{{:grow, 1} => [[:ok]]},
        calls: 0,
        only: [grow: 1]
      )
    end
  end

  # The module doesn't exist, so running anything first would raise another error.
  test "a module run raises on an unknown :on_beam_limit value", %{tmp_dir: tmp_dir} do
    for value <- [:skip, nil] do
      assert_raise ArgumentError,
                   ":on_beam_limit must be :drop or :flunk, got: #{inspect(value)}",
                   fn ->
                     run_module(:differential_test_absent, tmp_dir, on_beam_limit: value)
                   end
    end
  end

  test "beam_limit_message/3 names the call in full and the limit" do
    list = Enum.to_list(1001..1300)
    call = {:f, [list, MadeFun.build(0, {{:value, 1}})]}
    call_text = "f([#{Enum.join(list, ", ")}], MadeFun.build(0, {{:value, 1}}))"

    assert beam_limit_message(:my_module, call, :timeout) ==
             ":my_module: a call went over a limit on the BEAM, where it took longer than 20000 ms:" <>
               "\n\n  #{call_text}"

    assert beam_limit_message(:my_module, call, :killed) ==
             ":my_module: a call went over a limit on the BEAM, where it was killed, by growing " <>
               "its heap past 1000000 words or by a :kill signal:\n\n  #{call_text}"
  end

  test "a module run gives a BEAM call killed by an exit signal an exit result", %{
    tmp_dir: tmp_dir
  } do
    # The JS side doesn't send the signal and returns ok, so the results differ and the run shows the
    # BEAM's.
    setup_js = """
    Interpreter.defineErlangFunction("differential_test_run", "die", 1, (x) => Type.atom("ok"));
    """

    run = run_module(run_binary(), tmp_dir, only: [{:die, 1}], calls: 1, setup_js: setup_js)

    assert [{{:die, [_arg]}, {:error, :exit, :boom}, {:ok, :ok}}] = run.different
  end

  test "assert_module_runs_like_beam/3 passes with the skipped functions listed", %{
    tmp_dir: tmp_dir
  } do
    run =
      assert_module_runs_like_beam(run_binary(), tmp_dir,
        only: [{:id, 1}, {:ignore_pid, 1}],
        skipped: [ignore_pid: 1]
      )

    assert run.passed > 0
  end

  test "assert_module_runs_like_beam/3 flunks on a difference, with the seed", %{
    tmp_dir: tmp_dir
  } do
    error =
      assert_raise ExUnit.AssertionError, fn ->
        assert_module_runs_like_beam(run_binary(), tmp_dir,
          only: [{:id, 1}, {:rev, 1}],
          seed: 7,
          setup_js: @planted_setup_js
        )
      end

    assert error.message =~ ":differential_test_run compiled from bytecode with seed 7"
    assert error.message =~ "rev(["
    assert error.message =~ "JS:   {:ok, :planted}"
  end

  test "assert_module_runs_like_beam/3 prints a made-up fun as the expression building it", %{
    tmp_dir: tmp_dir
  } do
    inner = MadeFun.build(0, {{:value, 1}})
    fun = MadeFun.build(2, {:args, {:value, inner}})

    error =
      assert_raise ExUnit.AssertionError, fn ->
        assert_module_runs_like_beam(run_binary(), tmp_dir,
          only: [{:rev, 1}],
          calls: 0,
          args: %{{:rev, 1} => [[fun], [[%{a: {fun}}]]]},
          setup_js: @planted_setup_js
        )
      end

    fun_text = "MadeFun.build(2, {:args, {:value, MadeFun.build(0, {{:value, 1}})}})"

    assert error.message =~ "rev(#{fun_text})"
    assert error.message =~ "rev([%{a: {#{fun_text}}}])"
    assert error.message =~ "BEAM: {:ok, [%{a: {#{fun_text}}}]}"
  end

  test "assert_module_runs_like_beam/3 prints a call's args in full and cuts its results", %{
    tmp_dir: tmp_dir
  } do
    list = Enum.to_list(1001..1300)
    text = String.duplicate("a", 5_000)
    fun = MadeFun.build(1, {{:value, list}})

    error =
      assert_raise ExUnit.AssertionError, fn ->
        assert_module_runs_like_beam(run_binary(), tmp_dir,
          only: [{:rev, 1}],
          calls: 0,
          args: %{{:rev, 1} => [[list], [[text]], [[fun]]]},
          setup_js: @planted_setup_js
        )
      end

    list_text = "[#{Enum.join(list, ", ")}]"

    assert error.message =~ "rev(#{list_text})"
    assert error.message =~ ~s/rev(["#{text}"])/
    assert error.message =~ "rev([MadeFun.build(1, {{:value, #{list_text}}})])"
    assert error.message =~ ~r/BEAM: {:ok, \[1300, 1299, .*, \.\.\.\]}/
  end

  test "assert_module_runs_like_beam/3 flunks on a known entry with no difference", %{
    tmp_dir: tmp_dir
  } do
    assert_raise ExUnit.AssertionError, ~r/known differences gave none, remove them: id\/1/, fn ->
      assert_module_runs_like_beam(run_binary(), tmp_dir,
        only: [{:id, 1}],
        known: %{{:id, 1} => "#0"}
      )
    end
  end

  test "assert_module_runs_like_beam/3 flunks on a skipped function not in the list", %{
    tmp_dir: tmp_dir
  } do
    assert_raise ExUnit.AssertionError, ~r/ignore_pid\/1: {:unsupported_arg, :pid}/, fn ->
      assert_module_runs_like_beam(run_binary(), tmp_dir, only: [{:id, 1}, {:ignore_pid, 1}])
    end
  end

  test "assert_module_runs_like_beam/3 flunks on a function with no passing call not in the list",
       %{tmp_dir: tmp_dir} do
    assert_raise ExUnit.AssertionError,
                 ~r/anno\/1: {:no_passing_value, %{{:missing, {:erl_anno, :new, 1}} => \d+}}/,
                 fn ->
                   assert_module_runs_like_beam(run_binary(), tmp_dir,
                     only: [{:id, 1}, {:anno, 1}]
                   )
                 end
  end

  test "assert_module_runs_like_beam/3 passes with a function with no passing call listed", %{
    tmp_dir: tmp_dir
  } do
    run =
      assert_module_runs_like_beam(run_binary(), tmp_dir,
        only: [{:id, 1}, {:anno, 1}],
        skipped: [anno: 1]
      )

    assert run.passed > 0
  end

  test "assert_module_runs_like_beam/3 flunks on an unlisted function whose passing calls all raised",
       %{tmp_dir: tmp_dir} do
    assert_raise ExUnit.AssertionError, ~r/part\/1: {:no_passing_value, %{.*:raised => 1/, fn ->
      assert_module_runs_like_beam(run_binary(), tmp_dir,
        only: [{:part, 1}],
        calls: 0,
        args: %{{:part, 1} => [[:a], [:b]]}
      )
    end
  end

  test "assert_module_runs_like_beam/3 flunks on a listed function once a call returns a value",
       %{
         tmp_dir: tmp_dir
       } do
    assert_raise ExUnit.AssertionError, ~r/listed in :skipped ran, remove them: part\/1/, fn ->
      assert_module_runs_like_beam(run_binary(), tmp_dir,
        only: [{:part, 1}],
        calls: 0,
        args: %{{:part, 1} => [[:a], [:b], [:c]]},
        skipped: [part: 1]
      )
    end
  end

  # A listed function with no passing call that gets one is stale like any other listed function.
  test "assert_module_runs_like_beam/3 flunks on a listed function that ran", %{
    tmp_dir: tmp_dir
  } do
    assert_raise ExUnit.AssertionError, ~r/listed in :skipped ran, remove them: id\/1/, fn ->
      assert_module_runs_like_beam(run_binary(), tmp_dir, only: [{:id, 1}], skipped: [id: 1])
    end
  end

  test "assert_module_runs_like_beam/3 flunks when no call passed", %{tmp_dir: tmp_dir} do
    assert_raise ExUnit.AssertionError, ~r/no call passed/, fn ->
      assert_module_runs_like_beam(run_binary(), tmp_dir, only: [{:anno, 1}], skipped: [anno: 1])
    end
  end

  test "assert_module_runs_like_beam_in_modes/4 runs each call once on the BEAM", %{
    tmp_dir: tmp_dir
  } do
    binary =
      compile_erlang(
        """
        -module(differential_test_counted).
        -export([f/1]).
        f(X) -> differential_test_counter ! {called, X}, X.
        """,
        [:debug_info]
      )

    setup_js = """
    Interpreter.defineErlangFunction("differential_test_counted", "f", 1, (x) => x);
    """

    Process.register(self(), :differential_test_counter)

    runs =
      assert_module_runs_like_beam_in_modes(binary, tmp_dir, [[], [pausable: :all]],
        calls: 0,
        args: %{{:f, 1} => [[1], [2]]},
        setup_js: setup_js
      )

    assert Enum.map(runs, & &1.passed) == [2, 2]

    assert_received {:called, 1}
    assert_received {:called, 2}
    refute_received {:called, _arg}
  end

  test "assert_module_runs_like_beam_in_modes/4 compiles the JS of each mode for it", %{
    tmp_dir: tmp_dir
  } do
    # The plain mode comes first, so the pausable one flunks only when the plain one passes.
    error =
      assert_raise ExUnit.AssertionError, fn ->
        assert_module_runs_like_beam_in_modes(
          pausable_binary(),
          tmp_dir,
          [[], [pausable: @pausable_mfas]],
          only: [f: 1],
          args: %{{:f, 1} => [[1]]},
          setup_js: pausable_setup_js("x", ~s'Type.atom("pausable")')
        )
      end

    assert error.message =~
             ":differential_test_pausable compiled from bytecode with more pausable functions with seed"

    assert error.message =~ "JS:   {:ok, :pausable}"
  end

  test "assert_module_runs_like_beam_in_modes/4 takes the stacktraces of each mode", %{
    tmp_dir: tmp_dir
  } do
    # Only code compiled with stacktraces marks the tail call of f/1, which hides the innermost
    # frame. The run tracks no frames of its own, so the frame put on the stack here is the
    # innermost one. Replacing Interpreter.markTailCall can't show the call, since the compiled code
    # takes its own reference to it when it loads.
    setup_js = """
    const {default: CallStack} = await import("#{import_url("assets/js/erts/call_stack.mjs")}");
    const frame = {};
    CallStack.push(frame);

    Interpreter.defineErlangFunction("differential_test_pausable_js", "f", 1, (_x) =>
      Type.atom(frame.hidden ? "with" : "without"),
    );
    """

    runs =
      assert_module_runs_like_beam_in_modes(
        pausable_binary(),
        tmp_dir,
        [[], [stacktraces?: false]],
        calls: 0,
        args: %{{:f, 1} => [[1]], {:id, 1} => [[1]]},
        known: %{{:f, 1} => "#0"},
        setup_js: setup_js
      )

    assert [
             [{{:f, [1]}, {:ok, 1}, {:ok, :with}}],
             [{{:f, [1]}, {:ok, 1}, {:ok, :without}}]
           ] = Enum.map(runs, & &1.known)
  end

  test "assert_module_runs_like_beam_in_modes/4 checks a mode before it runs the next one", %{
    tmp_dir: tmp_dir
  } do
    # The plain mode gives a different result, and the pausable one crashes node.
    setup_js = """
    #{pausable_setup_js(~s'Type.atom("plain")', "x")}
    if (Erlang_Differential_Test_Pausable["f/1"].entry !== undefined) throw new Error("planted");
    """

    opts = [only: [f: 1], args: %{{:f, 1} => [[1]]}, setup_js: setup_js]
    binary = pausable_binary()

    assert_raise RuntimeError, ~r/planted/, fn ->
      assert_module_runs_like_beam_in_modes(binary, tmp_dir, [[pausable: @pausable_mfas]], opts)
    end

    assert_raise ExUnit.AssertionError, ~r/compiled from bytecode with seed/, fn ->
      assert_module_runs_like_beam_in_modes(
        binary,
        tmp_dir,
        [[], [pausable: @pausable_mfas]],
        opts
      )
    end
  end

  test "assert_module_runs_like_beam_in_modes/4 returns the runs in the order of the modes", %{
    tmp_dir: tmp_dir
  } do
    runs =
      assert_module_runs_like_beam_in_modes(
        pausable_binary(),
        tmp_dir,
        [[], [pausable: @pausable_mfas]],
        calls: 0,
        args: %{{:f, 1} => [[1]], {:id, 1} => [[1]]},
        known: %{{:f, 1} => "#0"},
        setup_js: pausable_setup_js(~s'Type.atom("plain")', ~s'Type.atom("pausable")')
      )

    assert [
             [{{:f, [1]}, {:ok, 1}, {:ok, :plain}}],
             [{{:f, [1]}, {:ok, 1}, {:ok, :pausable}}]
           ] = Enum.map(runs, & &1.known)
  end

  # The module doesn't exist, so running anything first would raise another error.
  test "assert_module_runs_like_beam_in_modes/4 raises on bad modes before it runs anything", %{
    tmp_dir: tmp_dir
  } do
    for {modes, opts, message} <- [
          {[[]], [pausable: :all],
           ":pausable can't be given as an option next to a list of modes"},
          {[[]], [stacktraces?: false],
           ":stacktraces? can't be given as an option next to a list of modes"},
          {[[seed: 1]], [], ~r/unknown keys \[:seed\]/},
          {[], [], "the list of modes can't be empty"}
        ] do
      assert_raise ArgumentError, message, fn ->
        assert_module_runs_like_beam_in_modes(
          :differential_test_absent,
          tmp_dir,
          modes,
          opts
        )
      end
    end
  end
end
