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
