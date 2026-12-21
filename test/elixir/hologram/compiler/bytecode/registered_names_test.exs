defmodule Hologram.Compiler.Bytecode.RegisteredNamesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.IR
  alias Hologram.Reflection

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  @moduletag :tmp_dir

  # All calls of a test run in one VM, and names are global in it, so each call takes a name of its
  # own and leaves nobody registered.

  describe "sending to a name in pausable mode" do
    # Only in pausable mode, since a spawned process doesn't run during a plain call.
    defp assert_waits_like_beam(source, calls, tmp_dir) do
      binary = compile_erlang(source)
      js_results = run_js(binary, calls, tmp_dir, pausable: :all)

      assert js_results == run_beam(binary, calls)

      js_results
    end

    test "a process that registered itself gets the messages", %{tmp_dir: tmp_dir} do
      source = """
      -module(registered_names_test_send).
      -export([by_name/1, by_name_and_node/1]).
      by_name(Name) -> send_to_child(Name, Name).
      by_name_and_node(Name) -> send_to_child(Name, {Name, node()}).
      send_to_child(Name, Dest) ->
        Parent = self(),
        Child = spawn(fun() ->
          true = register(Name, self()),
          Parent ! registered,
          receive M -> Parent ! {got, M} after 20000 -> none end
        end),
        receive registered -> ok end,
        Found = whereis(Name) =:= Child,
        Sent = (Dest ! msg),
        {Found, Sent, receive Reply -> Reply after 20000 -> none end}.
      """

      calls = [
        {:by_name, [:registered_names_test_send_1]},
        {:by_name_and_node, [:registered_names_test_send_2]}
      ]

      expected = {:ok, {true, :msg, {:got, :msg}}}

      assert assert_waits_like_beam(source, calls, tmp_dir) == [expected, expected]
    end

    test "a name is free after its process ended", %{tmp_dir: tmp_dir} do
      source = """
      -module(registered_names_test_ended).
      -export([f/2]).
      f(Name, Reason) ->
        Parent = self(),
        spawn(fun() ->
          true = register(Name, self()),
          Parent ! registered,
          receive stop -> exit(Reason) after 20000 -> none end
        end),
        receive registered -> ok end,
        Name ! stop,
        Freed = wait_until_free(Name, 5000),
        Sent = try Name ! msg catch error:badarg -> badarg end,
        Registered = register(Name, self()),
        {Freed, Sent, Registered, unregister(Name)}.
      wait_until_free(_Name, 0) -> taken;
      wait_until_free(Name, N) ->
        case whereis(Name) of
          undefined -> free;
          _Pid ->
            receive after 1 -> ok end,
            wait_until_free(Name, N - 1)
        end.
      """

      calls = [
        {:f, [:registered_names_test_ended_1, :normal]},
        {:f, [:registered_names_test_ended_2, :my_reason]}
      ]

      expected = {:ok, {:free, :badarg, true, true}}

      assert assert_waits_like_beam(source, calls, tmp_dir) == [expected, expected]
    end
  end

  describe "Process" do
    # The hand port of Kernel.inspect/1,2 runs, as in a build.
    defp without_inspect(module_def) do
      expressions =
        Enum.reject(
          module_def.body.expressions,
          &match?(%IR.FunctionDefinition{name: :inspect}, &1)
        )

      %{module_def | body: %{module_def.body | expressions: expressions}}
    end

    test "register/2, whereis/1, registered/0 and unregister/1", %{tmp_dir: tmp_dir} do
      source = """
      -module(registered_names_test_process).
      -export([f/1]).
      f(Name) ->
        Registered = 'Elixir.Process':register(self(), Name),
        Found = 'Elixir.Process':whereis(Name) =:= self(),
        Listed = lists:member(Name, 'Elixir.Process':registered()),
        Name ! msg,
        Received = receive M -> M after 0 -> none end,
        Unregistered = 'Elixir.Process':unregister(Name),
        {
          {Registered, Found, Listed, Received, Unregistered},
          'Elixir.Process':whereis(Name),
          lists:member(Name, 'Elixir.Process':registered())
        }.
      """

      calls = [{:f, [:registered_names_test_process]}]

      assert run_beam(compile_erlang(source), calls) ==
               [{:ok, {{true, true, true, :msg, true}, nil, false}}]

      assert_runs_like_beam(source, calls, tmp_dir, setup_js: ir_js([Process]))
    end

    # The child gets its message before it runs in plain mode, where it couldn't wait for one.
    test "register/2 with a taken name", %{tmp_dir: tmp_dir} do
      source = """
      -module(registered_names_test_taken).
      -export([f/1]).
      f(Name) ->
        Child = spawn(fun() -> receive stop -> ok after 20000 -> ok end end),
        true = 'Elixir.Process':register(Child, Name),
        Result =
          try 'Elixir.Process':register(self(), Name)
          catch error:\#{'__struct__' := Struct, message := Message} ->
            [Before, _Pid, After] = binary:split(Message, [<<"#PID<">>, <<">">>], [global]),
            {Struct, Before, After}
          end,
        unregister(Name),
        Child ! stop,
        Result.
      """

      calls = [{:f, [:registered_names_test_taken]}]

      assert [{:ok, {ArgumentError, "could not register ", message}}] =
               run_beam(compile_erlang(source), calls)

      assert message =~ "with name :registered_names_test_taken because"

      setup_js = ir_js([ArgumentError, Enum, Kernel, Process], transform: &without_inspect/1)

      {:lists, lists_binary, _file} = :code.get_object_code(:lists)

      assert_runs_like_beam(source, calls, tmp_dir,
        setup_js: setup_js,
        other_modules: [lists_binary]
      )
    end
  end

  # These look up auth or net_kernel, which don't run on the client, as on a BEAM node without
  # distribution.
  describe "OTP functions that look a name up" do
    # The hand ports of the OTP modules run, as in a build.
    defp assert_runs_with_otp_like_beam(source, calls, tmp_dir, opts \\ []) do
      other_modules =
        for module <- [:auth, :erlang, :erts_internal, :net_kernel] do
          {^module, binary, _file} = :code.get_object_code(module)
          binary
        end

      ported =
        for module <- [:erlang, :erts_internal],
            {name, arity} <- CompiledErlang.hand_ported_functions(module, @erlang_js_dir) do
          {module, name, arity}
        end

      assert_runs_like_beam(
        source,
        calls,
        tmp_dir,
        [other_modules: other_modules, ported: ported] ++ opts
      )
    end

    test "erlang:get_cookie/0 and erlang:get_cookie/1", %{tmp_dir: tmp_dir} do
      source = """
      -module(registered_names_test_get_cookie).
      -export([get/0, get/1, get_own/0]).
      get() -> erlang:get_cookie().
      get(Node) -> erlang:get_cookie(Node).
      get_own() -> erlang:get_cookie(node()).
      """

      calls = [{:get, []}, {:get_own, []}, {:get, [:other@host]}, {:get, [1]}]

      assert run_beam(compile_erlang(source), calls) == [
               {:ok, :nocookie},
               {:ok, :nocookie},
               {:ok, :nocookie},
               {:error, :error, :badarg}
             ]

      assert_runs_with_otp_like_beam(source, calls, tmp_dir)
    end

    test "erlang:set_cookie/1", %{tmp_dir: tmp_dir} do
      source = """
      -module(registered_names_test_set_cookie).
      -export([set/1]).
      set(Cookie) -> erlang:set_cookie(Cookie).
      """

      calls = [{:set, [:my_cookie]}, {:set, [1]}]

      assert run_beam(compile_erlang(source), calls) == [
               {:error, :error, :distribution_not_started},
               {:error, :error, :badarg}
             ]

      assert_runs_with_otp_like_beam(source, calls, tmp_dir)
    end

    test "erlang:disconnect_node/1", %{tmp_dir: tmp_dir} do
      source = """
      -module(registered_names_test_disconnect_node).
      -export([disconnect/1, disconnect_own/0]).
      disconnect(Node) -> erlang:disconnect_node(Node).
      disconnect_own() -> erlang:disconnect_node(node()).
      """

      calls = [{:disconnect, [:other@host]}, {:disconnect_own, []}, {:disconnect, [1]}]

      assert run_beam(compile_erlang(source), calls) ==
               [{:ok, :ignored}, {:ok, :ignored}, {:ok, :ignored}]

      assert_runs_with_otp_like_beam(source, calls, tmp_dir)
    end

    test "Node.connect/1, Node.disconnect/1 and Node.get_cookie/0", %{tmp_dir: tmp_dir} do
      source = """
      -module(registered_names_test_node).
      -export([connect/1, disconnect/1, get_cookie/0]).
      connect(Node) -> 'Elixir.Node':connect(Node).
      disconnect(Node) -> 'Elixir.Node':disconnect(Node).
      get_cookie() -> 'Elixir.Node':get_cookie().
      """

      calls = [{:connect, [:other@host]}, {:disconnect, [:other@host]}, {:get_cookie, []}]

      assert run_beam(compile_erlang(source), calls) ==
               [{:ok, :ignored}, {:ok, :ignored}, {:ok, :nocookie}]

      assert_runs_with_otp_like_beam(source, calls, tmp_dir, setup_js: ir_js([Node]))
    end
  end
end
