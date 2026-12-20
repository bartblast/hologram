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

    test "map_size/1", %{context: context} do
      assert {:exact, "Type.isMap(x0)", _context} = check(context, :map_size, [{:x, 0}])
      assert {:never_raises, ^context} = check(context, :map_size, [{:literal, %{}}])
      assert {:always_raises, ^context} = check(context, :map_size, [{:atom, :a}])
    end

    test "is_map_key/2", %{context: context} do
      assert {:exact, "Type.isMap(x1)", new_context} =
               check(context, :is_map_key, [{:x, 0}, {:x, 1}])

      assert new_context.registers == MapSet.new([{:x, 0}, {:x, 1}])

      assert {:never_raises, _context} =
               check(context, :is_map_key, [{:x, 0}, {:literal, %{a: 1}}])

      assert {:always_raises, ^context} = check(context, :is_map_key, [{:x, 0}, nil])
    end

    test "map_get/2 with registers", %{context: context} do
      assert {:exact, "Type.isMap(x1) && Type.mapHas(x1, x0)", _context} =
               check(context, :map_get, [{:x, 0}, {:x, 1}])
    end

    test "map_get/2 with a literal key", %{context: context} do
      assert {:exact, "Type.isMap(x0) && Type.mapHas(x0, c0)", new_context} =
               check(context, :map_get, [{:atom, :a}, {:x, 0}])

      assert Map.has_key?(new_context.constants, :a)
    end

    test "map_get/2 with a literal map", %{context: context} do
      assert {:exact, "Type.mapHas(c0, x0)", new_context} =
               check(context, :map_get, [{:x, 0}, {:literal, %{a: 1}}])

      assert Map.has_key?(new_context.constants, %{a: 1})
      assert {:always_raises, ^context} = check(context, :map_get, [{:x, 0}, {:atom, :a}])
    end

    test "map_get/2 with literals", %{context: context} do
      assert {:never_raises, ^context} =
               check(context, :map_get, [{:atom, :a}, {:literal, %{a: 1}}])

      assert {:always_raises, ^context} =
               check(context, :map_get, [{:atom, :b}, {:literal, %{a: 1}}])
    end

    test "byte_size/1 and bit_size/1", %{context: context} do
      for name <- [:byte_size, :bit_size] do
        assert {:exact, "Type.isBitstring(x0)", _context} = check(context, name, [{:x, 0}])
        assert {:never_raises, ^context} = check(context, name, [{:literal, <<1::3>>}])
        assert {:always_raises, ^context} = check(context, name, [{:integer, 1}])
      end
    end

    test "node/1", %{context: context} do
      assert {:exact, check, _context} = check(context, :node, [{:x, 0}])
      assert check == "(Type.isPid(x0) || Type.isPort(x0) || Type.isReference(x0))"
      assert {:always_raises, ^context} = check(context, :node, [{:atom, :a}])
    end

    test "not/1", %{context: context} do
      assert {:exact, "Type.isBoolean(x0)", _context} = check(context, :not, [{:x, 0}])
      assert {:never_raises, ^context} = check(context, :not, [{:atom, true}])
      assert {:always_raises, ^context} = check(context, :not, [{:atom, :a}])
    end

    test "and/2, or/2 and xor/2", %{context: context} do
      for name <- [:and, :or, :xor] do
        assert {:exact, "Type.isBoolean(x0) && Type.isBoolean(x1)", _context} =
                 check(context, name, [{:x, 0}, {:x, 1}])

        assert {:exact, "Type.isBoolean(x0)", _context} =
                 check(context, name, [{:x, 0}, {:atom, false}])

        assert {:always_raises, ^context} = check(context, name, [{:x, 0}, {:atom, :a}])
      end
    end

    test "is_function/2", %{context: context} do
      assert {:exact, "Type.isInteger(x1) && x1 >= 0", new_context} =
               check(context, :is_function, [{:x, 0}, {:x, 1}])

      assert new_context.registers == MapSet.new([{:x, 0}, {:x, 1}])

      assert {:never_raises, _context} = check(context, :is_function, [{:x, 0}, {:integer, 0}])

      for arity <- [{:integer, -1}, {:float, 1.0}, {:atom, :a}] do
        assert {:always_raises, ^context} = check(context, :is_function, [{:x, 0}, arity])
      end
    end

    test "number bifs", %{context: context} do
      for name <- [:abs, :ceil, :floor, :round, :trunc, :-, :+] do
        assert {:exact, "Type.isNumber(x0)", _context} = check(context, name, [{:x, 0}])
        assert {:never_raises, ^context} = check(context, name, [{:float, 1.5}])
        assert {:never_raises, ^context} = check(context, name, [{:integer, -1}])
        assert {:always_raises, ^context} = check(context, name, [{:atom, :a}])
      end
    end

    test "band/2, bor/2 and bxor/2", %{context: context} do
      for name <- [:band, :bor, :bxor] do
        assert {:exact, "Type.isInteger(x0) && Type.isInteger(x1)", _context} =
                 check(context, name, [{:x, 0}, {:x, 1}])

        assert {:exact, "Type.isInteger(x0)", _context} =
                 check(context, name, [{:x, 0}, {:integer, 9_007_199_254_740_992}])

        assert {:always_raises, ^context} = check(context, name, [{:float, 1.0}, {:x, 0}])
      end
    end

    test "bnot/1", %{context: context} do
      assert {:exact, "Type.isInteger(x0)", _context} = check(context, :bnot, [{:x, 0}])
      assert {:never_raises, ^context} = check(context, :bnot, [{:integer, 1}])
      assert {:always_raises, ^context} = check(context, :bnot, [{:float, 1.0}])
    end

    test "div/2 and rem/2", %{context: context} do
      for name <- [:div, :rem] do
        assert {:exact, "Type.isInteger(x0) && Type.isInteger(x1) && x1 !== 0", new_context} =
                 check(context, name, [{:x, 0}, {:x, 1}])

        assert new_context.registers == MapSet.new([{:x, 0}, {:x, 1}])

        for divisor <- [7, -7, 9_007_199_254_740_992] do
          assert {:exact, "Type.isInteger(x0)", _context} =
                   check(context, name, [{:x, 0}, {:integer, divisor}])
        end

        assert {:exact, "Type.isInteger(x0) && x0 !== 0", _context} =
                 check(context, name, [{:integer, 7}, {:x, 0}])

        assert {:never_raises, ^context} = check(context, name, [{:integer, 7}, {:integer, 2}])

        for args <- [[{:x, 0}, {:integer, 0}], [{:x, 0}, {:float, 1.0}], [{:float, 1.0}, {:x, 0}]] do
          assert {:always_raises, ^context} = check(context, name, args)
        end
      end
    end

    test "a literal a predicate folds is never interned", %{context: context} do
      assert {:exact, _check, new_context} =
               check(context, :element, [{:integer, 1}, {:x, 0}])

      assert new_context.constants == context.constants
    end

    test "+/2, -/2 and */2", %{context: context} do
      for name <- [:+, :-, :*] do
        assert {:partial, "Type.isNumber(x0) && Type.isNumber(x1)", new_context} =
                 check(context, name, [{:x, 0}, {:x, 1}])

        assert new_context.registers == MapSet.new([{:x, 0}, {:x, 1}])

        for literal <- [{:integer, 0}, {:float, 1.0e308}] do
          assert {:partial, "Type.isNumber(x0)", _context} =
                   check(context, name, [{:x, 0}, literal])
        end

        assert check(context, name, [{:float, 1.0e308}, {:integer, 0}]) == :none
        assert {:always_raises, ^context} = check(context, name, [{:atom, :a}, {:x, 0}])
      end
    end

    test "//2", %{context: context} do
      assert {:partial,
              "Type.isNumber(x0) && Type.isNumber(x1) && " <>
                "(Type.isFloat(x1) ? Type.floatToNumber(x1) !== 0 : x1 !== 0)", new_context} =
               check(context, :/, [{:x, 0}, {:x, 1}])

      assert new_context.registers == MapSet.new([{:x, 0}, {:x, 1}])

      for divisor <- [{:integer, 2}, {:integer, -9_007_199_254_740_992}, {:float, 1.0e-308}] do
        assert {:partial, "Type.isNumber(x0)", _context} = check(context, :/, [{:x, 0}, divisor])
      end

      assert {:partial,
              "Type.isNumber(x0) && (Type.isFloat(x0) ? Type.floatToNumber(x0) !== 0 : x0 !== 0)",
              _context} = check(context, :/, [{:integer, 0}, {:x, 0}])

      assert check(context, :/, [{:float, 1.0e308}, {:float, 0.5}]) == :none

      for divisor <- [{:integer, 0}, {:float, 0.0}, {:float, -0.0}, {:atom, :a}] do
        assert {:always_raises, ^context} = check(context, :/, [{:x, 0}, divisor])
      end

      assert {:always_raises, ^context} = check(context, :/, [{:atom, :a}, {:x, 0}])
    end

    test "float/1", %{context: context} do
      assert {:partial, "Type.isNumber(x0)", _context} = check(context, :float, [{:x, 0}])
      assert check(context, :float, [{:integer, 1}]) == :none
      assert {:always_raises, ^context} = check(context, :float, [{:atom, :a}])
    end

    test "bsl/2 and bsr/2", %{context: context} do
      for name <- [:bsl, :bsr] do
        assert {:partial, "Type.isInteger(x0) && Type.isInteger(x1)", _context} =
                 check(context, name, [{:x, 0}, {:x, 1}])

        assert {:partial, "Type.isInteger(x0)", _context} =
                 check(context, name, [{:x, 0}, {:integer, 2}])

        assert check(context, name, [{:integer, 1}, {:integer, 2}]) == :none
        assert {:always_raises, ^context} = check(context, name, [{:x, 0}, {:float, 1.0}])
      end
    end

    test "binary_part/3 with registers", %{context: context} do
      assert {:exact,
              "Type.isBinary(x0) && Type.isInteger(x1) && Type.isInteger(x2) && " <>
                "x1 >= 0 && x1 <= Bitstring.byteCount(x0) && " <>
                "x2 >= -x1 && x2 <= Bitstring.byteCount(x0) - x1", new_context} =
               check(context, :binary_part, [{:x, 0}, {:x, 1}, {:x, 2}])

      assert new_context.registers == MapSet.new([{:x, 0}, {:x, 1}, {:x, 2}])
      assert new_context.constants == context.constants
    end

    test "binary_part/3 with a literal start or length", %{context: context} do
      assert {:exact,
              "Type.isBinary(x0) && 2 <= Bitstring.byteCount(x0) && " <>
                "-1 <= Bitstring.byteCount(x0) - 2", new_context} =
               check(context, :binary_part, [{:x, 0}, {:integer, 2}, {:integer, -1}])

      assert new_context.constants == context.constants

      assert {:exact,
              "Type.isBinary(x0) && Type.isInteger(x1) && x1 >= 0 && " <>
                "x1 <= Bitstring.byteCount(x0) && " <>
                "9007199254740992n >= -x1 && 9007199254740992n <= Bitstring.byteCount(x0) - x1",
              _context} =
               check(context, :binary_part, [{:x, 0}, {:x, 1}, {:integer, 9_007_199_254_740_992}])

      for start <- [-1, -9_007_199_254_740_992] do
        assert {:always_raises, ^context} =
                 check(context, :binary_part, [{:x, 0}, {:integer, start}, {:x, 1}])
      end
    end

    test "binary_part/3 with a literal binary", %{context: context} do
      assert {:exact, "Type.isInteger(x0) && Type.isInteger(x1) && " <> relation, _context} =
               check(context, :binary_part, [{:literal, "abc"}, {:x, 0}, {:x, 1}])

      assert relation == "x0 >= 0 && x0 <= 3 && x1 >= -x0 && x1 <= 3 - x0"

      assert {:exact, "Type.isInteger(x0) && x0 >= -1 && x0 <= 2", _context} =
               check(context, :binary_part, [{:literal, "abc"}, {:integer, 1}, {:x, 0}])

      for start <- [4, 9_007_199_254_740_992] do
        assert {:always_raises, ^context} =
                 check(context, :binary_part, [{:literal, "abc"}, {:integer, start}, {:x, 0}])
      end
    end

    test "binary_part/3 with literals only", %{context: context} do
      for {start, length} <- [{0, 0}, {0, 3}, {3, 0}, {3, -3}, {1, 2}, {2, -2}] do
        assert {:never_raises, ^context} =
                 check(context, :binary_part, [
                   {:literal, "abc"},
                   {:integer, start},
                   {:integer, length}
                 ])
      end

      for {start, length} <- [{-1, 0}, {4, 0}, {0, 4}, {1, 3}, {3, -4}, {0, -1}] do
        assert {:always_raises, ^context} =
                 check(context, :binary_part, [
                   {:literal, "abc"},
                   {:integer, start},
                   {:integer, length}
                 ])
      end
    end

    test "binary_part/3 with a literal of the wrong type", %{context: context} do
      for args <- [
            [{:literal, <<1::3>>}, {:x, 0}, {:x, 1}],
            [{:x, 0}, {:float, 0.0}, {:x, 1}],
            [{:x, 0}, {:x, 1}, {:atom, :a}]
          ] do
        assert {:always_raises, ^context} = check(context, :binary_part, args)
      end
    end

    test "a bif with no check", %{context: context} do
      assert check(context, :<, [{:x, 0}, {:x, 1}]) == :none
      assert check(context, :hd, [{:x, 0}, {:x, 1}]) == :none
    end
  end
end
