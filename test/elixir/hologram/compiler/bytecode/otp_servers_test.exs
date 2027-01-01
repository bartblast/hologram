defmodule Hologram.Compiler.Bytecode.OtpServersTest do
  use Hologram.Test.BasicCase, async: true

  import ExUnit.CaptureLog
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  @otp_modules [
    :application,
    :epp,
    :erl_features,
    :erl_scan,
    :erlang,
    :error_logger,
    :gen,
    :gen_server,
    :io_lib,
    :io_lib_format,
    :io_lib_pretty,
    :lists,
    :logger,
    :logger_config,
    :maps,
    :proc_lib,
    :sys,
    :unicode
  ]

  # Defines bytecode_runner_js:exit_from_root/2, which sends a process an exit signal from the page's
  # root process, like erlang:exit/2 does in the code of a page.
  @exit_from_root_js """
  Interpreter.defineErlangFunction("bytecode_runner_js", "exit_from_root", 2, (pid, reason) => {
    Scheduler.exitSignal(ERTS.INIT_PID, Scheduler.lookup(pid), reason, "exit");
    return Type.boolean(true);
  });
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

  # The :otp_modules option adds modules to the ones that run compiled.
  defp run_js_with_otp(binary, calls, tmp_dir, opts \\ []) do
    {more_modules, opts} = Keyword.pop(opts, :otp_modules, [])
    otp_modules = more_modules ++ @otp_modules

    other_modules =
      for module <- otp_modules do
        {^module, binary, _file} = :code.get_object_code(module)
        binary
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
      [other_modules: other_modules, pausable: :all, ported: ported] ++ opts
    )
  end

  # Runs the calls on the client, then returns their results and the lines printed to the browser
  # console, each as {console_method, text}.
  defp run_js_with_console(binary, calls, tmp_dir, opts \\ []) do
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
               ~r/^\[error\] global: <[0-9.]+> registered under several names: \[my_name_2,my_name_1\]\n\z/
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
               error: ~s'[error] {a,"b"} and c',
               error: "[error] lazy 1",
               error: "[error] [a: 1]",
               error: "[error] one 1",
               error: "[error] two 2",
               error: ~s'[error] {~c"~p", [:a, :b]}',
               warn: "[warning] my warning"
             ]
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
  # The expected results are written out instead of taken from the BEAM, whose own elixir_sup has
  # children and ends the whole node when it ends.
  describe "elixir_sup" do
    @elixir_sup_modules [:hologram_kernel, :supervisor]

    # Runs f/0 of an Erlang module with the given code, which is also a gen_server that start_link/0
    # starts, and these helpers:
    # - child_pids/0 gives the IDs and PIDs of elixir_sup's children
    # - start_child/1 starts the server under elixir_sup with the given ID
    defp run_js_with_elixir_sup(module, code, tmp_dir) do
      source = """
      -module(#{module}).
      -behaviour(gen_server).
      -export([f/0, start_link/0, init/1, handle_call/3, handle_cast/2]).
      #{code}
      child_pids() -> [{Id, Pid} || {Id, Pid, _, _} <- supervisor:which_children(elixir_sup)].
      start_child(Id) ->
        supervisor:start_child(elixir_sup, \#{id => Id, start => {#{module}, start_link, []}}).
      start_link() -> gen_server:start_link(#{module}, [], []).
      init([]) -> {ok, nil}.
      handle_call(ping, _From, State) -> {reply, pong, State}.
      handle_cast(_Msg, State) -> {noreply, State}.
      """

      source
      |> compile_erlang()
      |> run_js_with_otp([f: []], tmp_dir, otp_modules: @elixir_sup_modules)
    end

    test "has no children at first, and is the same process each time", %{tmp_dir: tmp_dir} do
      code = """
      f() ->
        Before = lists:member(elixir_sup, registered()),
        Children = child_pids(),
        Pid = whereis(elixir_sup),
        ChildrenAgain = child_pids(),
        Info = process_info(Pid, [registered_name, trap_exit, links]),
        {Before, Children, ChildrenAgain, whereis(elixir_sup) =:= Pid, Info}.
      """

      info = [registered_name: :elixir_sup, trap_exit: true, links: []]

      assert run_js_with_elixir_sup(:otp_servers_test_elixir_sup, code, tmp_dir) ==
               [ok: {false, [], [], true, info}]
    end

    test "exit signals don't end it", %{tmp_dir: tmp_dir} do
      ask = "[] = supervisor:which_children(elixir_sup)"

      assert_outlives_exit_signals(:elixir_sup, ask, tmp_dir, @elixir_sup_modules)
    end

    test "keeps a child started under it", %{tmp_dir: tmp_dir} do
      code = """
      f() ->
        {ok, Child} = start_child(my_child),
        {child_pids() =:= [{my_child, Child}], gen_server:call(Child, ping, infinity)}.
      """

      assert run_js_with_elixir_sup(:otp_servers_test_elixir_sup_child, code, tmp_dir) ==
               [ok: {true, :pong}]
    end

    # It restarts a child up to 3 times in 10 seconds, and ends with the next crash.
    test "restarts only the child that crashed, and ends when it crashes too often", %{
      tmp_dir: tmp_dir
    } do
      code = """
      f() ->
        {ok, Child1} = start_child(1),
        {ok, Child2} = start_child(2),
        Pid = whereis(elixir_sup),
        Restarted = [crash(1) || _ <- [a, b, c]],
        [{1, NewChild1}, {2, KeptChild2}] = lists:sort(child_pids()),
        Answer = gen_server:call(NewChild1, ping, infinity),
        Kept = {NewChild1 =/= Child1, KeptChild2 =:= Child2, whereis(elixir_sup) =:= Pid},
        Ref = monitor(process, Pid),
        exit(NewChild1, kill),
        Reason = receive {'DOWN', Ref, process, Pid, R} -> R end,
        {Restarted, Answer, Kept, Reason, child_pids(), whereis(elixir_sup) =:= Pid}.
      crash(Id) ->
        {Id, Child} = lists:keyfind(Id, 1, child_pids()),
        Ref = monitor(process, Child),
        exit(Child, kill),
        receive {'DOWN', Ref, process, Child, killed} -> ok end,
        {Id, NewChild} = lists:keyfind(Id, 1, child_pids()),
        is_pid(NewChild) andalso NewChild =/= Child.
      """

      assert run_js_with_elixir_sup(:otp_servers_test_elixir_sup_restarts, code, tmp_dir) ==
               [ok: {[true, true, true], :pong, {true, true, true}, :shutdown, [], false}]
    end
  end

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

      assert String.starts_with?(call_text, prefix <> "handle_call(my_call, {<")
      assert String.ends_with?(call_text, ", _)\n")
      assert cast_text == prefix <> "handle_cast(my_cast, _)\n"
      assert info_text == prefix <> "handle_info(my_message, _)\n"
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
