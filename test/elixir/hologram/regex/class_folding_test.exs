defmodule Hologram.Regex.ClassFoldingTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Regex.ClassFolding

  alias Hologram.Regex.Parser

  @everything {:class, false, [{:range, 0, 0x10FFFF}]}

  defp fold(ast, opts \\ []) do
    run(ast, opts, %{ucp: :ucp in opts, unicode: :bytes not in opts})
  end

  defp folded?(node, opts \\ []), do: match?({:class, _negated?, _items}, fold(node, opts))

  # The trees are built by hand from the ones of the classes in them
  defp operation(operator, operands) do
    {:class_operation, operator,
     Enum.map(operands, fn
       source when is_binary(source) -> parse(source)
       node -> node
     end)}
  end

  defp parse(source) do
    {:ok, ast} = Parser.parse(source, [:unicode])

    ast
  end

  describe "run/3" do
    test "replaces an operation that matches everything" do
      either = operation("or", ["[^a]", "[a]"])

      assert fold(either) == @everything
      assert fold(either, [:bytes]) == {:class, false, [{:range, 0, 0xFF}]}
    end

    test "leaves an operation alone that PCRE2 doesn't fold" do
      compound = operation("or", ["[\\x{100}]", "[^\\x{100}]"])

      assert fold(compound) == compound
    end

    test "applies the folding rules" do
      all = "[\\x{0}-\\x{10ffff}]"
      none = "[^\\x{0}-\\x{10ffff}]"

      for {node, expected} <- [
            {operation("or", [all]), true},
            {operation("or", ["[^a]"]), false},
            {operation("or", ["[\\x{100}]", all]), true},
            {operation("and", [all, all]), true},
            {operation("and", [all, "[^a]"]), false},
            {operation("not", [operation("and", ["[a]", "[^a]"])]), true},
            {operation("not", [operation("or", ["[a]", none])]), false},
            {operation("subtract", [all, none]), true},
            {operation("not", [operation("subtract", ["[a]", "[a]"])]), true},
            {operation("xor", ["[^a]", "[a]"]), true},
            {operation("xor", [all, all]), false},
            {operation("not", [operation("xor", ["[a]", "[a]"])]), true}
          ] do
        assert {node, folded?(node)} == {node, expected}
      end
    end

    test "takes a negated set for all high characters outside Unicode mode" do
      assert folded?(operation("or", ["[\\D]", "[\\d]"]), [:bytes])
      assert folded?(operation("or", ["[\\x{0}-\\x{ff}]"]), [:bytes])
      refute folded?(operation("or", ["[\\x{0}-\\x{7f}]", "[\\x{80}-\\x{ff}]"]), [:bytes])
    end

    test "applies caseless and ucp" do
      letter = operation("or", ["[^k]", "[k]"])
      word = operation("or", ["[\\w]", "[\\W]"])

      assert folded?(letter)
      refute folded?(letter, [:caseless])
      assert folded?(word)
      refute folded?(word, [:ucp])
    end

    test "applies an option setting up to the end of its group" do
      letter = operation("or", ["[^k]", "[k]"])
      setting = {:option_setting, false, "i", ""}
      branches = {:alternation, [{:concatenation, [setting, {:literal, ?a}]}, letter]}
      group = {:group, 1, nil, branches}
      option_group = {:option_group, false, "i", "", letter}

      assert fold({:concatenation, [group, letter, option_group]}) ==
               {:concatenation, [group, @everything, option_group]}
    end
  end
end
