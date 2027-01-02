defmodule Hologram.Compiler.Bytecode.OtpServersTest do
  use Hologram.Test.BasicCase, async: true

  import ExUnit.CaptureLog
  import Hologram.Test.BytecodeRunner
  import Hologram.Test.OtpModules, only: [without_translator: 1]

  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # The Elixir modules are the ones the client's log handler uses.
  @otp_modules [
    Enum,
    Inspect.Algebra,
    Inspect.Opts,
    Kernel,
    Logger,
    Logger.Utils,
    Map,
    Process,
    :application,
    :binary,
    :epp,
    :erl_features,
    :erl_scan,
    :erlang,
    :error_logger,
    :gen,
    :gen_server,
    :hologram_logger,
    :io_lib,
    :io_lib_format,
    :io_lib_pretty,
    :lists,
    :logger,
    :logger_backend,
    :logger_config,
    :logger_server,
    :logger_simple_h,
    :maps,
    :proc_lib,
    :sys,
    :unicode
  ]

  # What Logger's translator adds to them.
  @translator_modules [
    Access,
    Application,
    ArithmeticError,
    Code.Identifier,
    Exception,
    Keyword,
    Logger.Translator,
    Macro,
    String
  ]

  # Defines bytecode_runner_js:exit_from_root/2, which sends a process an exit signal from the page's
  # root process, like erlang:exit/2 does in the code of a page.
  @exit_from_root_js """
  Interpreter.defineErlangFunction("bytecode_runner_js", "exit_from_root", 2, (pid, reason) => {
    Scheduler.exitSignal(ERTS.INIT_PID, Scheduler.lookup(pid), reason, "exit");
    return Type.boolean(true);
  });
  """

  # Keeps what's written to the standard devices with the lines printed to the browser console, each text
  # as {device, text}.
  @terminal_js """
  ERTS.standardDevices.terminal = {
    write: (text, device) => printed.push([device, text]),
  };
  """

  @moduletag :tmp_dir

  # OTP's own modules run compiled, with the hand ports of their functions, as in a build. Only in
  # pausable mode, since a spawned process doesn't run during a plain call.
  defp assert_waits_with_otp_like_beam(source, calls, tmp_dir) do
    binary = compile_erlang(source)
    js_results = run_js_with_otp(binary, calls, tmp_dir)

    assert js_results == run_beam(binary, calls)

    js_results
  end

  # The :otp_modules option adds modules to the ones that run compiled. With `translator?: true` they
  # have Logger's translator, like on a page that can change a log handler.
  defp run_js_with_otp(binary, calls, tmp_dir, opts \\ []) do
    {own_opts, run_opts} = Keyword.split(opts, [:otp_modules, :setup_js, :translator?])
    more_modules = Keyword.get(own_opts, :otp_modules, [])
    setup_js = Keyword.get(own_opts, :setup_js, "")
    translator? = Keyword.get(own_opts, :translator?, false)

    otp_modules =
      if translator?,
        do: Enum.uniq(more_modules ++ @translator_modules ++ @otp_modules),
        else: more_modules ++ @otp_modules

    other_modules =
      for module <- otp_modules do
        {^module, binary, _file} = :code.get_object_code(module)

        if module == Logger.Utils and not translator?,
          do: without_translator(binary),
          else: binary
      end

    ported =
      for module <- [:erts_internal | otp_modules],
          {name, arity} <- CompiledErlang.hand_ported_functions(module, @erlang_js_dir) do
        {module, name, arity}
      end

    run_js(
      binary,
      calls,
      tmp_dir,
      Keyword.merge(
        [
          other_modules: other_modules,
          pausable: :all,
          ported: ported ++ CallGraph.manually_ported_elixir_mfas(),
          setup_js: ported_functions_js() <> setup_js
        ],
        run_opts
      )
    )
  end

  # Runs the calls on the client, then returns their results and the lines printed to the browser
  # console, each as {console_method, text}.
  defp run_js_with_console(binary, calls, tmp_dir, opts \\ []) do
    setup_js = console_js()
    opts = Keyword.update(opts, :setup_js, setup_js, &(&1 <> "\n" <> setup_js))
    all_calls = Enum.concat(calls, printed: [])
    results = run_js_with_otp(binary, all_calls, tmp_dir, opts)
    {call_results, [{:ok, printed}]} = Enum.split(results, -1)

    {call_results, printed}
  end

  # Checks that exit signals don't end the server with the given name, and print nothing. Each signal is
  # sent to a new server, before its first run and after it, from a process and from the page's root
  # process. The ask code is an Erlang expression that calls the server.
  defp assert_outlives_exit_signals(name, ask, tmp_dir, otp_modules) do
    source = """
    -module(otp_servers_test_exit_signals).
    -export([f/3, printed/0]).
    printed() -> bytecode_runner_js:printed().
    f(Sender, Reason, before_first_run) ->
      Pid = whereis(#{name}),
      send(Sender, Pid, Reason),
      outlived(Pid);
    f(Sender, Reason, after_first_run) ->
      Pid = whereis(#{name}),
      #{ask},
      send(Sender, Pid, Reason),
      outlived(Pid).
    send(process, Pid, Reason) -> exit(Pid, Reason);
    send(root, Pid, Reason) -> bytecode_runner_js:exit_from_root(Pid, Reason).
    outlived(Pid) ->
      #{ask},
      Outlived = whereis(#{name}) =:= Pid,
      exit(Pid, kill),
      Outlived.
    """

    calls =
      for sender <- [:process, :root],
          reason <- [:my_reason, :normal],
          time <- [:before_first_run, :after_first_run] do
        {:f, [sender, reason, time]}
      end

    {results, printed} =
      source
      |> compile_erlang()
      |> run_js_with_console(calls, tmp_dir,
        otp_modules: otp_modules,
        setup_js: @exit_from_root_js
      )

    assert Enum.zip(calls, results) == Enum.map(calls, &{&1, {:ok, true}})
    assert printed == []
  end

  describe "global" do
    test "prints an error when a process with a name asks for another one", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_global_names).
      -export([f/0, printed/0]).
      printed() -> bytecode_runner_js:printed().
      f() ->
        Result1 = global:register_name(my_name_1, self()),
        Result2 = global:register_name(my_name_2, self()),
        {Result1, Result2, global:whereis_name(my_name_1) =:= self(), global:whereis_name(my_name_2)}.
      """

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console([f: []], tmp_dir, otp_modules: [:global])

      assert results == [ok: {:yes, :no, true, :undefined}]

      assert [error: message] = printed

      assert message =~
               ~r/^\[error\] global: #PID<[0-9.]+> registered under several names: \[:my_name_2, :my_name_1\]\n\z/
    end

    test "prints the error of a refused name from a process of its own", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_refused_name).
      -export([f/0, g/0, printed/0, refused/0, rest/0]).
      printed() -> bytecode_runner_js:printed().
      refused() -> {global:register_name(my_name_2, self()), length(printed())}.
      prepare() ->
        global:register_name(my_name_1, self()),
        logger:set_process_metadata(\#{domain => [otp, sasl]}),
        ok = logger:error("not printed").
      f() ->
        prepare(),
        {refused(), process_info(self(), message_queue_len)}.
      g() ->
        prepare(),
        {otp_servers_test_refused_name_js:call(), process_info(self(), message_queue_len)}.
      rest() -> receive after 50 -> ok end.
      """

      plain_call_js = """
      Interpreter.defineErlangFunction("otp_servers_test_refused_name_js", "call", 0, () =>
        Erlang_Otp_Servers_Test_Refused_Name["refused/0"](),
      );
      """

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console([f: [], g: [], rest: []], tmp_dir,
          otp_modules: [:global],
          setup_js: plain_call_js
        )

      # The caller waits for the text where it can.
      assert results == [
               ok: {{:no, 1}, {:message_queue_len, 0}},
               ok: {{:no, 1}, {:message_queue_len, 0}},
               ok: :ok
             ]

      assert [{:error, text}, {:error, text}] = printed
      assert text =~ "registered under several names"
    end

    # OTP's own suites, run in test/conformance/otp, cover the rest of what the behaviours do with
    # global names.
    test "reaches processes of OTP's behaviours by their names", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_global).
      -export([events/0, kill/0, send/0, server/0, supervisor/0]).
      -export([init/1, handle_call/2, handle_call/3, handle_cast/2, handle_event/2]).
      events() ->
        Name = {global, otp_servers_test_global_events},
        {ok, _Pid} = gen_event:start(Name),
        ok = gen_event:add_handler(Name, otp_servers_test_global, []),
        ok = gen_event:notify(Name, a),
        ok = gen_event:sync_notify(Name, b),
        {gen_event:call(Name, otp_servers_test_global, get), gen_event:stop(Name)}.
      kill() ->
        Name = {otp_servers_test_global, killed},
        {ok, Pid} = gen_server:start({global, Name}, otp_servers_test_global, [], []),
        Before = global:whereis_name(Name) =:= Pid,
        Ref = monitor(process, Pid),
        exit(Pid, kill),
        receive {'DOWN', Ref, process, Pid, killed} -> ok end,
        {Before, global:whereis_name(Name), catch gen_server:call({global, Name}, get)}.
      send() ->
        Name = otp_servers_test_global_send,
        Unknown = (catch global:send(Name, my_msg)),
        yes = global:register_name(Name, self()),
        Known = global:send(Name, my_msg) =:= self(),
        Received = receive my_msg -> true after 0 -> false end,
        global:unregister_name(Name),
        {Unknown, Known, Received}.
      server() ->
        Name = {global, otp_servers_test_global_server},
        {ok, _Pid} = gen_server:start(Name, otp_servers_test_global, [], []),
        ok = gen_server:cast(Name, a),
        {gen_server:call(Name, get), gen_server:stop(Name)}.
      supervisor() ->
        process_flag(trap_exit, true),
        Name = {global, otp_servers_test_global_supervisor},
        {ok, Pid} = supervisor:start_link(Name, otp_servers_test_global, supervisor),
        {error, {already_started, Other}} =
          supervisor:start_link(Name, otp_servers_test_global, supervisor),
        {Other =:= Pid, supervisor:which_children(Name), gen_server:stop(Name)}.
      init(supervisor) -> {ok, {\#{}, []}};
      init(State) -> {ok, State}.
      handle_call(get, State) -> {ok, State, State}.
      handle_call(get, _From, State) -> {reply, State, State}.
      handle_cast(Msg, State) -> {noreply, [Msg | State]}.
      handle_event(Event, State) -> {ok, [Event | State]}.
      """

      binary = compile_erlang(source)
      calls = [events: [], kill: [], send: [], server: [], supervisor: []]
      otp_modules = [:gen_event, :global, :supervisor]

      results = run_js_with_otp(binary, calls, tmp_dir, otp_modules: otp_modules)

      assert results == run_beam(binary, calls)

      killed_name = {:global, {:otp_servers_test_global, :killed}}

      assert results == [
               ok: {[:b, :a], :ok},
               ok:
                 {true, :undefined, {:EXIT, {:noproc, {:gen_server, :call, [killed_name, :get]}}}},
               ok: {{:EXIT, {:badarg, {:otp_servers_test_global_send, :my_msg}}}, true, true},
               ok: {[:a], :ok},
               ok: {true, [], :ok}
             ]
    end

    # Runs f/0 of an Erlang module with the given code and these helpers, on both sides:
    # - hold/2 starts a process that takes the lock with trans/2 and calls the fun in it, once leave/1
    #   told it to. Returns when the process has the lock
    # - leave/1 gives what the process's trans/2 returned or raised
    # - try_lock/1 tries to take the lock once, as another requester, and frees it again
    defp assert_locks_like_beam(module, code, expected, tmp_dir) do
      source = """
      -module(#{module}).
      -export([f/0]).
      #{code}
      hold(Resource, Fun) ->
        Parent = self(),
        Holder = spawn(fun() ->
          Hold = fun() ->
            Parent ! {self(), locked},
            receive leave -> Fun() end
          end,
          Result =
            try global:trans({Resource, self()}, Hold)
            catch Class:Reason -> {Class, Reason}
            end,
          Parent ! {self(), Result}
        end),
        receive {Holder, locked} -> Holder end.
      leave(Holder) ->
        Holder ! leave,
        receive {Holder, Result} -> Result end.
      try_lock(Resource) ->
        global:trans({Resource, self()}, fun() -> entered end, [node()], 0).
      """

      binary = compile_erlang(source)
      results = run_js_with_otp(binary, [f: []], tmp_dir, otp_modules: [:global, :rand])

      assert results == [ok: expected]
      assert results == run_beam(binary, f: [])
    end

    test "trans/2 keeps others out while its fun runs", %{tmp_dir: tmp_dir} do
      code = """
      f() ->
        Resource = otp_servers_test_global_trans,
        Holder = hold(Resource, fun() -> my_result end),
        During = try_lock(Resource),
        Result = leave(Holder),
        {During, Result, try_lock(Resource)}.
      """

      expected = {:aborted, :my_result, :entered}
      assert_locks_like_beam(:otp_servers_test_global_trans, code, expected, tmp_dir)
    end

    test "trans/2 frees the lock when its fun raises", %{tmp_dir: tmp_dir} do
      code = """
      f() ->
        Resource = otp_servers_test_global_raise,
        Holder = hold(Resource, fun() -> error(my_error) end),
        During = try_lock(Resource),
        Result = leave(Holder),
        {During, Result, try_lock(Resource)}.
      """

      expected = {:aborted, {:error, :my_error}, :entered}
      assert_locks_like_beam(:otp_servers_test_global_raise, code, expected, tmp_dir)
    end

    test "trans/2 waits until the holder is done", %{tmp_dir: tmp_dir} do
      code = """
      f() ->
        Resource = otp_servers_test_global_wait,
        Parent = self(),
        Holder = hold(Resource, fun() -> Parent ! {event, left}, ok end),
        spawn(fun() ->
          Parent ! waiting,
          global:trans({Resource, self()}, fun() -> Parent ! {event, entered} end)
        end),
        receive waiting -> ok end,
        receive after 50 -> ok end,
        During = try_lock(Resource),
        ok = leave(Holder),
        First = receive {event, Event1} -> Event1 end,
        Second = receive {event, Event2} -> Event2 end,
        {During, First, Second}.
      """

      expected = {:aborted, :left, :entered}
      assert_locks_like_beam(:otp_servers_test_global_wait, code, expected, tmp_dir)
    end

    test "a taken lock with 0 retries", %{tmp_dir: tmp_dir} do
      code = """
      f() ->
        Resource = otp_servers_test_global_retries,
        Holder = hold(Resource, fun() -> ok end),
        During = ask(Resource),
        ok = leave(Holder),
        {During, ask(Resource)}.
      ask(Resource) ->
        Id = {Resource, self()},
        Trans = global:trans(Id, fun() -> self() ! ran, my_result end, [node()], 0),
        Ran = receive ran -> true after 0 -> false end,
        Set = global:set_lock(Id, [node()], 0),
        global:del_lock(Id, [node()]),
        {Trans, Ran, Set}.
      """

      expected = {{:aborted, false, false}, {:my_result, true, true}}
      assert_locks_like_beam(:otp_servers_test_global_retries, code, expected, tmp_dir)
    end

    test "processes with the same requester ID hold a lock together", %{tmp_dir: tmp_dir} do
      code = """
      f() ->
        Resource = otp_servers_test_global_shared,
        {Pid1, Set1} = share(Resource),
        {Pid2, Set2} = share(Resource),
        Both = try_lock(Resource),
        Deleted1 = delete(Pid1),
        One = try_lock(Resource),
        Deleted2 = delete(Pid2),
        {Set1, Set2, Both, Deleted1, One, Deleted2, try_lock(Resource)}.
      share(Resource) ->
        Parent = self(),
        Id = {Resource, my_requester},
        Pid = spawn(fun() ->
          Parent ! {self(), global:set_lock(Id, [node()], 0)},
          receive delete -> Parent ! {self(), global:del_lock(Id)} end,
          receive stop -> ok end
        end),
        receive {Pid, Set} -> {Pid, Set} end.
      delete(Pid) ->
        Pid ! delete,
        receive {Pid, Deleted} -> Deleted end.
      """

      expected = {true, true, :aborted, true, :aborted, true, :entered}
      assert_locks_like_beam(:otp_servers_test_global_shared, code, expected, tmp_dir)
    end

    # The BEAM's name server sees the exit a bit later than the monitor, so the lock is asked for with
    # retries after the kill.
    test "killing the holder frees its lock", %{tmp_dir: tmp_dir} do
      code = """
      f() ->
        Resource = otp_servers_test_global_kill,
        Holder = hold(Resource, fun() -> ok end),
        Before = try_lock(Resource),
        Ref = monitor(process, Holder),
        exit(Holder, kill),
        receive {'DOWN', Ref, process, Holder, killed} -> ok end,
        {Before, global:trans({Resource, self()}, fun() -> entered end, [node()], 5)}.
      """

      expected = {:aborted, :entered}
      assert_locks_like_beam(:otp_servers_test_global_kill, code, expected, tmp_dir)
    end

    test "a taken lock with and without the own node in the list", %{tmp_dir: tmp_dir} do
      code = """
      f() ->
        Resource = otp_servers_test_global_nodes,
        Holder = hold(Resource, fun() -> ok end),
        Id = {Resource, self()},
        During = {global:set_lock(Id, [], 0), global:set_lock(Id, [node()], 0)},
        ok = leave(Holder),
        {During, try_lock(Resource)}.
      """

      expected = {{true, false}, :entered}
      assert_locks_like_beam(:otp_servers_test_global_nodes, code, expected, tmp_dir)
    end
  end

  describe "logger" do
    test "prints messages in every form", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(otp_servers_test_logger).
      -export([f/0, format_report/1, format_report/2, printed/0]).
      printed() -> bytecode_runner_js:printed().
      f() ->
        [
          logger:error("my string"),
          logger:error("~p and ~ts", [{a, "b"}, <<"c">>]),
          logger:error(fun(X) -> {"lazy ~p", [X]} end, 1),
          logger:error(#{a => 1}),
          logger:error(#{a => 1}, #{report_cb => fun otp_servers_test_logger:format_report/1}),
          logger:error(#{a => 2}, #{report_cb => fun otp_servers_test_logger:format_report/2}),
          logger:error("left out", #{domain => [otp, sasl]}),
          logger:error("~p", [a, b]),
          error_logger:warning_msg("my ~p", [warning])
        ].
      format_report(#{a := A}) -> {"one ~p", [A]}.
      format_report(#{a := A}, #{single_line := false}) -> io_lib:format("two ~p", [A]).
      """

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console([f: []], tmp_dir)

      assert results == [ok: List.duplicate(:ok, 9)]

      assert printed == [
               error: "[error] my string",
               error: ~s'[error] {:a, ~c"b"} and c',
               error: "[error] lazy 1",
               error: "[error] [a: 1]",
               error: "[error] one 1",
               error: "[error] two 2",
               error: ~s'[error] FORMATTER CRASH: {"~p",[a,b]}',
               warn: "[warning] my :warning"
             ]
    end

    test "prints what a message fun gives", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(otp_servers_test_logger_funs).
      -export([bad_return/1, f/0, ignored/1, printed/0, raises/1, string/1, with_metadata/1]).
      printed() -> bytecode_runner_js:printed().
      f() ->
        [logger:error(Fun, my_arg) || Fun <- [
          fun otp_servers_test_logger_funs:string/1,
          fun(X) -> #{a => X} end,
          fun(X) -> [{a, X}] end,
          fun(X) -> {X, #{domain => [otp, sasl]}} end,
          fun otp_servers_test_logger_funs:with_metadata/1,
          fun otp_servers_test_logger_funs:ignored/1,
          fun otp_servers_test_logger_funs:raises/1,
          fun otp_servers_test_logger_funs:bad_return/1
        ]].
      bad_return(_Arg) -> my_atom.
      ignored(_Arg) -> ignore.
      raises(_Arg) -> error(my_error).
      string(my_arg) -> <<"zażółć"/utf8>>.
      with_metadata(Arg) -> {{"~p", [Arg]}, #{a => 1}}.
      """

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console([f: []], tmp_dir)

      assert results == [ok: List.duplicate(:ok, 8)]

      assert printed == [
               error: "[error] zażółć",
               error: "[error] [a: :my_arg]",
               error: "[error] [a: :my_arg]",
               error: "[error] :my_arg",
               error:
                 "[error] LAZY_FUN CRASH: {&:otp_servers_test_logger_funs.raises/1, :my_arg}; " <>
                   "Reason: {:error, :my_error}",
               error:
                 "[error] LAZY_FUN ERROR: {&:otp_servers_test_logger_funs.bad_return/1, :my_arg}; " <>
                   "Returned: :my_atom"
             ]
    end

    test "prints a report whose callback raises as the failure of the formatter", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(otp_servers_test_logger_callback).
      -export([f/0, printed/0, raises/1, raises/2]).
      printed() -> bytecode_runner_js:printed().
      f() ->
        [
          logger:error(\#{a => 1}, \#{report_cb => fun otp_servers_test_logger_callback:raises/1}),
          logger:error([{a, 2}], \#{report_cb => fun otp_servers_test_logger_callback:raises/2}),
          logger:error("still printed")
        ].
      raises(_Report) -> error(my_error).
      raises(_Report, _Config) -> throw(my_value).
      """

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console([f: []], tmp_dir)

      assert results == [ok: [:ok, :ok, :ok]]

      assert printed == [
               error: "[error] FORMATTER CRASH: {report,\#{a => 1}}",
               error: "[error] FORMATTER CRASH: {report,[{a,2}]}",
               error: "[error] still printed"
             ]
    end

    # The message about the failure is logged by another process, so the calls wait for it.
    @failing_source ~S"""
    -module(otp_servers_test_logger_failures).
    -export([bad_format/0, callback/0, format/2, other_formatter/0, printed/0, raises/1, sync_bad_format/0, throws/2, two_arity_callback/0]).
    printed() -> bytecode_runner_js:printed().
    bad_format() -> wait(logger:error("~p", [a, b])).
    callback() ->
      wait(logger:error(#{a => 1}, #{report_cb => fun otp_servers_test_logger_failures:raises/1})).
    format(_Event, _Config) -> exit(my_reason).
    other_formatter() ->
      {ok, Config} = logger:get_handler_config(default),
      Formatter = {otp_servers_test_logger_failures, #{my_key => 1}},
      ets:insert(logger, {{'$handler_config$', default}, Config#{formatter := Formatter}}),
      wait(logger:error("my message")).
    raises(_Report) -> error(my_error).
    sync_bad_format() -> logger:error("~p", [a, b]).
    throws(_Report, _Config) -> throw(my_value).
    two_arity_callback() ->
      wait(logger:error([{a, 2}], #{report_cb => fun otp_servers_test_logger_failures:throws/2})).
    wait(Result) -> receive after 50 -> Result end.
    """

    # Starts the client at the log level, as the page does.
    defp log_level_js(level) do
      """
      const {default: LogLevel} = await import("#{import_url("assets/js/erts/log_level.mjs")}");
      globalThis.Hologram.config.logLevel = "#{level}";
      LogLevel.install();
      """
    end

    test "logs the error that broke a message at the debug level", %{tmp_dir: tmp_dir} do
      {results, printed} =
        @failing_source
        |> compile_erlang()
        |> run_js_with_console(
          [bad_format: [], callback: [], two_arity_callback: []],
          tmp_dir,
          setup_js: log_level_js("debug"),
          stacktraces: true
        )

      assert results == [ok: :ok, ok: :ok, ok: :ok]

      assert [
               error: ~s'[error] FORMATTER CRASH: {"~p",[a,b]}',
               debug: format_text,
               error: "[error] FORMATTER CRASH: {report,\#{a => 1}}",
               debug: callback_text,
               error: "[error] FORMATTER CRASH: {report,[{a,2}]}",
               debug: two_arity_callback_text
             ] = printed

      for text <- [format_text, callback_text, two_arity_callback_text] do
        assert String.starts_with?(
                 text,
                 "[debug] [formatter_crashed: :hologram_logger, config: %{}, log_event: %{"
               )

        # The frames of the handler and the code that logged are left out.
        refute text =~ "{:hologram_logger, :"
        refute text =~ "{:logger_backend,"
      end

      assert format_text =~ ~s'msg: {~c"~p", [:a, :b]}'
      assert format_text =~ "reason: {:error, :badarg, [{:io_lib"

      assert callback_text =~ "msg: {:report, %{a: 1}}"

      assert callback_text =~
               "reason: {:error, :my_error, [{:otp_servers_test_logger_failures, :raises, 1, ["

      assert two_arity_callback_text =~ "msg: {:report, [a: 2]}"

      assert two_arity_callback_text =~
               "reason: {:throw, :my_value, [{:otp_servers_test_logger_failures, :throws, 2, ["
    end

    test "doesn't log the error that broke a message at a level above debug", %{tmp_dir: tmp_dir} do
      {results, printed} =
        @failing_source
        |> compile_erlang()
        |> run_js_with_console([bad_format: [], callback: []], tmp_dir,
          setup_js: log_level_js("info")
        )

      assert results == [ok: :ok, ok: :ok]

      assert printed == [
               error: ~s'[error] FORMATTER CRASH: {"~p",[a,b]}',
               error: "[error] FORMATTER CRASH: {report,\#{a => 1}}"
             ]
    end

    test "a formatter that fails on every message doesn't loop", %{tmp_dir: tmp_dir} do
      {results, printed} =
        @failing_source
        |> compile_erlang()
        |> run_js_with_console([other_formatter: []], tmp_dir,
          setup_js: log_level_js("debug") <> @terminal_js
        )

      assert results == [ok: :ok]

      assert [error: text, debug: debug_text, user: raw_text] = printed

      assert text == ~s'[error] FORMATTER CRASH: {string,"my message"}'

      assert debug_text =~
               "[debug] FORMATTER CRASH: {report,[{formatter_crashed,otp_servers_test_logger_failures}"

      # The event itself, in Erlang syntax.
      assert raw_text =~ "{formatter_crashed,otp_servers_test_logger_failures}"
      assert raw_text =~ "internal_log_event => true"
    end

    # The message about the text is logged by another process, so the calls wait for it.
    @bad_text_source ~S"""
    -module(otp_servers_test_logger_bad_texts).
    -export([bad_report/0, bad_string/0, format/2, other_formatter/0, printed/0, returns_invalid/2, sync_bad_string/0]).
    printed() -> bytecode_runner_js:printed().
    bad_report() ->
      wait(logger:error(#{a => 1}, #{report_cb => fun otp_servers_test_logger_bad_texts:returns_invalid/2})).
    bad_string() -> wait(logger:error(<<255>>)).
    format(_Event, _Config) -> my_atom.
    other_formatter() ->
      ok = logger:set_handler_config(default, formatter, {otp_servers_test_logger_bad_texts, #{my_key => 1}}),
      wait(logger:error("my message")).
    returns_invalid(_Report, _Config) -> [my_atom].
    sync_bad_string() -> logger:error(<<255>>).
    wait(Result) -> receive after 50 -> Result end.
    """

    @bad_text "FORMATTER ERROR: bad return value"

    test "logs why a formatter's text couldn't be used at the debug level", %{tmp_dir: tmp_dir} do
      {results, printed} =
        @bad_text_source
        |> compile_erlang()
        |> run_js_with_console([bad_string: [], bad_report: []], tmp_dir,
          setup_js: log_level_js("debug")
        )

      assert results == [ok: :ok, ok: :ok]

      assert [error: @bad_text, debug: string_text, error: @bad_text, debug: report_text] =
               printed

      for text <- [string_text, report_text] do
        assert String.starts_with?(
                 text,
                 "[debug] [formatter_error: :hologram_logger, config: %{}, log_event: %{"
               )
      end

      assert string_text =~ "msg: {:string, <<255>>}"
      assert string_text =~ ~s'bad_return_value: ["[", "error", "] ", <<255>>]'
      assert string_text =~ ~s'caught: {:throw, {:error, "[error] ", [<<255>>]}, ['

      assert report_text =~ "msg: {:report, %{a: 1}}"
      assert report_text =~ ~s'bad_return_value: ["[", "error", "] ", [:my_atom]]'
      assert report_text =~ "caught: {:error, :badarg, ["
    end

    test "doesn't log why a formatter's text couldn't be used at a level above debug", %{
      tmp_dir: tmp_dir
    } do
      {results, printed} =
        @bad_text_source
        |> compile_erlang()
        |> run_js_with_console([bad_string: [], bad_report: []], tmp_dir,
          setup_js: log_level_js("info")
        )

      assert results == [ok: :ok, ok: :ok]
      assert printed == [error: @bad_text, error: @bad_text]
    end

    test "a formatter whose text can never be used doesn't loop", %{tmp_dir: tmp_dir} do
      {results, printed} =
        @bad_text_source
        |> compile_erlang()
        |> run_js_with_console([other_formatter: []], tmp_dir,
          otp_modules: [:hologram_kernel, :queue],
          setup_js: log_level_js("debug") <> @terminal_js
        )

      assert results == [ok: :ok]
      assert [error: @bad_text, debug: @bad_text, user: raw_text] = printed

      # The event itself, in Erlang syntax.
      assert raw_text =~ "{formatter_error,otp_servers_test_logger_bad_texts}"
      assert raw_text =~ "{bad_return_value,my_atom}"
      assert raw_text =~ "internal_log_event => true"
    end

    test "prints only that a formatter's text couldn't be used with pausable execution off", %{
      tmp_dir: tmp_dir
    } do
      {results, printed} =
        @bad_text_source
        |> compile_erlang()
        |> run_js_with_console([sync_bad_string: []], tmp_dir,
          pausable: nil,
          setup_js: log_level_js("debug") <> "ERTS.scheduler = null;\n"
        )

      assert results == [ok: :ok]
      assert printed == [error: @bad_text]
    end

    test "prints a broken message without its error with pausable execution off", %{
      tmp_dir: tmp_dir
    } do
      {results, printed} =
        @failing_source
        |> compile_erlang()
        |> run_js_with_console([sync_bad_format: []], tmp_dir,
          pausable: nil,
          setup_js: log_level_js("debug") <> "ERTS.scheduler = null;\n"
        )

      assert results == [ok: :ok]
      assert printed == [error: ~s'[error] FORMATTER CRASH: {"~p",[a,b]}']
    end

    # A message fun gets its domain from what it returns first, then from the process, whose metadata is
    # read after the fun ran.
    test "leaves out the reports that Logger does by default", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_logger_domains).
      -export([fun_metadata/0, location/1, metadata/1, printed/0, process/1, raising_fun/1, set_in_fun/1, set_in_raising_fun/1]).
      printed() -> bytecode_runner_js:printed().
      fun_metadata() ->
        Fun = fun(Domain) -> {"from fun", \#{domain => Domain}} end,
        [
          logger:error(Fun, [otp, sasl], \#{domain => [elixir]}),
          logger:error(Fun, [elixir], \#{domain => [otp, sasl]})
        ].
      location(Domain) -> logger:macro_log(\#{domain => Domain}, error, "from location").
      metadata(Domain) -> logger:error("from metadata", \#{domain => Domain}).
      process(Domain) ->
        ok = logger:set_process_metadata(\#{domain => Domain}),
        ok = logger:error("from process"),
        logger:unset_process_metadata().
      raising_fun(Domain) ->
        logger:error(fun(_Arg) -> error(my_error) end, my_arg, \#{domain => Domain}).
      set_in_fun(Domain) ->
        Fun = fun(Arg) -> logger:set_process_metadata(\#{domain => Domain}), Arg end,
        ok = logger:error(Fun, "from process in fun"),
        logger:unset_process_metadata().
      set_in_raising_fun(Domain) ->
        Fun = fun(Arg) -> logger:set_process_metadata(\#{domain => Domain}), error(Arg) end,
        ok = logger:error(Fun, my_arg),
        logger:unset_process_metadata().
      """

      calls = [
        metadata: [[:otp, :sasl]],
        metadata: [[:supervisor_report]],
        metadata: [[:otp]],
        metadata: [[:elixir]],
        location: [[:otp, :sasl]],
        location: [[:elixir]],
        process: [[:otp, :sasl]],
        process: [[:elixir]],
        set_in_fun: [[:otp, :sasl]],
        set_in_fun: [[:elixir]],
        raising_fun: [[:otp, :sasl]],
        set_in_raising_fun: [[:otp, :sasl]],
        fun_metadata: []
      ]

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console(calls, tmp_dir)

      assert {{:ok, [:ok, :ok]}, other_results} = List.pop_at(results, -1)
      assert other_results == List.duplicate({:ok, :ok}, 12)

      assert printed == [
               error: "[error] from metadata",
               error: "[error] from metadata",
               error: "[error] from location",
               error: "[error] from process",
               error: "[error] from process in fun",
               error: "[error] from fun"
             ]
    end

    test "prints a message of each level from notice, the one OTP starts with", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(otp_servers_test_logger_levels).
      -export([f/1, printed/0]).
      printed() -> bytecode_runner_js:printed().
      f(Level) ->
        ok = logger:Level("one"),
        ok = logger:Level("two ~p", [2]),
        ok = logger:Level("three ~p", [3], \#{a => 1}),
        ok = logger:log(Level, "four"),
        logger:macro_log(\#{line => 1}, Level, "five").
      """

      methods = [
        emergency: :error,
        alert: :error,
        critical: :error,
        error: :error,
        warning: :warn,
        notice: :info
      ]

      calls = for {level, _method} <- methods, do: {:f, [level]}

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console(calls, tmp_dir)

      assert results == List.duplicate({:ok, :ok}, 6)

      texts = ["one", "two 2", "three 3", "four", "five"]

      expected =
        for {level, method} <- methods, text <- texts do
          {method, "[#{level}] #{text}"}
        end

      assert printed == expected
    end

    # On the server Logger's handler leaves it out, since the other node prints it.
    test "prints a message whose group leader is on another node", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_logger_remote).
      -export([f/0, printed/0]).
      printed() -> bytecode_runner_js:printed().
      f() ->
        Pid = otp_servers_test_logger_js:remote_pid(),
        {node(Pid) =:= node(), logger:error("from afar", \#{gl => Pid})}.
      """

      setup_js = """
      Interpreter.defineErlangFunction("otp_servers_test_logger_js", "remote_pid", 0, () =>
        Type.pid("my_node@my_host", [0, 11, 0]),
      );
      """

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console([f: []], tmp_dir, setup_js: setup_js)

      assert results == [ok: {false, :ok}]
      assert printed == [error: "[error] from afar"]
    end

    test "keeps the metadata of the process", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_logger_metadata).
      -export([f/0]).
      f() ->
        First = logger:get_process_metadata(),
        ok = logger:update_process_metadata(\#{a => 1}),
        Second = logger:get_process_metadata(),
        ok = logger:update_process_metadata(\#{a => 2, b => 3}),
        Third = logger:get_process_metadata(),
        ok = logger:set_process_metadata(\#{c => 4}),
        Fourth = logger:get_process_metadata(),
        ok = logger:unset_process_metadata(),
        {First, Second, Third, Fourth, logger:get_process_metadata()}.
      """

      binary = compile_erlang(source)
      results = run_js_with_otp(binary, [f: []], tmp_dir)

      assert results == [ok: {:undefined, %{a: 1}, %{a: 2, b: 3}, %{c: 4}, :undefined}]
      assert results == run_beam(binary, f: [])
    end

    test "follows the level of the process", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_logger_process_level).
      -export([f/1, printed/0]).
      printed() -> bytecode_runner_js:printed().
      f(Level) ->
        ok = 'Elixir.Logger':put_process_level(self(), Level),
        ok = logger:error("error at ~p", [Level]),
        ok = logger:warning("warning at ~p", [Level]),
        'Elixir.Logger':delete_process_level(self()).
      """

      # :my_level isn't a level. The client's filter lets the messages through then and isn't removed.
      levels = [:error, :all, :none, :my_level, :error]

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console(Enum.map(levels, &{:f, [&1]}), tmp_dir)

      assert results == List.duplicate({:ok, :ok}, 5)

      assert printed == [
               error: "[error] error at :error",
               error: "[error] error at :all",
               warn: "[warning] warning at :all",
               error: "[error] error at :my_level",
               warn: "[warning] warning at :my_level",
               error: "[error] error at :error"
             ]
    end

    @waiting_source """
    -module(otp_servers_test_logger_waits).
    -export([log_callback/0, log_fun/0, printed/0, rest/0, sync/1, wait/1, wait_for_format/1]).
    printed() -> bytecode_runner_js:printed().
    log_callback() -> logger:error(\#{a => 1}, \#{report_cb => fun otp_servers_test_logger_waits:wait_for_format/1}).
    log_fun() -> logger:error(fun otp_servers_test_logger_waits:wait/1, my_arg).
    rest() -> receive after 50 -> ok end.
    sync(Name) -> [otp_servers_test_logger_js:call(Name)].
    wait(Arg) ->
      Parent = self(),
      Pid = spawn(fun() -> Parent ! {self(), Arg} end),
      receive {Pid, Result} -> {"waited for ~p", [Result]} end.
    wait_for_format(Report) -> wait(Report).
    """

    @sync_js """
    Interpreter.defineErlangFunction("otp_servers_test_logger_js", "call", 1, (name) =>
      Erlang_Otp_Servers_Test_Logger_Waits[`${name.value}/0`](),
    );
    """

    test "a message fun and a report callback can wait", %{tmp_dir: tmp_dir} do
      {results, printed} =
        @waiting_source
        |> compile_erlang()
        |> run_js_with_console([log_fun: [], log_callback: []], tmp_dir)

      assert results == [ok: :ok, ok: :ok]

      assert printed == [
               error: "[error] waited for :my_arg",
               error: "[error] waited for %{a: 1}"
             ]
    end

    test "a message fun and a report callback that wait in code that can't", %{tmp_dir: tmp_dir} do
      {results, printed} =
        @waiting_source
        |> compile_erlang()
        |> run_js_with_console([sync: [:log_fun], sync: [:log_callback]], tmp_dir,
          setup_js: @sync_js
        )

      assert results == [ok: [:ok], ok: [:ok]]

      assert [error: fun_text, error: callback_text] = printed

      assert fun_text =~
               "[error] LAZY_FUN CRASH: {&:otp_servers_test_logger_waits.wait/1, :my_arg}; " <>
                 "Reason: {:error,"

      assert fun_text =~ "Hologram.MisuseError"

      assert fun_text =~
               "can't wait for a message here, because it was called from code that can't wait."

      assert callback_text == "[error] FORMATTER CRASH: {report,\#{a => 1}}"
    end

    test "logs the error of a report callback that waits in code that can't", %{tmp_dir: tmp_dir} do
      {results, printed} =
        @waiting_source
        |> compile_erlang()
        |> run_js_with_console([sync: [:log_callback], rest: []], tmp_dir,
          setup_js: log_level_js("debug") <> @sync_js
        )

      assert results == [ok: [:ok], ok: :ok]

      assert [error: "[error] FORMATTER CRASH: {report,\#{a => 1}}", debug: debug_text] = printed
      assert debug_text =~ ~r/reason: \{:error, %.*Hologram\.MisuseError/
    end
  end

  # On the BEAM all code can wait, so the expected results are written out.
  describe "log events of code that can't wait" do
    @settings_modules [List, :hologram_kernel, :queue]

    # The plain call runs the exported function with no args from JS, like a template's code. The
    # handler, the filter and the formatter wait for a message before they answer.
    @plain_call_js """
    Interpreter.defineErlangFunction("otp_servers_test_log_events_js", "call", 1, (name) =>
      Erlang_Otp_Servers_Test_Log_Events[`${name.value}/0`](),
    );
    """

    # In both_kinds/0, the process is done with the second event only after the handler returns, so the
    # test waits before it logs the third.
    @log_events_source ~S"""
    -module(otp_servers_test_log_events).
    -export([both_kinds/0, failing/0, filtered/0, formatted/0, handled/0, in_order/0, only_handler/0, printed/0, process_level/0]).
    -export([removed_filter/0, removed_handler/0]).
    -export([log_first_second/0, log_warning_error/0]).
    -export([filter/2, format/2, log/2]).
    printed() -> bytecode_runner_js:printed().
    plain_call(Name) -> otp_servers_test_log_events_js:call(Name).
    log_first_second() ->
      Results = [logger:error("first"), logger:error("second")],
      {Results, printed()}.
    log_warning_error() -> [logger:warning("warning"), logger:error("error")].
    wait() ->
      Parent = self(),
      Pid = spawn(fun() -> Parent ! {self(), done} end),
      receive {Pid, done} -> ok end.
    text({string, Text}) -> Text.
    log(_Event, #{config := fails}) -> error(my_error);
    log(#{msg := Msg}, #{config := Parent}) ->
      wait(),
      Parent ! {handled, self(), text(Msg)}.
    filter(#{msg := Msg} = Event, Stopped) ->
      wait(),
      case text(Msg) of
        Stopped -> stop;
        _ -> Event
      end.
    format(#{msg := Msg}, _Config) ->
      wait(),
      ["formatted ", text(Msg)].
    add_handler(Config) -> ok = logger:add_handler(my_handler, otp_servers_test_log_events, #{config => Config}).
    handled() -> receive {handled, Pid, Text} -> {Pid, Text} after 200 -> nothing end.
    handled_texts() ->
      case handled() of
        nothing -> [];
        {_Pid, Text} -> [Text | handled_texts()]
      end.
    both_kinds() ->
      add_handler(self()),
      Plain = plain_call(log_first_second),
      {Pid1, Text1} = handled(),
      {Pid2, Text2} = handled(),
      receive after 1 -> ok end,
      ok = logger:error("third"),
      {Pid3, Text3} = handled(),
      LogEvents = whereis(hologram_log_events),
      {Plain, {Pid1 =:= LogEvents, Text1}, {Pid2 =:= LogEvents, Text2}, {Pid3 =:= self(), Text3}}.
    in_order() ->
      add_handler(self()),
      plain_call(log_first_second),
      ok = logger:error("third"),
      plain_call(log_first_second),
      handled_texts().
    plain_call_in_place() ->
      Plain = plain_call(log_first_second),
      {Plain, lists:member(hologram_log_events, registered())}.
    removed_filter() ->
      ok = logger:remove_primary_filter(logger_process_level),
      plain_call_in_place().
    removed_handler() ->
      ok = logger:remove_handler(default),
      plain_call_in_place().
    only_handler() ->
      add_handler(self()),
      ok = logger:remove_handler(default),
      {plain_call(log_first_second), handled_texts()}.
    failing() ->
      add_handler(fails),
      Plain = plain_call(log_first_second),
      receive after 50 -> ok end,
      {Plain, logger:get_handler_ids()}.
    filtered() ->
      ok = logger:add_primary_filter(my_filter, {fun otp_servers_test_log_events:filter/2, "first"}),
      add_handler(self()),
      {plain_call(log_first_second), handled_texts()}.
    formatted() ->
      ok = logger:set_handler_config(default, formatter, {otp_servers_test_log_events, #{}}),
      Plain = plain_call(log_first_second),
      receive after 50 -> ok end,
      Plain.
    process_level() ->
      add_handler(self()),
      'Elixir.Logger':put_process_level(self(), error),
      plain_call(log_warning_error),
      WithLevel = handled_texts(),
      'Elixir.Logger':delete_process_level(self()),
      plain_call(log_warning_error),
      {WithLevel, handled_texts()}.
    """

    defp run_log_events(function, tmp_dir) do
      {[result], printed} =
        @log_events_source
        |> compile_erlang()
        |> run_js_with_console([{function, []}], tmp_dir,
          otp_modules: @settings_modules,
          setup_js: @terminal_js <> @plain_call_js
        )

      {result, printed}
    end

    test "reach a handler that waits, in order, and the console before the log call returns", %{
      tmp_dir: tmp_dir
    } do
      {result, printed} = run_log_events(:both_kinds, tmp_dir)

      printed_in_call = [error: "[error] first", error: "[error] second"]

      assert result ==
               {:ok,
                {{[:ok, :ok], printed_in_call}, {true, ~c"first"}, {true, ~c"second"},
                 {true, ~c"third"}}}

      assert printed == Enum.concat(printed_in_call, error: "[error] third")
    end

    test "reach a handler before the later events of the same process, which can wait", %{
      tmp_dir: tmp_dir
    } do
      assert {{:ok, [~c"first", ~c"second", ~c"third", ~c"first", ~c"second"]}, _printed} =
               run_log_events(:in_order, tmp_dir)
    end

    # A page that can only remove a handler or a filter doesn't have the process.
    test "stay where they are on a page that only removed a handler or a filter", %{
      tmp_dir: tmp_dir
    } do
      printed = [error: "[error] first", error: "[error] second"]

      assert run_log_events(:removed_filter, tmp_dir) ==
               {{:ok, {{[:ok, :ok], printed}, false}}, printed}

      assert run_log_events(:removed_handler, tmp_dir) == {{:ok, {{[:ok, :ok], []}, false}}, []}
    end

    test "reach a handler of a page without the default one", %{tmp_dir: tmp_dir} do
      assert run_log_events(:only_handler, tmp_dir) ==
               {{:ok, {{[:ok, :ok], []}, [~c"first", ~c"second"]}}, []}
    end

    test "remove a handler that fails", %{tmp_dir: tmp_dir} do
      {result, printed} = run_log_events(:failing, tmp_dir)

      assert {:ok, {{[:ok, :ok], [_first, _second]}, [:default]}} = result

      # OTP prints the next two without the log handlers, and logs the last one.
      assert [
               {:error, "[error] first"},
               {:error, "[error] second"},
               {:standard_error, "Logger - error: "},
               {:user, "{removed_failing_handler,my_handler}\n"},
               {:debug, debug_text}
             ] = printed

      assert debug_text =~ "reason: {:error, :my_error,"
    end

    test "aren't printed when a filter of the app stops them", %{tmp_dir: tmp_dir} do
      assert run_log_events(:filtered, tmp_dir) ==
               {{:ok, {{[:ok, :ok], []}, [~c"second"]}}, [error: "[error] second"]}
    end

    test "are printed with a formatter that waits", %{tmp_dir: tmp_dir} do
      assert run_log_events(:formatted, tmp_dir) ==
               {{:ok, {[:ok, :ok], []}}, [error: "formatted first", error: "formatted second"]}
    end

    test "are stopped by the level of the process that logs them", %{tmp_dir: tmp_dir} do
      {result, printed} = run_log_events(:process_level, tmp_dir)

      assert result == {:ok, {[~c"error"], [~c"warning", ~c"error"]}}

      assert printed == [
               error: "[error] error",
               warn: "[warning] warning",
               error: "[error] error"
             ]
    end

    test "exit signals and other messages don't end their server", %{tmp_dir: tmp_dir} do
      ask = "hologram_log_events ! my_message, receive after 1 -> ok end"

      assert_outlives_exit_signals(:hologram_log_events, ask, tmp_dir, @settings_modules)
    end
  end

  # The expected results are written out, since only the client has a default handler of its own. What both
  # sides have is compared in Differential.LoggerServerTest.
  describe "logger settings" do
    test "of the default handler are changed and read", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(otp_servers_test_default_handler_settings).
      -export([f/0, printed/0, stop/2]).
      printed() -> bytecode_runner_js:printed().
      stop(_Event, _Arg) -> stop.
      f() ->
        Ids = logger:get_handler_ids(),
        Initial = logger:get_handler_config(default),
        ok = logger:set_handler_config(default, level, error),
        logger:warning("below the level"),
        logger:error("at the level"),
        ok = logger:update_handler_config(default, #{level => all, my_key => 1}),
        ok = logger:update_formatter_config(default, my_option, 2),
        Updated = logger:get_handler_config(default),
        logger:warning("below the old level"),
        Filter = {fun otp_servers_test_default_handler_settings:stop/2, my_arg},
        ok = logger:add_handler_filter(default, my_filter, Filter),
        Exists = logger:add_handler_filter(default, my_filter, Filter),
        logger:error("filtered out"),
        ok = logger:remove_handler_filter(default, my_filter),
        logger:error("let through"),
        NewId = logger:set_handler_config(default, id, other),
        ok = logger:set_handler_config(default, #{formatter => {hologram_logger, #{}}}),
        {Ids, Initial, Updated, Exists, NewId, logger:get_handler_config(default)}.
      """

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console([f: []], tmp_dir, otp_modules: @settings_modules)

      config = %{
        filter_default: :log,
        filters: [],
        formatter: {:hologram_logger, %{}},
        id: :default,
        level: :all,
        module: :hologram_logger
      }

      updated_config =
        Map.merge(config, %{formatter: {:hologram_logger, %{my_option: 2}}, my_key: 1})

      assert results == [
               ok:
                 {[:default], {:ok, config}, {:ok, updated_config},
                  {:error, {:already_exist, :my_filter}},
                  {:error, {:illegal_config_change, %{id: :default}, %{id: :other}}},
                  {:ok, config}}
             ]

      assert printed == [
               error: "[error] at the level",
               warn: "[warning] below the old level",
               error: "[error] let through"
             ]
    end

    test "give the default handler a formatter of the app, or silence it", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(otp_servers_test_app_formatter).
      -export([check_config/1, f/0, format/2, printed/0]).
      printed() -> bytecode_runner_js:printed().
      check_config(#{prefix := _Prefix}) -> ok;
      check_config(_Config) -> {error, my_reason}.
      format(#{level := Level, msg := {string, Text}}, #{prefix := Prefix}) ->
        [Prefix, atom_to_list(Level), ": ", Text].
      f() ->
        Module = otp_servers_test_app_formatter,
        Rejected = logger:set_handler_config(default, formatter, {Module, #{}}),
        logger:error("with the old formatter"),
        ok = logger:set_handler_config(default, formatter, {Module, #{prefix => "> "}}),
        logger:error("with the new one"),
        ok = logger:set_handler_config(default, level, none),
        logger:emergency("with no handler"),
        Rejected.
      """

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console([f: []], tmp_dir, otp_modules: @settings_modules)

      assert results == [ok: {:error, :my_reason}]

      assert printed == [
               error: "[error] with the old formatter",
               error: "> error: with the new one"
             ]
    end

    test "lose a handler that fails", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(otp_servers_test_failing_handler).
      -export([f/0, log/2, printed/0]).
      printed() -> bytecode_runner_js:printed().
      log(_Event, _Config) -> error(my_error).
      f() ->
        ok = logger:set_primary_config(level, notice),
        ok = logger:add_handler(my_handler, otp_servers_test_failing_handler, #{}),
        Before = lists:sort(logger:get_handler_ids()),
        ok = logger:error("first"),
        After = logger:get_handler_ids(),
        ok = logger:error("second"),
        {Before, After}.
      """

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console([f: []], tmp_dir,
          otp_modules: @settings_modules,
          setup_js: @terminal_js
        )

      assert results == [ok: {[:default, :my_handler], [:default]}]

      # OTP prints the first two, without the log handlers.
      assert printed == [
               standard_error: "Logger - error: ",
               user: "{removed_failing_handler,my_handler}\n",
               error: "[error] first",
               error: "[error] second"
             ]
    end

    test "lose a primary filter that fails", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(otp_servers_test_failing_filter).
      -export([bad_value/2, f/1, printed/0, raises/2]).
      printed() -> bytecode_runner_js:printed().
      raises(_Event, _Arg) -> error(my_error).
      bad_value(_Event, _Arg) -> my_value.
      f(Name) ->
        ok = logger:set_primary_config(level, notice),
        ok = logger:add_primary_filter(Name, {fun otp_servers_test_failing_filter:Name/2, my_arg}),
        Before = has_filter(Name),
        ok = logger:error("first"),
        After = has_filter(Name),
        ok = logger:error("second"),
        {Before, After}.
      has_filter(Name) ->
        #{filters := Filters} = logger:get_primary_config(),
        lists:keymember(Name, 1, Filters).
      """

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console([f: [:raises], f: [:bad_value]], tmp_dir,
          otp_modules: @settings_modules,
          setup_js: @terminal_js
        )

      assert results == [ok: {true, false}, ok: {true, false}]

      # OTP prints the first two of each, without the log handlers.
      assert printed == [
               standard_error: "Logger - error: ",
               user: "{removed_failing_filter,raises}\n",
               error: "[error] first",
               error: "[error] second",
               standard_error: "Logger - error: ",
               user: "{removed_failing_filter,bad_value}\n",
               error: "[error] first",
               error: "[error] second"
             ]
    end

    test "stay when the server ends, and a new one starts", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(otp_servers_test_logger_killed).
      -export([f/0]).
      f() ->
        Before = lists:member(logger, registered()),
        ok = logger:set_primary_config(level, error),
        ok = logger:set_module_level(my_module, debug),
        Pid = whereis(logger),
        exit(Pid, kill),
        Registered = lists:member(logger, registered()),
        #{level := Level} = logger:get_primary_config(),
        ModuleLevels = logger:get_module_level(),
        Set = logger:set_primary_config(level, info),
        #{level := NewLevel} = logger:get_primary_config(),
        {Before, Registered, Level, ModuleLevels, Set, NewLevel, whereis(logger) =:= Pid}.
      """

      results =
        source
        |> compile_erlang()
        |> run_js_with_otp([f: []], tmp_dir, otp_modules: @settings_modules)

      assert results == [ok: {false, false, :error, [my_module: :debug], :ok, :info, false}]
    end

    test "exit signals don't end their server", %{tmp_dir: tmp_dir} do
      ask = "ok = logger:set_primary_config(level, notice)"

      assert_outlives_exit_signals(:logger, ask, tmp_dir, @settings_modules)
    end
  end

  describe "proc_lib" do
    test "spawn_link/1 with a fun", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_spawn_link).
      -export([local/1, external/0, report/0]).
      local(Tag) ->
        Parent = self(),
        Child = proc_lib:spawn_link(fun() ->
          Parent ! {
            self(),
            Tag,
            get('$ancestors') =:= [Parent],
            get('$initial_call'),
            process_info(self(), links) =:= {links, [Parent]}
          }
        end),
        receive {Child, Tag, Ancestors, InitialCall, Linked} ->
          {Tag, Ancestors, InitialCall, Linked}
        end.
      external() ->
        true = register(otp_servers_test_parent, self()),
        Child = proc_lib:spawn_link(fun otp_servers_test_spawn_link:report/0),
        Result = receive {Child, InitialCall} -> InitialCall end,
        unregister(otp_servers_test_parent),
        Result.
      report() ->
        otp_servers_test_parent ! {self(), get('$initial_call')}.
      """

      assert [
               {:ok, {:my_tag, true, {:otp_servers_test_spawn_link, _name, 0}, true}},
               {:ok, {:otp_servers_test_spawn_link, :report, 0}}
             ] =
               assert_waits_with_otp_like_beam(
                 source,
                 [local: [:my_tag], external: []],
                 tmp_dir
               )
    end
  end

  describe "gen_server" do
    # Each message is sent only once the server is asleep, so it has to wake the server up.
    test "a hibernating server handles its next message", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_hibernate).
      -behaviour(gen_server).
      -export([f/0, init/1, handle_call/3, handle_cast/2, handle_info/2]).
      f() ->
        {ok, Pid} = gen_server:start_link(otp_servers_test_hibernate, [init], []),
        AfterInit = ask(Pid),
        AfterCall = ask(Pid),
        wait_until_asleep(Pid, 5000),
        ok = gen_server:cast(Pid, cast),
        AfterCast = ask(Pid),
        wait_until_asleep(Pid, 5000),
        Pid ! info,
        AfterInfo = ask(Pid),
        {AfterInit, AfterCall, AfterCast, AfterInfo}.
      ask(Pid) ->
        wait_until_asleep(Pid, 5000),
        gen_server:call(Pid, call, infinity).
      wait_until_asleep(_Pid, 0) -> exit(awake);
      wait_until_asleep(Pid, N) ->
        case process_info(Pid, [status, message_queue_len]) of
          [{status, waiting}, {message_queue_len, 0}] -> ok;
          _Other ->
            receive after 1 -> ok end,
            wait_until_asleep(Pid, N - 1)
        end.
      init(Log) -> {ok, Log, hibernate}.
      handle_call(call, _From, Log) -> {reply, Log, [call | Log], hibernate}.
      handle_cast(cast, Log) -> {noreply, [cast | Log], hibernate}.
      handle_info(info, Log) -> {noreply, [info | Log], hibernate}.
      """

      assert assert_waits_with_otp_like_beam(source, [f: []], tmp_dir) == [
               {:ok,
                {
                  [:init],
                  [:call, :init],
                  [:cast, :call, :call, :init],
                  [:info, :call, :cast, :call, :call, :init]
                }}
             ]
    end

    # The server collects garbage instead of going to sleep then.
    test "a server that hibernates with a message waiting handles it", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_hibernate_waiting).
      -behaviour(gen_server).
      -export([f/0, init/1, handle_call/3, handle_cast/2, handle_info/2]).
      f() ->
        {ok, _Pid} = gen_server:start_link(otp_servers_test_hibernate_waiting, self(), []),
        receive {log, Log} -> Log end.
      init(Parent) ->
        self() ! from_init,
        {ok, {Parent, [init]}, hibernate}.
      handle_info(from_init, {Parent, Log}) ->
        gen_server:cast(self(), from_info),
        {noreply, {Parent, [from_init | Log]}, hibernate};
      handle_info(from_cast, {Parent, Log}) ->
        Parent ! {log, [from_cast | Log]},
        {noreply, {Parent, Log}, hibernate}.
      handle_cast(from_info, {Parent, Log}) ->
        self() ! from_cast,
        {noreply, {Parent, [from_info | Log]}, hibernate}.
      handle_call(_Request, _From, State) -> {reply, ok, State}.
      """

      assert assert_waits_with_otp_like_beam(source, [f: []], tmp_dir) == [
               ok: [:from_cast, :from_info, :from_init, :init]
             ]
    end

    test "a crashing server keeps its exit reason and prints its report", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_crash).
      -behaviour(gen_server).
      -export([crash/0, stop/0, printed/0, init/1, handle_call/3, handle_cast/2]).
      printed() -> bytecode_runner_js:printed().
      crash() -> run(crash).
      stop() -> run(stop).
      run(Msg) ->
        {ok, Pid} = gen_server:start({local, otp_servers_test_crash}, otp_servers_test_crash, my_state, []),
        Ref = monitor(process, Pid),
        gen_server:cast(Pid, Msg),
        receive
          {'DOWN', Ref, process, Pid, {Reason, [{M, F, _, _} | _]}} -> {crashed, Reason, M, F};
          {'DOWN', Ref, process, Pid, Reason} -> {stopped, Reason}
        end.
      init(State) -> {ok, State}.
      handle_call(_Request, _From, State) -> {reply, ok, State}.
      handle_cast(crash, State) -> {noreply, State + 1};
      handle_cast(stop, State) -> {stop, my_reason, State}.
      """

      binary = compile_erlang(source)
      calls = [crash: [], stop: []]

      {results, printed} = run_js_with_console(binary, calls, tmp_dir)

      # The server prints its reports to the log.
      {beam_results, _log} = with_log(fn -> run_beam(binary, calls) end)
      assert results == beam_results

      assert [
               ok: {:crashed, :badarith, _module, _function},
               ok: {:stopped, :my_reason}
             ] = results

      assert [error: crash_report, error: stop_report] = printed

      assert crash_report ==
               "[error] GenServer :otp_servers_test_crash terminating\n" <>
                 "** (ArithmeticError) bad argument in arithmetic expression\n" <>
                 "    :erlang.+(:my_state, 1)\n" <>
                 "Last message: {:\"$gen_cast\", :crash}\nState: :my_state"

      assert stop_report ==
               "[error] GenServer :otp_servers_test_crash terminating\n** (stop) :my_reason\n" <>
                 "Last message: {:\"$gen_cast\", :stop}\nState: :my_state"

      # The default handler prints an event that is translated the same.
      assert run_js_with_console(binary, calls, tmp_dir, translator?: true) == {results, printed}
    end

    test "a crashing server prints the text that a filter of the default handler gives its report",
         %{
           tmp_dir: tmp_dir
         } do
      source = ~S"""
      -module(otp_servers_test_filtered_crash).
      -behaviour(gen_server).
      -export([f/1, hide/2, printed/0, init/1, handle_call/3, handle_cast/2, own_text/1]).
      printed() -> bytecode_runner_js:printed().
      f(Change) ->
        Filter = {fun otp_servers_test_filtered_crash:hide/2, Change},
        ok = logger:add_handler_filter(default, my_filter, Filter),
        {ok, Pid} = gen_server:start(otp_servers_test_filtered_crash, my_secret, []),
        Ref = monitor(process, Pid),
        gen_server:cast(Pid, stop),
        receive {'DOWN', Ref, process, Pid, Reason} -> Reason end.
      hide(#{msg := {report, #{elixir_translation := Text} = Report}} = Event, text) ->
        NewText = binary:replace(unicode:characters_to_binary(Text), <<"my_secret">>, <<"hidden">>),
        Event#{msg := {report, Report#{elixir_translation := NewText}}};
      hide(#{meta := Meta} = Event, callback) ->
        Event#{meta := Meta#{report_cb := fun otp_servers_test_filtered_crash:own_text/1}}.
      own_text(#{label := Label}) -> {"my text for ~p", [Label]}.
      init(State) -> {ok, State}.
      handle_call(_Request, _From, State) -> {reply, ok, State}.
      handle_cast(stop, State) -> {stop, my_reason, State}.
      """

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console([f: [:text], f: [:callback]], tmp_dir,
          otp_modules: [:hologram_kernel, :queue],
          translator?: true
        )

      assert results == [ok: :my_reason, ok: :my_reason]
      assert [error: changed_text, error: own_text] = printed

      assert changed_text =~
               ~r/^\[error\] GenServer #PID<[0-9.]+> terminating\n\*\* \(stop\) :my_reason/

      assert changed_text =~ "State: :hidden"
      refute changed_text =~ "my_secret"

      assert own_text == "[error] my text for {:gen_server, :terminate}"
    end

    # The report runs Elixir's own Exception.format_exit/1 here.
    test "a server that stops prints its reason as the server does", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_stop_reason).
      -behaviour(gen_server).
      -export([f/1, printed/0, init/1, handle_call/3, handle_cast/2]).
      printed() -> bytecode_runner_js:printed().
      f(Reason) ->
        {ok, Pid} = gen_server:start(otp_servers_test_stop_reason, nil, []),
        Ref = monitor(process, Pid),
        gen_server:cast(Pid, {stop, Reason}),
        receive {'DOWN', Ref, process, Pid, Result} -> Result end.
      init(State) -> {ok, State}.
      handle_call(_Request, _From, State) -> {reply, ok, State}.
      handle_cast({stop, Reason}, State) -> {stop, Reason, State}.
      """

      reasons = [:noproc, {:bad_cast, :my_message}, {:bad_return_value, :oops}]

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console(Enum.map(reasons, &{:f, [&1]}), tmp_dir, otp_modules: [Exception])

      assert results == Enum.map(reasons, &{:ok, &1})

      printed_reasons =
        for {:error, text} <- printed do
          [_title, rest] = String.split(text, " terminating\n", parts: 2)
          [reason, _message] = String.split(rest, "\nLast message: ", parts: 2)
          reason
        end

      assert printed_reasons == Enum.map(reasons, &"** (stop) #{Exception.format_exit(&1)}")
    end
  end

  describe "gen_statem" do
    test "a crashing server prints its report", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_statem_crash).
      -behaviour(gen_statem).
      -export([f/0, printed/0, init/1, callback_mode/0, my_state/3]).
      printed() -> bytecode_runner_js:printed().
      f() ->
        Name = otp_servers_test_statem_crash,
        {ok, Pid} = gen_statem:start({local, Name}, Name, my_data, []),
        Ref = monitor(process, Pid),
        gen_statem:cast(Pid, crash),
        receive {'DOWN', Ref, process, Pid, {Reason, [{M, F, _, _} | _]}} -> {Reason, M, F} end.
      init(Data) -> {ok, my_state, Data}.
      callback_mode() -> state_functions.
      my_state(cast, crash, Data) -> {keep_state, Data + 1}.
      """

      binary = compile_erlang(source)

      {results, printed} =
        run_js_with_console(binary, [f: []], tmp_dir, otp_modules: [:erts_internal, :gen_statem])

      # The server prints its report to the log.
      {beam_results, _log} = with_log(fn -> run_beam(binary, f: []) end)
      assert results == beam_results

      assert printed == [
               error:
                 "[error] :gen_statem :otp_servers_test_statem_crash terminating\n" <>
                   "** (ArithmeticError) bad argument in arithmetic expression\n" <>
                   "    :erlang.+(:my_data, 1)\n" <>
                   "Queue: [cast: :crash]\nPostponed: []\nState: {:my_state, :my_data}\n" <>
                   "Callback mode: :state_functions, state_enter: false"
             ]

      # The default handler prints an event that is translated the same.
      assert run_js_with_console(binary, [f: []], tmp_dir,
               otp_modules: [:erts_internal, :gen_statem],
               translator?: true
             ) == {results, printed}
    end
  end

  describe "gen_event" do
    test "a crashing handler prints its report", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_event_crash).
      -behaviour(gen_event).
      -export([f/0, printed/0, init/1, handle_call/2, handle_event/2]).
      printed() -> bytecode_runner_js:printed().
      f() ->
        Name = otp_servers_test_event_manager,
        {ok, Pid} = gen_event:start({local, Name}),
        ok = gen_event:add_handler(Pid, otp_servers_test_event_crash, my_state),
        ok = gen_event:sync_notify(Pid, crash),
        Handlers = gen_event:which_handlers(Pid),
        ok = gen_event:stop(Pid),
        Handlers.
      init(State) -> {ok, State}.
      handle_call(_Request, State) -> {ok, ok, State}.
      handle_event(crash, State) -> {ok, State + 1}.
      """

      binary = compile_erlang(source)

      {results, printed} =
        run_js_with_console(binary, [f: []], tmp_dir, otp_modules: [:gen_event])

      # The manager prints the report to the log.
      {beam_results, _log} = with_log(fn -> run_beam(binary, f: []) end)
      assert results == beam_results

      assert printed == [
               error:
                 "[error] :gen_event handler :otp_servers_test_event_crash installed in " <>
                   ":otp_servers_test_event_manager terminating\n" <>
                   "** (ArithmeticError) bad argument in arithmetic expression\n" <>
                   "    :erlang.+(:my_state, 1)\n" <>
                   "Last message: :crash\nState: :my_state"
             ]

      # The default handler prints an event that is translated the same.
      assert run_js_with_console(binary, [f: []], tmp_dir,
               otp_modules: [:gen_event],
               translator?: true
             ) == {results, printed}
    end
  end

  # The expected results are written out instead of taken from the BEAM, where this would end the test
  # VM's own server.
  describe "elixir_config" do
    test "an exit signal ends it, and a new one starts", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_elixir_config).
      -export([f/1]).
      f(Time) ->
        Pid = whereis(elixir_config),
        case Time of
          before_first_run -> ok;
          after_first_run -> ok = elixir_config:put(my_key, 1)
        end,
        Ref = monitor(process, Pid),
        exit(Pid, my_reason),
        Reason = receive {'DOWN', Ref, process, Pid, R} -> R end,
        ok = elixir_config:put(my_key, 2),
        {Reason, elixir_config:get(my_key), whereis(elixir_config) =:= Pid}.
      """

      results =
        source
        |> compile_erlang()
        |> run_js_with_otp([f: [:before_first_run], f: [:after_first_run]], tmp_dir,
          otp_modules: [:elixir_config, :hologram_kernel]
        )

      assert results == [ok: {:my_reason, 2, false}, ok: {:my_reason, 2, false}]
    end
  end

  # The expected results are written out instead of taken from the BEAM, whose own erl_signal_server
  # has OTP's erl_signal_handler.
  describe "erl_signal_server" do
    defp run_js_with_erl_signal_server(source, calls, tmp_dir) do
      source
      |> compile_erlang()
      |> run_js_with_otp(calls, tmp_dir, otp_modules: [:gen_event, :hologram_kernel])
    end

    test "runs a handler from when it's added until it's deleted", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_signal_handler).
      -behaviour(gen_event).
      -export([f/0, init/1, handle_call/2, handle_event/2, terminate/2]).
      f() ->
        Handler = {otp_servers_test_signal_handler, my_id},
        Before = gen_event:which_handlers(erl_signal_server),
        Added = gen_event:add_handler(erl_signal_server, Handler, my_arg),
        Handlers = gen_event:which_handlers(erl_signal_server),
        ok = gen_event:notify(erl_signal_server, sigusr1),
        ok = gen_event:sync_notify(erl_signal_server, sigusr2),
        Events = gen_event:call(erl_signal_server, Handler, events, infinity),
        State = sys:get_state(erl_signal_server),
        Deleted = gen_event:delete_handler(erl_signal_server, Handler, my_reason),
        After = gen_event:which_handlers(erl_signal_server),
        {Before, Added, Handlers, Events, State, Deleted, After}.
      init(Arg) -> {ok, [Arg]}.
      handle_call(events, Events) -> {ok, {events, Events}, Events}.
      handle_event(Event, Events) -> {ok, [Event | Events]}.
      terminate(Reason, Events) -> {Reason, length(Events)}.
      """

      handler = {:otp_servers_test_signal_handler, :my_id}
      events = [:sigusr2, :sigusr1, :my_arg]

      assert run_js_with_erl_signal_server(source, [f: []], tmp_dir) == [
               ok:
                 {[], :ok, [handler], {:events, events},
                  [{:otp_servers_test_signal_handler, :my_id, events}], {:my_reason, 3}, []}
             ]
    end

    test "traps exits, and sends its starter no message", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_signal_server).
      -export([f/0]).
      f() ->
        Before = lists:member(erl_signal_server, registered()),
        [] = gen_event:which_handlers(erl_signal_server),
        Info = process_info(whereis(erl_signal_server), [registered_name, trap_exit, links]),
        {Before, Info, receive Msg -> {message, Msg} after 50 -> none end}.
      """

      info = [registered_name: :erl_signal_server, trap_exit: true, links: []]

      assert run_js_with_erl_signal_server(source, [f: []], tmp_dir) ==
               [ok: {false, info, :none}]
    end

    test "exit signals don't end it", %{tmp_dir: tmp_dir} do
      ask = "[] = gen_event:which_handlers(erl_signal_server)"
      otp_modules = [:gen_event, :hologram_kernel]

      assert_outlives_exit_signals(:erl_signal_server, ask, tmp_dir, otp_modules)
    end

    test "a new one starts after it was killed", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_signal_server_killed).
      -export([f/0]).
      f() ->
        Pid = whereis(erl_signal_server),
        [] = gen_event:which_handlers(Pid),
        exit(Pid, kill),
        Registered = lists:member(erl_signal_server, registered()),
        Handlers = gen_event:which_handlers(erl_signal_server),
        {Registered, Handlers, whereis(erl_signal_server) =:= Pid}.
      """

      assert run_js_with_erl_signal_server(source, [f: []], tmp_dir) == [ok: {false, [], false}]
    end
  end

  # The expected results are written out instead of taken from the BEAM, where info/0 gives the state
  # of OTP's server and stop/0 ends the whole node.
  describe "global_name_server" do
    @global_name_server_modules [
      :global,
      :global_group,
      :hologram_global_name_server,
      :hologram_kernel
    ]

    defp run_js_with_global_name_server(source, calls, tmp_dir) do
      source
      |> compile_erlang()
      |> run_js_with_otp(calls, tmp_dir, otp_modules: @global_name_server_modules)
    end

    test "answers the functions of global like a node without others", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_global_calls).
      -export([f/0]).
      f() ->
        {
          global:sync(),
          global:sync([]),
          global:sync([node()]),
          global:sync([other@host]),
          global:disconnect(),
          global:info()
        }.
      """

      assert run_js_with_global_name_server(source, [f: []], tmp_dir) ==
               [ok: {:ok, :ok, :ok, :ok, [], []}]
    end

    test "answers calls made straight to it", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_global_direct_calls).
      -export([f/0]).
      f() ->
        Answer = gen_server:call(global_name_server, info),
        {Replies, BadNodes} =
          gen_server:multi_call([node(), other@host], global_name_server, info),
        {Answer, Replies =:= [{node(), []}], BadNodes}.
      """

      assert run_js_with_global_name_server(source, [f: []], tmp_dir) ==
               [ok: {[], true, [:other@host]}]
    end

    # The locker is a process of OTP's server, and the client's has none.
    test "has no locker for global:get_locker/0 to return", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_global_locker).
      -export([f/0]).
      f() -> global:get_locker().
      """

      assert run_js_with_global_name_server(source, [f: []], tmp_dir) ==
               [{:error, :error, {:badmatch, []}}]
    end

    test "starts with the first ask, and is the same process each time", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_global_name_server).
      -export([f/0]).
      f() ->
        Before = lists:member(global_name_server, registered()),
        ok = global:sync(),
        Pid = whereis(global_name_server),
        ok = global:sync(),
        {
          Before,
          whereis(global_name_server) =:= Pid,
          lists:member(global_name_server, registered()),
          process_info(Pid, [registered_name, trap_exit, links])
        }.
      """

      info = [registered_name: :global_name_server, trap_exit: true, links: []]

      assert run_js_with_global_name_server(source, [f: []], tmp_dir) ==
               [ok: {false, true, true, info}]
    end

    test "exit signals don't end it", %{tmp_dir: tmp_dir} do
      ask = "ok = global:sync()"

      assert_outlives_exit_signals(
        :global_name_server,
        ask,
        tmp_dir,
        @global_name_server_modules
      )
    end

    test "a new one starts after global:stop/0", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_global_stop).
      -export([f/0]).
      f() ->
        ok = global:sync(),
        Pid = whereis(global_name_server),
        Ref = monitor(process, Pid),
        Stopped = global:stop(),
        Reason = receive {'DOWN', Ref, process, Pid, R} -> R end,
        Registered = lists:member(global_name_server, registered()),
        {Stopped, Reason, Registered, global:sync(), whereis(global_name_server) =:= Pid}.
      """

      assert run_js_with_global_name_server(source, [f: []], tmp_dir) ==
               [ok: {:stopped, :normal, false, :ok, false}]
    end

    test "a new one starts after it was killed", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_global_killed).
      -export([f/0]).
      f() ->
        ok = global:sync(),
        Pid = whereis(global_name_server),
        exit(Pid, kill),
        Registered = lists:member(global_name_server, registered()),
        {Registered, global:sync(), whereis(global_name_server) =:= Pid}.
      """

      assert run_js_with_global_name_server(source, [f: []], tmp_dir) == [ok: {false, :ok, false}]
    end

    test "global names and locks stay when it ends", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_global_kept).
      -export([f/0]).
      f() ->
        yes = global:register_name(my_name, self()),
        true = global:set_lock({my_resource, my_requester}),
        stopped = global:stop(),
        ok = global:sync(),
        {
          global:whereis_name(my_name) =:= self(),
          global:set_lock({my_resource, other_requester}, [node()], 0)
        }.
      """

      assert run_js_with_global_name_server(source, [f: []], tmp_dir) == [ok: {true, false}]
    end

    test "prints OTP's warnings for unexpected messages", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_global_unexpected).
      -export([f/0, printed/0]).
      printed() -> bytecode_runner_js:printed().
      f() ->
        Call =
          try gen_server:call(global_name_server, my_call, 50)
          catch exit:{Reason, _} -> Reason
          end,
        Pid = whereis(global_name_server),
        ok = gen_server:cast(global_name_server, my_cast),
        global_name_server ! my_message,
        {Call, global:sync(), whereis(global_name_server) =:= Pid}.
      """

      {results, printed} =
        source
        |> compile_erlang()
        |> run_js_with_console([f: []], tmp_dir, otp_modules: @global_name_server_modules)

      assert results == [ok: {:timeout, :ok, true}]

      assert [{_method_1, call_text}, {_method_2, cast_text}, {_method_3, info_text}] = printed

      prefix = "[warning] The global_name_server received an unexpected message:\n"

      assert String.starts_with?(call_text, prefix <> "handle_call(:my_call, {#PID<")
      assert String.ends_with?(call_text, ", _)\n")
      assert cast_text == prefix <> "handle_cast(:my_cast, _)\n"
      assert info_text == prefix <> "handle_info(:my_message, _)\n"
    end
  end

  # The expected results are written out instead of taken from the BEAM, whose own kernel_sup has
  # children and ends the whole node when it ends.
  describe "kernel_sup" do
    @kernel_sup_modules [Node, :erl_distribution, :hologram_kernel, :net_kernel, :supervisor]

    defp run_js_with_kernel_sup(source, calls, tmp_dir, opts \\ []) do
      source
      |> compile_erlang()
      |> run_js_with_otp(calls, tmp_dir, [otp_modules: @kernel_sup_modules] ++ opts)
    end

    test "Node.stop/0 without distribution", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_node_stop).
      -export([f/0]).
      f() -> {'Elixir.Node':stop(), 'Elixir.Node':stop()}.
      """

      not_found = {:error, :not_found}

      assert run_js_with_kernel_sup(source, [f: []], tmp_dir) ==
               [ok: {not_found, not_found}]
    end

    test "runs without children, in the same process each time", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_kernel_sup).
      -export([f/0]).
      f() ->
        Before = lists:member(kernel_sup, registered()),
        Children = supervisor:which_children(kernel_sup),
        Pid = whereis(kernel_sup),
        ChildrenAgain = supervisor:which_children(kernel_sup),
        {
          Before,
          Children,
          ChildrenAgain,
          whereis(kernel_sup) =:= Pid,
          lists:member(kernel_sup, registered()),
          process_info(Pid, [registered_name, trap_exit, links])
        }.
      """

      info = [registered_name: :kernel_sup, trap_exit: true, links: []]

      assert run_js_with_kernel_sup(source, [f: []], tmp_dir) ==
               [ok: {false, [], [], true, true, info}]
    end

    # A supervisor hibernates after a second without messages.
    test "answers after it hibernated", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_kernel_sup_idle).
      -export([f/0]).
      f() ->
        [] = supervisor:which_children(kernel_sup),
        Pid = whereis(kernel_sup),
        receive after 1200 -> ok end,
        {supervisor:which_children(kernel_sup), whereis(kernel_sup) =:= Pid}.
      """

      assert run_js_with_kernel_sup(source, [f: []], tmp_dir) == [ok: {[], true}]
    end

    test "exit signals don't end it", %{tmp_dir: tmp_dir} do
      ask = "[] = supervisor:which_children(kernel_sup)"

      assert_outlives_exit_signals(:kernel_sup, ask, tmp_dir, @kernel_sup_modules)
    end

    test "keeps its children when it gets exit signals", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_kernel_sup_keeps).
      -behaviour(gen_server).
      -export([f/0, start_link/0, init/1, handle_call/3, handle_cast/2]).
      f() ->
        Spec = \#{id => my_child, start => {otp_servers_test_kernel_sup_keeps, start_link, []}},
        {ok, Child} = supervisor:start_child(kernel_sup, Spec),
        Pid = whereis(kernel_sup),
        exit(Pid, my_reason),
        bytecode_runner_js:exit_from_root(Pid, my_reason),
        bytecode_runner_js:exit_from_root(Pid, normal),
        [{my_child, Kept, worker, _}] = supervisor:which_children(kernel_sup),
        {Kept =:= Child, gen_server:call(Child, ping, infinity), whereis(kernel_sup) =:= Pid}.
      start_link() -> gen_server:start_link(otp_servers_test_kernel_sup_keeps, [], []).
      init([]) -> {ok, nil}.
      handle_call(ping, _From, State) -> {reply, pong, State}.
      handle_cast(_Msg, State) -> {noreply, State}.
      """

      assert run_js_with_kernel_sup(source, [f: []], tmp_dir, setup_js: @exit_from_root_js) ==
               [ok: {true, :pong, true}]
    end

    test "a new one starts after it was killed", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_kernel_sup_killed).
      -export([f/0]).
      f() ->
        Pid = whereis(kernel_sup),
        [] = supervisor:which_children(Pid),
        exit(Pid, kill),
        Registered = lists:member(kernel_sup, registered()),
        {Registered, supervisor:which_children(kernel_sup), whereis(kernel_sup) =:= Pid}.
      """

      assert run_js_with_kernel_sup(source, [f: []], tmp_dir) == [ok: {false, [], false}]
    end

    # With intensity 0 it doesn't restart a child, it ends.
    test "a child runs under it, and a new one starts after the child ended", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_kernel_sup_child).
      -behaviour(gen_server).
      -export([f/0, start_link/0, init/1, handle_call/3, handle_cast/2]).
      f() ->
        Spec = \#{id => my_child, start => {otp_servers_test_kernel_sup_child, start_link, []}},
        {ok, Child} = supervisor:start_child(kernel_sup, Spec),
        Pid = whereis(kernel_sup),
        [{my_child, Child, worker, _}] = supervisor:which_children(kernel_sup),
        Answer = gen_server:call(Child, ping, infinity),
        Ref = monitor(process, Pid),
        exit(Child, kill),
        Reason = receive {'DOWN', Ref, process, Pid, R} -> R end,
        {Answer, Reason, supervisor:which_children(kernel_sup), whereis(kernel_sup) =:= Pid}.
      start_link() -> gen_server:start_link(otp_servers_test_kernel_sup_child, [], []).
      init([]) -> {ok, nil}.
      handle_call(ping, _From, State) -> {reply, pong, State}.
      handle_cast(_Msg, State) -> {noreply, State}.
      """

      assert run_js_with_kernel_sup(source, [f: []], tmp_dir) ==
               [ok: {:pong, :shutdown, [], false}]
    end

    test "nobody else can take its name", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_kernel_sup_name).
      -export([f/0]).
      f() -> register(kernel_sup, self()).
      """

      assert run_js_with_kernel_sup(source, [f: []], tmp_dir) == [{:error, :error, :badarg}]
    end

    test "a kernel process that doesn't run on the client exits with noproc", %{tmp_dir: tmp_dir} do
      source = """
      -module(otp_servers_test_code_server).
      -export([f/0]).
      f() -> gen_server:call(code_server, my_request, infinity).
      """

      assert run_js_with_kernel_sup(source, [f: []], tmp_dir) == [
               {:error, :exit,
                {:noproc, {:gen_server, :call, [:code_server, :my_request, :infinity]}}}
             ]
    end
  end
end
