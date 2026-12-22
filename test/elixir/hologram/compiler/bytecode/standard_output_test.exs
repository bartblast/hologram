defmodule Hologram.Compiler.Bytecode.StandardOutputTest do
  use Hologram.Test.BasicCase, async: true

  import ExUnit.CaptureIO
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # The OTP modules the calls reach, compiled from their BEAM files.
  @otp_modules [
    :epp,
    :erl_features,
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

  # The hand ports of the OTP modules run, as in a build.
  defp otp_opts do
    other_modules =
      for module <- @otp_modules do
        {^module, binary, _file} = :code.get_object_code(module)
        binary
      end

    ported =
      for module <- @otp_modules,
          {name, arity} <- CompiledErlang.hand_ported_functions(module, @erlang_js_dir) do
        {module, name, arity}
      end

    [other_modules: other_modules, ported: ported, setup_js: @printed_js]
  end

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
    assert run_js(binary, calls, tmp_dir, pausable: :all) == expected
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
end
