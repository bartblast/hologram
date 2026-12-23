defmodule Hologram.Compiler.Bytecode.ProcessInfoTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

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
end
