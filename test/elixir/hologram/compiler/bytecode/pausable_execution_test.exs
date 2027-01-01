defmodule Hologram.Compiler.Bytecode.PausableExecutionTest do
  # Not async, since the pausable execution setting is global.
  use Hologram.Test.BasicCase, async: false
  import Hologram.Compiler.Bytecode

  import Hologram.Test.BytecodeRunner,
    only: [
      compile_erlang: 1,
      frames_js: 1,
      ported_functions_js: 0,
      run_beam: 2,
      run_beam: 3,
      run_js: 4
    ]

  alias Hologram.Commons.PLT
  alias Hologram.Compiler
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions.Receives
  alias Hologram.Compiler.Bytecode.UnsupportedError
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.IR
  alias Hologram.Compiler.PausableFunctions
  alias Hologram.Framework
  alias Hologram.MisuseError
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module10
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module61
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module62
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module63
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module64
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module65
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module82
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module83

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  @module :bytecode_pausable_execution_test

  @source """
  -module(bytecode_pausable_execution_test).
  -export([f/1, g/1]).
  f(Pid) -> Pid ! go, receive X -> lists:reverse(X) end.
  g(X) -> {X}.
  """

  setup do
    Application.put_env(:hologram, :pausable_execution, false)
    on_exit(fn -> Application.delete_env(:hologram, :pausable_execution) end)
  end

  defp enable_pausable_execution do
    Application.put_env(:hologram, :pausable_execution, true)
  end

  defp beam_file do
    @source
    |> compile_erlang()
    |> BeamFile.read()
  end

  # Writes the test module's BEAM file to the dir and puts the dir on the code path.
  defp write_beam(dir) do
    dir
    |> Path.join("#{@module}.beam")
    |> File.write!(compile_erlang(@source))

    path = String.to_charlist(dir)
    true = :code.add_patha(path)
    on_exit(fn -> :code.del_path(path) end)
  end

  # The run_js/4 options of a module that calls hand ports, with every function pausable. The given
  # modules are compiled with it, without their ports.
  defp hand_port_opts(erlang_modules, elixir_modules, extra_opts) do
    other_modules =
      for module <- erlang_modules ++ elixir_modules do
        {^module, binary, _file} = :code.get_object_code(module)
        binary
      end

    erlang_ports =
      for module <- erlang_modules,
          {name, arity} <- CompiledErlang.hand_ported_functions(module, @erlang_js_dir),
          do: {module, name, arity}

    Keyword.merge(
      [
        other_modules: other_modules,
        pausable: :all,
        ported: CallGraph.manually_ported_elixir_mfas() ++ erlang_ports,
        setup_js: ported_functions_js()
      ],
      extra_opts
    )
  end

  # The compiled String.Chars, with the implementations that the tests of the hand ports and the crash
  # reports use.
  # Module10's one waits for a message, and then gives the text or raises.
  defp string_chars_modules do
    [
      String.Chars,
      String.Chars.Atom,
      String.Chars.BitString,
      String.Chars.Integer,
      String.Chars.List,
      Module10,
      String.Chars.impl_for!(%Module10{})
    ]
  end

  describe "families/0" do
    test "leaves out the receive family when pausable execution is off" do
      refute Receives in families()
    end

    test "adds the receive family when pausable execution is on" do
      off_families = families()
      enable_pausable_execution()

      assert families() == [Receives | off_families]
    end
  end

  describe "compile/3" do
    test "raises for a function with a receive when pausable execution is off" do
      beam_file = beam_file()

      assert_raise UnsupportedError, fn -> compile(beam_file) end
    end

    test "compiles a function with a receive when pausable execution is on" do
      enable_pausable_execution()
      js = compile(beam_file())

      assert js =~ ~s'Erlang["send/2"](x0, x1)'
      assert js =~ "Interpreter.receivePeek()"
    end

    test "compiles a pausable function with a receive when pausable execution is on" do
      enable_pausable_execution()
      js = compile(beam_file(), families(), pausable_mfas: MapSet.new([{@module, :f, 1}]))

      assert js =~ "return $.waitForMessage("
      refute js =~ "raiseReceiveWouldWait"
    end
  end

  describe "list_calls/2" do
    test "gives :unsupported for a function with a receive when pausable execution is off" do
      calls = list_calls(beam_file())

      assert calls[{:f, 1}] == :unsupported
      assert calls[{:g, 1}] == MapSet.new()
    end

    test "gives the calls of a function with a receive when pausable execution is on" do
      enable_pausable_execution()
      calls = list_calls(beam_file())

      assert calls[{:f, 1}] == MapSet.new([{:erlang, :send, 2}, {:lists, :reverse, 1}])
      assert calls[{:g, 1}] == MapSet.new()
    end
  end

  describe "list_calls/2, a function that names a server started on demand" do
    setup do
      source = """
      -module(#{@module}).
      -export([operand/0, literal/0, other_server/0, neither/0]).
      operand() -> supervisor:which_children(kernel_sup).
      literal() -> {local, kernel_sup}.
      other_server() -> {local, erl_signal_server}.
      neither() -> {local, kernel_safe_sup}.
      """

      beam_file =
        source
        |> compile_erlang()
        |> BeamFile.read()

      [beam_file: beam_file]
    end

    test "calls the function that starts it when pausable execution is on", %{
      beam_file: beam_file
    } do
      enable_pausable_execution()
      calls = list_calls(beam_file)
      starter = {:hologram_kernel, :start_kernel_sup, 0}

      assert calls[{:operand, 0}] == MapSet.new([starter, {:supervisor, :which_children, 1}])
      assert calls[{:literal, 0}] == MapSet.new([starter])

      assert calls[{:other_server, 0}] ==
               MapSet.new([{:hologram_kernel, :start_erl_signal_server, 0}])

      assert calls[{:neither, 0}] == MapSet.new()
    end

    test "doesn't call the function that starts it when pausable execution is off", %{
      beam_file: beam_file
    } do
      calls = list_calls(beam_file)

      assert calls[{:operand, 0}] == MapSet.new([{:supervisor, :which_children, 1}])
      assert calls[{:literal, 0}] == MapSet.new()
      assert calls[{:other_server, 0}] == MapSet.new()
    end
  end

  describe "list_calls/2, a function that starts a server or holds a child spec" do
    setup do
      source = """
      -module(#{@module}).
      -export([init/1, start_link/0]).
      start_link() -> gen_server:start_link({local, #{@module}}, #{@module}, [], []).
      init(X) -> {ok, {\#{}, [\#{id => my_id, start => {my_child, start_link, [X]}}]}}.
      """

      beam_file =
        source
        |> compile_erlang()
        |> BeamFile.read()

      [beam_file: beam_file]
    end

    test "calls what OTP runs when pausable execution is on", %{beam_file: beam_file} do
      enable_pausable_execution()
      calls = list_calls(beam_file)

      assert calls[{:start_link, 0}] ==
               MapSet.new([{:gen_server, :start_link, 4}, {:otp, @module}])

      assert calls[{:init, 1}] == MapSet.new([{:my_child, :start_link, 1}])
    end

    test "doesn't call what OTP runs when pausable execution is off", %{beam_file: beam_file} do
      calls = list_calls(beam_file)

      assert calls[{:start_link, 0}] == MapSet.new([{:gen_server, :start_link, 4}])
      assert calls[{:init, 1}] == MapSet.new()
    end
  end

  describe "list_calls/2, a function that sets the error handler of its process" do
    setup do
      source = """
      -module(#{@module}).
      -export([f/0]).
      f() -> process_flag(error_handler, my_handler).
      """

      beam_file =
        source
        |> compile_erlang()
        |> BeamFile.read()

      [beam_file: beam_file]
    end

    test "has a sign of the handler when pausable execution is on", %{beam_file: beam_file} do
      enable_pausable_execution()

      assert list_calls(beam_file)[{:f, 0}] ==
               MapSet.new([{:erlang, :process_flag, 2}, {:error_handler, :my_handler}])
    end

    test "has no sign of the handler when pausable execution is off", %{beam_file: beam_file} do
      assert list_calls(beam_file)[{:f, 0}] == MapSet.new([{:erlang, :process_flag, 2}])
    end
  end

  describe "list_calls/2, a call that names the function to run by its module, name and args" do
    setup do
      source = """
      -module(#{@module}).
      -export([agent_start/1, agent_update/2, args/1, proc_lib_spawn/1, proc_lib_start/1]).
      -export([stream/2, supervisor/2, task/1]).
      agent_start(X) -> 'Elixir.Agent':start_link(m, w, [X]).
      agent_update(A, X) -> ['Elixir.Agent':update(A, m, w, [X])].
      args(Args) -> 'Elixir.Task':async(m, w, Args).
      proc_lib_spawn(X) -> proc_lib:spawn(m, w, [X]).
      proc_lib_start(X) -> proc_lib:start_link(m, w, [X], 5000).
      stream(S, L) -> 'Elixir.Task.Supervisor':async_stream(S, L, m, w, []).
      supervisor(S, X) -> 'Elixir.Task.Supervisor':start_child(S, m, w, [X]).
      task(X) -> 'Elixir.Task':async(m, w, [X]).
      """

      beam_file =
        source
        |> compile_erlang()
        |> BeamFile.read()

      [beam_file: beam_file]
    end

    # The arities of the calls of m:w that each function has.
    defp named_arities(beam_file) do
      beam_file
      |> list_calls()
      |> Map.new(fn {{name, _arity}, calls} ->
        {name, for({:m, :w, arity} <- calls, do: arity)}
      end)
      |> Map.reject(fn {_name, arities} -> arities == [] end)
    end

    test "calls the function whether pausable execution is on or off", %{beam_file: beam_file} do
      expected = %{
        agent_start: [1],
        agent_update: [2],
        proc_lib_spawn: [1],
        proc_lib_start: [1],
        stream: [1],
        supervisor: [1],
        task: [1]
      }

      assert named_arities(beam_file) == expected

      enable_pausable_execution()
      assert named_arities(beam_file) == expected
    end
  end

  describe "CallGraph" do
    @posix_edge {{:io, :execute_request, 3}, {:erl_posix_msg, :message, 1}}

    defp has_posix_edge?(call_graph) do
      {source, target} = @posix_edge
      CallGraph.has_edge?(call_graph, source, target)
    end

    test "add_non_discoverable_edges/1 adds the edge to erl_posix_msg only when pausable execution is on" do
      off_call_graph = CallGraph.start()
      CallGraph.add_non_discoverable_edges(off_call_graph)

      enable_pausable_execution()
      on_call_graph = CallGraph.start()
      CallGraph.add_non_discoverable_edges(on_call_graph)

      refute has_posix_edge?(off_call_graph)
      assert has_posix_edge?(on_call_graph)
    end

    test "build_beam_module/4 adds the edges to the servers and the children a function starts only when pausable execution is on" do
      expected_edges = [
        {{Module62, :init, 1}, CallGraph.otp_vertex(Module61)},
        {{Module62, :init, 1}, {Module64, :start, 2}},
        {{Module65, :my_fun_1, 1}, CallGraph.otp_vertex(Module63)},
        {{Module65, :my_fun_1, 1}, {Module64, :start, 2}},
        {{Module82, :start_link, 1}, CallGraph.otp_vertex(:my_server)},
        {{Module82, :switch_server, 1}, CallGraph.otp_vertex(:my_other_server)},
        {{Module83, :start_link, 1}, CallGraph.server_vertex(Module83)}
      ]

      build_edges = fn ->
        module_info_plt = PLT.start()
        call_graph = CallGraph.start(module_info_plt: module_info_plt)

        for module <- [Module62, Module65, Module82, Module83] do
          info = CompiledErlang.info(module, @erlang_js_dir)
          CallGraph.build_beam_module(call_graph, module, info, IR.for_module(module))
        end

        CallGraph.edges(call_graph)
      end

      off_edges = build_edges.()
      assert {{Module82, :start_link, 1}, {GenServer, :start_link, 2}} in off_edges
      assert expected_edges -- off_edges == expected_edges

      enable_pausable_execution()
      assert expected_edges -- build_edges.() == []
    end

    test "start/1 takes the setting" do
      refute CallGraph.start().pausable_execution?

      enable_pausable_execution()
      assert CallGraph.start().pausable_execution?
    end
  end

  describe "CompiledErlang" do
    @describetag :tmp_dir

    setup %{tmp_dir: tmp_dir} do
      write_beam(tmp_dir)
    end

    test "digest/4 changes with the setting", %{tmp_dir: tmp_dir} do
      off_digest = CompiledErlang.digest(@module, [], tmp_dir)
      enable_pausable_execution()
      on_digest = CompiledErlang.digest(@module, [], tmp_dir)

      assert is_binary(off_digest)
      assert is_binary(on_digest)
      assert on_digest != off_digest
    end

    test "info/2 compiles a function with a receive only when pausable execution is on", %{
      tmp_dir: tmp_dir
    } do
      off_info = CompiledErlang.info(@module, tmp_dir)
      enable_pausable_execution()
      on_info = CompiledErlang.info(@module, tmp_dir)

      assert off_info.skipped == MapSet.new(f: 1)
      refute CompiledErlang.compiled?(off_info, {:f, 1})

      assert on_info.skipped == MapSet.new()
      assert CompiledErlang.compiled?(on_info, {:f, 1})
    end

    test "info/2 compiles erlang:hibernate/0 only when pausable execution is on", %{
      tmp_dir: tmp_dir
    } do
      off_info = CompiledErlang.info(:erlang, tmp_dir)
      enable_pausable_execution()
      on_info = CompiledErlang.info(:erlang, tmp_dir)

      assert {:hibernate, 0} in off_info.skipped
      refute CompiledErlang.compiled?(off_info, {:hibernate, 0})

      refute {:hibernate, 0} in on_info.skipped
      assert on_info.compiled[{:hibernate, 0}] == MapSet.new()
      assert on_info.pause_targets[{:hibernate, 0}] == :pauses
    end
  end

  describe "Framework" do
    # The build takes seconds, and far longer on a busy machine.
    @tag timeout: 300_000
    test "erlang_funs_availability/1 with pausable execution on" do
      enable_pausable_execution()

      mfas =
        @erlang_js_dir
        |> Framework.erlang_funs_availability()
        |> Map.keys()

      assert Enum.filter(mfas, &CallGraph.otp_vertex?/1) == []

      # Only prim_tty names this module, in a call that adds it as a handler to a gen_event.
      assert {:prim_tty_sighandler, :handle_event, 2} in mfas
    end

    # With pausable execution on, the bytecode compiler refuses none of the functions, so the rules
    # show only without it. One test, as each call builds the call graph.
    @tag timeout: 300_000
    test "elixir_stdlib_refused_deps/0 with pausable execution off" do
      result = Framework.elixir_stdlib_refused_deps()

      # A refused function depends on itself, and so does a function that calls it.
      assert result[{Task, :shutdown, 2}] == [{Task, :shutdown, 2}]
      assert {Task, :yield_receive, 3} in result[{Task, :yield, 2}]

      refute Map.has_key?(result, {Kernel, :hd, 1})

      # The bytecode compiler skips a hand-ported function too, but it runs on the client.
      assert {Task, :await, 1} in CallGraph.manually_ported_elixir_mfas()
      refute Map.has_key?(result, {Task, :await, 1})

      # What a protocol can dispatch to counts: the implementation of Enumerable for
      # GenEvent.Stream uses receive.
      assert {Enumerable.GenEvent.Stream, :next, 2} in result[{Enum, :map, 2}]
    end
  end

  # The hand port of io:execute_request/3 can't wait for the reply of a process, so it's used only
  # without pausable execution.
  describe "io:execute_request/3" do
    @execute_request {:io, :execute_request, 3}

    # The page script that holds the function, and the functions of :io that can pause.
    defp build_io do
      plt = PLT.start(items: [{:io, CompiledErlang.info(:io, @erlang_js_dir)}])
      pausable_mfas = PausableFunctions.list(plt)

      mfa_sets = %{
        pausable_mfas: pausable_mfas,
        server_only_mfas: MapSet.new(CallGraph.server_only_mfas())
      }

      js =
        Compiler.build_page_js([@execute_request], PLT.start(), mfa_sets,
          erlang_info_plt: plt,
          js_dir: Path.dirname(@erlang_js_dir)
        )

      {js, pausable_mfas}
    end

    test "is ported when pausable execution is off" do
      info = CompiledErlang.info(:io, @erlang_js_dir)
      {js, pausable_mfas} = build_io()

      assert {:execute_request, 3} in CompiledErlang.hand_ported_functions(:io, @erlang_js_dir)
      assert {:execute_request, 3} in info.skipped
      refute CompiledErlang.compiled?(info, {:execute_request, 3})

      refute @execute_request in pausable_mfas
      assert js =~ "ERTS.standardDevices.request("
      refute js =~ ~s'definePausableFunction(m, "execute_request", 3,'
    end

    test "is compiled when pausable execution is on" do
      off_ports = CompiledErlang.hand_ported_functions(:io, @erlang_js_dir)
      enable_pausable_execution()
      on_ports = CompiledErlang.hand_ported_functions(:io, @erlang_js_dir)

      info = CompiledErlang.info(:io, @erlang_js_dir)
      {js, pausable_mfas} = build_io()

      assert MapSet.difference(off_ports, on_ports) == MapSet.new(execute_request: 3)
      refute {:execute_request, 3} in info.skipped
      assert CompiledErlang.compiled?(info, {:execute_request, 3})
      assert info.pause_targets[{:execute_request, 3}] == :pauses

      callers = [format: 3, nl: 1, put_chars: 2, requests: 2, write: 2]

      for {name, arity} <- [{:execute_request, 3} | callers] do
        assert {:io, name, arity} in pausable_mfas
      end

      assert js =~ ~s'definePausableFunction(m, "execute_request", 3,'
      refute js =~ "ERTS.standardDevices.request("
    end
  end

  describe "a callback of a hand port that waits for a message" do
    @describetag :tmp_dir

    @callbacks_module :pausable_execution_test_callbacks

    # Each function takes what calls the port, and calls something after it where it can, so a value
    # the caller keeps is there after the wait. The callbacks get their message from another process.
    @callbacks_source """
    -module(pausable_execution_test_callbacks).
    -export([replace/4, format/2, format_error/1, format_error/2, frames/1, inspect_atom/2, io_lib_format/2, normalize/3, trace/1]).

    replace(direct, S, P, X) -> R = 'Elixir.String':replace(S, P, waits(X)), {R, S, X};
    replace(tail, S, P, X) -> 'Elixir.String':replace(S, P, waits(X));
    replace(apply, S, P, X) -> R = apply(id('Elixir.String'), replace, [S, P, waits(X)]), {R, S, X};
    replace(apply_tail, S, P, X) -> apply(id('Elixir.String'), replace, [S, P, waits(X)]);
    replace(capture, S, P, X) -> F = id(fun 'Elixir.String':replace/3), R = F(S, P, waits(X)), {R, S, X};
    replace(capture_tail, S, P, X) -> F = id(fun 'Elixir.String':replace/3), F(S, P, waits(X));
    replace(caught, S, P, X) ->
      try 'Elixir.String':replace(S, P, fun(_) -> wait(X), error(X) end)
      catch error:E -> {caught, E, S}
      end;
    replace(plain, S, P, X) -> R = 'Elixir.String':replace(S, P, X), {R, S};
    replace(plain_tail, S, P, X) -> 'Elixir.String':replace(S, P, X).

    format(direct, X) -> R = file:format_error(X), {R, X};
    format(tail, X) -> file:format_error(X);
    format(apply, X) -> R = apply(id(file), format_error, [X]), {R, X};
    format(apply_tail, X) -> apply(id(file), format_error, [X]);
    format(capture, X) -> F = id(fun file:format_error/1), R = F(X), {R, X};
    format(capture_tail, X) -> F = id(fun file:format_error/1), F(X);
    format(caught, X) -> try file:format_error(X) catch C:E -> {caught, C, E, X} end.

    format_error({text, X}) -> wait(X);
    format_error({raise, X}) -> error(wait(X)).

    inspect_atom(direct, X) -> R = 'Elixir.Macro':inspect_atom(literal, 'a b', escape(X)), {R, X};
    inspect_atom(tail, X) -> 'Elixir.Macro':inspect_atom(literal, 'a b', escape(X));
    inspect_atom(apply, X) -> R = apply(id('Elixir.Macro'), inspect_atom, [key, 'a b', escape(X)]), {R, X};
    inspect_atom(apply_tail, X) -> apply(id('Elixir.Macro'), inspect_atom, [key, 'a b', escape(X)]);
    inspect_atom(capture, X) -> F = id(fun 'Elixir.Macro':inspect_atom/3), R = F(remote_call, 'a b', escape(X)), {R, X};
    inspect_atom(capture_tail, X) -> F = id(fun 'Elixir.Macro':inspect_atom/3), F(remote_call, 'a b', escape(X));
    inspect_atom(caught, X) ->
      try 'Elixir.Macro':inspect_atom(literal, 'a b', escape(X)) of R -> {R, X}
      catch C:E -> {caught, C, E, X}
      end.

    escape({not_a_function, X}) -> [{escape, X}];
    escape(X) -> [{escape, fun(Name, Char) -> outcome(X, [Name, Char]) end}].

    normalize(direct, Reason, X) -> R = 'Elixir.ErlangError':normalize(Reason, stack(X)), {R, X};
    normalize(tail, Reason, X) -> 'Elixir.ErlangError':normalize(Reason, stack(X));
    normalize(apply, Reason, X) -> R = apply(id('Elixir.ErlangError'), normalize, [Reason, stack(X)]), {R, X};
    normalize(apply_tail, Reason, X) -> apply(id('Elixir.ErlangError'), normalize, [Reason, stack(X)]);
    normalize(capture, Reason, X) -> F = id(fun 'Elixir.ErlangError':normalize/2), R = F(Reason, stack(X)), {R, X};
    normalize(capture_tail, Reason, X) -> F = id(fun 'Elixir.ErlangError':normalize/2), F(Reason, stack(X));
    normalize(caught, Reason, X) ->
      try 'Elixir.ErlangError':normalize(Reason, stack(X)) of R -> {R, X}
      catch C:E -> {caught, C, E, X}
      end.

    stack(X) -> [{my_module, my_fun, [1, 2], opts(X)}].

    opts({map, X}) -> maps:from_list(opts(X));
    opts({improper, X}) -> opts(X) ++ 5;
    opts(X) -> [{error_info, \#{module => pausable_execution_test_callbacks, cause => X}}].

    format_error(_Reason, [{_, _, _, [{error_info, \#{cause := X}}]} | _]) ->
      outcome(X, \#{2 => <<"two">>}).

    outcome(value, Value) -> wait(Value);
    outcome(throws, _) -> throw(wait(oops));
    outcome(throws_now, _) -> throw(oops);
    outcome(bad_reason, _) -> wait(\#{1 => <<"one">>, reason => not_text});
    outcome(bad_reason_now, _) -> \#{1 => <<"one">>, reason => not_text};
    outcome({value, Value}, _) -> wait(Value);
    outcome({Class, Reason}, _) -> erlang:raise(Class, wait(Reason), []).

    io_lib_format(direct, Order) -> R = io_lib:format("~Kp", [order(Order), \#{1 => 1, 2 => 2}]), {lists:flatten(R), Order};
    io_lib_format(tail, Order) -> io_lib:format("~Kp", [order(Order), \#{1 => 1, 2 => 2}]).

    order(up) -> fun(A, B) -> wait(A =< B) end;
    order(down) -> fun(A, B) -> wait(A >= B) end.

    waits(X) -> fun(Match) -> <<Match/binary, (wait(X))/binary>> end.

    wait(X) ->
      Parent = self(),
      Ref = make_ref(),
      spawn(fun() -> erlang:yield(), Parent ! {Ref, X} end),
      receive {Ref, Y} -> Y end.

    id(X) -> X.

    frames(Kind) ->
      put(kind, Kind),
      R = frames_of(Kind),
      {R, bytecode_runner_js:frames()}.

    frames_of(replace) -> R = 'Elixir.String':replace(<<"ab">>, <<"b">>, waits(<<"x">>)), {R};
    frames_of(replace_tail) -> 'Elixir.String':replace(<<"ab">>, <<"b">>, waits(<<"x">>));
    frames_of(format) -> R = file:format_error({1, pausable_execution_test_callbacks, {text, "x"}}), {R};
    frames_of(format_tail) -> file:format_error({1, pausable_execution_test_callbacks, {text, "x"}});
    frames_of(inspect_atom) -> R = 'Elixir.Macro':inspect_atom(literal, 'a b', escape({value, <<"x">>})), {R};
    frames_of(inspect_atom_tail) -> 'Elixir.Macro':inspect_atom(literal, 'a b', escape({value, <<"x">>}));
    frames_of(normalize) -> R = 'Elixir.ErlangError':normalize(badarg, stack(value)), {R};
    frames_of(normalize_tail) -> 'Elixir.ErlangError':normalize(badarg, stack(value)).

    trace(Kind) ->
      try traced(Kind)
      catch _:_:St ->
        [{M, F, arity(A)} || {M, F, A, _} <- St, lists:member(M, ['Elixir.ErlangError', 'Elixir.Keyword', 'Elixir.Macro', 'Elixir.String', file, pausable_execution_test_callbacks])]
      end.

    arity(Args) when is_list(Args) -> length(Args);
    arity(Arity) -> Arity.

    traced(Kind) -> R = traced_in(Kind), {R}.

    traced_in({normalize, X}) -> R = 'Elixir.ErlangError':normalize(badarg, stack(X)), {R};
    traced_in({plain_normalize, X}) ->
      R = bytecode_runner_js:call_plain(fun() -> Y = 'Elixir.ErlangError':normalize(badarg, stack(X)), {Y} end),
      {R};
    traced_in(replace) -> R = 'Elixir.String':replace(<<"ab">>, <<"b">>, raises()), {R};
    traced_in(replace_tail) -> 'Elixir.String':replace(<<"ab">>, <<"b">>, raises());
    traced_in(replace_apply_tail) -> apply(id('Elixir.String'), replace, [<<"ab">>, <<"b">>, raises()]);
    traced_in(format) -> R = file:format_error({1, pausable_execution_test_callbacks, {raise, oops}}), {R};
    traced_in(format_tail) -> file:format_error({1, pausable_execution_test_callbacks, {raise, oops}});
    traced_in(format_apply_tail) -> apply(id(file), format_error, [{1, pausable_execution_test_callbacks, {raise, oops}}]);
    traced_in(inspect_atom) -> R = 'Elixir.Macro':inspect_atom(literal, 'a b', escape(throws)), {R};
    traced_in(inspect_atom_tail) -> 'Elixir.Macro':inspect_atom(literal, 'a b', escape(throws));
    traced_in(inspect_atom_apply_tail) -> apply(id('Elixir.Macro'), inspect_atom, [literal, 'a b', escape(throws)]);
    traced_in(normalize) -> R = 'Elixir.ErlangError':normalize(badarg, stack(throws)), {R};
    traced_in(normalize_tail) -> 'Elixir.ErlangError':normalize(badarg, stack(throws));
    traced_in(normalize_apply_tail) -> apply(id('Elixir.ErlangError'), normalize, [badarg, stack(throws)]).

    raises() -> fun(_) -> error(wait(oops)) end.
    """

    @forms [:direct, :tail, :apply, :apply_tail, :capture, :capture_tail]

    defp callbacks_opts(extra_opts) do
      hand_port_opts(
        [:erl_posix_msg, :erlang, :file, :lists, :unicode, :unicode_util],
        [Enum, Keyword, Regex, String],
        extra_opts
      )
    end

    defp assert_waits_like_beam(calls, tmp_dir) do
      binary = compile_erlang(@callbacks_source)
      expected = run_beam(binary, calls)

      for stacktraces? <- [false, true] do
        assert run_js(binary, calls, tmp_dir, callbacks_opts(stacktraces: stacktraces?)) ==
                 expected
      end

      expected
    end

    test "String.replace/3", %{tmp_dir: tmp_dir} do
      calls =
        for form <- @forms, pattern <- ["b", "", ["b", "c"]] do
          {:replace, [form, "abcb", pattern, "x"]}
        end

      expected = assert_waits_like_beam(calls, tmp_dir)

      assert hd(expected) == {:ok, {"abxcbx", "abcb", "x"}}
    end

    test "String.replace/3, when the callback raises", %{tmp_dir: tmp_dir} do
      assert assert_waits_like_beam([replace: [:caught, "abc", "b", :oops]], tmp_dir) == [
               {:ok, {:caught, :oops, "abc"}}
             ]
    end

    test "String.replace/3 without a callback", %{tmp_dir: tmp_dir} do
      calls =
        for form <- [:plain, :plain_tail],
            {subject, pattern} <- [{"abc", "b"}, {"abc", ["b", "c"]}, {:abc, "b"}],
            do: {:replace, [form, subject, pattern, "x"]}

      assert_waits_like_beam(calls, tmp_dir)
    end

    test ":file.format_error/1", %{tmp_dir: tmp_dir} do
      calls = for form <- @forms, do: {:format, [form, {1, @callbacks_module, {:text, ~c"x"}}]}
      expected = assert_waits_like_beam(calls, tmp_dir)

      assert Enum.at(expected, 1) == {:ok, [~c"1", ?:, ?\s, ~c"x"]}
    end

    test ":file.format_error/1, when the callback raises or gives no text", %{tmp_dir: tmp_dir} do
      calls = [
        format: [:caught, {1, @callbacks_module, {:raise, :oops}}],
        format: [:caught, {1, @callbacks_module, {:text, 5}}],
        format: [:caught, {1, @callbacks_module, {:text, :atom}}],
        format: [:caught, {1, :no_such_module, 2}],
        format: [:caught, {1, 2, 3}]
      ]

      assert_waits_like_beam(calls, tmp_dir)
    end

    test ":file.format_error/1 without a callback", %{tmp_dir: tmp_dir} do
      reasons = [:enoent, :badarg, {1, 2}, {1, :file, :undefined_script}, {1, :file, :enoent}]
      calls = for form <- [:direct, :tail], reason <- reasons, do: {:format, [form, reason]}

      assert_waits_like_beam(calls, tmp_dir)
    end

    # The ports of the runtime are in the runner, so only what they call is compiled with the module.
    defp elixir_port_opts(extra_opts) do
      hand_port_opts([:erlang, :lists, :unicode], string_chars_modules(), extra_opts)
    end

    defp assert_elixir_port_waits_like_beam(calls, tmp_dir) do
      binary = compile_erlang(@callbacks_source)
      expected = run_beam(binary, calls)

      for stacktraces? <- [false, true] do
        assert run_js(binary, calls, tmp_dir, elixir_port_opts(stacktraces: stacktraces?)) ==
                 expected
      end

      expected
    end

    test "Macro.inspect_atom/3", %{tmp_dir: tmp_dir} do
      calls = for form <- @forms, do: {:inspect_atom, [form, {:value, "x"}]}
      expected = assert_elixir_port_waits_like_beam(calls, tmp_dir)

      assert hd(expected) == {:ok, {~s':"x"', {:value, "x"}}}
    end

    test "Macro.inspect_atom/3, when the callback raises, throws, exits, gives no text or isn't one",
         %{tmp_dir: tmp_dir} do
      calls =
        for outcome <- [
              error: :oops,
              throw: :oops,
              exit: :oops,
              value: :not_text,
              not_a_function: :abc
            ],
            do: {:inspect_atom, [:caught, outcome]}

      assert [{:ok, {:caught, :error, :oops, _outcome}} | _rest] =
               assert_elixir_port_waits_like_beam(calls, tmp_dir)
    end

    test "ErlangError.normalize/2", %{tmp_dir: tmp_dir} do
      calls =
        for form <- @forms, reason <- [:badarg, :system_limit, :my_reason] do
          {:normalize, [form, reason, :value]}
        end

      expected = assert_elixir_port_waits_like_beam(calls, tmp_dir)

      assert {:ok, {%ArgumentError{message: message}, :value}} = hd(expected)
      assert message =~ "2nd argument: two"
    end

    test "ErlangError.normalize/2, when the formatter raises, throws, exits or gives no map", %{
      tmp_dir: tmp_dir
    } do
      calls =
        for outcome <- [error: :oops, throw: :oops, exit: :oops, value: [1]],
            reason <- [:badarg, :my_reason] do
          {:normalize, [:caught, reason, outcome]}
        end

      expected = assert_elixir_port_waits_like_beam(calls, tmp_dir)

      assert {:ok, {%ArgumentError{message: "argument error"}, {:error, :oops}}} = hd(expected)
      assert {:ok, {:caught, :throw, :oops, _outcome}} = Enum.at(expected, 2)
    end

    # A compiled function, so the function that orders the keys can wait in it.
    test ":io_lib.format/2 with a function for ~K", %{tmp_dir: tmp_dir} do
      calls =
        for form <- [:direct, :tail], order <- [:up, :down], do: {:io_lib_format, [form, order]}

      binary = compile_erlang(@callbacks_source)
      expected = run_beam(binary, calls)

      assert Enum.take(expected, 2) == [
               {:ok, {~c"\#{1 => 1,2 => 2}", :up}},
               {:ok, {~c"\#{2 => 2,1 => 1}", :down}}
             ]

      erlang_modules = [
        :epp,
        :erlang,
        :io_lib,
        :io_lib_format,
        :io_lib_pretty,
        :lists,
        :maps,
        :string,
        :unicode,
        :unicode_util
      ]

      for stacktraces? <- [false, true] do
        opts = hand_port_opts(erlang_modules, [], stacktraces: stacktraces?)
        assert run_js(binary, calls, tmp_dir, opts) == expected
      end
    end

    test "the stacktrace of an error of the callback", %{tmp_dir: tmp_dir} do
      kinds = [
        :replace,
        :replace_tail,
        :replace_apply_tail,
        :format,
        :format_tail,
        :format_apply_tail
      ]

      binary = compile_erlang(@callbacks_source)
      calls = for kind <- kinds, do: {:trace, [kind]}
      expected = run_beam(binary, calls)

      assert {:ok, trace} = Enum.at(expected, 4)
      assert {:file, :format_error, 1} in trace
      refute {@callbacks_module, :traced_in, 1} in trace

      assert run_js(binary, calls, tmp_dir, callbacks_opts(stacktraces: true)) == expected
    end

    test "the stacktrace of a throw of the callback, in the ports of Elixir modules",
         %{tmp_dir: tmp_dir} do
      kinds = [
        :inspect_atom,
        :inspect_atom_tail,
        :inspect_atom_apply_tail,
        :normalize,
        :normalize_tail,
        :normalize_apply_tail
      ]

      binary = compile_erlang(@callbacks_source)
      calls = for kind <- kinds, do: {:trace, [kind]}
      expected = run_beam(binary, calls)

      assert {:ok, trace} = Enum.at(expected, 4)
      assert {ErlangError, :normalize, 2} in trace
      refute {@callbacks_module, :traced_in, 1} in trace

      assert run_js(binary, calls, tmp_dir, elixir_port_opts(stacktraces: true)) == expected
    end

    # A plain call is one that code which can't wait makes. Only the runner has a function for that.
    test "the stacktrace of an error in ErlangError.normalize/2, in a plain call too",
         %{tmp_dir: tmp_dir} do
      causes = [
        :bad_reason,
        :throws_now,
        {:improper, :throws_now},
        {:map, :throws_now}
      ]

      binary = compile_erlang(@callbacks_source)
      expected = run_beam(binary, for(cause <- causes, do: {:trace, [{:normalize, cause}]}))

      assert [
               [{ErlangError, :normalize, 2} | _rest_1],
               [
                 {@callbacks_module, :outcome, 2},
                 {ErlangError, :error_info, 3},
                 {ErlangError, :normalize, 2} | _rest_2
               ],
               [
                 {Keyword, :delete_key, 2},
                 {Keyword, :put, 3},
                 {ErlangError, :error_info, 3},
                 {ErlangError, :normalize, 2} | _rest_3
               ],
               [
                 {Keyword, :put, 3},
                 {ErlangError, :error_info, 3},
                 {ErlangError, :normalize, 2} | _rest_4
               ]
             ] = for({:ok, trace} <- expected, do: trace)

      setup_js = ported_functions_js() <> call_plain_js()
      opts = elixir_port_opts(setup_js: setup_js, stacktraces: true)

      calls = for cause <- causes, do: {:trace, [{:normalize, cause}]}
      assert run_js(binary, calls, tmp_dir, opts) == expected

      plain_causes = [:bad_reason_now | tl(causes)]
      plain_calls = for cause <- plain_causes, do: {:trace, [{:plain_normalize, cause}]}
      plain_results = run_js(binary, plain_calls, tmp_dir, opts)

      assert Enum.map(plain_results, &port_frames/1) == Enum.map(expected, &port_frames/1)
    end

    # The frames down to the port's own.
    defp port_frames({:ok, trace}) do
      own_index = Enum.find_index(trace, &(&1 == {ErlangError, :normalize, 2}))
      Enum.take(trace, own_index + 1)
    end

    defp call_plain_js do
      """
      Interpreter.defineErlangFunction("bytecode_runner_js", "call_plain", 1, (fun) =>
        Interpreter.callAnonymousFunctionSync(fun, [], "call_plain"),
      );
      """
    end

    # The frames of the module after the call: one the port's block forgot to take away would be
    # there too, and one it took away by mistake would be missing.
    test "the call stack is as before after the call", %{tmp_dir: tmp_dir} do
      calls = for kind <- [:replace, :replace_tail, :format, :format_tail], do: {:frames, [kind]}

      setup_js = ported_functions_js() <> frames_js(@callbacks_module)
      opts = callbacks_opts(setup_js: setup_js, stacktraces: true)

      results = run_js(compile_erlang(@callbacks_source), calls, tmp_dir, opts)

      for result <- results do
        assert {:ok, {_result, [frames: _line]}} = result
      end
    end

    test "the call stack is as before after the call, in the ports of Elixir modules",
         %{tmp_dir: tmp_dir} do
      calls =
        for kind <- [:inspect_atom, :inspect_atom_tail, :normalize, :normalize_tail],
            do: {:frames, [kind]}

      setup_js = ported_functions_js() <> frames_js(@callbacks_module)
      opts = elixir_port_opts(setup_js: setup_js, stacktraces: true)

      results = run_js(compile_erlang(@callbacks_source), calls, tmp_dir, opts)

      for result <- results do
        assert {:ok, {_result, [frames: _line]}} = result
      end
    end
  end

  describe "a hand port that waits for a promise" do
    @describetag :tmp_dir

    @waiting_ports_module :pausable_execution_test_waiting_ports
    @waiting_ports_js_module :pausable_execution_test_waiting_ports_js

    # own_port/1 is a hand port of the module's own, and the ports of the _js module have no compiled
    # version at all. Each gives {read, X} after X milliseconds, or raises X when it's an atom.
    # For the atom now it raises badarg, before it returns a promise.
    @waiting_ports_source """
    -module(pausable_execution_test_waiting_ports).
    -export([frames/1, own_port/1, read/2, started/0, trace/1, two/0]).

    read(external, X) -> R = pausable_execution_test_waiting_ports_js:port(X), {R, X};
    read(external_tail, X) -> pausable_execution_test_waiting_ports_js:port(X);
    read(local, X) -> R = own_port(X), {R, X};
    read(local_tail, X) -> own_port(X);
    read(apply, X) -> R = apply(id(pausable_execution_test_waiting_ports_js), port, [X]), {R, X};
    read(apply_tail, X) -> apply(id(pausable_execution_test_waiting_ports_js), port, [X]);
    read(capture, X) -> F = id(fun pausable_execution_test_waiting_ports_js:port/1), R = F(X), {R, X};
    read(capture_tail, X) -> F = id(fun pausable_execution_test_waiting_ports_js:port/1), F(X);
    read(local_capture, X) -> F = id(fun own_port/1), R = F(X), {R, X};
    read(local_capture_tail, X) -> F = id(fun own_port/1), F(X);
    read(caught, X) ->
      try pausable_execution_test_waiting_ports_js:port(X)
      catch C:E -> {caught, C, E, X}
      end;
    read(called_by_js, X) ->
      F = fun(Y) -> pausable_execution_test_waiting_ports_js:port(Y) end,
      pausable_execution_test_waiting_ports_js:call(F, X).

    started() -> pausable_execution_test_waiting_ports_js:started().

    trace(Kind) ->
      try read(Kind, now)
      catch error:badarg:St ->
        [{M, F, A} || {M, F, A, _} <- St, M =/= bytecode_runner_js]
      end.

    two() ->
      Parent = self(),
      [spawn(fun() -> Parent ! {done, own_port(X)} end) || X <- [50, 1]],
      First = receive {done, A} -> A end,
      Second = receive {done, B} -> B end,
      [First, Second].

    frames(Kind) ->
      R = read(Kind, 1),
      {R, bytecode_runner_js:frames()}.

    own_port(X) -> {compiled, X}.

    id(X) -> X.
    """

    @waiting_port_forms [
      :external,
      :external_tail,
      :local,
      :local_tail,
      :apply,
      :apply_tail,
      :capture,
      :capture_tail,
      :local_capture,
      :local_capture_tail
    ]

    defp waiting_ports_opts(extra_opts) do
      own_port = {@waiting_ports_module, :own_port, 1}

      setup_js = """
      let started = 0;

      const readAfter = async (delay, x) => {
        await new Promise((resolve) => setTimeout(resolve, delay));

        if (Type.isAtom(x)) {
          throw new HologramBoxedError(x);
        }

        return Type.tuple([Type.atom("read"), x]);
      };

      const port = (x) => {
        started++;

        if (!Type.isAtom(x)) {
          return readAfter(Number(Type.integerToBigInt(x)), x);
        }

        if (Type.atomToString(x) === "now") {
          Interpreter.raiseBifError("badarg", "#{@waiting_ports_js_module}", "port", [x]);
        }

        return readAfter(1, x);
      };

      Interpreter.defineWaitingPort("#{@waiting_ports_module}", "own_port", 1, port);
      Interpreter.defineWaitingPort("#{@waiting_ports_js_module}", "port", 1, port);
      Interpreter.defineErlangFunction("#{@waiting_ports_js_module}", "call", 2, (fun, x) => Interpreter.callAnonymousFunction(fun, [x]));
      Interpreter.defineErlangFunction("#{@waiting_ports_js_module}", "started", 0, () => Type.integer(started));
      """

      Keyword.merge(
        [
          pausable: :listed,
          ported: [
            own_port,
            {:bytecode_runner_js, :frames, 0},
            {@waiting_ports_js_module, :call, 2},
            {@waiting_ports_js_module, :started, 0}
          ],
          setup_js: setup_js,
          waiting_ports: [own_port, {@waiting_ports_js_module, :port, 1}]
        ],
        extra_opts
      )
    end

    test "gives the caller the promise's term", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@waiting_ports_source)
      calls = for form <- @waiting_port_forms, do: {:read, [form, 1]}

      expected =
        for form <- @waiting_port_forms do
          if form in [
               :external_tail,
               :local_tail,
               :apply_tail,
               :capture_tail,
               :local_capture_tail
             ],
             do: {:ok, {:read, 1}},
             else: {:ok, {{:read, 1}, 1}}
        end

      for stacktraces? <- [false, true] do
        assert run_js(binary, calls, tmp_dir, waiting_ports_opts(stacktraces: stacktraces?)) ==
                 expected
      end
    end

    test "raises the error of a rejected promise in the caller", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@waiting_ports_source)
      calls = for form <- [:caught | @waiting_port_forms], do: {:read, [form, :oops]}

      assert run_js(binary, calls, tmp_dir, waiting_ports_opts([])) == [
               {:ok, {:caught, :error, :oops, :oops}}
               | List.duplicate({:error, :error, :oops}, length(@waiting_port_forms))
             ]
    end

    test "raises an error the port raises before it returns a promise", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@waiting_ports_source)
      calls = for form <- [:caught | @waiting_port_forms], do: {:read, [form, :now]}

      assert run_js(binary, calls, tmp_dir, waiting_ports_opts([])) == [
               {:ok, {:caught, :error, :badarg, :now}}
               | List.duplicate({:error, :error, :badarg}, length(@waiting_port_forms))
             ]
    end

    test "gives the stacktrace of an error the port raises before it returns a promise", %{
      tmp_dir: tmp_dir
    } do
      binary = compile_erlang(@waiting_ports_source)
      calls = for form <- [:external, :external_tail], do: {:trace, [form]}

      assert run_js(binary, calls, tmp_dir, waiting_ports_opts(stacktraces: true)) == [
               {:ok,
                [
                  {@waiting_ports_js_module, :port, [:now]},
                  {@waiting_ports_module, :read, 2},
                  {@waiting_ports_module, :trace, 1}
                ]},
               {:ok,
                [
                  {@waiting_ports_js_module, :port, [:now]},
                  {@waiting_ports_module, :trace, 1}
                ]}
             ]
    end

    test "lets other processes run", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@waiting_ports_source)

      assert run_js(binary, [two: []], tmp_dir, waiting_ports_opts([])) == [
               {:ok, [{:read, 1}, {:read, 50}]}
             ]
    end

    test "leaves the call stack as before the call", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@waiting_ports_source)
      calls = for form <- @waiting_port_forms, do: {:frames, [form]}
      base_opts = waiting_ports_opts([])

      opts =
        waiting_ports_opts(
          setup_js: base_opts[:setup_js] <> frames_js(@waiting_ports_module),
          stacktraces: true
        )

      for result <- run_js(binary, calls, tmp_dir, opts) do
        assert {:ok, {_result, [frames: _line]}} = result
      end
    end

    test "raises before the port runs in a function JS code calls", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@waiting_ports_source)

      assert [{:error, :error, %MisuseError{message: message}}, {:ok, 0}] =
               run_js(
                 binary,
                 [read: [:called_by_js, 1], started: []],
                 tmp_dir,
                 waiting_ports_opts([])
               )

      assert message =~ "can't wait for :#{@waiting_ports_js_module}.port/1 here"
    end

    test "raises before the port runs in plain functions", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@waiting_ports_source)
      calls = Enum.flat_map(@waiting_port_forms, &[read: [&1, 1], started: []])
      results = run_js(binary, calls, tmp_dir, waiting_ports_opts(pausable: nil))

      for {form, [read, started]} <- Enum.zip(@waiting_port_forms, Enum.chunk_every(results, 2)) do
        port =
          if form in [:local, :local_tail, :local_capture, :local_capture_tail] do
            ":#{@waiting_ports_module}.own_port/1"
          else
            ":#{@waiting_ports_js_module}.port/1"
          end

        assert {:error, :error, %MisuseError{message: message}} = read
        assert message =~ "can't wait for #{port} here"
        assert started == {:ok, 0}
      end
    end
  end

  describe "a hand port that can ask another slot" do
    @describetag :tmp_dir

    # The port answers now itself, with {here, now}. For any other term it asks, which here gives
    # {answer, X} after a turn of the event loop, or raises oops for the atom oops.
    defp asking_ports_opts(extra_opts) do
      setup_js = """
      const Atom = Type.atom;
      const pauses = [];

      const answer = async (x) => {
        await new Promise((resolve) => setTimeout(resolve, 1));

        if (Type.isAtom(x) && Type.atomToString(x) === "oops") {
          throw new HologramBoxedError(x);
        }

        return Type.tuple([Atom("answer"), x]);
      };

      Scheduler.ask = (_slot, _op, [x], next) => {
        pauses.push(x);
        return Scheduler.awaitTerm(answer(x), next);
      };

      const port = (module, name) => (x, canWait = false) => {
        if (Type.isAtom(x) && Type.atomToString(x) === "now") {
          return Type.tuple([Atom("here"), x]);
        }

        if (!canWait) {
          Interpreter.raisePortCantWaitError(module, name, 1);
        }

        return Scheduler.remoteAsk(1, "my_op", [x]);
      };

      for (const [module, name] of [["#{@waiting_ports_module}", "own_port"], ["#{@waiting_ports_js_module}", "port"]]) {
        Interpreter.defineAskingPort(module, name, 1, port(module, name));
      }

      Interpreter.defineErlangFunction("#{@waiting_ports_js_module}", "call", 2, (fun, x) => Interpreter.callAnonymousFunction(fun, [x]));
      Interpreter.defineErlangFunction("#{@waiting_ports_js_module}", "started", 0, () => Type.integer(pauses.length));
      """

      [setup_js: setup_js]
      |> waiting_ports_opts()
      |> Keyword.merge(extra_opts)
    end

    defp expected_reads(result, x) do
      for form <- @waiting_port_forms do
        name = Atom.to_string(form)

        if String.ends_with?(name, "_tail"),
          do: {:ok, result},
          else: {:ok, {result, x}}
      end
    end

    test "gives its own answer without asking", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@waiting_ports_source)
      reads = for form <- @waiting_port_forms, do: {:read, [form, :now]}
      calls = Enum.concat(reads, started: [])
      own_reads = expected_reads({:here, :now}, :now)
      expected = Enum.concat(own_reads, ok: 0)

      for pausable <- [:listed, nil] do
        assert run_js(binary, calls, tmp_dir, asking_ports_opts(pausable: pausable)) == expected
      end
    end

    test "gives the caller the other slot's answer", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@waiting_ports_source)
      calls = for form <- @waiting_port_forms, do: {:read, [form, 1]}

      for stacktraces? <- [false, true] do
        assert run_js(binary, calls, tmp_dir, asking_ports_opts(stacktraces: stacktraces?)) ==
                 expected_reads({:answer, 1}, 1)
      end
    end

    test "raises the other slot's error in the caller", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@waiting_ports_source)
      calls = for form <- [:caught | @waiting_port_forms], do: {:read, [form, :oops]}

      assert run_js(binary, calls, tmp_dir, asking_ports_opts([])) == [
               {:ok, {:caught, :error, :oops, :oops}}
               | List.duplicate({:error, :error, :oops}, length(@waiting_port_forms))
             ]
    end

    test "leaves the call stack as before the call", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@waiting_ports_source)
      calls = for form <- @waiting_port_forms, do: {:frames, [form]}
      setup_js = asking_ports_opts([])[:setup_js] <> frames_js(@waiting_ports_module)

      for result <-
            run_js(
              binary,
              calls,
              tmp_dir,
              asking_ports_opts(setup_js: setup_js, stacktraces: true)
            ) do
        assert {:ok, {_result, [frames: _line]}} = result
      end
    end

    test "raises instead of asking in code that can't wait", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@waiting_ports_source)

      assert [{:error, :error, %MisuseError{message: message}}, {:ok, 0}] =
               run_js(
                 binary,
                 [read: [:called_by_js, 1], started: []],
                 tmp_dir,
                 asking_ports_opts([])
               )

      assert message =~ "can't wait for :#{@waiting_ports_js_module}.port/1 here"

      calls = for form <- @waiting_port_forms, do: {:read, [form, 1]}

      for result <- run_js(binary, calls, tmp_dir, asking_ports_opts(pausable: nil)) do
        assert {:error, :error, %MisuseError{}} = result
      end
    end
  end

  describe "a hand port that waits for an output device" do
    @describetag :tmp_dir

    @devices_module :pausable_execution_test_devices

    # The device is a process that keeps the requests it gets. An ok one replies ok to them, a refusing
    # one replies with an error, and an ending one ends in place of a reply. In forms/3 it's the group
    # leader too, since IO.inspect/1,2 print to that one.
    @devices_source """
    -module(pausable_execution_test_devices).
    -export([after_error/2, between/1, forms/3, frames/2, given/2, labelled/2, labelled_browser/1,
             labelled_frames/2, labelled_trace/2, trace/2, twice/1]).

    forms(Arity, Form, X) ->
      D = device(ok),
      group_leader(D, self()),
      R = inspect(Arity, Form, D, X),
      {R, requests(D)}.

    inspect(1, direct, _, X) -> R = 'Elixir.IO':inspect(X), {R, X};
    inspect(1, tail, _, X) -> 'Elixir.IO':inspect(X);
    inspect(1, apply, _, X) -> R = apply(id('Elixir.IO'), inspect, [X]), {R, X};
    inspect(1, apply_tail, _, X) -> apply(id('Elixir.IO'), inspect, [X]);
    inspect(1, capture, _, X) -> F = id(fun 'Elixir.IO':inspect/1), R = F(X), {R, X};
    inspect(1, capture_tail, _, X) -> F = id(fun 'Elixir.IO':inspect/1), F(X);
    inspect(2, direct, _, X) -> R = 'Elixir.IO':inspect(X, [{label, l}]), {R, X};
    inspect(2, tail, _, X) -> 'Elixir.IO':inspect(X, [{label, l}]);
    inspect(2, apply, _, X) -> R = apply(id('Elixir.IO'), inspect, [X, [{label, l}]]), {R, X};
    inspect(2, apply_tail, _, X) -> apply(id('Elixir.IO'), inspect, [X, [{label, l}]]);
    inspect(2, capture, _, X) -> F = id(fun 'Elixir.IO':inspect/2), R = F(X, [{label, l}]), {R, X};
    inspect(2, capture_tail, _, X) -> F = id(fun 'Elixir.IO':inspect/2), F(X, [{label, l}]);
    inspect(3, direct, D, X) -> R = 'Elixir.IO':inspect(D, X, []), {R, X};
    inspect(3, tail, D, X) -> 'Elixir.IO':inspect(D, X, []);
    inspect(3, apply, D, X) -> R = apply(id('Elixir.IO'), inspect, [D, X, []]), {R, X};
    inspect(3, apply_tail, D, X) -> apply(id('Elixir.IO'), inspect, [D, X, []]);
    inspect(3, capture, D, X) -> F = id(fun 'Elixir.IO':inspect/3), R = F(D, X, []), {R, X};
    inspect(3, capture_tail, D, X) -> F = id(fun 'Elixir.IO':inspect/3), F(D, X, []).

    given(pid, Opts) -> D = device(ok), given(D, D, Opts);
    given(name, Opts) ->
      D = device(ok),
      register(pausable_execution_test_device, D),
      R = 'Elixir.IO':inspect(pausable_execution_test_device, {a, 1}, Opts),
      unregister(pausable_execution_test_device),
      {R, requests(D)};
    given(group_leader, Opts) -> D = device(ok), group_leader(D, self()), given(stdio, D, Opts).

    given(Given, D, Opts) -> R = 'Elixir.IO':inspect(Given, {a, 1}, Opts), {R, requests(D)}.

    twice(X) ->
      D = device(ok),
      R1 = 'Elixir.IO':inspect(D, X, []),
      R2 = 'Elixir.IO':inspect(D, {R1}, []),
      {R1, R2, requests(D)}.

    between(X) ->
      D = device(ok),
      R1 = 'Elixir.IO':inspect(D, X, []),
      R2 = 'Elixir.IO':inspect(user, {R1}, []),
      R3 = 'Elixir.IO':inspect(D, {R2}, []),
      {R1, R2, R3, requests(D)}.

    after_error(Kind, X) ->
      Bad = device(Kind),
      Caught = try 'Elixir.IO':inspect(Bad, X, []) catch C:E -> {C, E, X} end,
      Good = device(ok),
      R = 'Elixir.IO':inspect(Good, X, []),
      {Caught, R, requests(Good)}.

    labelled(Arity, Opts) ->
      D = device(ok),
      group_leader(D, self()),
      R = try labelled_inspect(Arity, D, Opts) catch C:E -> {C, E, Arity} end,
      {R, requests(D)}.

    labelled_browser(Opts) ->
      R = 'Elixir.IO':inspect(user, x, Opts),
      {R, pausable_execution_test_js:logged()}.

    labelled_frames(Arity, Opts) ->
      D = device(ok),
      group_leader(D, self()),
      R = labelled_inspect(Arity, D, Opts),
      {R, bytecode_runner_js:frames()}.

    labelled_trace(Arity, Opts) ->
      try labelled_inspect(Arity, self(), Opts)
      catch error:E:St -> {E, lists:sublist([{M, F, A} || {M, F, A, _} <- St], 4)}
      end.

    labelled_inspect(2, _, Opts) -> R = 'Elixir.IO':inspect({a, 1}, Opts), {R, Opts};
    labelled_inspect(3, D, Opts) -> R = 'Elixir.IO':inspect(D, {a, 1}, Opts), {R, Opts}.

    trace(Form, Kind) ->
      D = device(Kind),
      group_leader(D, self()),
      try traced(Form, D)
      catch error:E:St ->
        {E, [{M, F, without_pids(A)} || {M, F, A, _} <- St, lists:member(M, [io, 'Elixir.IO', pausable_execution_test_devices])]}
      end.

    without_pids(Args) when is_list(Args) -> [case is_pid(A) of true -> pid; false -> A end || A <- Args];
    without_pids(Arity) -> Arity.

    traced(Form, D) -> R = traced_in(Form, D), {R}.

    traced_in({Arity, Form}, D) -> inspect(Arity, Form, D, x).

    frames(Arity, Form) ->
      D = device(ok),
      group_leader(D, self()),
      R = inspect(Arity, Form, D, x),
      {R, bytecode_runner_js:frames()}.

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

    requests(D) -> D ! {requests, self()}, receive {requests, D, Requests} -> Requests end.

    id(X) -> X.
    """

    # With pausable execution on, as only then io:execute_request/3 is compiled, and waits.
    defp devices_opts(extra_opts) do
      enable_pausable_execution()
      hand_port_opts([:erlang, :io, :lists, :unicode], string_chars_modules(), extra_opts)
    end

    defp assert_prints_like_beam(calls, tmp_dir) do
      binary = compile_erlang(@devices_source)
      expected = run_beam(binary, calls)

      for stacktraces? <- [false, true] do
        assert run_js(binary, calls, tmp_dir, devices_opts(stacktraces: stacktraces?)) == expected
      end

      # The calls catch the errors they're about.
      for result <- expected, do: assert({:ok, _value} = result)

      expected
    end

    test "IO.inspect/1,2,3, however it's called", %{tmp_dir: tmp_dir} do
      calls = for arity <- 1..3, form <- @forms, do: {:forms, [arity, form, {:a, 1}]}
      expected = assert_prints_like_beam(calls, tmp_dir)

      assert hd(expected) ==
               {:ok, {{{:a, 1}, {:a, 1}}, [{:put_chars, :unicode, "{:a, 1}\n"}]}}
    end

    test "a device given by its PID, by its name or as the group leader", %{tmp_dir: tmp_dir} do
      calls =
        for device <- [:pid, :name, :group_leader], opts <- [[], [label: "my label"]] do
          {:given, [device, opts]}
        end

      expected = assert_prints_like_beam(calls, tmp_dir)

      assert Enum.at(expected, 1) ==
               {:ok, {{:a, 1}, [{:put_chars, :unicode, "my label: {:a, 1}\n"}]}}
    end

    test "a device that ends before it replies, or refuses", %{tmp_dir: tmp_dir} do
      calls = for kind <- [:ending, :refusing], do: {:after_error, [kind, :x]}
      requests = [{:put_chars, :unicode, ":x\n"}]

      assert assert_prints_like_beam(calls, tmp_dir) == [
               {:ok, {{:error, :terminated, :x}, :x, requests}},
               {:ok, {{:error, :badarg, :x}, :x, requests}}
             ]
    end

    test "two calls in a row", %{tmp_dir: tmp_dir} do
      assert_prints_like_beam([twice: [:x]], tmp_dir)
    end

    # Only on the client, since on the BEAM it would print to the test VM's own output.
    test "a call to a browser's device between two that wait", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@devices_source)
      requests = [{:put_chars, :unicode, ":x\n"}, {:put_chars, :unicode, "{{:x}}\n"}]

      for stacktraces? <- [false, true] do
        opts = devices_opts(stacktraces: stacktraces?)

        assert run_js(binary, [between: [:x]], tmp_dir, opts) == [
                 {:ok, {:x, {:x}, {{:x}}, requests}}
               ]
      end
    end

    test "a label whose String.Chars code waits, or raises after a wait", %{tmp_dir: tmp_dir} do
      # The text of the label comes before the term is inspected, so its error does too.
      calls =
        for arity <- 2..3,
            opts <- [
              [label: %Module10{kind: :waits}],
              [label: %Module10{kind: :raises}],
              [label: %Module10{kind: :raises}, width: :abc]
            ],
            do: {:labelled, [arity, opts]}

      expected = assert_prints_like_beam(calls, tmp_dir)

      assert Enum.take(expected, 3) == [
               {:ok,
                {{{:a, 1}, [label: %Module10{kind: :waits}]},
                 [{:put_chars, :unicode, "my text: {:a, 1}\n"}]}},
               {:ok, {{:error, :my_error, 2}, []}},
               {:ok, {{:error, :my_error, 2}, []}}
             ]
    end

    # The String.Chars code of the label would raise my_error if it was called.
    test "options that aren't a keyword list, before the String.Chars code of a label", %{
      tmp_dir: tmp_dir
    } do
      label = {:label, %Module10{kind: :raises}}

      calls =
        for arity <- 2..3, opts <- [[label, :bad], [:bad, label], [label | :bad]] do
          {:labelled, [arity, opts]}
        end

      expected = assert_prints_like_beam(calls, tmp_dir)

      for {{:labelled, [arity, _opts]}, result} <- Enum.zip(calls, expected) do
        assert result == {:ok, {{:error, :function_clause, arity}, []}}
      end
    end

    # The client has no frame of Keyword.pop/3, which the server calls in between.
    test "the stacktrace of options that aren't a keyword list", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@devices_source)
      opts = [{:label, %Module10{kind: :raises}}, :bad]
      calls = for arity <- 2..3, do: {:labelled_trace, [arity, opts]}

      traces =
        for results <- [
              run_beam(binary, calls),
              run_js(binary, calls, tmp_dir, devices_opts(stacktraces: true))
            ] do
          for {:ok, {:function_clause, trace}} <- results do
            trace
            |> Enum.reject(&match?({Keyword, :pop, 3}, &1))
            |> Enum.take(3)
          end
        end

      expected_trace = [
        {Keyword, :delete_key, [[:bad], :label]},
        {IO, :inspect, 3},
        {@devices_module, :labelled_inspect, 3}
      ]

      assert traces == List.duplicate([expected_trace, expected_trace], 2)
    end

    # Only on the client, since on the BEAM it would print to the test VM's own output.
    test "a label whose String.Chars code waits, for a browser's device", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@devices_source)
      calls = [labelled_browser: [[label: %Module10{kind: :waits}]]]

      # Keeps what the port prints, and still prints it.
      logged_js = """
      const logged = [];
      const log = console.log;

      console.log = (...args) => {
        logged.push(args.join(" "));
        log(...args);
      };

      Interpreter.defineErlangFunction("pausable_execution_test_js", "logged", 0, () =>
        Type.list(logged.map((text) => Type.bitstring(text))),
      );
      """

      for stacktraces? <- [false, true] do
        opts =
          devices_opts(
            setup_js: ported_functions_js() <> logged_js,
            stacktraces: stacktraces?
          )

        assert run_js(binary, calls, tmp_dir, opts) == [{:ok, {:x, ["my text: :x"]}}]
      end
    end

    test "the stacktrace of an error in the String.Chars code of a label", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@devices_source)
      calls = for arity <- 2..3, do: {:labelled_trace, [arity, [label: %Module10{kind: :raises}]]}
      expected = run_beam(binary, calls)

      assert {:ok,
              {:my_error,
               [
                 {_impl, :text, 1},
                 {IO, :inspect, 3},
                 {@devices_module, :labelled_inspect, 3} | _callers
               ]}} = hd(expected)

      assert run_js(binary, calls, tmp_dir, devices_opts(stacktraces: true)) == expected
    end

    test "the stacktrace of an error", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@devices_source)

      calls =
        for arity <- 1..3, form <- @forms, kind <- [:ending, :refusing] do
          {:trace, [{arity, form}, kind]}
        end

      expected = run_beam(binary, calls)

      # The tail call of IO.inspect/1, with only the frame of IO.inspect/3 between the error and traced/2.
      assert {:ok,
              {:terminated,
               [
                 {:io, :put_chars, _args},
                 {IO, :inspect, 3},
                 {@devices_module, :traced, 2} | _callers
               ]}} = Enum.at(expected, 2)

      assert run_js(binary, calls, tmp_dir, devices_opts(stacktraces: true)) == expected
    end

    # Like the test of the ports with a callback above, and with no frame of the wait left behind. The
    # wait's frame names its module "IO", so :IO selects it.
    test "the call stack is as before after the call", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@devices_source)

      calls =
        for(arity <- 1..3, form <- [:direct, :tail], do: {:frames, [arity, form]}) ++
          for arity <- 2..3, do: {:labelled_frames, [arity, [label: %Module10{kind: :waits}]]}

      [caller_results, wait_results] =
        for module <- [@devices_module, :IO] do
          setup_js = ported_functions_js() <> frames_js(module)
          run_js(binary, calls, tmp_dir, devices_opts(setup_js: setup_js, stacktraces: true))
        end

      for {{function, _args}, result} <- Enum.zip(calls, caller_results) do
        assert {:ok, {_result, [{^function, _line}]}} = result
      end

      for result <- wait_results do
        assert {:ok, {_result, []}} = result
      end
    end
  end

  describe "a hand port that prints a warning to an app's process" do
    @describetag :tmp_dir

    @warnings_module :pausable_execution_test_warnings

    # Each function of IO with its args, where K is the key of the warning.
    @warning_calls [
      {1, "warn", ~s'<<"my warning">>'},
      {2, "warn", ~s'<<"my warning">>, [{file, <<"lib/my_module.ex">>}, {line, 7}]'},
      {3, "warn_once", ~s'K, fun() -> <<"my warning">> end, 2'}
    ]

    @warning_forms Enum.map_join(@warning_calls, ";\n", fn {arity, name, args} ->
                     """
                     warn(#{arity}, direct, K) -> R = 'Elixir.IO':#{name}(#{args}), {R, K};
                     warn(#{arity}, tail, K) -> 'Elixir.IO':#{name}(#{args});
                     warn(#{arity}, apply, K) -> R = apply(id('Elixir.IO'), #{name}, [#{args}]), {R, K};
                     warn(#{arity}, apply_tail, K) -> apply(id('Elixir.IO'), #{name}, [#{args}]);
                     warn(#{arity}, capture, K) -> F = id(fun 'Elixir.IO':#{name}/#{arity}), R = F(#{args}), {R, K};
                     warn(#{arity}, capture_tail, K) -> F = id(fun 'Elixir.IO':#{name}/#{arity}), F(#{args})\
                     """
                   end)

    # The process that has the name standard_error keeps the requests it gets.
    @warnings_source """
    -module(pausable_execution_test_warnings).
    -export([forms/3, frames/3, message/2, term/3, term_frames/3, term_trace/3]).

    forms(Arity, Form, K) -> printed(fun() -> R = warn(Arity, Form, K), {R} end).

    frames(Arity, Form, K) ->
      printed(fun() -> R = warn(Arity, Form, K), {R, bytecode_runner_js:frames()} end).

    message(Kind, K) ->
      printed(fun() ->
        try 'Elixir.IO':warn_once(K, message_fun(Kind), 2) of R -> {R, K}
        catch C:E -> {C, E, K}
        end
      end).

    message_fun(waits) -> fun() -> wait(), <<"my warning">> end;
    message_fun(raises) -> fun() -> wait(), error(my_error) end;
    message_fun(not_a_function) -> id(abc);
    message_fun(wrong_arity) -> fun(X) -> X end.

    term(Kind, Message, K) ->
      printed(fun() ->
        try warn_term(Kind, Message, K) of R -> {R, K}
        catch C:E -> {C, E, K}
        end
      end).

    term_frames(Kind, Message, K) ->
      printed(fun() -> R = warn_term(Kind, Message, K), {R, bytecode_runner_js:frames()} end).

    term_trace(Kind, Message, K) ->
      try warn_term(Kind, Message, K)
      catch error:E:St -> {E, lists:sublist([{M, F, A} || {M, F, A, _} <- St], 4)}
      end.

    warn_term(current, Message, _) -> R = 'Elixir.IO':warn(Message), {R};
    warn_term(empty, Message, _) -> R = 'Elixir.IO':warn(Message, []), {R};
    warn_term(location, Message, _) ->
      R = 'Elixir.IO':warn(Message, [{file, <<"lib/my_module.ex">>}, {line, 7}]),
      {R};
    warn_term(once, Message, K) ->
      R = 'Elixir.IO':warn_once(K, fun() -> wait(), Message end, 2),
      {R}.

    wait() -> self() ! go, erlang:yield(), receive go -> ok end.

    #{@warning_forms}.

    printed(F) ->
      Device = whereis(standard_error),
      D = spawn(fun() -> device([]) end),
      unregister(standard_error),
      register(standard_error, D),
      R = try F() after unregister(standard_error), register(standard_error, Device) end,
      D ! {requests, self()},
      receive {requests, D, Requests} -> {R, Requests} end.

    device(Requests) ->
      receive
        {io_request, From, Ref, Request} ->
          erlang:yield(),
          From ! {io_reply, Ref, ok},
          device([Request | Requests]);
        {requests, From} -> From ! {requests, self(), lists:reverse(Requests)}
      end.

    id(X) -> X.
    """

    defp warnings_opts(extra_opts) do
      enable_pausable_execution()
      hand_port_opts([:erlang, :io, :lists, :unicode], string_chars_modules(), extra_opts)
    end

    # The key stays in the VM's table, so each call needs one of its own.
    defp warning_key, do: {__MODULE__, System.unique_integer()}

    defp simplify_warnings(results) do
      for {:ok, {result, requests}} <- results do
        {result, Enum.map(requests, &simplify_warning/1)}
      end
    end

    # Leaves out the color codes, which the text has when the tests run in a terminal, and turns the
    # stacktrace into the test module's functions it starts with. The entries after them are the test
    # runner's, and the app, the file and the line of an entry differ.
    defp simplify_warning({:put_chars, :unicode, text}) do
      [message | entries] =
        text
        |> String.replace(~r/\e\[\d+m/, "")
        |> String.trim_trailing()
        |> String.split("\n  ")

      functions =
        entries
        |> Enum.map(&Regex.run(~r/:#{@warnings_module}\.\S+/, &1))
        |> Enum.take_while(& &1)
        |> List.flatten()

      {message, functions}
    end

    # Without client stacktraces the warnings have none either.
    defp assert_warns_like_beam(calls, tmp_dir) do
      binary = compile_erlang(@warnings_source)

      expected =
        binary
        |> run_beam(calls)
        |> simplify_warnings()

      assert length(expected) == length(calls)

      without_stacktraces =
        for {result, warnings} <- expected do
          {result, Enum.map(warnings, fn {message, _functions} -> {message, []} end)}
        end

      for {stacktraces?, expected_results} <- [{true, expected}, {false, without_stacktraces}] do
        results = run_js(binary, calls, tmp_dir, warnings_opts(stacktraces: stacktraces?))
        assert simplify_warnings(results) == expected_results
      end

      expected
    end

    test "IO.warn/1,2 and IO.warn_once/3, however they're called", %{tmp_dir: tmp_dir} do
      calls = for arity <- 1..3, form <- @forms, do: {:forms, [arity, form, warning_key()]}
      expected = assert_warns_like_beam(calls, tmp_dir)

      assert {{{:ok, _key}},
              [{"warning: my warning", [":pausable_execution_test_warnings.warn/3" | _callers]}]} =
               hd(expected)

      for {_result, warnings} <- expected, do: assert([_warning] = warnings)
    end

    test "a message function that waits, raises after a wait or isn't one", %{tmp_dir: tmp_dir} do
      calls =
        for kind <- [:waits, :raises, :not_a_function, :wrong_arity],
            do: {:message, [kind, warning_key()]}

      # The error of the wrong arity holds the function, which isn't the same term on the client.
      {same_calls, [arity_call]} = Enum.split(calls, 3)

      assert [
               {{:ok, _key1}, [{"warning: my warning", _functions}]},
               {{:error, :my_error, _key2}, []},
               {{:error, {:badfun, :abc}, _key3}, []}
             ] = assert_warns_like_beam(same_calls, tmp_dir)

      binary = compile_erlang(@warnings_source)

      for results <- [
            run_beam(binary, [arity_call]),
            run_js(binary, [arity_call], tmp_dir, warnings_opts(stacktraces: true))
          ] do
        assert [{:ok, {{:error, {:badarity, {_fun, []}}, _key}, []}}] = results
      end
    end

    test "a message whose String.Chars code waits, or raises after a wait", %{tmp_dir: tmp_dir} do
      calls =
        for message_kind <- [:waits, :raises], kind <- [:current, :empty, :location, :once] do
          {:term, [kind, %Module10{kind: message_kind}, warning_key()]}
        end

      {printed, raised} =
        calls
        |> assert_warns_like_beam(tmp_dir)
        |> Enum.split(4)

      assert [
               {{{:ok}, _key1},
                [
                  {"warning: my text",
                   [":pausable_execution_test_warnings.warn_term/3" | _callers1]}
                ]},
               {{{:ok}, _key2}, [{"warning: my text", []}]},
               {{{:ok}, _key3}, [{"warning: my text\n└─ lib/my_module.ex:7: " <> _location, []}]},
               {{{:ok}, _key4},
                [
                  {"warning: my text",
                   [":pausable_execution_test_warnings.warn_term/3" | _callers4]}
                ]}
             ] = printed

      for result <- raised, do: assert({{:error, :my_error, _key}, []} = result)
    end

    # On the BEAM IO.warn_once/3 tail calls IO.warn/2 once its message function returned.
    test "the stacktrace of an error in turning a message into text", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@warnings_source)

      calls =
        for message <- [%Module10{kind: :raises}, {1, 2}],
            kind <- [:current, :empty, :location, :once],
            do: {:term_trace, [kind, message, warning_key()]}

      expected = run_beam(binary, calls)

      for {:ok, {_error, trace}} <- expected do
        frames = Enum.drop_while(trace, fn {module, _name, _args} -> module != IO end)
        assert [{IO, :warn, 2}, {@warnings_module, :warn_term, 3} | _callers] = frames
      end

      # The other modules make the error of a term with no String.Chars implementation.
      enable_pausable_execution()
      elixir_modules = [Enum, Kernel, Protocol.UndefinedError | string_chars_modules()]
      erlang_modules = [:erlang, :io, :lists, :unicode]
      opts = hand_port_opts(erlang_modules, elixir_modules, stacktraces: true)

      assert run_js(binary, calls, tmp_dir, opts) == expected
    end

    # Like the test of IO.inspect/1,2,3 above.
    test "the call stack is as before after the call", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@warnings_source)

      calls =
        for(
          arity <- 1..3,
          form <- [:direct, :tail],
          do: {:frames, [arity, form, warning_key()]}
        ) ++
          for kind <- [:current, :empty, :location, :once],
              do: {:term_frames, [kind, %Module10{kind: :waits}, warning_key()]}

      [caller_results, wait_results] =
        for module <- [@warnings_module, :IO] do
          setup_js = ported_functions_js() <> frames_js(module)
          run_js(binary, calls, tmp_dir, warnings_opts(setup_js: setup_js, stacktraces: true))
        end

      for result <- caller_results do
        assert {:ok, {{_result, [_fun_frame, printed: _line]}, _requests}} = result
      end

      for result <- wait_results do
        assert {:ok, {{_result, []}, _requests}} = result
      end
    end
  end

  # Only on the client, since the BEAM has no JS promises. Each function starts its own task, so the
  # promise is still pending at the await. What a function returns besides the awaited value shows that
  # it kept its variables. In made_fun/1 only the fun awaits, not awaiter/1, which makes it.
  describe "awaiting a JS task" do
    @describetag :tmp_dir

    @await_source """
    -module(pausable_execution_test_await).
    -export([apply_nontail/1, apply_tail/1, direct/1, in_try/1, made_fun/1, map/1, module_var_nontail/1, module_var_tail/1, recursive/1, tail/1]).

    direct(S) -> R = 'Elixir.Task':await(tasks_js:start(S)), {R, S}.

    tail(S) -> 'Elixir.Task':await(tasks_js:start(S)).

    recursive([]) -> [];
    recursive([S | Ss]) -> R = 'Elixir.Task':await(tasks_js:start(S)), [{R, S} | recursive(Ss)].

    map(Ss) -> R = 'Elixir.Enum':map(Ss, fun(S) -> {'Elixir.Task':await(tasks_js:start(S)), S} end), {R}.

    apply_nontail(S) -> R = erlang:apply(id('Elixir.Task'), id(await), id([tasks_js:start(S)])), {R, S}.

    apply_tail(S) -> erlang:apply(id('Elixir.Task'), id(await), id([tasks_js:start(S)])).

    module_var_nontail(S) -> M = id('Elixir.Task'), R = M:await(tasks_js:start(S)), {R, S}.

    module_var_tail(S) -> M = id('Elixir.Task'), M:await(tasks_js:start(S)).

    in_try(S) ->
      R =
        try {ok, 'Elixir.Task':await(tasks_js:start(S))}
        catch error:E -> {caught, E, S}
        after put(after_ran, true)
        end,
      {R, get(after_ran)}.

    made_fun(S) -> F = awaiter(S), R = F(), {R, S}.

    awaiter(S) -> fun() -> 'Elixir.Task':await(tasks_js:start(S)) end.

    id(X) -> X.
    """

    # The promise of {resolve, V} settles in a later microtask, the one of {delay, V} after a timeout.
    @tasks_js """
    Interpreter.defineErlangFunction("tasks_js", "start", 1, (spec) => {
      const [kind, value] = Type.tupleToArray(spec);

      const settle = async () => {
        await null;

        switch (Type.atomToString(kind)) {
          case "delay":
            await new Promise((resolve) => setTimeout(resolve, 5));
            return value;

          case "reject":
            return Interpreter.raiseArgumentError(Bitstring.toText(value));

          case "resolve":
            return value;
        }
      };

      return ERTS.registerPromise(settle());
    });
    """

    defp run_awaits(calls, tmp_dir, stacktraces?) do
      {Enum, enum_binary, _enum_file} = :code.get_object_code(Enum)
      {:lists, lists_binary, _lists_file} = :code.get_object_code(:lists)

      run_js(compile_erlang(@await_source), calls, tmp_dir,
        other_modules: [enum_binary, lists_binary],
        pausable: :listed,
        ported: [{:tasks_js, :start, 1} | CallGraph.manually_ported_elixir_mfas()],
        setup_js: @tasks_js <> ported_functions_js(),
        stacktraces: stacktraces?
      )
    end

    for stacktraces? <- [false, true] do
      test "gives the value of the promise, with stacktraces: #{stacktraces?}", %{
        tmp_dir: tmp_dir
      } do
        spec = {:resolve, 42}
        specs = [{:resolve, 1}, {:delay, 2}, {:resolve, 3}]
        results = [{1, {:resolve, 1}}, {2, {:delay, 2}}, {3, {:resolve, 3}}]

        calls = [
          direct: [spec],
          direct: [{:delay, 42}],
          tail: [spec],
          recursive: [specs],
          map: [specs],
          apply_nontail: [spec],
          apply_tail: [spec],
          module_var_nontail: [spec],
          module_var_tail: [spec],
          in_try: [spec],
          made_fun: [spec]
        ]

        assert run_awaits(calls, tmp_dir, unquote(stacktraces?)) == [
                 {:ok, {42, spec}},
                 {:ok, {42, {:delay, 42}}},
                 {:ok, 42},
                 {:ok, results},
                 {:ok, {results}},
                 {:ok, {42, spec}},
                 {:ok, 42},
                 {:ok, {42, spec}},
                 {:ok, 42},
                 {:ok, {{:ok, 42}, true}},
                 {:ok, {42, spec}}
               ]
      end

      test "raises the boxed error of a rejection, with stacktraces: #{stacktraces?}", %{
        tmp_dir: tmp_dir
      } do
        spec = {:reject, "my message"}
        error = %ArgumentError{message: "my message"}

        assert run_awaits([in_try: [spec], tail: [spec]], tmp_dir, unquote(stacktraces?)) == [
                 {:ok, {{:caught, error, spec}, true}},
                 {:error, :error, error}
               ]
      end
    end
  end

  describe "a call of a missing function" do
    @describetag :tmp_dir

    # Its handler waits for a message that comes later, so it can only run in a function entered
    # through the scheduler's loop.
    @handler_source """
    -module(pausable_execution_test_handler).
    -export(['$handle_undefined_function'/2, own_local/0, own_missing/0, own_private/0]).

    '$handle_undefined_function'(Name, Args) ->
      erlang:send_after(1, self(), {go, Name}),
      receive {go, Name} -> {handled, Name, Args} end.

    own_local() -> {priv(1)}.
    own_missing() -> {pausable_execution_test_handler:missing(1)}.
    own_private() -> {pausable_execution_test_handler:priv(1)}.
    priv(X) -> {priv, X}.
    """

    # The receives of in_waiting/0 and no_handler_waiting/0 make them pausable, whatever they call.
    @missing_calls_source """
    -module(pausable_execution_test_missing_calls).
    -export([
      applied/3, applied_tail/3, captured/0, direct/0, in_loop/1, in_waiting/0, no_beam/0,
      no_handler/0, no_handler_applied/0, no_handler_tail/0, no_handler_waiting/0, own_local/0,
      own_missing/0, own_private/0, private/0, tail/0, without_args/0
    ]).

    applied(M, F, Args) -> {apply(M, F, Args)}.
    applied_tail(M, F, Args) -> apply(M, F, Args).
    captured() -> F = fun pausable_execution_test_handler:missing/1, [F(1), F(2)].
    direct() -> {pausable_execution_test_handler:missing(1)}.

    in_loop(0) -> [];
    in_loop(N) -> [pausable_execution_test_handler:missing(N) | in_loop(N - 1)].

    in_waiting() ->
      self() ! go,
      receive go -> {pausable_execution_test_handler:missing(1)} end.

    no_beam() -> {pausable_execution_test_no_beam:missing(1)}.
    no_handler() -> {lists:missing(1, [a])}.
    no_handler_applied() -> {apply(lists, missing, [1, [a]])}.
    no_handler_tail() -> lists:missing(1, [a]).

    no_handler_waiting() ->
      self() ! go,
      receive go -> {lists:missing(1, [a])} end.

    own_local() -> pausable_execution_test_handler:own_local().
    own_missing() -> pausable_execution_test_handler:own_missing().
    own_private() -> pausable_execution_test_handler:own_private().
    private() -> {pausable_execution_test_handler:priv(1)}.
    tail() -> pausable_execution_test_handler:missing(1).
    without_args() -> {pausable_execution_test_handler:missing()}.
    """

    test "runs a handler that waits for a message", %{tmp_dir: tmp_dir} do
      handler_module = :pausable_execution_test_handler
      binary = compile_erlang(@missing_calls_source)
      other_modules = [compile_erlang(@handler_source)]
      handled = {:handled, :missing, [1]}

      calls = [
        applied: [handler_module, :missing, [1]],
        applied_tail: [handler_module, :missing, [1]],
        captured: [],
        direct: [],
        in_loop: [2],
        in_waiting: [],
        own_local: [],
        own_missing: [],
        own_private: [],
        private: [],
        tail: [],
        without_args: []
      ]

      expected = [
        {:ok, {handled}},
        {:ok, handled},
        {:ok, [handled, {:handled, :missing, [2]}]},
        {:ok, {handled}},
        {:ok, [{:handled, :missing, [2]}, handled]},
        {:ok, {handled}},
        {:ok, {{:priv, 1}}},
        {:ok, {handled}},
        {:ok, {{:handled, :priv, [1]}}},
        {:ok, {{:handled, :priv, [1]}}},
        {:ok, handled},
        {:ok, {{:handled, :missing, []}}}
      ]

      assert run_beam(binary, calls, other_modules: other_modules) == expected

      for stacktraces? <- [false, true] do
        opts = [other_modules: other_modules, pausable: :listed, stacktraces: stacktraces?]
        assert run_js(binary, calls, tmp_dir, opts) == expected
      end
    end

    test "raises the BEAM's error, with its stacktrace, when there's no handler", %{
      tmp_dir: tmp_dir
    } do
      binary = compile_erlang(@missing_calls_source)

      calls = [
        no_beam: [],
        no_handler: [],
        no_handler_applied: [],
        no_handler_tail: [],
        no_handler_waiting: []
      ]

      # Erlang code reads the stacktraces, so both sides give them the same way.
      traced_source = """
      -module(pausable_execution_test_traced).
      -export([trace/1]).
      trace(F) ->
        try pausable_execution_test_missing_calls:F() of
          Result -> {ok, Result}
        catch
          Kind:Reason:Stack -> [Frame1, Frame2 | _] = Stack, {Kind, Reason, [Frame1, Frame2]}
        end.
      """

      traced_binary = compile_erlang(traced_source)
      traced_calls = for {name, []} <- calls, do: {:trace, [name]}
      other_modules = [binary]
      expected = run_beam(traced_binary, traced_calls, other_modules: other_modules)

      assert [
               {:ok,
                {:error, :undef, [{:pausable_execution_test_no_beam, :missing, [1], []}, _frame]}}
               | rest
             ] = expected

      for result <- rest do
        assert {:ok, {:error, :undef, [{:lists, :missing, [1, [:a]], []}, _frame]}} = result
      end

      opts = [other_modules: other_modules, pausable: :listed, stacktraces: true]
      assert run_js(traced_binary, traced_calls, tmp_dir, opts) == expected
    end
  end
end
