defmodule Hologram.Regex.LaterCharacterTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Regex.Parser

  # The parser calls put/3, which puts the start option in front. Returns the letter, with an i after
  # it when its case doesn't matter, or any for any character.
  defp later(source, opts \\ []) do
    case Parser.parse(source, opts) do
      {:ok, {:concatenation, [{:start_option, "laterAnyCharacter", nil} | _rest]}} ->
        "any"

      {:ok, {:concatenation, [{:start_option, "laterCaselessCharacter", letter} | _rest]}} ->
        <<letter, ?i>>

      {:ok, {:concatenation, [{:start_option, "laterCharacter", letter} | _rest]}} ->
        <<letter>>

      {:ok, _ast} ->
        nil
    end
  end

  # Fails once PCRE2 has the fix, so that the copy of its bug isn't forgotten
  test "PCRE2 still has the bug that the later character copies" do
    # Without start optimizations it matches, so nothing else is behind the missed match
    assert :re.run("m", "(?=m)\\w*M", [:caseless, :no_start_optimize]) == {:match, [{0, 1}]}

    assert :re.run("m", "(?=m)\\w*M", [:caseless]) == :nomatch, """
    PCRE2 fixed https://github.com/PCRE2Project/pcre2/issues/1216, so the client has to stop copying \
    the bug. Remove, even when older OTP versions are still supported:

    1. lib/hologram/regex/later_character.ex and this file, once known_code_units/3 and what it uses
    is in needed_character.ex
    2. assets/js/erts/regex/regex_later_character.mjs, its test file and its name in compiler_test.exs,
    once knownCodeUnits() and what it uses is in regex_needed_character.mjs
    3. the calls to LaterCharacter.put/3 in parser.ex and putLaterCharacter() in regex_parser.mjs, \
    and what the docs of parse/2 say about a pattern with a lookahead
    4. LaterCharacter in compiled_erlang.ex and compiled_erlang_test.exs
    5. isFoundByServer() and the laterCharacter settings in regex_options.mjs
    6. the calls to isFoundByServer() in regex_engine.mjs and regex_interpreter.mjs, and the tests \
    named "later character" in regex_engine_test.mjs
    7. the anchored option in the engineOpts of parseCompileOption() in regex_engine.mjs, once \
    putNeededCharacter() doesn't read it either, and in the engineOpts that two tests in \
    regex_engine_test.mjs expect
    8. the test "the anchored option at compile time finds a match that it misses at run time" in \
    test/elixir/hologram/ex_js_consistency/erlang/re_test.exs and test/javascript/erlang/re_test.mjs

    Make private again, since only the removed modules use them from outside:

    1. compiled_item/2, lookaround?/1 and word_boundary?/1 in crlf_starts.ex
    2. compiledItem(), isLookaround() and isWordBoundary() in \
    regex_crlf_starts.mjs

    The rows in regex_patterns.json from (?=m)\\w*M to (?=a)(?:b?){0}(?:|b)A can stay, since the \
    parity test takes the expected matches from :re.
    """
  end

  describe "put/3" do
    test "finds the letter that PCRE2 looks for only after the start" do
      assert later("(?=m)\\w*M", [:caseless]) == "Mi"
      assert later("(?=A)b?a", [:caseless]) == "ai"
      assert later("(?=a)b?[A]", [:caseless]) == "Ai"
      assert later("(?=a)b?(A)", [:caseless]) == "Ai"
      assert later("(?=a)b?A+", [:caseless]) == "Ai"
      assert later("(?=a)b?A{2}", [:caseless]) == "Ai"
      assert later("(?=a)[ab]A", [:caseless]) == "Ai"
      assert later("(?=a)b?A|(?=a)c?A", [:caseless]) == "Ai"
    end

    test "tells whether the letter's case matters" do
      assert later("(?=a)(?i)b?A") == "Ai"
      assert later("(?=(?i)a)b?A") == "A"
      assert later("(?i:(?=a))b?A") == "A"
    end

    test "takes the first letter of a class" do
      assert later("(?=a)b?[Aa]", [:caseless]) == "Ai"
      assert later("(?=a)b?[aA]", [:caseless]) == nil
    end

    test "finds the letter before an item that a match can go without" do
      assert later("(?=a)b?Ax?", [:caseless]) == "Ai"
      assert later("(?=a)b?As?", [:caseless]) == "Ai"
      assert later("(?=a)b?A(?:x|y)", [:caseless]) == "Ai"
      assert later("(?=a)b?A(?=b)", [:caseless]) == "Ai"
      assert later("(?=a)b?A(?(DEFINE)(b))", [:caseless]) == "Ai"
      assert later("(?=a)\\k<n>?A(?:(?<n>x)){0}", [:caseless]) == "Ai"
    end

    test "finds the letter in each kind of group" do
      assert later("(?=b)c?(B|cB)", [:caseless]) == "Bi"
      assert later("(?=b)c?(?>B|B)", [:caseless]) == "Bi"
      assert later("(?=b)c?(?|B)", [:caseless]) == "Bi"
      assert later("(?=b)c?(?(?=b)B|B)", [:caseless]) == "Bi"
    end

    test "passes over what PCRE2 does before the lookahead" do
      assert later("\\b(?=a)b?A", [:caseless]) == "Ai"
      assert later("\\B(?=a)b?A", [:caseless]) == "Ai"
      assert later("(?!x)(?=a)b?A", [:caseless]) == "Ai"
      assert later("(?<!x)(?=a)b?A", [:caseless]) == "Ai"
      assert later("x{0}(?=a)b?A", [:caseless]) == "Ai"
    end

    test "looks into a repeated lookahead, but not into a group repeated with +" do
      assert later("(?=a)+b?A", [:caseless]) == "Ai"
      assert later("(?=a){1,2}b?A", [:caseless]) == "Ai"
      assert later("(?:(?=a)){2}b?A", [:caseless]) == "Ai"
      assert later("(?:(?=a))+b?A", [:caseless]) == nil
    end

    test "takes the lookaround of a conditional for a part of the yes branch" do
      assert later("(?=a)c?A(?(?=xb)x|yb)", [:caseless]) == nil
      assert later("(?=a)c?A(?(?=x)x|yb)", [:caseless]) == "Ai"
    end

    test "doesn't look into a possessive atomic group repeated with +" do
      assert later("(?>(?=a))++b?A", [:caseless]) == nil
      assert later("(?>(?=a))+b?A", [:caseless]) == "Ai"
      assert later("(?>(?=a)){2,}+b?A", [:caseless]) == "Ai"
    end

    test "finds any character with the anchored option when no repeat with a variable count comes before the letter" do
      assert later("(?=a)(?:|b)A", [:caseless, :anchored]) == "any"
      assert later("(?=a)(?:|b){2}A", [:caseless, :anchored]) == "any"
      assert later("(?=a)b{0}(?:|b)A", [:caseless, :anchored]) == "any"
      assert later("(?=a)(?:|b)A+", [:caseless, :anchored]) == "any"
      assert later("(?=a)(?:|b)A{2,}", [:caseless, :anchored]) == "any"
      assert later("(?=a)(?:|b)(?:A)+", [:caseless, :anchored]) == "any"
    end

    test "finds the letter with the anchored option when a repeat with a variable count comes before it" do
      assert later("(?=a)b?A", [:caseless, :anchored]) == "Ai"
      assert later("(?=ac?)(?:|b)A", [:caseless, :anchored]) == "Ai"
      assert later("(?=a)(?:|b?)A", [:caseless, :anchored]) == "Ai"
      assert later("(?=a)(?:|b)(?:A|A?A)", [:caseless, :anchored]) == "Ai"
      assert later("(?=a)(?!b?c)(?:|b)A", [:caseless, :anchored]) == "Ai"
      assert later("(?=a)(?<!b|cb?)(?:|b)A", [:caseless, :anchored]) == "Ai"
      assert later("(?=a)(?(DEFINE)(b?))(?:|b)A", [:caseless, :anchored]) == "Ai"
      assert later("(?=a)(?(?=b?)b)A", [:caseless, :anchored]) == "Ai"
      assert later("(?=a)(?:b?){0}(?:|b)A", [:caseless, :anchored]) == "Ai"
    end

    test "keeps the needed character" do
      assert {:ok,
              {:concatenation,
               [
                 {:start_option, "laterCharacter", ?M},
                 {:start_option, "neededCharacter", ?M} | _rest
               ]}} = Parser.parse("(?=(?i)m)\\w*M", [])
    end

    test "finds nothing when every match has another letter after it" do
      assert later("(?=a)b?A(?=bc)", [:caseless]) == nil
      assert later("(?=a)b?A(?:xb|yb)", [:caseless]) == nil
      assert later("(?=a)b?A(b|cb)", [:caseless]) == nil
      assert later("(?=a)b?A(?>b|b)", [:caseless]) == nil
      assert later("(?=a)b?A(?|b)", [:caseless]) == nil
      assert later("(?=a)b?A(?(?=x)b|b)", [:caseless]) == nil
      assert later("(?=a)b?A[b-b]", [:caseless]) == nil
    end

    test "finds nothing when PCRE2 goes back to before the letter" do
      assert later("(?=a)b?A?", [:caseless]) == nil
      assert later("(?=a)b?(A)\\1{0}", [:caseless]) == nil
      assert later("(?=a)b?A(?1)?(x)?", [:caseless]) == nil
      assert later("((?=A))()c*[a](*COMMIT)\\1?", [:caseless]) == nil
      assert later("(?=a)()b?Ac\\b\\1?", [:caseless]) == nil
      assert later("(?=a)b?As?", [:caseless, :unicode]) == nil
      assert later("(?=a)b?A(?(DEFINE)(b))?", [:caseless]) == nil
      assert later("(?J)(?=a)\\k<n>?A(?:(?<n>x)|(?<n>y)){0}", [:caseless]) == nil
    end

    test "finds nothing with (*ACCEPT)" do
      assert later("(?=a)b?A(?:x(*ACCEPT))?", [:caseless]) == nil
    end

    test "finds nothing when no lookahead at the start asks for one letter" do
      assert later("b?A", [:caseless]) == nil
      assert later("(?!a)b?A", [:caseless]) == nil
      assert later("(?<=a)b?A", [:caseless]) == nil
      assert later("(?<!a)+b?A", [:caseless]) == nil
      assert later("(?=[ab])b?A", [:caseless]) == nil
      assert later("(?=a|A)b?A", [:caseless]) == nil
      assert later("(?=a)b?A|c?A", [:caseless]) == nil
    end

    test "finds nothing when the two aren't the cases of one letter" do
      assert later("(?=a)b?a", [:caseless]) == nil
      assert later("(?=a)b?C", [:caseless]) == nil
      assert later("(?=a)b?A") == nil
      assert later("(?=\\[)b?{", [:caseless]) == nil
      assert later("(?=é)b?É", [:caseless, :unicode]) == nil
    end

    test "finds nothing when PCRE2 knows what a match starts with" do
      assert later("(?=a)A", [:caseless]) == nil
      assert later("^(?=a)b?A", [:caseless]) == nil
    end

    test "finds nothing with start optimizations off" do
      assert later("(*NO_START_OPT)(?=a)b?A", [:caseless]) == nil
      assert later("(?=a)b?A", [:caseless, :no_start_optimize]) == nil
    end
  end
end
