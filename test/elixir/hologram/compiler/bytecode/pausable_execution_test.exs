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

  describe "a callback of a hand port that waits for a message" do
    @describetag :tmp_dir

    @callbacks_module :pausable_execution_test_callbacks

    # Each function takes what calls the port, and calls something after it where it can, so a value
    # the caller keeps is there after the wait. The callbacks get their message from another process.
    @callbacks_source """
    -module(pausable_execution_test_callbacks).
    -export([replace/4, format/2, format_error/1, frames/1, trace/1]).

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
    frames_of(format_tail) -> file:format_error({1, pausable_execution_test_callbacks, {text, "x"}}).

    trace(Kind) ->
      try traced(Kind)
      catch error:oops:St ->
        [{M, F, A} || {M, F, A, _} <- St, lists:member(M, ['Elixir.String', file, pausable_execution_test_callbacks])]
      end.

    traced(Kind) -> R = traced_in(Kind), {R}.

    traced_in(replace) -> R = 'Elixir.String':replace(<<"ab">>, <<"b">>, raises()), {R};
    traced_in(replace_tail) -> 'Elixir.String':replace(<<"ab">>, <<"b">>, raises());
    traced_in(replace_apply_tail) -> apply(id('Elixir.String'), replace, [<<"ab">>, <<"b">>, raises()]);
    traced_in(format) -> R = file:format_error({1, pausable_execution_test_callbacks, {raise, oops}}), {R};
    traced_in(format_tail) -> file:format_error({1, pausable_execution_test_callbacks, {raise, oops}});
    traced_in(format_apply_tail) -> apply(id(file), format_error, [{1, pausable_execution_test_callbacks, {raise, oops}}]).

    raises() -> fun(_) -> error(wait(oops)) end.
    """

    @forms [:direct, :tail, :apply, :apply_tail, :capture, :capture_tail]

    defp callbacks_opts(extra_opts) do
      other_modules =
        for module <- [
              :erl_posix_msg,
              :erlang,
              :file,
              :lists,
              :unicode,
              :unicode_util,
              Enum,
              Keyword,
              Regex,
              String
            ] do
          {^module, binary, _file} = :code.get_object_code(module)
          binary
        end

      erlang_ports =
        for module <- [:erl_posix_msg, :erlang, :file, :lists, :unicode, :unicode_util],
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
          ported: [own_port],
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
        ported: CallGraph.manually_ported_elixir_mfas(),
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
end
