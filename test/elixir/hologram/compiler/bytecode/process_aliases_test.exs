defmodule Hologram.Compiler.Bytecode.ProcessAliasesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # Erlang functions the sources below share. next() gives the next message, or none when no message
  # comes. The BEAM checks an alias when it handles the signal, not when the message is sent, so the
  # sources receive the messages sent to an alias before they take the alias away.
  @helpers """
  next() ->
    receive M -> M after 50 -> none end.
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
          {next(), next(), next()}.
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
            exit({lived, Result, sender(next(), Parent)})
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
end
