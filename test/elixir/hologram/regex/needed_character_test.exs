defmodule Hologram.Regex.NeededCharacterTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Regex.CrlfStarts
  alias Hologram.Regex.Parser

  # Returns all the needed characters of a pattern in the same form, the ones for short texts with
  # "short" in front.
  defp all_needed(source, opts) do
    source =
      if :unicode in opts, do: source, else: :unicode.characters_to_binary(source, :utf8, :latin1)

    case Parser.parse(source, opts) do
      {:ok, {:concatenation, items}} -> Enum.flat_map(items, &describe_option/1)
      {:ok, _ast} -> []
    end
  end

  defp describe_option({:start_option, name, code_point}) do
    case name do
      "neededCaselessCharacter" -> [<<code_point::utf8, ?i>>]
      "neededCharacter" -> [<<code_point::utf8>>]
      "shortNeededCaselessCharacter" -> [<<"short ", code_point::utf8, ?i>>]
      "shortNeededCharacter" -> [<<"short ", code_point::utf8>>]
      _other -> []
    end
  end

  defp describe_option(_item), do: []

  # The parser calls put/3, which puts the start option in front. Returns the character, with an i
  # after it when its case variants count too.
  defp needed(source, opts \\ []) do
    source
    |> all_needed(opts)
    |> Enum.find(&(not String.starts_with?(&1, "short")))
  end

  defp option?(source, opts, name) do
    source =
      if :unicode in opts, do: source, else: :unicode.characters_to_binary(source, :utf8, :latin1)

    {:ok, ast} = Parser.parse(source, opts)

    match?({:concatenation, _items}, ast) and {:start_option, name, nil} in elem(ast, 1)
  end

  defp required_byte(source, opts) do
    {:ok, ast} = Parser.parse(source, opts)

    ast
    |> CrlfStarts.list_items()
    |> Enum.find_value(fn item ->
      if match?({:start_option, "requiredByte", _byte}, item), do: elem(item, 2)
    end)
  end

  describe "put/3" do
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

    test "finds the character that PCRE2 looks for in a risky pattern" do
      cases = [
        {"([ab]{1,9}){1,9}é", [], ["é"]},
        {"([ab]{1,9}){1,9}k", [], ["k"]},
        {"([ab]{1,9}){1,9}xk", [], ["k"]},
        {"([ab]{1,9}){1,9}x(?:k)*", [], ["x"]},
        {"([ab]{1,9}){1,9}xk*", [], ["x"]},
        {"([ab]{1,9}){1,9}[k]", [], ["k"]},
        {"([ab]{1,9}){1,9}é", [:unicode], ["é"]},
        {"([ab]{1,9}){1,9}xé", [:unicode], ["é"]},
        {"([ab]{1,9}){1,9}中", [:unicode], ["中"]},
        {"([ab]{1,9}){1,9}k", [:caseless], ["ki"]},
        {"([ab]{1,9}){1,9}xk", [:caseless], ["ki"]},
        {"([ab]{1,9}){1,9}é", [:caseless, :ucp], ["éi"]},
        {"([ab]{1,9}){1,9}x(?:k)*", [:caseless, :unicode], ["xi"]},
        {"([ab]{1,9}){1,9}xé*", [:caseless, :unicode], ["xi"]}
      ]

      for {source, opts, expected} <- cases do
        assert {source, opts, all_needed(source, opts)} == {source, opts, expected}
      end
    end

    test "keeps a character that PCRE2 doesn't look for in a pattern that isn't risky" do
      assert all_needed("\\w+é", [:caseless, :unicode]) == ["éi"]
    end

    test "puts in the character that PCRE2 doesn't look for under a name for short texts" do
      cases = [
        {"([ab]{1,9}){1,9}k", [:caseless, :unicode], ["short ki"]},
        {"([ab]{1,9}){1,9}[k]", [:caseless, :unicode], ["short ki"]},
        {"([ab]{1,9}){1,9}xk", [:caseless, :unicode], ["xi", "short ki"]},
        {"([ab]{1,9}){1,9}xk*", [:caseless, :unicode], ["short xi"]},
        {"([ab]{1,9}){1,9}xk?", [:caseless, :unicode], ["short xi"]},
        {"([ab]{1,9}){1,9}x[k]*", [:caseless, :unicode], ["short xi"]},
        {"([ab]{1,9}){1,9}k", [:caseless, :ucp], ["short ki"]},
        {"([ab]{1,9}){1,9}[k]", [:caseless, :ucp], ["short ki"]},
        {"([ab]{1,9}){1,9}xk", [:caseless, :ucp], ["xi", "short ki"]},
        {"([ab]{1,9}){1,9}xk*", [:caseless, :ucp], ["short xi"]},
        {"([ab]{1,9}){1,9}xk?", [:caseless, :ucp], ["short xi"]},
        {"([ab]{1,9}){1,9}x[k]*", [:caseless, :ucp], ["short xi"]},
        {"([ab]{1,9}){1,9}é", [:caseless, :unicode], ["short éi"]},
        {"([ab]{1,9}){1,9}中", [:caseless, :unicode], ["short 中i"]},
        {"([ab]{1,9}){1,9}xé", [:caseless, :unicode], ["xi", "short éi"]},
        {"([ab]{1,9}){1,9}xck*", [:caseless, :unicode], ["xi", "short ci"]}
      ]

      for {source, opts, expected} <- cases do
        assert {source, opts, all_needed(source, opts)} == {source, opts, expected}
      end
    end

    test "needs a repeat before the character only in an anchored risky pattern" do
      cases = [
        {"(?:a|a){30}b", [], ["b"]},
        {"(?:a|a){30}é", [:unicode], ["é"]},
        {"^(?:a|a){30}b", [], []},
        {"(?:a|a){30}b", [:anchored], []},
        {"\\A(?:a|a){30}b", [], []},
        {"\\G(?:a|a){30}b", [], []},
        {"(?i)^(?:a|a){30}b", [], []},
        {"(?:^|\\A)(?:a|a){30}b", [], []},
        {"(?=^)(?:a|a){30}b", [], []},
        {"(^){2}(?:a|a){30}b", [], []},
        {"(?>^)(?:a|a){30}b", [], []},
        {"(?-m:^)(?:a|a){30}b", [:multiline], []},
        {"(?(?=^)^|^)(?:a|a){30}b", [], []},
        {"(?(R)^|^)(?:a|a){30}b", [], []},
        {"(?:x|^){0}(?:a|a){30}b", [], []},
        {"(?-m:x|^){0}(?:a|a){30}b", [:multiline], []},
        {"^(?:a|a){30,31}b", [], ["b"]},
        {"(?(?=x)^|^)(?:a|a){30}b", [], ["b"]},
        {"(?(?=^)^)(?:a|a){30}b", [], ["b"]},
        {"(?:^|x){0}(?:a|a){30}b", [], ["b"]},
        {"(?:^){0}(?:a|a){30}b", [], ["b"]},
        {"^(?:a|a){30}b", [:multiline], ["b"]},
        {"(?m)^(?:a|a){30}b", [], ["b"]},
        {"(?:^|a)(?:a|a){30}b", [], ["b"]},
        {"(^)?(?:a|a){30}b", [], ["b"]},
        {"(?!c)^(?:a|a){30}b", [], ["b"]}
      ]

      for {source, opts, expected} <- cases do
        assert {source, opts, all_needed(source, opts)} == {source, opts, expected}
      end
    end

    test "gives no case variants to a character above U+007F without unicode and ucp" do
      cases = [
        {"([ab]{1,9}){1,9}é", [:caseless], ["é"]}
      ]

      for {source, opts, expected} <- cases do
        assert {source, opts, all_needed(source, opts)} == {source, opts, expected}
      end
    end

    test "keeps a longer character only when its last byte is the one that PCRE2 looks for" do
      cases = [
        {"(?:a|a){12,40}(?|é)", [:unicode], []},
        {"(?:a|a){12,40}x(?|é)", [:unicode], ["short x"]},
        {"(?:a|a){12,40}é", [:unicode], ["é"]},
        {"(?:a|a){12,40}é(?i:k)", [:unicode], ["é", "short ki"]},
        {"(?:a|a){12,40}é(?i)ü", [:unicode], ["é", "short üi"]}
      ]

      for {source, opts, expected} <- cases do
        assert {source, opts, all_needed(source, opts)} == {source, opts, expected}
      end
    end

    test "marks a risky pattern that can match only at the start of the text" do
      cases = [
        {"^(?:a|a)+b", [], true},
        {"\\A(?:a|a)+b", [], true},
        {"^(?:a|a)+b", [:multiline], false},
        {"(?:a|a)+b", [], false},
        {"(?s).*(?:a|a)+b", [], true},
        {".*(?:a|a)+b", [:dotall], true},
        {".*?(?:a|a)+b", [:dotall], true},
        {".*+(?:a|a)+b", [:dotall], true},
        {"(?s:.*)(?:a|a)+b", [], true},
        {"[\\s\\S]*(?:a|a)+b", [], true},
        {"[\\x{0}-\\x{ff}]*(?:a|a)+b", [], true},
        {"\\C*(?:a|a)+b", [], true},
        {"\\p{Any}*(?:a|a)+b", [:unicode], true},
        {"(.*)(?:a|a)+b", [:dotall], true},
        {"(?:.*)+(?:a|a)+b", [:dotall], true},
        {"(?:.*|^)(?:a|a)+b", [:dotall], true},
        {"(?(R).*|.*)(?:a|a)+b", [:dotall], true},
        {".*(?:a|a)+b", [], false},
        {".+(?:a|a)+b", [:dotall], false},
        {"\\N*(?:a|a)+b", [:dotall], false},
        {"\\C*(?:a|a)+b", [:unicode], false},
        {"[\\w\\W]*(?:a|a)+b", [:ucp], false},
        {"(?>.*)(?:a|a)+b", [:dotall], false},
        {"(?=.*)(?:a|a)+b", [:dotall], false},
        {"(?:.*){2}+(?:a|a)+b", [:dotall], false},
        {"(?:.*)?(?:a|a)+b", [:dotall], false},
        {"(?:.*|x)(?:a|a)+b", [:dotall], false},
        {"(.*)\\1(?:a|a)+b", [:dotall], false},
        {".*(*PRUNE)(?:a|a)+b", [:dotall], false},
        {".*(*SKIP)(?:a|a)+b", [:dotall], false},
        {"(*NO_DOTSTAR_ANCHOR).*(?:a|a)+b", [:dotall], false}
      ]

      for {source, opts, expected} <- cases do
        assert {source, opts, option?(source, opts, "anchored")} == {source, opts, expected}
      end
    end

    test "marks a risky pattern that starts with a known character of one byte" do
      cases = [
        {"\"(?:[^\"]+)*\"", [], true},
        {"^\"(?:[^\"]+)*\"", [], true},
        {"\"(?:[^\"]+)*\"", [:anchored], true},
        {"x(?:[^x]+)*X", [:caseless], true},
        {"é(?:[^é]+)*é", [], true},
        {"(?m)^\"(?:[^\"]+)*\"", [], false},
        {"\"?(?:[^\"]+)*\"", [], false},
        {"(?=\")(?:[^b]+)*\"", [], false},
        {"é(?:[^é]+)*é", [:unicode], false}
      ]

      for {source, opts, expected} <- cases do
        assert {source, opts, option?(source, opts, "neededAfterStart")} ==
                 {source, opts, expected}
      end
    end

    test "doesn't need a repeat before the character in a pattern with a verb" do
      cases = [
        {"(*COMMIT)ab", [], ["b"]},
        {"a(?:b(*PRUNE)|c)d", [], ["d"]},
        {"(*COMMIT)(?=a)\\w", [], []},
        {"(*:x)a+(b|c)", [], []},
        {"^(*COMMIT)ab", [], []},
        {"^a+(*COMMIT)b", [], ["b"]},
        {"(*COMMIT)ab", [:anchored], []},
        {"(*COMMIT)ab", [:no_start_optimize], []},
        {"ab", [], []},
        {"(*UTF)ab", [], []}
      ]

      for {source, opts, expected} <- cases do
        assert {source, opts, all_needed(source, opts)} == {source, opts, expected}
      end
    end

    test "marks a pattern with a verb that can match only at the start of the text" do
      cases = [
        {"^a?(*SKIP:x)a", [], true},
        {"^(*COMMIT)[ab]", [], true},
        {".*?(*THEN)b", [:dotall], true},
        {".*?(*THEN)b", [:dotall, :no_start_optimize], true},
        {".*?(*THEN)b", [], false},
        {".*?(*PRUNE)b", [:dotall], false},
        {"^a(*COMMIT)b", [:multiline], false},
        {"(*COMMIT)a", [], false}
      ]

      for {source, opts, expected} <- cases do
        assert {source, opts, option?(source, opts, "anchored")} == {source, opts, expected}
      end
    end

    test "marks a pattern with a verb that can match only at the start of a line" do
      cases = [
        {".*?(*THEN)b", [], true},
        {"^a(*COMMIT)b", [:multiline], true},
        {".*?(*THEN)b|^c", [], true},
        {"(?:x|^y){0}.(*COMMIT)", [:multiline], true},
        {".*?(*THEN)b|c", [], false},
        {".*?(*THEN)b", [:dotall], false},
        {".*?(*PRUNE)b", [], false},
        {"(*NO_DOTSTAR_ANCHOR).*?(*THEN)b", [], false},
        {"(?>.*?)(*THEN)b", [], false},
        {"(.*?)(*THEN)b\\1", [], false},
        {"(?=^)b(*COMMIT)", [:multiline], false},
        {".*?b", [], false},
        {"(?=^)(*COMMIT)b(*ACCEPT)", [:multiline], false},
        {"^(*COMMIT)b(*ACCEPT)", [:multiline], true}
      ]

      for {source, opts, expected} <- cases do
        result = option?(source, opts, "skipsStartInsideLine")
        assert {source, opts, result} == {source, opts, expected}
      end
    end

    test "gives the byte that PCRE2 compares with the one a lookahead asks for in a pattern with a verb" do
      cases = [
        {"(*COMMIT:x)(?=a)a|(?=a)b", [], 97},
        {"(*UTF)(*COMMIT:x)(?=a)a|(?=a)b", [], 97},
        {"(*COMMIT:x)(?=ab)\\w|(?=a)\\w", [], 98},
        {"(*COMMIT:x)(?=a)\\wb", [], 98},
        {"(*COMMIT:x)(?=a)\\wé", [:unicode], 169},
        {"(*COMMIT:x)(?=a)\\wb?", [], nil},
        {"(*COMMIT:x)(?=a)(?i)é", [:unicode], nil},
        {"(*COMMIT:x)(?=a)a", [], nil},
        {"(*COMMIT:x)(?=a)a|(?=a)b(*ACCEPT)", [], nil},
        # PCRE2 goes back to before the lookahead
        {"(*COMMIT:x)(?=aa)s?\\w", [:caseless, :unicode], nil},
        {"(*COMMIT:x)(?!a)a|b", [], nil},
        {"(*COMMIT:x)(?=a)a|(?=a)b", [:no_start_optimize], nil},
        {"(?=a)a|(?=a)b", [], nil}
      ]

      for {source, opts, expected} <- cases do
        assert {source, opts, required_byte(source, opts)} == {source, opts, expected}
      end
    end

    test "puts the start options in the same order as the client's parser" do
      {:ok, {:concatenation, items}} = Parser.parse("(*:x)^.(?=a)b", [])

      assert Enum.filter(items, &match?({:start_option, _name, _value}, &1)) == [
               {:start_option, "requiredByte", 98},
               {:start_option, "anchored", nil}
             ]
    end

    test "doesn't mark any other pattern that isn't risky or has no needed character" do
      for source <- ["^a+b", "^(?:a|a)+[bc]"], name <- ["anchored", "neededAfterStart"] do
        assert {source, name, option?(source, [], name)} == {source, name, false}
      end

      refute option?("a+b", [], "neededAfterStart")
    end
  end
end
