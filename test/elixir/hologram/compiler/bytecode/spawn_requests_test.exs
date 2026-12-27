defmodule Hologram.Compiler.Bytecode.SpawnRequestsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # Erlang functions the sources below share. message() gives the next message, and waits long enough
  # for one that another process sends on a stalled machine. next() waits only shortly, so it's for
  # when no message should come, or only one that is there already. Both give none when no message
  # comes. without_position() takes the file and line out of a frame's info, since the :erlang module
  # of the BEAM has them only on Windows.
  @helpers """
  message() ->
    receive M -> M after 5000 -> none end.
  next() ->
    receive M -> M after 50 -> none end.
  without_position(Info) ->
    [Item || {Key, _} = Item <- Info, Key =/= file, Key =/= line].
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

    test "to another node, each reply setting, with good and bad options", %{tmp_dir: tmp_dir} do
      # A process on another node must not run anything, so ran would come as one more message.
      source =
        source(:requests_test_other_node, "f/1, run/1", """
        f(Opts) ->
          Ref = spawn_request(a@b, requests_test_other_node, run, [self()], Opts),
          case next() of
            {Tag, Ref, error, Reason} -> {Tag, Reason, next()};
            Other -> Other
          end.
        run(Parent) -> Parent ! ran.
        """)

      options_with_results = [
        {[], {:spawn_reply, :noconnection, :none}},
        {[reply: :yes], {:spawn_reply, :noconnection, :none}},
        {[reply: :no], :none},
        {[reply: :error_only], {:spawn_reply, :noconnection, :none}},
        {[reply: :success_only], :none},
        {[:link, :monitor, reply_tag: :my_tag], {:my_tag, :noconnection, :none}},
        {[link: [:bad]], {:spawn_reply, :badopt, :none}},
        {[reply: :yes, link: [:bad]], {:spawn_reply, :badopt, :none}},
        {[reply: :no, link: [:bad]], :none},
        {[reply: :error_only, link: [:bad]], {:spawn_reply, :badopt, :none}},
        {[reply: :success_only, link: [:bad]], :none},
        {[reply: :bad], {:spawn_reply, :badopt, :none}}
      ]

      calls = Enum.map(options_with_results, fn {opts, _result} -> {:f, [opts]} end)
      results = Enum.map(options_with_results, fn {_opts, result} -> {:ok, result} end)

      assert assert_waits_like_beam(source, calls, tmp_dir) == results
    end

    test "with three atoms, takes the first one as the node", %{tmp_dir: tmp_dir} do
      source =
        source(:requests_test_three_atoms, "f/0", """
        f() ->
          Ref = spawn_request(m, f, a),
          {spawn_reply, Ref, error, Reason} = message(),
          {Reason, next()}.
        """)

      assert assert_waits_like_beam(source, [{:f, []}], tmp_dir) ==
               [{:ok, {:noconnection, :none}}]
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
            {Reason, FrameArgs =:= RequestArgs, without_position(Info), next()}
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
        {{:f, [[1, :good_fun]]}, %{}},
        {{:f, [[1, :good_fun, []]]}, %{}},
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

  describe ":erpc functions, to another node" do
    test "call/4, cast/4, multicall/4 and send_request/4", %{tmp_dir: tmp_dir} do
      # Gives the result or what was raised, and the next message, since nothing may be left behind.
      source =
        source(:requests_test_erpc_other_node, "f/1, run/1", """
        f(Name) ->
          Result = try request(Name, [self()]) catch Class:Reason -> {Class, Reason} end,
          {Result, next()}.
        request(call, Args) -> erpc:call(a@b, requests_test_erpc_other_node, run, Args);
        request(cast, Args) -> erpc:cast(a@b, requests_test_erpc_other_node, run, Args);
        request(multicall, Args) ->
          erpc:multicall([a@b, node(), c@d], requests_test_erpc_other_node, run, Args);
        request(send_request, Args) ->
          Id = erpc:send_request(a@b, requests_test_erpc_other_node, run, Args),
          erpc:receive_response(Id).
        run(Parent) -> {done, is_pid(Parent)}.
        """)

      noconnection = {:error, {:erpc, :noconnection}}

      names_with_results = [
        call: noconnection,
        cast: :ok,
        multicall: [noconnection, {:ok, {:done, true}}, noconnection],
        send_request: noconnection
      ]

      calls = Enum.map(names_with_results, fn {name, _result} -> {:f, [name]} end)
      results = Enum.map(names_with_results, fn {_name, result} -> {:ok, {result, :none}} end)

      {:erpc, erpc, _file} = :code.get_object_code(:erpc)

      assert assert_waits_like_beam(source, calls, tmp_dir, [erpc]) == results
    end
  end

  describe ":rpc functions" do
    defp assert_rpc_like_beam(source, calls, tmp_dir) do
      {:erpc, erpc, _erpc_file} = :code.get_object_code(:erpc)
      {:lists, lists, _lists_file} = :code.get_object_code(:lists)
      {:rpc, rpc, _rpc_file} = :code.get_object_code(:rpc)
      assert_waits_like_beam(source, calls, tmp_dir, [erpc, lists, rpc])
    end

    test "call/4,5, cast/4 and multicall/4, to another node", %{tmp_dir: tmp_dir} do
      source =
        source(:requests_test_rpc_other_node, "f/1, run/1", """
        f(Name) -> {request(Name, [self()]), next()}.
        request(call4, Args) -> rpc:call(a@b, requests_test_rpc_other_node, run, Args);
        request(call5, Args) -> rpc:call(a@b, requests_test_rpc_other_node, run, Args, 5000);
        request(cast, Args) -> rpc:cast(a@b, requests_test_rpc_other_node, run, Args);
        request(multicall, Args) ->
          rpc:multicall([a@b, node(), c@d], requests_test_rpc_other_node, run, Args).
        run(Parent) -> {done, is_pid(Parent)}.
        """)

      names_with_results = [
        call4: {:badrpc, :nodedown},
        call5: {:badrpc, :nodedown},
        cast: true,
        multicall: {[{:done, true}], [:a@b, :c@d]}
      ]

      calls = Enum.map(names_with_results, fn {name, _result} -> {:f, [name]} end)
      results = Enum.map(names_with_results, fn {_name, result} -> {:ok, {result, :none}} end)

      assert assert_rpc_like_beam(source, calls, tmp_dir) == results
    end

    test "call/4,5, to the own node", %{tmp_dir: tmp_dir} do
      # An error comes with its stacktrace, which isn't compared.
      source =
        source(:requests_test_rpc_own_node, "call4/1, call5/1, run/1", """
        call4(How) -> f(rpc:call(node(), requests_test_rpc_own_node, run, [How])).
        call5(How) -> f(rpc:call(node(), requests_test_rpc_own_node, run, [How], 5000)).
        f({badrpc, {'EXIT', {boom, Stacktrace}}}) when is_list(Stacktrace) -> {raised, next()};
        f(Result) -> {Result, next()}.
        run(return) -> done;
        run(throw) -> throw(ball);
        run(exit) -> exit(bye);
        run(error) -> error(boom).
        """)

      hows_with_results = [
        return: :done,
        throw: :ball,
        exit: {:badrpc, {:EXIT, :bye}},
        error: :raised
      ]

      {calls, results} =
        Enum.unzip(
          for function <- [:call4, :call5], {how, result} <- hows_with_results do
            {{function, [how]}, {:ok, {result, :none}}}
          end
        )

      assert assert_rpc_like_beam(source, calls, tmp_dir) == results
    end
  end

  describe "server calls, to another node and to the own node" do
    # Gives the result or what was raised, and the next message, since nothing may be left behind.
    defp server_calls_source(module, requests) do
      source(module, "f/1", """
      f(Name) ->
        Result = try request(Name) catch Class:Reason -> {Class, Reason} end,
        {Result, next()}.
      #{requests}
      """)
    end

    defp server_calls_with_results(names_with_results) do
      Enum.unzip(
        for {name, result} <- names_with_results do
          {{:f, [name]}, {:ok, {result, :none}}}
        end
      )
    end

    defp server_call_modules do
      modules =
        [GenServer, Node, Process, :erts_internal, :gen, :gen_server, :lists] ++
          [:net_adm, :net_kernel, :rpc]

      Enum.map(modules, fn module ->
        {^module, binary, _file} = :code.get_object_code(module)
        binary
      end)
    end

    defp assert_server_calls_like_beam(module, requests, names_with_results, tmp_dir) do
      source = server_calls_source(module, requests)
      {calls, results} = server_calls_with_results(names_with_results)

      assert assert_waits_like_beam(source, calls, tmp_dir, server_call_modules()) == results
    end

    test "GenServer.call/2,3", %{tmp_dir: tmp_dir} do
      # The own node's name differs on the two sides, so it's left out of the exit reason.
      requests = """
      request(other_node) -> 'Elixir.GenServer':call({n, a@b}, m);
      request(other_node_infinity) -> 'Elixir.GenServer':call({n, a@b}, m, infinity);
      request(own_node) ->
        Server = {requests_test_nobody, node()},
        try 'Elixir.GenServer':call(Server, m)
        catch exit:{Reason, {'Elixir.GenServer', call, [Server, m, 5000]}} -> {exit, Reason}
        end.
      """

      names_with_results = [
        other_node: {:exit, {{:nodedown, :a@b}, {GenServer, :call, [{:n, :a@b}, :m, 5000]}}},
        other_node_infinity:
          {:exit, {{:nodedown, :a@b}, {GenServer, :call, [{:n, :a@b}, :m, :infinity]}}},
        own_node: {:exit, :noproc}
      ]

      assert_server_calls_like_beam(
        :requests_test_server_call,
        requests,
        names_with_results,
        tmp_dir
      )
    end

    test "GenServer.multi_call/4 and Node.ping/1", %{tmp_dir: tmp_dir} do
      requests = """
      request(multi_call) -> 'Elixir.GenServer':multi_call([a@b, c@d], n, m, 5000);
      request(ping_other_node) -> 'Elixir.Node':ping(a@b);
      request(ping_own_node) -> 'Elixir.Node':ping(node()).
      """

      names_with_results = [
        multi_call: {[], [:a@b, :c@d]},
        ping_other_node: :pang,
        ping_own_node: :pang
      ]

      assert_server_calls_like_beam(
        :requests_test_multi_call,
        requests,
        names_with_results,
        tmp_dir
      )
    end

    test ":rpc.server_call/4 and :rpc.multi_server_call/3", %{tmp_dir: tmp_dir} do
      requests = """
      request(server_call) -> rpc:server_call(a@b, n, reply, m);
      request(multi_server_call) -> rpc:multi_server_call([a@b, c@d], n, m).
      """

      names_with_results = [
        server_call: {:error, :nodedown},
        multi_server_call: {[], [:a@b, :c@d]}
      ]

      assert_server_calls_like_beam(
        :requests_test_server_call_rpc,
        requests,
        names_with_results,
        tmp_dir
      )
    end

    # Client-only, since the BEAM takes nonode@nohost for its own node.
    test "to nonode@nohost, the node of a server without distribution", %{tmp_dir: tmp_dir} do
      requests = """
      request(gen_server_call) -> 'Elixir.GenServer':call({n, nonode@nohost}, m);
      request(server_call) -> rpc:server_call(nonode@nohost, n, reply, m);
      request(multi_server_call) -> rpc:multi_server_call([nonode@nohost], n, m).
      """

      names_with_results = [
        gen_server_call:
          {:exit,
           {{:nodedown, :nonode@nohost}, {GenServer, :call, [{:n, :nonode@nohost}, :m, 5000]}}},
        server_call: {:error, :nodedown},
        multi_server_call: {[], [:nonode@nohost]}
      ]

      binary =
        :requests_test_server_call_nonode
        |> server_calls_source(requests)
        |> compile_erlang()

      {calls, results} = server_calls_with_results(names_with_results)
      {:erlang, erlang, _file} = :code.get_object_code(:erlang)
      other_modules = [erlang | server_call_modules()]

      assert run_js(binary, calls, tmp_dir, pausable: :all, other_modules: other_modules) ==
               results
    end
  end

  describe "Node.spawn/2,3,4,5, Node.spawn_link/2,4 and Node.spawn_monitor/2,4" do
    # Starts a process on the node in each form. A process on another node must not run anything, so
    # ran would come as one more message.
    defp node_spawns(module) do
      """
      start(Form, Node) -> start(Form, Node, []).
      start(Form, Node, Opts) ->
        Parent = self(),
        Fun = fun() -> run(Parent) end,
        case Form of
          spawn2 -> 'Elixir.Node':spawn(Node, Fun);
          spawn3 -> 'Elixir.Node':spawn(Node, Fun, Opts);
          spawn4 -> 'Elixir.Node':spawn(Node, #{module}, run, [Parent]);
          spawn5 -> 'Elixir.Node':spawn(Node, #{module}, run, [Parent], Opts);
          link2 -> 'Elixir.Node':spawn_link(Node, Fun);
          link4 -> 'Elixir.Node':spawn_link(Node, #{module}, run, [Parent]);
          monitor2 -> 'Elixir.Node':spawn_monitor(Node, Fun);
          monitor4 -> 'Elixir.Node':spawn_monitor(Node, #{module}, run, [Parent])
        end.
      run(Parent) -> Parent ! {ran, self()}.
      """
    end

    defp assert_node_spawns_like_beam(source, calls, tmp_dir) do
      {Node, node, _file} = :code.get_object_code(Node)
      assert_waits_like_beam(source, calls, tmp_dir, [node])
    end

    @tag :capture_log
    test "on another node, give the PID of a process that has ended", %{tmp_dir: tmp_dir} do
      # The process can end before or after it's monitored, which gives another reason.
      source =
        source(:requests_test_node_spawn, "f/1, run/1", """
        f(Form) ->
          Pid = start(Form, a@b),
          Ref = monitor(process, Pid),
          {'DOWN', Ref, process, Pid, Reason} = message(),
          {node(Pid) =:= node(), lists:member(Reason, [noconnection, noproc]),
           is_process_alive(Pid), next()}.
        #{node_spawns(:requests_test_node_spawn)}
        """)

      forms = [:spawn2, :spawn3, :spawn4, :spawn5]
      calls = Enum.map(forms, &{:f, [&1]})

      assert assert_node_spawns_like_beam(source, calls, tmp_dir) ==
               Enum.map(forms, fn _form -> {:ok, {true, true, false, :none}} end)
    end

    @tag :capture_log
    test "on another node, send the EXIT and then the DOWN", %{tmp_dir: tmp_dir} do
      source =
        source(:requests_test_node_signals, "f/2, run/1", """
        f(Form, Opts) ->
          process_flag(trap_exit, true),
          {Pid, Ref} =
            case start(Form, a@b, Opts) of
              {_, _} = PidAndRef -> PidAndRef;
              OnlyPid -> {OnlyPid, none}
            end,
          First = name(message(), Pid, Ref),
          {First, name(next(), Pid, Ref), next()}.
        name({'EXIT', Pid, noconnection}, Pid, _) -> exit;
        name({'DOWN', Ref, process, Pid, noconnection}, Pid, Ref) -> down;
        name({my_down, Ref, process, Pid, noconnection}, Pid, Ref) -> tagged_down;
        name(Other, _, _) -> Other.
        #{node_spawns(:requests_test_node_signals)}
        """)

      cases = [
        {:link2, [], {:exit, :none, :none}},
        {:link4, [], {:exit, :none, :none}},
        {:monitor2, [], {:down, :none, :none}},
        {:monitor4, [], {:down, :none, :none}},
        {:spawn3, [:link], {:exit, :none, :none}},
        {:spawn5, [:link], {:exit, :none, :none}},
        {:spawn3, [:monitor], {:down, :none, :none}},
        {:spawn5, [:monitor], {:down, :none, :none}},
        {:spawn5, [monitor: [tag: :my_down]], {:tagged_down, :none, :none}},
        {:spawn3, [:link, :monitor], {:exit, :down, :none}},
        {:spawn5, [:monitor, :link], {:exit, :down, :none}}
      ]

      calls = Enum.map(cases, fn {form, opts, _result} -> {:f, [form, opts]} end)
      results = Enum.map(cases, fn {_form, _opts, result} -> {:ok, result} end)

      assert assert_node_spawns_like_beam(source, calls, tmp_dir) == results
    end

    @tag :capture_log
    test "on another node, end a linked caller that doesn't trap exits", %{tmp_dir: tmp_dir} do
      source =
        source(:requests_test_node_link_ends, "f/1, run/1", """
        f(Form) ->
          {Pid, Ref} = spawn_monitor(fun() ->
            start(Form, a@b),
            receive after 5000 -> alive end
          end),
          message() =:= {'DOWN', Ref, process, Pid, noconnection}.
        #{node_spawns(:requests_test_node_link_ends)}
        """)

      assert assert_node_spawns_like_beam(source, [{:f, [:link2]}, {:f, [:link4]}], tmp_dir) ==
               [{:ok, true}, {:ok, true}]
    end

    test "on the own node, run the function", %{tmp_dir: tmp_dir} do
      source =
        source(:requests_test_node_own, "f/1, run/1", """
        f(Form) ->
          Pid =
            case start(Form, node()) of
              {MonitoredPid, _} -> MonitoredPid;
              OnlyPid -> OnlyPid
            end,
          message() =:= {ran, Pid}.
        #{node_spawns(:requests_test_node_own)}
        """)

      forms = [:spawn2, :spawn3, :spawn4, :spawn5, :link2, :link4, :monitor2, :monitor4]
      calls = Enum.map(forms, &{:f, [&1]})

      assert assert_node_spawns_like_beam(source, calls, tmp_dir) ==
               Enum.map(forms, fn _form -> {:ok, true} end)
    end

    test "with bad arguments", %{tmp_dir: tmp_dir} do
      # Gives the error's reason, the function and the error_info of its frame, whether the frame
      # holds the arguments of the call, and the next message, since no process is started.
      source =
        source(:requests_test_node_badarg, "f/2", """
        f(Function, Args) ->
          SpawnArgs = [arg(Arg) || Arg <- Args],
          try apply('Elixir.Node', Function, SpawnArgs)
          catch error:Reason:Stacktrace ->
            {erlang, Name, FrameArgs, Info} = hd(Stacktrace),
            {Reason, Name, FrameArgs =:= SpawnArgs, without_position(Info), next()}
          end.
        arg(good_fun) -> fun erlang:node/0;
        arg(bad_fun) -> fun erlang:is_atom/1;
        arg(Arg) -> Arg.
        """)

      calls = [
        {:f, [:spawn, [1, :good_fun]]},
        {:f, [:spawn, [:a@b, 1]]},
        {:f, [:spawn, [1, :m, :f, []]]},
        {:f, [:spawn, [:a@b, 1, :f, []]]},
        {:f, [:spawn, [:a@b, :m, 1, []]]},
        {:f, [:spawn, [:a@b, :m, :f, 1]]},
        {:f, [:spawn, [:a@b, :bad_fun, []]]},
        {:f, [:spawn, [:a@b, :good_fun, :a]]},
        {:f, [:spawn, [:a@b, :good_fun, [:unknown]]]},
        {:f, [:spawn, [:a@b, :m, :f, [], [:unknown]]]},
        {:f, [:spawn, [:a@b, :m, :f, [], [link: [:bad]]]]},
        {:f, [:spawn, [:a@b, :m, :f, [1 | 2], []]]},
        {:f, [:spawn_link, [1, :good_fun]]},
        # Not bad_fun, since spawn_link/2 takes a fun of any arity before OTP 29.
        {:f, [:spawn_link, [:a@b, 1]]},
        {:f, [:spawn_link, [:a@b, :m, :f, 1]]},
        {:f, [:spawn_monitor, [1, :good_fun]]},
        {:f, [:spawn_monitor, [:a@b, :bad_fun]]},
        {:f, [:spawn_monitor, [:a@b, :m, :f, 1]]}
      ]

      for {{:f, [function, _args]}, result} <-
            Enum.zip(calls, assert_node_spawns_like_beam(source, calls, tmp_dir)) do
        assert {:ok, {:badarg, name, _args?, [error_info: _info], :none}} = result
        assert name in [function, :spawn_opt]
      end
    end

    @tag :capture_log
    test "on another node, from code that can't wait", %{tmp_dir: tmp_dir} do
      source =
        source(:requests_test_node_plain, "f/1, run/1", """
        f(Form) ->
          case start(Form, a@b) of
            {Pid, Ref} -> {is_pid(Pid), is_reference(Ref)};
            Pid -> is_pid(Pid)
          end.
        #{node_spawns(:requests_test_node_plain)}
        """)

      binary = compile_erlang(source)
      {:erlang, erlang, _erlang_file} = :code.get_object_code(:erlang)
      {Node, node, _node_file} = :code.get_object_code(Node)

      calls = [{:f, [:spawn2]}, {:f, [:spawn5]}, {:f, [:monitor2]}, {:f, [:monitor4]}]
      js_results = run_js(binary, calls, tmp_dir, other_modules: [erlang, node])

      assert js_results == [{:ok, true}, {:ok, true}, {:ok, {true, true}}, {:ok, {true, true}}]
      assert js_results == run_beam(binary, calls)
    end
  end
end
