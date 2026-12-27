defmodule Hologram.Regex.LookbehindLengthsTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Regex.Parser

  # The parser puts in the ids that put/1 needs, and calls it.
  defp lengths(source) do
    {:ok, ast} = Parser.parse(source, [])
    lookbehind_lengths(ast)
  end

  # Returns the lengths of the lookbehinds in pattern order, an outer one before the ones inside it.
  defp lookbehind_lengths({:lookaround, "behind", _negated?, _atomic?, content, lengths}) do
    [lengths | lookbehind_lengths(content)]
  end

  defp lookbehind_lengths(node) when is_tuple(node) do
    node
    |> Tuple.to_list()
    |> lookbehind_lengths()
  end

  defp lookbehind_lengths(nodes) when is_list(nodes) do
    Enum.flat_map(nodes, &lookbehind_lengths/1)
  end

  defp lookbehind_lengths(_value), do: []

  describe "put/1" do
    test "branches of fixed length" do
      assert lengths("(?<=a|bcd)") == [[1, 3]]
    end

    test "an empty branch" do
      assert lengths("(?<=|a)") == [[0, 1]]
    end

    test "a branch of variable length" do
      assert lengths("(?<=a{1,3}|b)") == [[[1, 3], 1]]
    end

    test "the min of the shortest branch" do
      assert lengths("(?<=a?|bc)") == [[[0, 1], [0, 2]]]
    end

    test "branches of a group" do
      assert lengths("(?<=x(?:a|bc))") == [[[2, 3]]]
    end

    test "a repeated item" do
      assert lengths("(?<=(?:ab){2}c{0})") == [[4]]
    end

    test "a line break sequence" do
      assert lengths("(?<=\\R)") == [[[1, 2]]]
    end

    test "an item without a length" do
      assert lengths("(?<=^(?i)(?=abc){2}a)") == [[1]]
    end

    test "a conditional group without a no branch" do
      assert lengths("(a)?(?<=(?(1)bc))") == [[2]]
    end

    test "a conditional group with an assertion" do
      assert lengths("(?<=(?(?<=ab)c|de))") == [[[1, 2]], [2]]
    end

    test "a DEFINE group" do
      assert lengths("(?<=(?(DEFINE)abc)d)") == [[1]]
    end

    test "a branch that (*ACCEPT) ends" do
      assert lengths("(?<=ab(*ACCEPT)c)") == [[2]]
    end

    test "a branch that (*FAIL) ends" do
      assert lengths("(?<=a(*FAIL)c|b)") == [[1, 1]]
    end

    test "a forward reference to a name" do
      assert lengths("(?<=(?&n))(?<n>ab)") == [[2]]
    end

    test "a backreference" do
      assert lengths("(ab?)(?<=\\1)") == [[[1, 2]]]
    end

    test "a call to a number that several groups have" do
      assert lengths("(?<=(?1))(?|(a)|(bc))") == [[1]]
    end

    test "nested lookbehinds" do
      assert lengths("(?<=(?<=ab)(?=(?<=c?))d)") == [[1], [2], [[0, 1]]]
    end

    test "a lookbehind in a group and in a condition" do
      assert lengths("((?<=a))(?(?<=bc)d|(?<=e?))") == [[1], [2], [[0, 1]]]
    end

    test "a repeated lookbehind" do
      assert lengths("(?<=ab)?c") == [[2]]
    end

    test "no lengths for a lookbehind in a DEFINE group of another" do
      assert lengths("(?<=(?(DEFINE)(?<=a)))") == [[0], nil]
    end

    test "no lengths for a lookbehind after (*ACCEPT) in another" do
      assert lengths("(?<=(*ACCEPT)(?<=a))") == [[0], nil]
    end

    test "lengths for a called lookbehind in a DEFINE group" do
      assert lengths("(?<=(?(DEFINE)(?<n>(?<=ab)))(?&n))") == [[0], [2]]
    end

    test "a repeat without a max, which only an older PCRE2 accepts" do
      assert Parser.parse("(?<=a*)", []) == :error
    end
  end
end
