defmodule Hologram.Compiler.Bytecode.ProcessesIteratorTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode.BeamFile

  @moduletag :tmp_dir

  # Erlang functions the sources below share:
  # - idle() makes a process that does nothing until it gets stop
  # - idle(N) makes N of them
  # - stop(Pids) ends the processes and waits until they have ended
  # - pids(Iterator) gives the PIDs that are left in the iterator
  # - count(Pid, Pids) gives how many times the PID is in the list
  @helpers """
  idle() ->
    spawn(fun() -> receive stop -> ok end end).
  idle(0) ->
    [];
  idle(N) ->
    [idle() | idle(N - 1)].
  stop(Pids) ->
    Refs = [monitor(process, Pid) || Pid <- Pids],
    [Pid ! stop || Pid <- Pids],
    [receive {'DOWN', Ref, process, _Pid, _Reason} -> ok end || Ref <- Refs],
    ok.
  pids(Iterator) ->
    case erlang:processes_next(Iterator) of
      {Pid, Next} -> [Pid | pids(Next)];
      none -> []
    end.
  count(Pid, Pids) ->
    length([Other || Other <- Pids, Other =:= Pid]).
  """

  # Only the functions the calls run, so they don't replace the hand ports of the others.
  setup_all do
    {:erlang, binary, _file} = :code.get_object_code(:erlang)
    beam_file = BeamFile.read(binary)

    functions =
      Enum.filter(
        beam_file.functions,
        &({&1.name, &1.arity} in [
            badarg_with_info: 1,
            error_with_info: 2,
            processes_iterator: 0,
            processes_next: 1
          ])
      )

    [erlang_beam_file: %{beam_file | functions: functions}]
  end

  # Only in pausable mode, since a spawned process doesn't run during a plain call.
  defp assert_runs_as(module, functions, result, context) do
    binary =
      compile_erlang("""
      -module(#{module}).
      -compile([nowarn_unused_function]).
      -export([f/0]).
      #{functions}
      #{@helpers}
      """)

    calls = [{:f, []}]

    assert run_js(binary, calls, context.tmp_dir,
             other_modules: [context.erlang_beam_file],
             pausable: :all
           ) == [{:ok, result}]

    assert run_beam(binary, calls) == [{:ok, result}]
  end

  test "gives the process that asks and each waiting one once", context do
    functions = """
    f() ->
      Idle = idle(3),
      Pids = pids(erlang:processes_iterator()),
      stop(Idle),
      [count(Pid, Pids) || Pid <- [self() | Idle]].
    """

    assert_runs_as(:processes_iterator_test_live, functions, [1, 1, 1, 1], context)
  end

  test "leaves out a process that ended before the iteration", context do
    functions = """
    f() ->
      [Ended, Live] = Idle = idle(2),
      stop([Ended]),
      Pids = pids(erlang:processes_iterator()),
      stop([Live]),
      [count(Pid, Pids) || Pid <- Idle].
    """

    assert_runs_as(:processes_iterator_test_ended, functions, [0, 1], context)
  end

  test "gives a process that lives the whole time while others start and end", context do
    functions = """
    f() ->
      Before = idle(3),
      [Live] = idle(1),
      {First, Iterator} = erlang:processes_next(erlang:processes_iterator()),
      stop(Before),
      During = idle(3),
      Pids = [First | pids(Iterator)],
      stop([Live | During]),
      [count(Pid, Pids) || Pid <- [self(), Live]].
    """

    assert_runs_as(:processes_iterator_test_changes, functions, [1, 1], context)
  end

  test "gives the same processes as processes/0", context do
    functions = """
    f() ->
      [Ended | Live] = Idle = idle(3),
      stop([Ended]),
      Iterated = pids(erlang:processes_iterator()),
      Listed = processes(),
      stop(Live),
      [{count(Pid, Iterated), count(Pid, Listed)} || Pid <- [self() | Idle]].
    """

    assert_runs_as(
      :processes_iterator_test_same,
      functions,
      [{1, 1}, {0, 0}, {1, 1}, {1, 1}],
      context
    )
  end
end
