defmodule Hologram.Compiler.Bytecode.KernelSupervisorTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.KernelSupervisor

  describe "named?/1" do
    test "atom operand" do
      assert named?([:return, {:move, {:atom, :kernel_sup}, {:x, 0}}])
    end

    test "atom operand in a list of operands" do
      assert named?([{:put_tuple2, {:x, 0}, {:list, [{:atom, :a}, {:atom, :kernel_sup}]}}])
    end

    test "atom in a literal" do
      for term <- [
            {:local, :kernel_sup},
            [:a, :kernel_sup],
            [:a | :kernel_sup],
            %{kernel_sup: 1},
            %{a: [{:kernel_sup}]}
          ] do
        assert named?([{:move, {:literal, term}, {:x, 0}}])
      end
    end

    test "other atoms and terms" do
      refute named?([])

      refute named?([
               :return,
               {:move, {:atom, :kernel_safe_sup}, {:x, 0}},
               {:move, {:literal, ["kernel_sup", %{a: 1.0}]}, {:x, 0}},
               {:move, nil, {:x, 0}}
             ])
    end

    test "function called kernel_sup" do
      refute named?([{:call_ext, 0, {:extfunc, :kernel_sup, :kernel_sup, 0}}])
    end
  end

  test "starter/0" do
    {module, function, arity} = starter()

    assert Code.ensure_loaded?(module)
    assert function_exported?(module, function, arity)
  end
end
