defmodule Hologram.Regex.TornStartsTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Regex.Parser

  # The parser calls put/3, which puts the start options in front, but other ones can come between
  # them.
  defp start_options(source, opts) do
    {:ok, ast} = Parser.parse(source, opts)

    case ast do
      {:concatenation, items} -> for {:start_option, name, value} <- items, do: {name, value}
      _fallback -> []
    end
  end

  defp min_length(source, opts \\ [:unicode]) do
    source
    |> start_options(opts)
    |> Enum.find_value(fn {name, value} -> name == "minLength" && value end)
  end

  defp skips?(source, opts \\ [:unicode]) do
    {"skipsTornStart", nil} in start_options(source, opts)
  end

  describe "put/3" do
    test "tells that a match can't start inside a character when its first character is known" do
      assert skips?("a\\C")
      assert skips?("(?i)é\\C")
      assert skips?("(?=a)\\C")
      assert skips?("(a|ab)\\C")
    end

    test "tells it when the first bytes of a match are known" do
      assert skips?("\\S\\C")
      assert skips?("a\\C|b\\C")
      assert skips?("(?=\\S)\\C")
      assert skips?("a?b\\C")
    end

    test "doesn't tell it when a match can start with anything" do
      refute skips?("\\C")
      refute skips?("^\\C")
      refute skips?("a?\\C")
      refute skips?("a|\\C")
    end

    test "doesn't tell it at items that PCRE2 gives up at" do
      refute skips?("[^a]\\C")
      refute skips?("\\p{L}\\C")
      refute skips?("(?(?=a)a|b)\\C")
    end

    test "looks past ^ without multiline, but not with it" do
      assert skips?("(?:^|\\K)(*COMMIT)a\\C")
      refute skips?("(?:^|\\K)(*COMMIT)a\\C", [:multiline, :unicode])
    end

    test "forgets the first character at an optional backreference right after it or other backreferences" do
      assert skips?("()(*COMMIT)a\\1\\C")
      refute skips?("()(*COMMIT)a\\1?\\C")
      refute skips?("()(*COMMIT)a(?i)\\1*\\C")
      assert skips?("()(*COMMIT)a\\1+\\C")
      refute skips?("()(*COMMIT)a\\1+\\1?\\C")
      refute skips?("()(*COMMIT)a\\1{2}\\1*\\C")
      assert skips?("()(*COMMIT)ab\\1?\\C")
    end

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
      assert skips?("(*UTF)\\S\\C", [])
      assert min_length("(*UTF)a\\C+", []) == 2
    end

    test "puts nothing without start optimizations" do
      assert start_options("ab\\C+", [:unicode, :no_start_optimize]) == []

      assert start_options("(*NO_START_OPT)ab\\C+", [:unicode]) == [{"NO_START_OPT", nil}]
    end

    test "puts nothing without unicode or \\C" do
      assert start_options("ab\\C+", []) == []
      assert start_options("ab\\S+", [:unicode]) == []
    end
  end
end
