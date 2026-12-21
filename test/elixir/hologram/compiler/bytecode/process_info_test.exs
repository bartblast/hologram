defmodule Hologram.Compiler.Bytecode.ProcessInfoTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # Only in pausable mode, since a spawned process doesn't run during a plain call.
  defp assert_waits_like_beam(source, calls, tmp_dir) do
    binary = compile_erlang(source)
    js_results = run_js(binary, calls, tmp_dir, pausable: :all)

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
end
