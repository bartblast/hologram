defmodule Hologram.Compiler.Bytecode.ProcessInfoTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode.BeamFile

  @moduletag :tmp_dir

  # Only in pausable mode, since a spawned process doesn't run during a plain call.
  defp assert_waits_like_beam(source, calls, tmp_dir, opts \\ []) do
    binary = compile_erlang(source)
    js_results = run_js(binary, calls, tmp_dir, [{:pausable, :all} | opts])

    assert js_results == run_beam(binary, calls)

    js_results
  end

  test "a process that waits in a receive, before and after it ended", %{tmp_dir: tmp_dir} do
    source = """
    -module(process_info_test_waiting).
    -export([f/1]).
    f(Name) ->
      Parent = self(),
      Child = spawn(fun() ->
        true = register(Name, self()),
        process_flag(trap_exit, true),
        link(Parent),
        Parent ! ready,
        receive stop -> unlink(Parent) after 20000 -> none end
      end),
      receive ready -> ok end,
      Child ! {skipped, 1},
      Child ! {skipped, 2},
      wait_for(Child, {status, waiting}, 5000),
      Items = [registered_name, trap_exit, messages, message_queue_len, status],
      Infos = process_info(Child, Items),
      Linked = process_info(Child, links) =:= {links, [Parent]},
      Child ! stop,
      Ended = wait_for(Child, undefined, 5000),
      {Infos, Linked, Ended}.
    wait_for(_Pid, _Expected, 0) -> timeout;
    wait_for(Pid, Expected, N) ->
      case process_info(Pid, status) of
        Expected -> Expected;
        _Other ->
          receive after 1 -> ok end,
          wait_for(Pid, Expected, N - 1)
      end.
    """

    calls = [{:f, [:process_info_test_waiting]}]

    infos = [
      registered_name: :process_info_test_waiting,
      trap_exit: true,
      messages: [skipped: 1, skipped: 2],
      message_queue_len: 2,
      status: :waiting
    ]

    assert assert_waits_like_beam(source, calls, tmp_dir) == [{:ok, {infos, true, :undefined}}]
  end

  test "the dictionaries and stacktraces of the running and a waiting process", %{
    tmp_dir: tmp_dir
  } do
    source = """
    -module(process_info_test_dictionary).
    -export([f/0]).
    f() ->
      Parent = self(),
      put(a, 1),
      Child = spawn(fun() ->
        put(b, 2),
        Parent ! {seen, process_info(Parent, {dictionary, a})},
        wait(Parent)
      end),
      Seen = receive {seen, Value} -> Value end,
      wait_for(Child, {status, waiting}, 5000),
      Items = [dictionary, {dictionary, b}, {dictionary, a}],
      Infos = process_info(Child, Items),
      {_, ChildTrace} = process_info(Child, current_stacktrace),
      Own = {process_info(self(), {dictionary, a}), own_trace()},
      Child ! stop,
      {Seen, Infos, short(ChildTrace), Own}.
    wait(Parent) ->
      receive stop -> ok after 20000 -> none end,
      Parent ! stopped.
    own_trace() ->
      {_, [Own, Caller | _]} = process_info(self(), current_stacktrace),
      short([Own, Caller]).
    short(Trace) ->
      [{M, F, A, lists:keyfind(line, 1, Location)} || {M, F, A, Location} <- Trace].
    wait_for(_Pid, _Expected, 0) -> timeout;
    wait_for(Pid, Expected, N) ->
      case process_info(Pid, status) of
        Expected -> Expected;
        _Other ->
          receive after 1 -> ok end,
          wait_for(Pid, Expected, N - 1)
      end.
    """

    assert [{:ok, {seen, infos, child_trace, {own_entry, own_trace}}}] =
             assert_waits_like_beam(source, [f: []], tmp_dir, stacktraces: true)

    assert seen == {{:dictionary, :a}, 1}

    assert infos == [
             {:dictionary, [b: 2]},
             {{:dictionary, :b}, 2},
             {{:dictionary, :a}, :undefined}
           ]

    assert [{:process_info_test_dictionary, :wait, 1, _line}] = child_trace
    assert own_entry == {{:dictionary, :a}, 1}

    assert [
             {:process_info_test_dictionary, :own_trace, 0, _own_line},
             {:process_info_test_dictionary, :f, 0, _caller_line}
           ] = own_trace
  end

  # The BEAM file has no line for such a receive, so the BEAM gives the last one before it in the code.
  test "the stacktrace of a process that waits in a receive without a timeout", %{
    tmp_dir: tmp_dir
  } do
    source = """
    -module(process_info_test_no_timeout).
    -export([f/1]).
    f(Name) ->
      Child = spawn(fun() -> {run(Name, [1, 2, 3])} end),
      wait_for(Child, {status, waiting}, 5000),
      {_, Trace} = process_info(Child, current_stacktrace),
      exit(Child, kill),
      [{F, [Line || {line, Line} <- Location]} || {M, F, _, Location} <- Trace, M =:= process_info_test_no_timeout].
    run(after_call, List) -> {after_call(List)};
    run(at_start, List) -> {at_start(List)}.
    after_call([]) -> ok; after_call([_ | T]) -> X = after_call(T), receive go -> {X} end.
    at_start([]) -> receive go -> ok end; at_start([_ | T]) -> {at_start(T)}.
    wait_for(_Pid, _Expected, 0) -> timeout;
    wait_for(Pid, Expected, N) ->
      case process_info(Pid, status) of
        Expected -> Expected;
        _Other ->
          receive after 1 -> ok end,
          wait_for(Pid, Expected, N - 1)
      end.
    """

    assert [
             {:ok,
              [
                {:after_call, [line]},
                {:after_call, [line]},
                {:run, _after_call_run_line},
                {_after_call_fun, _after_call_fun_line}
              ]},
             {:ok,
              [
                {:at_start, [call_line]},
                {:at_start, [call_line]},
                {:run, _at_start_run_line},
                {_at_start_fun, _at_start_fun_line}
              ]}
           ] =
             assert_waits_like_beam(source, [f: [:after_call], f: [:at_start]], tmp_dir,
               stacktraces: true
             )
  end

  # Each kind of call is one that a process can wait in. f/1 gives the initial call and the parent of a
  # process that waits in it, and then the function, the line and the backtrace.
  @calls_source """
  -module(process_info_test_calls).
  -export([f/1, start/1, unrun/0, own/0, own_tail/0, woken/0]).
  f(Kind) ->
    Child = spawn(process_info_test_calls, start, [Kind]),
    wait_for(Child, {status, waiting}, 5000),
    Items = [initial_call, parent, current_function, current_location, current_stacktrace, backtrace],
    [{_, Initial}, {_, Parent}, {_, Function}, {_, Location}, {_, Trace}, {_, Text}] =
      process_info(Child, Items),
    exit(Child, kill),
    {Initial, Parent =:= self(), Function, line(Location), [line(Entry) || Entry <- Trace], Text}.
  start(Kind) -> {run(Kind)}.
  run(in_receive) -> {wait()};
  run(in_tail_called) -> wait();
  run(in_cycle) -> {ping(2)};
  run(in_hibernate) -> {sleep()};
  run(in_tail_hibernate) -> {sleep_tail()};
  run(in_applied_hibernate) -> {apply(id(erlang), hibernate, [])};
  run(in_hibernate_fun) -> {call(fun erlang:hibernate/0)};
  run(in_hibernate3) -> {erlang:hibernate(process_info_test_calls, woken, [])}.
  wait() -> receive stop -> ok after 20000 -> none end.
  ping(N) -> {pong(N)}.
  pong(0) -> receive stop -> ok after 20000 -> none end;
  pong(N) -> {ping(N - 1)}.
  sleep() -> {erlang:hibernate()}.
  sleep_tail() -> erlang:hibernate().
  call(Fun) -> {Fun()}.
  woken() -> ok.
  id(X) -> X.
  unrun() ->
    Items = [current_function, current_location, current_stacktrace, backtrace],
    [process_info(Pid, Items) || Pid <- [spawn(process_info_test_calls, start, [none]), spawn(fun woken/0)]].
  own() ->
    {_, Function} = process_info(self(), current_function),
    {_, Location} = process_info(self(), current_location),
    {Function, line(Location), {own_tail()}}.
  own_tail() -> process_info(self(), current_function).
  line({M, F, A, Location}) -> {M, F, A, lists:keyfind(line, 1, Location)}.
  wait_for(_Pid, _Expected, 0) -> timeout;
  wait_for(Pid, Expected, N) ->
    case process_info(Pid, status) of
      Expected -> Expected;
      _Other ->
        receive after 1 -> ok end,
        wait_for(Pid, Expected, N - 1)
    end.
  """

  @wait_kinds [
    :in_receive,
    :in_tail_called,
    :in_cycle,
    :in_hibernate,
    :in_tail_hibernate,
    :in_applied_hibernate,
    :in_hibernate_fun,
    :in_hibernate3
  ]

  # The functions that the backtrace names, without the addresses and values the client leaves out and
  # the line that the BEAM has for the end of the process.
  defp backtrace_functions(text) do
    ~r/^(?:Program counter:|.*Return addr) .*?\((\w+:\w+\/\d+)/m
    |> Regex.scan(text, capture: :all_but_first)
    |> List.flatten()
  end

  defp erlang_beam_file(functions) do
    {:erlang, binary, _file} = :code.get_object_code(:erlang)
    beam_file = BeamFile.read(binary)

    %{
      beam_file
      | functions: Enum.filter(beam_file.functions, &({&1.name, &1.arity} in functions))
    }
  end

  defp run_waiting(stacktraces?, tmp_dir) do
    binary = compile_erlang(@calls_source)
    calls = Enum.map(@wait_kinds, &{:f, [&1]})

    js_results =
      run_js(binary, calls, tmp_dir,
        other_modules: [erlang_beam_file(hibernate: 0)],
        pausable: :all,
        stacktraces: stacktraces?,
        stacktraces?: stacktraces?
      )

    [js_results, run_beam(binary, calls)]
    |> Enum.zip_with(fn [{:ok, js}, {:ok, beam}] -> {js, beam} end)
    |> Enum.zip(@wait_kinds)
  end

  test "the calls a waiting process is in", %{tmp_dir: tmp_dir} do
    for {{js, beam}, kind} <- run_waiting(true, tmp_dir) do
      {js_text, js_info} = pop_last(js)
      {beam_text, beam_info} = pop_last(beam)

      assert {kind, js_info} == {kind, beam_info}
      assert {kind, backtrace_functions(js_text)} == {kind, backtrace_functions(beam_text)}

      # The BEAM doesn't name the function of a process that waits in hibernate/3.
      assert {kind, backtrace_functions(js_text) == []} == {kind, kind == :in_hibernate3}
    end
  end

  # The BEAM always has the lines and the stacktrace.
  test "the calls a waiting process is in, with client stacktraces off", %{tmp_dir: tmp_dir} do
    for {{js, beam}, kind} <- run_waiting(false, tmp_dir) do
      {initial, parent?, function, location, trace, js_text} = js
      {beam_text, beam_info} = pop_last(beam)

      assert {kind, initial} == {kind, elem(beam_info, 0)}
      assert parent?
      assert {kind, function} == {kind, elem(beam_info, 2)}
      assert location == Tuple.insert_at(function, 3, false)
      assert trace == []
      assert {kind, backtrace_functions(js_text)} == {kind, backtrace_functions(beam_text)}
    end
  end

  # On the BEAM the processes can run before they're asked about, so the results are written out. They
  # are the ones of OTP 29.2 and 28.5 for processes that didn't.
  test "a process that hasn't run yet", %{tmp_dir: tmp_dir} do
    results = run_js(compile_erlang(@calls_source), [unrun: []], tmp_dir, pausable: :all)

    assert [{:ok, [spawned_mfa, spawned_fun]}] = results

    assert spawned_mfa == [
             current_function: {:process_info_test_calls, :start, 1},
             current_location: {:process_info_test_calls, :start, 1, []},
             current_stacktrace: [],
             backtrace: "Program counter: (process_info_test_calls:start/1)\n"
           ]

    assert spawned_fun == [
             current_function: {:erlang, :apply, 2},
             current_location: {:erlang, :apply, 2, []},
             current_stacktrace: [],
             backtrace: "Program counter: (erlang:apply/2)\n"
           ]
  end

  # The process is asked about between its turns, which only the client has the same way each time. So the
  # results are written out. They are the ones of OTP 27, 28 and 29 for a process that waits for its turn.
  # erlang is an argument of an exported function, so that erlc can't turn the applies into plain calls.
  test "a process that yielded", %{tmp_dir: tmp_dir} do
    source = """
    -module(process_info_test_yield).
    -export([f/1, start/2]).
    f(Kind) ->
      Child = spawn(process_info_test_yield, start, [Kind, erlang]),
      erlang:yield(),
      [{_, Function}, {_, Text}, {_, Status}] =
        process_info(Child, [current_function, backtrace, status]),
      {Function, Text, Status}.
    start(Kind, Module) -> {run(Kind, Module)}.
    run(call, _Module) -> {erlang:yield()};
    run(tail_call, _Module) -> erlang:yield();
    run(fun_call, _Module) -> {call(fun erlang:yield/0)};
    run(fun_tail_call, _Module) -> {call_tail(fun erlang:yield/0)};
    run(apply, Module) -> {call_apply(Module)};
    run(tail_apply, Module) -> {call_tail_apply(Module)}.
    call(Fun) -> {Fun()}.
    call_tail(Fun) -> Fun().
    call_apply(Module) -> {apply(Module, yield, [])}.
    call_tail_apply(Module) -> apply(Module, yield, []).
    """

    run = "process_info_test_yield:run/2"
    start = "process_info_test_yield:start/2"

    expected = [
      call: {{:process_info_test_yield, :run, 2}, [run, start]},
      tail_call: {{:process_info_test_yield, :run, 2}, [run, start]},
      fun_call:
        {{:erlang, :yield, 0}, ["erlang:yield/0", "process_info_test_yield:call/1", run, start]},
      fun_tail_call: {{:erlang, :yield, 0}, ["erlang:yield/0", run, start]},
      apply:
        {{:erlang, :yield, 0},
         ["erlang:yield/0", "process_info_test_yield:call_apply/1", run, start]},
      tail_apply: {{:erlang, :yield, 0}, ["erlang:yield/0", run, start]}
    ]

    calls = Enum.map(expected, fn {kind, _result} -> {:f, [kind]} end)

    for stacktraces? <- [true, false] do
      results =
        run_js(compile_erlang(source), calls, tmp_dir,
          pausable: :all,
          stacktraces: stacktraces?,
          stacktraces?: stacktraces?
        )

      for {call_result, {kind, result}} <- Enum.zip(results, expected) do
        assert {:ok, {function, text, status}} = call_result

        assert {stacktraces?, kind, {function, backtrace_functions(text)}} ==
                 {stacktraces?, kind, result}

        assert status == :runnable
      end
    end
  end

  test "the function that the running process is in", %{tmp_dir: tmp_dir} do
    assert [{:ok, {function, _location, {tail_info}}}] =
             assert_waits_like_beam(@calls_source, [own: []], tmp_dir, stacktraces: true)

    assert function == {:process_info_test_calls, :own, 0}
    assert tail_info == {:current_function, {:process_info_test_calls, :own_tail, 0}}
  end

  # Returns {the last element, the tuple without it}.
  defp pop_last(tuple) do
    index = tuple_size(tuple) - 1
    {elem(tuple, index), Tuple.delete_at(tuple, index)}
  end
end
