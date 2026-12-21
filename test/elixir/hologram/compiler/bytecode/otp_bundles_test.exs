defmodule Hologram.Compiler.Bytecode.OtpBundlesTest do
  # OTP code that uses kernel processes, run on nothing but the functions the call graph finds for it.
  # Not async, since the pausable execution setting is global.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1, run_beam: 2, run_js: 4]
  import Hologram.Test.OtpModules

  @moduletag :tmp_dir

  setup do
    on_exit(fn -> Application.delete_env(:hologram, :pausable_execution) end)
    Application.put_env(:hologram, :pausable_execution, true)
  end

  # Runs f/0 of the module, which calls the given functions.
  defp run_js_on_reached(source, mfas, tmp_dir) do
    source
    |> compile_erlang()
    |> run_js([f: []], tmp_dir, other_modules: reached_modules(mfas), pausable: :all)
  end

  # The expected result is written out, since the BEAM's own kernel_sup is another process.
  test "net_kernel:stop/0 without distribution", %{tmp_dir: tmp_dir} do
    source = """
    -module(otp_bundles_test_stop).
    -export([f/0]).
    f() -> {net_kernel:stop(), net_kernel:stop()}.
    """

    not_found = {:error, :not_found}

    assert run_js_on_reached(source, [{:net_kernel, :stop, 0}], tmp_dir) ==
             [ok: {not_found, not_found}]
  end

  # sys calls back into gen_server for these, on a module it's given.
  test "system messages to kernel_sup", %{tmp_dir: tmp_dir} do
    source = """
    -module(otp_bundles_test_system).
    -export([f/0]).
    f() ->
      Pid = whereis(kernel_sup),
      State = sys:get_state(kernel_sup, infinity),
      State = sys:replace_state(kernel_sup, fun(S) -> S end, infinity),
      Children = supervisor:which_children(kernel_sup),
      Stopped = gen_server:stop(kernel_sup),
      {element(1, State), Children, Stopped, whereis(kernel_sup) =:= Pid}.
    """

    mfas = [
      {:gen_server, :stop, 1},
      {:hologram_kernel, :start, 1},
      {:supervisor, :which_children, 1},
      {:sys, :get_state, 2},
      {:sys, :replace_state, 3}
    ]

    assert run_js_on_reached(source, mfas, tmp_dir) == [ok: {:state, [], :ok, false}]
  end

  # A run has every port, so it doesn't show whether these are reached.
  test "the ports kernel_sup needs are reached from the code that names it" do
    ports = [
      {:erlang, :process_info, 2},
      {:erts_internal, :garbage_collect, 1},
      {:logger, :log_allowed, 4}
    ]

    assert ports -- reached_mfas([{:net_kernel, :stop, 0}]) == []
  end

  # timer_server runs under kernel_sup, which starts with the first timer.
  describe "timers of timer_server" do
    # Each source ends with these. stopped/1 waits until no message comes, since one can still be on
    # its way when a timer is cancelled.
    @timer_helpers """
    tell(Pid, Msg) -> Pid ! Msg.
    next() -> receive M -> M after 20000 -> none end.
    stopped(0) -> false;
    stopped(N) -> receive _ -> stopped(N - 1) after 100 -> true end.
    """

    defp assert_runs_on_reached_like_beam(source, calls, timer_functions, tmp_dir) do
      binary = compile_erlang(source <> @timer_helpers)
      mfas = for {name, arity} <- timer_functions, do: {:timer, name, arity}

      js_results =
        run_js(binary, calls, tmp_dir, other_modules: reached_modules(mfas), pausable: :all)

      assert js_results == run_beam(binary, calls)

      js_results
    end

    test "send_interval/2 and cancel/1", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_send_interval).
      -export([bad_time/0, f/0]).
      f() ->
        {ok, {interval, Ref} = TRef} = timer:send_interval(5, tick),
        Ticks = [next(), next(), next()],
        Cancelled = timer:cancel(TRef),
        {is_reference(Ref), Ticks, Cancelled, stopped(100), timer:cancel(TRef)}.
      bad_time() -> timer:send_interval(-1, tick).
      """

      assert assert_runs_on_reached_like_beam(
               source,
               [f: [], bad_time: []],
               [cancel: 1, send_interval: 2],
               tmp_dir
             ) == [
               ok: {true, [:tick, :tick, :tick], {:ok, :cancel}, true, {:ok, :cancel}},
               ok: {:error, :badarg}
             ]
    end

    test "apply_after/2,3,4", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_apply_after).
      -export([at_once/0, bad_time/0, cancelled/0, f/0, tell/2]).
      f() ->
        Self = self(),
        {ok, {once, _}} = timer:apply_after(5, fun() -> Self ! {self() =/= Self, a} end),
        First = next(),
        {ok, {once, _}} = timer:apply_after(5, fun tell/2, [Self, b]),
        Second = next(),
        {ok, {once, _}} = timer:apply_after(5, otp_bundles_test_apply_after, tell, [Self, c]),
        {First, Second, next(), stopped(1)}.
      cancelled() ->
        {ok, TRef} = timer:apply_after(50, otp_bundles_test_apply_after, tell, [self(), a]),
        {timer:cancel(TRef), stopped(1), timer:cancel(TRef)}.
      at_once() ->
        {ok, {instant, _}} = timer:apply_after(0, otp_bundles_test_apply_after, tell, [self(), a]),
        next().
      bad_time() -> timer:apply_after(-1, otp_bundles_test_apply_after, tell, [self(), a]).
      """

      assert assert_runs_on_reached_like_beam(
               source,
               [f: [], cancelled: [], at_once: [], bad_time: []],
               [apply_after: 2, apply_after: 3, apply_after: 4, cancel: 1],
               tmp_dir
             ) == [
               ok: {{true, :a}, :b, :c, true},
               ok: {{:ok, :cancel}, true, {:ok, :cancel}},
               ok: :a,
               ok: {:error, :badarg}
             ]
    end

    test "apply_interval/2,3,4", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_apply_interval).
      -export([args/0, mfa/0, no_args/0, tell/2]).
      no_args() ->
        Self = self(),
        result(timer:apply_interval(5, fun() -> Self ! a end)).
      args() -> result(timer:apply_interval(5, fun tell/2, [self(), b])).
      mfa() -> result(timer:apply_interval(5, otp_bundles_test_apply_interval, tell, [self(), c])).
      result({ok, {interval, _} = TRef}) ->
        Messages = [next(), next(), next()],
        {Messages, timer:cancel(TRef), stopped(100)}.
      """

      assert assert_runs_on_reached_like_beam(
               source,
               [no_args: [], args: [], mfa: []],
               [apply_interval: 2, apply_interval: 3, apply_interval: 4, cancel: 1],
               tmp_dir
             ) == [
               ok: {[:a, :a, :a], {:ok, :cancel}, true},
               ok: {[:b, :b, :b], {:ok, :cancel}, true},
               ok: {[:c, :c, :c], {:ok, :cancel}, true}
             ]
    end

    # Each process waits to be told to end, and the next one starts only after that.
    test "apply_repeatedly/2,3,4", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_apply_repeatedly).
      -export([args/0, mfa/0, no_args/0, run/1]).
      no_args() ->
        Self = self(),
        result(timer:apply_repeatedly(5, fun() -> run(Self) end)).
      args() -> result(timer:apply_repeatedly(5, fun run/1, [self()])).
      mfa() -> result(timer:apply_repeatedly(5, otp_bundles_test_apply_repeatedly, run, [self()])).
      run(Parent) ->
        tell(Parent, self()),
        receive stop -> ok after 20000 -> ok end.
      result({ok, {interval, _} = TRef}) ->
        First = next(),
        Alone = stopped(1),
        First ! stop,
        Second = next(),
        Cancelled = timer:cancel(TRef),
        Second ! stop,
        {Alone, First =/= Second, Cancelled, stopped(1)}.
      """

      expected = {:ok, {true, true, {:ok, :cancel}, true}}

      assert assert_runs_on_reached_like_beam(
               source,
               [no_args: [], args: [], mfa: []],
               [apply_repeatedly: 2, apply_repeatedly: 3, apply_repeatedly: 4, cancel: 1],
               tmp_dir
             ) == [expected, expected, expected]
    end

    test "kill_after/2", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_kill_after).
      -export([by_name/0, by_pid/0, tell/2]).
      by_pid() ->
        Child = child(),
        {ok, {once, _}} = timer:kill_after(5, Child),
        result(Child).
      by_name() ->
        Child = child(),
        true = register(otp_bundles_test_kill_after_child, Child),
        {ok, {once, _}} = timer:kill_after(5, otp_bundles_test_kill_after_child),
        result(Child).
      child() -> spawn(fun() -> receive stop -> ok after 20000 -> ok end end).
      result(Child) ->
        Ref = monitor(process, Child),
        receive {'DOWN', Ref, process, Child, Reason} -> {Reason, stopped(1)} end.
      """

      assert assert_runs_on_reached_like_beam(
               source,
               [by_pid: [], by_name: []],
               [kill_after: 2],
               tmp_dir
             ) == [ok: {:killed, true}, ok: {:killed, true}]
    end

    test "an interval ends with the process that set it", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_interval_end).
      -export([f/0, tell/2]).
      f() ->
        Self = self(),
        Child = spawn(fun() ->
          {ok, _} = timer:apply_interval(5, otp_bundles_test_interval_end, tell, [Self, tick]),
          receive stop -> ok after 20000 -> ok end
        end),
        Ticks = [next(), next()],
        Child ! stop,
        {Ticks, stopped(100)}.
      """

      assert assert_runs_on_reached_like_beam(source, [f: []], [apply_interval: 4], tmp_dir) ==
               [ok: {[:tick, :tick], true}]
    end

    # A fun runs through erlang:apply/2. A run has every port, so it doesn't show whether it's reached.
    test "the port that runs a timer's fun is reached" do
      for name <- [:apply_after, :apply_interval, :apply_repeatedly], arity <- [2, 3] do
        assert {:erlang, :apply, 2} in reached_mfas([{:timer, name, arity}])
      end
    end
  end
end
