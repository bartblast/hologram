defmodule Hologram.Compiler.Bytecode.SpawnRequestsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # Erlang functions the sources below share. message() gives the next message, and waits long enough
  # for one that another process sends on a stalled machine. next() waits only shortly, so it's for
  # when no message should come, or only one that is there already. Both give none when no message
  # comes.
  @helpers """
  message() ->
    receive M -> M after 5000 -> none end.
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

  # Runs the calls with the real :erlang module, which has spawn_request/1..5, as pausable code, since
  # only that can wait.
  defp assert_waits_like_beam(source, calls, tmp_dir, other_modules \\ []) do
    binary = compile_erlang(source)
    {:erlang, erlang, _file} = :code.get_object_code(:erlang)

    js_results =
      run_js(binary, calls, tmp_dir, pausable: :all, other_modules: [erlang | other_modules])

    assert js_results == run_beam(binary, calls)

    js_results
  end

  describe "spawn_request/1,2,3,4,5" do
    test "each form starts the process and sends the reply", %{tmp_dir: tmp_dir} do
      source =
        source(:requests_test_forms, "f/1, run/1", """
        f(Form) ->
          Parent = self(),
          Ref = request(Form, fun() -> run(Parent) end, [Parent], [{reply_tag, my_tag}]),
          {Tag, Ref, ok, Pid} = message(),
          {Tag, message() =:= {ran, Pid}, next()}.
        run(Parent) -> Parent ! {ran, self()}.
        request(fun1, Fun, _, _) -> spawn_request(Fun);
        request(fun2, Fun, _, Opts) -> spawn_request(Fun, Opts);
        request(node_fun2, Fun, _, _) -> spawn_request(node(), Fun);
        request(node_fun3, Fun, _, Opts) -> spawn_request(node(), Fun, Opts);
        request(mfa3, _, Args, _) -> spawn_request(requests_test_forms, run, Args);
        request(mfa4, _, Args, Opts) -> spawn_request(requests_test_forms, run, Args, Opts);
        request(node_mfa4, _, Args, _) -> spawn_request(node(), requests_test_forms, run, Args);
        request(node_mfa5, _, Args, Opts) ->
          spawn_request(node(), requests_test_forms, run, Args, Opts).
        """)

      forms_with_tags = [
        fun1: :spawn_reply,
        fun2: :my_tag,
        node_fun2: :spawn_reply,
        node_fun3: :my_tag,
        mfa3: :spawn_reply,
        mfa4: :my_tag,
        node_mfa4: :spawn_reply,
        node_mfa5: :my_tag
      ]

      calls = Enum.map(forms_with_tags, fn {form, _tag} -> {:f, [form]} end)
      results = Enum.map(forms_with_tags, fn {_form, tag} -> {:ok, {tag, true, :none}} end)

      assert assert_waits_like_beam(source, calls, tmp_dir) == results
    end

    test "the reply comes first, then the EXIT and the DOWN", %{tmp_dir: tmp_dir} do
      source =
        source(:requests_test_order, "f/2", """
        f(Form, Opts) ->
          process_flag(trap_exit, true),
          Ref = request(Form, Opts),
          {spawn_reply, Ref, ok, Pid} = message(),
          Names = [name(message(), Ref, Pid) || _ <- Opts],
          {Names, next()}.
        request(local, Opts) -> spawn_request(erlang, exit, [boom], Opts);
        request(own_node, Opts) -> spawn_request(node(), fun() -> exit(boom) end, Opts).
        name({'EXIT', Pid, boom}, _, Pid) -> exit;
        name({'DOWN', Ref, process, Pid, boom}, Ref, Pid) -> down;
        name(Other, _, _) -> Other.
        """)

      options_with_results = [
        {[:link], {[:exit], :none}},
        {[:monitor], {[:down], :none}},
        {[:link, :monitor], {[:exit, :down], :none}},
        {[:monitor, :link], {[:exit, :down], :none}}
      ]

      {calls, results} =
        Enum.unzip(
          for form <- [:local, :own_node], {opts, result} <- options_with_results do
            {{:f, [form, opts]}, {:ok, result}}
          end
        )

      assert assert_waits_like_beam(source, calls, tmp_dir) == results
    end

    test "the reply comes before the EXIT that ends a caller that doesn't trap exits", %{
      tmp_dir: tmp_dir
    } do
      source =
        source(:requests_test_link_ends, "f/0", """
        f() ->
          Parent = self(),
          {Pid, MonitorRef} = spawn_monitor(fun() ->
            Ref = spawn_request(fun() -> receive go -> exit(boom) end end, [link]),
            receive {spawn_reply, Ref, ok, Linked} -> Parent ! replied, Linked ! go end,
            receive after 5000 -> alive end
          end),
          {message(), message() =:= {'DOWN', MonitorRef, process, Pid, boom}}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) == [{:ok, {:replied, true}}]
    end

    test "the reference is the alias of the monitor", %{tmp_dir: tmp_dir} do
      source =
        source(:requests_test_alias, "f/0", """
        f() ->
          Opts = [{monitor, [{alias, reply_demonitor}, {tag, my_down}]}],
          Ref = spawn_request(fun() -> receive {go, Alias} -> Alias ! one, Alias ! two end end, Opts),
          {spawn_reply, Ref, ok, Pid} = message(),
          Pid ! {go, Ref},
          {message(), next()}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) == [{:ok, {:one, :none}}]
    end

    test "each reply setting, with good and bad options", %{tmp_dir: tmp_dir} do
      # With good options, the DOWN shows that the process has ended without a reply coming first.
      source =
        source(:requests_test_reply, "good/1, bad/1", """
        good(Reply) ->
          Ref = spawn_request(erlang, node, [], [monitor, {reply, Reply}]),
          case message() of
            {spawn_reply, Ref, ok, Pid} ->
              {'DOWN', Ref, process, Pid, normal} = message(),
              {ok, next()};
            {'DOWN', Ref, process, _, normal} ->
              {no_reply, next()}
          end.
        bad(Opts) ->
          Parent = self(),
          Ref = spawn_request(fun() -> Parent ! ran end, Opts),
          case next() of
            {spawn_reply, Ref, error, Reason} -> {Reason, next()};
            Other -> Other
          end.
        """)

      calls_with_results = [
        {{:good, [:yes]}, {:ok, :none}},
        {{:good, [:no]}, {:no_reply, :none}},
        {{:good, [:error_only]}, {:no_reply, :none}},
        {{:good, [:success_only]}, {:ok, :none}},
        {{:bad, [[:bad]]}, {:badopt, :none}},
        {{:bad, [[:bad, reply: :yes]]}, {:badopt, :none}},
        {{:bad, [[:bad, reply: :no]]}, :none},
        {{:bad, [[:bad, reply: :error_only]]}, {:badopt, :none}},
        {{:bad, [[:bad, reply: :success_only]]}, :none},
        {{:bad, [[reply: :bad]]}, {:badopt, :none}}
      ]

      {calls, results} = Enum.unzip(calls_with_results)

      assert assert_waits_like_beam(source, calls, tmp_dir) == Enum.map(results, &{:ok, &1})
    end

    test "with bad arguments", %{tmp_dir: tmp_dir} do
      # Gives the error's reason, whether its frame holds the arguments of the call, the frame's
      # error_info, and the next message, since a request that raises sends no reply.
      source =
        source(:requests_test_badarg, "f/1, own_node/1", """
        own_node(Args) -> f([node() | Args]).
        f(Args) ->
          RequestArgs = [arg(Arg) || Arg <- Args],
          try apply(erlang, spawn_request, RequestArgs)
          catch error:Reason:Stacktrace ->
            {erlang, spawn_request, FrameArgs, Info} = hd(Stacktrace),
            {Reason, FrameArgs =:= RequestArgs, Info, next()}
          end.
        arg(good_fun) -> fun erlang:node/0;
        arg(bad_fun) -> fun erlang:is_atom/1;
        arg(Arg) -> Arg.
        """)

      calls_with_causes = [
        {{:f, [[:bad_fun]]}, %{}},
        {{:f, [[1]]}, %{}},
        {{:f, [[:bad_fun, []]]}, %{}},
        {{:f, [[:good_fun, :a]]}, %{cause: :badopt}},
        {{:f, [[:good_fun, [:link | :a]]]}, %{cause: :badopt}},
        {{:own_node, [[:bad_fun]]}, %{}},
        {{:own_node, [[:good_fun, :a]]}, %{}},
        {{:own_node, [[:bad_fun, []]]}, %{}},
        {{:f, [[1, :f, []]]}, %{}},
        {{:f, [[:m, 1, []]]}, %{}},
        {{:f, [[:m, :f, 2]]}, %{}},
        {{:f, [[:m, :f, [1 | 2]]]}, %{}},
        {{:f, [[1, :f, [], []]]}, %{}},
        {{:f, [[:m, 1, [], []]]}, %{}},
        {{:f, [[:m, :f, 2, []]]}, %{}},
        {{:f, [[:m, :f, [], :a]]}, %{cause: :badopt}},
        {{:f, [[1, :f, [], :a]]}, %{}},
        {{:own_node, [[1, :f, []]]}, %{}},
        {{:own_node, [[:m, :f, 2]]}, %{}},
        {{:own_node, [[1, :f, [], []]]}, %{}},
        {{:own_node, [[:m, 1, [], []]]}, %{}},
        {{:own_node, [[:m, :f, 2, []]]}, %{}},
        {{:own_node, [[:m, :f, [], :a]]}, %{cause: :badopt}}
      ]

      {calls, results} =
        calls_with_causes
        |> Enum.map(fn {call, cause} ->
          info = [error_info: Map.put(cause, :module, :erl_erts_errors)]
          {call, {:ok, {:badarg, true, info, :none}}}
        end)
        |> Enum.unzip()

      assert assert_waits_like_beam(source, calls, tmp_dir) == results
    end
  end

  describe "spawn_request_abandon/1" do
    test "gives false for an answered request and for another reference", %{tmp_dir: tmp_dir} do
      source =
        source(:requests_test_abandon, "f/1", """
        f(request) ->
          Ref = spawn_request(erlang, node, [], []),
          Result = spawn_request_abandon(Ref),
          {spawn_reply, Ref, ok, _} = message(),
          {Result, spawn_request_abandon(Ref), next()};
        f(other) -> spawn_request_abandon(make_ref()).
        """)

      assert assert_waits_like_beam(source, [{:f, [:request]}, {:f, [:other]}], tmp_dir) ==
               [{:ok, {false, false, :none}}, {:ok, false}]
    end
  end

  describe ":erpc.call/3" do
    test "with a timeout, to the own node", %{tmp_dir: tmp_dir} do
      # The call that runs out of time abandons its request, so nothing may come from it later.
      source =
        source(:requests_test_erpc, "returns/0, times_out/0", """
        returns() -> {erpc:call(node(), fun() -> done end, 5000), next()}.
        times_out() ->
          Parent = self(),
          Fun = fun() -> Parent ! {started, self()}, receive go -> done end end,
          Error = try erpc:call(node(), Fun, 100) catch Class:Reason -> {Class, Reason} end,
          {started, Pid} = message(),
          Pid ! go,
          {Error, next()}.
        """)

      {:erpc, erpc, _file} = :code.get_object_code(:erpc)

      assert assert_waits_like_beam(source, [{:returns, []}, {:times_out, []}], tmp_dir, [erpc]) ==
               [{:ok, {:done, :none}}, {:ok, {{:error, {:erpc, :timeout}}, :none}}]
    end
  end
end
