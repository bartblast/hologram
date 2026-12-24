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

  # Written out like above, since starting distribution would turn the test VM into a node.
  test "net_kernel:start/1 gives the nodistribution error", %{tmp_dir: tmp_dir} do
    source = """
    -module(otp_bundles_test_start).
    -export([printed/0, start/1, stop/0]).
    printed() -> bytecode_runner_js:printed().
    start(Args) -> net_kernel:start(Args).
    stop() -> {net_kernel:stop(), whereis(net_sup), whereis(auth), whereis(net_kernel)}.
    """

    calls = [
      start: [[:foo, :shortnames]],
      start: [[:foo, :longnames]],
      start: [[:foo@bar, :shortnames]],
      start: [[:"foo@bar.com", :longnames]]
    ]

    setup_js = """
    const printed = [];

    for (const method of ["debug", "error", "info", "warn"]) {
      console[method] = (text) => printed.push([method, text]);
    }

    Interpreter.defineErlangFunction("bytecode_runner_js", "printed", 0, () =>
      Type.list(
        printed.map(([method, text]) =>
          Type.tuple([Type.atom(method), Type.bitstring(text)]),
        ),
      ),
    );
    """

    results =
      source
      |> compile_erlang()
      |> run_js(calls ++ [stop: [], printed: []], tmp_dir,
        other_modules: reached_modules([{:net_kernel, :start, 1}, {:net_kernel, :stop, 0}]),
        pausable: :all,
        setup_js: setup_js
      )

    expected_starts =
      for {:start, [[name, name_domain]]} <- calls do
        opts = %{
          clean_halt: false,
          name: name,
          name_domain: name_domain,
          net_tickintensity: 4,
          net_ticktime: 60,
          supervisor: :net_sup_dynamic
        }

        reason =
          {:shutdown, {:failed_to_start_child, :net_kernel, {:EXIT, :nodistribution}}}

        child =
          {:child, :undefined, :net_sup_dynamic, {:erl_distribution, :start_link, [opts]},
           :permanent, false, 1000, :supervisor, [:erl_distribution]}

        {:ok, {:error, {reason, child}}}
      end

    {starts, [stop, printed]} = Enum.split(results, 4)

    assert starts == expected_starts
    assert stop == {:ok, {{:error, :not_found}, :undefined, :undefined, :undefined}}

    not_supported = "[notice] Protocol 'inet_tcp': not supported\n"

    assert printed ==
             {:ok,
              [
                info: "[notice] Can't set short node name!\nPlease check your configuration\n",
                info: "[notice] Can't set long node name!\nPlease check your configuration\n",
                info: not_supported,
                info: not_supported
              ]}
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
      {:hologram_kernel, :start_kernel_sup, 1},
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

  test "the ports net_kernel:start/1 needs are reached from it" do
    ports = [
      {:erlang, :process_flag, 2},
      {:inet_config, :do_load_resolv, 2},
      {:init, :get_argument, 1},
      {:logger, :log_allowed, 4},
      {:re, :compile, 2},
      {:re, :run, 2}
    ]

    assert ports -- reached_mfas([{:net_kernel, :start, 1}]) == []
  end

  # The functions run in elixir_config, and add handlers to erl_signal_server. On the BEAM the signals
  # are untrapped at the end of each function, so the test VM stays as it was.
  describe "System.trap_signal/2,3 and System.untrap_signal/2" do
    @describetag :skip_on_windows

    defp run_signals_on_reached_like_beam(source, calls, mfas, tmp_dir) do
      binary = compile_erlang(source)
      other_modules = reached_modules(mfas, elixir_modules: [Enum, System, System.SignalHandler])

      js_results = run_js(binary, calls, tmp_dir, other_modules: other_modules, pausable: :all)

      assert js_results == run_beam(binary, calls)

      js_results
    end

    # Elixir's own "vm signals" test, also on a signal the BEAM doesn't handle by itself, which is put
    # back to its default once its last function is untrapped.
    test "trap and untrap a signal", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_signals).
      -export([f/1]).
      f(Signal) ->
        Fun = fun() -> ok end,
        First = 'Elixir.System':trap_signal(Signal, example, Fun),
        Again = 'Elixir.System':trap_signal(Signal, example, Fun),
        {ok, Ref} = 'Elixir.System':trap_signal(Signal, Fun),
        Untrapped = 'Elixir.System':untrap_signal(Signal, example),
        Retrapped = 'Elixir.System':trap_signal(Signal, example, Fun),
        SameRef = 'Elixir.System':trap_signal(Signal, Ref, Fun),
        Untraps = [
          'Elixir.System':untrap_signal(sigusr1, example),
          'Elixir.System':untrap_signal(Signal, example),
          'Elixir.System':untrap_signal(Signal, example),
          'Elixir.System':untrap_signal(Signal, Ref),
          'Elixir.System':untrap_signal(Signal, Ref)
        ],
        {First, Again, is_reference(Ref), Untrapped, Retrapped, SameRef, Untraps}.
      """

      trapped = {:ok, :example}
      registered = {:error, :already_registered}
      not_found = {:error, :not_found}

      expected =
        {:ok,
         {trapped, registered, true, :ok, trapped, registered,
          [not_found, :ok, not_found, :ok, not_found]}}

      mfas = [{System, :trap_signal, 2}, {System, :trap_signal, 3}, {System, :untrap_signal, 2}]

      assert run_signals_on_reached_like_beam(
               source,
               [f: [:sigquit], f: [:sighup]],
               mfas,
               tmp_dir
             ) == [expected, expected]
    end

    # Notifies erl_signal_server like the BEAM does when a signal comes, since a browser can't send one.
    # OTP's own handler ignores both signals.
    test "run the function when its signal comes, and not when another one does", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(otp_bundles_test_signal_comes).
      -export([f/0]).
      f() ->
        Self = self(),
        Fun = fun() -> Self ! {called, self() =:= whereis(erl_signal_server)}, ok end,
        {ok, example} = 'Elixir.System':trap_signal(sighup, example, Fun),
        ok = gen_event:sync_notify(erl_signal_server, sigusr2),
        Other = received(),
        ok = gen_event:sync_notify(erl_signal_server, sighup),
        Own = received(),
        ok = 'Elixir.System':untrap_signal(sighup, example),
        ok = gen_event:sync_notify(erl_signal_server, sighup),
        {Other, Own, received()}.
      received() -> receive Msg -> Msg after 0 -> none end.
      """

      mfas = [
        {System, :trap_signal, 3},
        {System, :untrap_signal, 2},
        {:gen_event, :sync_notify, 2}
      ]

      assert run_signals_on_reached_like_beam(source, [f: []], mfas, tmp_dir) ==
               [ok: {:none, {:called, true}, :none}]
    end

    # A run has every port, so it doesn't show whether they're reached.
    test "reach the port that sets a signal" do
      for mfa <- [{System, :trap_signal, 3}, {System, :untrap_signal, 2}] do
        assert {:os, :set_signal, 2} in reached_mfas([mfa], elixir_modules: [System])
      end
    end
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
        {ok, TRef} = timer:apply_after(60000, otp_bundles_test_apply_after, tell, [self(), a]),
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
        Ref = monitor(process, Child),
        {ok, {once, _}} = timer:kill_after(5, Child),
        result(Child, Ref).
      by_name() ->
        Child = child(),
        true = register(otp_bundles_test_kill_after_child, Child),
        Ref = monitor(process, Child),
        {ok, {once, _}} = timer:kill_after(5, otp_bundles_test_kill_after_child),
        result(Child, Ref).
      child() -> spawn(fun() -> receive stop -> ok after 20000 -> ok end end).
      result(Child, Ref) ->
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
