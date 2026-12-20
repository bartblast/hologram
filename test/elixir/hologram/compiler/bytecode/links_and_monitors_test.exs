defmodule Hologram.Compiler.Bytecode.LinksAndMonitorsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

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

  # For calls that wait, which only pausable code can do.
  defp assert_waits_like_beam(source, calls, tmp_dir) do
    binary = compile_erlang(source)
    js_results = run_js(binary, calls, tmp_dir, pausable: :all)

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
            Linked ! go,
            receive after 50 -> alive end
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

  describe "unlink/1" do
    test "of a process it isn't linked to, one that has ended, a port and one of another node", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:links_test_unlink_not_linked, "f/0, dead/0", """
        f() ->
          Pid = waiting(fun() -> ok end),
          {unlink(Pid), unlink(closed_port()), unlink(remote_pid())}.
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
          Pid ! go,
          receive after 50 -> ok end,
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

    test "with a bad flag or value", %{tmp_dir: tmp_dir} do
      source = source(:links_test_process_flag_badarg, "f/2", "f(F, V) -> process_flag(F, V).")
      calls = [{:f, [:trap_exit, 1]}, {:f, [:nosuch_flag, true]}, {:f, [1, true]}]

      assert run_beam(compile_erlang(source), calls) ==
               List.duplicate({:error, :error, :badarg}, 3)

      assert_runs_like_beam(source, calls, tmp_dir)
    end
  end
end
