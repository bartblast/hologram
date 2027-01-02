defmodule Hologram.Compiler.Bytecode.PauseTargetsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.PauseTargets
  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1]

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Protocol2
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Protocol3

  # The targets of f/arity in a module of the given functions, with f/arity exported.
  defp f_targets(functions, arity) do
    targets = module_targets(functions, "f/#{arity}")

    targets[{:f, arity}]
  end

  defp module_targets(functions, exports) do
    """
    -module(pause_targets_test).
    -export([#{exports}]).
    #{functions}
    """
    |> compile_erlang()
    |> BeamFile.read()
    |> list()
  end

  describe "list/1" do
    test "function that calls nothing" do
      assert f_targets("f(X) -> {X}.", 1) == MapSet.new()
    end

    test "calls of local functions" do
      functions = """
      f(X) -> Y = g(X), h(Y).
      g([X]) -> {X}.
      h({X}) -> [X].
      """

      assert f_targets(functions, 1) ==
               MapSet.new([{:pause_targets_test, :g, 1}, {:pause_targets_test, :h, 1}])
    end

    test "each call instruction" do
      bodies = [
        {[{:call, 1, {:m, :g, 1}}], {:m, :g, 1}},
        {[{:call_last, 1, {:m, :g, 1}, 0}], {:m, :g, 1}},
        {[{:call_only, 1, {:m, :g, 1}}], {:m, :g, 1}},
        {[{:call_ext, 1, {:extfunc, :n, :g, 1}}], {:n, :g, 1}},
        {[{:call_ext_last, 1, {:extfunc, :n, :g, 1}, 0}], {:n, :g, 1}},
        {[{:call_ext_only, 1, {:extfunc, :n, :g, 1}}], {:n, :g, 1}}
      ]

      for {body, mfa} <- bodies do
        assert body_targets(body) == MapSet.new([mfa])
      end
    end

    test "each instruction that can pause" do
      for instruction <- [
            {:apply, 1},
            {:apply_last, 1, 0},
            {:call_fun, 1},
            {:call_fun2, {:atom, :safe}, 1, {:x, 1}},
            {:loop_rec, {:f, 1}, {:x, 0}},
            :timeout,
            {:wait, {:f, 1}},
            {:wait_timeout, {:f, 1}, {:integer, 1}},
            {:call_ext, 2, {:extfunc, :erlang, :apply, 2}},
            {:call_ext_only, 3, {:extfunc, :erlang, :apply, 3}},
            {:call_ext, 0, {:extfunc, :erlang, :hibernate, 0}},
            {:call_ext_last, 3, {:extfunc, :erlang, :hibernate, 3}, 0},
            {:call_ext, 0, {:extfunc, :erlang, :yield, 0}}
          ] do
        assert body_targets([{:call, 1, {:m, :g, 1}}, instruction, :return]) == :pauses
      end
    end

    test "fun calls and applies" do
      assert f_targets("f(F) -> F().", 1) == :pauses
      assert f_targets("f(M, F) -> {M:F(1)}.", 2) == :pauses
      assert f_targets("f(M, F) -> M:F(1).", 2) == :pauses
      assert f_targets("f(F, Args) -> apply(F, Args).", 2) == :pauses
      assert f_targets("f(M, F, Args) -> apply(M, F, Args).", 3) == :pauses
    end

    test "receives" do
      assert f_targets("f() -> receive X -> X end.", 0) == :pauses
      assert f_targets("f() -> receive X -> X after 5 -> ok end.", 0) == :pauses
      assert f_targets("f() -> receive X -> X after 0 -> ok end.", 0) == :pauses
      assert f_targets("f() -> receive after 0 -> ok end.", 0) == :pauses
      assert f_targets("f(T) -> receive after T -> ok end.", 1) == :pauses
      assert f_targets("f() -> receive after infinity -> ok end.", 0) == :pauses
    end

    test "hibernate and yield" do
      assert f_targets("f() -> erlang:hibernate(m, g, []).", 0) == :pauses
      assert f_targets("f() -> {erlang:yield()}.", 0) == :pauses
    end

    test "function that calls itself" do
      mfa = {:pause_targets_test, :f, 1}

      assert f_targets("f([]) -> 0; f([_ | T]) -> 1 + f(T).", 1) == MapSet.new([mfa])
      assert f_targets("f([]) -> 0; f([_ | T]) -> f(T).", 1) == MapSet.new([mfa])
    end

    test "guards and operators with an instruction of their own aren't listed" do
      assert f_targets("f(X) when is_list(X), length(X) > 1 -> hd(X) + 1.", 1) == MapSet.new()
    end

    test "++ and -- are listed, since they compile to calls" do
      assert f_targets("f(X) -> {X ++ [1], X -- [1]}.", 1) ==
               MapSet.new([{:erlang, :++, 2}, {:erlang, :--, 2}])
    end

    test "functions that are only named aren't listed" do
      functions = """
      f(X) -> {fun(Y) -> g(X, Y) end, fun g/2, fun n:h/1}.
      g(X, Y) -> {X, Y}.
      """

      targets = module_targets(functions, "f/1")

      assert targets[{:f, 1}] == MapSet.new()
      # The lambda is a function of its own.
      assert targets[{:"-f/1-fun-0-", 2}] == MapSet.new([{:pause_targets_test, :g, 2}])
    end

    test "a spawn is listed, not the spawned function" do
      assert f_targets("f() -> spawn(n, g, []).", 0) == MapSet.new([{:erlang, :spawn, 3}])
    end

    test "functions of a consolidated protocol that dispatch, with the callee hard-coded" do
      # Protocol2 has an implementation for Any only, and Protocol3 a single one.
      for protocol <- [Protocol2, Protocol3] do
        targets = file_targets(protocol)

        assert targets[{:run, 1}] == :pauses

        for function <- [__info__: 1, __protocol__: 1, impl_for: 1, impl_for!: 1] do
          assert %MapSet{} = targets[function]
        end
      end
    end

    test "function that calls an impl_for!/1 of a module that isn't a protocol" do
      functions = """
      f(X) -> {'impl_for!'(X)}.
      'impl_for!'(X) -> [X].
      """

      assert f_targets(functions, 1) == MapSet.new([{:pause_targets_test, :impl_for!, 1}])
    end

    test "functions the BEAM implements in C are left out" do
      targets = file_targets(:lists)

      refute is_map_key(targets, {:reverse, 2})
      assert is_map_key(targets, {:reverse, 1})
    end

    test "the table lookups of :unicode_util call nothing" do
      targets = file_targets(:unicode_util)

      assert targets[{:unicode_table, 1}] == MapSet.new()
      # Calls a table lookup, but isn't one.
      assert MapSet.member?(targets[{:nfd, 1}], {:unicode_util, :gc, 1})
    end
  end

  describe "pauses?/1" do
    test "is true when an instruction can pause" do
      for instruction <- [
            {:call_fun, 1},
            {:wait, {:f, 1}},
            {:call_ext_only, 3, {:extfunc, :erlang, :apply, 3}},
            {:call_ext, 0, {:extfunc, :erlang, :yield, 0}}
          ] do
        assert pauses?([{:call, 1, {:m, :g, 1}}, instruction, :return])
      end
    end

    test "is false when no instruction can pause" do
      refute pauses?([{:call, 1, {:m, :g, 1}}, {:call_ext, 1, {:extfunc, :n, :h, 1}}, :return])
    end

    test "is false for the dispatching function of a protocol, which list/1 gives as pausing" do
      beam_file =
        Protocol2
        |> CompiledErlang.beam_path()
        |> File.read!()
        |> BeamFile.read()

      run = Enum.find(beam_file.functions, &(&1.name == :run))

      refute pauses?(run.body)
      assert list(beam_file)[{:run, 1}] == :pauses
    end
  end

  defp body_targets(body) do
    function = %{name: :f, arity: 1, body: body}

    list(%BeamFile{module: :m, functions: [function], exports: MapSet.new()})[{:f, 1}]
  end

  defp file_targets(module) do
    module
    |> CompiledErlang.beam_path()
    |> File.read!()
    |> BeamFile.read()
    |> list()
  end
end
