defmodule Hologram.Regex.NeededCharacterTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Regex.Parser

  # The parser calls put/2, which puts the start option in front. Returns the character, with an i
  # after it when its case variants count too.
  defp needed(source, opts \\ []) do
    case Parser.parse(source, opts) do
      {:ok, {:concatenation, [{:start_option, "neededCaselessCharacter", code_point} | _rest]}} ->
        <<code_point::utf8, ?i>>

      {:ok, {:concatenation, [{:start_option, "neededCharacter", code_point} | _rest]}} ->
        <<code_point::utf8>>

      {:ok, _ast} ->
        nil
    end
  end

  describe "put/2" do
    test "finds the last character that every match has" do
      assert needed("a+b") == "b"
      assert needed("a+bc") == "c"
      assert needed("a+b\\d") == "b"
      assert needed("a+bc?") == "b"
      assert needed("a+b\\w*") == "b"
      assert needed("\\s*,\\s*") == ","
      assert needed("a+(b)") == "b"
      assert needed("a+(?:b)") == "b"
      assert needed("a+(?>b)") == "b"
      assert needed("a+(?i:x)?(?-i:b)") == "b"
      assert needed("a+b+") == "b"
      assert needed("a+(?:bc?)+") == "b"
      assert needed("a+b{2}") == "b"
      assert needed("a+[b]") == "b"
    end

    test "counts a limited repeat that can vary in length" do
      assert needed("a?b") == "b"
      assert needed("a??b") == "b"
      assert needed("a{1,9}b") == "b"
      assert needed("(a?){20}b") == "b"
      assert needed("(\\w{1,9}){1,9}@") == "@"
    end

    test "finds nothing in a pattern without a repeat that can vary before the character" do
      assert needed("ab") == nil
      assert needed("ab+") == nil
      assert needed("(?:ab+)+") == nil
      assert needed("a{9}b") == nil
      assert needed("(?:a{2}){3}b") == nil
    end

    test "counts a repeat in a part that a match can go without" do
      assert needed("(?:a+)?b") == "b"
      assert needed("(?=.*a)b") == "b"
      assert needed("(?:a|c+)b") == "b"
      assert needed("(?(?=a+)c|d)b") == "b"
    end

    test "counts a call as a repeat" do
      assert needed("a(?R)?b") == "b"
      assert needed("(a)(?1)b") == "b"
    end

    test "doesn't count a character that a match can go without" do
      assert needed("a+b?") == nil
      assert needed("a+b*") == nil
      assert needed("a+b{0}") == nil
      assert needed("a+(?:bc)?") == nil
      assert needed("a+(?:b|c)") == nil
      assert needed("a+(?|b|c)") == nil
      assert needed("a+(?=b)") == nil
      assert needed("a+(?!b)") == nil
      assert needed("a+(?<=b)") == nil
      assert needed("a+(?<!b)") == nil
      assert needed("(a)+(?(1)b|c)") == nil
      assert needed("a+(?(DEFINE)b)") == nil
      assert needed("a+|b") == nil
      assert needed("a+[bc]") == nil
      assert needed("a+[^b]") == nil
      assert needed("a+[b-c]") == nil
    end

    test "finds nothing with (*ACCEPT)" do
      assert needed("a+(*ACCEPT)b") == nil
      assert needed("a+(?:(*ACCEPT)|c)b") == nil
      assert needed("a+b(?(DEFINE)(*ACCEPT))") == nil
    end

    test "finds nothing with \\C" do
      assert needed("\\C+b") == nil
      assert needed("a+b(?=\\C)") == nil
    end

    test "finds nothing with start optimizations off" do
      assert needed("(*NO_START_OPT)a+b") == nil
      assert needed("a+b", [:no_start_optimize]) == nil
    end

    test "tells whether case matters" do
      assert needed("a+b", [:caseless]) == "bi"
      assert needed("a+(?i)b") == "bi"
      assert needed("(?i)a+(?-i)b") == "b"
      assert needed("(?i)a+(?^)b") == "b"
      assert needed("(?i)a+(?s-i)b") == "b"
      assert needed("a+(?i:b)") == "bi"
      assert needed("a+(?i:c)b") == "b"
      assert needed("a+((?i)c)b") == "b"
      assert needed("a+(?:c|(?i)d)b") == "b"
      assert needed("a+(?=(?i)c)b") == "b"
      assert needed("(?i)a+(?-i:c)b") == "bi"
    end
  end
end
