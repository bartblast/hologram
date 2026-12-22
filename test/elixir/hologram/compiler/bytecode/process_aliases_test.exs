defmodule Hologram.Compiler.Bytecode.ProcessAliasesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # Erlang functions the sources below share. message() gives the next message, and waits long enough
  # for one that another process sends on a stalled machine. next() waits only shortly, so it's for
  # when no message should come, or only one the process sent to itself, which is there already. Both
  # give none when no message comes. The BEAM checks an alias when it handles the signal, not when
  # the message is sent, so the sources receive the messages sent to an alias before they take the
  # alias away. A process made by waiting() ends when it gets go. remote_pid() is of another node,
  # which there is no other way to make without a second node.
  @helpers """
  message() ->
    receive M -> M after 5000 -> none end.
  next() ->
    receive M -> M after 50 -> none end.
  waiting() ->
    spawn(fun() -> receive go -> ok end end).
  closed_port() ->
    list_to_port("#Port<0.99999>").
  remote_pid() ->
    binary_to_term(<<131, 88, 119, 6, "a@host", 5:32, 0:32, 7:32>>).
  """

  defp source(module, exports, functions) do
    """
    -module(#{module}).
    -export([#{exports}]).
    #{functions}
    #{@helpers}
    """
  end

  # For calls that wait, which only pausable code can do. other_modules are the modules the source
  # calls compiled functions of, like :erlang for alias/0 and
  # spawn_monitor/1.
  defp assert_waits_like_beam(source, calls, tmp_dir, other_modules \\ []) do
    binary = compile_erlang(source)

    other_binaries =
      Enum.map(other_modules, fn module ->
        {^module, other_binary, _file} = :code.get_object_code(module)
        other_binary
      end)

    js_results = run_js(binary, calls, tmp_dir, pausable: :all, other_modules: other_binaries)

    assert js_results == run_beam(binary, calls)

    js_results
  end

  describe "alias/0,1 and unalias/1" do
    test "a message comes through until the alias is taken away", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_unalias, "f/0", """
        f() ->
          Alias = alias([]),
          Sent = (Alias ! one),
          Alias ! two,
          Before = {next(), next()},
          Unaliased = {unalias(Alias), unalias(Alias)},
          Alias ! three,
          {Sent, Before, Unaliased, next()}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) ==
               [{:ok, {:one, {:one, :two}, {true, false}, :none}}]
    end

    test "each mode against two messages", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_modes, "f/1", """
        f(Opts) ->
          Alias = alias(Opts),
          Alias ! one,
          Alias ! two,
          Messages = {next(), next()},
          {Messages, unalias(Alias)}.
        """)

      many = {:ok, {{:one, :two}, true}}
      single = {:ok, {{:one, :none}, false}}

      calls_with_results = [
        {[], many},
        {[:explicit_unalias], many},
        {[:priority], many},
        {[:reply, :explicit_unalias], many},
        {[:reply], single},
        {[:explicit_unalias, :reply], single},
        {[:priority, :reply], single}
      ]

      calls = Enum.map(calls_with_results, fn {opts, _result} -> {:f, [opts]} end)
      results = Enum.map(calls_with_results, fn {_opts, result} -> result end)

      assert assert_waits_like_beam(source, calls, tmp_dir) == results
    end

    test "another process sends to the alias, and can't take it away", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_other_process, "f/0", """
        f() ->
          Parent = self(),
          Alias = alias([reply]),
          spawn(fun() ->
            Unaliased = unalias(Alias),
            Alias ! {reply, Unaliased},
            Alias ! late,
            Parent ! done
          end),
          {message(), message(), next()}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) ==
               [{:ok, {{:reply, false}, :done, :none}}]
    end

    test "a message to an alias of a process that has ended is dropped", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_ended, "f/0", """
        f() ->
          Parent = self(),
          {Pid, Ref} = spawn_monitor(fun() -> Parent ! {alias, alias([])} end),
          Alias = receive {alias, A} -> A end,
          receive {'DOWN', Ref, process, Pid, normal} -> ok end,
          {Alias ! one, unalias(Alias), next()}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir, [:erlang]) ==
               [{:ok, {:one, false, :none}}]
    end

    test "with a bad argument", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_badarg, "alias_with/1, unalias_with/1, not_a_pid/1", """
        alias_with(Opts) -> alias(Opts).
        unalias_with(Term) -> unalias(Term).
        not_a_pid(send_after) -> erlang:send_after(0, alias([]), one);
        not_a_pid(start_timer) -> erlang:start_timer(0, alias([]), one);
        not_a_pid(register) -> register(aliases_test_name, alias([])).
        """)

      calls = [
        {:alias_with, [:a]},
        {:alias_with, [[:a]]},
        {:alias_with, [[:reply | :a]]},
        {:alias_with, [[:demonitor]]},
        {:unalias_with, [:a]},
        {:not_a_pid, [:send_after]},
        {:not_a_pid, [:start_timer]},
        {:not_a_pid, [:register]}
      ]

      expected = List.duplicate({:error, :error, :badarg}, length(calls))

      assert assert_waits_like_beam(source, calls, tmp_dir) == expected
    end

    # alias/0 is compiled from OTP. It calls the port of alias/1.
    test "alias/0, Process.alias/0,1 and Process.unalias/1", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_process, "f/0", """
        f() ->
          Default = alias(),
          Alias = 'Elixir.Process':alias(),
          Reply = 'Elixir.Process':alias([reply]),
          Default ! zero,
          Alias ! one,
          Reply ! two,
          Reply ! three,
          Messages = {next(), next(), next(), next()},
          {Messages, unalias(Default), 'Elixir.Process':unalias(Alias), 'Elixir.Process':unalias(Reply)}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir, [:erlang, Process]) ==
               [{:ok, {{:zero, :one, :two, :none}, true, true, false}}]
    end
  end

  describe "exit/2 to an alias" do
    # The process makes an alias, sets trap_exit and gets the signal from itself or from its parent.
    # When it lives on, it ends with the message it got as the reason.
    test "each reason, to an own alias and to another process's, trapping exits and not", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:aliases_test_exit, "f/3", """
        f(Sender, Trap, Reason) ->
          Parent = self(),
          {Pid, Ref} = spawn_monitor(fun() ->
            process_flag(trap_exit, Trap),
            Alias = alias([]),
            Result = case Sender of
              own -> exit(Alias, Reason);
              parent -> Parent ! {alias, Alias}, true
            end,
            Message = case {Trap, Reason} of
              {false, normal} -> next();
              _ -> message()
            end,
            exit({lived, Result, sender(Message, Parent)})
          end),
          Sent = case Sender of
            own -> true;
            parent -> receive {alias, A} -> exit(A, Reason) end
          end,
          receive {'DOWN', Ref, process, Pid, Down} -> {Sent, Down} end.

        sender({'EXIT', Parent, Reason}, Parent) -> {'EXIT', parent, Reason};
        sender({'EXIT', Pid, Reason}, _Parent) when Pid =:= self() -> {'EXIT', own, Reason};
        sender(Message, _Parent) -> Message.
        """)

      calls_with_results =
        for sender <- [:own, :parent],
            {trap, reason, down} <- [
              {false, :normal, {:lived, true, :none}},
              {false, :boom, :boom},
              {false, :kill, :killed},
              {true, :normal, {:lived, true, {:EXIT, sender, :normal}}},
              {true, :boom, {:lived, true, {:EXIT, sender, :boom}}},
              {true, :kill, :killed}
            ] do
          {{:f, [sender, trap, reason]}, {:ok, {true, down}}}
        end

      {calls, results} = Enum.unzip(calls_with_results)

      assert assert_waits_like_beam(source, calls, tmp_dir, [:erlang]) == results
    end

    test "a reply alias still takes one message afterwards", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_exit_reply, "f/0", """
        f() ->
          Self = self(),
          process_flag(trap_exit, true),
          Alias = alias([reply]),
          exit(Alias, boom),
          {'EXIT', Self, Reason} = next(),
          Alias ! one,
          Alias ! two,
          {Reason, next(), next()}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) ==
               [{:ok, {:boom, :one, :none}}]
    end

    test "an alias that is gone", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_exit_gone, "f/1", """
        f(unaliased) ->
          Alias = alias([]),
          unalias(Alias),
          {exit(Alias, kill), next()};
        f(ended) ->
          Parent = self(),
          {Pid, Ref} = spawn_monitor(fun() -> Parent ! {alias, alias([])} end),
          Alias = receive {alias, A} -> A end,
          receive {'DOWN', Ref, process, Pid, normal} -> ok end,
          {exit(Alias, kill), next()}.
        """)

      assert assert_waits_like_beam(source, [{:f, [:unaliased]}, {:f, [:ended]}], tmp_dir, [
               :erlang
             ]) == [{:ok, {true, :none}}, {:ok, {true, :none}}]
    end
  end

  describe "monitor/3" do
    test "the tag in each kind of DOWN", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_monitor_tag, "f/1", """
        f(Kind) ->
          Tag = {my_tag, Kind},
          {Type, Item} = case Kind of
            ended -> {process, waiting()};
            noproc -> {process, my_nosuch_name};
            noconnection -> {process, remote_pid()};
            port -> {port, closed_port()}
          end,
          Ref = monitor(Type, Item, [{tag, 'DOWN'}, {tag, Tag}]),
          Kind =:= ended andalso (Item ! go),
          receive {Tag, Ref, Type, _, Reason} -> {Reason, next()} end.
        """)

      calls = Enum.map([:ended, :noproc, :noconnection, :port], &{:f, [&1]})

      assert assert_waits_like_beam(source, calls, tmp_dir) == [
               {:ok, {:normal, :none}},
               {:ok, {:noproc, :none}},
               {:ok, {:noconnection, :none}},
               {:ok, {:noproc, :none}}
             ]
    end

    # Each scenario ends with whether the alias is still there. After a message through the alias, no
    # DOWN comes in the reply_demonitor mode, so the wait for it is short.
    test "each alias mode", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_monitor_modes, "f/2", """
        f(Scenario, Mode) ->
          process_flag(trap_exit, true),
          Result = run(Scenario, Mode, [{alias, Mode}]),
          process_flag(trap_exit, false),
          Result.

        run(two_sends, Mode, Opts) ->
          {Pid, Ref} = live(Opts),
          Ref ! one,
          Ref ! two,
          Messages = {next(), next()},
          Pid ! go,
          {Messages, down_after_message(Ref, Mode), unalias(Ref)};
        run(demonitor, _, Opts) ->
          {_, Ref} = live(Opts),
          Result = demonitor(Ref, [info]),
          Ref ! one,
          {Result, next(), unalias(Ref)};
        run(down, _, Opts) ->
          {Pid, Ref} = live(Opts),
          Pid ! go,
          after_down(Ref);
        run(unalias, _, Opts) ->
          {Pid, Ref} = live(Opts),
          Result = unalias(Ref),
          Ref ! one,
          Message = next(),
          Pid ! go,
          {Result, Message, down(Ref)};
        run(exit_then_message, Mode, Opts) ->
          {Pid, Ref} = live(Opts),
          exit(Ref, boom),
          {'EXIT', _, Reason} = next(),
          Ref ! one,
          Message = next(),
          Pid ! go,
          {Reason, Message, down_after_message(Ref, Mode)};
        run(named, Mode, Opts) ->
          Pid = waiting(),
          register(aliases_test_monitored, Pid),
          Ref = monitor(process, aliases_test_monitored, [{tag, my_tag} | Opts]),
          Ref ! one,
          Message = next(),
          Pid ! go,
          Down = receive
            {my_tag, Ref, process, {Name, _}, Reason} -> {Name, Reason}
          after down_timeout(Mode) -> none
          end,
          {Message, Down, unalias(Ref)};
        run(noproc_pid, _, Opts) ->
          {Pid, Ref} = live([]),
          Pid ! go,
          normal = down(Ref),
          after_down(monitor(process, Pid, Opts));
        run(noproc_name, _, Opts) ->
          after_down(monitor(process, my_nosuch_name, Opts));
        run(itself, _, Opts) ->
          Ref = monitor(process, self(), Opts),
          Ref ! one,
          {next(), unalias(Ref)};
        run(time_offset, _, Opts) ->
          Ref = monitor(time_offset, clock_service, Opts),
          Ref ! one,
          Ref ! two,
          Messages = {next(), next()},
          {Messages, demonitor(Ref, [info]), unalias(Ref)}.

        live(Opts) ->
          Pid = waiting(),
          {Pid, monitor(process, Pid, Opts)}.

        after_down(Ref) ->
          Down = down(Ref),
          Ref ! one,
          {Down, next(), unalias(Ref)}.

        down(Ref) ->
          down_within(Ref, 5000).

        down_after_message(Ref, Mode) ->
          down_within(Ref, down_timeout(Mode)).

        down_within(Ref, Timeout) ->
          receive {'DOWN', Ref, _, _, Reason} -> Reason after Timeout -> none end.

        down_timeout(reply_demonitor) -> 50;
        down_timeout(_) -> 5000.
        """)

      # The results of explicit_unalias, demonitor and reply_demonitor.
      scenarios = [
        two_sends: [
          {{:one, :two}, :normal, true},
          {{:one, :two}, :normal, false},
          {{:one, :none}, :none, false}
        ],
        demonitor: [{true, :one, true}, {true, :none, false}, {true, :none, false}],
        down: [{:normal, :one, true}, {:normal, :none, false}, {:normal, :none, false}],
        unalias: List.duplicate({true, :none, :normal}, 3),
        exit_then_message: [{:boom, :one, :normal}, {:boom, :one, :normal}, {:boom, :one, :none}],
        named: [
          {:one, {:aliases_test_monitored, :normal}, true},
          {:one, {:aliases_test_monitored, :normal}, false},
          {:one, :none, false}
        ],
        noproc_pid: [{:noproc, :one, true}, {:noproc, :none, false}, {:noproc, :none, false}],
        noproc_name: [{:noproc, :one, true}, {:noproc, :none, false}, {:noproc, :none, false}],
        itself: List.duplicate({:none, false}, 3),
        time_offset: [
          {{:one, :two}, true, true},
          {{:one, :two}, true, false},
          {{:one, :none}, false, false}
        ]
      ]

      {calls, results} =
        scenarios
        |> Enum.flat_map(fn {scenario, results} ->
          [:explicit_unalias, :demonitor, :reply_demonitor]
          |> Enum.zip(results)
          |> Enum.map(fn {mode, result} -> {{:f, [scenario, mode]}, {:ok, result}} end)
        end)
        |> Enum.unzip()

      assert assert_waits_like_beam(source, calls, tmp_dir) == results
    end

    test "with bad options, also next to a bad type or item", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_monitor_badarg, "f/3", """
        f(Type, Item, Opts) ->
          try monitor(Type, Item, Opts)
          catch error:Reason:Stacktrace ->
            {erlang, monitor, Args, Info} = hd(Stacktrace),
            {Reason, Args, Info}
          end.
        """)

      calls_with_causes = [
        {[:process, :my_name, :a], %{cause: :badopt}},
        {[:process, :my_name, [:priority | :a]], %{cause: :badopt}},
        {[:process, :my_name, [:alias]], %{cause: :badopt}},
        {[:process, :my_name, [:tag]], %{cause: :badopt}},
        {[:process, :my_name, [alias: :reply]], %{cause: :badopt}},
        {[:my_type, :my_name, [:a]], %{cause: :badopt}},
        {[:process, 1, [:a]], %{cause: :badopt}},
        {[:my_type, 1, [:priority]], %{cause: :badtype}},
        {[:process, 1, [:priority]], %{}}
      ]

      {calls, results} =
        calls_with_causes
        |> Enum.map(fn {args, cause} ->
          info = [error_info: Map.put(cause, :module, :erl_erts_errors)]
          {{:f, args}, {:ok, {:badarg, args, info}}}
        end)
        |> Enum.unzip()

      assert assert_waits_like_beam(source, calls, tmp_dir) == results
    end

    test "Process.monitor/2", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_process_monitor, "f/0", """
        f() ->
          Pid = waiting(),
          Ref = 'Elixir.Process':monitor(Pid, [{alias, explicit_unalias}, {tag, my_tag}]),
          Ref ! one,
          Message = next(),
          Pid ! go,
          receive {my_tag, Ref, process, Pid, Reason} -> {Message, Reason, unalias(Ref)} end.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir, [Process]) ==
               [{:ok, {:one, :normal, true}}]
    end
  end

  describe "spawn_opt/4 with options inside monitor" do
    # The process waits for go, so the messages sent to the alias come before the DOWN. The result
    # has the messages, the DOWN's tag and whether the alias is still there.
    test "the tag, each alias mode and a repeated monitor option", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_spawn_opt, "f/1, wait/0", """
        wait() ->
          receive go -> ok end.
        f(Opts) ->
          {Pid, Ref} = spawn_opt(aliases_test_spawn_opt, wait, [], Opts),
          Ref ! one,
          Ref ! two,
          Messages = {next(), next()},
          Pid ! go,
          Down = case Opts of
            [{monitor, [{alias, reply_demonitor}]}] -> next();
            _ -> message()
          end,
          Tag = case Down of
            {T, Ref, process, Pid, normal} -> T;
            none -> none
          end,
          {Messages, Tag, unalias(Ref)}.
        """)

      none = {:none, :none}
      both = {:one, :two}
      tag = {:tag, {:my_tag, 1}}
      alias_option = {:alias, :explicit_unalias}

      calls_with_results = [
        {[:monitor], {none, :DOWN, false}},
        {[monitor: [tag]], {none, {:my_tag, 1}, false}},
        {[monitor: [alias_option]], {both, :DOWN, true}},
        {[monitor: [alias: :demonitor]], {both, :DOWN, false}},
        {[monitor: [alias: :reply_demonitor]], {{:one, :none}, :none, false}},
        {[monitor: [tag, alias_option]], {both, {:my_tag, 1}, true}},
        {[{:monitor, [tag, alias_option]}, :monitor], {none, :DOWN, false}},
        {[monitor: [tag, alias_option], monitor: []], {none, :DOWN, false}},
        {[monitor: [tag], monitor: [alias_option]], {both, :DOWN, true}},
        {[:monitor, {:monitor, [tag, alias_option]}], {both, {:my_tag, 1}, true}}
      ]

      calls = Enum.map(calls_with_results, fn {opts, _result} -> {:f, [opts]} end)
      results = Enum.map(calls_with_results, fn {_opts, result} -> {:ok, result} end)

      assert assert_waits_like_beam(source, calls, tmp_dir) == results
    end
  end

  describe "send/3" do
    # The result has what send/3 returns and the message that came.
    test "each option and kind of destination", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_send, "f/2, process_send/1", """
        f(Kind, Opts) ->
          {erlang:send(dest(Kind), one, Opts), next()}.

        process_send(Opts) ->
          Alias = alias([reply]),
          {
            'Elixir.Process':send(Alias, one, Opts),
            'Elixir.Process':send(Alias, two, Opts),
            'Elixir.Process':send(remote_pid(), three, Opts),
            next(),
            next()
          }.

        dest(self) -> self();
        dest(alias) -> alias([]);
        dest(ref) -> make_ref();
        dest(port) -> closed_port();
        dest(unregistered) -> {my_nosuch_name, node()};
        dest(remote_pid) -> remote_pid();
        dest(remote_name) -> {my_nosuch_name, 'a@host'};
        dest(Dest) -> Dest.
        """)

      options = [[], [:noconnect], [:nosuspend], [:priority], [:nosuspend, :noconnect]]

      calls_with_results =
        for opts <- options,
            {kind, local?, message} <- [
              {:self, true, :one},
              {:alias, true, :one},
              {:ref, true, :none},
              {:port, true, :none},
              {:unregistered, true, :none},
              {:remote_pid, false, :none},
              {:remote_name, false, :none}
            ] do
          result = if local? or :noconnect not in opts, do: :ok, else: :noconnect
          {{:f, [kind, opts]}, {:ok, {result, message}}}
        end

      process_calls_with_results = [
        {{:process_send, [[]]}, {:ok, {:ok, :ok, :ok, :one, :none}}},
        {{:process_send, [[:noconnect]]}, {:ok, {:ok, :ok, :noconnect, :one, :none}}}
      ]

      bad_calls_with_results =
        for args <- [
              [:my_nosuch_name, []],
              [1, []],
              [:self, :a],
              [:self, [:a]],
              [:self, [:noconnect | :a]],
              [1, [:a]]
            ] do
          {{:f, args}, {:error, :error, :badarg}}
        end

      {calls, results} =
        Enum.unzip(calls_with_results ++ process_calls_with_results ++ bad_calls_with_results)

      assert assert_waits_like_beam(source, calls, tmp_dir, [Process]) == results
    end
  end

  describe "priority messages" do
    # Each has two ordinary messages in the mailbox first. An exit signal's message is given as
    # {exit, Reason}.
    @priority_functions """
    f(Kind) ->
      process_flag(trap_exit, true),
      self() ! a,
      self() ! b,
      send_to(Kind),
      Result = drain(),
      process_flag(trap_exit, false),
      Result.

    drain() ->
      case next() of
        none -> [];
        {'EXIT', _, Reason} -> [{exit, Reason} | drain()];
        Message -> [Message | drain()]
      end.
    """

    test "go ahead of the ordinary ones only through a priority alias and with the option", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:aliases_test_priority, "f/1", """
        #{@priority_functions}

        send_to(several) ->
          Alias = alias([priority]),
          erlang:send(Alias, one, [priority]),
          erlang:exit(Alias, two, [priority]),
          self() ! c,
          erlang:send(alias([reply, priority]), three, [priority]);
        send_to(send_2) ->
          alias([priority]) ! one;
        send_to(send_3_without_option) ->
          erlang:send(alias([priority]), one, []);
        send_to(exit_2) ->
          exit(alias([priority]), one);
        send_to(exit_3_without_option) ->
          erlang:exit(alias([priority]), one, []);
        send_to(plain_alias) ->
          Alias = alias([]),
          erlang:send(Alias, one, [priority]),
          erlang:exit(Alias, two, [priority]);
        send_to(pid) ->
          erlang:send(self(), one, [priority]),
          erlang:exit(self(), two, [priority]);
        send_to(monitor_alias) ->
          Alias = monitor(time_offset, clock_service, [priority, {alias, explicit_unalias}]),
          erlang:send(Alias, one, [priority]),
          erlang:exit(Alias, two, [priority]).
        """)

      calls_with_results = [
        several: [:one, {:exit, :two}, :three, :a, :b, :c],
        send_2: [:a, :b, :one],
        send_3_without_option: [:a, :b, :one],
        exit_2: [:a, :b, {:exit, :one}],
        exit_3_without_option: [:a, :b, {:exit, :one}],
        plain_alias: [:a, :b, :one, {:exit, :two}],
        pid: [:a, :b, :one, {:exit, :two}],
        monitor_alias: [:a, :b, :one, {:exit, :two}]
      ]

      calls = Enum.map(calls_with_results, fn {kind, _result} -> {:f, [kind]} end)
      results = Enum.map(calls_with_results, fn {_kind, result} -> {:ok, result} end)

      assert assert_waits_like_beam(source, calls, tmp_dir) == results
    end

    # exit_signal/3 is new in OTP 29.
    if String.to_integer(System.otp_release()) >= 29 do
      test "exit_signal/3", %{tmp_dir: tmp_dir} do
        source =
          source(:aliases_test_priority_exit_signal, "f/1", """
          #{@priority_functions}

          send_to(Kind) ->
            {Alias, Opts} = case Kind of
              ahead -> {alias([priority]), [priority]};
              without_option -> {alias([priority]), []};
              plain_alias -> {alias([]), [priority]};
              pid -> {self(), [priority]}
            end,
            erlang:exit_signal(Alias, one, Opts).
          """)

        calls = Enum.map([:ahead, :without_option, :plain_alias, :pid], &{:f, [&1]})
        last = {:ok, [:a, :b, {:exit, :one}]}

        assert assert_waits_like_beam(source, calls, tmp_dir) ==
                 [{:ok, [{:exit, :one}, :a, :b]}, last, last, last]
      end
    end

    test "reach a process that waits past ordinary messages, which stay in order", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:aliases_test_priority_waiting, "f/0", """
        f() ->
          Parent = self(),
          Alias = alias([priority]),
          self() ! a,
          self() ! b,
          spawn(fun() ->
            erlang:send(Alias, first, [priority]),
            erlang:send(Alias, wanted, [priority]),
            Parent ! c,
            Parent ! done
          end),
          Wanted = receive wanted -> wanted after 5000 -> none end,
          receive done -> ok after 5000 -> none end,
          {Wanted, next(), next(), next(), next(), next()}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) ==
               [{:ok, {:wanted, :first, :a, :b, :c, :none}}]
    end
  end

  describe "the EXIT of a priority link" do
    # Each call has two ordinary messages in the mailbox first. The result has the messages in order,
    # with the reason in place of the EXIT message. A process made by child() ends when it gets go,
    # and links to the parent first when it gets {link, Opts}. A DOWN comes after an EXIT from the same
    # process, so start() waits for one, and the EXIT is in the mailbox before the first receive that
    # takes any message.
    @priority_link_functions """
    f(Arg) ->
      process_flag(trap_exit, true),
      self() ! a,
      self() ! b,
      Pid = start(Arg),
      Result = [message(), message(), message(), next()],
      process_flag(trap_exit, false),
      [case M of {'EXIT', Pid, Reason} -> {exit, Reason}; _ -> M end || M <- Result].

    child(Parent) ->
      receive
        {link, Opts} ->
          link(Parent, Opts),
          Parent ! {linked, self()},
          child(Parent);
        {exit, Reason} ->
          exit(Parent, Reason),
          Parent ! {exit_sent, self()},
          child(Parent);
        go ->
          exit(boom)
      end.

    down(Ref) ->
      receive {'DOWN', Ref, _, _, _} -> ok after 5000 -> none end.
    """

    @first [{:exit, :boom}, :a, :b, :none]
    @last [:a, :b, {:exit, :boom}, :none]

    test "goes ahead of the ordinary messages only when the receiving side has the option", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:aliases_test_priority_link, "f/1", """
        #{@priority_link_functions}

        start(Steps) ->
          Parent = self(),
          Pid = spawn(fun() -> child(Parent) end),
          [step(Step, Pid) || Step <- Steps],
          Ref = monitor(process, Pid),
          Pid ! go,
          down(Ref),
          Pid.

        step(link, Pid) ->
          link(Pid);
        step(unlink, Pid) ->
          unlink(Pid);
        step({link, Opts}, Pid) ->
          link(Pid, Opts);
        step({other_side, Opts}, Pid) ->
          Pid ! {link, Opts},
          receive {linked, Pid} -> ok after 5000 -> none end.
        """)

      calls_with_results = [
        {[link: [:priority]], @first},
        {[link: [], link: [:priority]], @first},
        {[link: [:priority], other_side: []], @first},
        {[other_side: [], link: [:priority]], @first},
        {[:link], @last},
        {[{:link, [:priority]}, :link], @last},
        {[link: [:priority], link: []], @last},
        {[{:link, [:priority]}, :unlink, :link], @last},
        {[other_side: [:priority]], @last},
        {[link: [], other_side: [:priority]], @last},
        {[other_side: [:priority], link: []], @last}
      ]

      assert_priority_links(source, calls_with_results, tmp_dir)
    end

    test "goes ahead with the option inside link of spawn_opt/4", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_priority_link_spawn, "f/1, crash/0", """
        #{@priority_link_functions}

        crash() -> exit(boom).

        start(Opts) ->
          {Pid, Ref} = spawn_opt(aliases_test_priority_link_spawn, crash, [], [monitor | Opts]),
          down(Ref),
          Pid.
        """)

      calls_with_results = [
        {[link: [:priority]], @first},
        {[{:link, [:priority]}, :link], @first},
        {[:link, {:link, [:priority]}], @first},
        {[link: [], link: [:priority]], @first},
        {[:link], @last},
        {[link: []], @last},
        {[link: [:priority], link: []], @last}
      ]

      assert_priority_links(source, calls_with_results, tmp_dir)
    end

    test "goes ahead for something that isn't alive, and exit/2 from a linked process doesn't", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:aliases_test_priority_link_immediate, "f/1", """
        #{@priority_link_functions}

        start({Kind, Opts}) ->
          Target = target(Kind),
          link(Target, Opts),
          Type = case Kind of port -> port; _ -> process end,
          down(monitor(Type, Target)),
          Target;
        start(exit) ->
          Parent = self(),
          Pid = spawn(fun() -> child(Parent) end),
          link(Pid, [priority]),
          Pid ! {exit, sent},
          receive {exit_sent, Pid} -> ok after 5000 -> none end,
          Pid.

        target(dead_pid) ->
          {Pid, Ref} = spawn_opt(erlang, is_atom, [a], [monitor]),
          down(Ref),
          Pid;
        target(port) ->
          closed_port();
        target(remote_pid) ->
          remote_pid().
        """)

      calls_with_results = [
        {{:dead_pid, [:priority]}, [{:exit, :noproc}, :a, :b, :none]},
        {{:port, [:priority]}, [{:exit, :noproc}, :a, :b, :none]},
        {{:remote_pid, [:priority]}, [{:exit, :noconnection}, :a, :b, :none]},
        {{:dead_pid, []}, [:a, :b, {:exit, :noproc}, :none]},
        {{:port, []}, [:a, :b, {:exit, :noproc}, :none]},
        {{:remote_pid, []}, [:a, :b, {:exit, :noconnection}, :none]},
        {:exit, [:a, :b, {:exit, :sent}, :none]}
      ]

      assert_priority_links(source, calls_with_results, tmp_dir)
    end

    defp assert_priority_links(source, calls_with_results, tmp_dir) do
      calls = Enum.map(calls_with_results, fn {arg, _result} -> {:f, [arg]} end)
      results = Enum.map(calls_with_results, fn {_arg, result} -> {:ok, result} end)

      assert assert_waits_like_beam(source, calls, tmp_dir) == results
    end
  end

  describe "the DOWN of a priority monitor" do
    # Each call has two ordinary messages in the mailbox first. The result has the messages in order,
    # with {down, Tag, Reason} and {exit, Reason} in place of the DOWN and EXIT messages. settle()
    # waits for the DOWN of a plain monitor made last, which comes after the other signals from the
    # same process, so all the messages are in the mailbox before the first receive that takes any.
    @priority_monitor_functions """
    f(Arg) ->
      process_flag(trap_exit, true),
      self() ! a,
      self() ! b,
      start(Arg),
      Result = drain(),
      process_flag(trap_exit, false),
      Result.

    drain() ->
      case next() of
        none -> [];
        {'EXIT', _, Reason} -> [{exit, Reason} | drain()];
        {Tag, _, _, _, Reason} -> [{down, Tag, Reason} | drain()];
        Message -> [Message | drain()]
      end.

    settle(Type, Item) ->
      Ref = monitor(Type, Item),
      fun() -> receive {'DOWN', Ref, _, _, _} -> ok after 5000 -> none end end.
    """

    test "goes ahead of the ordinary messages when the process ends, behind the EXIT of a priority link",
         %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_priority_monitor, "f/1", """
        #{@priority_monitor_functions}

        start(Steps) ->
          Pid = spawn(fun() -> receive go -> exit(boom) end end),
          [step(Step, Pid) || Step <- Steps],
          Settle = settle(process, Pid),
          Pid ! go,
          Settle().

        step({monitor, Opts}, Pid) -> monitor(process, Pid, Opts);
        step({link, Opts}, Pid) -> link(Pid, Opts).
        """)

      down = {:down, :DOWN, :boom}
      exit = {:exit, :boom}

      calls_with_results = [
        {[monitor: []], [:a, :b, down]},
        {[monitor: [:priority]], [down, :a, :b]},
        {[monitor: [:priority, tag: :t]], [{:down, :t, :boom}, :a, :b]},
        {[monitor: [:priority, alias: :explicit_unalias]], [down, :a, :b]},
        {[monitor: [], monitor: [:priority, tag: :t], monitor: [:priority, tag: :u]],
         [{:down, :t, :boom}, {:down, :u, :boom}, :a, :b, down]},
        {[monitor: [:priority], link: [:priority]], [exit, down, :a, :b]},
        {[monitor: [:priority], link: []], [down, :a, :b, exit]},
        {[monitor: [], link: [:priority]], [exit, :a, :b, down]}
      ]

      assert_priority_monitors(source, calls_with_results, tmp_dir)
    end

    test "goes ahead with the option inside monitor of spawn_opt/4", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_priority_monitor_spawn, "f/1, crash/0", """
        #{@priority_monitor_functions}

        crash() -> receive go -> exit(boom) end.

        start(Opts) ->
          {Pid, _} = spawn_opt(aliases_test_priority_monitor_spawn, crash, [], Opts),
          Settle = settle(process, Pid),
          Pid ! go,
          Settle().
        """)

      down = {:down, :DOWN, :boom}

      calls_with_results = [
        {[:monitor], [:a, :b, down]},
        {[monitor: [:priority]], [down, :a, :b]},
        {[:monitor, {:monitor, [:priority]}], [down, :a, :b]},
        {[{:monitor, [:priority]}, :monitor], [:a, :b, down]},
        {[monitor: [:priority], monitor: []], [:a, :b, down]},
        {[link: [:priority], monitor: [:priority]], [{:exit, :boom}, down, :a, :b]}
      ]

      assert_priority_monitors(source, calls_with_results, tmp_dir)
    end

    test "goes ahead for something that isn't alive", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_priority_monitor_immediate, "f/1", """
        #{@priority_monitor_functions}

        start({Kind, Opts}) ->
          {Type, Item} = target(Kind),
          monitor(Type, Item, Opts),
          (settle(Type, Item))().

        target(dead_pid) ->
          {Pid, Ref} = spawn_opt(erlang, is_atom, [a], [monitor]),
          receive {'DOWN', Ref, _, _, _} -> ok after 5000 -> none end,
          {process, Pid};
        target(name) ->
          {process, aliases_test_no_such_name};
        target(port) ->
          {port, closed_port()};
        target(remote_pid) ->
          {process, remote_pid()}.
        """)

      calls_with_results =
        for {kind, reason} <- [
              dead_pid: :noproc,
              name: :noproc,
              port: :noproc,
              remote_pid: :noconnection
            ],
            {opts, ahead?} <- [{[], false}, {[:priority], true}] do
          down = {:down, :DOWN, reason}
          {{kind, opts}, if(ahead?, do: [down, :a, :b], else: [:a, :b, down])}
        end

      assert_priority_monitors(source, calls_with_results, tmp_dir)
    end

    defp assert_priority_monitors(source, calls_with_results, tmp_dir) do
      calls = Enum.map(calls_with_results, fn {arg, _result} -> {:f, [arg]} end)
      results = Enum.map(calls_with_results, fn {_arg, result} -> {:ok, result} end)

      assert assert_waits_like_beam(source, calls, tmp_dir) == results
    end
  end

  describe "GenServer.call/2,3 with a timeout" do
    test "to a hand-written server that replies, replies too late or ends", %{tmp_dir: tmp_dir} do
      source =
        source(:aliases_test_gen_server_call, "reply/0, late_reply/0, ended/0", """
        reply() ->
          Server = spawn(fun() ->
            receive {'$gen_call', From, {double, N}} -> 'Elixir.GenServer':reply(From, 2 * N) end
          end),
          {'Elixir.GenServer':call(Server, {double, 21}), next()}.

        late_reply() ->
          Parent = self(),
          Server = spawn(fun() ->
            receive {'$gen_call', From, request} -> ok end,
            receive go -> ok end,
            'Elixir.GenServer':reply(From, late),
            Parent ! replied
          end),
          Result = failed_call(Server, 50),
          Server ! go,
          {Result, message(), next()}.

        ended() ->
          Server = spawn(fun() -> receive {'$gen_call', _, request} -> exit(boom) end end),
          {failed_call(Server, 5000), next()}.

        failed_call(Server, Timeout) ->
          try 'Elixir.GenServer':call(Server, request, Timeout)
          catch exit:{Reason, {'Elixir.GenServer', call, [Server, request, Timeout]}} -> {exit, Reason}
          end.
        """)

      calls = [{:reply, []}, {:late_reply, []}, {:ended, []}]

      assert assert_waits_like_beam(source, calls, tmp_dir, [GenServer, :gen]) == [
               {:ok, {42, :none}},
               {:ok, {{:exit, :timeout}, :replied, :none}},
               {:ok, {{:exit, :boom}, :none}}
             ]
    end
  end
end
