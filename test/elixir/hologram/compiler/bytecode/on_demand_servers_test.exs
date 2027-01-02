defmodule Hologram.Compiler.Bytecode.OnDemandServersTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.OnDemandServers

  @elixir_sup_starter {:hologram_kernel, :start_elixir_sup, 0}
  @erl_signal_server_starter {:hologram_kernel, :start_erl_signal_server, 0}
  @global_name_server_starter {:hologram_kernel, :start_global_name_server, 0}
  @kernel_sup_starter {:hologram_kernel, :start_kernel_sup, 0}

  describe "starter/1" do
    test "names of the servers started on demand" do
      for {name, expected} <- [
            elixir_sup: @elixir_sup_starter,
            erl_signal_server: @erl_signal_server_starter,
            global_name_server: @global_name_server_starter,
            kernel_sup: @kernel_sup_starter
          ] do
        {module, function, arity} = starter = starter(name)

        assert starter == expected
        assert Code.ensure_loaded?(module)
        assert function_exported?(module, function, arity)
      end
    end

    test "other atoms" do
      for atom <- [:kernel_safe_sup, nil, Kernel] do
        assert starter(atom) == nil
      end
    end
  end

  describe "starters/1" do
    test "atom operand" do
      instructions = [:return, {:move, {:atom, :kernel_sup}, {:x, 0}}]

      assert starters(instructions) == [@kernel_sup_starter]
    end

    test "atom operand in a list of operands" do
      instructions = [{:put_tuple2, {:x, 0}, {:list, [{:atom, :a}, {:atom, :kernel_sup}]}}]

      assert starters(instructions) == [@kernel_sup_starter]
    end

    test "atom in a literal" do
      for term <- [
            {:local, :kernel_sup},
            [:a, :kernel_sup],
            [:a | :kernel_sup],
            %{kernel_sup: 1},
            %{a: [{:kernel_sup}]}
          ] do
        assert starters([{:move, {:literal, term}, {:x, 0}}]) == [@kernel_sup_starter]
      end
    end

    test "name used more than once" do
      instructions = [
        {:move, {:atom, :kernel_sup}, {:x, 0}},
        {:move, {:literal, [:kernel_sup, {:local, :kernel_sup}]}, {:x, 1}}
      ]

      assert starters(instructions) == [@kernel_sup_starter]
    end

    test "names of two servers" do
      instructions = [
        {:move, {:atom, :kernel_sup}, {:x, 0}},
        {:move, {:literal, {:local, :erl_signal_server}}, {:x, 1}}
      ]

      assert starters(instructions) == [@erl_signal_server_starter, @kernel_sup_starter]
    end

    test "other atoms and terms" do
      assert starters([]) == []

      assert starters([
               :return,
               {:move, {:atom, :kernel_safe_sup}, {:x, 0}},
               {:move, {:literal, ["kernel_sup", %{a: 1.0}]}, {:x, 0}},
               {:move, nil, {:x, 0}}
             ]) == []
    end

    test "function called kernel_sup" do
      assert starters([{:call_ext, 0, {:extfunc, :kernel_sup, :kernel_sup, 0}}]) == []
    end
  end
end
