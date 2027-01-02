defmodule Hologram.ExJsConsistency.Erlang.UnicodeUtilTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/unicode_util_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  # Wraps the term in more lists than JS recursion goes.
  defp nested(term), do: Enum.reduce(1..50_000, term, fn _index, acc -> [acc] end)

  describe "gc/1" do
    test "empty binary" do
      assert :unicode_util.gc("") == []
    end

    test "empty list" do
      assert :unicode_util.gc([]) == []
    end

    test "nested empty data" do
      assert :unicode_util.gc([[], ""]) == []
    end

    test "single-character binary" do
      assert :unicode_util.gc("a") == [?a | ""]
    end

    test "single-character list" do
      assert :unicode_util.gc([?a]) == [?a]
    end

    test "ASCII binary" do
      assert :unicode_util.gc("ab") == [?a | "b"]
    end

    test "ASCII list" do
      assert :unicode_util.gc([?a, ?b]) == [?a, ?b]
    end

    test "non-ASCII binary" do
      assert :unicode_util.gc("日本") == [0x65E5 | "本"]
    end

    test "non-ASCII list" do
      assert :unicode_util.gc([0x65E5, 0x672C]) == [0x65E5, 0x672C]
    end

    test "Latin-1 character before one outside Latin-1" do
      assert :unicode_util.gc("é日") == [0x00E9 | "日"]
    end

    test "CRLF in a binary" do
      assert :unicode_util.gc("\r\na") == [[?\r, ?\n] | "a"]
    end

    test "CRLF in a list" do
      assert :unicode_util.gc([?\r, ?\n, ?a]) == [[?\r, ?\n], ?a]
    end

    test "CRLF split between a character and a binary" do
      assert :unicode_util.gc([?\r, "\na"]) == [[?\r, ?\n] | "a"]
    end

    test "CR at the end" do
      assert :unicode_util.gc([?\r]) == [?\r]
    end

    test "CR before another character" do
      assert :unicode_util.gc("\ra") == [?\r | "a"]
    end

    test "CR before a binary in a list" do
      assert :unicode_util.gc([?\r, "a"]) == [?\r, "a"]
    end

    test "LF before a CR" do
      assert :unicode_util.gc([?\n, ?\r]) == [?\n, ?\r]
    end

    test "control character before a combining mark" do
      assert :unicode_util.gc([?\n, 0x0301]) == [?\n, 0x0301]
    end

    test "combining mark in a binary" do
      assert :unicode_util.gc("e\u0301a") == [[?e, 0x0301] | "a"]
    end

    test "combining mark in a list" do
      assert :unicode_util.gc([?e, 0x0301, ?a]) == [[?e, 0x0301], ?a]
    end

    test "combining marks after a character outside Latin-1" do
      assert :unicode_util.gc([0x65E5, 0x0301, 0x0302, ?a]) == [[0x65E5, 0x0301, 0x0302], ?a]
    end

    test "pictographs joined by a zero width joiner" do
      assert :unicode_util.gc([0x1F468, 0x200D, 0x1F469, ?a]) == [[0x1F468, 0x200D, 0x1F469], ?a]
    end

    test "pictographs that aren't joined" do
      assert :unicode_util.gc([0x1F468, 0x1F469]) == [0x1F468, 0x1F469]
    end

    test "flag" do
      assert :unicode_util.gc([0x1F1F5, 0x1F1F1, 0x1F1F5]) == [[0x1F1F5, 0x1F1F1], 0x1F1F5]
    end

    test "Indic conjunct" do
      assert :unicode_util.gc([0x0915, 0x094D, 0x0937, ?a]) == [[0x0915, 0x094D, 0x0937], ?a]
    end

    test "Indic consonant with a spacing mark" do
      assert :unicode_util.gc([0x0915, 0x093F, 0x0937]) == [[0x0915, 0x093F], 0x0937]
    end

    test "parts of a Hangul syllable" do
      assert :unicode_util.gc([0x1100, 0x1161, 0x11A8, ?a]) == [[0x1100, 0x1161, 0x11A8], ?a]
    end

    test "Hangul syllable with a trailing part" do
      assert :unicode_util.gc([0xAC00, 0x11A8, ?a]) == [[0xAC00, 0x11A8], ?a]
    end

    test "Hangul syllable that can't take a vowel part" do
      assert :unicode_util.gc([0xAC01, 0x1161]) == [0xAC01, 0x1161]
    end

    test "character that joins the next one" do
      assert :unicode_util.gc([0x0600, ?a, ?b]) == [[0x0600, ?a], ?b]
    end

    test "character that joins the next one, before a control character" do
      assert :unicode_util.gc([0x0600, ?\n]) == [0x0600, ?\n]
    end

    test "character that joins the next one, at the end" do
      assert :unicode_util.gc([0x0600]) == [0x0600]
    end

    test "nested list first" do
      assert :unicode_util.gc([[?a, ?b], ?c]) == [?a, ?b, ?c]
    end

    test "nested lists" do
      assert :unicode_util.gc([[[?a]], [[?b]]]) == [?a, ?b]
    end

    test "nested list after a Latin-1 character" do
      assert :unicode_util.gc([?a, [[?b], ?c]]) == [?a, ?b, ?c]
    end

    test "binaries in a list" do
      assert :unicode_util.gc(["ab", "cd"]) == [?a, "b", "cd"]
    end

    test "binary as the tail of a list" do
      assert :unicode_util.gc([?a | "b"]) == [?a | "b"]
    end

    test "cluster across nested data" do
      assert :unicode_util.gc(["e", [0x0301], ?a]) == [[?e, 0x0301], ?a]
    end

    test "control character before a nested list" do
      assert :unicode_util.gc([0, [[?a]]]) == [0, ?a]
    end

    # The data isn't valid, and both sides raise on the next call.
    @tag server_only: "the client leaves the rest as it is"
    test "control character before a nested list that starts with an integer that isn't a character, flattens the rest" do
      assert :unicode_util.gc([0, [[-1]]]) == [0, -1]
    end

    test "deeply nested character" do
      result =
        [?a]
        |> nested()
        |> :unicode_util.gc()

      assert result == [?a]
    end

    test "deeply nested data after a Latin-1 character" do
      assert :unicode_util.gc([?a, nested([?b])]) == [?a, ?b]
    end

    test "deeply nested combining mark" do
      assert :unicode_util.gc([?e, nested([0x0301])]) == [[?e, 0x0301]]
    end

    test "invalid byte first in a binary" do
      assert :unicode_util.gc(<<255, 97>>) == {:error, <<255, 97>>}
    end

    test "invalid byte first in a list" do
      assert :unicode_util.gc([[<<255>>], ?a]) == {:error, [<<255>>, ?a]}
    end

    test "invalid byte after a Latin-1 character in a binary" do
      assert :unicode_util.gc(<<97, 255>>) == [?a | <<255>>]
    end

    test "invalid byte after a Latin-1 character in a list" do
      assert :unicode_util.gc([?a, <<255>>]) == [?a | <<255>>]
    end

    test "invalid byte after a character outside Latin-1" do
      assert :unicode_util.gc(<<196, 128, 255>>) == [0x0100 | <<255>>]
    end

    test "invalid byte after a combining mark" do
      assert :unicode_util.gc(<<101, 204, 129, 255>>) == [[?e, 0x0301], <<255>>]
    end

    test "invalid byte after a character that joins the next one" do
      assert :unicode_util.gc(<<216, 128, 255>>) == [0x0600 | <<255>>]
    end

    test "invalid byte after a character joined by the one before it" do
      assert :unicode_util.gc([0x0600, ?a, <<255>>]) == [[0x0600, ?a] | <<255>>]
    end

    test "invalid byte after a character joined by the one before it, with a combining mark" do
      assert :unicode_util.gc([0x0600, ?a, 0x0300, <<255>>]) == [[0x0600, ?a, 0x0300], <<255>>]
    end

    test "invalid byte after an Indic consonant with a linker" do
      assert :unicode_util.gc([0x0915, 0x094D, <<255>>]) == [[0x0915, 0x094D] | <<255>>]
    end

    test "invalid byte after a pictograph with a combining mark" do
      assert :unicode_util.gc([0x2764, 0x0300, <<255>>]) == [[0x2764, 0x0300] | <<255>>]
    end

    test "raises FunctionClauseError if the argument isn't character data" do
      expected_msg = build_function_clause_error_msg(":unicode_util.cp/1", [:abc])

      assert_error FunctionClauseError, expected_msg, fn ->
        :unicode_util.gc(:abc)
      end
    end

    test "raises FunctionClauseError if the first character is negative" do
      expected_msg = build_function_clause_error_msg(":unicode_util.cp/1", [-1])

      assert_error FunctionClauseError, expected_msg, fn ->
        :unicode_util.gc([-1])
      end
    end

    test "raises FunctionClauseError if the first character is past the last code point" do
      expected_msg = build_function_clause_error_msg(":unicode_util.cp/1", [0x110000])

      assert_error FunctionClauseError, expected_msg, fn ->
        :unicode_util.gc([0x110000])
      end
    end

    test "raises FunctionClauseError if the first item isn't character data" do
      expected_msg = build_function_clause_error_msg(":unicode_util.cp/1", [:abc])

      assert_error FunctionClauseError, expected_msg, fn ->
        :unicode_util.gc([:abc])
      end
    end

    test "raises FunctionClauseError if the next character is negative" do
      expected_msg = build_function_clause_error_msg(":unicode_util.cp/1", [-1])

      assert_error FunctionClauseError, expected_msg, fn ->
        :unicode_util.gc([?a, -1])
      end
    end

    test "raises FunctionClauseError if the next character is past the last code point" do
      expected_msg = build_function_clause_error_msg(":unicode_util.cp/1", [0x110000])

      assert_error FunctionClauseError, expected_msg, fn ->
        :unicode_util.gc([?a, 0x110000])
      end
    end

    test "raises FunctionClauseError if the next item isn't character data" do
      expected_msg = build_function_clause_error_msg(":unicode_util.cp/1", [:abc])

      assert_error FunctionClauseError, expected_msg, fn ->
        :unicode_util.gc([?a, :abc])
      end
    end

    test "raises FunctionClauseError if the argument is a non-binary bitstring" do
      expected_msg = build_function_clause_error_msg(":unicode_util.cp/1", [<<97, 1::3>>])

      assert_error FunctionClauseError, expected_msg, fn ->
        :unicode_util.gc(<<97, 1::3>>)
      end
    end
  end
end
