defmodule Hologram.ExJsConsistency.Elixir.String.TokenizerTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/string/tokenizer_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  defp assert_mixed_script(characters, lines) do
    suffix =
      "\n\nMixed-script identifiers are not supported for security reasons. " <>
        "'#{characters}' is made of the following scripts:\n\n" <>
        Enum.join(lines, "\n") <>
        "\n\nCharacters in identifiers from different scripts must be separated by underscore (_).\n"

    assert String.Tokenizer.tokenize(characters) ==
             {:error,
              {:mixed_script, characters,
               {~c"invalid mixed-script identifier found: ", String.to_charlist(suffix)}}}
  end

  defp assert_no_continue_clause(list, args) do
    expected_msg =
      build_function_clause_error_msg("String.Tokenizer.continue/6", args, [
        "defp continue(-[33 | tail]-, acc, length, ascii_letters?, scriptset, special)",
        "defp continue(-[63 | tail]-, acc, length, ascii_letters?, scriptset, special)",
        "defp continue(-[64 | tail]-, acc, length, ascii_letters?, scriptset, special)",
        "defp continue(-[head | tail] = list-, acc, length, ascii_letters?, scriptset, special)",
        "defp continue(-[]-, acc, length, ascii_letters?, scriptset, special)"
      ])

    assert_error FunctionClauseError, expected_msg, fn -> String.Tokenizer.tokenize(list) end
  end

  # Returns the error's frames down to the function that called tokenize/1, without their
  # locations: the client's frames carry no file and line.
  defp stacktrace_frames(list) do
    String.Tokenizer.tokenize(list)
    flunk("expected tokenize/1 to raise")
  rescue
    _error in [ArgumentError, FunctionClauseError] ->
      __STACKTRACE__
      |> Enum.take(3)
      |> Enum.map(fn {module, fun, arity_or_args, _location} -> {module, fun, arity_or_args} end)
  end

  describe "tokenize/1" do
    test "lowercase identifier" do
      assert String.Tokenizer.tokenize(~c"foo") == {:identifier, ~c"foo", [], 3, true, []}
    end

    test "identifier with underscore and digits" do
      assert String.Tokenizer.tokenize(~c"foo_bar1") ==
               {:identifier, ~c"foo_bar1", [], 8, true, []}
    end

    test "identifier starting with underscore" do
      assert String.Tokenizer.tokenize(~c"_foo") == {:identifier, ~c"_foo", [], 4, true, []}
    end

    test "identifier closed by punctuation" do
      assert String.Tokenizer.tokenize(~c"foo?") ==
               {:identifier, ~c"foo?", [], 4, true, [:punctuation]}
    end

    test "punctuation closes the identifier before the rest" do
      assert String.Tokenizer.tokenize(~c"foo??") ==
               {:identifier, ~c"foo?", ~c"?", 4, true, [:punctuation]}
    end

    test "identifier carrying the at sign" do
      assert String.Tokenizer.tokenize(~c"foo@bar") ==
               {:identifier, ~c"foo@bar", [], 7, true, [:at]}
    end

    test "alias" do
      assert String.Tokenizer.tokenize(~c"FooBar") == {:alias, ~c"FooBar", [], 6, true, []}
    end

    test "alias stops at the dot" do
      assert String.Tokenizer.tokenize(~c"Elixir.Foo") ==
               {:alias, ~c"Elixir", ~c".Foo", 6, true, []}
    end

    test "identifier stops at an ASCII non-identifier character" do
      assert String.Tokenizer.tokenize(~c"foo bar") ==
               {:identifier, ~c"foo", ~c" bar", 3, true, []}
    end

    test "identifier stops at a number that is not a code point" do
      assert String.Tokenizer.tokenize([?a, 1.5, ?c]) ==
               {:identifier, ~c"a", [1.5, ?c], 1, true, []}
    end

    test "identifier stops before the tail of an improper list" do
      assert String.Tokenizer.tokenize([?a, ?\s | ?b]) ==
               {:identifier, ~c"a", [?\s | ?b], 1, true, []}
    end

    test "identifier reads up to the tail of an improper list" do
      assert String.Tokenizer.tokenize([?a, ?! | ?b]) ==
               {:identifier, ~c"a!", ?b, 2, true, [:punctuation]}
    end

    test "Unicode identifier" do
      assert String.Tokenizer.tokenize(~c"héllo") == {:identifier, ~c"héllo", [], 5, false, []}
    end

    test "Han identifier" do
      assert String.Tokenizer.tokenize(~c"日本語") == {:identifier, ~c"日本語", [], 3, false, []}
    end

    test "uppercase non-ASCII starts an atom" do
      assert String.Tokenizer.tokenize(~c"Ω") == {:atom, ~c"Ω", [], 1, false, []}
    end

    test "NFC-normalizes and flags an unstable identifier" do
      # e followed by combining acute normalizes to é
      assert String.Tokenizer.tokenize([101, 769]) ==
               {:identifier, ~c"é", [], 2, false, [:nfkc]}
    end

    test "micro sign normalizes to Greek mu" do
      assert String.Tokenizer.tokenize([181]) == {:identifier, ~c"μ", [], 1, false, [:nfkc]}
    end

    test "micro sign inside an identifier normalizes to Greek mu" do
      assert String.Tokenizer.tokenize([?a, 181]) == {:identifier, ~c"aμ", [], 2, false, [:nfkc]}
    end

    test "Greek mu combines with any script" do
      assert String.Tokenizer.tokenize(~c"aμ") == {:identifier, ~c"aμ", [], 2, false, []}
    end

    test "underscore separates chunks checked for scripts on their own" do
      assert String.Tokenizer.tokenize(~c"fox_狐") == {:identifier, ~c"fox_狐", [], 5, false, []}
    end

    test "empty input" do
      assert String.Tokenizer.tokenize(~c"") == {:error, :empty}
    end

    test "digit can't start an identifier" do
      assert String.Tokenizer.tokenize(~c"1abc") == {:error, :empty}
    end

    test "at sign can't start an identifier" do
      assert String.Tokenizer.tokenize(~c"@foo") == {:error, :empty}
    end

    test "restricted codepoint can't start an identifier" do
      # fullwidth f is excluded by UTS 39
      assert String.Tokenizer.tokenize(~c"ｆｏｏ") == {:error, :empty}
    end

    test "term that is not a number can't start an identifier" do
      assert String.Tokenizer.tokenize([:b, ?a]) == {:error, :empty}
    end

    test "restricted codepoint inside an identifier is unexpected" do
      # superscript two is excluded by UTS 39
      assert String.Tokenizer.tokenize(~c"x²") == {:error, {:unexpected_token, ~c"x²"}}
    end

    test "term that is not a number inside an identifier is unexpected" do
      assert String.Tokenizer.tokenize([?a, :b, ?c]) ==
               {:error, {:unexpected_token, [?a, :b]}}
    end

    test "mixed scripts are rejected" do
      assert_mixed_script(~c"a日é", [
        ~S"  \u0061 a {Latin}",
        ~S"  \u65E5 日 {Han,Han with Bopomofo,Japanese,Korean}",
        ~S"  \u00E9 é {Latin}"
      ])
    end

    test "mixed-script error names no scripts for a character that goes with every script" do
      assert_mixed_script(~c"aμ日·_1", [
        ~S"  \u0061 a {Latin}",
        ~S"  \u03BC μ",
        ~S"  \u65E5 日 {Han,Han with Bopomofo,Japanese,Korean}",
        ~S"  \u00B7 · {Latin,Avestan,Carian,Coptic,Duployan,Elbasan,Georgian,Glagolitic,Gothic,Greek,Gunjala_Gondi,Han,Han with Bopomofo,Japanese,Korean,Lydian,Mahajani,Old_Permic,Shavian}",
        ~S"  \u005F _",
        ~S"  \u0031 1"
      ])
    end

    test "mixed-script error has no number for a character above U+FFFF" do
      assert_mixed_script([?a, 0x11301], [
        ~S"  \u0061 a {Latin}",
        "  \\u**** \u{11301} {Grantha,Tamil}"
      ])
    end

    test "middle dot doesn't go with Cyrillic" do
      assert_mixed_script(~c"б·", [
        ~S"  \u0431 б {Cyrillic}",
        ~S"  \u00B7 · {Latin,Avestan,Carian,Coptic,Duployan,Elbasan,Georgian,Glagolitic,Gothic,Greek,Gunjala_Gondi,Han,Han with Bopomofo,Japanese,Korean,Lydian,Mahajani,Old_Permic,Shavian}"
      ])
    end

    test "composed character no identifier can have goes with every script" do
      # g followed by combining acute normalizes to U+01F5
      assert String.Tokenizer.tokenize([?g, 0x0301, ?日]) ==
               {:identifier, [0x01F5, ?日], [], 3, false, [:nfkc]}
    end

    test "float from U+0080 up can't start an identifier" do
      for number <- [233.5, 181.0] do
        assert String.Tokenizer.tokenize([number]) == {:error, :empty}
      end
    end

    test "float from U+0080 up inside an identifier is unexpected" do
      assert String.Tokenizer.tokenize([?a, 300.5]) ==
               {:error, {:unexpected_token, [?a, 300.5]}}
    end

    test "identifier keeps a float that equals an ASCII letter, digit or underscore" do
      for terms <- [[97.0], [95.0], [?a, 98.0], [?a, 48.0]] do
        assert String.Tokenizer.tokenize(terms) ===
                 {:identifier, terms, [], length(terms), true, []}
      end
    end

    test "identifier stops at a float that equals punctuation or the at sign" do
      for number <- [33.0, 64.0] do
        assert String.Tokenizer.tokenize([?a, number]) ===
                 {:identifier, ~c"a", [number], 1, true, []}
      end
    end

    test "raises ArgumentError if an identifier has a float and a character from U+0080 up" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      for terms <- [[97.0, ?é], [?é, 98.0]] do
        assert_error ArgumentError, expected_msg, fn -> String.Tokenizer.tokenize(terms) end
      end
    end

    test "raises FunctionClauseError if it reads past the last item of an improper list" do
      assert_no_continue_clause([?a | ?b], [?b, ~c"a", 1, true, 1, []])
      assert_no_continue_clause([?é | ?b], [?b, ~c"é", 1, false, 1, []])

      assert_no_continue_clause(
        [?a, ?@, ?µ | ?b],
        [?b, ~c"μ@a", 3, false, 1, [:nfkc, :at]]
      )
    end

    test "error for a float and a character from U+0080 up has the frames of the functions that led to it" do
      assert stacktrace_frames([?é, 98.0]) == [
               {:unicode, :characters_to_nfc_list, [[?é, 98.0]]},
               {String.Tokenizer, :validate, 2},
               {__MODULE__, :stacktrace_frames, 1}
             ]
    end

    test "error for reading past the last item of an improper list has the frames of the functions that led to it" do
      assert stacktrace_frames([?a | ?b]) == [
               {String.Tokenizer, :continue, [?b, ~c"a", 1, true, 1, []]},
               {String.Tokenizer, :tokenize, 1},
               {__MODULE__, :stacktrace_frames, 1}
             ]
    end

    test "raises FunctionClauseError if the argument is not a list" do
      expected_msg =
        build_function_clause_error_msg("String.Tokenizer.tokenize/1", [:abc], [
          "def tokenize(-[head | tail]-)",
          "def tokenize(-[]-)"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        :abc
        |> wrap_term()
        |> String.Tokenizer.tokenize()
      end
    end
  end
end
