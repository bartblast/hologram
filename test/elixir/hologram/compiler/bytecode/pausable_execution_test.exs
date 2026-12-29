defmodule Hologram.Compiler.Bytecode.PausableExecutionTest do
  # Not async, since the pausable execution setting is global.
  use Hologram.Test.BasicCase, async: false
  import Hologram.Compiler.Bytecode
  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1]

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
  alias Hologram.Reflection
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
      starter = {:hologram_kernel, :start_kernel_sup, 1}

      assert calls[{:operand, 0}] == MapSet.new([starter, {:supervisor, :which_children, 1}])
      assert calls[{:literal, 0}] == MapSet.new([starter])

      assert calls[{:other_server, 0}] ==
               MapSet.new([{:hologram_kernel, :start_erl_signal_server, 1}])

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
      pausable_mfas = PausableFunctions.list(plt, MapSet.new())

      mfa_sets = %{
        async_mfas: MapSet.new(),
        copy_mfas: MapSet.new(),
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
end
