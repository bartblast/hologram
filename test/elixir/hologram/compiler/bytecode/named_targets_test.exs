defmodule Hologram.Compiler.Bytecode.NamedTargetsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.NamedTargets

  alias Hologram.Compiler.Bytecode.BeamFile

  # The registers of spawn(m, w, [x0]), without the call.
  @setup [
    {:put_list, {:x, 0}, nil, {:x, 2}},
    {:move, {:atom, :w}, {:x, 1}},
    {:move, {:atom, :m}, {:x, 0}}
  ]

  @spawn {:call_ext, 3, {:extfunc, :erlang, :spawn, 3}}

  describe "list/2" do
    test "each external call instruction, with spawn/3, hibernate/3 and their wrappers" do
      for {module, function} <- [
            {:erlang, :spawn},
            {:erlang, :hibernate},
            {:proc_lib, :spawn},
            {:proc_lib, :hibernate},
            {Process, :hibernate}
          ] do
        mfa = {:extfunc, module, function, 3}

        assert list_after_setup([{:call_ext, 3, mfa}]) == [{:m, :w, 1}]
        assert list_after_setup([{:call_ext_last, 3, mfa, 0}]) == [{:m, :w, 1}]
        assert list_after_setup([{:call_ext_only, 3, mfa}]) == [{:m, :w, 1}]
      end
    end

    test "each spawn function, with the module at the index it takes it" do
      for {module, function, arity, index} <- [
            {:erlang, :spawn, 3, 0},
            {:erlang, :spawn_link, 3, 0},
            {:erlang, :spawn_monitor, 3, 0},
            {:erlang, :spawn_opt, 4, 0},
            {:erlang, :spawn_request, 3, 0},
            {:erlang, :spawn_request, 4, 0},
            {:erlang, :spawn, 4, 1},
            {:erlang, :spawn_link, 4, 1},
            {:erlang, :spawn_monitor, 4, 1},
            {:erlang, :spawn_opt, 5, 1},
            {:erlang, :spawn_request, 4, 1},
            {:erlang, :spawn_request, 5, 1},
            {:timer, :apply_after, 4, 1},
            {:timer, :apply_interval, 4, 1},
            {:timer, :apply_repeatedly, 4, 1}
          ] do
        instructions = [
          {:put_list, {:integer, 1}, nil, {:x, index + 2}},
          {:move, {:atom, :w}, {:x, index + 1}},
          {:move, {:atom, :m}, {:x, index}},
          {:call_ext, arity, {:extfunc, module, function, arity}}
        ]

        assert list(instructions, false) == [{:m, :w, 1}]
      end
    end

    test "functions of Agent, Task and proc_lib, only with pausable execution on" do
      for {module, function, arity, index, named_arity} <- [
            {:proc_lib, :spawn_link, 3, 0, 1},
            {:proc_lib, :spawn_opt, 5, 1, 1},
            {:proc_lib, :start_link, 5, 0, 1},
            {Agent, :start_link, 4, 0, 1},
            {Agent, :update, 4, 1, 2},
            {Task, :async, 3, 0, 1},
            {Task, :async_stream, 5, 1, 2},
            {Task.Supervisor, :start_child, 5, 1, 1},
            {Task.Supervisor, :async_stream_nolink, 6, 2, 2}
          ] do
        instructions = [
          {:put_list, {:integer, 1}, nil, {:x, index + 2}},
          {:move, {:atom, :w}, {:x, index + 1}},
          {:move, {:atom, :m}, {:x, index}}
        ]

        mfa = {:extfunc, module, function, arity}

        for call <- [
              {:call_ext, arity, mfa},
              {:call_ext_last, arity, mfa, 0},
              {:call_ext_only, arity, mfa}
            ] do
          assert list(Enum.concat(instructions, [call]), true) == [{:m, :w, named_arity}]
          assert list(Enum.concat(instructions, [call]), false) == []
        end
      end
    end

    test "spawn_request/4 whose third argument is unknown" do
      instructions = [
        {:move, {:atom, :m}, {:x, 0}},
        {:move, {:atom, :w}, {:x, 1}},
        {:call_ext, 4, {:extfunc, :erlang, :spawn_request, 4}}
      ]

      assert list(instructions, false) == []
    end

    test "spawn_opt/4 of a function that takes the options too" do
      # spawn_opt(erts_internal, crasher, [N, M, F, A, O, Err], O)
      instructions = [
        {:put_list, {:y, 0}, nil, {:x, 2}},
        {:put_list, {:y, 1}, {:x, 2}, {:x, 2}},
        {:put_list, {:y, 2}, {:x, 2}, {:x, 2}},
        {:put_list, {:y, 3}, {:x, 2}, {:x, 2}},
        {:put_list, {:y, 4}, {:x, 2}, {:x, 2}},
        {:put_list, {:y, 5}, {:x, 2}, {:x, 2}},
        {:move, {:y, 1}, {:x, 3}},
        {:move, {:atom, :crasher}, {:x, 1}},
        {:move, {:atom, :erts_internal}, {:x, 0}},
        {:call_ext, 4, {:extfunc, :erlang, :spawn_opt, 4}}
      ]

      assert list(instructions, false) == [{:erts_internal, :crasher, 6}]
    end

    test "OTP's functions that spawn on another node" do
      {:erlang, binary, _file} = :code.get_object_code(:erlang)
      %BeamFile{functions: functions} = BeamFile.read(binary)

      for {name, arity} <- [spawn_monitor: 4, spawn_opt: 5] do
        function = Enum.find(functions, &(&1.name == name and &1.arity == arity))

        assert {:erts_internal, :crasher, 6} in list(function.body, false)
      end
    end

    test "call of another function" do
      assert list_after_setup([{:call_ext, 2, {:extfunc, :erlang, :spawn_link, 2}}]) == []
      assert list_after_setup([{:call_ext, 3, {:extfunc, :erlang, :apply, 3}}]) == []
      assert list_after_setup([{:call_ext, 3, {:extfunc, :m, :spawn, 3}}]) == []
    end

    test "registers copied from other registers, also with a type" do
      instructions = [
        {:move, {:atom, :w}, {:y, 0}},
        {:move, nil, {:x, 3}},
        {:put_list, {:x, 0}, {:tr, {:x, 3}, {:t_list, :any, nil}}, {:x, 2}},
        {:move, {:tr, {:y, 0}, {:t_atom, [:w]}}, {:x, 1}},
        {:move, {:atom, :m}, {:x, 0}},
        @spawn
      ]

      assert list(instructions, false) == [{:m, :w, 1}]
    end

    test "literal args" do
      assert list_after_setup([{:move, {:literal, [1, 2]}, {:x, 2}}, @spawn]) == [{:m, :w, 2}]
      assert list_after_setup([{:move, {:literal, [1 | 2]}, {:x, 2}}, @spawn]) == []
      assert list_after_setup([{:move, {:literal, "ab"}, {:x, 2}}, @spawn]) == []
    end

    test "instructions that write no x register keep what's known" do
      for instruction <- [
            {:line, []},
            {:recv_marker_bind, {:x, 5}, {:x, 6}},
            {:test_heap, 2, 1},
            {:try, {:y, 0}, {:f, 5}},
            {:init_yregs, {:list, [{:y, 0}]}},
            {:trim, 1, 0}
          ] do
        assert list_after_setup([instruction, @spawn]) == [{:m, :w, 1}]
      end
    end

    test "a record update keeps what the other registers hold" do
      update = {:update_record, {:atom, :copy}, 3, {:x, 5}, {:x, 5}, {:list, [2, {:x, 6}]}}
      assert list(@setup ++ [update, @spawn], false) == [{:m, :w, 1}]

      overwrite = put_elem(update, 4, {:x, 0})
      assert list(@setup ++ [overwrite, @spawn], false) == []
    end

    test "registers matched with a value" do
      instructions = [
        {:test, :is_eq_exact, {:f, 1}, [{:x, 0}, {:atom, :m}]},
        {:test, :is_eq_exact, {:f, 1}, [{:tr, {:x, 1}, {:t_atom, :any}}, {:atom, :w}]},
        {:test, :is_nil, {:f, 1}, [{:x, 2}]},
        @spawn
      ]

      assert list(instructions, false) == [{:m, :w, 0}]
    end

    test "a register matched with an unknown value keeps what's known" do
      instruction = {:test, :is_eq_exact, {:f, 1}, [{:x, 0}, {:x, 5}]}

      assert list_after_setup([instruction, @spawn]) == [{:m, :w, 1}]
    end

    test "a register written with an unknown value is forgotten" do
      for instruction <- [
            {:move, {:x, 5}, {:x, 0}},
            {:move, {:integer, 1}, {:x, 1}},
            {:put_list, {:x, 0}, {:x, 5}, {:x, 2}},
            {:put_tuple2, {:x, 2}, {:list, [{:x, 0}]}}
          ] do
        assert list_after_setup([instruction, @spawn]) == []
      end
    end

    test "y registers are forgotten when they are cleared or renumbered" do
      for instruction <- [{:trim, 1, 1}, {:init_yregs, {:list, [{:y, 0}]}}] do
        instructions = [
          {:move, {:atom, :w}, {:y, 0}},
          instruction,
          {:move, {:y, 0}, {:x, 1}},
          @spawn
        ]

        assert list_after_setup(instructions) == []
      end
    end

    test "everything is forgotten at a label, a call and an unknown instruction" do
      for instruction <- [{:label, 5}, {:call, 0, {:m, :f, 0}}, {:unknown, {:x, 5}}, :unknown] do
        assert list_after_setup([instruction, @spawn]) == []
      end
    end

    defp list_after_setup(instructions), do: list(@setup ++ instructions, false)
  end

  test "naming_mfas/0" do
    assert naming_mfas() == [
             {Agent, :cast, 4},
             {Agent, :get, 4},
             {Agent, :get, 5},
             {Agent, :get_and_update, 4},
             {Agent, :get_and_update, 5},
             {Agent, :start, 3},
             {Agent, :start, 4},
             {Agent, :start_link, 3},
             {Agent, :start_link, 4},
             {Agent, :update, 4},
             {Agent, :update, 5},
             {Process, :hibernate, 3},
             {Task, :async, 3},
             {Task, :async_stream, 4},
             {Task, :async_stream, 5},
             {Task, :start, 3},
             {Task, :start_link, 3},
             {Task.Supervisor, :async, 4},
             {Task.Supervisor, :async, 5},
             {Task.Supervisor, :async_nolink, 4},
             {Task.Supervisor, :async_nolink, 5},
             {Task.Supervisor, :async_stream, 5},
             {Task.Supervisor, :async_stream, 6},
             {Task.Supervisor, :async_stream_nolink, 5},
             {Task.Supervisor, :async_stream_nolink, 6},
             {Task.Supervisor, :start_child, 4},
             {Task.Supervisor, :start_child, 5},
             {:erlang, :hibernate, 3},
             {:erlang, :spawn, 3},
             {:erlang, :spawn, 4},
             {:erlang, :spawn_link, 3},
             {:erlang, :spawn_link, 4},
             {:erlang, :spawn_monitor, 3},
             {:erlang, :spawn_monitor, 4},
             {:erlang, :spawn_opt, 4},
             {:erlang, :spawn_opt, 5},
             {:erlang, :spawn_request, 3},
             {:erlang, :spawn_request, 4},
             {:erlang, :spawn_request, 5},
             {:proc_lib, :hibernate, 3},
             {:proc_lib, :spawn, 3},
             {:proc_lib, :spawn, 4},
             {:proc_lib, :spawn_link, 3},
             {:proc_lib, :spawn_link, 4},
             {:proc_lib, :spawn_opt, 4},
             {:proc_lib, :spawn_opt, 5},
             {:proc_lib, :start, 3},
             {:proc_lib, :start, 4},
             {:proc_lib, :start, 5},
             {:proc_lib, :start_link, 3},
             {:proc_lib, :start_link, 4},
             {:proc_lib, :start_link, 5},
             {:proc_lib, :start_monitor, 3},
             {:proc_lib, :start_monitor, 4},
             {:proc_lib, :start_monitor, 5},
             {:timer, :apply_after, 4},
             {:timer, :apply_interval, 4},
             {:timer, :apply_repeatedly, 4}
           ]
  end
end
