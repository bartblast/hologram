defmodule Hologram.Regex.ParserTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Regex.Parser

  defp lit(code_point), do: {:literal, code_point}

  defp concat(items), do: {:concatenation, items}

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
  end

  describe "quantifiers" do
    test "greedy" do
      assert parse("a*", []) == {:ok, quantifier(0, nil, "greedy", lit(?a))}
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

  describe "extended" do
    test "whitespace and a # comment" do
      assert parse("a b # c\nd", [:extended]) == {:ok, concat([lit(?a), lit(?b), lit(?d)])}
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

    test "\\101" do
      assert parse("\\101", []) == {:ok, lit(?A)}
    end

    test "\\0 followed by octal digits" do
      assert parse("\\0101", []) == {:ok, concat([lit(?\b), lit(?1)])}
    end

    test "\\o{101}" do
      assert parse("\\o{101}", []) == {:ok, lit(?A)}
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

    # The client's parser refuses a brace after \N unless it's \N{U+...}, so this stays a gap
    test "\\N with a brace quantifier" do
      assert parse("\\N{2}", []) == :error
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

    test "an astral range with unicode" do
      assert parse("[😀-😎]", [:unicode]) == {:ok, {:class, false, [{:range, 0x1F600, 0x1F60E}]}}
    end

    test "spaces in a class in extended mode" do
      assert parse("[a b]", [:extended]) == {:ok, {:class, false, [lit(?a), lit(?\s), lit(?b)]}}
    end

    test "a quantified class" do
      assert parse("[a]+", []) == {:ok, quantifier(1, nil, "greedy", {:class, false, [lit(?a)]})}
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
      assert parse("(*UTF)é", []) == {:ok, concat([{:start_option, "UTF", nil}, lit(?é)])}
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
