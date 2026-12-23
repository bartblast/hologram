defmodule Hologram.Compiler.Bytecode.PausableExecutionTest do
  # Not async, since the pausable execution setting is global.
  use Hologram.Test.BasicCase, async: false
  import Hologram.Compiler.Bytecode
  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1]

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions.Receives
  alias Hologram.Compiler.Bytecode.UnsupportedError
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Framework
  alias Hologram.Reflection

  @module :bytecode_pausable_execution_test

  @source """
  -module(bytecode_pausable_execution_test).
  -export([f/1, g/1]).
  f(Pid) -> Pid ! go, receive X -> lists:reverse(X) end.
  g(X) -> {X}.
  """

  setup do
    Application.delete_env(:hologram, :pausable_execution)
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

  describe "list_calls/2, a function that names kernel_sup" do
    setup do
      source = """
      -module(#{@module}).
      -export([operand/0, literal/0, neither/0]).
      operand() -> supervisor:which_children(kernel_sup).
      literal() -> {local, kernel_sup}.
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
      starter = {:hologram_kernel, :start, 1}

      assert calls[{:operand, 0}] == MapSet.new([starter, {:supervisor, :which_children, 1}])
      assert calls[{:literal, 0}] == MapSet.new([starter])
      assert calls[{:neither, 0}] == MapSet.new()
    end

    test "doesn't call the function that starts it when pausable execution is off", %{
      beam_file: beam_file
    } do
      calls = list_calls(beam_file)

      assert calls[{:operand, 0}] == MapSet.new([{:supervisor, :which_children, 1}])
      assert calls[{:literal, 0}] == MapSet.new()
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

  describe "CallGraph" do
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

    test "digest/2 changes with the setting", %{tmp_dir: tmp_dir} do
      off_digest = CompiledErlang.digest(@module, tmp_dir)
      enable_pausable_execution()
      on_digest = CompiledErlang.digest(@module, tmp_dir)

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
      erlang_js_dir = Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

      mfas =
        erlang_js_dir
        |> Framework.erlang_funs_availability()
        |> Map.keys()

      assert Enum.filter(mfas, &CallGraph.otp_vertex?/1) == []

      # Only prim_tty names this module, in a call that adds it as a handler to a gen_event.
      assert {:prim_tty_sighandler, :handle_event, 2} in mfas
    end
  end
end
