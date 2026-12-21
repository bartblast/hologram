defmodule Hologram.Compiler.Bytecode.OtpServersTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  @moduletag :tmp_dir

  # OTP's own modules run compiled, with the hand ports of their functions, as in a build. Only in
  # pausable mode, since a spawned process doesn't run during a plain call.
  defp assert_waits_with_otp_like_beam(source, calls, tmp_dir) do
    other_modules =
      for module <- [:erlang, :gen, :gen_server, :proc_lib, :sys] do
        {^module, binary, _file} = :code.get_object_code(module)
        binary
      end

    ported =
      for module <- [:erlang, :erts_internal],
          {name, arity} <- CompiledErlang.hand_ported_functions(module, @erlang_js_dir) do
        {module, name, arity}
      end

    binary = compile_erlang(source)

    js_results =
      run_js(binary, calls, tmp_dir,
        other_modules: other_modules,
        pausable: :all,
        ported: ported
      )

    assert js_results == run_beam(binary, calls)

    js_results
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
  end
end
