defmodule Hologram.Compiler.Bytecode.StandardOutputTest do
  # Not async, because the calls write to :standard_error on the BEAM: a format error sent to it while
  # another test captures it crashes ExUnit's capture server, and every later capture of it fails.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO
  import Hologram.Test.BytecodeRunner

  # The OTP modules the calls reach, compiled from their BEAM files.
  @otp_modules [
    :epp,
    :erl_features,
    :erl_posix_msg,
    :erl_scan,
    :erlang,
    :file,
    :io,
    :io_lib,
    :io_lib_format,
    :io_lib_pretty,
    :lists,
    :maps,
    :proplists,
    :string,
    :unicode,
    :unicode_util
  ]

  # Defines standard_output_test_js:printed/0, which returns what was printed since its last call.
  @printed_js """
  let printed = "";
  ERTS.standardDevices.terminal = {write: (text) => (printed += text)};

  Interpreter.defineErlangFunction("standard_output_test_js", "printed", 0, () => {
    const text = printed;
    printed = "";

    return Type.bitstring(text);
  });
  """

  @moduletag :tmp_dir

  defp otp_opts, do: [{:setup_js, @printed_js} | otp_module_opts(@otp_modules)]

  # Each call has to give the same result and print the same text as on the BEAM, as plain and as
  # pausable code. On the BEAM the calls print to the group leader that capture_io/1 sets.
  defp assert_prints_like_beam(source, calls, tmp_dir) do
    binary =
      source
      |> String.replace("-export([", "-export([printed/0, ")
      |> Kernel.<>("printed() -> standard_output_test_js:printed().\n")
      |> compile_erlang()

    expected =
      Enum.flat_map(calls, fn call ->
        {[result], text} = with_io(fn -> run_beam(binary, [call]) end)
        [result, {:ok, text}]
      end)

    js_calls = Enum.flat_map(calls, &[&1, {:printed, []}])

    for pausable <- [nil, :all] do
      opts = [{:pausable, pausable} | otp_opts()]

      assert run_js(binary, js_calls, tmp_dir, opts) == expected
    end

    expected
  end

  test "put_chars/1,2 and nl/0,1", %{tmp_dir: tmp_dir} do
    source = """
    -module(standard_output_test_put_chars).
    -export([put_chars/1, put_chars/2, nl/0, nl/1]).
    put_chars(Chars) -> io:put_chars(Chars).
    put_chars(Device, Chars) -> io:put_chars(Device, Chars).
    nl() -> io:nl().
    nl(Device) -> io:nl(Device).
    """

    calls = [
      {:put_chars, ["abc\n"]},
      {:put_chars, [~c"zażółć"]},
      {:put_chars, [["a", ?b, [~c"c" | "d"]]]},
      {:put_chars, [""]},
      {:put_chars, [:standard_io, "abc"]},
      {:nl, []},
      {:nl, [:standard_io]}
    ]

    results = assert_prints_like_beam(source, calls, tmp_dir)

    assert Enum.take(results, 4) == [{:ok, :ok}, {:ok, "abc\n"}, {:ok, :ok}, {:ok, "zażółć"}]
  end

  test "write/1,2, format/1,2,3 and fwrite/1,2,3", %{tmp_dir: tmp_dir} do
    source = """
    -module(standard_output_test_format).
    -export([write/1, write/2, format/1, format/2, format/3, fwrite/1, fwrite/2, fwrite/3]).
    write(Term) -> io:write(Term).
    write(Device, Term) -> io:write(Device, Term).
    format(Format) -> io:format(Format).
    format(Format, Args) -> io:format(Format, Args).
    format(Device, Format, Args) -> io:format(Device, Format, Args).
    fwrite(Format) -> io:fwrite(Format).
    fwrite(Format, Args) -> io:fwrite(Format, Args).
    fwrite(Device, Format, Args) -> io:fwrite(Device, Format, Args).
    """

    term = {:a, ~c"b", "c", 1.5, [1, 2], %{d: nil}}

    calls = [
      {:write, [term]},
      {:write, [:standard_io, term]},
      {:format, ["abc~n"]},
      {:format, [~c"~p ~w ~s ~ts~n", [term, term, "abc", "żółć"]]},
      {:format, ["~p", [Enum.to_list(1..50)]]},
      {:format, [:standard_io, "~5b|~-5b|~.2f", [1, 2, 3.14159]]},
      {:fwrite, ["abc"]},
      {:fwrite, ["~p", [:abc]]},
      {:fwrite, [:standard_io, "~p", [:abc]]}
    ]

    results = assert_prints_like_beam(source, calls, tmp_dir)

    assert Enum.take(results, 2) == [
             {:ok, :ok},
             {:ok, ~S'{a,[98],<<99>>,1.5,[1,2],#{d => nil}}'}
           ]
  end

  test "requests/1,2", %{tmp_dir: tmp_dir} do
    source = """
    -module(standard_output_test_requests).
    -export([requests/1, requests/2]).
    requests(Requests) -> io:requests(Requests).
    requests(Device, Requests) -> io:requests(Device, Requests).
    """

    requests = [
      {:put_chars, :unicode, "a"},
      :nl,
      {:requests, [{:put_chars, :unicode, ~c"b"}, {:format, ~c"~p", [:c]}]},
      {:write, "d"}
    ]

    calls = [
      {:requests, [requests]},
      {:requests, [:standard_io, requests]},
      {:requests, [[]]},
      {:requests, [:my_unused_name, requests]}
    ]

    results = assert_prints_like_beam(source, calls, tmp_dir)

    assert Enum.take(results, 2) == [{:ok, :ok}, {:ok, ~s'a\nbc<<100>>'}]
  end

  # The caller waits for the messages, which only pausable code can do.
  test "group_leader/0 in spawned processes", %{tmp_dir: tmp_dir} do
    source = """
    -module(standard_output_test_group_leader).
    -export([spawned/0]).
    spawned() ->
      Caller = self(),
      Leader = group_leader(),
      spawn(fun() ->
        Caller ! {child, group_leader()},
        spawn(fun() -> Caller ! {grandchild, group_leader()} end)
      end),
      Child = receive {child, Pid1} -> Pid1 end,
      Grandchild = receive {grandchild, Pid2} -> Pid2 end,
      {is_pid(Leader), Child =:= Leader, Grandchild =:= Leader}.
    """

    binary = compile_erlang(source)
    calls = [{:spawned, []}]
    expected = [{:ok, {true, true, true}}]

    assert run_beam(binary, calls) == expected
    assert run_js(binary, calls, tmp_dir, pausable: :all) == expected
  end

  test "group_leader/2 for the caller", %{tmp_dir: tmp_dir} do
    source = """
    -module(standard_output_test_set_group_leader).
    -export([print_to_dead/1, set/0]).
    dead() -> list_to_pid("<0.99999999.0>").
    print_to_dead(Chars) ->
      Leader = group_leader(),
      true = group_leader(dead(), self()),
      Result = try io:put_chars(Chars) catch Class:Reason -> {Class, Reason} end,
      true = group_leader(Leader, self()),
      {Result, group_leader() =:= Leader, io:put_chars(Chars)}.
    set() ->
      Leader = group_leader(),
      Set = group_leader(self(), self()),
      IsSet = group_leader() =:= self(),
      {Set, IsSet, group_leader(Leader, self()), group_leader() =:= Leader}.
    """

    calls = [{:set, []}, {:print_to_dead, ["abc"]}]

    assert assert_prints_like_beam(source, calls, tmp_dir) == [
             {:ok, {true, true, true, true}},
             {:ok, ""},
             {:ok, {{:error, :terminated}, true, :ok}},
             {:ok, "abc"}
           ]
  end

  # The processes wait for messages, which only pausable code can do.
  test "group_leader/2 for spawned processes", %{tmp_dir: tmp_dir} do
    source = """
    -module(standard_output_test_set_group_leader_of_spawned).
    -export([child/0, grandchild/0]).
    child() ->
      Leader = group_leader(),
      Child = spawn_reporter(),
      Set = group_leader(self(), Child),
      {Set, leader_of(Child) =:= self(), group_leader() =:= Leader}.
    grandchild() ->
      Leader = group_leader(),
      Child = spawn_reporter(),
      true = group_leader(self(), Child),
      Child ! {spawn, self()},
      Grandchild = receive {spawned, Pid} -> Pid end,
      Inherited = leader_of(Grandchild) =:= self(),
      true = group_leader(Leader, Grandchild),
      {Inherited, leader_of(Grandchild) =:= Leader, leader_of(Child) =:= self()}.
    leader_of(Pid) ->
      Pid ! {report, self()},
      receive {leader, Pid, Leader} -> Leader end.
    report() ->
      receive
        {report, From} -> From ! {leader, self(), group_leader()};
        {spawn, From} -> From ! {spawned, spawn_reporter()}
      end,
      report().
    spawn_reporter() -> spawn(fun() -> report() end).
    """

    binary = compile_erlang(source)
    calls = [{:child, []}, {:grandchild, []}]
    expected = [{:ok, {true, true, true}}, {:ok, {true, true, true}}]

    assert run_beam(binary, calls) == expected

    assert run_js(binary, calls, tmp_dir, [{:pausable, :all} | otp_module_opts([:erlang])]) ==
             expected
  end

  # The processes wait for messages, which only pausable code can do.
  test "group_leader/2 with a bad process or group leader", %{tmp_dir: tmp_dir} do
    source = """
    -module(standard_output_test_bad_group_leader).
    -export([bad/2, remote/0]).
    bad(Leader, Who) -> group_leader(pid(Leader), pid(Who)).
    remote() ->
      Leader = group_leader(),
      {group_leader(remote_pid(), remote_pid()), group_leader() =:= Leader,
       group_leader(remote_pid(), self()), group_leader() =:= remote_pid(),
       group_leader(Leader, self())}.
    pid(self) -> self();
    pid(live) -> spawn(fun() -> receive stop -> ok end end);
    pid(dead) ->
      {Pid, Ref} = spawn_monitor(fun() -> ok end),
      receive {'DOWN', Ref, process, Pid, _} -> Pid end;
    pid(other_creation) ->
      Own = term_to_binary(self()),
      Size = byte_size(Own) - 4,
      <<Start:Size/binary, _:32>> = Own,
      binary_to_term(<<Start/binary, 123456:32>>);
    pid(remote) -> remote_pid();
    pid(Term) -> Term.
    remote_pid() -> binary_to_term(<<131,88,100,0,6,"a@host",5:32,0:32,7:32>>).
    """

    binary = compile_erlang(source)

    calls = [
      {:remote, []},
      {:bad, [:self, :dead]},
      {:bad, [:self, :other_creation]},
      {:bad, [:self, :abc]},
      {:bad, [:abc, :self]},
      {:bad, [:abc, :live]},
      {:bad, [:abc, :remote]},
      {:bad, [:abc, 1]}
    ]

    errors = List.duplicate({:error, :error, :badarg}, 7)
    expected = [{:ok, {true, true, true, true, true}} | errors]

    assert run_beam(binary, calls) == expected

    assert run_js(binary, calls, tmp_dir, [{:pausable, :all} | otp_module_opts([:erlang])]) ==
             expected
  end

  # The page stands in for the slot 1 here, so its processes are reached with messages, as ones of a worker.
  # The BEAM runs the same calls with all processes on its one node.
  test "group_leader/2 for processes of another thread", %{tmp_dir: tmp_dir} do
    source = """
    -module(standard_output_test_other_thread_group_leader).
    -export([close/0, dead/1, live/1]).
    close() -> standard_output_test_js:close().
    live(Runtime) ->
      Child = spawn_reporter(Runtime),
      Before = leader_of(Child) =:= group_leader(),
      Set = group_leader(self(), Child),
      After = leader_of(Child) =:= self(),
      Child ! stop,
      {Before, Set, After, no_messages()}.
    dead(Runtime) ->
      Child = spawn_reporter(Runtime),
      Ref = monitor(process, Child),
      Child ! stop,
      receive {'DOWN', Ref, process, Child, normal} -> ok end,
      Result = (catch group_leader(self(), Child)),
      {element(1, Result), element(1, element(2, Result)), no_messages()}.
    leader_of(Pid) ->
      Pid ! {report, self()},
      receive {leader, Pid, Leader} -> Leader end.
    report() ->
      receive
        {report, From} -> From ! {leader, self(), group_leader()}, report();
        stop -> ok
      end.
    spawn_reporter(Runtime) ->
      case Runtime of
        beam -> ok;
        js -> standard_output_test_js:pick_other_thread()
      end,
      spawn(fun() -> report() end).
    no_messages() -> receive Message -> Message after 0 -> none end.
    """

    # The runner waits for messages only while a timer is pending, and node exits only without open ports.
    setup_js = """
    const {default: Threads} = await import("#{import_url("assets/js/erts/threads.mjs")}");
    const {port1, port2} = new MessageChannel();

    ERTS.threads = Threads;
    Threads.slotStates.set(1, "adopted");
    Threads.connect(0, 1, port1);
    Threads.connect(1, 0, port2);

    const pending = setTimeout(() => port1.close(), 30_000);

    Interpreter.defineErlangFunction("standard_output_test_js", "pick_other_thread", 0, () => {
      Threads.nextSpawnSlot = 1;
      return Type.atom("ok");
    });

    Interpreter.defineErlangFunction("standard_output_test_js", "close", 0, () => {
      clearTimeout(pending);
      port1.close();
      return Type.atom("ok");
    });
    """

    binary = compile_erlang(source)
    opts = [pausable: :all, setup_js: setup_js] ++ otp_module_opts([:erlang])

    expected = [
      {:ok, {true, true, true, :none}},
      {:ok, {:EXIT, :badarg, :none}}
    ]

    assert run_beam(binary, [{:live, [:beam]}, {:dead, [:beam]}]) == expected

    assert [live, dead, {:ok, :ok}] =
             run_js(binary, [{:live, [:js]}, {:dead, [:js]}, {:close, []}], tmp_dir, opts)

    assert [live, dead] == expected
  end

  # On the BEAM the text goes to the OS process's stderr, which a test can't capture.
  test "erlang:display_string/1", %{tmp_dir: tmp_dir} do
    source = """
    -module(standard_output_test_display_string).
    -export([display_string/1]).
    display_string(String) -> erlang:display_string(String).
    """

    printing_source = """
    -module(standard_output_test_display_string_printed).
    -export([run/1]).
    run(String) -> {erlang:display_string(String), standard_output_test_js:printed()}.
    """

    device_js = """
    ERTS.standardDevices.terminal = {write: (text, device) => (printed += `${device}: ${text}`)};
    """

    printing_opts = Keyword.update!(otp_opts(), :setup_js, &(&1 <> device_js))

    assert_runs_like_beam(source, [{:display_string, [:a]}], tmp_dir, otp_opts())

    assert printing_source
           |> compile_erlang()
           |> run_js([{:run, ["abc"]}], tmp_dir, printing_opts) ==
             [{:ok, {true, "standard_error: abc"}}]
  end

  test "file:write/2", %{tmp_dir: tmp_dir} do
    source = """
    -module(standard_output_test_file_write).
    -export([write/2]).
    write(File, Bytes) -> file:write(File, Bytes).
    """

    calls = [
      {:write, [:standard_io, "abc"]},
      {:write, [:standard_io, [~c"ab", "c\n"]]},
      {:write, [:standard_io, [300]]},
      {:write, [:my_unused_name, "abc"]}
    ]

    results = assert_prints_like_beam(source, calls, tmp_dir)

    assert Enum.take(results, 2) == [{:ok, :ok}, {:ok, "abc"}]
  end

  test "input and the size of the terminal", %{tmp_dir: tmp_dir} do
    source = """
    -module(standard_output_test_input).
    -export([columns/0, get_chars/2, get_line/1, rows/0]).
    columns() -> io:columns().
    get_chars(Prompt, Count) -> io:get_chars(Prompt, Count).
    get_line(Prompt) -> io:get_line(Prompt).
    rows() -> io:rows().
    """

    calls = [
      {:get_line, ["abc> "]},
      {:get_chars, ["abc> ", 3]},
      {:columns, []},
      {:rows, []}
    ]

    results = assert_prints_like_beam(source, calls, tmp_dir)

    assert Enum.take(results, 2) == [{:ok, :eof}, {:ok, "abc> "}]
  end

  # The calls name the devices, since the group leader of a test gives other errors. None of them
  # prints anything.
  test "errors", %{tmp_dir: tmp_dir} do
    source = """
    -module(standard_output_test_errors).
    -export([
      format/3, fwrite/3, put_chars/2, put_chars_to_dead/1, put_chars_to_self/1, request_to_dead/0,
      request_to_other_node/1, request_to_self/0
    ]).
    dead() -> list_to_pid("<0.99999999.0>").
    format(Device, Format, Args) -> io:format(Device, Format, Args).
    fwrite(Device, Format, Args) -> io:fwrite(Device, Format, Args).
    put_chars(Device, Chars) -> io:put_chars(Device, Chars).
    put_chars_to_dead(Chars) -> io:put_chars(dead(), Chars).
    put_chars_to_self(Chars) -> io:put_chars(self(), Chars).
    request_to_dead() -> io:request(dead(), nl).
    request_to_other_node(Request) -> io:request(other_node_pid(), Request).
    request_to_self() -> io:request(self(), nl).
    other_node_pid() -> binary_to_term(<<131, 88, 119, 3, "a@b", 1:32, 0:32, 1:32>>).
    """

    calls = [
      {:put_chars_to_dead, ["abc"]},
      {:put_chars_to_self, ["abc"]},
      {:request_to_dead, []},
      {:request_to_self, []},
      {:put_chars, [:my_unused_name, "abc"]},
      {:request_to_other_node, [:nl]},
      {:request_to_other_node, [{:get_line, :unicode, "abc"}]},
      {:put_chars, [:user, [:x]]},
      {:put_chars, [:user, <<255>>]},
      {:put_chars, [:standard_error, [:x]]},
      {:format, [:user, "~p", []]},
      {:format, [:user, "~y", [1]]},
      {:format, [:standard_error, "~p", []]},
      {:fwrite, [:user, "abc", [1]]}
    ]

    assert [
             {:error, :error, :terminated},
             {:error, :error, :calling_self},
             {:ok, {:error, :terminated}},
             {:ok, {:error, :calling_self}},
             {:error, :error, :badarg} | _results
           ] = run_beam(compile_erlang(source), calls)

    assert_runs_like_beam(source, calls, tmp_dir, otp_opts())
  end

  # A process of the test is the output device here. It has to wait for the requests, and the caller
  # for its replies, which only pausable code can do.
  describe "a process as the output device" do
    # Each call has to give the expected result on the BEAM and as pausable code.
    defp assert_runs_as_pausable(source, calls, tmp_dir) do
      binary = compile_erlang(source)
      expected = run_beam(binary, calls)

      assert run_js(binary, calls, tmp_dir, [{:pausable, :all} | otp_opts()]) == expected

      expected
    end

    # The device answers ok to each request and gives the requests it got when asked for them.
    @device_source """
    device(Requests) ->
      receive
        {io_request, From, ReplyAs, Request} ->
          From ! {io_reply, ReplyAs, ok},
          device([Request | Requests]);
        {report, From} ->
          From ! {requests, self(), lists:reverse(Requests)}
      end.
    requests(Device) ->
      Device ! {report, self()},
      receive {requests, Device, Requests} -> Requests end.
    start() -> spawn(fun() -> device([]) end).
    """

    test "gets the requests as the group leader", %{tmp_dir: tmp_dir} do
      source = """
      -module(standard_output_test_process_leader).
      -export([child/0, format/2, nl/0, put_chars/1, requests/0, write/1]).
      child() ->
        with_leader(fun() ->
          Caller = self(),
          Child = spawn(fun() ->
            Result = io:put_chars("abc"),
            spawn(fun() -> Caller ! {grandchild, io:nl()} end),
            Caller ! {self(), Result}
          end),
          Printed = receive {Child, Result1} -> Result1 end,
          {Printed, receive {grandchild, Result2} -> Result2 end}
        end).
      format(Format, Args) -> with_leader(fun() -> io:format(Format, Args) end).
      nl() -> with_leader(fun() -> io:nl() end).
      put_chars(Chars) -> with_leader(fun() -> io:put_chars(Chars) end).
      requests() ->
        with_leader(fun() ->
          io:requests([nl, {put_chars, unicode, "a"}, {requests, [{write, b}, {format, "~p", [c]}]}])
        end).
      with_leader(Fun) ->
        Leader = group_leader(),
        Device = start(),
        true = group_leader(Device, self()),
        Result = Fun(),
        true = group_leader(Leader, self()),
        {Result, requests(Device)}.
      write(Term) -> with_leader(fun() -> io:write(Term) end).
      #{@device_source}
      """

      calls = [
        {:put_chars, ["abc"]},
        {:put_chars, [~c"zażółć"]},
        {:nl, []},
        {:write, [{:a, ~c"b", 1.5}]},
        {:format, [~c"~p~n", [:abc]]},
        {:requests, []},
        {:child, []}
      ]

      results = assert_runs_as_pausable(source, calls, tmp_dir)

      assert [{:ok, {:ok, [{:put_chars, :unicode, "abc"}]}} | _results] = results
      assert {:ok, {{:ok, :ok}, [_put_chars, _nl]}} = List.last(results)
      assert Enum.all?(results, &match?({:ok, {_result, [_request | _requests]}}, &1))
    end

    test "gets the requests when it's given by its PID or name", %{tmp_dir: tmp_dir} do
      source = """
      -module(standard_output_test_process_given).
      -export([by_name/0, by_pid/0]).
      by_name() ->
        Device = start(),
        true = register(standard_output_test_process, Device),
        Results = print(standard_output_test_process),
        true = unregister(standard_output_test_process),
        {Results, requests(Device)}.
      by_pid() ->
        Device = start(),
        {print(Device), requests(Device)}.
      print(Device) ->
        [
          io:put_chars(Device, "abc"),
          io:nl(Device),
          io:write(Device, {a, 1}),
          io:format(Device, "~p", [b]),
          io:requests(Device, [nl, {put_chars, unicode, "c"}])
        ].
      #{@device_source}
      """

      results = assert_runs_as_pausable(source, [{:by_pid, []}, {:by_name, []}], tmp_dir)

      assert [{:ok, {[:ok, :ok, :ok, :ok, :ok], requests}}, by_name_result] = results
      assert length(requests) == 5
      assert by_name_result == hd(results)
    end

    # The second element is what is left in the mailbox of the caller.
    test "errors", %{tmp_dir: tmp_dir} do
      source = """
      -module(standard_output_test_process_errors).
      -export([dead/0, ends/0, ends_linked/0, ends_with_reason/0, self_as_leader/0]).
      dead() ->
        {Device, Ref} = spawn_monitor(fun() -> ok end),
        receive {'DOWN', Ref, process, Device, normal} -> ok end,
        put_chars(Device).
      ends() -> put_chars(spawn(fun() -> wait_for_request() end)).
      ends_linked() ->
        process_flag(trap_exit, true),
        put_chars(spawn_link(fun() -> wait_for_request() end)).
      ends_with_reason() ->
        process_flag(trap_exit, true),
        put_chars(spawn_link(fun() -> wait_for_request(), exit(my_reason) end)).
      message() -> receive Message -> Message after 0 -> none end.
      put_chars(Device) ->
        Result = try io:put_chars(Device, "abc") catch Class:Reason -> {Class, Reason} end,
        {Result, message()}.
      self_as_leader() ->
        Caller = self(),
        spawn(fun() ->
          true = group_leader(self(), self()),
          Caller ! {result, try io:put_chars("abc") catch Class:Reason -> {Class, Reason} end}
        end),
        receive {result, Result} -> {Result, message()} end.
      wait_for_request() -> receive {io_request, _, _, _} -> ok end.
      """

      calls = [
        {:dead, []},
        {:ends, []},
        {:ends_linked, []},
        {:ends_with_reason, []},
        {:self_as_leader, []}
      ]

      terminated = {:ok, {{:error, :terminated}, :none}}
      calling_self = {:ok, {{:error, :calling_self}, :none}}

      assert assert_runs_as_pausable(source, calls, tmp_dir) ==
               [terminated, terminated, terminated, terminated, calling_self]
    end

    # Each call gives the error's reason and what its error_info explains it with.
    test "refuses a request", %{tmp_dir: tmp_dir} do
      source = """
      -module(standard_output_test_process_refuses).
      -export([format/2, format/3, nl/1, put_chars/2, put_chars/3, write/2]).
      explain(Fun) ->
        try Fun() catch error:Reason:Stacktrace ->
          [{io, Name, _, Location} | _] = Stacktrace,
          \#{cause := Cause} = proplists:get_value(error_info, Location),
          Explained = try erl_stdlib_errors:format_error(Reason, Stacktrace) catch _:_ -> \#{} end,
          {Reason, Name, Cause, Explained}
        end.
      format(leader, Reply) -> with_leader(Reply, fun() -> io:format("~p", [a]) end);
      format(given, Reply) -> format(given, Reply, "~p").
      format(given, Reply, Format) -> explain(fun() -> io:format(start(Reply), Format, [a]) end).
      nl(Reply) -> explain(fun() -> io:nl(start(Reply)) end).
      put_chars(leader, Reply, Chars) -> with_leader(Reply, fun() -> io:put_chars(Chars) end);
      put_chars(given, Reply, Chars) -> explain(fun() -> io:put_chars(start(Reply), Chars) end).
      put_chars(Kind, Reply) -> put_chars(Kind, Reply, "abc").
      start(Reply) ->
        spawn(fun() ->
          receive {io_request, From, ReplyAs, _} -> From ! {io_reply, ReplyAs, Reply} end
        end).
      with_leader(Reply, Fun) ->
        Leader = group_leader(),
        true = group_leader(start(Reply), self()),
        Result = explain(Fun),
        true = group_leader(Leader, self()),
        Result.
      write(Reply, Term) -> explain(fun() -> io:write(start(Reply), Term) end).
      """

      enotsup = {:error, :enotsup}
      no_translation = {:error, {:no_translation, :unicode, :latin1}}
      unknown = {:error, :"Foo bar"}
      not_atom = {:error, {:foo, 1}}

      calls =
        Enum.flat_map([enotsup, no_translation, unknown, not_atom], fn reply ->
          [
            {:put_chars, [:given, reply]},
            {:put_chars, [:leader, reply]},
            {:nl, [reply]},
            {:write, [reply, :a]}
          ]
        end) ++
          [
            {:put_chars, [:given, enotsup, [:x]]},
            {:format, [:given, enotsup]},
            {:format, [:leader, enotsup]},
            {:format, [:given, no_translation]},
            {:format, [:given, not_atom]}
          ]

      results = assert_runs_as_pausable(source, calls, tmp_dir)

      explained =
        calls
        |> Enum.zip(results)
        |> Map.new()

      text = fn call, key ->
        {:ok, {_reason, _name, _cause, texts}} = explained[call]
        IO.chardata_to_string(texts[key])
      end

      assert text.({:put_chars, [:given, enotsup]}, 1) == "operation not supported (enotsup)"

      assert text.({:put_chars, [:leader, enotsup]}, :general) ==
               "operation not supported (enotsup)"

      assert text.({:put_chars, [:given, enotsup, [:x]]}, 2) ==
               "not valid character data (an iodata term)"

      assert text.({:put_chars, [:given, no_translation]}, 1) ==
               "device failed to transcode string from unicode to latin1"

      assert text.({:put_chars, [:given, unknown]}, :general) == "unknown error: 'Foo bar'"

      assert {:ok, {:no_translation, :put_chars, _cause, _texts}} =
               explained[{:put_chars, [:given, no_translation]}]

      assert {:ok, {:badarg, :put_chars, _cause, texts}} =
               explained[{:put_chars, [:given, not_atom]}]

      assert texts == %{}
    end
  end

  # The device answers put_chars both when formatting fails and when it can't print the text, so the
  # formatter runs io_lib:format/2 again to tell them apart.
  test "explaining format errors of standard_error", %{tmp_dir: tmp_dir} do
    source = """
    -module(standard_output_test_format_error).
    -export([explain/1]).
    explain(Args) ->
      Info = \#{cause => {device, put_chars}, module => erl_stdlib_errors},
      erl_stdlib_errors:format_error(badarg, [{io, format, Args, [{error_info, Info}]}]).
    """

    calls = [
      {:explain, [["~s", [[300]]]]},
      {:explain, [[:standard_error, "~ts", [[0xD800]]]]},
      {:explain, [[:standard_error, "~p", []]]}
    ]

    assert run_beam(compile_erlang(source), calls) == [
             {:ok, %{1 => "failed to format string"}},
             {:ok, %{general: "unknown error: put_chars"}},
             {:ok, %{2 => "wrong number of arguments"}}
           ]

    assert_runs_like_beam(source, calls, tmp_dir, otp_opts())
  end
end
