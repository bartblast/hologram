defmodule Hologram.Compiler.Bytecode.SuspendedProcessesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode.BeamFile

  @moduletag :tmp_dir

  @otp_release String.to_integer(System.otp_release())

  # Erlang functions the sources below share:
  # - idle() makes a process that does nothing until it gets stop
  # - dead() gives the PID of a process that has ended
  # - reporter(Fun) makes a process that sends the caller the result of Fun and the time it got it
  # - suspender(Pid, Fun) makes a process that suspends Pid, and runs Fun once it gets go
  # - call(Fun) gives the error reason when Fun fails
  # - resumes(Pid) takes the caller's suspends of Pid away and gives how many there were
  # - next(Time) gives the next message, or none when none comes in that time
  # - now_ms() gives the time in milliseconds
  @helpers """
  idle() ->
    spawn(fun() -> receive stop -> ok end end).
  dead() ->
    Pid = spawn(fun() -> ok end),
    Ref = monitor(process, Pid),
    receive {'DOWN', Ref, process, Pid, _Reason} -> Pid end.
  reporter(Fun) ->
    Parent = self(),
    Pid = spawn(fun() -> Result = Fun(), Parent ! {Result, now_ms()} end),
    wait_for(Pid, waiting),
    Pid.
  suspender(Pid, Fun) ->
    Parent = self(),
    Suspender = spawn(fun() ->
      erlang:suspend_process(Pid),
      Parent ! suspended,
      receive go -> Fun() end
    end),
    receive suspended -> Suspender end.
  call(Fun) ->
    try Fun() catch error:Reason -> Reason end.
  resumes(Pid) ->
    case call(fun() -> erlang:resume_process(Pid) end) of
      true -> 1 + resumes(Pid);
      badarg -> 0
    end.
  next(Time) ->
    receive Message -> Message after Time -> none end.
  sleep(Time) ->
    receive after Time -> ok end.
  now_ms() ->
    erlang:monotonic_time(millisecond).
  status(Pid) ->
    case process_info(Pid, status) of
      {status, Status} -> Status;
      undefined -> undefined
    end.
  wait_for(Pid, Status) ->
    wait_for(Pid, Status, 5000).
  wait_for(_Pid, _Status, 0) ->
    timeout;
  wait_for(Pid, Status, N) ->
    case status(Pid) of
      Status -> Status;
      _Other -> sleep(1), wait_for(Pid, Status, N - 1)
    end.
  """

  # Only the functions the calls run, so they don't replace the hand ports of the others.
  setup_all do
    {:erlang, binary, _file} = :code.get_object_code(:erlang)
    beam_file = BeamFile.read(binary)

    functions =
      Enum.filter(
        beam_file.functions,
        &({&1.name, &1.arity} in [
            badarg_with_cause: 2,
            error_with_info: 2,
            suspend_process: 1,
            suspend_process: 2
          ])
      )

    [erlang_beam_file: %{beam_file | functions: functions}]
  end

  defp source(module, exports, functions) do
    """
    -module(#{module}).
    -compile([nowarn_unused_function]).
    -export([#{exports}]).
    #{functions}
    #{@helpers}
    """
  end

  # Only in pausable mode, since a spawned process doesn't run during a plain call. An OTP earlier than
  # the given one behaves differently, so there only the client's results are checked.
  defp assert_runs_as(source, calls_with_results, context, from_otp \\ 0) do
    {calls, results} = Enum.unzip(calls_with_results)
    binary = compile_erlang(source)

    assert run_js(binary, calls, context.tmp_dir,
             other_modules: [context.erlang_beam_file],
             pausable: :all
           ) == results

    if @otp_release >= from_otp do
      assert run_beam(binary, calls) == results
    end
  end

  describe "suspend_process/1,2" do
    test "each kind of process and option", context do
      # The wait is for the reply, which on the BEAM can come after the call returned.
      source =
        source(:suspended_test_options, "f/3", """
        f(Kind, Options, Wait) ->
          Pid = target(Kind),
          Result = call(fun() -> suspend(Pid, Options) end),
          {Result, next(Wait), resumes(Pid)}.
        suspend(Pid, none) -> erlang:suspend_process(Pid);
        suspend(Pid, Options) -> erlang:suspend_process(Pid, Options).
        target(idle) -> idle();
        target(suspended) -> Pid = idle(), erlang:suspend_process(Pid), Pid;
        target(suspended_by_other) -> Pid = idle(), suspender(Pid, fun() -> ok end), Pid;
        target(dead) -> dead();
        target(self) -> self();
        target(remote) -> binary_to_term(<<131, 88, 119, 6, "a@host", 5:32, 0:32, 7:32>>);
        target(Term) -> Term.
        """)

      tagged = {:asynchronous, {:t, 1}}
      suspended = {{:t, 1}, :suspended}
      badarg = {{:t, 1}, :badarg}

      replies =
        for {kind, options, result, reply, count} <- [
              {:idle, :none, true, :none, 1},
              {:idle, [], true, :none, 1},
              {:idle, [:asynchronous], true, :none, 1},
              {:idle, [tagged], true, suspended, 1},
              {:idle, [{:asynchronous, :a}, tagged], true, suspended, 1},
              {:idle, [:unless_suspending], true, :none, 1},
              {:idle, [:unless_suspending, tagged], true, suspended, 1},
              {:suspended, :none, true, :none, 2},
              {:suspended, [], true, :none, 2},
              {:suspended, [:asynchronous], true, :none, 2},
              {:suspended, [tagged], true, suspended, 2},
              {:suspended, [:unless_suspending], false, :none, 1},
              {:suspended, [:asynchronous, :unless_suspending], false, :none, 1},
              {:suspended, [tagged, :unless_suspending], false, suspended, 1},
              {:suspended_by_other, [], true, :none, 1},
              {:suspended_by_other, [:unless_suspending], true, :none, 1},
              {:dead, :none, :badarg, :none, 0},
              {:dead, [], :badarg, :none, 0},
              {:dead, [:unless_suspending], :badarg, :none, 0},
              {:dead, [:asynchronous], true, :none, 0},
              {:dead, [tagged], true, badarg, 0},
              {:dead, [tagged, :unless_suspending], true, badarg, 0}
            ] do
          wait = if reply == :none, do: 20, else: 5_000

          {{:f, [kind, options, wait]}, {:ok, {result, reply, count}}}
        end

      errors =
        for kind <- [:self, :remote, :a],
            options <- [:none, [], [:asynchronous], [tagged], [:a]],
            do: {{:f, [kind, options, 20]}, {:ok, {:badarg, :none, 0}}}

      bad_options =
        for kind <- [:idle, :dead],
            options <- [:a, [:a], [tagged, :a], [:asynchronous | :a], [unless_suspending: true]],
            do: {{:f, [kind, options, 20]}, {:ok, {:badarg, :none, 0}}}

      assert_runs_as(source, replies ++ errors ++ bad_options, context)
    end

    test "messages wait until the last suspend ends", context do
      source =
        source(:suspended_test_counts, "f/1", """
        f(Count) ->
          Pid = reporter(fun() -> receive {b, X} -> receive {a, Y} -> {X, Y} end end end),
          suspend(Pid, Count),
          Pid ! {a, 1},
          Pid ! {b, 2},
          Early = resume(Pid, Count - 1),
          erlang:resume_process(Pid),
          {Result, _Time} = next(5000),
          {Early, Result, resumes(Pid)}.
        suspend(_Pid, 0) -> ok;
        suspend(Pid, Count) -> erlang:suspend_process(Pid), suspend(Pid, Count - 1).
        resume(Pid, 0) -> {next(20), status(Pid)};
        resume(Pid, Count) ->
          erlang:resume_process(Pid),
          {none, suspended} = {next(20), status(Pid)},
          resume(Pid, Count - 1).
        """)

      assert_runs_as(
        source,
        for(count <- 1..3, do: {{:f, [count]}, {:ok, {{:none, :suspended}, {2, 1}, 0}}}),
        context
      )
    end

    test "a process that several processes suspend runs once all of them resumed it", context do
      source =
        source(:suspended_test_several, "f/1", """
        f(First) ->
          Parent = self(),
          Pid = reporter(fun() -> receive go -> done end end),
          Other = suspender(Pid, fun() ->
            erlang:resume_process(Pid),
            Parent ! resumed,
            receive stop -> ok end
          end),
          erlang:suspend_process(Pid),
          Pid ! go,
          resume(First, Pid, Other),
          Early = {next(20), status(Pid)},
          resume(second(First), Pid, Other),
          {Result, _Time} = next(5000),
          Other ! stop,
          {Early, Result}.
        second(caller) -> other;
        second(other) -> caller.
        resume(caller, Pid, _Other) -> erlang:resume_process(Pid);
        resume(other, _Pid, Other) -> Other ! go, receive resumed -> ok end.
        """)

      assert_runs_as(
        source,
        for(first <- [:caller, :other], do: {{:f, [first]}, {:ok, {{:none, :suspended}, :done}}}),
        context
      )
    end

    test "the suspends of a process end with it", context do
      source =
        source(:suspended_test_suspender_ends, "f/1", """
        f(How) ->
          Pid = reporter(fun() -> receive go -> done end end),
          Suspender = suspender(Pid, fun() ->
            erlang:suspend_process(Pid),
            finish(How)
          end),
          Pid ! go,
          Early = {next(20), status(Pid)},
          end_suspender(How, Suspender),
          {Result, _Time} = next(5000),
          {Early, Result}.
        finish(return) -> ok;
        finish(exit) -> exit(boom).
        end_suspender(kill, Suspender) -> exit(Suspender, kill);
        end_suspender(_How, Suspender) -> Suspender ! go.
        """)

      assert_runs_as(
        source,
        for(
          how <- [:return, :exit, :kill],
          do: {{:f, [how]}, {:ok, {{:none, :suspended}, :done}}}
        ),
        context
      )
    end

    test "exit signals to a suspended process", context do
      source =
        source(:suspended_test_exit_signals, "ends/1, trapped/0", """
        ends(Reason) ->
          Pid = idle(),
          Ref = monitor(process, Pid),
          erlang:suspend_process(Pid),
          exit(Pid, Reason),
          {'DOWN', Ref, process, Pid, Got} = next(5000),
          {Got, call(fun() -> erlang:resume_process(Pid) end)}.
        trapped() ->
          Pid = reporter(fun() ->
            process_flag(trap_exit, true),
            receive {'EXIT', _, Reason} -> Reason end
          end),
          erlang:suspend_process(Pid),
          exit(Pid, boom),
          Early = {next(20), status(Pid)},
          erlang:resume_process(Pid),
          {Result, _Time} = next(5000),
          {Early, Result}.
        """)

      assert_runs_as(
        source,
        [
          {{:ends, [:boom]}, {:ok, {:boom, :badarg}}},
          {{:ends, [:kill]}, {:ok, {:killed, :badarg}}},
          {{:trapped, []}, {:ok, {{:none, :suspended}, :boom}}}
        ],
        context
      )
    end

    # The BEAM runs the same calls with all processes on its one node.
    test "processes of another thread", context do
      source =
        source(
          :suspended_test_other_thread,
          "close/0, dead/2, nested/1, pending/1, suspender_ends/1, target_ends/1",
          """
          close() -> bytecode_runner_js:close_other_thread().
          nested(Runtime) ->
            Pid = reporter_on(Runtime, fun() -> receive go -> done end end),
            true = erlang:suspend_process(Pid),
            true = erlang:suspend_process(Pid),
            false = erlang:suspend_process(Pid, [unless_suspending]),
            true = erlang:suspend_process(Pid, [{asynchronous, t}]),
            Reply = next(5000),
            Pid ! go,
            true = erlang:resume_process(Pid),
            true = erlang:resume_process(Pid),
            Early = {next(20), status(Pid)},
            true = erlang:resume_process(Pid),
            {Result, _Time} = next(5000),
            {Reply, Early, Result, resumes(Pid), next(0)}.
          dead(Runtime, Options) ->
            Pid = reporter_on(Runtime, fun() -> ok end),
            Ref = monitor(process, Pid),
            receive {ok, _Time} -> ok end,
            receive {'DOWN', Ref, process, Pid, _Reason} -> ok end,
            Result = call(fun() -> erlang:suspend_process(Pid, Options) end),
            Reply = case Options of
              [{asynchronous, _} | _] -> next(5000);
              _ -> next(20)
            end,
            {Result, Reply, resumes(Pid)}.
          pending(Runtime) ->
            Pid = reporter_on(Runtime, fun() -> receive go -> done end end),
            true = erlang:suspend_process(Pid, [{asynchronous, t1}]),
            false = erlang:suspend_process(Pid, [unless_suspending]),
            false = erlang:suspend_process(Pid, [unless_suspending, {asynchronous, t2}]),
            true = erlang:resume_process(Pid),
            Replies = [receive {t1, R1} -> R1 end, receive {t2, R2} -> R2 end],
            Pid ! go,
            {Result, _Time} = next(5000),
            {Replies, Result, resumes(Pid), next(0)}.
          suspender_ends(Runtime) ->
            Pid = reporter_on(Runtime, fun() -> receive go -> done end end),
            Suspender = suspender(Pid, fun() -> ok end),
            Pid ! go,
            Early = {next(20), status(Pid), resumes(Pid)},
            Suspender ! go,
            {Result, _Time} = next(5000),
            {Early, Result}.
          target_ends(Runtime) ->
            Pid = reporter_on(Runtime, fun() -> receive go -> done end end),
            Ref = monitor(process, Pid),
            erlang:suspend_process(Pid),
            exit(Pid, kill),
            {'DOWN', Ref, process, Pid, Reason} = next(5000),
            {Reason, resumes(Pid), next(0)}.
          reporter_on(Runtime, Fun) ->
            case Runtime of
              beam -> ok;
              js -> bytecode_runner_js:pick_other_thread()
            end,
            Parent = self(),
            spawn(fun() -> Result = Fun(), Parent ! {Result, now_ms()} end).
          """
        )

      binary = compile_erlang(source)

      option_lists = [
        [],
        [:unless_suspending],
        [:asynchronous],
        [{:asynchronous, :t}],
        [{:asynchronous, :t}, :unless_suspending]
      ]

      calls_for = fn runtime ->
        dead_calls = for options <- option_lists, do: {:dead, [runtime, options]}

        [
          {:nested, [runtime]},
          {:pending, [runtime]},
          {:suspender_ends, [runtime]},
          {:target_ends, [runtime]}
        ] ++
          dead_calls
      end

      expected = [
        {:ok, {{:t, :suspended}, {:none, :suspended}, :done, 0, :none}},
        {:ok, {[:suspended, :suspended], :done, 0, :none}},
        {:ok, {{:none, :suspended, 0}, :done}},
        {:ok, {:killed, 0, :none}},
        {:ok, {:badarg, :none, 0}},
        {:ok, {:badarg, :none, 0}},
        {:ok, {true, :none, 0}},
        {:ok, {true, {:t, :badarg}, 0}},
        {:ok, {true, {:t, :badarg}, 0}}
      ]

      assert run_beam(binary, calls_for.(:beam)) == expected

      thread_calls = calls_for.(:js)
      js_calls = Enum.concat(thread_calls, close: [])

      js_results =
        run_js(binary, js_calls, context.tmp_dir,
          other_modules: [context.erlang_beam_file],
          pausable: :all,
          setup_js: other_thread_js()
        )

      assert js_results == Enum.concat(expected, ok: :ok)
    end
  end

  describe "process_info/2" do
    test "the status of a process that waits or is ready to run", context do
      source =
        source(:suspended_test_status, "waiting/0, ready/0", """
        waiting() ->
          Pid = idle(),
          Before = wait_for(Pid, waiting),
          erlang:suspend_process(Pid),
          Suspended = status(Pid),
          Pid ! a,
          WithMessage = status(Pid),
          erlang:resume_process(Pid),
          After = wait_for(Pid, waiting),
          Pid ! stop,
          {Before, Suspended, WithMessage, After, wait_for(Pid, undefined)}.
        ready() ->
          Pid = spawn(fun() -> receive after 0 -> ok end, receive stop -> ok end end),
          erlang:suspend_process(Pid),
          Suspended = status(Pid),
          erlang:resume_process(Pid),
          After = wait_for(Pid, waiting),
          Pid ! stop,
          {Suspended, After}.
        """)

      assert_runs_as(
        source,
        [
          {{:waiting, []}, {:ok, {:waiting, :suspended, :suspended, :waiting, :undefined}}},
          {{:ready, []}, {:ok, {:suspended, :waiting}}}
        ],
        context
      )
    end
  end

  # The clock is read in whole milliseconds on both sides of a wait, so a wait can look a bit shorter
  # than it was. The checks allow for that with a slack of 5 ms.
  describe "receive timeouts" do
    test "stop counting while the process is suspended", context do
      source =
        source(:suspended_test_receive_timeout, "f/2", """
        f(Time, Message) ->
          Start = now_ms(),
          Pid = reporter(fun() -> receive go -> got after Time -> timeout end end),
          erlang:suspend_process(Pid),
          Suspended = now_ms(),
          Pid ! Message,
          Early = next(Time + 100),
          Resumed = now_ms(),
          erlang:resume_process(Pid),
          {Result, End} = next(5000),
          IsWholeTime = End - Start >= Time + Resumed - Suspended - 5,
          {Early, Result, Result =:= got orelse IsWholeTime}.
        """)

      # The process gets the message that matches, although its time had long passed without the suspend.
      assert_runs_as(
        source,
        [
          {{:f, [300, :other]}, {:ok, {:none, :timeout, true}}},
          {{:f, [300, :go]}, {:ok, {:none, :got, true}}}
        ],
        context,
        28
      )
    end
  end

  describe "message timers" do
    test "made with the PID stop while the process is suspended", context do
      source =
        source(:suspended_test_timer_paused, "f/2", """
        f(Time, Count) ->
          Pid = reporter(fun() -> receive a -> receive b -> done end end end),
          Start = now_ms(),
          erlang:send_after(Time, Pid, a),
          erlang:send_after(Time + 50, Pid, b),
          pause(Pid, Time, Start, Count, 0).
        pause(_Pid, Time, Start, 0, Paused) ->
          {Result, End} = next(5000),
          {Result, End - Start >= Time + 50 + Paused - 5};
        pause(Pid, Time, Start, Count, Paused) ->
          erlang:suspend_process(Pid),
          Suspended = now_ms(),
          none = next(Time + 100),
          {messages, []} = process_info(Pid, messages),
          Resumed = now_ms(),
          erlang:resume_process(Pid),
          pause(Pid, Time, Start, Count - 1, Paused + Resumed - Suspended).
        """)

      assert_runs_as(
        source,
        for(count <- [1, 2], do: {{:f, [300, count]}, {:ok, {:done, true}}}),
        context,
        29
      )
    end

    test "set while the process is suspended start at the resume", context do
      source =
        source(:suspended_test_timer_set, "f/2", """
        f(How, Time) ->
          Pid = reporter(fun() -> receive a -> done end end),
          erlang:suspend_process(Pid),
          Left = set(How, Time, Pid),
          Early = {next(Time + 50), process_info(Pid, messages)},
          Resumed = now_ms(),
          erlang:resume_process(Pid),
          {Result, End} = next(5000),
          {Early, Result, End - Resumed >= Left - 5}.
        set(relative, Time, Pid) ->
          erlang:send_after(Time, Pid, a),
          Time;
        set(absolute, Time, Pid) ->
          At = now_ms() + Time,
          erlang:send_after(At, Pid, a, [{abs, true}]),
          At - now_ms().
        """)

      result = {:ok, {{:none, {:messages, []}}, :done, true}}

      assert_runs_as(
        source,
        for(how <- [:relative, :absolute], time <- [0, 100], do: {{:f, [how, time]}, result}),
        context,
        29
      )
    end

    test "made with a registered name go on while the process is suspended", context do
      source =
        source(:suspended_test_timer_name, "f/1", """
        f(Name) ->
          Pid = reporter(fun() -> receive a -> done end end),
          register(Name, Pid),
          erlang:send_after(20, Name, a),
          erlang:suspend_process(Pid),
          Early = {next(0), wait_for_message(Pid, 5000)},
          erlang:resume_process(Pid),
          {Result, _Time} = next(5000),
          {Early, Result}.
        wait_for_message(_Pid, 0) ->
          none;
        wait_for_message(Pid, N) ->
          case process_info(Pid, messages) of
            {messages, []} -> sleep(1), wait_for_message(Pid, N - 1);
            {messages, Messages} -> Messages
          end.
        """)

      assert_runs_as(
        source,
        [{{:f, [:suspended_test_timer_name]}, {:ok, {{:none, [:a]}, :done}}}],
        context
      )
    end
  end
end
