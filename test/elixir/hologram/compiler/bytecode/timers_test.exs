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
      assert_runs_like_beam(source, calls, tmp_dir, setup_js: ir_js([Process]))
    end
  end
end
