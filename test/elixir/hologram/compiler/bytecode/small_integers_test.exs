defmodule Hologram.Compiler.Bytecode.SmallIntegersTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.SmallIntegers

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context

  @max 9_007_199_254_740_991

  setup do
    [context: Context.new(%BeamFile{module: :m, exports: MapSet.new(), functions: []})]
  end

  describe "literal/1" do
    test "an integer in the safe range is a number" do
      assert literal(0) == "0"
      assert literal(-5) == "-5"
      assert literal(@max) == "9007199254740991"
      assert literal(-@max) == "-9007199254740991"
    end

    test "an integer beyond the safe range is a BigInt" do
      assert literal(@max + 1) == "9007199254740992n"
      assert literal(-@max - 1) == "-9007199254740992n"
    end
  end

  describe "operands/2" do
    test "two registers", %{context: context} do
      assert {:ok, ["x0", "y1"], check, new_context} = operands(context, [{:x, 0}, {:y, 1}])

      assert check == ~s/typeof x0 === "number" && typeof y1 === "number"/
      assert new_context.registers == MapSet.new([{:x, 0}, {:y, 1}])
    end

    test "a register with a type", %{context: context} do
      assert {:ok, ["x0", "x1"], check, new_context} =
               operands(context, [{:tr, {:x, 0}, {:t_integer, :any}}, {:x, 1}])

      assert check == ~s/typeof x0 === "number" && typeof x1 === "number"/
      assert new_context.registers == MapSet.new([{:x, 0}, {:x, 1}])
    end

    test "the same register twice is checked once", %{context: context} do
      assert {:ok, ["x0", "x0"], ~s/typeof x0 === "number"/, _context} =
               operands(context, [{:x, 0}, {:tr, {:x, 0}, :any}])
    end

    test "a literal on either side needs no check and no constant", %{context: context} do
      assert {:ok, ["x0", "5"], ~s/typeof x0 === "number"/, right_context} =
               operands(context, [{:x, 0}, {:integer, 5}])

      assert {:ok, ["5", "x0"], ~s/typeof x0 === "number"/, left_context} =
               operands(context, [{:integer, 5}, {:x, 0}])

      assert right_context.constants == %{}
      assert left_context.constants == %{}
    end

    test "a negative literal", %{context: context} do
      assert {:ok, ["x0", "-5"], _check, _context} =
               operands(context, [{:x, 0}, {:integer, -5}])
    end

    test "literals at the safe limits", %{context: context} do
      assert {:ok, ["x0", "9007199254740991"], _check, _context} =
               operands(context, [{:x, 0}, {:integer, @max}])

      assert {:ok, ["x0", "-9007199254740991"], _check, _context} =
               operands(context, [{:x, 0}, {:integer, -@max}])
    end

    test "literals past the safe limits", %{context: context} do
      assert operands(context, [{:x, 0}, {:integer, @max + 1}]) == :error
      assert operands(context, [{:integer, -@max - 1}, {:x, 0}]) == :error
    end

    test "two literals", %{context: context} do
      assert operands(context, [{:integer, 1}, {:integer, 2}]) == :error
    end

    test "operands that can't be small integers", %{context: context} do
      for operand <- [{:atom, :a}, {:float, 1.0}, {:literal, {1}}, nil, {:fr, 0}] do
        assert operands(context, [{:x, 0}, operand]) == :error
        assert operands(context, [operand, {:x, 0}]) == :error
      end
    end
  end

  describe "ordering/3" do
    test "each comparison has its runtime function", %{context: context} do
      assert {"Interpreter.isLess(x0, y1)", new_context} =
               ordering(context, :<, [{:x, 0}, {:y, 1}])

      assert new_context.registers == MapSet.new([{:x, 0}, {:y, 1}])

      assert {"Interpreter.isAtLeast(x0, y1)", _context} =
               ordering(context, :>=, [{:x, 0}, {:y, 1}])
    end

    test "a register with a type", %{context: context} do
      assert {"Interpreter.isLess(x0, x1)", _context} =
               ordering(context, :<, [{:tr, {:x, 0}, {:t_integer, :any}}, {:x, 1}])
    end

    test "integer literals in the safe range need no constant", %{context: context} do
      assert {"Interpreter.isLess(x0, 9007199254740991)", right_context} =
               ordering(context, :<, [{:x, 0}, {:integer, @max}])

      assert {"Interpreter.isLess(-5, x0)", left_context} =
               ordering(context, :<, [{:integer, -5}, {:x, 0}])

      assert {"Interpreter.isLess(1, 2)", both_context} =
               ordering(context, :<, [{:integer, 1}, {:integer, 2}])

      assert right_context.constants == %{}
      assert left_context.constants == %{}
      assert both_context.constants == %{}
    end

    test "any other literal is a constant", %{context: context} do
      for operand <- [{:integer, @max + 1}, {:float, 1.0}, {:atom, :a}, {:literal, {1}}, nil] do
        assert {"Interpreter.isLess(x0, c0)", _context} =
                 ordering(context, :<, [{:x, 0}, operand])

        assert {"Interpreter.isLess(c0, x0)", _context} =
                 ordering(context, :<, [operand, {:x, 0}])
      end
    end
  end
end
