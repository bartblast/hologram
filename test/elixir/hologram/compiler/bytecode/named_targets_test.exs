defmodule Hologram.Compiler.Bytecode.NamedTargetsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.NamedTargets

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.MFARunners

  # The registers of spawn(m, w, [x0]), without the call.
  @setup [
    {:put_list, {:x, 0}, nil, {:x, 2}},
    {:move, {:atom, :w}, {:x, 1}},
    {:move, {:atom, :m}, {:x, 0}}
  ]

  @spawn {:call_ext, 3, {:extfunc, :erlang, :spawn, 3}}

  describe "list/1" do
    test "each external call instruction" do
      mfa = {:extfunc, :erlang, :spawn, 3}

      assert list_after_setup([{:call_ext, 3, mfa}]) == [{:m, :w, 1}]
      assert list_after_setup([{:call_ext_last, 3, mfa, 0}]) == [{:m, :w, 1}]
      assert list_after_setup([{:call_ext_only, 3, mfa}]) == [{:m, :w, 1}]
    end

    test "functions that run the one their args name, with the module at the index they take it" do
      for {module, function, arity, index} <- [
            {:erlang, :hibernate, 3, 0},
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
            {:proc_lib, :hibernate, 3, 0},
            {:proc_lib, :spawn, 3, 0},
            {:rpc, :call, 4, 1},
            {:rpc, :multicall, 4, 0},
            {:rpc, :multicall, 4, 1},
            {:timer, :apply_after, 4, 1},
            {:timer, :apply_interval, 4, 1},
            {:timer, :apply_repeatedly, 4, 1},
            {Process, :hibernate, 3, 0},
            {Task, :async, 3, 0}
          ] do
        instructions = [
          {:put_list, {:integer, 1}, nil, {:x, index + 2}},
          {:move, {:atom, :w}, {:x, index + 1}},
          {:move, {:atom, :m}, {:x, index}},
          {:call_ext, arity, {:extfunc, module, function, arity}}
        ]

        assert list(instructions) == [{:m, :w, 1}]
      end
    end

    test "functions that put an argument in front of the args list" do
      for {module, function, arity, index} <- [
            {Agent, :cast, 4, 1},
            {Agent, :get, 4, 1},
            {Agent, :get_and_update, 5, 1},
            {Agent, :update, 4, 1},
            {Task, :async_stream, 5, 1},
            {Task.Supervisor, :async_stream, 5, 2},
            {Task.Supervisor, :async_stream_nolink, 6, 2}
          ] do
        instructions = [
          {:put_list, {:integer, 1}, nil, {:x, index + 2}},
          {:move, {:atom, :w}, {:x, index + 1}},
          {:move, {:atom, :m}, {:x, index}},
          {:call_ext, arity, {:extfunc, module, function, arity}}
        ]

        assert list(instructions) == [{:m, :w, 2}]
      end
    end

    test "functions that take a tuple, as a literal" do
      for {module, function, arity, setup, targets} <- [
            {Registry, :dispatch, 3, [{:move, {:literal, {:m, :w, [1]}}, {:x, 2}}],
             [{:m, :w, 2}]},
            {Registry, :dispatch, 4, [{:move, {:literal, {:m, :w, [1]}}, {:x, 2}}],
             [{:m, :w, 2}]},
            {:rpc, :pmap, 3,
             [{:move, {:literal, [1, 2]}, {:x, 1}}, {:move, {:literal, {:m, :w}}, {:x, 0}}],
             [{:m, :w, 3}]},
            {:rpc, :parallel_eval, 1,
             [{:move, {:literal, [{:m, :w, [1]}, :other, {:m, :v, []}]}, {:x, 0}}],
             [{:m, :w, 1}, {:m, :v, 0}]}
          ] do
        call = {:call_ext, arity, {:extfunc, module, function, arity}}

        assert list(Enum.concat(setup, [call])) == targets
      end
    end

    test "functions that take a tuple, built from registers" do
      args = {:put_list, {:y, 0}, nil, {:x, 3}}
      mfa_elements = {:list, [{:atom, :m}, {:atom, :w}, {:x, 3}]}

      assert list([
               args,
               {:put_tuple2, {:x, 2}, mfa_elements},
               {:call_ext, 3, {:extfunc, Registry, :dispatch, 3}}
             ]) == [{:m, :w, 2}]

      assert list([
               {:put_list, {:y, 0}, nil, {:x, 1}},
               {:put_tuple2, {:x, 0}, {:list, [{:atom, :m}, {:atom, :w}]}},
               {:call_ext, 3, {:extfunc, :rpc, :pmap, 3}}
             ]) == [{:m, :w, 2}]

      # The second tuple is a literal in the tail.
      assert list([
               args,
               {:put_tuple2, {:x, 3}, mfa_elements},
               {:put_list, {:x, 3}, {:literal, [{:m, :v, []}]}, {:x, 0}},
               {:call_ext, 1, {:extfunc, :rpc, :parallel_eval, 1}}
             ]) == [{:m, :w, 1}, {:m, :v, 0}]
    end

    test "parallel_eval/1 with a list built from registers, not all known" do
      call = {:call_ext, 1, {:extfunc, :rpc, :parallel_eval, 1}}
      tuple = {:put_tuple2, {:x, 3}, {:list, [{:atom, :m}, {:atom, :w}, nil]}}

      assert list([
               tuple,
               {:put_list, {:x, 5}, nil, {:x, 0}},
               {:put_list, {:x, 3}, {:x, 0}, {:x, 0}},
               call
             ]) == [{:m, :w, 0}]

      assert list([tuple, {:put_list, {:x, 3}, {:x, 5}, {:x, 0}}, call]) == []
    end

    test "a tuple keeps what its registers held when it was built" do
      assert list([
               {:move, {:atom, :w}, {:x, 1}},
               {:put_tuple2, {:x, 2}, {:list, [{:atom, :m}, {:x, 1}, nil]}},
               {:move, {:atom, :other}, {:x, 1}},
               {:call_ext, 3, {:extfunc, Registry, :dispatch, 3}}
             ]) == [{:m, :w, 1}]
    end

    test "functions that take a tuple, with a part that isn't known" do
      for elements <- [
            [{:x, 5}, {:atom, :w}, nil],
            [{:atom, :m}, {:x, 5}, nil],
            [{:atom, :m}, {:atom, :w}, {:x, 5}],
            [{:atom, :m}, {:atom, :w}]
          ] do
        assert list([
                 {:put_tuple2, {:x, 2}, {:list, elements}},
                 {:call_ext, 3, {:extfunc, Registry, :dispatch, 3}}
               ]) == []
      end

      assert list([
               {:move, {:literal, {:m, :w}}, {:x, 0}},
               {:call_ext, 3, {:extfunc, :rpc, :pmap, 3}}
             ]) == []
    end

    test "spawn_request/4 whose third argument is unknown" do
      instructions = [
        {:move, {:atom, :m}, {:x, 0}},
        {:move, {:atom, :w}, {:x, 1}},
        {:call_ext, 4, {:extfunc, :erlang, :spawn_request, 4}}
      ]

      assert list(instructions) == []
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

      assert list(instructions) == [{:erts_internal, :crasher, 6}]
    end

    test "OTP's functions that spawn on another node" do
      {:erlang, binary, _file} = :code.get_object_code(:erlang)
      %BeamFile{functions: functions} = BeamFile.read(binary)

      for {name, arity} <- [spawn_monitor: 4, spawn_opt: 5] do
        function = Enum.find(functions, &(&1.name == name and &1.arity == arity))

        assert {:erts_internal, :crasher, 6} in list(function.body)
      end
    end

    test "function that runs the one its args name, as a literal" do
      for {{module, function, args}, targets} <- [
            {{:timer, :tc, [:m, :w, [1]]}, [{:timer, :tc, 3}, {:m, :w, 1}]},
            {{:erlang, :apply, [:m, :w, [1]]}, [{:erlang, :apply, 3}, {:m, :w, 1}]},
            {{Registry, :dispatch, [:r, :k, {:m, :w, [1]}]},
             [{Registry, :dispatch, 3}, {:m, :w, 2}]},
            {{:timer, :tc, [:proc_lib, :spawn, [:m, :w, [1]]]},
             [{:timer, :tc, 3}, {:proc_lib, :spawn, 3}, {:m, :w, 1}]},
            {{:timer, :tc, [:m, 1, [1]]}, [{:timer, :tc, 3}]}
          ] do
        assert list([
                 {:move, {:literal, args}, {:x, 2}},
                 {:move, {:atom, function}, {:x, 1}},
                 {:move, {:atom, module}, {:x, 0}},
                 @spawn
               ]) == targets
      end
    end

    # What erlc makes of spawn(timer, tc, [m, w, [X]]).
    test "function that runs the one its args name, with its args built from registers" do
      assert list([
               {:put_list, {:x, 0}, nil, {:x, 0}},
               {:put_list, {:x, 0}, nil, {:x, 0}},
               {:put_list, {:atom, :w}, {:x, 0}, {:x, 0}},
               {:put_list, {:atom, :m}, {:x, 0}, {:x, 2}},
               {:move, {:atom, :tc}, {:x, 1}},
               {:move, {:atom, :timer}, {:x, 0}},
               @spawn
             ]) == [{:timer, :tc, 3}, {:m, :w, 1}]
    end

    test "front arg that takes the place of a module" do
      # Agent.get(A, erlang, apply, [w, [1]])
      assert list([
               {:move, {:literal, [:w, [1]]}, {:x, 3}},
               {:move, {:atom, :apply}, {:x, 2}},
               {:move, {:atom, :erlang}, {:x, 1}},
               {:call_ext, 4, {:extfunc, Agent, :get, 4}}
             ]) == [{:erlang, :apply, 3}]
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

      assert list(instructions) == [{:m, :w, 1}]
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
      assert list_after_setup([update, @spawn]) == [{:m, :w, 1}]

      overwrite = put_elem(update, 4, {:x, 0})
      assert list_after_setup([overwrite, @spawn]) == []
    end

    test "registers matched with a value" do
      instructions = [
        {:test, :is_eq_exact, {:f, 1}, [{:x, 0}, {:atom, :m}]},
        {:test, :is_eq_exact, {:f, 1}, [{:tr, {:x, 1}, {:t_atom, :any}}, {:atom, :w}]},
        {:test, :is_nil, {:f, 1}, [{:x, 2}]},
        @spawn
      ]

      assert list(instructions) == [{:m, :w, 0}]
    end

    test "a register matched with a literal tuple" do
      instructions = [
        {:test, :is_eq_exact, {:f, 1}, [{:x, 2}, {:literal, {:m, :w, [1]}}]},
        {:call_ext, 3, {:extfunc, Registry, :dispatch, 3}}
      ]

      assert list(instructions) == [{:m, :w, 2}]
    end

    test "swapped registers" do
      # The known value goes to the other register, and the unknown one replaces it.
      assert list_after_setup([{:swap, {:x, 0}, {:x, 5}}, @spawn]) == []

      assert list_after_setup([
               {:swap, {:x, 0}, {:x, 5}},
               {:swap, {:x, 5}, {:x, 0}},
               @spawn
             ]) == [{:m, :w, 1}]

      assert list_after_setup([{:swap, {:x, 0}, {:x, 1}}, @spawn]) == [{:w, :m, 1}]
      assert list_after_setup([{:swap, {:x, 5}, {:x, 6}}, @spawn]) == [{:m, :w, 1}]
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

    test "instructions that write only their destination" do
      # Each writes the register given to it.
      for instruction <- [
            &{:get_tuple_element, {:x, 7}, 1, &1},
            &{:get_hd, {:x, 7}, &1},
            &{:get_tl, {:x, 7}, &1},
            &{:get_list, {:x, 7}, &1, {:x, 6}},
            &{:get_list, {:x, 7}, {:x, 6}, &1},
            &{:get_map_elements, {:f, 1}, {:x, 7},
             {:list, [{:atom, :a}, &1, {:atom, :b}, {:x, 6}]}},
            &{:get_map_elements, {:f, 1}, {:x, 7},
             {:list, [{:atom, :a}, {:x, 6}, {:atom, :b}, &1]}},
            &{:bif, :hd, {:f, 0}, [{:x, 7}], &1},
            &{:gc_bif, :length, {:f, 0}, 3, [{:x, 7}], &1}
          ] do
        assert list_after_setup([instruction.({:x, 5}), @spawn]) == [{:m, :w, 1}]

        for index <- 0..2 do
          assert list_after_setup([instruction.({:x, index}), @spawn]) == []
        end
      end
    end

    test "a register read from a map by a key in another register" do
      # The key is the args list, which stays.
      instruction = {:get_map_elements, {:f, 1}, {:x, 7}, {:list, [{:x, 2}, {:x, 5}]}}

      assert list_after_setup([instruction, @spawn]) == [{:m, :w, 1}]
    end

    test "tests that write no register keep what's known" do
      for instruction <- [
            {:test, :is_tuple, {:f, 1}, [{:x, 0}]},
            {:test, :test_arity, {:f, 1}, [{:x, 0}, 2]},
            {:test, :is_lt, {:f, 1}, [{:x, 0}, {:x, 1}]}
          ] do
        assert list_after_setup([instruction, @spawn]) == [{:m, :w, 1}]
      end
    end

    test "everything is forgotten at a test that writes a register" do
      for instruction <- [
            {:test, :bs_get_utf8, {:f, 1}, [{:x, 7}, 3, {:field_flags, 0}, {:x, 0}]},
            {:test, :bs_start_match3, {:f, 1}, 3, [{:x, 7}], {:x, 0}}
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

    defp list_after_setup(instructions), do: list(@setup ++ instructions)
  end

  test "naming_mfas/0" do
    assert naming_mfas() == MFARunners.functions()
  end
end
