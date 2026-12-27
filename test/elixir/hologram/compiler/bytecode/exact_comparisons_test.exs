defmodule Hologram.Compiler.Bytecode.ExactComparisonsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.ExactComparisons

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context

  setup do
    [context: context(:m), elixir_context: context(MyModule)]
  end

  defp context(module) do
    Context.new(%BeamFile{module: module, exports: MapSet.new(), functions: []})
  end

  defp js(context, operands, negated?) do
    assert {:ok, js, _new_context} = condition(context, operands, negated?)
    js
  end

  describe "condition/3" do
    test "an atom", %{context: context} do
      assert {:ok, "x0 === c0", new_context} = condition(context, [{:x, 0}, {:atom, :a}], false)

      assert new_context.constants == %{a: {"c0", ~s/Type.atom("a")/}}
      assert new_context.registers == MapSet.new([{:x, 0}])

      assert js(context, [{:x, 0}, {:atom, :a}], true) == "x0 !== c0"
    end

    test "an integer", %{context: context} do
      assert {:ok, "x0 === -5", new_context} =
               condition(context, [{:x, 0}, {:integer, -5}], false)

      assert new_context.constants == %{}

      assert js(context, [{:x, 0}, {:integer, -5}], true) == "x0 !== -5"

      big = {:integer, 9_007_199_254_740_992}
      assert js(context, [{:x, 0}, big], false) == "x0 === 9007199254740992n"
    end

    test "an empty list", %{context: context} do
      for operand <- [nil, {:literal, []}] do
        assert {:ok, "Type.isEmptyList(x0)", new_context} =
                 condition(context, [{:x, 0}, operand], false)

        assert new_context.constants == %{}

        assert js(context, [{:x, 0}, operand], true) == "!Type.isEmptyList(x0)"
      end
    end

    test "a tuple", %{context: context} do
      operands = [{:x, 0}, {:literal, {:ok, 0, []}}]

      check =
        "Type.isTupleOfSize(x0, 3) && Type.tupleGet(x0, 0) === c0 && " <>
          "Type.tupleGet(x0, 1) === 0 && Type.isEmptyList(Type.tupleGet(x0, 2))"

      assert {:ok, ^check, new_context} = condition(context, operands, false)

      # Only the atom is interned, not the tuple.
      assert new_context.constants == %{ok: {"c0", ~s/Type.atom("ok")/}}

      assert js(context, operands, true) == "!(#{check})"
    end

    test "an empty tuple", %{context: context} do
      operands = [{:x, 0}, {:literal, {}}]
      check = "Type.isTupleOfSize(x0, 0)"

      assert js(context, operands, false) == check
      assert js(context, operands, true) == "!(#{check})"
    end

    test "a tuple with a big integer", %{context: context} do
      assert js(context, [{:x, 0}, {:literal, {9_007_199_254_740_992}}], false) ==
               "Type.isTupleOfSize(x0, 1) && " <>
                 "Type.tupleGet(x0, 0) === 9007199254740992n"
    end

    test "a tuple of the largest size and one above it", %{context: context} do
      assert js(context, [{:x, 0}, {:literal, {127, 0, 0, 1}}], false) ==
               "Type.isTupleOfSize(x0, 4) && Type.tupleGet(x0, 0) === 127 && " <>
                 "Type.tupleGet(x0, 1) === 0 && Type.tupleGet(x0, 2) === 0 && " <>
                 "Type.tupleGet(x0, 3) === 1"

      assert condition(context, [{:x, 0}, {:literal, {1, 2, 3, 4, 5}}], false) == :error
    end

    test "the name of a node without distribution matches the client's node name too", %{
      context: context
    } do
      operands = [{:x, 0}, {:atom, :nonode@nohost}]

      assert {:ok, "(x0 === c0 || x0 === c1)", new_context} = condition(context, operands, false)

      assert new_context.constants == %{
               hologram_client: {"c1", ~s/Type.atom("hologram_client")/},
               nonode@nohost: {"c0", ~s/Type.atom("nonode@nohost")/}
             }

      assert js(context, operands, true) == "(x0 !== c0 && x0 !== c1)"

      assert js(context, Enum.reverse(operands), false) == "(x0 === c0 || x0 === c1)"
      assert js(context, Enum.reverse(operands), true) == "(x0 !== c0 && x0 !== c1)"
    end

    test "the name of a node without distribution in a tuple", %{context: context} do
      operands = [{:x, 0}, {:literal, {:nonode@nohost, 1}}]

      check =
        "Type.isTupleOfSize(x0, 2) && " <>
          "(Type.tupleGet(x0, 0) === c0 || Type.tupleGet(x0, 0) === c1) && " <>
          "Type.tupleGet(x0, 1) === 1"

      assert js(context, operands, false) == check
      assert js(context, operands, true) == "!(#{check})"
    end

    test "the name of a node without distribution matches only itself in an Elixir module", %{
      elixir_context: context
    } do
      operands = [{:x, 0}, {:atom, :nonode@nohost}]

      assert js(context, operands, false) == "x0 === c0"
      assert js(context, operands, true) == "x0 !== c0"

      assert js(context, [{:x, 0}, {:literal, {:nonode@nohost, 1}}], false) ==
               "Type.isTupleOfSize(x0, 2) && Type.tupleGet(x0, 0) === c0 && " <>
                 "Type.tupleGet(x0, 1) === 1"
    end

    test "the client's node name matches only itself", %{context: context} do
      assert js(context, [{:x, 0}, {:atom, :hologram_client}], false) == "x0 === c0"
    end

    test "a constant on the left", %{context: context} do
      assert js(context, [{:atom, :a}, {:x, 0}], false) == "x0 === c0"
      assert js(context, [{:integer, 5}, {:x, 0}], true) == "x0 !== 5"
      assert js(context, [nil, {:x, 0}], false) == "Type.isEmptyList(x0)"

      assert js(context, [{:literal, {1}}, {:x, 0}], false) ==
               "Type.isTupleOfSize(x0, 1) && Type.tupleGet(x0, 0) === 1"
    end

    test "an atom and an integer given as literals", %{context: context} do
      assert js(context, [{:x, 0}, {:literal, :a}], false) == "x0 === c0"
      assert js(context, [{:x, 0}, {:literal, 5}], false) == "x0 === 5"
    end

    test "a register with a type", %{context: context} do
      assert js(context, [{:tr, {:y, 1}, :any}, {:atom, :a}], false) == "y1 === c0"
      assert js(context, [{:atom, :a}, {:tr, {:y, 1}, :any}], false) == "y1 === c0"
    end

    test "constants on both sides", %{context: context} do
      assert js(context, [{:atom, :a}, {:integer, 5}], false) == "c0 === 5"
      assert js(context, [{:integer, 5}, {:atom, :a}], false) == "c0 === c1"
      assert js(context, [{:atom, :a}, {:float, 1.0}], false) == "c0 === c1"
    end

    test "no constant that can be checked in place", %{context: context} do
      operands = [
        {:x, 1},
        {:tr, {:x, 1}, :any},
        {:float, 0.0},
        {:literal, 0.0},
        {:literal, "a"},
        {:literal, %{}},
        {:literal, [1]},
        {:literal, {:a, 0.0}},
        {:literal, {:a, "a"}},
        {:literal, {:a, [1]}},
        {:literal, {:a, %{}}},
        {:literal, {:a, {}}}
      ]

      for operand <- operands, negated? <- [false, true] do
        assert condition(context, [{:x, 0}, operand], negated?) == :error
        assert condition(context, [operand, {:x, 0}], negated?) == :error
      end
    end

    test "an alias atom is recorded as a named module", %{
      context: context,
      elixir_context: elixir_context
    } do
      for operand <- [{:atom, MyOtherModule}, {:literal, {:ok, MyOtherModule}}] do
        assert {:ok, _js, new_context} = condition(elixir_context, [{:x, 0}, operand], false)
        assert new_context.calls == MapSet.new([{:module, MyOtherModule}])

        assert {:ok, _js, new_context} = condition(context, [{:x, 0}, operand], false)
        assert new_context.calls == MapSet.new()
      end
    end
  end

  describe "matched_atoms/2" do
    test "the name of a node without distribution in an Erlang module", %{context: context} do
      assert matched_atoms(context, :nonode@nohost) == [:nonode@nohost, :hologram_client]
    end

    test "the name of a node without distribution in an Elixir module", %{
      elixir_context: context
    } do
      assert matched_atoms(context, :nonode@nohost) == [:nonode@nohost]
    end

    test "any other atom", %{context: context} do
      assert matched_atoms(context, :a) == [:a]
      assert matched_atoms(context, :hologram_client) == [:hologram_client]
    end
  end
end
