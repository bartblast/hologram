defmodule Hologram.Regex.MinimumLengthTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Regex.Parser

  # The parser calls put/3, which puts the start option in front.
  defp min_length(source, opts \\ [:unicode]) do
    case Parser.parse(source, opts) do
      {:ok, {:concatenation, items}} ->
        Enum.find_value(items, fn item ->
          match?({:start_option, "minLength", _length}, item) && elem(item, 2)
        end)

      {:ok, _ast} ->
        nil
    end
  end

  describe "put/3" do
    test "gives the least number of characters" do
      assert min_length("a\\C{2}") == 3
      assert min_length("\\S*\\C{2}") == 2
      assert min_length("ab?c\\C+") == 3
      assert min_length("(?:ab|cde)\\C+") == 3
      assert min_length("^(?=ab)cd\\b\\C+") == 3
    end

    test "leaves out a least number of characters below 2" do
      assert min_length("\\C+") == nil
      assert min_length("a?\\C+") == nil
      assert min_length("a\\C*") == nil
    end

    test "gives none with a single byte that isn't repeated, or repeated once with a limit" do
      assert min_length("\\Cab") == nil
      assert min_length("(?:\\C|ab)cd") == nil
      assert min_length("\\C{1,2}ab") == nil
      assert min_length("\\C+ab") == 3
      assert min_length("\\C{2}ab") == 4
      assert min_length("\\C{0,2}ab") == 2
    end

    test "multiplies the length of a repeated group" do
      assert min_length("(ab){3}\\C+") == 7
      assert min_length("(?:ab){3,}\\C+") == 7
      assert min_length("(?:ab)?\\C{2}") == 2
      assert min_length("(ab){0}\\C{2}") == 2
    end

    test "takes a conditional without a second branch for nothing" do
      assert min_length("(?(?=a)ab|cde)\\C+") == 3
      assert min_length("(?(?=a)ab)\\C{2}") == 2
    end

    test "adds the lengths of called groups" do
      assert min_length("(ab)(?1)\\C+") == 5
      assert min_length("(?:(?1))\\C+(ab)") == 5
      assert min_length("(?<n>ab)(?&n)\\C+") == 5
    end

    test "takes the first group of a call to a name" do
      assert min_length("(?<n>abc)(?<n>d)(?&n)\\C+", [:unicode, :dupnames]) == 8
    end

    test "adds the lengths of backreferences" do
      assert min_length("(ab)\\1\\C+") == 5
      assert min_length("(ab)\\1{2}\\C+") == 7
      assert min_length("(ab)\\1?\\C+") == 3
    end

    test "takes the shortest group of a backreference to a name" do
      assert min_length("(?<n>abc)(?<n>d)\\k<n>\\C+", [:unicode, :dupnames]) == 6
    end

    test "ignores a branch that calls or references a group around it, except for the first one" do
      assert min_length("(aaa|b\\1?)\\C*") == 3
      assert min_length("(aaa|b(?1))\\C*") == 3
      assert min_length("(b\\1?|aaa)\\C*") == nil
    end

    test "ignores a branch where a call to its own group is copied" do
      assert min_length("(aaaa|b(?1){1,2})\\C*") == 4
      assert min_length("(aaaa|b(?1){2,})\\C*") == 4
      assert min_length("(aaaa|b(?1){2,}+)\\C*") == 4
      assert min_length("(aaaa|bb(?:(?1)){2})\\C*") == 4
      assert min_length("(aaaa|bb(?:(?1){1}))\\C*") == 4
      assert min_length("(aaaa|bb(?:(?1){1}?))\\C*") == 4
    end

    test "counts a branch where a group is around the call to its own group" do
      assert min_length("(aaaa|bb(?1)+)\\C*") == 2
      assert min_length("(aaaa|bb(?1)*)\\C*") == 2
      assert min_length("(aaaa|bb(?1){1,2}+)\\C*") == 2
      assert min_length("(aaaa|bb(?1){2}+)\\C*") == 2
      assert min_length("(aaaa|bb(?:(?1)){1}+)\\C*") == 2
      assert min_length("(aaaa|bb(?:(?1)){2}+)\\C*") == 2
      assert min_length("(aaaa|bb(?:(?1)){2,}+)\\C*") == 2
      assert min_length("(aaaa|bb(?:(?1){1}+))\\C*") == 2
    end

    test "multiplies the length of a repeated call" do
      assert min_length("(ab)(?1){2,}\\C+") == 7
      assert min_length("(ab)(?1){2}+\\C+") == 7
      assert min_length("(ab)(?1)+\\C+") == 3
    end

    test "looks at a call in a possessive repeat on its own" do
      assert min_length("(?1){1}+(?1)(aaa|b\\1?)\\C*") == 5
      assert min_length("(?1)(?:(?1)){1}+(aaa|b\\1?)\\C*") == 5
    end

    test "gives none with a repeated backreference to a group with a single byte" do
      assert min_length("(\\C)?\\1*(aaa|b\\2?)\\C*") == nil
    end

    test "forgets the lengths of the groups after a referenced group" do
      assert min_length("(c\\2|b\\1?)(b\\2|aa)\\C*") == 3
    end

    test "takes a backreference to groups with the same number for nothing" do
      assert min_length("(?|(ab)|(cd))\\1\\C+") == 3
      assert min_length("(?|(ab)|cd)\\1\\C+") == 5
    end

    test "gives none with (*ACCEPT)" do
      assert min_length("ab\\C+(*ACCEPT)") == nil
    end

    test "gives none with a backreference to a group above 128" do
      assert min_length(String.duplicate("(a)", 128) <> "\\128\\C+") == 130
      assert min_length(String.duplicate("(a)", 129) <> "\\129\\C+") == nil
    end

    test "gives none after 1000 groups" do
      assert min_length("(?:(?:ab){499}){2}\\C+") == 1997
      assert min_length("(?:(?:ab){500}){2}\\C+") == nil
    end

    test "gives at most 65535" do
      assert min_length("(?:a{300}){300}\\C+") == 65_535
    end

    test "reads the UTF start verb" do
      assert min_length("(*UTF)a\\C+", []) == 2
    end

    test "gives it for a backreference inside the group that it points to" do
      for opts <- [[], [:unicode]] do
        assert min_length("(aa|b\\1?)", opts) == 2
        assert min_length("(?<n>aa|b\\k<n>?)", opts) == 2
        assert min_length("(?<n>aa|b(?P=n)?)", opts) == 2
        assert min_length("(aa|b\\g{-1}?)", opts) == 2
        assert min_length("(aa|b\\g1?)", opts) == 2
        assert min_length("(aa|b\\g{1}?)", opts) == 2
      end
    end

    test "gives it for groups that reference each other" do
      assert min_length("(aa|b\\2?)(ccc|d\\1)", []) == 4
      assert min_length("(aa|b\\g{+1}?)(ccc|d\\1)", []) == 4
    end

    test "gives it for a backreference to a group that calls the one around it" do
      assert min_length("(aaaa|b(?2))(cccccc|d\\1|e)\\1", []) == 7
      assert min_length("(?1)(aaaa|bb(?2))(cccc|d\\1?)", []) == 8
    end

    test "gives it for a call to a group around it that the match isn't in" do
      assert min_length("(?2)(x|(bbbb|c(?1)))", []) == 5
      assert min_length("(x|(bbbb|c(?1)))(?2)", []) == 5
      assert min_length("(?&p)(?<e>x|(?<p>bbbb|c(?&e)))", []) == 5
      assert min_length("(?2)(x|(bbbb|c(?1)))(z)\\3", []) == 7
    end

    test "counts a group that is only in itself through calls" do
      assert min_length("(aaa|b(?1))", []) == 3
      assert min_length("(aaa|b(?1)?)(c)\\2", []) == 3
      assert min_length("(aaa|b(?1))(c)\\2", []) == 5
    end

    test "gives none for a backreference outside the group that it points to" do
      assert min_length("(ab)\\1", []) == nil
      assert min_length("(ab|c)\\1?d", []) == nil
      assert min_length("\\1(ab)", []) == nil
    end

    test "counts a single byte as a character without unicode" do
      assert min_length("(aa|\\C\\1?)\\C", []) == 3
      assert min_length("(aa|b\\1?)\\C{1,2}", []) == 3
      assert min_length("(aa|\\C\\1?)\\C") == nil
      assert min_length("(aa|b\\1?)\\C{1,2}") == nil
    end

    test "gives it for a risky pattern" do
      assert min_length("(?:a|aa){30}", []) == 30
      assert min_length("(?:a|aa){30}") == 30
      assert min_length("(ab)(?1)", []) == 4
      assert min_length("(aa|b\\1?)(a+)+$", []) == 3
      assert min_length("(?:a|aa){30}\\C+") == 31
    end

    test "gives a least number of characters of 1 for a risky pattern" do
      assert min_length("(a+)+$", []) == 1
      assert min_length("(a|a)*$", []) == nil
    end

    test "gives the same for a risky pattern with and without auto-possessification" do
      cases = [
        {"(a+)+b+c", 3},
        {"(a|a)*b{2,}c?d", 3},
        {"(?:a|aa){30}\\d+x*", 31},
        {"(a+b*)+$", 1},
        {"(\\w+\\s*)+(\\d{3,}-)\\2", 9}
      ]

      for {source, length} <- cases do
        assert {source, min_length(source, [])} == {source, length}

        assert {source, min_length("(*NO_AUTO_POSSESS)" <> source, [])} == {source, length}
      end
    end

    test "puts nothing without start optimizations" do
      assert min_length("ab\\C+", [:unicode, :no_start_optimize]) == nil
      assert min_length("(*NO_START_OPT)ab\\C+") == nil
      assert min_length("(aa|b\\1?)", [:no_start_optimize]) == nil
      assert min_length("(*NO_START_OPT)(aa|b\\1?)", []) == nil
      assert min_length("(?:a|aa){30}", [:no_start_optimize]) == nil
      assert min_length("(*NO_START_OPT)(?:a|aa){30}", []) == nil
    end

    test "puts nothing without unicode or \\C" do
      assert min_length("ab\\C+", []) == nil
      assert min_length("ab\\S+") == nil
    end
  end
end
