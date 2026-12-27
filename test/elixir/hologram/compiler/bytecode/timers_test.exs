defmodule Hologram.Compiler.Bytecode.TimersTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # The time of the timers that mustn't fire while a test runs.
  @long_time 60_000

  # OTP's own :timer, compiled from its BEAM file.
  defp assert_runs_with_timer_like_beam(source, calls, tmp_dir) do
    {:timer, binary, _file} = :code.get_object_code(:timer)

    assert_runs_like_beam(source, calls, tmp_dir, other_modules: [binary])
  end

  describe ":timer" do
    test "send_after/2 sets a timer that cancel/1 stops", %{tmp_dir: tmp_dir} do
      source = """
      -module(timers_test_send_after).
      -export([f/1]).
      f(T) ->
        {ok, {send_local, Ref} = TRef} = timer:send_after(T, msg),
        Left = erlang:read_timer(Ref),
        First = timer:cancel(TRef),
        Gone = erlang:read_timer(Ref),
        Second = timer:cancel(TRef),
        {is_integer(Left) andalso Left > 0 andalso Left =< T, First, Gone, Second}.
      """

      calls = [{:f, [@long_time]}]

      assert run_beam(compile_erlang(source), calls) ==
               [{:ok, {true, {:ok, :cancel}, false, {:ok, :cancel}}}]

      assert_runs_with_timer_like_beam(source, calls, tmp_dir)
    end

    test "send_after/2,3 with a time of 0 sends the message at once", %{tmp_dir: tmp_dir} do
      source = """
      -module(timers_test_send_after_zero).
      -export([to_pid/0, to_self/0]).
      to_pid() -> result(timer:send_after(0, self(), msg)).
      to_self() -> result(timer:send_after(0, msg)).
      result({ok, {instant, Ref} = TRef}) ->
        Received = receive M -> M after 0 -> none end,
        {is_reference(Ref), Received, timer:cancel(TRef)}.
      """

      calls = [{:to_pid, []}, {:to_self, []}]

      assert run_beam(compile_erlang(source), calls) ==
               [{:ok, {true, :msg, {:ok, :cancel}}}, {:ok, {true, :msg, {:ok, :cancel}}}]

      assert_runs_with_timer_like_beam(source, calls, tmp_dir)
    end

    test "send_after/2 with a bad time", %{tmp_dir: tmp_dir} do
      source = """
      -module(timers_test_send_after_bad_time).
      -export([f/1]).
      f(T) -> timer:send_after(T, msg).
      """

      calls = Enum.map([-1, 1.5, :abc], &{:f, [&1]})

      assert run_beam(compile_erlang(source), calls) ==
               Enum.map(calls, fn _call -> {:ok, {:error, :badarg}} end)

      assert_runs_with_timer_like_beam(source, calls, tmp_dir)
    end

    test "cancel/1 of a timer set by erlang:send_after/3", %{tmp_dir: tmp_dir} do
      source = """
      -module(timers_test_cancel_send_local).
      -export([f/1]).
      f(T) ->
        Ref = erlang:send_after(T, self(), msg),
        Result = timer:cancel({send_local, Ref}),
        {Result, erlang:read_timer(Ref)}.
      """

      calls = [{:f, [@long_time]}]

      assert run_beam(compile_erlang(source), calls) == [{:ok, {{:ok, :cancel}, false}}]
      assert_runs_with_timer_like_beam(source, calls, tmp_dir)
    end

    test "cancel/1 of something that isn't a timer", %{tmp_dir: tmp_dir} do
      source = """
      -module(timers_test_cancel_bad).
      -export([f/1]).
      f(TRef) -> timer:cancel(TRef).
      """

      calls = Enum.map([:abc, {:send_local, :abc}, {:instant, 1}], &{:f, [&1]})

      assert run_beam(compile_erlang(source), calls) ==
               Enum.map(calls, fn _call -> {:ok, {:error, :badarg}} end)

      assert_runs_with_timer_like_beam(source, calls, tmp_dir)
    end

    test "sleep/1 with a time of 0 keeps the messages", %{tmp_dir: tmp_dir} do
      source = """
      -module(timers_test_sleep).
      -export([f/0]).
      f() ->
        self() ! msg,
        Result = timer:sleep(0),
        {Result, receive M -> M after 0 -> none end}.
      """

      assert run_beam(compile_erlang(source), [{:f, []}]) == [{:ok, {:ok, :msg}}]
      assert_runs_with_timer_like_beam(source, [{:f, []}], tmp_dir)
    end
  end

  describe "waiting in pausable mode" do
    # The other messages that arrive meanwhile don't end the sleep, and stay in the mailbox.
    defp sleep_source(module, sleep) do
      """
      -module(#{module}).
      -export([f/1]).
      f(T) ->
        erlang:send_after(1, self(), msg),
        Start = erlang:monotonic_time(millisecond),
        Result = #{sleep}(T),
        Time = erlang:monotonic_time(millisecond) - Start,
        {Result, Time >= T, receive M -> M after 0 -> none end}.
      """
    end

    defp assert_waits_like_beam(source, calls, module, tmp_dir) do
      {^module, module_binary, _file} = :code.get_object_code(module)
      binary = compile_erlang(source)

      js_results =
        run_js(binary, calls, tmp_dir, other_modules: [module_binary], pausable: :all)

      assert js_results == run_beam(binary, calls)

      js_results
    end

    test ":timer.sleep/1", %{tmp_dir: tmp_dir} do
      source = sleep_source(:timers_test_waiting_sleep, "timer:sleep")

      assert assert_waits_like_beam(source, [{:f, [50]}], :timer, tmp_dir) ==
               [{:ok, {:ok, true, :msg}}]
    end

    test "Process.sleep/1", %{tmp_dir: tmp_dir} do
      source = sleep_source(:timers_test_waiting_process_sleep, "'Elixir.Process':sleep")

      assert assert_waits_like_beam(source, [{:f, [50]}], Process, tmp_dir) ==
               [{:ok, {:ok, true, :msg}}]
    end

    test "a receive gets the message of Process.send_after/3", %{tmp_dir: tmp_dir} do
      source = """
      -module(timers_test_waiting_send_after).
      -export([no_timeout/1, timeout/1]).
      no_timeout(T) ->
        Ref = 'Elixir.Process':send_after(self(), msg, T),
        {receive M -> M end, 'Elixir.Process':read_timer(Ref)}.
      timeout(T) ->
        'Elixir.Process':send_after(self(), msg, T),
        receive M -> M after 20000 -> none end.
      """

      calls = [{:no_timeout, [5]}, {:timeout, [5]}]

      assert assert_waits_like_beam(source, calls, Process, tmp_dir) ==
               [{:ok, {:msg, false}}, {:ok, :msg}]
    end
  end

  describe "Process" do
    test "send_after/3, read_timer/1 and cancel_timer/1", %{tmp_dir: tmp_dir} do
      source = """
      -module(timers_test_process).
      -export([f/1]).
      f(T) ->
        Ref = 'Elixir.Process':send_after(self(), msg, T),
        Read = 'Elixir.Process':read_timer(Ref),
        Cancelled = 'Elixir.Process':cancel_timer(Ref),
        {
          is_integer(Read) andalso Read > 0 andalso Read =< T,
          is_integer(Cancelled) andalso Cancelled > 0 andalso Cancelled =< Read,
          'Elixir.Process':read_timer(Ref),
          'Elixir.Process':cancel_timer(Ref)
        }.
      """

      calls = [{:f, [@long_time]}]

      assert run_beam(compile_erlang(source), calls) == [{:ok, {true, true, false, false}}]

      {Process, process_binary, _file} = :code.get_object_code(Process)

      assert_runs_like_beam(source, calls, tmp_dir, other_modules: [process_binary])
    end
  end
end
