defmodule Hologram.Compiler.Bytecode.GuardChecksTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.GuardChecks

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context

  setup do
    [context: Context.new(%BeamFile{module: :m, exports: MapSet.new(), functions: []})]
  end

  describe "check/3" do
    test "hd/1 and tl/1 of a register", %{context: context} do
      for name <- [:hd, :tl] do
        assert {:exact, check, new_context} = check(context, name, [{:x, 0}])
        assert check == "Type.isList(x0) && !Type.isEmptyList(x0)"
        assert new_context.registers == MapSet.new([{:x, 0}])
      end
    end

    test "hd/1 and tl/1 of a literal", %{context: context} do
      for name <- [:hd, :tl] do
        assert {:never_raises, ^context} = check(context, name, [{:literal, [1]}])
        assert {:never_raises, ^context} = check(context, name, [{:literal, [1 | :t]}])
        assert {:always_raises, ^context} = check(context, name, [nil])
        assert {:always_raises, ^context} = check(context, name, [{:atom, :a}])
      end
    end

    test "length/1 of a register with a type", %{context: context} do
      assert {:exact, "Type.isProperList(y1)", _context} =
               check(context, :length, [{:tr, {:y, 1}, :any}])
    end

    test "length/1 of a literal", %{context: context} do
      assert {:never_raises, ^context} = check(context, :length, [nil])
      assert {:never_raises, ^context} = check(context, :length, [{:literal, [1, 2]}])
      assert {:always_raises, ^context} = check(context, :length, [{:literal, [1 | :t]}])
      assert {:always_raises, ^context} = check(context, :length, [{:integer, 1}])
    end

    test "tuple_size/1", %{context: context} do
      assert {:exact, "Type.isTuple(x0)", _context} = check(context, :tuple_size, [{:x, 0}])
      assert {:never_raises, ^context} = check(context, :tuple_size, [{:literal, {}}])
      assert {:always_raises, ^context} = check(context, :tuple_size, [nil])
    end

    test "element/2 with registers", %{context: context} do
      assert {:exact, check, new_context} = check(context, :element, [{:x, 0}, {:y, 0}])

      assert check ==
               "Type.isInteger(x0) && Type.isTuple(y0) && x0 >= 1 && x0 <= Type.tupleSize(y0)"

      assert new_context.registers == MapSet.new([{:x, 0}, {:y, 0}])
    end

    test "element/2 with a literal index", %{context: context} do
      assert {:exact, "Type.isTuple(x0) && Type.tupleSize(x0) >= 2", _context} =
               check(context, :element, [{:integer, 2}, {:x, 0}])

      assert {:exact, "Type.isTuple(x0) && Type.tupleSize(x0) >= 9007199254740992n", _context} =
               check(context, :element, [{:integer, 9_007_199_254_740_992}, {:x, 0}])

      for index <- [{:integer, 0}, {:integer, -1}, {:float, 1.0}, {:atom, :a}] do
        assert {:always_raises, ^context} = check(context, :element, [index, {:x, 0}])
      end
    end

    test "element/2 with a literal tuple", %{context: context} do
      assert {:exact, "Type.isInteger(x0) && x0 >= 1 && x0 <= 2", _context} =
               check(context, :element, [{:x, 0}, {:literal, {:a, :b}}])

      assert {:always_raises, ^context} = check(context, :element, [{:x, 0}, {:atom, :a}])
    end

    test "element/2 with literals", %{context: context} do
      assert {:never_raises, ^context} =
               check(context, :element, [{:integer, 2}, {:literal, {:a, :b}}])

      assert {:always_raises, ^context} =
               check(context, :element, [{:integer, 3}, {:literal, {:a, :b}}])
    end

    test "a literal is never interned", %{context: context} do
      assert {:exact, _check, new_context} =
               check(context, :element, [{:integer, 1}, {:x, 0}])

      assert new_context.constants == context.constants
    end

    test "a bif with no check", %{context: context} do
      assert check(context, :binary_part, [{:x, 0}, {:integer, 0}, {:integer, 1}]) == :none
      assert check(context, :hd, [{:x, 0}, {:x, 1}]) == :none
    end
  end
end
