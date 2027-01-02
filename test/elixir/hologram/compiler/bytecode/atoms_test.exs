defmodule Hologram.Compiler.Bytecode.AtomsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.Atoms

  describe "list/1" do
    test "atom operand" do
      assert list([:return, {:move, {:atom, :a}, {:x, 0}}]) == [:a]
    end

    test "atom operand in a list of operands" do
      assert list([{:put_tuple2, {:x, 0}, {:list, [{:atom, :b}, {:atom, :a}]}}]) == [:a, :b]
    end

    test "atom in a literal" do
      for {term, expected} <- [
            {{:a, 1}, [:a]},
            {[:a, "b"], [:a]},
            {[:a | :b], [:a, :b]},
            {%{a: :b}, [:a, :b]},
            {%{a: [{:b}]}, [:a, :b]}
          ] do
        assert {term, list([{:move, {:literal, term}, {:x, 0}}])} == {term, expected}
      end
    end

    test "atom used more than once" do
      instructions = [
        {:move, {:atom, :a}, {:x, 0}},
        {:move, {:literal, [:a, {:a}]}, {:x, 1}}
      ]

      assert list(instructions) == [:a]
    end

    test "names in a call and labels" do
      instructions = [{:call_ext, 1, {:extfunc, :io, :format, 1}}, {:label, 1}]
      assert list(instructions) == []
    end

    test "no instructions" do
      assert list([]) == []
    end
  end
end
