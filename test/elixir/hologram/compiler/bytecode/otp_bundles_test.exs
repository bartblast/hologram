defmodule Hologram.Compiler.Bytecode.OtpBundlesTest do
  # OTP code that uses kernel processes, run on nothing but the functions the call graph finds for it.
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner,
    only: [
      compile_erlang: 1,
      console_js: 0,
      ported_functions_js: 0,
      run_beam: 2,
      run_js: 4
    ]

  import Hologram.Test.OtpModules

  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph

  # The Elixir modules the client's log handler uses.
  @logger_elixir_modules [
    Enum,
    Inspect.Algebra,
    Inspect.Opts,
    Kernel,
    Logger,
    Logger.Utils,
    Map,
    Process
  ]

  @moduletag :tmp_dir

  # Runs the calls of the module on nothing but the given functions it calls and what they reach, and
  # checks that the results are the BEAM's.
  defp assert_reached_like_beam(source, calls, mfas, tmp_dir) do
    binary = compile_erlang(source)

    js_results =
      run_js(binary, calls, tmp_dir, other_modules: reached_modules(mfas), pausable: :all)

    assert js_results == run_beam(binary, calls)

    js_results
  end

  # Runs f/0 of the module, which calls the given functions. The options are the ones of
  # reached_modules/2.
  defp run_js_on_reached(source, mfas, tmp_dir, opts \\ []) do
    source
    |> compile_erlang()
    |> run_js([f: []], tmp_dir, other_modules: reached_modules(mfas, opts), pausable: :all)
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

    results =
      source
      |> compile_erlang()
      |> run_js(calls ++ [stop: [], printed: []], tmp_dir,
        other_modules:
          reached_modules([{:net_kernel, :start, 1}, {:net_kernel, :stop, 0}],
            elixir_modules: @logger_elixir_modules
          ),
        pausable: :all,
        setup_js: ported_functions_js() <> console_js()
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
      {:hologram_kernel, :start_kernel_sup, 0},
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
      {:hologram_logger, :print, 2},
      {:logger, :log_remote, 4}
    ]

    assert ports -- reached_mfas([{:net_kernel, :stop, 0}]) == []
  end

  test "the ports net_kernel:start/1 needs are reached from it" do
    ports = [
      {:erlang, :process_flag, 2},
      {:inet_config, :do_load_resolv, 2},
      {:init, :get_argument, 1},
      {:hologram_logger, :print, 2},
      {:logger, :log_remote, 4},
      {:re, :compile, 2},
      {:re, :run, 2}
    ]

    assert ports -- reached_mfas([{:net_kernel, :start, 1}]) == []
  end

  test "a gen_server is reached without the code of the server of global names" do
    reached_mfas =
      reached_mfas([
        {:gen_server, :call, 2},
        {:gen_server, :cast, 2},
        {:gen_server, :start_link, 4},
        {:gen_server, :stop, 1}
      ])

    assert {:global, :register_name, 3} in reached_mfas
    refute {:global, :init, 1} in reached_mfas
    refute {:global, :handle_call, 3} in reached_mfas
    refute {:hologram_kernel, :start_global_name_server, 0} in reached_mfas
  end

  test "a global lock is reached without the code of the server of global names" do
    reached_mfas = reached_mfas([{:global, :trans, 4}])

    needed_mfas = [
      {:global, :del_lock, 2},
      {:global, :set_lock_on_nodes, 2},
      {:lists, :member, 2},
      {:rand, :uniform, 1}
    ]

    assert needed_mfas -- reached_mfas == []

    refute {:global, :init, 1} in reached_mfas
    refute {:global, :handle_call, 3} in reached_mfas
    refute {:gen_server, :multi_call, 3} in reached_mfas
    refute {:hologram_kernel, :start_global_name_server, 0} in reached_mfas
  end

  test "the server of global names", %{tmp_dir: tmp_dir} do
    source = """
    -module(otp_bundles_test_global_name_server).
    -export([f/0]).
    f() ->
      Synced = global:sync(),
      Pid = whereis(global_name_server),
      ok = gen_server:cast(global_name_server, my_request),
      {Synced, global:info(), global:disconnect(), whereis(global_name_server) =:= Pid}.
    """

    mfas = [
      {:gen_server, :cast, 2},
      {:global, :disconnect, 0},
      {:global, :info, 0},
      {:global, :sync, 0}
    ]

    # The unexpected cast is logged, so the run needs what the log handler uses.
    results =
      source
      |> compile_erlang()
      |> run_js([f: []], tmp_dir,
        other_modules: reached_modules(mfas, elixir_modules: @logger_elixir_modules),
        pausable: :all,
        setup_js: ported_functions_js()
      )

    assert results == [ok: {:ok, [], [], true}]
  end

  # A run has every port, so it doesn't show whether the ports among these are reached.
  test "the server of global names is reached from the code that names it, without OTP's" do
    reached_mfas = reached_mfas([{:global, :sync, 0}])

    needed_mfas = [
      {:hologram_kernel, :start_global_name_server, 0},
      {:logger, :log, 3},
      {:logger, :log_allowed, 4}
    ]

    assert needed_mfas -- reached_mfas == []

    refute {:global, :init, 1} in reached_mfas
    refute {:global, :handle_call, 3} in reached_mfas
  end

  # The unit tests of the port stub logger:log/3, so they don't show whether it's reached. From
  # register_name/2 it's also reached through the default resolver.
  test "the logger is reached from the port that registers a global name" do
    assert {:logger, :log, 3} in reached_mfas([{:global, :register_name, 3}])
  end

  # Logging reads the settings of the logger and never starts its server. Only the needed gated calls
  # are followed, like in a build. A message that can't be formatted has its error logged by a function
  # of the server's module, which runs without the server.
  test "a page that only logs has the log handler without the code of the logger's server" do
    reached_mfas = reached_mfas([{:logger, :error, 1}], gated_calls: :needed)

    needed_mfas = [
      {:erlang, :spawn, 3},
      {:hologram_logger, :can_spawn, 0},
      {:hologram_logger, :check_config, 1},
      {:hologram_logger, :format, 2},
      {:hologram_logger, :format_gen_server_terminate, 2},
      {:hologram_logger, :log, 2},
      {:hologram_logger, :print, 2},
      {:hologram_logger, :process_level, 2},
      {:hologram_logger, :translate, 2},
      {:logger, :log_remote, 4},
      {:logger, :macro_log, 4},
      {:logger_backend, :log_allowed, 3},
      {:logger_simple_h, :log, 2}
    ]

    assert needed_mfas -- reached_mfas == []

    server_modules = [:gen_server, :logger_olp, :logger_proxy, :logger_server]

    server_mfas = Enum.filter(reached_mfas, &(elem(&1, 0) in server_modules))

    assert Enum.sort(server_mfas) == [
             {:logger_server, :do_internal_log, 4},
             {:logger_server, :do_internal_log, 5}
           ]
  end

  test "beam_lib's crypto key server", %{tmp_dir: tmp_dir} do
    source = """
    -module(otp_bundles_test_crypto_key).
    -export([f/0]).
    f() ->
      Missing = beam_lib:get_crypto_key({debug_info, des3_cbc, my_module, "my_file"}),
      Set = beam_lib:crypto_key_fun(fun(init) -> ok; (clear) -> cleared; (_What) -> "my_key" end),
      Key = beam_lib:get_crypto_key({debug_info, des3_cbc, my_module, "my_file"}),
      {Missing, Set, Key, beam_lib:clear_crypto_key_fun()}.
    """

    mfas = [
      {:beam_lib, :clear_crypto_key_fun, 0},
      {:beam_lib, :crypto_key_fun, 1},
      {:beam_lib, :get_crypto_key, 1}
    ]

    assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) ==
             [ok: {:error, :ok, ~c"my_key", {:ok, :cleared}}]
  end

  # Without a key function the server looks for one in a file, which OTP evaluates.
  test "beam_lib's crypto key server is reached without the Erlang compiler" do
    reached_mfas = reached_mfas([{:beam_lib, :handle_call, 3}])

    assert {:beam_lib, :crypto_key_fun_from_file, 0} in reached_mfas

    compiler_modules =
      for {module, _function, _arity} <- reached_mfas,
          module in [:compile, :erl_eval, :erl_lint, :qlc],
          uniq: true,
          do: module

    assert compiler_modules == []
  end

  # qlc_pt checks the query with the Erlang compiler, or with erl_lint when there's no compiler.
  test "qlc:string_to_handle/1 is reached without the Erlang compiler" do
    reached_mfas = reached_mfas([{:qlc, :string_to_handle, 1}])

    compile_mfas = Enum.filter(reached_mfas, &(elem(&1, 0) == :compile))
    assert compile_mfas == [{:compile, :noenv_forms, 2}]

    assert {:erl_lint, :module, 2} in reached_mfas

    refute Enum.any?(reached_mfas, &(elem(&1, 0) in [:beam_asm, :sys_core_fold, :v3_core]))
  end

  # Elixir's Module.ParallelChecker.verify/1 leads to the type checker, which is large.
  # Only the needed gated calls are followed, like in a build.
  test "Code.eval_string/1 is reached without Elixir's type checker" do
    checker_modules = [Module.ParallelChecker, Module.Types]

    reached_mfas =
      reached_mfas([{Code, :eval_string, 1}],
        elixir_modules: [Code | checker_modules],
        gated_calls: :needed
      )

    assert Enum.filter(reached_mfas, &(elem(&1, 0) in [:beam_lib | checker_modules])) ==
             [{Module.ParallelChecker, :verify, 1}]
  end

  # The compiled versions of code:all_available/0 and code:which/1 would bring the code table's script and
  # code_server:call/1. The error formatter of elixir_module calls the latter, and the hint of
  # UndefinedFunctionError for a missing module the former.
  describe "code scripts" do
    test "aren't needed for elixir_module:format_error/1" do
      reached_mfas = reached_mfas([{:elixir_module, :format_error, 1}])

      assert {:code, :which, 1} in reached_mfas
      refute {:code_server, :call, 1} in reached_mfas
      assert Compiler.list_code_scripts(reached_mfas) == []
    end

    test "aren't needed for UndefinedFunctionError.blame/2" do
      reached_mfas =
        reached_mfas([{UndefinedFunctionError, :blame, 2}],
          elixir_modules: [UndefinedFunctionError]
        )

      assert {:code, :all_available, 0} in reached_mfas
      refute {:code_server, :call, 1} in reached_mfas
      assert Compiler.list_code_scripts(reached_mfas) == []
    end

    test "aren't needed for code that evaluates code or escapes a term" do
      for {module, function} <- [{Code, :eval_string}, {Macro, :escape}] do
        reached_mfas = reached_mfas([{module, function, 1}], elixir_modules: [module])

        assert {module, function, 1} in reached_mfas
        refute {:code_server, :call, 1} in reached_mfas
        assert Compiler.list_code_scripts(reached_mfas) == []
      end
    end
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

  # These write to Elixir's settings through elixir_config. They run on JS only, with the expected
  # results written out, since on the BEAM they would change the test VM. A read is in the same call
  # as the write before it, since each call starts without any tables.
  describe "functions that change Elixir's settings" do
    test "URI.default_port/2", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_default_port).
      -export([f/0]).
      f() ->
        {
          'Elixir.URI':default_port(<<"example">>),
          'Elixir.URI':default_port(<<"example">>, 1234),
          'Elixir.URI':default_port(<<"example">>),
          'Elixir.URI':default_port(<<"https">>)
        }.
      """

      mfas = [{URI, :default_port, 1}, {URI, :default_port, 2}]

      assert run_js_on_reached(source, mfas, tmp_dir, elixir_modules: [URI]) ==
               [ok: {nil, :ok, 1234, 443}]
    end

    test "System.at_exit/1", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_at_exit).
      -export([f/0]).
      f() ->
        Fun = fun(_Status) -> ok end,
        Result = 'Elixir.System':at_exit(Fun),
        {Result, elixir_config:get(at_exit) =:= [Fun]}.
      """

      mfas = [{System, :at_exit, 1}, {:elixir_config, :get, 1}]

      assert run_js_on_reached(source, mfas, tmp_dir, elixir_modules: [System]) ==
               [ok: {:ok, true}]
    end

    test "Code.put_compiler_option/2", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_compiler_option).
      -export([f/0]).
      f() ->
        {
          'Elixir.Code':get_compiler_option(docs),
          'Elixir.Code':put_compiler_option(docs, false),
          'Elixir.Code':get_compiler_option(docs)
        }.
      """

      mfas = [{Code, :get_compiler_option, 1}, {Code, :put_compiler_option, 2}]

      assert run_js_on_reached(source, mfas, tmp_dir, elixir_modules: [Code]) ==
               [ok: {true, :ok, false}]
    end
  end

  # OTP's behaviours call some functions of their own modules through a variable.
  describe "servers of OTP's behaviours" do
    test "gen_statem with state functions", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_state_functions).
      -behaviour(gen_statem).
      -export([callback_mode/0, f/0, init/1, off/3, on/3, terminate/3]).
      f() ->
        {ok, Pid} = gen_statem:start_link(otp_bundles_test_state_functions, self(), []),
        ok = gen_statem:cast(Pid, push),
        Count = gen_statem:call(Pid, count),
        State = sys:get_state(Pid),
        Replaced = sys:replace_state(Pid, fun({Name, {Parent, N}}) -> {Name, {Parent, N + 10}} end),
        ok = gen_statem:cast(Pid, push),
        NewCount = gen_statem:call(Pid, count),
        Stopped = gen_statem:stop(Pid),
        Terminated = receive {terminated, _, _} = Msg -> Msg after 20000 -> none end,
        {Count, element(1, State), element(2, element(2, State)), element(1, Replaced), NewCount,
          Stopped, Terminated}.
      callback_mode() -> state_functions.
      init(Parent) -> {ok, off, {Parent, 0}}.
      off(cast, push, {Parent, N}) -> {next_state, on, {Parent, N + 1}};
      off({call, From}, count, {_, N}) -> {keep_state_and_data, [{reply, From, {off, N}}]}.
      on(cast, push, Data) -> {next_state, off, Data};
      on({call, From}, count, {_, N}) -> {keep_state_and_data, [{reply, From, {on, N}}]}.
      terminate(Reason, State, {Parent, _}) -> Parent ! {terminated, Reason, State}.
      """

      mfas = [
        {:gen_statem, :call, 2},
        {:gen_statem, :cast, 2},
        {:gen_statem, :start_link, 3},
        {:gen_statem, :stop, 1},
        {:sys, :get_state, 1},
        {:sys, :replace_state, 2}
      ]

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [
               ok: {{:on, 1}, :on, 1, :on, {:off, 11}, :ok, {:terminated, :normal, :off}}
             ]
    end

    test "gen_statem with handle_event/4", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_handle_event).
      -behaviour(gen_statem).
      -export([callback_mode/0, f/0, handle_event/4, init/1]).
      f() ->
        Name = otp_bundles_test_handle_event_server,
        {ok, {Pid, Ref}} =
          gen_statem:start_monitor({local, Name}, otp_bundles_test_handle_event, self(), []),
        Name ! hello,
        Entered = receive {entered, _} = Msg1 -> Msg1 after 20000 -> none end,
        State = gen_statem:call(Name, state),
        TimedOut = receive {entered, _} = Msg2 -> Msg2 after 20000 -> none end,
        ok = gen_statem:stop(Name),
        Down = receive {'DOWN', Ref, process, Pid, Reason} -> Reason after 20000 -> none end,
        {Entered, State, TimedOut, Down}.
      callback_mode() -> [handle_event_function, state_enter].
      init(Parent) -> {ok, {step, 0}, Parent}.
      handle_event(enter, _, {step, 0}, _) -> keep_state_and_data;
      handle_event(enter, _, State, Parent) -> Parent ! {entered, State}, keep_state_and_data;
      handle_event(info, hello, {step, 0}, Data) -> {next_state, {step, 1}, Data};
      handle_event({call, From}, state, State, _) ->
        {keep_state_and_data, [{reply, From, State}, {state_timeout, 5, next}]};
      handle_event(state_timeout, next, {step, 1}, Data) -> {next_state, {step, 2}, Data}.
      """

      mfas = [
        {:gen_statem, :call, 2},
        {:gen_statem, :start_monitor, 4},
        {:gen_statem, :stop, 1}
      ]

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [
               ok: {{:entered, {:step, 1}}, {:step, 1}, {:entered, {:step, 2}}, :normal}
             ]
    end

    test "gen_fsm", %{tmp_dir: tmp_dir} do
      # The second module declares the behaviour but has no handle_sync_event/4, like oc_fsm of OTP's
      # gen_fsm_SUITE.
      fsm_1 = :otp_bundles_test_fsm_1
      fsm_2 = :otp_bundles_test_fsm_2

      fsm_1_source = """
      -module(#{fsm_1}).
      -export([format_status/2, handle_event/3, handle_info/3, handle_sync_event/4, init/1, off/2,
        off/3, on/2, on/3, start_link/1, terminate/3]).
      start_link(Parent) -> gen_fsm:start_link(#{fsm_1}, Parent, []).
      init(Parent) -> {ok, off, {Parent, 0}}.
      off(push, {Parent, N}) -> {next_state, on, {Parent, N + 1}}.
      off(count, _, {_, N} = Data) -> {reply, {off, N}, off, Data}.
      on(push, Data) -> {next_state, off, Data}.
      on(count, _, {_, N} = Data) -> {reply, {on, N}, on, Data}.
      handle_event({add, X}, State, {Parent, N}) -> {next_state, State, {Parent, N + X}}.
      handle_sync_event(state, _, State, Data) -> {reply, State, State, Data}.
      handle_info(Info, State, {Parent, _} = Data) ->
        Parent ! {info, Info, State}, {next_state, State, Data}.
      format_status(Opt, [_, {_, N}]) -> {formatted, Opt, N}.
      terminate(Reason, State, {Parent, _}) -> Parent ! {terminated, Reason, State}.
      """

      fsm_2_source = """
      -module(#{fsm_2}).
      -behaviour(gen_fsm).
      -export([enter/1, handle_event/3, idle/3, init/1, start/1]).
      start(Name) -> gen_fsm:start({local, Name}, #{fsm_2}, started, []).
      enter(Parent) ->
        proc_lib:init_ack(Parent, {ok, self()}),
        gen_fsm:enter_loop(#{fsm_2}, [], idle, entered).
      init(Data) -> {ok, idle, Data}.
      handle_event(_, State, Data) -> {next_state, State, Data}.
      idle(get, _, Data) -> {reply, Data, idle, Data}.
      """

      write_beams([{fsm_1, fsm_1_source}, {fsm_2, fsm_2_source}], tmp_dir)

      source = """
      -module(otp_bundles_test_fsm_caller).
      -export([f/0]).
      f() ->
        {ok, Pid1} = #{fsm_1}:start_link(self()),
        ok = gen_fsm:send_event(Pid1, push),
        Count = gen_fsm:sync_send_event(Pid1, count),
        ok = gen_fsm:send_all_state_event(Pid1, {add, 10}),
        State = gen_fsm:sync_send_all_state_event(Pid1, state),
        {status, Pid1, {module, gen_fsm}, [_, _, _, _, Status]} = sys:get_status(Pid1),
        ok = gen_fsm:send_event(Pid1, push),
        NewCount = gen_fsm:sync_send_event(Pid1, count),
        Pid1 ! hello,
        Info = receive {info, _, _} = Msg1 -> Msg1 after 20000 -> none end,
        ok = gen_fsm:stop(Pid1),
        Terminated = receive {terminated, _, _} = Msg2 -> Msg2 after 20000 -> none end,
        Name = otp_bundles_test_fsm_server,
        {ok, _} = #{fsm_2}:start(Name),
        Started = gen_fsm:sync_send_event(Name, get),
        ok = gen_fsm:stop(Name),
        {ok, Pid2} = proc_lib:start_link(#{fsm_2}, enter, [self()]),
        Entered = gen_fsm:sync_send_event(Pid2, get),
        ok = gen_fsm:stop(Pid2),
        {Count, State, lists:last(Status), NewCount, Info, Terminated, Started, Entered}.
      """

      mfas = [
        {fsm_1, :start_link, 1},
        {fsm_2, :enter, 1},
        {fsm_2, :start, 1},
        {:gen_fsm, :send_all_state_event, 2},
        {:gen_fsm, :send_event, 2},
        {:gen_fsm, :stop, 1},
        {:gen_fsm, :sync_send_all_state_event, 2},
        {:gen_fsm, :sync_send_event, 2},
        {:lists, :last, 1},
        {:proc_lib, :start_link, 3},
        {:sys, :get_status, 1}
      ]

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [
               ok:
                 {{:on, 1}, :on, {:formatted, :normal, 11}, {:off, 11}, {:info, :hello, :off},
                  {:terminated, :normal, :off}, :started, :entered}
             ]
    end

    test "gen_event with a handler", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_gen_event).
      -behaviour(gen_event).
      -export([f/0, handle_call/2, handle_event/2, handle_info/2, init/1, terminate/2]).
      f() ->
        Handler = otp_bundles_test_gen_event,
        {ok, Pid} = gen_event:start_link(),
        ok = gen_event:add_handler(Pid, Handler, []),
        ok = gen_event:notify(Pid, a),
        ok = gen_event:sync_notify(Pid, b),
        Pid ! c,
        Events = gen_event:call(Pid, Handler, events),
        State = sys:get_state(Pid),
        Replaced = sys:replace_state(Pid, fun({Mod, Id, S}) -> {Mod, Id, [d | S]} end),
        Handlers = gen_event:which_handlers(Pid),
        Deleted = gen_event:delete_handler(Pid, Handler, done),
        {Events, State, Replaced, Handlers, Deleted, gen_event:which_handlers(Pid),
          gen_event:stop(Pid), is_process_alive(Pid)}.
      init(State) -> {ok, State}.
      handle_event(Event, State) -> {ok, [Event | State]}.
      handle_call(events, State) -> {ok, State, State}.
      handle_info(Msg, State) -> {ok, [{info, Msg} | State]}.
      terminate(Args, State) -> {Args, State}.
      """

      mfas = [
        {:gen_event, :add_handler, 3},
        {:gen_event, :call, 3},
        {:gen_event, :delete_handler, 3},
        {:gen_event, :notify, 2},
        {:gen_event, :start_link, 0},
        {:gen_event, :stop, 1},
        {:gen_event, :sync_notify, 2},
        {:gen_event, :which_handlers, 1},
        {:sys, :get_state, 1},
        {:sys, :replace_state, 2}
      ]

      handler = :otp_bundles_test_gen_event
      events = [{:info, :c}, :b, :a]

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [
               ok:
                 {events, [{handler, false, events}], [{handler, false, [:d | events]}],
                  [handler], {:done, [:d | events]}, [], :ok, false}
             ]
    end

    test "supervisor_bridge", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_bundles_test_supervisor_bridge).
      -behaviour(supervisor_bridge).
      -export([child_ends/0, init/1, stopped/0, terminate/2]).
      child_ends() ->
        {Bridge, Child} = start(),
        Child ! stop,
        exit_reason(Bridge).
      stopped() ->
        {Bridge, Child} = start(),
        ok = gen_server:cast(Bridge, ignored),
        Children = gen_server:call(Bridge, which_children),
        Other = gen_server:call(Bridge, other),
        ok = gen_server:stop(Bridge),
        {Children, Other, exit_reason(Bridge), exit_reason(Child)}.
      start() ->
        process_flag(trap_exit, true),
        {ok, Bridge} = supervisor_bridge:start_link(otp_bundles_test_supervisor_bridge, self()),
        receive {child, Child} -> {Bridge, Child} after 20000 -> none end.
      exit_reason(Pid) -> receive {'EXIT', Pid, Reason} -> Reason after 20000 -> none end.
      init(Parent) ->
        Child = spawn(fun() -> link(Parent), receive stop -> exit(shutdown) end end),
        Parent ! {child, Child},
        {ok, Child, {state, Child}}.
      terminate(normal, {state, Child}) -> Child ! stop.
      """

      mfas = [
        {:gen_server, :call, 2},
        {:gen_server, :cast, 2},
        {:gen_server, :stop, 1},
        {:supervisor_bridge, :start_link, 2}
      ]

      assert assert_reached_like_beam(source, [child_ends: [], stopped: []], mfas, tmp_dir) == [
               ok: :shutdown,
               ok: {[], {:error, :badcall}, :normal, :shutdown}
             ]
    end
  end

  # PartitionSupervisor keeps its table in a registry, which it starts under elixir_sup.
  # A build finds that registry's child_spec/1 in the code that lists the child (see
  # Hologram.Compiler.OtpChildren). The walk reads only BEAM files, so it's given here.
  # Before Elixir 1.20 PartitionSupervisor's own count_children/1 and stop/1 take only an atom.
  test "PartitionSupervisor with a via name", %{tmp_dir: tmp_dir} do
    source = """
    -module(otp_bundles_test_partition_supervisor).
    -export([f/0]).
    f() ->
      {ok, _} = 'Elixir.Registry':start_link([{keys, unique}, {name, my_registry}]),
      Name = {via, 'Elixir.Registry', {my_registry, my_name}},
      Spec = {'Elixir.Agent', fun() -> my_state end},
      Opts = [{child_spec, Spec}, {name, Name}, {partitions, 2}],
      {ok, Pid} = 'Elixir.PartitionSupervisor':start_link(Opts),
      Call = fun(Key) ->
        Server = {via, 'Elixir.PartitionSupervisor', {Name, Key}},
        {gen_server:call(Server, {get, fun(State) -> {State, self()} end}), Key}
      end,
      {{State, Agent0}, 0} = Call(0),
      {{State, Agent1}, 1} = Call(1),
      {{State, Agent2}, 2} = Call(2),
      Partitions = 'Elixir.PartitionSupervisor':partitions(Name),
      Count = 'Elixir.Supervisor':count_children(Name),
      Stopped = 'Elixir.Supervisor':stop(Name),
      {State, Agent0 =:= Agent2, Agent0 =:= Agent1, Partitions, Count, Stopped, is_process_alive(Pid)}.
    """

    mfas = [
      {Agent, :child_spec, 1},
      {Agent, :start_link, 1},
      {PartitionSupervisor, :partitions, 1},
      {PartitionSupervisor, :start_link, 1},
      {PartitionSupervisor, :whereis_name, 1},
      {Registry, :child_spec, 1},
      {Registry, :register_name, 2},
      {Registry, :start_link, 1},
      {Registry, :unregister_name, 1},
      {Registry, :whereis_name, 1},
      {Supervisor, :count_children, 1},
      {Supervisor, :stop, 1},
      {:gen_server, :call, 2}
    ]

    elixir_modules = [
      Access,
      Agent,
      Agent.Server,
      Enum,
      GenServer,
      Keyword,
      Module,
      PartitionSupervisor,
      Process,
      Range,
      Registry,
      Registry.Partition,
      Registry.Supervisor,
      Supervisor,
      Supervisor.Default,
      System
    ]

    js_results = run_js_on_reached(source, mfas, tmp_dir, elixir_modules: elixir_modules)
    binary = compile_erlang(source)

    count = %{active: 2, specs: 2, supervisors: 0, workers: 2}

    assert js_results == [ok: {:my_state, true, false, 2, count, :ok, false}]
    assert js_results == run_beam(binary, f: [])
  end

  # Only the functions of the module that starts the servers are given, so the callbacks are there
  # only when the call graph finds them.
  describe "servers written in Erlang" do
    # OTP skips some callbacks without an error when they're missing, so a run doesn't show it.
    defp assert_all_reached(mfas, callbacks) do
      assert callbacks -- reached_mfas(mfas) == []
    end

    # Writes the BEAM file of each module to the dir and puts the dir on the code path.
    defp write_beams(sources, dir) do
      for {module, source} <- sources do
        dir
        |> Path.join("#{module}.beam")
        |> File.write!(compile_erlang(source))
      end

      path = String.to_charlist(dir)
      true = :code.add_patha(path)

      on_exit(fn ->
        :code.del_path(path)

        for {module, _source} <- sources do
          :code.purge(module)
          :code.delete(module)
        end
      end)
    end

    # The :behaviour? option says whether the module declares its behaviour, which it does by default.
    defp server_source(module, opts \\ []) do
      behaviour = if Keyword.get(opts, :behaviour?, true), do: "-behaviour(gen_server).", else: ""

      """
      -module(#{module}).
      #{behaviour}
      -export([handle_call/3, handle_cast/2, init/1, start_link/0, start_link/1]).
      start_link() -> start_link(0).
      start_link(X) -> gen_server:start_link({local, #{module}}, #{module}, X, []).
      init(X) -> {ok, X}.
      handle_call(add, _, X) -> {reply, X + 1, X + 1}.
      handle_cast(_, X) -> {noreply, X}.
      """
    end

    test "gen_server registered under the name of its module", %{tmp_dir: tmp_dir} do
      server = :otp_bundles_test_erlang_server
      write_beams([{server, server_source(server)}], tmp_dir)

      source = """
      -module(otp_bundles_test_erlang_server_caller).
      -export([f/0]).
      f() ->
        {ok, Pid} = #{server}:start_link(5),
        {gen_server:call(#{server}, add), gen_server:call(Pid, add), gen_server:stop(Pid)}.
      """

      mfas = [{server, :start_link, 1}, {:gen_server, :call, 2}, {:gen_server, :stop, 1}]

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [ok: {6, 7, :ok}]
    end

    test "supervisor with child specs in each form", %{tmp_dir: tmp_dir} do
      supervisor = :otp_bundles_test_erlang_supervisor
      child_1 = :otp_bundles_test_erlang_child_1
      child_2 = :otp_bundles_test_erlang_child_2
      child_3 = :otp_bundles_test_erlang_child_3
      child_4 = :otp_bundles_test_erlang_child_4
      children = [child_1, child_2, child_3, child_4]

      supervisor_source = """
      -module(#{supervisor}).
      -behaviour(supervisor).
      -export([init/1, start_link/1]).
      start_link(X) -> supervisor:start_link(#{supervisor}, X).
      init(X) -> {ok, {{one_for_one, 1, 5}, literals() ++ built(X)}}.
      literals() ->
        [\#{id => a, start => {#{child_1}, start_link, []}},
         {b, {#{child_2}, start_link, []}, permanent, 5000, worker, [#{child_2}]}].
      built(X) ->
        [\#{id => c, start => {#{child_3}, start_link, [X]}},
         {d, {#{child_4}, start_link, [X]}, permanent, 5000, worker, [#{child_4}]}].
      """

      child_sources = for child <- children, do: {child, server_source(child)}
      write_beams([{supervisor, supervisor_source} | child_sources], tmp_dir)

      source = """
      -module(otp_bundles_test_erlang_supervisor_caller).
      -export([f/0]).
      f() ->
        {ok, Pid} = #{supervisor}:start_link(5),
        Results = {gen_server:call(#{child_1}, add), gen_server:call(#{child_2}, add),
          gen_server:call(#{child_3}, add), gen_server:call(#{child_4}, add)},
        {Results, gen_server:stop(Pid)}.
      """

      mfas = [{supervisor, :start_link, 1}, {:gen_server, :call, 2}, {:gen_server, :stop, 1}]

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [
               ok: {{1, 1, 6, 6}, :ok}
             ]
    end

    test "gen_statem that switches to other modules", %{tmp_dir: tmp_dir} do
      statem_1 = :otp_bundles_test_erlang_statem_1
      statem_2 = :otp_bundles_test_erlang_statem_2
      statem_3 = :otp_bundles_test_erlang_statem_3

      statem_1_source = """
      -module(#{statem_1}).
      -behaviour(gen_statem).
      -export([callback_mode/0, init/1, ready/3, start_link/1]).
      start_link(Parent) -> gen_statem:start_link(#{statem_1}, Parent, []).
      callback_mode() -> state_functions.
      init(Parent) -> {ok, ready, {Parent, 0}}.
      ready({call, From}, next, {Parent, N}) ->
        Actions = [{change_callback_module, #{statem_2}}, {reply, From, {first, N}}],
        {next_state, ready, {Parent, N + 1}, Actions}.
      """

      statem_2_source = """
      -module(#{statem_2}).
      -behaviour(gen_statem).
      -export([callback_mode/0, init/1, ready/3]).
      callback_mode() -> state_functions.
      init(_) -> ignore.
      ready({call, From}, next, {Parent, N}) ->
        gen_statem:reply(From, {second, N}),
        {next_state, ready, {Parent, N + 1}, {push_callback_module, #{statem_3}}}.
      """

      statem_3_source = """
      -module(#{statem_3}).
      -behaviour(gen_statem).
      -export([callback_mode/0, handle_event/4, init/1, terminate/3]).
      callback_mode() -> handle_event_function.
      init(_) -> ignore.
      handle_event({call, From}, next, ready, {Parent, N}) ->
        {keep_state, {Parent, N + 1}, [pop_callback_module, {reply, From, {third, N}}]}.
      terminate(Reason, State, {Parent, N}) -> Parent ! {terminated, Reason, State, N}.
      """

      write_beams(
        [{statem_1, statem_1_source}, {statem_2, statem_2_source}, {statem_3, statem_3_source}],
        tmp_dir
      )

      source = """
      -module(otp_bundles_test_erlang_statem_caller).
      -export([f/0]).
      f() ->
        {ok, Pid} = #{statem_1}:start_link(self()),
        Replies = [gen_statem:call(Pid, next) || _ <- [1, 2, 3, 4]],
        ok = gen_statem:stop(Pid),
        {Replies, receive {terminated, _, _, _} = Msg -> Msg after 20000 -> none end}.
      """

      mfas = [{statem_1, :start_link, 1}, {:gen_statem, :call, 2}, {:gen_statem, :stop, 1}]

      assert_all_reached(mfas, [
        {statem_2, :callback_mode, 0},
        {statem_2, :ready, 3},
        {statem_3, :callback_mode, 0},
        {statem_3, :handle_event, 4},
        {statem_3, :terminate, 3}
      ])

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [
               ok: {[first: 0, second: 1, third: 2, second: 3], {:terminated, :normal, :ready, 4}}
             ]
    end

    test "gen_statem whose init/1 switches to another module", %{tmp_dir: tmp_dir} do
      statem_1 = :otp_bundles_test_erlang_init_statem_1
      statem_2 = :otp_bundles_test_erlang_init_statem_2

      statem_1_source = """
      -module(#{statem_1}).
      -behaviour(gen_statem).
      -export([callback_mode/0, init/1, start_link/0]).
      start_link() -> gen_statem:start_link(#{statem_1}, [], []).
      callback_mode() -> state_functions.
      init([]) -> {ok, ready, 5, [{change_callback_module, #{statem_2}}]}.
      """

      statem_2_source = """
      -module(#{statem_2}).
      -behaviour(gen_statem).
      -export([callback_mode/0, init/1, ready/3]).
      callback_mode() -> state_functions.
      init(_) -> ignore.
      ready({call, From}, get, N) -> {keep_state_and_data, [{reply, From, N}]}.
      """

      write_beams([{statem_1, statem_1_source}, {statem_2, statem_2_source}], tmp_dir)

      source = """
      -module(otp_bundles_test_erlang_init_statem_caller).
      -export([f/0]).
      f() ->
        {ok, Pid} = #{statem_1}:start_link(),
        {gen_statem:call(Pid, get), gen_statem:stop(Pid)}.
      """

      mfas = [{statem_1, :start_link, 0}, {:gen_statem, :call, 2}, {:gen_statem, :stop, 1}]

      assert_all_reached(mfas, [{statem_2, :callback_mode, 0}, {statem_2, :ready, 3}])

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [ok: {5, :ok}]
    end

    test "gen_statem that switches to a module with no behaviour attribute", %{tmp_dir: tmp_dir} do
      statem_1 = :otp_bundles_test_erlang_declared_statem
      statem_2 = :otp_bundles_test_erlang_undeclared_statem

      statem_1_source = """
      -module(#{statem_1}).
      -behaviour(gen_statem).
      -export([callback_mode/0, init/1, ready/3, start_link/1]).
      start_link(Parent) -> gen_statem:start_link(#{statem_1}, Parent, []).
      callback_mode() -> state_functions.
      init(Parent) -> {ok, ready, Parent}.
      ready({call, From}, next, _) ->
        {keep_state_and_data, [{change_callback_module, #{statem_2}}, {reply, From, first}]}.
      """

      statem_2_source = """
      -module(#{statem_2}).
      -export([callback_mode/0, handle_event/4, terminate/3]).
      callback_mode() -> handle_event_function.
      handle_event({call, From}, next, ready, _) -> {keep_state_and_data, [{reply, From, second}]}.
      terminate(Reason, State, Parent) -> Parent ! {terminated, Reason, State}.
      """

      write_beams([{statem_1, statem_1_source}, {statem_2, statem_2_source}], tmp_dir)

      source = """
      -module(otp_bundles_test_erlang_undeclared_statem_caller).
      -export([f/0]).
      f() ->
        {ok, Pid} = #{statem_1}:start_link(self()),
        Replies = [gen_statem:call(Pid, next) || _ <- [1, 2]],
        ok = gen_statem:stop(Pid),
        {Replies, receive {terminated, _, _} = Msg -> Msg after 20000 -> none end}.
      """

      mfas = [{statem_1, :start_link, 1}, {:gen_statem, :call, 2}, {:gen_statem, :stop, 1}]

      assert_all_reached(mfas, [
        {statem_2, :callback_mode, 0},
        {statem_2, :handle_event, 4},
        {statem_2, :terminate, 3}
      ])

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [
               ok: {[:first, :second], {:terminated, :normal, :ready}}
             ]
    end

    # Its handler answers for callback_mode/0, init/1 and handle_event/4.
    test "gen_statem with an undefined function handler in place of most callbacks", %{
      tmp_dir: tmp_dir
    } do
      statem = :otp_bundles_test_erlang_handler_statem

      statem_source = """
      -module(#{statem}).
      -export(['$handle_undefined_function'/2, start_link/1, terminate/3]).
      start_link(Parent) -> gen_statem:start_link(#{statem}, Parent, []).
      '$handle_undefined_function'(callback_mode, []) -> handle_event_function;
      '$handle_undefined_function'(init, [Parent]) -> {ok, ready, Parent};
      '$handle_undefined_function'(handle_event, [{call, From}, X, State, _]) ->
        {keep_state_and_data, [{reply, From, {State, X}}]}.
      terminate(Reason, State, Parent) -> Parent ! {terminated, Reason, State}.
      """

      write_beams([{statem, statem_source}], tmp_dir)

      source = """
      -module(otp_bundles_test_erlang_handler_statem_caller).
      -export([f/0]).
      f() ->
        {ok, Pid} = #{statem}:start_link(self()),
        Reply = gen_statem:call(Pid, a),
        ok = gen_statem:stop(Pid),
        {Reply, receive {terminated, _, _} = Msg -> Msg after 20000 -> none end}.
      """

      mfas = [{statem, :start_link, 1}, {:gen_statem, :call, 2}, {:gen_statem, :stop, 1}]

      assert_all_reached(mfas, [
        {statem, :"$handle_undefined_function", 2},
        {statem, :terminate, 3}
      ])

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [
               ok: {{:ready, :a}, {:terminated, :normal, :ready}}
             ]
    end

    test "gen_event handler that swaps itself for another one", %{tmp_dir: tmp_dir} do
      handler_1 = :otp_bundles_test_erlang_handler_1
      handler_2 = :otp_bundles_test_erlang_handler_2
      handler_3 = :otp_bundles_test_erlang_handler_3

      handler_1_source = """
      -module(#{handler_1}).
      -behaviour(gen_event).
      -export([add/1, handle_call/2, handle_event/2, init/1, terminate/2]).
      add(Pid) -> gen_event:add_handler(Pid, #{handler_1}, first).
      init(X) -> {ok, [X]}.
      handle_event(swap, State) -> {swap_handler, args_1, State, #{handler_2}, second}.
      handle_call(_, State) -> {ok, State, State}.
      terminate(Args, State) -> [{terminated, Args} | State].
      """

      handler_2_source = """
      -module(#{handler_2}).
      -behaviour(gen_event).
      -export([handle_call/2, handle_event/2, init/1, terminate/2]).
      init({X, State}) -> {ok, [X | State]}.
      handle_event(Event, State) -> {ok, [Event | State]}.
      handle_call(swap, State) -> {swap_handler, State, args_2, State, {#{handler_3}, 1}, third}.
      terminate(Args, State) -> [{terminated, Args} | State].
      """

      handler_3_source = """
      -module(#{handler_3}).
      -behaviour(gen_event).
      -export([handle_call/2, handle_event/2, init/1]).
      init({X, State}) -> {ok, [X | State]}.
      handle_event(Event, State) -> {ok, [Event | State]}.
      handle_call(state, State) -> {ok, State, State}.
      """

      write_beams(
        [
          {handler_1, handler_1_source},
          {handler_2, handler_2_source},
          {handler_3, handler_3_source}
        ],
        tmp_dir
      )

      source = """
      -module(otp_bundles_test_erlang_handler_caller).
      -export([f/0]).
      f() ->
        {ok, Pid} = gen_event:start_link(),
        ok = #{handler_1}:add(Pid),
        ok = gen_event:sync_notify(Pid, swap),
        ok = gen_event:sync_notify(Pid, a),
        Reply = gen_event:call(Pid, #{handler_2}, swap),
        ok = gen_event:sync_notify(Pid, b),
        {Reply, gen_event:call(Pid, {#{handler_3}, 1}, state), gen_event:stop(Pid)}.
      """

      mfas = [
        {handler_1, :add, 1},
        {:gen_event, :call, 3},
        {:gen_event, :start_link, 0},
        {:gen_event, :stop, 1},
        {:gen_event, :sync_notify, 2}
      ]

      assert_all_reached(mfas, [
        {handler_2, :handle_call, 2},
        {handler_2, :handle_event, 2},
        {handler_2, :init, 1},
        {handler_2, :terminate, 2},
        {handler_3, :handle_call, 2},
        {handler_3, :handle_event, 2},
        {handler_3, :init, 1}
      ])

      reply = [:a, :second, {:terminated, :args_1}, :first]

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [
               ok: {reply, [:b, :third, {:terminated, :args_2} | reply], :ok}
             ]
    end

    test "gen_server with no behaviour attribute", %{tmp_dir: tmp_dir} do
      server = :otp_bundles_test_erlang_undeclared_server

      server_source = """
      -module(#{server}).
      -export([handle_call/3, handle_cast/2, handle_continue/2, handle_info/2, init/1, start_link/1,
        terminate/2]).
      start_link(Parent) -> gen_server:start_link(#{server}, Parent, []).
      init(Parent) -> {ok, {Parent, []}, {continue, a}}.
      handle_continue(X, {Parent, Xs}) -> {noreply, {Parent, [{continue, X} | Xs]}}.
      handle_call(get, _, {Parent, Xs}) -> {reply, Xs, {Parent, Xs}}.
      handle_cast(X, {Parent, Xs}) -> {noreply, {Parent, [{cast, X} | Xs]}}.
      handle_info(X, {Parent, Xs}) -> {noreply, {Parent, [{info, X} | Xs]}}.
      terminate(Reason, {Parent, Xs}) -> Parent ! {terminated, Reason, length(Xs)}.
      """

      write_beams([{server, server_source}], tmp_dir)

      source = """
      -module(otp_bundles_test_erlang_undeclared_server_caller).
      -export([f/0]).
      f() ->
        {ok, Pid} = #{server}:start_link(self()),
        ok = gen_server:cast(Pid, b),
        Pid ! c,
        Reply = gen_server:call(Pid, get),
        ok = gen_server:stop(Pid),
        {Reply, receive {terminated, _, _} = Msg -> Msg after 20000 -> none end}.
      """

      mfas = [
        {server, :start_link, 1},
        {:gen_server, :call, 2},
        {:gen_server, :cast, 2},
        {:gen_server, :stop, 1}
      ]

      assert_all_reached(mfas, [
        {server, :handle_call, 3},
        {server, :handle_cast, 2},
        {server, :handle_continue, 2},
        {server, :handle_info, 2},
        {server, :init, 1},
        {server, :terminate, 2}
      ])

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [
               ok: {[info: :c, cast: :b, continue: :a], {:terminated, :normal, 3}}
             ]
    end

    # Its name and __info__/1 make the server an Elixir module for the call graph.
    test "gen_server of an Elixir module with no behaviour attribute", %{tmp_dir: tmp_dir} do
      server = Hologram.OtpBundlesTest.UndeclaredServer
      starter = :otp_bundles_test_elixir_undeclared_server_starter

      server_source = """
      -module('#{server}').
      -export(['__info__'/1, handle_call/3, handle_info/2, init/1, terminate/2]).
      '__info__'(module) -> '#{server}'.
      init(Parent) -> {ok, {Parent, []}}.
      handle_call(get, _, {Parent, Xs}) -> {reply, Xs, {Parent, Xs}}.
      handle_info(X, {Parent, Xs}) -> {noreply, {Parent, [{info, X} | Xs]}}.
      terminate(Reason, {Parent, Xs}) -> Parent ! {terminated, Reason, length(Xs)}.
      """

      starter_source = """
      -module(#{starter}).
      -export([start_link/1]).
      start_link(Parent) -> gen_server:start_link('#{server}', Parent, []).
      """

      write_beams([{server, server_source}, {starter, starter_source}], tmp_dir)

      source = """
      -module(otp_bundles_test_elixir_undeclared_server_caller).
      -export([f/0]).
      f() ->
        {ok, Pid} = #{starter}:start_link(self()),
        Pid ! a,
        Reply = gen_server:call(Pid, get),
        ok = gen_server:stop(Pid),
        {Reply, receive {terminated, _, _} = Msg -> Msg after 20000 -> none end}.
      """

      mfas = [{starter, :start_link, 1}, {:gen_server, :call, 2}, {:gen_server, :stop, 1}]
      opts = [elixir_modules: [server]]

      callbacks = [
        {server, :handle_call, 3},
        {server, :handle_info, 2},
        {server, :init, 1},
        {server, :terminate, 2}
      ]

      assert callbacks -- reached_mfas(mfas, opts) == []

      js_results = run_js_on_reached(source, mfas, tmp_dir, opts)
      binary = compile_erlang(source)

      assert js_results == [ok: {[info: :a], {:terminated, :normal, 1}}]
      assert js_results == run_beam(binary, f: [])
    end

    test "supervisor with no behaviour attribute", %{tmp_dir: tmp_dir} do
      supervisor = :otp_bundles_test_erlang_undeclared_supervisor
      child = :otp_bundles_test_erlang_undeclared_child

      supervisor_source = """
      -module(#{supervisor}).
      -export([init/1, start_link/1]).
      start_link(X) -> supervisor:start_link(#{supervisor}, X).
      init(X) ->
        {ok, {{one_for_one, 1, 5}, [\#{id => a, start => {#{child}, start_link, [X]}}]}}.
      """

      write_beams(
        [{supervisor, supervisor_source}, {child, server_source(child, behaviour?: false)}],
        tmp_dir
      )

      source = """
      -module(otp_bundles_test_erlang_undeclared_supervisor_caller).
      -export([f/0]).
      f() ->
        {ok, Pid} = #{supervisor}:start_link(5),
        {gen_server:call(#{child}, add), gen_server:stop(Pid)}.
      """

      mfas = [{supervisor, :start_link, 1}, {:gen_server, :call, 2}, {:gen_server, :stop, 1}]

      assert_all_reached(mfas, [
        {supervisor, :init, 1},
        {child, :handle_call, 3},
        {child, :handle_cast, 2},
        {child, :init, 1}
      ])

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [ok: {6, :ok}]
    end

    test "supervisor_bridge with no behaviour attribute", %{tmp_dir: tmp_dir} do
      bridge = :otp_bundles_test_erlang_undeclared_bridge

      bridge_source = """
      -module(#{bridge}).
      -export([init/1, start_link/1, terminate/2]).
      start_link(Parent) -> supervisor_bridge:start_link(#{bridge}, Parent).
      init(Parent) ->
        Child = spawn_link(fun() -> receive stop -> ok end end),
        {ok, Child, {Parent, Child}}.
      terminate(Reason, {Parent, Child}) ->
        Child ! stop,
        Parent ! {terminated, Reason}.
      """

      write_beams([{bridge, bridge_source}], tmp_dir)

      source = """
      -module(otp_bundles_test_erlang_undeclared_bridge_caller).
      -export([f/0]).
      f() ->
        {ok, Pid} = #{bridge}:start_link(self()),
        ok = gen_server:stop(Pid),
        receive {terminated, _} = Msg -> Msg after 20000 -> none end.
      """

      mfas = [{bridge, :start_link, 1}, {:gen_server, :stop, 1}]

      assert_all_reached(mfas, [{bridge, :init, 1}, {bridge, :terminate, 2}])

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [
               ok: {:terminated, :normal}
             ]
    end

    test "gen_event handlers with no behaviour attribute", %{tmp_dir: tmp_dir} do
      handler_1 = :otp_bundles_test_erlang_undeclared_handler_1
      handler_2 = :otp_bundles_test_erlang_undeclared_handler_2
      handler_3 = :otp_bundles_test_erlang_undeclared_handler_3

      handler_1_source = """
      -module(#{handler_1}).
      -export([add/1, handle_call/2, handle_event/2, init/1, swap/1, terminate/2]).
      add(Pid) -> gen_event:add_handler(Pid, #{handler_1}, first).
      swap(Pid) -> gen_event:swap_handler(Pid, {#{handler_1}, args_1}, {#{handler_2}, second}).
      init(X) -> {ok, [X]}.
      handle_event(Event, State) -> {ok, [Event | State]}.
      handle_call(_, State) -> {ok, State, State}.
      terminate(Args, State) -> [{terminated, Args} | State].
      """

      handler_2_source = """
      -module(#{handler_2}).
      -export([handle_call/2, handle_event/2, init/1, terminate/2]).
      init({X, State}) -> {ok, [X | State]}.
      handle_event(swap, State) -> {swap_handler, args_2, State, #{handler_3}, third};
      handle_event(Event, State) -> {ok, [Event | State]}.
      handle_call(_, State) -> {ok, State, State}.
      terminate(Args, State) -> [{terminated, Args} | State].
      """

      handler_3_source = """
      -module(#{handler_3}).
      -export([handle_call/2, handle_event/2, handle_info/2, init/1, terminate/2]).
      init({X, State}) -> {ok, [X | State]}.
      handle_event(Event, State) -> {ok, [Event | State]}.
      handle_info(Msg, State) -> {ok, [{info, Msg} | State]}.
      handle_call(state, State) -> {ok, State, State}.
      terminate(_, _) -> ok.
      """

      write_beams(
        [
          {handler_1, handler_1_source},
          {handler_2, handler_2_source},
          {handler_3, handler_3_source}
        ],
        tmp_dir
      )

      source = """
      -module(otp_bundles_test_erlang_undeclared_handler_caller).
      -export([f/0]).
      f() ->
        {ok, Pid} = gen_event:start_link(),
        ok = #{handler_1}:add(Pid),
        ok = gen_event:sync_notify(Pid, a),
        ok = #{handler_1}:swap(Pid),
        ok = gen_event:sync_notify(Pid, b),
        ok = gen_event:sync_notify(Pid, swap),
        ok = gen_event:sync_notify(Pid, c),
        Pid ! d,
        {gen_event:call(Pid, #{handler_3}, state), gen_event:stop(Pid)}.
      """

      mfas = [
        {handler_1, :add, 1},
        {handler_1, :swap, 1},
        {:gen_event, :call, 3},
        {:gen_event, :start_link, 0},
        {:gen_event, :stop, 1},
        {:gen_event, :sync_notify, 2}
      ]

      assert_all_reached(mfas, [
        {handler_1, :handle_call, 2},
        {handler_1, :handle_event, 2},
        {handler_1, :init, 1},
        {handler_1, :terminate, 2},
        {handler_2, :handle_call, 2},
        {handler_2, :handle_event, 2},
        {handler_2, :init, 1},
        {handler_2, :terminate, 2},
        {handler_3, :handle_call, 2},
        {handler_3, :handle_event, 2},
        {handler_3, :handle_info, 2},
        {handler_3, :init, 1},
        {handler_3, :terminate, 2}
      ])

      state = [
        {:info, :d},
        :c,
        :third,
        {:terminated, :args_2},
        :b,
        :second,
        {:terminated, :args_1},
        :a,
        :first
      ]

      assert assert_reached_like_beam(source, [f: []], mfas, tmp_dir) == [ok: {state, :ok}]
    end

    test "server module that a server only names in its data is not reached", %{tmp_dir: tmp_dir} do
      server_1 = :otp_bundles_test_erlang_data_server_1
      server_2 = :otp_bundles_test_erlang_data_server_2
      statem = :otp_bundles_test_erlang_data_statem

      statem_source = """
      -module(#{statem}).
      -behaviour(gen_statem).
      -export([callback_mode/0, init/1, ready/3, start_link/0]).
      start_link() -> gen_statem:start_link(#{statem}, [], []).
      callback_mode() -> state_functions.
      init([]) -> {ok, ready, [#{server_1}, #{server_2}]}.
      ready({call, From}, _, _) ->
        {keep_state_and_data, [{reply, From, [{module, #{server_1}}, {module, #{server_2}}]}]}.
      """

      write_beams(
        [
          {server_1, server_source(server_1)},
          {server_2, server_source(server_2, behaviour?: false)},
          {statem, statem_source}
        ],
        tmp_dir
      )

      reached_mfas = reached_mfas([{statem, :start_link, 0}])

      assert {statem, :ready, 3} in reached_mfas
      refute Enum.any?(reached_mfas, &(elem(&1, 0) in [server_1, server_2]))
    end

    test "module that only an atom names is not reached", %{tmp_dir: tmp_dir} do
      server_1 = :otp_bundles_test_erlang_named_server_1
      server_2 = :otp_bundles_test_erlang_named_server_2
      caller = :otp_bundles_test_erlang_naming

      caller_source = """
      -module(#{caller}).
      -export([f/0]).
      f() -> {gen_server:call(#{server_1}, add), gen_server:call(#{server_2}, add)}.
      """

      write_beams(
        [
          {server_1, server_source(server_1)},
          {server_2, server_source(server_2, behaviour?: false)},
          {caller, caller_source}
        ],
        tmp_dir
      )

      reached_mfas = reached_mfas([{caller, :f, 0}])

      assert {:gen_server, :call, 2} in reached_mfas
      refute Enum.any?(reached_mfas, &(elem(&1, 0) in [server_1, server_2]))
    end

    # gen_server hands sys its own name, so its vertex is reached from its loop.
    test "kernel_sup leads to no other server" do
      reached_mfas = reached_mfas([{:hologram_kernel, :start_kernel_sup, 0}])

      assert {:supervisor, :init, 1} in reached_mfas

      assert reached_mfas
             |> Enum.filter(&CallGraph.otp_vertex?/1)
             |> Enum.sort() == [
               CallGraph.otp_vertex(:gen_server),
               CallGraph.otp_vertex(:supervisor)
             ]

      # The children of the BEAM's own kernel_sup, which the client's one doesn't start
      start_mfas =
        for {id, _pid, _type, _modules} <- :supervisor.which_children(:kernel_sup) do
          {:ok, %{start: {module, function, args}}} = :supervisor.get_childspec(:kernel_sup, id)
          {module, function, length(args)}
        end

      assert {:kernel_config, :start_link, 0} in start_mfas
      assert Enum.filter(start_mfas, &(&1 in reached_mfas)) == []
    end

    test "elixir_sup and kernel_sup don't lead to each other" do
      elixir_sup_starter = {:hologram_kernel, :start_elixir_sup, 0}
      kernel_sup_starter = {:hologram_kernel, :start_kernel_sup, 0}

      refute kernel_sup_starter in reached_mfas([elixir_sup_starter])
      refute elixir_sup_starter in reached_mfas([kernel_sup_starter])
    end
  end

  # A special process runs its own loop, and sys calls it back on the module it's given. The run checks
  # that it still answers after sys took over its loop and gave it back.
  describe "special processes" do
    # The process answers each {Pid, Msg} with its state.
    defp special_process_source(module, attributes \\ "") do
      """
      -module('#{module}').
      -export([format_status/2, init/2, start_link/1, system_code_change/4, system_continue/3,
        system_get_state/1, system_replace_state/2, system_terminate/4]).
      #{attributes}
      start_link(State) -> proc_lib:start_link('#{module}', init, [self(), State]).
      init(Parent, State) -> proc_lib:init_ack(Parent, {ok, self()}), loop(Parent, [], State).
      loop(Parent, Debug, State) ->
        receive
          {system, From, Request} ->
            sys:handle_system_msg(Request, From, Parent, '#{module}', Debug, State);
          {From, Msg} -> From ! {reply, Msg, State}, loop(Parent, Debug, State)
        end.
      format_status(Opt, [_, SysState, _, _, State]) -> {formatted, Opt, SysState, State}.
      system_code_change(State, _, _, _) -> {ok, State}.
      system_continue(Parent, Debug, State) -> loop(Parent, Debug, State).
      system_get_state(State) -> {ok, {got, State}}.
      system_replace_state(Fun, State) -> NewState = Fun(State), {ok, {replaced, NewState}, NewState}.
      system_terminate(Reason, _, _, State) -> exit({Reason, State}).
      """
    end

    defp assert_special_process_runs(module, tmp_dir, opts) do
      source = """
      -module(otp_bundles_test_special_process_caller).
      -export([f/0]).
      ask(Pid, Msg) ->
        Pid ! {self(), Msg},
        receive {reply, Msg, State} -> State after 20000 -> none end.
      f() ->
        process_flag(trap_exit, true),
        {ok, Pid} = '#{module}':start_link(a),
        First = ask(Pid, 1),
        ok = sys:suspend(Pid),
        Pid ! {self(), 2},
        Suspended = receive {reply, 2, _} -> answered after 50 -> silent end,
        ok = sys:resume(Pid),
        Resumed = receive {reply, 2, State2} -> State2 after 20000 -> none end,
        State = sys:get_state(Pid),
        Replaced = sys:replace_state(Pid, fun(S) -> {b, S} end),
        New = ask(Pid, 3),
        {status, Pid, Module, [_, _, _, _, Status]} = sys:get_status(Pid),
        ok = sys:terminate(Pid, bye),
        Exit = receive {'EXIT', Pid, Reason} -> Reason after 20000 -> none end,
        {First, Suspended, Resumed, State, Replaced, New, Module, Status, Exit}.
      """

      mfas = [
        {module, :start_link, 1},
        {:sys, :get_state, 1},
        {:sys, :get_status, 1},
        {:sys, :replace_state, 2},
        {:sys, :resume, 1},
        {:sys, :suspend, 1},
        {:sys, :terminate, 2}
      ]

      reached_mfas = reached_mfas(mfas, opts)
      assert {module, :format_status, 2} in reached_mfas
      refute {module, :system_code_change, 4} in reached_mfas

      js_results = run_js_on_reached(source, mfas, tmp_dir, opts)
      binary = compile_erlang(source)

      new_state = {:b, :a}

      assert js_results == [
               ok:
                 {:a, :silent, :a, {:got, :a}, {:replaced, new_state}, new_state,
                  {:module, module}, {:formatted, :normal, :running, new_state},
                  {:bye, new_state}}
             ]

      assert js_results == run_beam(binary, f: [])
    end

    test "written in Erlang", %{tmp_dir: tmp_dir} do
      module = :otp_bundles_test_special_process
      write_beams([{module, special_process_source(module)}], tmp_dir)

      assert_special_process_runs(module, tmp_dir, [])
    end

    # Its name and __info__/1 make it an Elixir module for the call graph.
    test "written in Elixir", %{tmp_dir: tmp_dir} do
      module = Hologram.OtpBundlesTest.SpecialProcess

      attributes = """
      -export(['__info__'/1]).
      '__info__'(module) -> '#{module}'.
      """

      write_beams([{module, special_process_source(module, attributes)}], tmp_dir)

      assert_special_process_runs(module, tmp_dir, elixir_modules: [module])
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
      mfas = for {name, arity} <- timer_functions, do: {:timer, name, arity}
      assert_reached_like_beam(source <> @timer_helpers, calls, mfas, tmp_dir)
    end

    # timer declares no behaviour. A run doesn't show a missing handle_info/2 or terminate/2.
    test "the callbacks of timer_server are reached" do
      assert_all_reached([{:timer, :send_interval, 2}], [
        {:timer, :handle_call, 3},
        {:timer, :handle_cast, 2},
        {:timer, :handle_info, 2},
        {:timer, :init, 1},
        {:timer, :terminate, 2}
      ])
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
