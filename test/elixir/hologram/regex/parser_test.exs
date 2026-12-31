defmodule Hologram.Regex.ParserTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Regex.Parser

  defp lit(code_point), do: {:literal, code_point}

  defp concat(items), do: {:concatenation, items}

  defp mode(source, opts) do
    {:ok, {:concatenation, items}} = parse(source, opts)
    {:quantifier, _min, _max, mode, _item} = List.keyfind(items, :quantifier, 0)

    mode
  end

  defp min_length(length), do: {:start_option, "minLength", length}

  defp needed(code_point), do: {:start_option, "neededCharacter", code_point}

  defp needed_after_start, do: {:start_option, "neededAfterStart", nil}

  defp risky(length), do: {:start_option, "riskyLength", length}

  defp quantifier(min, max, mode, item), do: {:quantifier, min, max, mode, item}

  test "a lone item" do
    assert parse("a", []) == {:ok, lit(?a)}
  end

  test "a concatenation" do
    assert parse("ab", []) == {:ok, concat([lit(?a), lit(?b)])}
  end

  test "an empty pattern" do
    assert parse("", []) == {:ok, concat([])}
  end

  test "an alternation with an empty branch" do
    assert parse("a|", []) == {:ok, {:alternation, [lit(?a), concat([])]}}
  end

  test "dot and anchors" do
    assert parse("^.$", []) ==
             {:ok, concat([{:anchor, "lineStart"}, {:dot}, {:anchor, "lineEnd"}])}
  end

  describe "start options" do
    test "alone" do
      assert parse("(*UCP)", []) == {:ok, concat([{:start_option, "UCP", nil}])}
    end

    test "before items" do
      assert parse("(*CR)(*LIMIT_MATCH=10)ab", []) ==
               {:ok,
                concat([
                  {:start_option, "CR", nil},
                  {:start_option, "LIMIT_MATCH", 10},
                  lit(?a),
                  lit(?b)
                ])}
    end

    test "before one item" do
      assert parse("(*UCP)a", []) == {:ok, concat([{:start_option, "UCP", nil}, lit(?a)])}
    end

    test "with the largest limit" do
      assert parse("(*LIMIT_MATCH=4294967289)a", []) ==
               {:ok, concat([{:start_option, "LIMIT_MATCH", 4_294_967_289}, lit(?a)])}
    end

    test "with a wrong limit" do
      assert parse("(*LIMIT_MATCH=4294967290)a", []) == :error
      assert parse("(*LIMIT_MATCH=x)a", []) == :error
      assert parse("(*LIMIT_MATCH=)a", []) == :error
      assert parse("(*LIMIT_MATCH=12", []) == :error
    end

    test "in front when a match can't start inside a CRLF pair" do
      option = {:start_option, "skipsStartInsideCrlf", nil}

      assert parse("(*CRLF)ab", []) ==
               {:ok, concat([option, {:start_option, "CRLF", nil}, lit(?a), lit(?b)])}

      assert parse("a", newline: :any) == {:ok, concat([option, lit(?a)])}

      assert parse("(*LF)a", newline: :crlf) ==
               {:ok, concat([{:start_option, "LF", nil}, lit(?a)])}
    end

    test "in front for the skipped starts of a pattern with \\C" do
      assert {:ok, {:concatenation, items}} = parse("(*UTF)a\\C{2}", newline: :crlf)

      assert Enum.take(items, 4) == [
               {:start_option, "skipsTornStart", nil},
               {:start_option, "minLength", 3},
               {:start_option, "skipsStartInsideCrlf", nil},
               {:start_option, "UTF", nil}
             ]
    end

    test "in front for the skipped starts of a pattern with a UTF verb" do
      skips_torn_start = {:start_option, "skipsTornStart", nil}

      assert parse("(*UTF)a", []) ==
               {:ok, concat([skips_torn_start, {:start_option, "UTF", nil}, lit(?a)])}

      assert parse("(*UTF8)a", []) ==
               {:ok, concat([skips_torn_start, {:start_option, "UTF8", nil}, lit(?a)])}
    end

    test "not in front for the skipped starts with only the unicode option" do
      assert parse("a", [:unicode]) == {:ok, lit(?a)}
    end

    test "not in front for the skipped starts when a match can start with anything" do
      assert parse("(*UTF)x*", []) ==
               {:ok, concat([{:start_option, "UTF", nil}, quantifier(0, nil, "greedy", lit(?x))])}
    end

    test "in front for the least length of a pattern with a backreference in its group" do
      assert parse("(aa|b\\1?)", []) ==
               {:ok,
                concat([
                  {:start_option, "minLength", 2},
                  {:group, 1, nil,
                   {:alternation,
                    [
                      concat([lit(?a), lit(?a)]),
                      concat([
                        lit(?b),
                        {:quantifier, 0, 1, "greedy", {:backreference, 1, nil}}
                      ])
                    ]}}
                ])}
    end

    test "in front with the risky length" do
      ones = quantifier(1, nil, "greedy", lit(?1))
      group = quantifier(1, nil, "greedy", {:group, 1, nil, ones})

      assert parse("(1+)+$", []) ==
               {:ok, concat([min_length(1), risky(16), group, {:anchor, "lineEnd"}])}
    end

    test "in front with the risky length only when no possessive repeat rules it out" do
      source = "(?:\\w+\\s)+x"
      opts = [:ucp, :unicode]

      assert {:ok, {:concatenation, items}} = parse(source, opts)
      refute List.keymember?(items, "riskyLength", 1)

      # Without this verb PCRE2 makes the \w+ possessive
      assert {:ok, {:concatenation, items}} = parse("(*NO_AUTO_POSSESS)" <> source, opts)
      assert risky(9) in items
    end

    test "in front with the needed character" do
      assert parse("(*CRLF)a*b", []) ==
               {:ok,
                concat([
                  needed(?b),
                  {:start_option, "skipsStartInsideCrlf", nil},
                  {:start_option, "CRLF", nil},
                  quantifier(0, nil, "greedy", lit(?a)),
                  lit(?b)
                ])}
    end
  end

  describe "quantifiers" do
    test "greedy" do
      assert parse("a*", []) == {:ok, quantifier(0, nil, "greedy", lit(?a))}
    end

    test "ignored chars before the lazy ?" do
      assert parse("a* \\E\\Q\\E(?#c) #d\n?", [:extended]) ==
               {:ok, quantifier(0, nil, "lazy", lit(?a))}
    end

    test "a quoted ? after a quantifier" do
      assert parse("a*\\Q?\\E", []) ==
               {:ok, concat([needed(??), quantifier(0, nil, "greedy", lit(?a)), lit(??)])}
    end

    test "lazy" do
      assert parse("a+?", []) == {:ok, quantifier(1, nil, "lazy", lit(?a))}
    end

    test "possessive" do
      assert parse("a?+", []) == {:ok, quantifier(0, 1, "possessive", lit(?a))}
    end

    test "{n,m}" do
      assert parse("a{2,3}", []) == {:ok, quantifier(2, 3, "greedy", lit(?a))}
    end

    test "{n}" do
      assert parse("a{2}", []) == {:ok, quantifier(2, 2, "greedy", lit(?a))}
    end

    test "{n,}" do
      assert parse("a{2,}", []) == {:ok, quantifier(2, nil, "greedy", lit(?a))}
    end

    test "{,m} with spaces" do
      assert parse("a{ , 3 }", []) == {:ok, quantifier(0, 3, "greedy", lit(?a))}
    end

    test "a { that isn't a quantifier" do
      assert parse("a{x}", []) == {:ok, concat([lit(?a), lit(?{), lit(?x), lit(?})])}
    end

    test "{n m} without a comma isn't a quantifier" do
      assert parse("a{2 3}", []) == {:ok, concat(Enum.map(~c"a{2 3}", &lit/1))}
    end

    test "applies to the last item only" do
      assert parse("ab+", []) == {:ok, concat([lit(?a), quantifier(1, nil, "greedy", lit(?b))])}
    end
  end

  describe "groups" do
    test "nested capturing groups" do
      assert parse("((a))(b)", []) ==
               {:ok,
                concat([
                  {:group, 1, nil, {:group, 2, nil, lit(?a)}},
                  {:group, 3, nil, lit(?b)}
                ])}
    end

    test "non-capturing group" do
      assert parse("(?:a)", []) == {:ok, {:non_capturing_group, lit(?a)}}
    end

    test "atomic group" do
      assert parse("(?>a)", []) == {:ok, {:atomic_group, lit(?a)}}
    end

    test "no_auto_capture" do
      assert parse("(a)", [:no_auto_capture]) == {:ok, {:non_capturing_group, lit(?a)}}
    end

    test "a quantified group" do
      assert parse("(a)*", []) == {:ok, quantifier(0, nil, "greedy", {:group, 1, nil, lit(?a)})}
    end
  end

  test "a comment between an item and its quantifier" do
    assert parse("a(?#c)+", []) == {:ok, quantifier(1, nil, "greedy", lit(?a))}
  end

  test "\\Q...\\E with a quantifier after it" do
    assert parse("\\Qa.\\E+", []) ==
             {:ok, concat([lit(?a), quantifier(1, nil, "greedy", lit(?.))])}
  end

  test "a lone \\E" do
    assert parse("a\\Eb", []) == {:ok, concat([lit(?a), lit(?b)])}
  end

  describe "auto-possessification" do
    test "a repeat after \\C that can't match the next item" do
      assert parse("\\Ca*b", [:unicode]) ==
               {:ok, concat([{:single_byte}, quantifier(0, nil, "possessive", lit(?a)), lit(?b)])}
    end

    test "a repeat before an item that PCRE2 wrongly takes for disjoint" do
      expected =
        {:ok,
         concat([
           quantifier(0, nil, "possessive", {:newline_sequence}),
           {:shorthand, "s", false}
         ])}

      assert parse("\\R*\\s", [:unicode]) == expected
      assert parse("\\R*\\s", []) == expected
    end

    test "without \\C" do
      assert parse("a*b", [:unicode]) ==
               {:ok, concat([needed(?b), quantifier(0, nil, "greedy", lit(?a)), lit(?b)])}
    end

    test "outside Unicode mode" do
      assert parse("\\Ca*b", []) ==
               {:ok, concat([{:single_byte}, quantifier(0, nil, "greedy", lit(?a)), lit(?b)])}
    end

    test "with (*NO_AUTO_POSSESS)" do
      assert parse("(*UTF)(*NO_AUTO_POSSESS)\\Ca*b", []) ==
               {:ok,
                concat([
                  {:start_option, "UTF", nil},
                  {:start_option, "NO_AUTO_POSSESS", nil},
                  {:single_byte},
                  quantifier(0, nil, "greedy", lit(?a)),
                  lit(?b)
                ])}
    end

    test "the options and the start option verbs" do
      assert mode("(*UTF)\\Ca*A", []) == "possessive"
      assert mode("(*UTF)\\Ca*A", [:caseless]) == "greedy"
      assert mode("(*UTF)\\C\\R*.", [:dotall]) == "greedy"
      assert mode("(*UTF)\\C\\h*$", [:multiline]) == "greedy"
      assert mode("(*UTF)\\Ca*", [:ungreedy]) == "greedy"
      assert mode("(*UTF)\\C\\W*é", []) == "greedy"
      assert mode("(*UTF)\\C\\W*é", [:ucp]) == "possessive"
      assert mode("\\x00*$", []) == "greedy"
      assert mode("\\x00*$", newline: :nul) == "possessive"
      assert mode("(*NUL)\\x00*$", []) == "possessive"
      assert mode("(*UTF)(*UCP)\\x{301}*\\w", []) == "possessive"
      assert mode("(*NO_AUTO_POSSESS)\\R*\\s", []) == "greedy"
      assert mode("(*UTF)(*UCP)\\C\\W*é", []) == "possessive"
    end

    test "an atomic group and a possessive repeat of a group" do
      for source <- [
            "a*(?>b?|c)a",
            "a*(*atomic:b?|c)a",
            "a*(?:b?|c)?+a",
            "a*(?i:b?|c)?+a",
            "a*(b)?+a"
          ] do
        assert {source, mode(source, [])} == {source, "possessive"}
      end

      assert mode("a*(?:b)? + a", [:extended]) == "possessive"
      assert mode("a*(?>c|b?)a", []) == "greedy"
    end

    test "the check's items and calls in the source" do
      for source <- [
            ".*\\R",
            "\\S*\\v",
            "\\P{L}*\\P{N}",
            "\\p{Beng}*\\p{Deva}",
            "a*b(?R)?",
            "a*b(?0)?",
            "a*b()(?1)?",
            "a*b()(?-1)?",
            "a*b(?+1)?()",
            "a*b(?<x>)(?&x)?",
            "a*b(?<x>)(?P>x)?",
            "a*b()\\g<1>?"
          ] do
        assert {source, mode(source, [])} == {source, "possessive"}
      end
    end

    test "the check's characters past U+00FF in the source" do
      for source <- [
            "[ab]*[^\\x{100}\\x{200}]?+c",
            "[ab]*[^\\o{400}\\o{401}]?+c",
            "[ab]*[^\\400\\401]?+c",
            "[ab]*[^\\N{U+100}\\N{U+200}]?+c",
            "[ab]*[^ĀȀ]?+c"
          ] do
        assert {source, mode(source, [:unicode])} == {source, "possessive"}
      end
    end
  end

  describe "extended" do
    test "whitespace and a # comment" do
      assert parse("a b # c\nd", [:extended]) == {:ok, concat([lit(?a), lit(?b), lit(?d)])}
    end

    test "Unicode pattern whitespace" do
      assert parse("a\u0085\u200E\u200F\u2028\u2029b", [:extended, :unicode]) ==
               {:ok, concat([lit(?a), lit(?b)])}
    end

    test "byte 0x85 without unicode" do
      assert parse(<<?a, 0x85, ?b>>, [:extended]) == {:ok, concat([lit(?a), lit(?b)])}
    end

    test "a # comment with a newline option" do
      assert parse("a #c\nb\rd", [:extended, newline: :cr]) == {:ok, concat([lit(?a), lit(?d)])}
    end

    test "a # comment with several newline options" do
      assert parse("a #c\nb\rd", [:extended, newline: :lf, newline: :cr]) ==
               {:ok, concat([lit(?a), lit(?d)])}
    end

    test "a # comment with newline start options" do
      assert parse("(*CR)(*NUL)a #c\nb\rd\0e", [:extended, newline: :crlf]) ==
               {:ok,
                concat([
                  {:start_option, "CR", nil},
                  {:start_option, "NUL", nil},
                  lit(?a),
                  lit(?e)
                ])}
    end

    test "whitespace between a quantifier and its mode" do
      assert parse("a+ ?", [:extended]) == {:ok, quantifier(1, nil, "lazy", lit(?a))}
    end

    test "whitespace kept without the option" do
      assert parse("a b", []) == {:ok, concat([lit(?a), lit(?\s), lit(?b)])}
    end
  end

  describe "escapes" do
    test "char escapes" do
      assert parse("\\a\\e\\f\\n\\r\\t", []) ==
               {:ok, concat([lit(7), lit(27), lit(12), lit(10), lit(13), lit(9)])}
    end

    test "\\cA" do
      assert parse("\\cA", []) == {:ok, lit(1)}
    end

    test "\\c with a lowercase letter" do
      assert parse("\\ca", []) == {:ok, lit(1)}
    end

    test "\\x41" do
      assert parse("\\x41", []) == {:ok, lit(?A)}
    end

    test "\\x with one hex digit" do
      assert parse("\\x9g", []) == {:ok, concat([lit(9), lit(?g)])}
    end

    test "\\x{1F600} with unicode" do
      assert parse("\\x{1F600}", [:unicode]) == {:ok, lit(0x1F600)}
    end

    test "\\x{} with spaces and tabs around the digits" do
      assert parse("\\x{ \t41 \t}", []) == {:ok, lit(?A)}
    end

    test "\\101" do
      assert parse("\\101", []) == {:ok, lit(?A)}
    end

    test "\\0 followed by octal digits" do
      assert parse("\\0101", []) == {:ok, concat([lit(?\b), lit(?1)])}
    end

    test "\\o{101}" do
      assert parse("\\o{101}", []) == {:ok, lit(?A)}
    end

    test "\\o{} with spaces around the digits" do
      assert parse("\\o{ 101 }", []) == {:ok, lit(?A)}
    end

    test "\\1 after a group" do
      assert parse("(a)\\1", []) ==
               {:ok, concat([{:group, 1, nil, lit(?a)}, {:backreference, 1, nil}])}
    end

    test "\\1 before its group" do
      assert parse("\\1(a)", []) ==
               {:ok, concat([{:backreference, 1, nil}, {:group, 1, nil, lit(?a)}])}
    end

    test "\\12 with fewer groups is an octal escape" do
      assert parse("(a)\\12", []) == {:ok, concat([{:group, 1, nil, lit(?a)}, lit(?\n)])}
    end

    test "\\1234 with fewer groups is an octal escape plus a literal digit" do
      assert parse("(a)\\1234", []) ==
               {:ok, concat([{:group, 1, nil, lit(?a)}, lit(?S), lit(?4)])}
    end

    test "\\12 with enough groups is a backreference" do
      pattern = String.duplicate("(a)", 12) <> "\\12"

      assert {:ok, {:concatenation, items}} = parse(pattern, [])
      assert List.last(items) == {:backreference, 12, nil}
    end

    test "\\10 before its group is an octal escape" do
      pattern = "\\10" <> String.duplicate("(a)", 10)

      assert {:ok, {:concatenation, items}} = parse(pattern, [])
      assert hd(items) == lit(8)
    end

    test "\\10 in a branch reset counts the groups of the current branch only" do
      pattern = "(?|" <> String.duplicate("(a)", 10) <> "|\\10)"

      assert {:ok, {:branch_reset_group, {:alternation, [_branch, branch]}}} = parse(pattern, [])
      assert branch == lit(8)
    end

    test "\\8 is a backreference" do
      pattern = String.duplicate("(a)", 8) <> "\\8"

      assert {:ok, {:concatenation, items}} = parse(pattern, [])
      assert List.last(items) == {:backreference, 8, nil}
    end

    test "\\N" do
      assert parse("\\N", []) == {:ok, {:not_newline}}
    end

    test "\\N{U+41}" do
      assert parse("\\N{U+41}", [:unicode]) == {:ok, lit(?A)}
    end

    test "\\N{U+41} with spaces" do
      assert parse("\\N{ U+41 }", [:unicode]) == {:ok, lit(?A)}
    end

    test "\\N{U+ } without digits" do
      assert parse("\\N{U+ }", [:unicode]) == {:ok, lit(0)}
    end

    test "\\N{U+41} in a class" do
      assert parse("[\\N{U+41}-\\N{U+43}]", [:unicode]) ==
               {:ok, {:class, false, [{:range, ?A, ?C}]}}
    end

    test "\\N with a brace quantifier" do
      assert parse("\\N{2}", []) == {:ok, quantifier(2, 2, "greedy", {:not_newline})}
    end

    test "\\pL" do
      assert parse("\\pL", []) == {:ok, {:unicode_property, "L", false}}
    end

    test "\\p{^L}" do
      assert parse("\\p{^L}", []) == {:ok, {:unicode_property, "L", true}}
    end

    test "\\P{Lu}" do
      assert parse("\\P{Lu}", []) == {:ok, {:unicode_property, "Lu", true}}
    end

    test "\\P{^Lu}" do
      assert parse("\\P{^Lu}", []) == {:ok, {:unicode_property, "Lu", false}}
    end

    test "gives each spelling of a property the same name" do
      for {source, name} <- [
            {"\\p{greek}", "scx=Grek"},
            {"\\p{Script=Grek}", "sc=Grek"},
            {"\\p{L&}", "LC"},
            {"\\p{bc=AL}", "bidiAL"},
            {"\\p{White_Space}", "space"},
            {"\\pl", "L"}
          ] do
        assert parse(source, []) == {:ok, {:unicode_property, name, false}}
      end
    end

    test "skips whitespace, hyphens and underscores before the ^ of a property" do
      for source <- ["\\p{ ^Lu}", "\\p{_^-Lu}", "\\p{\t^ Lu}"] do
        assert parse(source, []) == {:ok, {:unicode_property, "Lu", true}}
      end
    end

    test "\\d and \\D" do
      assert parse("\\d\\D", []) ==
               {:ok, concat([{:shorthand, "d", false}, {:shorthand, "d", true}])}
    end

    test "anchor escapes" do
      assert parse("\\A\\B\\G\\Z\\b\\z", []) ==
               {:ok,
                concat([
                  {:anchor, "subjectStart"},
                  {:anchor, "nonWordBoundary"},
                  {:anchor, "matchStart"},
                  {:anchor, "subjectEndBeforeFinalNewline"},
                  {:anchor, "wordBoundary"},
                  {:anchor, "subjectEnd"}
                ])}
    end

    test "\\R \\X \\C \\K" do
      assert parse("\\R\\X\\C\\K", []) ==
               {:ok,
                concat([
                  {:newline_sequence},
                  {:grapheme_cluster},
                  {:single_byte},
                  {:match_start_reset}
                ])}
    end

    test "an escaped literal" do
      assert parse("\\.", []) == {:ok, lit(?.)}
    end

    test "an escaped non-ASCII char with unicode" do
      assert parse("\\é", [:unicode]) == {:ok, lit(?é)}
    end

    test "a quantified escape" do
      assert parse("\\d+", []) == {:ok, quantifier(1, nil, "greedy", {:shorthand, "d", false})}
    end

    test "an escaped space in extended mode" do
      assert parse("a\\ b", [:extended]) == {:ok, concat([lit(?a), lit(?\s), lit(?b)])}
    end
  end

  describe "character classes" do
    test "[abc]" do
      assert parse("[abc]", []) == {:ok, {:class, false, [lit(?a), lit(?b), lit(?c)]}}
    end

    test "[^a]" do
      assert parse("[^a]", []) == {:ok, {:class, true, [lit(?a)]}}
    end

    test "[]a]" do
      assert parse("[]a]", []) == {:ok, {:class, false, [lit(?]), lit(?a)]}}
    end

    test "[a-z]" do
      assert parse("[a-z]", []) == {:ok, {:class, false, [{:range, ?a, ?z}]}}
    end

    test "[a-]" do
      assert parse("[a-]", []) == {:ok, {:class, false, [lit(?a), lit(?-)]}}
    end

    test "[\\d-] where - is literal before ]" do
      assert parse("[\\d-]", []) == {:ok, {:class, false, [{:shorthand, "d", false}, lit(?-)]}}
    end

    test "[\\w]" do
      assert parse("[\\w]", []) == {:ok, {:class, false, [{:shorthand, "w", false}]}}
    end

    test "[\\W]" do
      assert parse("[\\W]", []) == {:ok, {:class, false, [{:shorthand, "w", true}]}}
    end

    test "[\\p{L}]" do
      assert parse("[\\p{L}]", []) == {:ok, {:class, false, [{:unicode_property, "L", false}]}}
    end

    test "[\\P{^L}]" do
      assert parse("[\\P{^L}]", []) == {:ok, {:class, false, [{:unicode_property, "L", false}]}}
    end

    test "[[:alpha:]]" do
      assert parse("[[:alpha:]]", []) == {:ok, {:class, false, [{:posix_class, "alpha", false}]}}
    end

    test "[[:^digit:]]" do
      assert parse("[[:^digit:]]", []) == {:ok, {:class, false, [{:posix_class, "digit", true}]}}
    end

    test "[ that doesn't start a POSIX class" do
      assert parse("[[:a]", []) == {:ok, {:class, false, [lit(?[), lit(?:), lit(?a)]}}
    end

    test "[\\x41-\\x5A]" do
      assert parse("[\\x41-\\x5A]", []) == {:ok, {:class, false, [{:range, ?A, ?Z}]}}
    end

    test "[\\b]" do
      assert parse("[\\b]", []) == {:ok, {:class, false, [lit(8)]}}
    end

    test "class-only escapes" do
      assert parse("[\\8\\g\\k\\12]", []) ==
               {:ok, {:class, false, [lit(?8), lit(?g), lit(?k), lit(0o12)]}}
    end

    test "[\\Qa-z\\E]" do
      assert parse("[\\Qa-z\\E]", []) == {:ok, {:class, false, [lit(?a), lit(?-), lit(?z)]}}
    end

    test "a range ending in a quote" do
      assert parse("[a-\\Qz\\E]", []) == {:ok, {:class, false, [{:range, ?a, ?z}]}}
    end

    test "a quoted backslash" do
      assert parse("[\\Q\\\\E]", []) == {:ok, {:class, false, [lit(?\\)]}}
    end

    test "] first after an empty quote" do
      assert parse("[\\Q\\E]]", []) == {:ok, {:class, false, [lit(?])]}}
    end

    test "^ after an \\E" do
      assert parse("[\\E^a]", []) == {:ok, {:class, true, [lit(?a)]}}
    end

    test "^ after an empty quote" do
      assert parse("[\\Q\\E^]]", []) == {:ok, {:class, true, [lit(?])]}}
    end

    test "^ after a space with extended_more" do
      assert parse("(?xx)[ ^a]", []) ==
               {:ok, concat([{:option_setting, false, "xx", ""}, {:class, true, [lit(?a)]}])}
    end

    test "a second ^" do
      assert parse("[^\\E^]", []) == {:ok, {:class, true, [lit(?^)]}}
    end

    test "a quoted ^" do
      assert parse("[\\Q^\\E]", []) == {:ok, {:class, false, [lit(?^)]}}
    end

    test "a range over an \\E before the dash" do
      assert parse("[a\\E-c]", []) == {:ok, {:class, false, [{:range, ?a, ?c}]}}
    end

    test "a range over an \\E after the dash" do
      assert parse("[a-\\Ec]", []) == {:ok, {:class, false, [{:range, ?a, ?c}]}}
    end

    test "a range from ]" do
      assert parse("[]-a]", []) == {:ok, {:class, false, [{:range, ?], ?a}]}}
    end

    test "a range of one char" do
      assert parse("[a-a]", []) == {:ok, {:class, false, [{:range, ?a, ?a}]}}
    end

    test "a range to a quoted ]" do
      assert parse("[!-\\Q]\\E]", []) == {:ok, {:class, false, [{:range, ?!, ?]}]}}
    end

    test "a range to a quoted -" do
      assert parse("[+-\\Q-\\E]", []) == {:ok, {:class, false, [{:range, ?+, ?-}]}}
    end

    test "a - before an \\E and ]" do
      assert parse("[a-\\E]", []) == {:ok, {:class, false, [lit(?a), lit(?-)]}}
    end

    test "a - before an \\E and ], with another ] after them" do
      assert parse("[!-\\E]]", []) ==
               {:ok, concat([{:class, false, [lit(?!), lit(?-)]}, lit(?])])}
    end

    test "a - before an empty quote and ]" do
      assert parse("[a-\\Q\\E]", []) == {:ok, {:class, false, [lit(?a), lit(?-)]}}
    end

    test "a - between two \\E" do
      assert parse("[a\\E-\\E]", []) == {:ok, {:class, false, [lit(?a), lit(?-)]}}
    end

    test "a - after a shorthand and before an \\E" do
      assert parse("[\\d-\\E]", []) == {:ok, {:class, false, [{:shorthand, "d", false}, lit(?-)]}}
    end

    test "a - after a POSIX class and before ]" do
      assert parse("[[:digit:]-]", []) ==
               {:ok, {:class, false, [{:posix_class, "digit", false}, lit(?-)]}}
    end

    test "two - before an \\E" do
      assert parse("[--\\E]", []) == {:ok, {:class, false, [lit(?-), lit(?-)]}}
    end

    test "a range from -" do
      assert parse("[--a]", []) == {:ok, {:class, false, [{:range, ?-, ?a}]}}
    end

    test "a range over a space before the dash with extended_more" do
      assert parse("(?xx)[a -c]", []) ==
               {:ok,
                concat([{:option_setting, false, "xx", ""}, {:class, false, [{:range, ?a, ?c}]}])}
    end

    test "a range over a space after the dash with extended_more" do
      assert parse("(?xx)[a- b]", []) ==
               {:ok,
                concat([{:option_setting, false, "xx", ""}, {:class, false, [{:range, ?a, ?b}]}])}
    end

    test "a range from an escaped tab with extended_more" do
      assert parse("(?xx)[\\t- b]", []) ==
               {:ok,
                concat([{:option_setting, false, "xx", ""}, {:class, false, [{:range, ?\t, ?b}]}])}
    end

    test "a - after an ignored tab with extended_more" do
      assert parse("(?xx)[\t- b]", []) ==
               {:ok,
                concat([{:option_setting, false, "xx", ""}, {:class, false, [lit(?-), lit(?b)]}])}
    end

    test "a range from - over spaces with extended_more" do
      assert parse("(?xx)[ - -a]", []) ==
               {:ok,
                concat([{:option_setting, false, "xx", ""}, {:class, false, [{:range, ?-, ?a}]}])}
    end

    test "a - before an \\E, a space and ] with extended_more" do
      assert parse("(?xx)[a-\\E ]", []) ==
               {:ok,
                concat([{:option_setting, false, "xx", ""}, {:class, false, [lit(?a), lit(?-)]}])}
    end

    test "an astral range with unicode" do
      assert parse("[😀-😎]", [:unicode]) == {:ok, {:class, false, [{:range, 0x1F600, 0x1F60E}]}}
    end

    test "spaces in a class in extended mode" do
      assert parse("[a b]", [:extended]) == {:ok, {:class, false, [lit(?a), lit(?\s), lit(?b)]}}
    end

    test "a quantified class" do
      assert parse("[a]+", []) == {:ok, quantifier(1, nil, "greedy", {:class, false, [lit(?a)]})}
    end

    test "the word start class" do
      assert parse("[[:<:]]", []) ==
               {:ok,
                concat([
                  {:anchor, "wordBoundary"},
                  {:lookaround, "ahead", false, true, {:shorthand, "w", false}, nil}
                ])}
    end

    test "the word end class" do
      assert parse("[[:>:]]", []) ==
               {:ok,
                concat([
                  {:anchor, "wordBoundary"},
                  {:lookaround, "behind", false, true, {:shorthand, "w", false}, [1]}
                ])}
    end

    test "a quantified word start class between items" do
      assert parse("a[[:<:]]?b", []) ==
               {:ok,
                concat([
                  needed(?b),
                  lit(?a),
                  {:anchor, "wordBoundary"},
                  quantifier(
                    0,
                    1,
                    "greedy",
                    {:lookaround, "ahead", false, true, {:shorthand, "w", false}, nil}
                  ),
                  lit(?b)
                ])}
    end

    test "the word start class with ucp" do
      assert parse("[[:<:]]", [:ucp]) ==
               {:ok,
                concat([
                  {:anchor, "wordBoundary"},
                  {:lookaround, "ahead", false, true, {:unicode_property, "Xwd", false}, nil}
                ])}
    end

    test "the word end class with a UCP start option" do
      assert parse("(*UCP)[[:>:]]", []) ==
               {:ok,
                concat([
                  {:start_option, "UCP", nil},
                  {:anchor, "wordBoundary"},
                  {:lookaround, "behind", false, true, {:unicode_property, "Xwd", false}, [1]}
                ])}
    end
  end

  describe "extended character classes" do
    @all_characters {:class, false, [{:range, 0, 0x10FFFF}]}

    defp class(items, negated? \\ false), do: {:class, negated?, items}

    defp class_of(char), do: class([lit(char)])

    defp nested(depth, operand) do
      "(?[" <> String.duplicate("(", depth) <> operand <> String.duplicate(")", depth) <> "])"
    end

    defp operation(operator, operands), do: {:class_operation, operator, operands}

    test "each binary operator" do
      operands = [class_of(?a), class_of(?b)]

      assert parse("(?[ [a] + [b] ])", []) == {:ok, operation("or", operands)}
      assert parse("(?[ [a] | [b] ])", []) == {:ok, operation("or", operands)}
      assert parse("(?[ [a] & [b] ])", []) == {:ok, operation("and", operands)}
      assert parse("(?[ [a] - [b] ])", []) == {:ok, operation("subtract", operands)}
      assert parse("(?[ [a] ^ [b] ])", []) == {:ok, operation("xor", operands)}
    end

    test "!" do
      negated = operation("not", [class_of(?a)])

      assert parse("(?[ ![a] ])", []) == {:ok, negated}
      assert parse("(?[ ! ! [a] ])", []) == {:ok, operation("not", [negated])}
    end

    test "at most two ! in a row" do
      negated = operation("not", [class_of(?a)])

      assert parse("(?[ !!![a] ])", []) == {:ok, negated}
      assert parse("(?[ !!!![a] ])", []) == {:ok, operation("not", [negated])}
    end

    test "! binds tighter than &" do
      assert parse("(?[ ![a] & [b] ])", []) ==
               {:ok, operation("and", [operation("not", [class_of(?a)]), class_of(?b)])}
    end

    test "& binds tighter than the other binary operators" do
      for {char, operator} <- [{"+", "or"}, {"|", "or"}, {"-", "subtract"}, {"^", "xor"}] do
        assert parse("(?[ [a] #{char} [b] & [c] ])", []) ==
                 {:ok,
                  operation(operator, [
                    class_of(?a),
                    operation("and", [class_of(?b), class_of(?c)])
                  ])}

        assert parse("(?[ [a] & [b] #{char} [c] ])", []) ==
                 {:ok,
                  operation(operator, [
                    operation("and", [class_of(?a), class_of(?b)]),
                    class_of(?c)
                  ])}
      end
    end

    test "operators of one level group from the left" do
      assert parse("(?[ [a] - [b] + [c] ])", []) ==
               {:ok,
                operation("or", [
                  operation("subtract", [class_of(?a), class_of(?b)]),
                  class_of(?c)
                ])}

      assert parse("(?[ [a] & [b] & [c] ])", []) ==
               {:ok,
                operation("and", [operation("and", [class_of(?a), class_of(?b)]), class_of(?c)])}
    end

    test "parentheses group operators and make no node" do
      union = operation("or", [class_of(?b), class_of(?c)])

      assert parse("(?[ [a] - ([b] + [c]) ])", []) ==
               {:ok, operation("subtract", [class_of(?a), union])}

      assert parse("(?[ ([b] + [c]) ])", []) == {:ok, union}
      assert parse("(?[ [b] + ([c]) ])", []) == {:ok, union}
    end

    test "a single operand without brackets is an ordinary class" do
      assert parse("(?[ \\d ])", []) == {:ok, class([{:shorthand, "d", false}])}
      assert parse("(?[\\n])", []) == {:ok, class_of(?\n)}
      assert parse("(?[ \\b ])", []) == {:ok, class_of(?\b)}
      assert parse("(?[ \\] ])", []) == {:ok, class_of(?])}
      assert parse("(?[ [:^digit:] ])", []) == {:ok, class([{:posix_class, "digit", true}])}
      assert parse("(?[ \\P{Lu} ])", []) == {:ok, class([{:unicode_property, "Lu", true}])}
    end

    test "a single operand in brackets is a union of one operand" do
      assert parse("(?[[a]])", []) == {:ok, operation("or", [class_of(?a)])}
      assert parse("(?[ [^a] ])", []) == {:ok, operation("or", [class([lit(?a)], true)])}
      assert parse("(?[ (([a])) ])", []) == {:ok, operation("or", [class_of(?a)])}

      assert parse("(?[ \\Q\\E(\\d) ])", []) ==
               {:ok, operation("or", [class([{:shorthand, "d", false}])])}

      # Not a POSIX class
      assert parse("(?[ [:a] ])", []) == {:ok, operation("or", [class([lit(?:), lit(?a)])])}
    end

    test "operands without brackets in an operation" do
      assert parse("(?[ [:digit:] - \\n & \\d ])", []) ==
               {:ok,
                operation("subtract", [
                  class([{:posix_class, "digit", false}]),
                  operation("and", [class_of(?\n), class([{:shorthand, "d", false}])])
                ])}
    end

    test "a ] first in a bracketed class" do
      assert parse("(?[ [ ^ ]a] ])", []) ==
               {:ok, operation("or", [class([lit(?]), lit(?a)], true)])}
    end

    test "spaces and tabs in it are skipped, unless they're quoted or escaped" do
      assert parse("(?[\t [ a\t]\t+ [b - c] \t])", []) ==
               {:ok, operation("or", [class_of(?a), class([{:range, ?b, ?c}])])}

      assert parse("(?[ [\\Q \\E] + [\\\t] ])", []) ==
               {:ok, operation("or", [class_of(?\s), class_of(?\t)])}
    end

    test "spaces in an ordinary class after it are kept" do
      assert parse("(?[ [a b] ])[ c]", []) ==
               {:ok,
                concat([
                  operation("or", [class([lit(?a), lit(?b)])]),
                  class([lit(?\s), lit(?c)])
                ])}
    end

    test "\\E and empty quotes in it are skipped" do
      assert parse("(?[\\Q\\E[a]\\E+\\Q\\E\\E[b]\\E])", []) ==
               {:ok, operation("or", [class_of(?a), class_of(?b)])}
    end

    test "a quantifier after it" do
      assert parse("(?[ [a] ]){2,3}?", []) ==
               {:ok, quantifier(2, 3, "lazy", operation("or", [class_of(?a)]))}
    end

    test "in the branches of a conditional" do
      assert {:ok, {:concatenation, items}} = parse("(x)?(?(1)(?[ [a] ])|(?[ \\d ]))", [])

      assert {:conditional, _condition, yes, no} = List.last(items)
      assert yes == operation("or", [class_of(?a)])
      assert no == class([{:shorthand, "d", false}])
    end

    test "in a lookbehind" do
      union = operation("or", [class_of(?a), class_of(?b)])

      assert parse("(?<=(?[ [a] + [b] ]))", []) ==
               {:ok, {:lookaround, "behind", false, true, union, [1]}}
    end

    test "15 levels of nesting" do
      assert parse(nested(13, "[a]"), []) == {:ok, operation("or", [class_of(?a)])}

      assert parse(nested(14, "\\d"), []) ==
               {:ok, operation("or", [class([{:shorthand, "d", false}])])}
    end

    # After \C on a 3-byte character such a class takes the rest of it
    test "one that matches everything becomes a class of all characters" do
      assert parse("\\C(?[ [^a] + [a] ])", [:unicode]) ==
               {:ok, concat([{:single_byte}, @all_characters])}

      assert parse("\\C(?[ [^a] + [a] ])", []) ==
               {:ok, concat([{:single_byte}, class([{:range, 0, 0xFF}])])}

      assert parse("(*NO_AUTO_POSSESS)\\C(?[ [^a] + [a] ])", [:unicode]) ==
               {:ok,
                concat([
                  {:start_option, "NO_AUTO_POSSESS", nil},
                  {:single_byte},
                  @all_characters
                ])}
    end

    test "one that doesn't match everything stays an operation" do
      assert parse("\\C(?[ [^a] + [b] ])", [:unicode]) ==
               {:ok,
                concat([
                  {:single_byte},
                  operation("or", [class([lit(?a)], true), class_of(?b)])
                ])}
    end

    test "the ucp and caseless options count for what matches everything" do
      shorthands = "\\C(?[ [\\w] + [\\W] ])"
      kept = "\\C(?[ [^k] + [k] ])"

      assert parse(shorthands, [:unicode]) == {:ok, concat([{:single_byte}, @all_characters])}
      assert {:ok, {:concatenation, [_byte, operation]}} = parse(shorthands, [:unicode, :ucp])
      assert elem(operation, 0) == :class_operation

      assert parse(kept, [:unicode]) == {:ok, concat([{:single_byte}, @all_characters])}
      assert {:ok, {:concatenation, [_byte, operation]}} = parse(kept, [:unicode, :caseless])
      assert elem(operation, 0) == :class_operation
    end

    test "a repeat that PCRE2 makes possessive" do
      source = "c(?R)a|(?[ [a] + [b] ])*\\d?"
      union = operation("or", [class_of(?a), class_of(?b)])

      assert {:ok, {:concatenation, [_risky_length, {:alternation, [_call, branch]}]}} =
               parse(source, [])

      assert {:concatenation, [repeat, _digit]} = branch

      assert repeat == quantifier(0, nil, "possessive", union)
    end

    test "invalid ones" do
      for source <- [
            "(?[",
            "(?[]",
            "(?[ ])",
            "(?[a])",
            "(?[\n[a]])",
            "(?[ [a]",
            "(?[ [a] ]",
            "(?[ [a] ] )",
            "(?[ [a] [b] ])",
            "(?[ [a] \\d ])",
            "(?[ [a] ![b] ])",
            "(?[ [a] + ])",
            "(?[ + [a] ])",
            "(?[ [a] && [b] ])",
            "(?[ ! ])",
            "(?[ () ])",
            "(?[ (",
            "(?[ ([a] ])",
            "(?[ [a]) ])",
            "(?[ \\Qa\\E ])",
            "(?[ \\B ])",
            "(?[ \\N ])",
            "(?[ [a] \\",
            "(?[ [:alpha:] [:digit:] ])"
          ] do
        assert {source, parse(source, [:extended])} == {source, :error}
      end
    end
  end

  describe "named groups" do
    test "angle brackets" do
      assert parse("(?<n>a)", []) == {:ok, {:group, 1, "n", lit(?a)}}
    end

    test "quotes" do
      assert parse("(?'n'a)", []) == {:ok, {:group, 1, "n", lit(?a)}}
    end

    test "Python syntax" do
      assert parse("(?P<n>a)", []) == {:ok, {:group, 1, "n", lit(?a)}}
    end

    test "a non-ASCII name with unicode" do
      assert parse("(?<é1_>a)", [:unicode]) == {:ok, {:group, 1, "é1_", lit(?a)}}
    end

    test "numbered after an unnamed group" do
      assert parse("(a)(?<n>b)", []) ==
               {:ok, concat([{:group, 1, nil, lit(?a)}, {:group, 2, "n", lit(?b)}])}
    end
  end

  describe "options" do
    test "an option setting" do
      assert parse("(?i)a", []) == {:ok, concat([{:option_setting, false, "i", ""}, lit(?a)])}
    end

    test "an option group" do
      assert parse("(?i:a)", []) == {:ok, {:option_group, false, "i", "", lit(?a)}}
    end

    test "set and unset letters" do
      assert parse("(?aDi-sm)", []) == {:ok, {:option_setting, false, "aDi", "sm"}}
    end

    test "extended up to the end of the enclosing group" do
      assert parse("((?x) a b) c", []) ==
               {:ok,
                concat([
                  {:group, 1, nil, concat([{:option_setting, false, "x", ""}, lit(?a), lit(?b)])},
                  lit(?\s),
                  lit(?c)
                ])}
    end

    test "extended up to the end of an alpha assertion" do
      assert parse("(*pla:(?x) a) b", []) ==
               {:ok,
                concat([
                  {:lookaround, "ahead", false, true,
                   concat([{:option_setting, false, "x", ""}, lit(?a)]), nil},
                  lit(?\s),
                  lit(?b)
                ])}
    end

    test "extended up to the end of an assertion condition" do
      assert parse("(?(?=(?x) a) b)", []) ==
               {:ok,
                {:conditional,
                 {:assertion_condition,
                  {:lookaround, "ahead", false, true,
                   concat([{:option_setting, false, "x", ""}, lit(?a)]), nil}},
                 concat([lit(?\s), lit(?b)]), nil}}
    end

    test "an option setting without letters" do
      assert parse("(?)", []) == {:ok, {:option_setting, false, "", ""}}
    end

    test "extended inside an option group only" do
      assert parse("(?x: a) b", []) ==
               {:ok, concat([{:option_group, false, "x", "", lit(?a)}, lit(?\s), lit(?b)])}
    end

    test "a reset" do
      assert parse("(?^) a", [:extended]) ==
               {:ok, concat([{:option_setting, true, "", ""}, lit(?\s), lit(?a)])}
    end

    test "a reset with letters" do
      assert parse("(?^i:a)", []) == {:ok, {:option_group, true, "i", "", lit(?a)}}
    end

    test "unsetting extended" do
      assert parse("(?-x) a", [:extended]) ==
               {:ok, concat([{:option_setting, false, "", "x"}, lit(?\s), lit(?a)])}
    end

    test "extended_more skips spaces and tabs in a class" do
      assert parse("(?xx)[a b\t]", []) ==
               {:ok,
                concat([
                  {:option_setting, false, "xx", ""},
                  {:class, false, [lit(?a), lit(?b)]}
                ])}
    end

    test "a space before a first ] with extended_more" do
      assert parse("(?xx)[ ]]", []) ==
               {:ok, concat([{:option_setting, false, "xx", ""}, {:class, false, [lit(?])]}])}
    end

    test "a single x keeps spaces in a class" do
      assert parse("(?x)[a b]", []) ==
               {:ok,
                concat([
                  {:option_setting, false, "x", ""},
                  {:class, false, [lit(?a), lit(?\s), lit(?b)]}
                ])}
    end

    test "no_auto_capture" do
      assert parse("(?n)(a)", []) ==
               {:ok, concat([{:option_setting, false, "n", ""}, {:non_capturing_group, lit(?a)}])}
    end

    test "unsetting no_auto_capture" do
      assert parse("(?-n)(a)", [:no_auto_capture]) ==
               {:ok, concat([{:option_setting, false, "", "n"}, {:group, 1, nil, lit(?a)}])}
    end
  end

  describe "lookarounds" do
    test "positive lookahead" do
      assert parse("(?=a)", []) == {:ok, {:lookaround, "ahead", false, true, lit(?a), nil}}
    end

    test "negative lookahead" do
      assert parse("(?!a)", []) == {:ok, {:lookaround, "ahead", true, true, lit(?a), nil}}
    end

    test "non-atomic positive lookahead" do
      assert parse("(?*a)", []) == {:ok, {:lookaround, "ahead", false, false, lit(?a), nil}}
    end

    test "positive lookbehind" do
      assert parse("(?<=a)", []) == {:ok, {:lookaround, "behind", false, true, lit(?a), [1]}}
    end

    test "negative lookbehind" do
      assert parse("(?<!a)", []) == {:ok, {:lookaround, "behind", true, true, lit(?a), [1]}}
    end

    test "non-atomic positive lookbehind" do
      assert parse("(?<*a)", []) == {:ok, {:lookaround, "behind", false, false, lit(?a), [1]}}
    end
  end

  describe "alpha assertions" do
    test "a lookaround" do
      assert parse("(*pla:a)", []) == {:ok, {:lookaround, "ahead", false, true, lit(?a), nil}}
    end

    test "a non-atomic lookbehind" do
      assert parse("(*naplb:a)", []) == {:ok, {:lookaround, "behind", false, false, lit(?a), [1]}}
    end

    test "the long names of the non-atomic lookarounds" do
      assert parse("(*non_atomic_positive_lookahead:a)", []) == parse("(*napla:a)", [])
      assert parse("(*non_atomic_positive_lookbehind:a)", []) == parse("(*naplb:a)", [])
    end

    test "an atomic group" do
      assert parse("(*atomic:a)", []) == {:ok, {:atomic_group, lit(?a)}}
    end

    test "a script run" do
      assert parse("(*sr:ab)", []) == {:ok, {:script_run, false, concat([lit(?a), lit(?b)])}}
    end

    test "an atomic script run" do
      assert parse("(*asr:ab)", []) == {:ok, {:script_run, true, concat([lit(?a), lit(?b)])}}
    end
  end

  describe "branch reset groups" do
    test "numbering" do
      assert parse("(?|(a)|(b))(c)", []) ==
               {:ok,
                concat([
                  {:branch_reset_group,
                   {:alternation, [{:group, 1, nil, lit(?a)}, {:group, 1, nil, lit(?b)}]}},
                  {:group, 2, nil, lit(?c)}
                ])}
    end

    test "numbering after the branch with the most groups" do
      assert parse("(?|(a)(b)|(c))(d)", []) ==
               {:ok,
                concat([
                  {:branch_reset_group,
                   {:alternation,
                    [
                      concat([{:group, 1, nil, lit(?a)}, {:group, 2, nil, lit(?b)}]),
                      {:group, 1, nil, lit(?c)}
                    ]}},
                  {:group, 3, nil, lit(?d)}
                ])}
    end

    test "one branch" do
      assert parse("(?|a)", []) == {:ok, {:branch_reset_group, lit(?a)}}
    end
  end

  describe "references" do
    test "\\g with a number" do
      assert parse("(a)\\g1", []) ==
               {:ok, concat([{:group, 1, nil, lit(?a)}, {:backreference, 1, nil}])}
    end

    test "\\g with a braced relative number" do
      assert parse("(a)(b)\\g{-1}", []) ==
               {:ok,
                concat([
                  {:group, 1, nil, lit(?a)},
                  {:group, 2, nil, lit(?b)},
                  {:backreference, 2, nil}
                ])}
    end

    test "\\g with a braced forward relative number" do
      assert parse("\\g{+1}(a)", []) ==
               {:ok, concat([{:backreference, 1, nil}, {:group, 1, nil, lit(?a)}])}
    end

    test "\\g with a braced number" do
      assert parse("(a)\\g{1}", []) ==
               {:ok, concat([{:group, 1, nil, lit(?a)}, {:backreference, 1, nil}])}
    end

    test "\\g with a braced name" do
      assert parse("(?<n>a)\\g{n}", []) ==
               {:ok, concat([{:group, 1, "n", lit(?a)}, {:backreference, nil, "n"}])}
    end

    test "\\g with a relative number without delimiters" do
      assert parse("(a)(b)\\g-1", []) ==
               {:ok,
                concat([
                  {:group, 1, nil, lit(?a)},
                  {:group, 2, nil, lit(?b)},
                  {:backreference, 2, nil}
                ])}
    end

    test "\\g with a relative number in a branch reset" do
      assert parse("(?|(a)(b)|(c)\\g-1)", []) ==
               {:ok,
                {:branch_reset_group,
                 {:alternation,
                  [
                    concat([{:group, 1, nil, lit(?a)}, {:group, 2, nil, lit(?b)}]),
                    concat([{:group, 1, nil, lit(?c)}, {:backreference, 1, nil}])
                  ]}}}
    end

    test "\\g with spaces and tabs around a braced number" do
      assert parse("(a)\\g{ \t1\t }", []) ==
               {:ok, concat([{:group, 1, nil, lit(?a)}, {:backreference, 1, nil}])}
    end

    test "\\g with spaces around a braced name" do
      assert parse("(?<n>a)\\g{ n }", []) ==
               {:ok, concat([{:group, 1, "n", lit(?a)}, {:backreference, nil, "n"}])}
    end

    test "\\g with an angle-bracketed number" do
      assert parse("(a)\\g<1>", []) ==
               {:ok,
                concat([
                  min_length(2),
                  risky(20),
                  {:group, 1, nil, lit(?a)},
                  {:subroutine, 1, nil}
                ])}
    end

    test "\\g with an angle-bracketed relative number" do
      assert parse("(a)\\g<-1>", []) ==
               {:ok,
                concat([
                  min_length(2),
                  risky(20),
                  {:group, 1, nil, lit(?a)},
                  {:subroutine, 1, nil}
                ])}
    end

    test "\\g with a quoted name" do
      assert parse("(?<n>a)\\g'n'", []) ==
               {:ok,
                concat([
                  min_length(2),
                  risky(20),
                  {:group, 1, "n", lit(?a)},
                  {:subroutine, nil, "n"}
                ])}
    end

    test "\\k with an angle-bracketed name" do
      assert parse("(?<n>a)\\k<n>", []) ==
               {:ok, concat([{:group, 1, "n", lit(?a)}, {:backreference, nil, "n"}])}
    end

    test "\\k with a braced name" do
      assert parse("(?<n>a)\\k{n}", []) ==
               {:ok, concat([{:group, 1, "n", lit(?a)}, {:backreference, nil, "n"}])}
    end

    test "\\k with spaces and tabs around a braced name" do
      assert parse("(?<n>a)\\k{ n\t}", []) ==
               {:ok, concat([{:group, 1, "n", lit(?a)}, {:backreference, nil, "n"}])}
    end

    test "(?P=name)" do
      assert parse("(?P<n>a)(?P=n)", []) ==
               {:ok, concat([{:group, 1, "n", lit(?a)}, {:backreference, nil, "n"}])}
    end

    test "(?P>name)" do
      assert parse("(?P<n>a)(?P>n)", []) ==
               {:ok,
                concat([
                  min_length(2),
                  risky(20),
                  {:group, 1, "n", lit(?a)},
                  {:subroutine, nil, "n"}
                ])}
    end

    test "(?&name)" do
      assert parse("(?<n>a)(?&n)", []) ==
               {:ok,
                concat([
                  min_length(2),
                  risky(20),
                  {:group, 1, "n", lit(?a)},
                  {:subroutine, nil, "n"}
                ])}
    end

    test "(?R)" do
      assert parse("a(?R)?", []) ==
               {:ok,
                concat([
                  min_length(1),
                  risky(20),
                  lit(?a),
                  quantifier(0, 1, "greedy", {:subroutine, 0, nil})
                ])}
    end

    test "a numbered subroutine call" do
      assert parse("(a)(?1)", []) ==
               {:ok,
                concat([
                  min_length(2),
                  risky(20),
                  {:group, 1, nil, lit(?a)},
                  {:subroutine, 1, nil}
                ])}
    end

    test "a forward relative subroutine call" do
      assert parse("(?+1)(a)", []) ==
               {:ok,
                concat([
                  needed(?a),
                  min_length(2),
                  risky(20),
                  {:subroutine, 1, nil},
                  {:group, 1, nil, lit(?a)}
                ])}
    end

    test "a backward relative subroutine call" do
      assert parse("(a)(?-1)", []) ==
               {:ok,
                concat([
                  min_length(2),
                  risky(20),
                  {:group, 1, nil, lit(?a)},
                  {:subroutine, 1, nil}
                ])}
    end
  end

  describe "conditionals" do
    test "on a group number" do
      assert parse("(a)(?(1)b|c)", []) ==
               {:ok,
                concat([
                  {:group, 1, nil, lit(?a)},
                  {:conditional, {:group_condition, 1, nil}, lit(?b), lit(?c)}
                ])}
    end

    test "on a relative group number" do
      assert parse("(a)(?(-1)b)", []) ==
               {:ok,
                concat([
                  {:group, 1, nil, lit(?a)},
                  {:conditional, {:group_condition, 1, nil}, lit(?b), nil}
                ])}
    end

    test "on a bare name" do
      assert parse("(?<n>a)(?(n)b)", []) ==
               {:ok,
                concat([
                  {:group, 1, "n", lit(?a)},
                  {:conditional, {:group_condition, nil, "n"}, lit(?b), nil}
                ])}
    end

    test "on an angle-bracketed name" do
      assert parse("(?<n>a)(?(<n>)b)", []) ==
               {:ok,
                concat([
                  {:group, 1, "n", lit(?a)},
                  {:conditional, {:group_condition, nil, "n"}, lit(?b), nil}
                ])}
    end

    test "on a name with a non-ASCII letter" do
      assert parse("(?<é>a)(?(é)b)", [:unicode]) == parse("(?<é>a)(?(<é>)b)", [:unicode])
    end

    test "on a quoted name that has another meaning as a bare word" do
      for name <- ["DEFINE", "R", "R1", "VERSION1"] do
        assert {:ok,
                {:concatenation,
                 [_group, {:conditional, {:group_condition, nil, ^name}, _yes, nil}]}} =
                 parse("(?<#{name}>a)(?(<#{name}>)b)", [])
      end
    end

    test "on a bare name that starts like another condition" do
      for name <- ["DEFINED", "R1x", "Rx", "VERSION"] do
        assert parse("(?<#{name}>a)(?(#{name})b)", []) ==
                 parse("(?<#{name}>a)(?(<#{name}>)b)", [])
      end
    end

    test "on a recursion" do
      assert parse("(?(R)a|b)", []) ==
               {:ok, {:conditional, {:recursion_condition, nil, nil}, lit(?a), lit(?b)}}
    end

    test "on a numbered recursion" do
      assert parse("(a(?(R1)b))", []) ==
               {:ok,
                {:group, 1, nil,
                 concat([lit(?a), {:conditional, {:recursion_condition, 1, nil}, lit(?b), nil}])}}
    end

    test "on any recursion with a zero" do
      expected = parse("(?(R)a|b)", [])

      assert parse("(?(R0)a|b)", []) == expected
      assert parse("(?(R00)a|b)", []) == expected
    end

    test "on a group named like a recursion" do
      for word <- ["R", "R0", "R1", "R99999"] do
        for {named, quoted} <- [
              {"(?<#{word}>a)(?(#{word})b|c)", "(?<#{word}>a)(?(<#{word}>)b|c)"},
              # The group can come later, and the condition can be nested
              {"(?=(?(#{word})b|c)*)(?<#{word}>a)", "(?=(?(<#{word}>)b|c)*)(?<#{word}>a)"}
            ] do
          assert {:ok, _ast} = parse(named, [])
          assert parse(named, []) == parse(quoted, [])
        end
      end
    end

    test "on a recursion when a group has another recursion's name" do
      assert {:ok,
              {:concatenation,
               [_group_1, _group_2, {:conditional, {:recursion_condition, 1, nil}, _yes, nil}]}} =
               parse("(?<R>a)(?<R01>b)(?(R1)c)", [])
    end

    test "on a named recursion" do
      assert parse("(?<n>a(?(R&n)b))", []) ==
               {:ok,
                {:group, 1, "n",
                 concat([lit(?a), {:conditional, {:recursion_condition, nil, "n"}, lit(?b), nil}])}}
    end

    test "DEFINE" do
      assert parse("(?(DEFINE)(?<n>a))", []) ==
               {:ok, {:conditional, {:define_condition}, {:group, 1, "n", lit(?a)}, nil}}
    end

    test "on a version" do
      assert parse("(?(VERSION>=10.4)a|b)", []) ==
               {:ok, {:conditional, {:version_condition, true, 10, 4}, lit(?a), lit(?b)}}
    end

    test "on an exact version without a minor number" do
      assert parse("(?(VERSION=10)a)", []) ==
               {:ok, {:conditional, {:version_condition, false, 10, 0}, lit(?a), nil}}
    end

    test "on an assertion" do
      assert parse("(?(?=a)ab|c)", []) ==
               {:ok,
                {:conditional,
                 {:assertion_condition, {:lookaround, "ahead", false, true, lit(?a), nil}},
                 concat([lit(?a), lit(?b)]), lit(?c)}}
    end

    test "on an alpha assertion" do
      assert parse("(?(*pla:a)ab|c)", []) == parse("(?(?=a)ab|c)", [])
      assert parse("(?(*negative_lookbehind:a)b)", []) == parse("(?(?<!a)b)", [])
    end

    test "on an assertion after what PCRE2 ignores" do
      expected = parse("(?(?=a)a|b)", [])

      assert parse("(?(?#x)(?#y)(?=a)a|b)", []) == expected
      assert parse("(?(?#x)\\E\\Q\\E(?=a)a|b)", []) == expected
      assert parse("(?(?#x) #y\n(?=a)a|b)", [:extended]) == expected
    end

    test "an empty no branch" do
      assert parse("(a)(?(1)b|)", []) ==
               {:ok,
                concat([
                  {:group, 1, nil, lit(?a)},
                  {:conditional, {:group_condition, 1, nil}, lit(?b), concat([])}
                ])}
    end
  end

  describe "verbs" do
    test "(*ACCEPT)" do
      assert parse("a(*ACCEPT)", []) == {:ok, concat([lit(?a), {:verb, "accept", nil}])}
    end

    test "(*F)" do
      assert parse("a(*F)", []) == {:ok, concat([lit(?a), {:verb, "fail", nil}])}
    end

    test "(*MARK:name)" do
      assert parse("(*MARK:x)a", []) == {:ok, concat([{:verb, "mark", "x"}, lit(?a)])}
    end

    test "(*:name)" do
      assert parse("(*:x)a", []) == {:ok, concat([{:verb, "mark", "x"}, lit(?a)])}
    end

    test "(*PRUNE:name)" do
      assert parse("a(*PRUNE:x)b", []) ==
               {:ok,
                concat([
                  needed_after_start(),
                  needed(?b),
                  lit(?a),
                  {:verb, "prune", "x"},
                  lit(?b)
                ])}
    end

    test "(*SKIP)" do
      assert parse("a(*SKIP)b", []) ==
               {:ok,
                concat([needed_after_start(), needed(?b), lit(?a), {:verb, "skip", nil}, lit(?b)])}
    end

    test "(*THEN:name)" do
      assert parse("a(*THEN:x)b", []) ==
               {:ok,
                concat([needed_after_start(), needed(?b), lit(?a), {:verb, "then", "x"}, lit(?b)])}
    end

    test "(*COMMIT)" do
      assert parse("a(*COMMIT)b", []) ==
               {:ok,
                concat([
                  needed_after_start(),
                  needed(?b),
                  lit(?a),
                  {:verb, "commit", nil},
                  lit(?b)
                ])}
    end

    test "a quantified (*ACCEPT)" do
      assert parse("(*ACCEPT)?", []) ==
               {:ok, quantifier(0, 1, "greedy", {:non_capturing_group, {:verb, "accept", nil}})}
    end

    test "a name of 255 code units" do
      name = String.duplicate("a", 255)

      assert parse("(*MARK:#{name})", []) == {:ok, {:verb, "mark", name}}
    end

    test "a name longer than 255 code units" do
      name = String.duplicate("a", 256)

      for verb <- ["", "MARK", "ACCEPT", "COMMIT", "F", "FAIL", "PRUNE", "SKIP", "THEN"] do
        assert parse("(*#{verb}:#{name})", []) == :error
      end
    end

    test "a name longer than 255 code units with unicode" do
      assert parse("(*MARK:#{String.duplicate("é", 127)}a)", [:unicode]) ==
               {:ok, {:verb, "mark", String.duplicate("é", 127) <> "a"}}

      assert parse("(*MARK:#{String.duplicate("é", 128)})", [:unicode]) == :error
    end
  end

  describe "input" do
    test "a non-ASCII char in byte mode" do
      assert parse("é", []) == {:ok, concat([lit(0xC3), lit(0xA9)])}
    end

    test "a non-ASCII char with unicode" do
      assert parse("é", [:unicode]) == {:ok, lit(?é)}
    end

    test "a UTF verb switches to code points" do
      assert parse("(*UTF)é", []) ==
               {:ok,
                concat([
                  {:start_option, "skipsTornStart", nil},
                  {:start_option, "UTF", nil},
                  lit(?é)
                ])}
    end

    test "a UTF verb with never_utf" do
      assert parse("(*UTF)a", [:never_utf]) == :error
    end

    test "invalid UTF-8 after a UTF verb" do
      assert parse(<<"(*UTF)", 0xFF>>, []) == :error
    end
  end

  test "a callout" do
    assert parse("a(?C1)b", []) == :error
  end
end
