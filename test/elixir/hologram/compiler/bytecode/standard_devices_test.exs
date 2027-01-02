defmodule Hologram.Compiler.Bytecode.StandardDevicesTest do
  # Not async, because capture_io(:stderr, fun) in another test gives the name standard_error to a
  # process of its own for a while, in the whole VM. The tests of IO.warn/1,2 here do so too.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.CallGraph

  @moduletag :tmp_dir

  @warnings_module :standard_devices_test_warnings

  # The process that has the name standard_error keeps the requests it gets. An ok one replies ok to
  # them, a refusing one replies with an error, and an ending one ends in place of a reply.
  @warnings_source """
  -module(standard_devices_test_warnings).
  -export([collected/2, failed/3, once/1, trace/2, warn/1, warn/2]).

  warn(Message) -> printed(fun() -> R = 'Elixir.IO':warn(Message), {R} end).

  warn(Message, StacktraceInfo) -> printed(fun() -> 'Elixir.IO':warn(Message, StacktraceInfo) end).

  once(Key) -> printed(fun() -> [warn_once(Key), warn_once(Key)] end).

  warn_once(Key) -> R = 'Elixir.IO':warn_once(Key, fun() -> <<"my warning">> end, 2), {R}.

  failed(Kind, Function, Key) ->
    with_device(device(Kind), fun() ->
      try call(Function, Key) catch C:E -> {C, E} end
    end).

  trace(Function, Key) ->
    with_device(device(refusing), fun() ->
      try call(Function, Key)
      catch error:_:St -> [{M, F, arity(A)} || {M, F, A, _} <- St]
      end
    end).

  call(warn1, _) -> R = 'Elixir.IO':warn(<<"my warning">>), {R};
  call(warn2, _) -> R = 'Elixir.IO':warn(<<"my warning">>, []), {R};
  call(warn_once, Key) -> warn_once(Key).

  arity(Args) when is_list(Args) -> length(Args);
  arity(Arity) -> Arity.

  collected(Kind, Log) ->
    put(elixir_code_diagnostics, {[], Log}),
    D = device(Kind),
    R = with_device(D, fun() ->
      try 'Elixir.IO':warn(<<"my warning">>, []) catch C:E -> {C, E} end
    end),
    {{R, erase(elixir_code_diagnostics)}, requests(Kind, D)}.

  printed(F) -> D = device(ok), R = with_device(D, F), {R, requests(ok, D)}.

  with_device(D, F) ->
    Device = whereis(standard_error),
    unregister(standard_error),
    register(standard_error, D),
    try F()
    after
      catch unregister(standard_error),
      register(standard_error, Device)
    end.

  device(Kind) -> spawn(fun() -> device(Kind, []) end).

  device(Kind, Requests) ->
    receive
      {io_request, From, Ref, Request} when Kind =:= ok ->
        erlang:yield(),
        From ! {io_reply, Ref, ok},
        device(Kind, [Request | Requests]);
      {io_request, From, Ref, Request} when Kind =:= refusing ->
        From ! {io_reply, Ref, {error, refused}},
        device(Kind, [Request | Requests]);
      {io_request, _From, _Ref, _Request} -> ended;
      {requests, From} -> From ! {requests, self(), lists:reverse(Requests)}
    end.

  requests(ending, _) -> [];
  requests(_, D) -> D ! {requests, self()}, receive {requests, D, Requests} -> Requests end.
  """

  # With the ports of Elixir functions, and pausable, since only then the calls wait for the process.
  defp warnings_opts do
    opts = otp_module_opts([:erlang, :io, :lists, :unicode])

    Keyword.merge(opts,
      pausable: :all,
      ported: CallGraph.manually_ported_elixir_mfas() ++ opts[:ported],
      setup_js: ported_functions_js(),
      stacktraces: true
    )
  end

  # Runs the calls on the BEAM and on the client, checks that the results are the same, and returns
  # them.
  defp assert_warns_like_beam(calls, tmp_dir) do
    binary = compile_erlang(@warnings_source)

    expected =
      binary
      |> run_beam(calls)
      |> Enum.map(&simplify_requests/1)

    results = run_js(binary, calls, tmp_dir, warnings_opts())

    assert Enum.map(results, &simplify_requests/1) == expected

    expected
  end

  defp simplify_requests({:ok, {result, requests}}) when is_list(requests) do
    {:ok, {result, Enum.map(requests, &simplify_request/1)}}
  end

  defp simplify_requests(result), do: result

  # Leaves out the color codes, which the text has when the tests run in a terminal. A stacktrace that
  # starts with functions of the test module is turned into those functions. The entries after them are
  # the test runner's, and the app, the file and the line of an entry differ.
  defp simplify_request({:put_chars, encoding, text}) do
    plain_text = String.replace(text, ~r/\e\[\d+m/, "")
    [message | entries] = String.split(plain_text, "\n  ")

    functions =
      entries
      |> Enum.map(&Regex.run(~r/(?:anonymous fn\/\d+ in )?:#{@warnings_module}\.\S+/, &1))
      |> Enum.take_while(& &1)
      |> List.flatten()

    if functions == [] do
      {:put_chars, encoding, plain_text}
    else
      {:put_chars, encoding, message, functions}
    end
  end

  # The key stays in the VM's table, so a second run in the same VM needs another one.
  defp warning_key, do: {__MODULE__, System.unique_integer()}

  # On the BEAM the devices are the test VM's own, so the requests print nothing, and the links and
  # monitors are taken away again.
  describe "the devices as processes" do
    test "io_request messages", %{tmp_dir: tmp_dir} do
      source = """
      -module(standard_devices_test_io_request).
      -export([empty/1, request_by_name/2, request_by_node/2, request_by_pid/2, send_by_pid/2]).
      empty(Chars) -> [Chars | Chars].
      request_by_name(Name, Request) ->
        Ref = make_ref(),
        Name ! {io_request, self(), Ref, Request},
        reply(Ref).
      request_by_node(Name, Request) ->
        Ref = make_ref(),
        {Name, node()} ! {io_request, self(), Ref, Request},
        reply(Ref).
      request_by_pid(Name, Request) ->
        Ref = make_ref(),
        whereis(Name) ! {io_request, self(), Ref, Request},
        reply(Ref).
      send_by_pid(Name, Request) ->
        Ref = make_ref(),
        Kept = {Name, Request},
        Message = {io_request, self(), Ref, Request},
        Sent = whereis(Name) ! Message,
        {Sent =:= Message, reply(Ref), Kept}.
      reply(Ref) -> receive {io_reply, Ref, Reply} -> Reply end.
      """

      requests = [
        {:put_chars, :unicode, ""},
        {:put_chars, :unicode, :standard_devices_test_io_request, :empty, [[]]}
      ]

      calls =
        for function <- [:request_by_name, :request_by_node, :request_by_pid, :send_by_pid],
            name <- [:user, :standard_error],
            request <- requests,
            do: {function, [name, request]}

      assert [{:ok, :ok} | _results] = run_beam(compile_erlang(source), calls)

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    # The reply to the second request comes after any reply to the first, so the test needs no timeout.
    # A name nobody has would crash the test VM's user, so that is only in the JS tests.
    test "io_request messages that give their sender by its name", %{tmp_dir: tmp_dir} do
      source = """
      -module(standard_devices_test_sender_name).
      -export([request/2, request_with_node/2]).
      request(Device, Request) -> request(Device, Request, standard_devices_test_sender).
      request_with_node(Device, Request) ->
        request(Device, Request, {standard_devices_test_sender, node()}).
      request(Device, Request, From) ->
        register(standard_devices_test_sender, self()),
        Device ! {io_request, From, by_name, Request},
        Device ! {io_request, self(), by_pid, {put_chars, unicode, <<>>}},
        receive {io_reply, by_pid, ok} -> ok end,
        Result = receive {io_reply, by_name, Reply} -> Reply after 0 -> none end,
        unregister(standard_devices_test_sender),
        Result.
      """

      requests = [
        {:put_chars, :unicode, ""},
        {:get_line, :unicode, "abc"},
        {:get_password, :unicode}
      ]

      calls =
        for function <- [:request, :request_with_node],
            name <- [:user, :standard_error],
            request <- requests,
            do: {function, [name, request]}

      expected = [:ok, {:error, :request}, {:error, :request}, :none, :none, :none]

      assert run_beam(compile_erlang(source), calls) ==
               Enum.map(expected ++ expected, &{:ok, &1})

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "link/1 and monitor/2", %{tmp_dir: tmp_dir} do
      source = """
      -module(standard_devices_test_links).
      -export([link_to/1, monitor_name/1, monitor_pid/1]).
      link_to(Name) ->
        process_flag(trap_exit, true),
        Pid = whereis(Name),
        Linked = link(Pid),
        Message = receive {'EXIT', Pid, Reason} -> Reason after 0 -> none end,
        {Linked, Message, unlink(Pid)}.
      monitor_name(Name) -> monitor_item(Name).
      monitor_pid(Name) -> monitor_item(whereis(Name)).
      monitor_item(Item) ->
        Ref = monitor(process, Item),
        Message = receive {'DOWN', Ref, process, _, Reason} -> Reason after 0 -> none end,
        {Message, demonitor(Ref, [info])}.
      """

      calls =
        for function <- [:link_to, :monitor_name, :monitor_pid],
            name <- [:user, :standard_error],
            do: {function, [name]}

      assert run_beam(compile_erlang(source), calls) ==
               List.duplicate({:ok, {true, :none, true}}, 2) ++
                 List.duplicate({:ok, {:none, true}}, 4)

      assert_runs_like_beam(source, calls, tmp_dir)
    end
  end

  describe "IO.warn/1,2 and IO.warn_once/3 without the device under the name standard_error" do
    test "with a process that took the name", %{tmp_dir: tmp_dir} do
      stacktrace = [
        {MyModule, :my_fun, 1, [file: ~c"lib/my_module.ex", line: 11]},
        {MyModule, :my_fun, [1], []}
      ]

      location = [file: "lib/my_module.ex", line: 7, module: MyModule]

      calls = [
        warn: ["my warning", []],
        warn: ["my warning", stacktrace],
        warn: ["my warning", location],
        warn: ["my warning"],
        once: [warning_key()]
      ]

      # The lines of the last two are the ones of the current stacktrace, the caller first.
      assert [
               {:ok, {:ok, [{:put_chars, :unicode, "warning: my warning\n\n"}]}},
               {:ok,
                {:ok,
                 [
                   {:put_chars, :unicode,
                    "warning: my warning\n  lib/my_module.ex:11: MyModule.my_fun/1\n  MyModule.my_fun(1)\n\n"}
                 ]}},
               {:ok,
                {:ok,
                 [
                   {:put_chars, :unicode,
                    "warning: my warning\n└─ lib/my_module.ex:7: MyModule (module)\n\n"}
                 ]}},
               {:ok,
                {{:ok},
                 [
                   {:put_chars, :unicode, "warning: my warning",
                    ["anonymous fn/1 in :standard_devices_test_warnings.warn/1" | _warn_callers]}
                 ]}},
               {:ok,
                {[{:ok}, {:ok}],
                 [
                   {:put_chars, :unicode, "warning: my warning",
                    [":standard_devices_test_warnings.warn_once/1" | _once_callers]}
                 ]}}
             ] = assert_warns_like_beam(calls, tmp_dir)
    end

    test "with a process that ends before it replies, or refuses", %{tmp_dir: tmp_dir} do
      calls =
        for kind <- [:ending, :refusing], function <- [:warn1, :warn2, :warn_once] do
          {:failed, [kind, function, warning_key()]}
        end

      assert assert_warns_like_beam(calls, tmp_dir) ==
               List.duplicate({:ok, {:error, :terminated}}, 3) ++
                 List.duplicate({:ok, {:error, :badarg}}, 3)
    end

    # Only on the client, since on the BEAM the frames of elixir_errors are there in place of the ones
    # of IO.warn/2.
    test "the stacktrace of a failed print", %{tmp_dir: tmp_dir} do
      calls =
        for function <- [:warn1, :warn2, :warn_once], do: {:trace, [function, warning_key()]}

      results = run_js(compile_erlang(@warnings_source), calls, tmp_dir, warnings_opts())

      expected_starts = [
        [{:io, :put_chars, 2}, {IO, :warn, 2}, {@warnings_module, :call, 2}],
        [{:io, :put_chars, 2}, {IO, :warn, 2}, {@warnings_module, :call, 2}],
        [{:io, :put_chars, 2}, {IO, :warn, 2}, {@warnings_module, :warn_once, 1}]
      ]

      assert Enum.map(results, fn {:ok, trace} -> Enum.take(trace, 3) end) == expected_starts
    end

    test "inside a collector of warnings", %{tmp_dir: tmp_dir} do
      calls = [
        collected: [:ok, true],
        collected: [:ok, false],
        collected: [:refusing, true],
        collected: [:ending, true]
      ]

      request = {:put_chars, :unicode, "warning: my warning\n\n"}

      assert [
               {:ok, {{:ok, {[%{message: "my warning"}], true}}, [^request]}},
               {:ok, {{:ok, {[%{message: "my warning"}], false}}, []}},
               {:ok, {{{:error, :badarg}, {[], true}}, [^request]}},
               {:ok, {{{:error, :terminated}, {[], true}}, []}}
             ] = assert_warns_like_beam(calls, tmp_dir)
    end

    test "with nobody or the caller itself under the name", %{tmp_dir: tmp_dir} do
      source = """
      -module(standard_devices_test_warn).
      -export([nobody/1, itself/1]).
      nobody(Message) ->
        Device = whereis(standard_error),
        unregister(standard_error),
        try 'Elixir.IO':warn(Message, [])
        after register(standard_error, Device)
        end.
      itself(Message) ->
        Device = whereis(standard_error),
        unregister(standard_error),
        register(standard_error, self()),
        try 'Elixir.IO':warn(Message, [])
        after
          unregister(standard_error),
          register(standard_error, Device)
        end.
      """

      calls = [{:nobody, [~c"my warning"]}, {:itself, [~c"my warning"]}]

      assert [{:error, :error, :badarg}, {:error, :error, :calling_self}] =
               run_beam(compile_erlang(source), calls)

      # With the pausable functions of a build and with all of them.
      assert_runs_like_beam(source, calls, tmp_dir, Keyword.delete(warnings_opts(), :stacktraces))
    end
  end
end
