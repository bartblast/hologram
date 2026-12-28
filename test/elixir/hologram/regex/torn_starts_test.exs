defmodule Hologram.Regex.TornStartsTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Regex.Parser

  # The parser calls put/3, which puts the start option in front.
  defp skips?(source, opts \\ [:unicode]) do
    case Parser.parse(source, opts) do
      {:ok, {:concatenation, items}} -> {:start_option, "skipsTornStart", nil} in items
      {:ok, _ast} -> false
    end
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

    test "reads the UTF start verb" do
      assert skips?("(*UTF)\\S\\C", [])
      assert skips?("(*UTF)(?=\\W)", [])
      refute skips?("(*UTF)x*", [])
    end

    test "puts nothing without start optimizations" do
      refute skips?("ab\\C+", [:unicode, :no_start_optimize])
      refute skips?("(*NO_START_OPT)ab\\C+")
    end

    test "puts nothing without unicode or \\C" do
      refute skips?("ab\\C+", [])
      refute skips?("ab\\S+")
    end
  end
end
