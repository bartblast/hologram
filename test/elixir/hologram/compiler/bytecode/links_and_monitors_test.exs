defmodule Hologram.Compiler.Bytecode.LinksAndMonitorsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  @moduletag :tmp_dir

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # An Erlang expression that receives with a fun, which skips a message that is a, and at the next one
  # flushes the DOWN of Ref and raises.
  @flush_and_raise """
  catch prim_eval:'receive'(fun
    (a) -> nomatch;
    (_) -> demonitor(Ref, [flush]), throw(stopped)
  end, 0)\
  """

  # Erlang functions the sources below share. A process made by waiting() waits for go before it
  # does anything, so the caller can link to it first. dead_pid() gives the PID of a process that
  # has ended. remote_pid() and remote_port() are of another node, which there is no other way to
  # make without a second node.
  @helpers """
  waiting(Fun) ->
    spawn(fun() -> receive go -> Fun() end end).
  dead_pid() ->
    process_flag(trap_exit, true),
    Pid = waiting(fun() -> ok end),
    link(Pid),
    Pid ! go,
    receive {'EXIT', Pid, normal} -> ok end,
    process_flag(trap_exit, false),
    Pid.
  closed_port() ->
    list_to_port("#Port<0.99999>").
  remote_pid() ->
    binary_to_term(<<131, 88, 119, 6, "a@host", 5:32, 0:32, 7:32>>).
  remote_port() ->
    binary_to_term(<<131, 120, 119, 6, "a@host", 5:64, 7:32>>).
  """

  defp source(module, exports, functions) do
    """
    -module(#{module}).
    -export([#{exports}]).
    #{functions}
    #{@helpers}
    """
  end

  defp object_code(module) do
    {^module, binary, _file} = :code.get_object_code(module)
    binary
  end

  # For calls that wait, which only pausable code can do. The opts go to run_js/4.
  defp assert_waits_like_beam(source, calls, tmp_dir, opts \\ []) do
    binary = compile_erlang(source)
    js_results = run_js(binary, calls, tmp_dir, [pausable: :all] ++ opts)

    assert js_results == run_beam(binary, calls)

    js_results
  end

  describe "link/1" do
    test "to itself", %{tmp_dir: tmp_dir} do
      source = source(:links_test_link_self, "f/0", "f() -> {link(self()), unlink(self())}.")

      assert run_beam(compile_erlang(source), [{:f, []}]) == [{:ok, {true, true}}]
      assert_runs_like_beam(source, [{:f, []}], tmp_dir)
    end

    test "to a port, which is never alive", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_link_port, "f/0, trapping/0", """
        f() -> link(closed_port()).
        trapping() ->
          Port = closed_port(),
          process_flag(trap_exit, true),
          Result = link(Port),
          {Result, receive M -> M =:= {'EXIT', Port, noproc} after 0 -> none end}.
        """)

      calls = [{:f, []}, {:trapping, []}]

      assert run_beam(compile_erlang(source), calls) ==
               [{:error, :error, :noproc}, {:ok, {true, true}}]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "to a process of another node", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_link_remote, "trapping/0", """
        trapping() ->
          Pid = remote_pid(),
          process_flag(trap_exit, true),
          Result = link(Pid),
          {Result, receive M -> M =:= {'EXIT', Pid, noconnection} after 0 -> none end}.
        """)

      calls = [{:trapping, []}]

      assert run_beam(compile_erlang(source), calls) == [{:ok, {true, true}}]
      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "to a process of another node ends the caller when it doesn't trap exits", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:links_test_link_remote_ends, "f/0", """
        f() ->
          process_flag(trap_exit, true),
          Pid = waiting(fun() -> link(remote_pid()), receive after 1000 -> alive end end),
          link(Pid),
          Pid ! go,
          receive {'EXIT', Pid, Reason} -> Reason end.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) == [{:ok, :noconnection}]
    end

    test "to a process that has ended", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_link_dead, "f/0, trapping/0", """
        f() -> link(dead_pid()).
        trapping() ->
          Pid = dead_pid(),
          process_flag(trap_exit, true),
          Result = link(Pid),
          {Result, receive M -> M =:= {'EXIT', Pid, noproc} after 0 -> none end}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}, {:trapping, []}], tmp_dir) ==
               [{:error, :error, :noproc}, {:ok, {true, true}}]
    end

    test "twice makes one link, which one unlink takes away", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_link_twice, "once/0, unlinked/0", """
        once() ->
          process_flag(trap_exit, true),
          Pid = waiting(fun() -> exit(boom) end),
          {link(Pid), link(Pid)},
          Pid ! go,
          First = receive {'EXIT', Pid, Reason} -> Reason end,
          {First, receive M -> M after 50 -> none end}.
        unlinked() ->
          process_flag(trap_exit, true),
          Pid = waiting(fun() -> exit(boom) end),
          link(Pid),
          link(Pid),
          unlink(Pid),
          Pid ! go,
          receive M -> M after 50 -> none end.
        """)

      assert assert_waits_like_beam(source, [{:once, []}, {:unlinked, []}], tmp_dir) ==
               [{:ok, {:boom, :none}}, {:ok, :none}]
    end

    # Client stacktraces are off, so summary/1 leaves the stacktrace out.
    @tag :capture_log
    test "gives the trapping process the reason the linked one ended with", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_link_reasons, "f/1", """
        f(How) ->
          process_flag(trap_exit, true),
          Pid = waiting(fun() -> finish(How) end),
          link(Pid),
          Pid ! go,
          receive {'EXIT', Pid, Reason} -> summary(Reason) end.
        finish(return) -> ok;
        finish(exit) -> exit(boom);
        finish(error) -> error(oops);
        finish(badarith) -> 1 + list_to_atom("a");
        finish(raise) -> erlang:raise(error, oops, [{m, f, 1, []}]);
        finish(throw) -> throw(t).
        summary({Reason, Stacktrace}) when is_list(Stacktrace) -> {Reason, stacktrace};
        summary(Reason) -> Reason.
        """)

      calls = Enum.map([:return, :exit, :error, :badarith, :raise, :throw], &{:f, [&1]})

      assert assert_waits_like_beam(source, calls, tmp_dir) == [
               {:ok, :normal},
               {:ok, :boom},
               {:ok, {:oops, :stacktrace}},
               {:ok, {:badarith, :stacktrace}},
               {:ok, {:oops, :stacktrace}},
               {:ok, {{:nocatch, :t}, :stacktrace}}
             ]

      # The BEAM's crash logs go through the logger proxy, so they can come after the test stops
      # capturing. The call returns once the proxy has handled them.
      :sys.get_state(:logger_proxy)
    end

    test "ends the caller with the reason of a linked process when it doesn't trap exits", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:links_test_link_ends, "f/1", """
        f(How) ->
          process_flag(trap_exit, true),
          Pid = waiting(fun() ->
            Linked = waiting(fun() -> finish(How) end),
            link(Linked),
            Ref = monitor(process, Linked),
            Linked ! go,
            receive {'DOWN', Ref, process, Linked, _} -> alive end
          end),
          link(Pid),
          Pid ! go,
          receive {'EXIT', Pid, Reason} -> Reason end.
        finish(return) -> ok;
        finish(exit) -> exit(boom).
        """)

      assert assert_waits_like_beam(source, [{:f, [:return]}, {:f, [:exit]}], tmp_dir) ==
               [{:ok, :normal}, {:ok, :boom}]
    end

    test "with a bad argument", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_link_badarg, "f/1", """
        f(atom) -> link(a);
        f(remote_port) -> link(remote_port()).
        """)

      calls = [{:f, [:atom]}, {:f, [:remote_port]}]

      assert run_beam(compile_erlang(source), calls) ==
               [{:error, :error, :badarg}, {:error, :error, :badarg}]

      assert_runs_like_beam(source, calls, tmp_dir)
    end
  end

  describe "link/2" do
    test "each kind of target and option", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_link_opts, "f/3", """
        f(Kind, Opts, IsTrapping) ->
          Target = target(Kind),
          process_flag(trap_exit, IsTrapping),
          Result = link(Target, Opts),
          {Result, receive {'EXIT', Target, Reason} -> Reason after 0 -> none end}.
        target(self) -> self();
        target(dead_pid) -> dead_pid();
        target(port) -> closed_port();
        target(remote_pid) -> remote_pid();
        target(remote_port) -> remote_port();
        target(Target) -> Target.
        """)

      calls_with_results =
        for opts <- [[], [:priority], [:priority, :priority]],
            {kind, trapping?, result} <- [
              {:self, false, {:ok, {true, :none}}},
              {:self, true, {:ok, {true, :none}}},
              {:dead_pid, false, {:error, :error, :noproc}},
              {:dead_pid, true, {:ok, {true, :noproc}}},
              {:port, false, {:error, :error, :noproc}},
              {:port, true, {:ok, {true, :noproc}}},
              {:remote_pid, true, {:ok, {true, :noconnection}}},
              {:remote_port, false, {:error, :error, :badarg}},
              {:a, false, {:error, :error, :badarg}}
            ] do
          {{:f, [kind, opts, trapping?]}, result}
        end

      bad_calls_with_results =
        for kind <- [:self, :dead_pid, :a],
            opts <- [:priority, [:a], [:priority | :priority], [{:priority, true}]] do
          {{:f, [kind, opts, false]}, {:error, :error, :badarg}}
        end

      {calls, results} = Enum.unzip(calls_with_results ++ bad_calls_with_results)

      assert assert_waits_like_beam(source, calls, tmp_dir) == results
    end

    test "the end of the linked process, trapping and not", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_link_opts_ends, "trapping/1, not_trapping/1", """
        trapping(Opts) ->
          process_flag(trap_exit, true),
          Pid = waiting(fun() -> exit(boom) end),
          link(Pid, Opts),
          Pid ! go,
          receive {'EXIT', Pid, Reason} -> Reason after 5000 -> none end.
        not_trapping(Opts) ->
          Pid = waiting(fun() ->
            Linked = waiting(fun() -> exit(boom) end),
            link(Linked, Opts),
            Linked ! go,
            receive after 5000 -> alive end
          end),
          Ref = monitor(process, Pid),
          Pid ! go,
          receive {'DOWN', Ref, process, Pid, Reason} -> Reason after 10000 -> none end.
        """)

      calls = for fun <- [:trapping, :not_trapping], opts <- [[], [:priority]], do: {fun, [opts]}

      assert assert_waits_like_beam(source, calls, tmp_dir) == List.duplicate({:ok, :boom}, 4)
    end

    test "to a process of another node ends the caller when it doesn't trap exits", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:links_test_link_opts_remote_ends, "f/1", """
        f(Opts) ->
          Pid = waiting(fun() ->
            link(remote_pid(), Opts),
            receive after 5000 -> alive end
          end),
          Ref = monitor(process, Pid),
          Pid ! go,
          receive {'DOWN', Ref, process, Pid, Reason} -> Reason after 10000 -> none end.
        """)

      assert assert_waits_like_beam(source, [{:f, [[]]}, {:f, [[:priority]]}], tmp_dir) ==
               [{:ok, :noconnection}, {:ok, :noconnection}]
    end
  end

  describe "unlink/1" do
    test "of a process it isn't linked to, one that has ended, a port and one of another node", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:links_test_unlink_not_linked, "f/0, dead/0", """
        f() ->
          Pid = waiting(fun() -> ok end),
          Result = {unlink(Pid), unlink(closed_port()), unlink(remote_pid())},
          Pid ! go,
          Result.
        dead() -> unlink(dead_pid()).
        """)

      calls = [{:f, []}]

      assert run_beam(compile_erlang(source), calls) == [{:ok, {true, true, true}}]
      assert_runs_like_beam(source, calls, tmp_dir)
      assert assert_waits_like_beam(source, [{:dead, []}], tmp_dir) == [{:ok, true}]
    end

    test "takes the link away from both ends", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_unlink_both_ends, "from_caller/0, from_linked/0", """
        from_caller() ->
          process_flag(trap_exit, true),
          Pid = waiting(fun() -> exit(boom) end),
          link(Pid),
          unlink(Pid),
          Pid ! go,
          receive M -> M after 50 -> none end.
        from_linked() ->
          process_flag(trap_exit, true),
          Self = self(),
          Pid = waiting(fun() -> unlink(Self), exit(boom) end),
          link(Pid),
          Pid ! go,
          receive M -> M after 50 -> none end.
        """)

      calls = [{:from_caller, []}, {:from_linked, []}]

      assert assert_waits_like_beam(source, calls, tmp_dir) == [{:ok, :none}, {:ok, :none}]
    end

    test "leaves an EXIT message that is already in the mailbox", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_unlink_exit_stays, "f/0", """
        f() ->
          process_flag(trap_exit, true),
          Pid = waiting(fun() -> exit(boom) end),
          link(Pid),
          Ref = monitor(process, Pid),
          Pid ! go,
          receive {'DOWN', Ref, process, Pid, boom} -> ok end,
          Result = unlink(Pid),
          {Result, receive M -> M =:= {'EXIT', Pid, boom} after 0 -> none end}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) == [{:ok, {true, true}}]
    end

    test "with a bad argument", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_unlink_badarg, "f/1", """
        f(atom) -> unlink(a);
        f(remote_port) -> unlink(remote_port()).
        """)

      calls = [{:f, [:atom]}, {:f, [:remote_port]}]

      assert run_beam(compile_erlang(source), calls) ==
               [{:error, :error, :badarg}, {:error, :error, :badarg}]

      assert_runs_like_beam(source, calls, tmp_dir)
    end
  end

  describe "exit/2" do
    test "to itself ends the caller, past any catch and after", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_exit_self, "f/1", """
        f(Reason) ->
          process_flag(trap_exit, true),
          Self = self(),
          Pid = waiting(fun() ->
            try
              exit(self(), Reason),
              Self ! went_on
            catch
              _:_ -> Self ! caught
            after
              Self ! after_ran
            end
          end),
          link(Pid),
          Pid ! go,
          Exit = receive {'EXIT', Pid, R} -> R end,
          {Exit, receive M -> M after 50 -> none end}.
        """)

      calls = [{:f, [:normal]}, {:f, [:boom]}, {:f, [:kill]}]

      assert assert_waits_like_beam(source, calls, tmp_dir) == [
               {:ok, {:normal, :none}},
               {:ok, {:boom, :none}},
               {:ok, {:killed, :none}}
             ]
    end

    test "to itself in a plain call stops it with the exit", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_exit_self_plain, "f/1", """
        f(Reason) ->
          try exit(self(), Reason) of
            _ -> went_on
          catch
            _:_ -> caught
          end.
        """)

      calls = [{:f, [:normal]}, {:f, [:boom]}]

      assert run_beam(compile_erlang(source), calls) ==
               [{:error, :exit, :normal}, {:error, :exit, :boom}]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "to itself when trapping gives an EXIT message, except for kill", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_exit_self_trapping, "f/1, kill/0", """
        f(Reason) ->
          process_flag(trap_exit, true),
          Result = exit(self(), Reason),
          Self = self(),
          {Result, receive M -> M =:= {'EXIT', Self, Reason} after 0 -> none end}.
        kill() ->
          process_flag(trap_exit, true),
          Pid = waiting(fun() ->
            process_flag(trap_exit, true),
            exit(self(), kill),
            receive after 1000 -> alive end
          end),
          link(Pid),
          Pid ! go,
          receive {'EXIT', Pid, R} -> R end.
        """)

      calls = [{:f, [:normal]}, {:f, [:boom]}]

      assert run_beam(compile_erlang(source), calls) == [{:ok, {true, true}}, {:ok, {true, true}}]
      assert_runs_like_beam(source, calls, tmp_dir)
      assert assert_waits_like_beam(source, [{:kill, []}], tmp_dir) == [{:ok, :killed}]
    end

    test "to another process", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_exit_other, "f/1, waiting_in_receive/0, trapping/1", """
        f(Reason) ->
          process_flag(trap_exit, true),
          Pid = waiting(fun() -> ok end),
          link(Pid),
          Result = exit(Pid, Reason),
          Pid ! go,
          {Result, receive {'EXIT', Pid, R} -> R end}.
        waiting_in_receive() ->
          process_flag(trap_exit, true),
          Pid = spawn(fun() -> receive after 60000 -> timeout end end),
          link(Pid),
          exit(Pid, boom),
          receive {'EXIT', Pid, R} -> R end.
        trapping(Reason) ->
          Self = self(),
          Pid = spawn(fun() ->
            process_flag(trap_exit, true),
            Self ! ready,
            receive M -> Self ! {got, M} end
          end),
          receive ready -> ok end,
          exit(Pid, Reason),
          receive {got, M} -> M =:= {'EXIT', Self, Reason} end.
        """)

      calls = [
        {:f, [:normal]},
        {:f, [:boom]},
        {:f, [:kill]},
        {:waiting_in_receive, []},
        {:trapping, [:normal]},
        {:trapping, [:boom]}
      ]

      assert assert_waits_like_beam(source, calls, tmp_dir) == [
               {:ok, {true, :normal}},
               {:ok, {true, :boom}},
               {:ok, {true, :killed}},
               {:ok, :boom},
               {:ok, true},
               {:ok, true}
             ]
    end

    test "to a process that owns ETS tables deletes them or gives them to the heir first", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:links_test_exit_ets_owner, "f/0", """
        f() ->
          process_flag(trap_exit, true),
          Self = self(),
          Pid = spawn(fun() ->
            Tid = ets:new(links_test_kept, [{heir, Self, inherited}]),
            ets:insert(Tid, {key, value}),
            Self ! {tables, Tid, ets:new(links_test_dropped, [])},
            receive after 60000 -> timeout end
          end),
          {Kept, Dropped} = receive {tables, K, D} -> {K, D} end,
          link(Pid),
          Ref = monitor(process, Pid),
          exit(Pid, boom),
          M1 = receive M -> M end,
          M2 = receive N -> N end,
          M3 = receive O -> O end,
          {M1 =:= {'ETS-TRANSFER', Kept, Pid, inherited},
           M2 =:= {'EXIT', Pid, boom},
           M3 =:= {'DOWN', Ref, process, Pid, boom},
           ets:lookup(Kept, key),
           try ets:lookup(Dropped, key) catch error:badarg -> deleted end}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) == [
               {:ok, {true, true, true, [{:key, :value}], :deleted}}
             ]
    end

    test "to a process that was given an ETS table deletes it", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_exit_ets_receiver, "f/0", """
        f() ->
          process_flag(trap_exit, true),
          Self = self(),
          Pid = spawn(fun() ->
            receive
              {'ETS-TRANSFER', T, From, Gift} ->
                IsOwner = ets:info(T, owner) =:= self(),
                Inserted = ets:insert(T, {new, 2}),
                Self ! {given, From =:= Self, Gift, IsOwner, Inserted}
            end,
            receive after 60000 -> timeout end
          end),
          link(Pid),
          Tid = ets:new(links_test_given, []),
          ets:insert(Tid, {old, 1}),
          Result = ets:give_away(Tid, Pid, gift),
          Given = receive {given, _, _, _, _} = M -> M end,
          Info = {ets:info(Tid, owner) =:= Pid, ets:lookup(Tid, old), ets:lookup(Tid, new)},
          Refused = try ets:insert(Tid, {a}) catch error:badarg -> refused end,
          exit(Pid, boom),
          receive {'EXIT', Pid, boom} -> ok end,
          {Result, Given, Info, Refused, ets:info(Tid, owner)}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) == [
               {:ok,
                {true, {:given, true, :gift, true, true}, {true, [old: 1], [new: 2]}, :refused,
                 :undefined}}
             ]
    end

    test "to a process it's linked to ends the caller", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_exit_linked, "f/1", """
        f(Reason) ->
          process_flag(trap_exit, true),
          Pid = waiting(fun() ->
            Child = waiting(fun() -> ok end),
            link(Child),
            Ref = monitor(process, Child),
            exit(Child, Reason),
            receive {'DOWN', Ref, process, Child, _} -> alive end
          end),
          link(Pid),
          Pid ! go,
          receive {'EXIT', Pid, R} -> R end.
        """)

      assert assert_waits_like_beam(source, [{:f, [:kill]}, {:f, [:boom]}], tmp_dir) ==
               [{:ok, :killed}, {:ok, :boom}]
    end

    test "to a process that has ended, a port, a process of another node and a reference", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:links_test_exit_nowhere, "f/0, dead/0", """
        f() ->
          {exit(closed_port(), kill), exit(remote_pid(), kill), exit(make_ref(), kill),
           receive M -> M after 0 -> none end}.
        dead() -> exit(dead_pid(), kill).
        """)

      assert run_beam(compile_erlang(source), [{:f, []}]) == [{:ok, {true, true, true, :none}}]
      assert_runs_like_beam(source, [{:f, []}], tmp_dir)
      assert assert_waits_like_beam(source, [{:dead, []}], tmp_dir) == [{:ok, true}]
    end

    test "with a bad argument", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_exit_badarg, "f/1", """
        f(atom) -> exit(a, boom);
        f(name) -> exit({a, node()}, boom);
        f(remote_port) -> exit(remote_port(), boom).
        """)

      calls = [{:f, [:atom]}, {:f, [:name]}, {:f, [:remote_port]}]

      assert run_beam(compile_erlang(source), calls) ==
               List.duplicate({:error, :error, :badarg}, 3)

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "Process.exit/2", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_process_exit, "f/0, itself/0", """
        f() ->
          process_flag(trap_exit, true),
          Pid = waiting(fun() -> ok end),
          link(Pid),
          Result = 'Elixir.Process':exit(Pid, boom),
          {Result, receive {'EXIT', Pid, R} -> R end}.
        itself() -> 'Elixir.Process':exit(self(), boom).
        """)

      assert run_beam(compile_erlang(source), [{:itself, []}]) == [{:error, :exit, :boom}]

      {Process, process_binary, _file} = :code.get_object_code(Process)

      assert_runs_like_beam(source, [{:itself, []}], tmp_dir, other_modules: [process_binary])

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir, other_modules: [process_binary]) ==
               [{:ok, {true, :boom}}]
    end
  end

  describe "exit/3 and exit_signal/2,3" do
    # exit_signal/3 is new in OTP 29.
    if String.to_integer(System.otp_release()) >= 29 do
      @exit_functions [
        exit: [[]],
        exit: [[:priority]],
        exit_signal: [],
        exit_signal: [[:priority]]
      ]
      @functions_with_options [:exit, :exit_signal]
    else
      @exit_functions [exit: [[]], exit: [[:priority]], exit_signal: []]
      @functions_with_options [:exit]
    end

    # The process gets the signal from itself or from its parent, by its PID or an alias. When it
    # lives on, it ends with what the function returned and the message it got as the reason.
    test "each reason, to itself and to another process, trapping exits and not", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:links_test_exit_signals, "f/6", """
        f(Function, Opts, Sender, Kind, Trap, Reason) ->
          Parent = self(),
          Pid = spawn(fun() ->
            process_flag(trap_exit, Trap),
            Dest = case Kind of pid -> self(); alias -> alias([]) end,
            receive go -> ok end,
            Result = case Sender of
              own -> apply(erlang, Function, [Dest, Reason | Opts]);
              parent -> Parent ! {dest, Dest}, true
            end,
            Parent ! {sent, self()},
            receive go_on -> ok end,
            Self = self(),
            Message = receive
              {'EXIT', Self, R} -> {own, R};
              {'EXIT', Parent, R} -> {parent, R}
            after 0 -> none
            end,
            exit({lived, Result, Message})
          end),
          Ref = monitor(process, Pid),
          Pid ! go,
          Sent = case Sender of
            own -> true;
            parent -> receive {dest, D} -> apply(erlang, Function, [D, Reason | Opts]) end
          end,
          receive
            {sent, Pid} -> Pid ! go_on;
            {'DOWN', Ref, process, Pid, _} = Down -> self() ! Down
          end,
          receive {'DOWN', Ref, process, Pid, DownReason} -> {Sent, DownReason} end.
        """)

      calls_with_results =
        for {function, opts} <- @exit_functions,
            sender <- [:own, :parent],
            kind <- [:pid, :alias],
            trap <- [true, false],
            reason <- [:normal, :boom, :kill] do
          down =
            cond do
              reason == :kill -> :killed
              trap -> {:lived, true, {sender, reason}}
              reason == :boom -> :boom
              {function, sender, kind} == {:exit, :own, :pid} -> :normal
              true -> {:lived, true, :none}
            end

          {{:f, [function, opts, sender, kind, trap, reason]}, {:ok, {true, down}}}
        end

      {calls, results} = Enum.unzip(calls_with_results)

      assert assert_waits_like_beam(source, calls, tmp_dir) == results
    end

    test "to a process that has ended, a port, a process of another node and a reference", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:links_test_exit_signals_nowhere, "f/3", """
        f(Function, Opts, Kind) ->
          {apply(erlang, Function, [dest(Kind), kill | Opts]), receive M -> M after 0 -> none end}.
        dest(dead) -> dead_pid();
        dest(port) -> closed_port();
        dest(remote) -> remote_pid();
        dest(ref) -> make_ref().
        """)

      calls =
        for {function, opts} <- @exit_functions, kind <- [:dead, :port, :remote, :ref] do
          {:f, [function, opts, kind]}
        end

      assert assert_waits_like_beam(source, calls, tmp_dir) ==
               List.duplicate({:ok, {true, :none}}, length(calls))
    end

    test "with a bad argument", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_exit_signals_badarg, "f/3", """
        f(Function, Opts, Kind) -> apply(erlang, Function, [dest(Kind), kill | Opts]).
        dest(self) -> self();
        dest(atom) -> a;
        dest(remote_port) -> remote_port().
        """)

      bad_dest_calls =
        for {function, opts} <- @exit_functions, kind <- [:atom, :remote_port] do
          {:f, [function, opts, kind]}
        end

      bad_option_calls =
        for function <- @functions_with_options,
            opts <- [:priority, [:a], [:priority | :priority], [{:priority, true}]],
            kind <- [:self, :atom] do
          {:f, [function, [opts], kind]}
        end

      calls = bad_dest_calls ++ bad_option_calls

      assert run_beam(compile_erlang(source), calls) ==
               List.duplicate({:error, :error, :badarg}, length(calls))

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "called directly", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_exit_signals_direct, "f/0", """
        f() ->
          process_flag(trap_exit, true),
          Self = self(),
          Results = {erlang:exit(self(), one, [priority]), erlang:exit_signal(self(), two)},
          {Results,
           receive {'EXIT', Self, R1} -> R1 end,
           receive {'EXIT', Self, R2} -> R2 end}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) ==
               [{:ok, {{true, true}, :one, :two}}]
    end
  end

  describe "monitor/2" do
    # Client stacktraces are off, so summary/1 leaves the stacktrace out.
    @tag :capture_log
    test "gives the reason the process ended with", %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_reasons, "f/1", """
        f(How) ->
          Pid = waiting(fun() -> finish(How) end),
          Ref = monitor(process, Pid),
          Pid ! go,
          receive {'DOWN', Ref, process, Item, Reason} -> {Item =:= Pid, summary(Reason)} end.
        finish(return) -> ok;
        finish(killed) -> exit(self(), kill);
        finish(exit) -> exit(boom);
        finish(error) -> error(oops);
        finish(raise) -> erlang:raise(error, oops, [{m, f, 1, []}]);
        finish(throw) -> throw(t).
        summary({Reason, Stacktrace}) when is_list(Stacktrace) -> {Reason, stacktrace};
        summary(Reason) -> Reason.
        """)

      calls = Enum.map([:return, :exit, :error, :raise, :throw, :killed], &{:f, [&1]})

      assert assert_waits_like_beam(source, calls, tmp_dir) == [
               {:ok, {true, :normal}},
               {:ok, {true, :boom}},
               {:ok, {true, {:oops, :stacktrace}}},
               {:ok, {true, {:oops, :stacktrace}}},
               {:ok, {true, {{:nocatch, :t}, :stacktrace}}},
               {:ok, {true, :killed}}
             ]

      # The BEAM's crash logs go through the logger proxy, so they can come after the test stops
      # capturing. The call returns once the proxy has handled them.
      :sys.get_state(:logger_proxy)
    end

    test "of something that isn't alive fires at once", %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_not_alive, "f/1, dead/0", """
        f(remote) -> down(process, remote_pid(), remote_pid());
        f(port) -> down(port, closed_port(), closed_port());
        f(name) -> down(process, my_name, {my_name, node()});
        f(node_name) -> down(process, {my_name, node()}, {my_name, node()});
        f(port_name) -> down(port, my_name, {my_name, node()});
        f(port_node_name) -> down(port, {my_name, node()}, {my_name, node()}).
        dead() ->
          Pid = dead_pid(),
          down(process, Pid, Pid).
        down(Type, Item, DownItem) ->
          Ref = monitor(Type, Item),
          receive
            {'DOWN', Ref, Type, I, Reason} -> {I =:= DownItem, Reason}
          after 1000 -> none
          end.
        """)

      calls =
        Enum.map([:remote, :port, :name, :node_name, :port_name, :port_node_name], &{:f, [&1]})

      assert run_beam(compile_erlang(source), calls) == [
               {:ok, {true, :noconnection}} | List.duplicate({:ok, {true, :noproc}}, 5)
             ]

      assert_runs_like_beam(source, calls, tmp_dir)
      assert assert_waits_like_beam(source, [{:dead, []}], tmp_dir) == [{:ok, {true, :noproc}}]
    end

    test "of itself and of the time offset never fires", %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_never_fires, "f/0", """
        f() ->
          Ref1 = monitor(process, self()),
          Ref2 = monitor(time_offset, clock_service),
          {is_reference(Ref1), is_reference(Ref2), Ref1 =/= Ref2,
           receive M -> M after 0 -> none end}.
        """)

      assert run_beam(compile_erlang(source), [{:f, []}]) == [{:ok, {true, true, true, :none}}]
      assert_runs_like_beam(source, [{:f, []}], tmp_dir)
    end

    test "the EXIT of a link comes before the DOWNs, which come oldest first", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:monitors_test_order, "f/0", """
        f() ->
          process_flag(trap_exit, true),
          Pid = waiting(fun() -> exit(boom) end),
          Ref1 = monitor(process, Pid),
          link(Pid),
          Ref2 = monitor(process, Pid),
          Pid ! go,
          Messages = [receive M -> M end || _ <- [1, 2, 3]],
          Messages =:= [{'EXIT', Pid, boom}, {'DOWN', Ref1, process, Pid, boom},
                        {'DOWN', Ref2, process, Pid, boom}].
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) == [{:ok, true}]
    end

    test "made by a process that has ended doesn't fire", %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_owner_ended, "f/0", """
        f() ->
          Self = self(),
          Target = waiting(fun() -> ok end),
          Owner = waiting(fun() ->
            monitor(process, Target),
            Self ! monitored,
            receive M -> Self ! {owner_got, M} end
          end),
          OwnerRef = monitor(process, Owner),
          Owner ! go,
          receive monitored -> ok end,
          exit(Owner, kill),
          receive {'DOWN', OwnerRef, process, Owner, killed} -> ok end,
          TargetRef = monitor(process, Target),
          Target ! go,
          receive {'DOWN', TargetRef, process, Target, normal} -> ok end,
          receive M -> M after 50 -> none end.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) == [{:ok, :none}]
    end

    test "with a bad argument", %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_badarg, "f/1", """
        f(type) -> monitor(nosuch_type, self());
        f(process) -> monitor(process, 1);
        f(remote_name) -> monitor(process, {my_name, 'a@host'});
        f(port) -> monitor(port, self());
        f(remote_port) -> monitor(port, remote_port());
        f(time_offset) -> monitor(time_offset, my_name).
        """)

      calls =
        Enum.map(
          [:type, :process, :remote_name, :port, :remote_port, :time_offset],
          &{:f, [&1]}
        )

      assert run_beam(compile_erlang(source), calls) ==
               List.duplicate({:error, :error, :badarg}, 6)

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "Process.monitor/1", %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_process_monitor, "f/0", """
        f() ->
          Pid = dead_pid(),
          Ref = 'Elixir.Process':monitor(Pid),
          receive {'DOWN', Ref, process, Pid, Reason} -> Reason end.
        """)

      {Process, process_binary, _file} = :code.get_object_code(Process)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir, other_modules: [process_binary]) ==
               [{:ok, :noproc}]
    end
  end

  describe "demonitor/1,2" do
    test "before the DOWN takes the monitor away, so it never fires", %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_demonitor_before, "f/1", """
        f(Opts) ->
          Pid = waiting(fun() -> exit(boom) end),
          Ref = monitor(process, Pid),
          Result = demonitor(Ref, Opts),
          OtherRef = monitor(process, Pid),
          Pid ! go,
          receive {'DOWN', OtherRef, process, Pid, boom} -> ok end,
          {Result, receive M -> M after 0 -> none end}.
        """)

      calls = Enum.map([[], [:info], [:flush], [:flush, :info]], &{:f, [&1]})

      assert assert_waits_like_beam(source, calls, tmp_dir) ==
               List.duplicate({:ok, {true, :none}}, 4)
    end

    test "demonitor/1 before the DOWN", %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_demonitor1, "f/0", """
        f() ->
          Pid = waiting(fun() -> exit(boom) end),
          Ref = monitor(process, Pid),
          Result = demonitor(Ref),
          OtherRef = monitor(process, Pid),
          Pid ! go,
          receive {'DOWN', OtherRef, process, Pid, boom} -> ok end,
          {Result, receive M -> M after 0 -> none end}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) == [{:ok, {true, :none}}]
    end

    test "after the DOWN", %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_demonitor_after, "f/1, one/0", """
        f(Opts) ->
          {Ref, Down} = fired(),
          Result = demonitor(Ref, Opts),
          {Result, receive M -> M =:= Down after 0 -> none end}.
        one() ->
          {Ref, Down} = fired(),
          Result = demonitor(Ref),
          {Result, receive M -> M =:= Down after 0 -> none end}.
        fired() ->
          Pid = waiting(fun() -> exit(boom) end),
          Ref = monitor(process, Pid),
          Pid ! go,
          Down = receive {'DOWN', Ref, _, _, _} = D -> D end,
          self() ! Down,
          {Ref, Down}.
        """)

      calls = [{:one, []} | Enum.map([[], [:info], [:flush], [:flush, :info]], &{:f, [&1]})]

      assert assert_waits_like_beam(source, calls, tmp_dir) == [
               {:ok, {true, true}},
               {:ok, {true, true}},
               {:ok, {false, true}},
               {:ok, {true, :none}},
               {:ok, {false, :none}}
             ]
    end

    test "flush takes out only the first 5-tuple with the reference, and only when the monitor was gone",
         %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_demonitor_flush, "gone/0, active/0", """
        gone() ->
          Ref = make_ref(),
          self() ! {a, Ref},
          self() ! {z, Ref, 1, 2, 3},
          self() ! {y, Ref, 1, 2, 3},
          Result = demonitor(Ref, [flush]),
          {Result, messages()}.
        active() ->
          Pid = waiting(fun() -> ok end),
          Ref = monitor(process, Pid),
          self() ! {z, Ref, 1, 2, 3},
          Result = demonitor(Ref, [flush, info]),
          Left = receive M -> M =:= {z, Ref, 1, 2, 3} after 0 -> none end,
          Pid ! go,
          {Result, Left, messages()}.
        messages() ->
          receive M -> [element(1, M) | messages()] after 0 -> [] end.
        """)

      calls = [{:gone, []}, {:active, []}]

      assert run_beam(compile_erlang(source), calls) ==
               [{:ok, {true, [:a, :y]}}, {:ok, {true, true, []}}]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "flush leaves the messages older than the monitor", %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_demonitor_flush_older, "f/1", """
        f(Opts) ->
          self() ! old1,
          self() ! {old2, make_ref(), 1, 2, 3},
          Pid = waiting(fun() -> exit(boom) end),
          Ref = monitor(process, Pid),
          OtherRef = monitor(process, Pid),
          self() ! new,
          Pid ! go,
          receive {'DOWN', OtherRef, process, Pid, boom} -> ok end,
          Result = flush(Ref, Opts),
          {Result, messages()}.
        flush(Ref, literal) -> demonitor(Ref, [flush]);
        flush(Ref, Opts) -> demonitor(Ref, Opts).
        messages() ->
          receive
            M when is_tuple(M) -> [element(1, M) | messages()];
            M -> [M | messages()]
          after 0 -> []
          end.
        """)

      calls = Enum.map([:literal, [:flush], [:flush, :info]], &{:f, [&1]})

      assert assert_waits_like_beam(source, calls, tmp_dir) == [
               {:ok, {true, [:old1, :old2, :new]}},
               {:ok, {true, [:old1, :old2, :new]}},
               {:ok, {false, [:old1, :old2, :new]}}
             ]
    end

    # On the BEAM the flush is a receive, so it starts where the receive that called the fun has got to,
    # and it ends with that receive back at the first message.
    test "flush in the fun of prim_eval:receive/2", %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_demonitor_flush_in_fun, "taken/0, not_found/0, skipped/0", """
        taken() ->
          Ref = make_ref(),
          self() ! a,
          self() ! down(Ref),
          #{@flush_and_raise},
          {receive M -> M after 0 -> none end, messages()}.
        not_found() ->
          Ref = make_ref(),
          self() ! a,
          self() ! down(make_ref()),
          self() ! b,
          #{@flush_and_raise},
          {receive M -> M after 0 -> none end, length(messages())}.
        skipped() ->
          Ref = make_ref(),
          self() ! down(Ref),
          self() ! a,
          Result = prim_eval:'receive'(fun
            (a) -> demonitor(Ref, [flush]), got_a;
            (_) -> nomatch
          end, 0),
          {Result, messages()}.
        down(Ref) -> {'DOWN', Ref, process, self(), boom}.
        messages() -> receive M -> [M | messages()] after 0 -> [] end.
        """)

      calls = [{:taken, []}, {:not_found, []}, {:skipped, []}]
      opts = [other_modules: [object_code(:prim_eval)]]

      assert run_beam(compile_erlang(source), calls) ==
               [{:ok, {:a, []}}, {:ok, {:a, 2}}, {:ok, {:got_a, [:a]}}]

      assert_runs_like_beam(source, calls, tmp_dir, opts)
    end

    test "a process that hibernates after a flush in the fun of prim_eval:receive/2 wakes at once",
         %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_demonitor_flush_hibernate, "f/1, woken/1", """
        f(Arity) ->
          Parent = self(),
          spawn(fun() ->
            Ref = make_ref(),
            self() ! a,
            self() ! {'DOWN', Ref, process, self(), boom},
            #{@flush_and_raise},
            case Arity of
              0 -> erlang:hibernate(), woken(Parent);
              3 -> erlang:hibernate(monitors_test_demonitor_flush_hibernate, woken, [Parent])
            end
          end),
          receive {woken, M} -> M end.
        woken(Parent) ->
          Parent ! {woken, receive M -> M after 0 -> none end}.
        """)

      ported =
        for {name, arity} <- CompiledErlang.hand_ported_functions(:erlang, @erlang_js_dir) do
          {:erlang, name, arity}
        end

      opts = [other_modules: [object_code(:erlang), object_code(:prim_eval)], ported: ported]

      assert assert_waits_like_beam(source, [{:f, [0]}, {:f, [3]}], tmp_dir, opts) ==
               [{:ok, :a}, {:ok, :a}]
    end

    test "of a reference of another process, of no monitor and of the time offset", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:monitors_test_demonitor_other, "other/0, none/0, time_offset/0", """
        other() ->
          Self = self(),
          Target = waiting(fun() -> ok end),
          Owner = waiting(fun() ->
            Self ! {ref, monitor(process, Target)},
            receive M -> Self ! {owner_got, M} end
          end),
          Owner ! go,
          Ref = receive {ref, R} -> R end,
          Result = demonitor(Ref, [info]),
          Target ! go,
          {Result, receive {owner_got, {'DOWN', Ref, process, Target, normal}} -> fired end}.
        none() ->
          {demonitor(make_ref()), demonitor(make_ref(), [info]), demonitor(make_ref(), [flush]),
           demonitor(monitor(process, self()), [info])}.
        time_offset() ->
          Ref = monitor(time_offset, clock_service),
          {demonitor(Ref, [info]), demonitor(Ref, [info])}.
        """)

      calls = [{:none, []}, {:time_offset, []}]

      assert run_beam(compile_erlang(source), calls) ==
               [{:ok, {true, false, true, false}}, {:ok, {true, false}}]

      assert_runs_like_beam(source, calls, tmp_dir)
      assert assert_waits_like_beam(source, [{:other, []}], tmp_dir) == [{:ok, {false, :fired}}]
    end

    test "with a bad argument", %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_demonitor_badarg, "f/1", """
        f(not_ref) -> demonitor(1);
        f(remote) -> demonitor(remote_ref());
        f(remote_info) -> demonitor(remote_ref(), [info]);
        f(not_ref2) -> demonitor(1, []);
        f(not_list) -> demonitor(make_ref(), info);
        f(improper) -> demonitor(make_ref(), [info | flush]);
        f(bad_option) -> demonitor(make_ref(), [info, {flush, true}]).
        remote_ref() ->
          binary_to_term(<<131, 90, 3:16, 119, 6, "a@host", 1:32, 3:32, 2:32, 1:32>>).
        """)

      calls =
        Enum.map(
          [:not_ref, :remote, :remote_info, :not_ref2, :not_list, :improper, :bad_option],
          &{:f, [&1]}
        )

      assert run_beam(compile_erlang(source), calls) ==
               List.duplicate({:error, :error, :badarg}, 7)

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "GenServer.call/3 with no timeout to a hand-written server that answers with GenServer.reply/2",
         %{tmp_dir: tmp_dir} do
      source =
        source(:monitors_test_gen_server_call, "f/0", """
        f() ->
          Server = spawn(fun() ->
            receive {'$gen_call', From, {double, N}} -> 'Elixir.GenServer':reply(From, 2 * N) end
          end),
          Reply = 'Elixir.GenServer':call(Server, {double, 21}, infinity),
          {Reply, receive M -> M after 0 -> none end}.
        """)

      other_modules =
        Enum.map([GenServer, :gen], fn module ->
          {^module, binary, _file} = :code.get_object_code(module)
          binary
        end)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir, other_modules: other_modules) ==
               [{:ok, {42, :none}}]
    end
  end

  describe "spawn_link/3 and spawn_opt/4" do
    test "spawn_link/3 links the new process", %{tmp_dir: tmp_dir} do
      source =
        source(:spawn_test_spawn_link, "f/0", """
        f() ->
          process_flag(trap_exit, true),
          Pid = spawn_link(erlang, exit, [boom]),
          receive M -> M =:= {'EXIT', Pid, boom} end.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) == [{:ok, true}]
    end

    test "with link and monitor, the EXIT comes before the DOWN", %{tmp_dir: tmp_dir} do
      source =
        source(:spawn_test_spawn_opt_order, "f/1", """
        f(Opts) ->
          process_flag(trap_exit, true),
          {Pid, Ref} = spawn_opt(erlang, exit, [boom], Opts),
          First = receive A -> A end,
          Second = receive B -> B end,
          {First =:= {'EXIT', Pid, boom}, Second =:= {'DOWN', Ref, process, Pid, boom}}.
        """)

      calls =
        Enum.map(
          [[:link, :monitor], [:monitor, :link], [{:monitor, []}, {:link, []}]],
          &{:f, [&1]}
        )

      assert assert_waits_like_beam(source, calls, tmp_dir) ==
               List.duplicate({:ok, {true, true}}, 3)
    end

    test "with each option", %{tmp_dir: tmp_dir} do
      source =
        source(:spawn_test_spawn_opt_options, "f/1", """
        f(Opts) ->
          case spawn_opt(erlang, is_atom, [1], Opts) of
            {Pid, Ref} when is_pid(Pid), is_reference(Ref) -> pid_and_ref;
            Pid when is_pid(Pid) -> pid
          end.
        """)

      max_heap_map = %{size: 233, kill: true, error_logger: false, include_shared_binaries: true}

      monitor_options = [
        [:monitor],
        [{:monitor, []}],
        [{:monitor, [:priority]}],
        [:link, :link, :monitor, :monitor]
      ]

      other_options = [
        [],
        [:link],
        [{:link, []}],
        [{:link, [:priority]}],
        [{:priority, :low}, {:priority, :normal}, {:priority, :high}, {:priority, :max}],
        [{:min_heap_size, 0}, {:min_heap_size, 1000}],
        [{:min_bin_vheap_size, 46_422}],
        [{:max_heap_size, 0}],
        [{:min_heap_size, 1000}, {:max_heap_size, 0}],
        [{:max_heap_size, 2 ** 59 - 1}],
        [{:max_heap_size, max_heap_map}],
        [{:max_heap_size, %{size: 0, other: 1}}],
        [{:fullsweep_after, 0}, {:fullsweep_after, 2 ** 59 - 1}],
        [{:message_queue_data, :off_heap}, {:message_queue_data, :on_heap}],
        [{:async_dist, true}, {:async_dist, false}],
        [{:scheduler, 0}, {:scheduler, 1}]
      ]

      calls = Enum.map(monitor_options ++ other_options, &{:f, [&1]})

      assert run_beam(compile_erlang(source), calls) ==
               List.duplicate({:ok, :pid_and_ref}, length(monitor_options)) ++
                 List.duplicate({:ok, :pid}, length(other_options))

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "the options are the new process's flags, and the parent's flags aren't", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:spawn_test_spawn_opt_flags, "f/1, read/1", """
        flags() ->
          [{async_dist, false}, {fullsweep_after, 1}, {max_heap_size, 0},
           {message_queue_data, on_heap}, {min_bin_vheap_size, 1}, {min_heap_size, 1},
           {priority, normal}, {scheduler, 0}].
        read(Parent) ->
          Parent ! {flags, [{F, process_flag(F, V)} || {F, V} <- flags()]}.
        f(Opts) ->
          process_flag(async_dist, true),
          process_flag(fullsweep_after, 3),
          process_flag(max_heap_size, 9000000),
          process_flag(message_queue_data, off_heap),
          process_flag(min_bin_vheap_size, 100000),
          process_flag(min_heap_size, 5000),
          process_flag(priority, high),
          process_flag(scheduler, 1),
          spawn_opt(spawn_test_spawn_opt_flags, read, [self()], Opts),
          receive {flags, Flags} -> Flags end.
        """)

      all_options = [
        async_dist: true,
        fullsweep_after: 70_000,
        max_heap_size: %{size: 2_586, kill: false},
        message_queue_data: :off_heap,
        min_bin_vheap_size: 46_423,
        min_heap_size: 2_000,
        priority: :max,
        scheduler: 1
      ]

      calls = [{:f, [[]]}, {:f, [all_options]}, {:f, [[min_bin_vheap_size: 46_423]]}]

      assert [{:ok, defaults}, {:ok, flags}, {:ok, defaults}] =
               assert_waits_like_beam(source, calls, tmp_dir)

      assert defaults[:min_heap_size] == 233
      assert flags[:min_heap_size] == 2_586
      assert flags[:scheduler] == 1
    end

    test "the parent's flags aren't the new process's, also the ones that aren't options", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:spawn_test_flag_inheritance, "f/1, read/1", """
        flags() ->
          [{error_handler, my_handler, error_handler}, {monitor_nodes, true, false},
           {{monitor_nodes, \#{node_type => all}}, true, false}, {priority, high, normal},
           {save_calls, 10, 0}, {sensitive, true, false}, {trap_exit, true, false}].
        read(Parent) ->
          Parent ! {flags, [process_flag(F, V) || {F, _, V} <- flags()]}.
        f(Function) ->
          [process_flag(F, V) || {F, V, _} <- flags()],
          Args = [spawn_test_flag_inheritance, read, [self()]],
          apply(erlang, Function, case Function of spawn_opt -> Args ++ [[]]; _ -> Args end),
          receive {flags, Flags} -> Flags end.
        """)

      calls = [{:f, [:spawn_link]}, {:f, [:spawn_opt]}]
      defaults = [:error_handler, 0, 0, :normal, 0, false, false]

      assert assert_waits_like_beam(source, calls, tmp_dir) == [ok: defaults, ok: defaults]
    end

    test "with a bad option or argument", %{tmp_dir: tmp_dir} do
      source =
        source(:spawn_test_spawn_opt_badarg, "f/1, link/3, opt/3", """
        f(Opts) -> spawn_opt(erlang, is_atom, [1], Opts).
        link(M, F, A) -> spawn_link(M, F, A).
        opt(M, F, A) -> spawn_opt(M, F, A, []).
        """)

      options = [
        :link,
        [:link | :monitor],
        [:bad],
        [:reply],
        [{:reply_tag, :t}],
        [{:link, :x}],
        [{:link, [:x]}],
        [{:link, [], 1}],
        [{:monitor, [:x]}],
        [{:monitor, [{:alias, :x}]}],
        [{:monitor, [{:alias, :reply}]}],
        [{:monitor, [:x]}, :monitor],
        [{:monitor, [{:tag, 1} | :x]}],
        [{:priority, :x}],
        [{:min_heap_size, -1}],
        [{:min_heap_size, 2 ** 59}],
        [{:min_bin_vheap_size, -1}],
        [{:max_heap_size, -1}],
        [{:max_heap_size, 232}],
        [{:max_heap_size, 2 ** 59}],
        [{:max_heap_size, 1.0}],
        [{:max_heap_size, %{}}],
        [{:max_heap_size, %{kill: true}}],
        [{:max_heap_size, %{size: 0, kill: 1}}],
        [{:max_heap_size, %{size: 5}}],
        [{:min_heap_size, 1000}, {:max_heap_size, 500}],
        [{:max_heap_size, 500}, {:min_heap_size, 1000}],
        [{:min_heap_size, 2000}, {:max_heap_size, 2000}],
        [{:save_calls, 1}],
        [{:fullsweep_after, -1}],
        [{:message_queue_data, :x}],
        [{:async_dist, 1}],
        [{:scheduler, -1}],
        [{:scheduler, :x}],
        [{:scheduler, 100_000}]
      ]

      calls =
        Enum.map(options, &{:f, [&1]}) ++
          [
            {:link, [1, :f, []]},
            {:link, [:m, 1, []]},
            {:link, [:m, :f, :x]},
            {:link, [:m, :f, [1 | 2]]},
            {:opt, [1, :f, []]},
            {:opt, [:m, :f, [1 | 2]]}
          ]

      assert run_beam(compile_erlang(source), calls) ==
               List.duplicate({:error, :error, :badarg}, length(calls))

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "the spawn functions compiled from OTP", %{tmp_dir: tmp_dir} do
      source =
        source(:spawn_test_compiled, "f/1, bad/1", """
        f(How) ->
          process_flag(trap_exit, true),
          spawned(How).
        spawned(link1) -> exit_of(spawn_link(fun() -> exit(boom) end));
        spawned(monitor1) -> down_of(spawn_monitor(fun() -> exit(boom) end));
        spawned(monitor3) -> down_of(spawn_monitor(erlang, exit, [boom]));
        spawned(opt2) -> down_of(spawn_opt(fun() -> exit(boom) end, [monitor]));
        spawned(opt2_link) -> exit_of(spawn_opt(fun() -> exit(boom) end, [link]));
        spawned(process_spawn2) -> down_of('Elixir.Process':spawn(fun() -> exit(boom) end, [monitor]));
        spawned(process_spawn4) -> exit_of('Elixir.Process':spawn(erlang, exit, [boom], [link])).
        bad(link1) -> spawn_link(1);
        bad(monitor1) -> spawn_monitor(fun(X) -> X end);
        bad(monitor3) -> spawn_monitor(1, f, []);
        bad(opt2) -> spawn_opt(1, []);
        bad(opt2_option) -> spawn_opt(fun() -> ok end, [bad]).
        exit_of(Pid) ->
          receive M -> M =:= {'EXIT', Pid, boom} end.
        down_of({Pid, Ref}) ->
          receive M -> M =:= {'DOWN', Ref, process, Pid, boom} end.
        """)

      other_modules =
        Enum.map([:erlang, Process], fn module ->
          {^module, binary, _file} = :code.get_object_code(module)
          binary
        end)

      calls =
        Enum.map(
          [:link1, :monitor1, :monitor3, :opt2, :opt2_link, :process_spawn2, :process_spawn4],
          &{:f, [&1]}
        )

      assert assert_waits_like_beam(source, calls, tmp_dir, other_modules: other_modules) ==
               List.duplicate({:ok, true}, length(calls))

      bad_calls =
        Enum.map(
          [:link1, :monitor1, :monitor3, :opt2, :opt2_option],
          &{:bad, [&1]}
        )

      assert run_beam(compile_erlang(source), bad_calls) ==
               List.duplicate({:error, :error, :badarg}, length(bad_calls))

      assert_runs_like_beam(source, bad_calls, tmp_dir, other_modules: other_modules)
    end

    @tag :capture_log
    test "spawn_link/1 compiled from OTP, with a fun that takes an argument", %{tmp_dir: tmp_dir} do
      # The fun goes through the process dictionary to hide its arity from the compiler. OTP 28's
      # compiler takes a call with a wrong arity it can see as always raising, and drops the code
      # after it.
      source =
        source(:spawn_test_link_arity, "f/0", """
        f() ->
          process_flag(trap_exit, true),
          put(wrong_arity, fun(X) -> X end),
          try spawn_link(get(wrong_arity)) of
            Pid -> receive {'EXIT', Pid, {{badarity, {_Fun, []}}, _Stack}} -> exited end
          catch
            error:badarg -> badarg
          end.
        """)

      {:erlang, erlang, _file} = :code.get_object_code(:erlang)

      # OTP 28 starts the process, which then fails to call the fun, while OTP 29 refuses the fun.
      expected = if String.to_integer(System.otp_release()) >= 29, do: :badarg, else: :exited

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir, other_modules: [erlang]) ==
               [{:ok, expected}]
    end
  end

  describe "process_flag/2" do
    test "trap_exit gives the old value", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_process_flag, "f/0", """
        f() ->
          {process_flag(trap_exit, true), process_flag(trap_exit, true),
           process_flag(trap_exit, false), process_flag(trap_exit, false)}.
        """)

      assert run_beam(compile_erlang(source), [{:f, []}]) ==
               [{:ok, {false, true, true, false}}]

      assert_runs_like_beam(source, [{:f, []}], tmp_dir)
    end

    test "the other flags give the old value", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_process_flag_values, "f/2", """
        f(F, V) ->
          Old = process_flag(F, V),
          {Old, process_flag(F, V)}.
        """)

      calls =
        for {flag, value} <- [
              {:async_dist, true},
              {:error_handler, :my_handler},
              {:fullsweep_after, 70_000},
              {:max_heap_size, 5_000_000},
              {:max_heap_size, %{size: 5_000_000, kill: false, other: 1}},
              {:message_queue_data, :off_heap},
              {:min_bin_vheap_size, 46_423},
              {:min_heap_size, 1_000},
              {:priority, :high},
              {:save_calls, 10},
              {:scheduler, 1},
              {:sensitive, true}
            ],
            do: {:f, [flag, value]}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "monitor_nodes gives the old count for its options", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_process_flag_monitor_nodes, "f/1", """
        f(Opts) ->
          F = {monitor_nodes, Opts},
          [process_flag(monitor_nodes, true), process_flag(F, true), process_flag(F, true),
           process_flag(monitor_nodes, false), process_flag(F, false), process_flag(F, false)].
        """)

      calls =
        for options <- [[], %{}, %{node_type: :all, connection_id: true, nodedown_reason: false}],
            do: {:f, [options]}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "with a bad flag or value", %{tmp_dir: tmp_dir} do
      source = source(:links_test_process_flag_badarg, "f/2", "f(F, V) -> process_flag(F, V).")

      calls = [
        {:f, [:trap_exit, 1]},
        {:f, [:nosuch_flag, true]},
        {:f, [1, true]},
        {:f, [{:foo, 1}, true]},
        {:f, [:priority, :foo]},
        {:f, [:min_heap_size, -1]},
        {:f, [:max_heap_size, 232]},
        {:f, [:save_calls, 10_001]},
        {:f, [:monitor_nodes, 1]},
        {:f, [{:monitor_nodes, %{node_type: :foo}}, true]}
      ]

      assert run_beam(compile_erlang(source), calls) ==
               List.duplicate({:error, :error, :badarg}, 10)

      assert_runs_like_beam(source, calls, tmp_dir)
    end
  end

  # process_flag/3 is compiled from OTP. It calls the port of erts_internal:process_flag/3.
  describe "process_flag/3" do
    test "of the caller and of another process gives the old value", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_process_flag3, "itself/0, other/0", """
        itself() ->
          {process_flag(self(), save_calls, 5), process_flag(save_calls, 6),
           process_flag(self(), save_calls, 0)}.
        other() ->
          Parent = self(),
          Pid = waiting(fun() -> Parent ! {old, process_flag(save_calls, 0)} end),
          Olds = {process_flag(Pid, save_calls, 5), process_flag(Pid, save_calls, 6)},
          Pid ! go,
          {Olds, receive {old, Old} -> Old end, process_flag(save_calls, 0)}.
        """)

      {:erlang, erlang, _file} = :code.get_object_code(:erlang)

      assert assert_waits_like_beam(source, [{:itself, []}, {:other, []}], tmp_dir,
               other_modules: [erlang]
             ) == [{:ok, {0, 5, 6}}, {:ok, {{0, 5}, 6, 0}}]
    end

    test "with a bad process, flag or value", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_process_flag3_badarg, "f/3", """
        f(Who, Flag, Value) -> process_flag(pid(Who), Flag, Value).
        pid(self) -> self();
        pid(live) -> waiting(fun() -> ok end);
        pid(dead) -> dead_pid();
        pid(remote) -> remote_pid();
        pid(Term) -> Term.
        """)

      {:erlang, erlang, _file} = :code.get_object_code(:erlang)

      calls = [
        {:f, [:self, :priority, :high]},
        {:f, [:self, :save_calls, 10_001]},
        {:f, [:live, :nosuch_flag, 1]},
        {:f, [:live, :save_calls, -1]},
        {:f, [:dead, :save_calls, 1]},
        {:f, [:remote, :save_calls, 1]},
        {:f, [1, :save_calls, 1]}
      ]

      assert assert_waits_like_beam(source, calls, tmp_dir, other_modules: [erlang]) ==
               List.duplicate({:error, :error, :badarg}, length(calls))
    end

    # The BEAM runs the same calls with all processes on its one node.
    test "of a process of another thread", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_process_flag3_other_thread, "bad/3, close/0, dead/1, live/1", """
        bad(Runtime, Flag, Value) ->
          Pid = spawn_waiting(Runtime, fun() -> ok end),
          Result = failure(Pid, Flag, Value),
          Pid ! go,
          {Result, no_messages()}.
        close() -> bytecode_runner_js:close_other_thread().
        dead(Runtime) ->
          Pid = spawn_waiting(Runtime, fun() -> ok end),
          Ref = monitor(process, Pid),
          Pid ! go,
          receive {'DOWN', Ref, process, Pid, normal} -> ok end,
          {failure(Pid, save_calls, 1), no_messages()}.
        live(Runtime) ->
          Parent = self(),
          Pid = spawn_waiting(Runtime, fun() -> Parent ! {old, process_flag(save_calls, 0)} end),
          Olds = {process_flag(Pid, save_calls, 5), process_flag(Pid, save_calls, 6)},
          Pid ! go,
          {Olds, receive {old, Old} -> Old end, process_flag(save_calls, 0), no_messages()}.
        failure(Pid, Flag, Value) ->
          try process_flag(Pid, Flag, Value)
          catch error:Reason:Stacktrace ->
            [{_, _, _, Info} | _] = Stacktrace,
            {Reason, proplists:get_value(error_info, Info)}
          end.
        no_messages() -> receive Message -> Message after 0 -> none end.
        spawn_waiting(Runtime, Fun) ->
          case Runtime of
            beam -> ok;
            js -> bytecode_runner_js:pick_other_thread()
          end,
          waiting(Fun).
        """)

      binary = compile_erlang(source)

      calls_for = fn runtime ->
        [
          {:live, [runtime]},
          {:dead, [runtime]},
          {:bad, [runtime, :priority, :high]},
          {:bad, [runtime, :save_calls, -1]}
        ]
      end

      beam_results = run_beam(binary, calls_for.(:beam))

      assert [
               {:ok, {{0, 5}, 6, 0, :none}},
               {:ok, {{:badarg, %{cause: :badtype}}, :none}},
               {:ok, {{:badarg, _flag_info}, :none}},
               {:ok, {{:badarg, _value_info}, :none}}
             ] = beam_results

      opts = [
        pausable: :all,
        other_modules: [object_code(:erlang), object_code(:proplists)],
        setup_js: other_thread_js()
      ]

      thread_calls = calls_for.(:js)
      js_calls = Enum.concat(thread_calls, close: [])
      js_results = run_js(binary, js_calls, tmp_dir, opts)

      assert js_results == Enum.concat(beam_results, ok: :ok)
    end
  end

  describe "is_process_alive/1" do
    test "of a process of the client's node", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_alive, "itself/0, waits/0, dead/0", """
        itself() -> is_process_alive(self()).
        waits() ->
          Parent = self(),
          Pid = spawn(fun() -> Parent ! ready, receive go -> ok end end),
          NotRun = is_process_alive(Pid),
          receive ready -> ok end,
          {NotRun, is_process_alive(Pid)}.
        dead() -> is_process_alive(dead_pid()).
        """)

      assert assert_waits_like_beam(source, [{:itself, []}, {:waits, []}, {:dead, []}], tmp_dir) ==
               [{:ok, true}, {:ok, {true, true}}, {:ok, false}]
    end

    test "with a bad argument", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_alive_badarg, "f/1", """
        f(remote) -> is_process_alive(remote_pid());
        f(Term) -> is_process_alive(Term).
        """)

      calls = [{:f, [:remote]}, {:f, [:a]}]

      assert run_beam(compile_erlang(source), calls) ==
               List.duplicate({:error, :error, :badarg}, 2)

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "Process.alive?/1", %{tmp_dir: tmp_dir} do
      source =
        source(:links_test_process_alive, "f/0", """
        f() ->
          Pid = waiting(fun() -> ok end),
          {'Elixir.Process':'alive?'(Pid), 'Elixir.Process':'alive?'(dead_pid())}.
        """)

      {Process, process_binary, _file} = :code.get_object_code(Process)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir, other_modules: [process_binary]) ==
               [{:ok, {true, false}}]
    end
  end
end
