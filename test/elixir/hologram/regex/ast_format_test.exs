defmodule Hologram.Regex.AstFormatTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Regex.AstFormat

  defp lit(char) do
    [code_point] = String.to_charlist(char)
    {:literal, code_point}
  end

  defp concat(items), do: {:concatenation, items}

  defp conditional(condition), do: {:conditional, condition, lit("a"), nil}

  @dot {:dot}

  describe "nodes" do
    test "concatenation" do
      assert encode(concat([@dot, @dot])) == "[0,[[9],[9]]]"
    end

    test "alternation" do
      assert encode({:alternation, [lit("a"), lit("b")]}) == ~s([1,["ab"]])
    end

    test "quantifier" do
      ast = {:quantifier, 1, nil, "greedy", {:shorthand, "d", false}}
      assert encode(ast) == ~s([2,1,null,0,[5,"d",0]])
    end

    test "class" do
      ast = {:class, true, [{:range, 97, 122}, lit("_")]}
      assert encode(ast) == ~s([3,1,[[4,97,122],"_"]])
    end

    test "range" do
      assert encode({:range, 97, 122}) == "[4,97,122]"
    end

    test "shorthand" do
      assert encode({:shorthand, "w", true}) == ~s([5,"w",1])
    end

    test "posix_class" do
      assert encode({:posix_class, "alpha", false}) == ~s([6,"alpha",0])
    end

    test "unicode_property" do
      assert encode({:unicode_property, "Lu", true}) == ~s([7,"Lu",1])
    end

    test "anchor" do
      assert encode({:anchor, "wordBoundary"}) == "[8,5]"
    end

    test "dot" do
      assert encode(@dot) == "[9]"
    end

    test "not_newline" do
      assert encode({:not_newline}) == "[10]"
    end

    test "newline_sequence" do
      assert encode({:newline_sequence}) == "[11]"
    end

    test "grapheme_cluster" do
      assert encode({:grapheme_cluster}) == "[12]"
    end

    test "single_byte" do
      assert encode({:single_byte}) == "[13]"
    end

    test "match_start_reset" do
      assert encode({:match_start_reset}) == "[14]"
    end

    test "non_capturing_group" do
      assert encode({:non_capturing_group, lit("a")}) == ~s([15,"a"])
    end

    test "branch_reset_group" do
      ast = {:branch_reset_group, {:alternation, [lit("a"), lit("b")]}}
      assert encode(ast) == ~s([16,[1,["ab"]]])
    end

    test "script_run" do
      ast = {:script_run, true, concat([lit("a"), lit("b")])}
      assert encode(ast) == ~s([17,1,"ab"])
    end

    test "option_group" do
      ast = {:option_group, false, "i", "", lit("a")}
      assert encode(ast) == ~s([18,0,"i","","a"])
    end

    test "option_setting" do
      assert encode({:option_setting, true, "", "x"}) == ~s([19,1,"","x"])
    end

    test "lookaround" do
      ast = {:lookaround, "behind", true, false, lit("a"), [1, [0, 2]]}
      assert encode(ast) == ~s([20,1,1,0,"a",[1,[0,2]]])
    end

    test "lookaround without lengths" do
      ast = {:lookaround, "behind", true, false, lit("a"), nil}
      assert encode(ast) == ~s([20,1,1,0,"a"])
    end

    test "backreference" do
      assert encode({:backreference, 1, nil}) == "[21,1]"
    end

    test "subroutine" do
      assert encode({:subroutine, nil, "n"}) == ~s([22,null,"n"])
    end

    test "conditional" do
      ast = {:conditional, {:define_condition}, lit("a"), lit("b")}
      assert encode(ast) == ~s([23,[30],"a","b"])
    end

    test "verb" do
      assert encode({:verb, "mark", "x"}) == ~s([24,3,"x"])
    end

    test "start_option" do
      assert encode({:start_option, "LIMIT_MATCH", 10}) == ~s([25,"LIMIT_MATCH",10])
    end

    test "group" do
      assert encode({:group, 1, "n", lit("a")}) == ~s([26,1,"n","a"])
    end

    test "atomic_group" do
      assert encode({:atomic_group, lit("a")}) == ~s([27,"a"])
    end

    test "assertion_condition" do
      ast =
        conditional({:assertion_condition, {:lookaround, "ahead", false, true, lit("b"), nil}})

      assert encode(ast) == ~s([23,[28,[20,0,0,1,"b"]],"a"])
    end

    test "group_condition" do
      assert encode(conditional({:group_condition, 1, nil})) == ~s([23,[29,1],"a"])
    end

    test "define_condition" do
      assert encode(conditional({:define_condition})) == ~s([23,[30],"a"])
    end

    test "recursion_condition" do
      assert encode(conditional({:recursion_condition, nil, "n"})) == ~s([23,[31,null,"n"],"a"])
    end

    test "version_condition" do
      assert encode(conditional({:version_condition, true, 10, 4})) == ~s([23,[32,1,10,4],"a"])
    end

    test "class_operation" do
      ast =
        {:class_operation, "subtract",
         [
           {:class, false, [{:range, 97, 122}]},
           {:class_operation, "not", [{:class, true, [lit("m")]}]}
         ]}

      assert encode(ast) == ~s([33,2,[[3,0,[[4,97,122]]],[33,4,[[3,1,["m"]]]]]])
    end
  end

  describe "literals" do
    test "merges neighbouring literals in a list into one string" do
      ast = concat([lit("r"), lit("o"), @dot, lit("m"), lit("s"), lit(" ")])
      assert encode(ast) == ~s([0,["ro",[9],"ms "]])
    end

    test "writes a literal in a + place as a one-code-point string" do
      assert encode(lit("a")) == ~s("a")
    end

    test "writes a concatenation of only literals in a + place as a string" do
      assert encode(concat([lit("a"), lit("b")])) == ~s("ab")
    end

    test "writes an empty concatenation as an empty string" do
      assert encode(concat([])) == ~s("")
    end

    test "writes a concatenation of exactly one literal as a tagged node" do
      assert encode(concat([lit("a")])) == ~s([0,["a"]])
    end

    test "writes a concatenation of literals in a list as a tagged node" do
      ast = {:alternation, [concat([lit("a"), lit("b")]), lit("c")]}
      assert encode(ast) == ~s([1,[[0,["ab"]],"c"]])
    end

    test "writes an empty concatenation in a list as a tagged node" do
      assert encode({:alternation, [lit("a"), concat([])]}) == ~s([1,["a",[0,[]]]])
    end

    test "writes an astral literal in a list" do
      assert encode(concat([lit("😀"), lit("a"), @dot])) == ~s([0,["😀a",[9]]])
    end

    test "writes an astral literal in a + place as a literal" do
      assert encode(lit("😀")) == ~s("😀")
    end

    test "writes a concatenation of astral literals in a + place" do
      assert encode(concat([lit("😀"), lit("😀")])) == ~s("😀😀")
    end

    test "writes a nil root as null" do
      assert encode(nil) == "null"
    end

    test "writes a literal with a code point below 256 as its char" do
      assert encode(lit("é")) == ~s("é")
    end
  end

  describe "fields" do
    test "writes a group of the full pattern room (\\d+)" do
      ast =
        concat([
          lit("r"),
          lit("o"),
          lit("o"),
          lit("m"),
          lit(" "),
          {:group, 1, nil, {:quantifier, 1, nil, "greedy", {:shorthand, "d", false}}}
        ])

      assert encode(ast) == ~s([0,["room ",[26,1,null,[2,1,null,0,[5,"d",0]]]]])
    end

    test "writes start options before the pattern's items" do
      ast = concat([{:start_option, "UTF", nil}, lit("a")])
      assert encode(ast) == ~s([0,[[25,"UTF"],"a"]])
    end

    test "raises on a value missing from its value table" do
      assert_raise ArgumentError, ~s(unknown regex AST value: "unknown"), fn ->
        encode({:anchor, "unknown"})
      end
    end

    test "drops trailing nulls" do
      assert encode({:verb, "accept", nil}) == "[24,0]"
    end

    test "drops all trailing null fields" do
      assert encode(conditional({:recursion_condition, nil, nil})) == ~s([23,[31],"a"])
    end

    test "keeps a trailing false" do
      assert encode({:shorthand, "d", false}) == ~s([5,"d",0])
    end

    test "keeps a null in the middle" do
      assert encode({:group, nil, nil, lit("a")}) == ~s([26,null,null,"a"])
    end

    test "writes a start_option without a value" do
      assert encode({:start_option, "UTF", nil}) == ~s([25,"UTF"])
    end
  end

  describe "value tables" do
    for {mode, index} <- Enum.with_index(["greedy", "lazy", "possessive"]) do
      test "quantifier mode #{mode}" do
        ast = {:quantifier, 0, 1, unquote(mode), lit("a")}
        assert encode(ast) == ~s([2,0,1,#{unquote(index)},"a"])
      end
    end

    for {kind, index} <-
          Enum.with_index([
            "lineStart",
            "lineEnd",
            "subjectStart",
            "subjectEnd",
            "subjectEndBeforeFinalNewline",
            "wordBoundary",
            "nonWordBoundary",
            "matchStart"
          ]) do
      test "anchor kind #{kind}" do
        assert encode({:anchor, unquote(kind)}) == "[8,#{unquote(index)}]"
      end
    end

    for {direction, index} <- Enum.with_index(["ahead", "behind"]) do
      test "lookaround direction #{direction}" do
        ast = {:lookaround, unquote(direction), false, true, lit("a"), nil}
        assert encode(ast) == ~s([20,#{unquote(index)},0,1,"a"])
      end
    end

    for {verb, index} <-
          Enum.with_index(["accept", "commit", "fail", "mark", "prune", "skip", "then"]) do
      test "verb #{verb}" do
        assert encode({:verb, unquote(verb), "x"}) == ~s([24,#{unquote(index)},"x"])
      end
    end

    for {operator, index} <- Enum.with_index(["and", "or", "subtract", "xor", "not"]) do
      test "class operator #{operator}" do
        ast = {:class_operation, unquote(operator), [{:class, false, [lit("a")]}]}
        assert encode(ast) == ~s([33,#{unquote(index)},[[3,0,["a"]]]])
      end
    end
  end

  describe "string escaping" do
    test "escapes control characters below 0x20 with lowercase hex" do
      assert encode(lit("\u001f")) == ~s("\\u001f")
    end

    test "escapes U+0000 with four hex digits" do
      assert encode(lit("\u0000")) == ~s("\\u0000")
    end

    test "escapes a newline as \\n" do
      assert encode(lit("\n")) == ~s("\\n")
    end

    test "escapes backspace, tab, form feed and carriage return with their letters" do
      ast = concat([lit("\b"), lit("\t"), lit("\f"), lit("\r")])
      assert encode(ast) == ~S("\b\t\f\r")
    end

    test "escapes a char in a merged list string" do
      assert encode(concat([lit("a"), lit("\n"), @dot])) == ~S([0,["a\n",[9]]])
    end

    test "escapes a double quote and a backslash" do
      assert encode(concat([lit(~s(")), lit("\\")])) == ~S("\"\\")
    end

    test "writes U+007F raw" do
      assert encode(lit("\u007f")) == ~s("\u007f")
    end

    test "writes U+2028 raw" do
      assert encode(lit("\u2028")) == ~s("\u2028")
    end

    test "writes U+2029 raw" do
      assert encode(lit("\u2029")) == ~s("\u2029")
    end

    test "escapes a string field" do
      assert encode({:verb, "mark", ~s(a"\t)}) == ~S([24,3,"a\"\t"])
    end
  end

  # The same version as in test/javascript/erts/regex/regex_ast_format_test.mjs
  test "version/0" do
    assert version() == "0001"
  end
end
