defmodule Hologram.Template.ExpressionScannerTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Template.ExpressionScanner

  alias Hologram.Template.Tokenizer

  # Text that opens a string, a sigil and a comment, so that a scan that goes past the closing "}"
  # doesn't end at a later one by luck.
  @tail ~S|}b" ' ~s( # {c}|

  defp join(tokens), do: Enum.map_join(tokens, "", &elem(&1, 1))

  defp split_text(text) do
    text
    |> Tokenizer.tokenize()
    |> split()
  end

  describe "split/1, tokens" do
    test "empty content" do
      assert split(symbol: "}", string: "a") == {:ok, [], [symbol: "}", string: "a"]}
    end

    test "nothing after the closing brace" do
      assert split(string: "a", symbol: "}") == {:ok, [string: "a"], [symbol: "}"]}
    end

    test "closing brace that is a token of its own" do
      tokens = [string: "@a", whitespace: " ", symbol: "}", string: "b", symbol: "}"]

      assert split(tokens) ==
               {:ok, [string: "@a", whitespace: " "], [symbol: "}", string: "b", symbol: "}"]}
    end

    test "closing brace inside an escaped brace token" do
      # ?\\}b
      tokens = [string: "?", symbol: "\\", symbol: "\\}", string: "b"]

      assert split(tokens) ==
               {:ok, [string: "?", symbol: "\\", symbol: "\\"], [symbol: "}", string: "b"]}
    end

    test "closing brace inside a block token" do
      # ?{%else}b
      tokens = [string: "?", symbol: "{%else}", string: "b"]

      assert split(tokens) ==
               {:ok, [string: "?", symbol: "{%else"], [symbol: "}", string: "b"]}
    end
  end

  # In each group, the "}" that closes the expression is the one right after the content.
  contents = [
    {"code",
     [
       "@a",
       "%{a: %{b: {1, 2}}}",
       "%{a: 1}.a",
       "%{\n  a: 1\n}",
       ~S(\"),
       ~S(\}),
       ~S(a\\ 1)
     ]},
    {"strings and charlists",
     [
       ~S(""),
       ~S('a'),
       ~S("a'b"),
       ~S('a"b'),
       ~S("a } b { c"),
       ~S('a } b { c'),
       ~S("a # b"),
       ~S("a\"}b"),
       ~S('a\'}b'),
       ~S("a\\"),
       ~S("a\é}"),
       ~S("a#{b}c"),
       ~S("a#{%{b: "}"}}c"),
       ~S("a#{"b#{'}'}"}c"),
       ~S('a#{"}"}c'),
       ~S("a\#{b"),
       ~S("a" <> "}" <> 'b'),
       ~S(:"a}")
     ]},
    {"character literals",
     [
       ~S(?a),
       ~S(?"),
       ~S(?'),
       ~S(?{),
       ~S(?}),
       ~S(?\\),
       ~S(?\"),
       ~S(?\'),
       ~S(?\{),
       ~S(?\}),
       ~S(??),
       ~S(?#),
       ~S(?~),
       "? ",
       "?é",
       "?😀",
       "?\\😀",
       ~S([?{, ?", ?}]),
       ~S(@a==?})
     ]},
    {"identifiers that end with a question or exclamation mark",
     [
       "@form.valid?",
       "@form.valid!",
       "a1_?",
       "é?",
       ":a@?",
       ":a@b!",
       ~S|valid?("}")|,
       "%{a: valid?}"
     ]},
    {"numbers right before an operator and a sigil",
     [
       "1!=~s(#)",
       "1_000!=~w(a } b)",
       "0x1F!=~s(})",
       ~S|1.5!=~S(")|
     ]},
    {"sigils",
     [
       ~S(~s/a } " b/),
       ~S(~s|a } " b|),
       ~S(~s"a } ' b"),
       ~S(~s'a } " b'),
       ~S|~s(a } " b)|,
       ~S(~s[a } " b]),
       ~S(~s{a " b}),
       ~S(~s<a } " b>),
       ~S(~S/a } " b/),
       ~S(~S|a } " b|),
       ~S(~S"a } ' b"),
       ~S(~S'a } " b'),
       ~S|~S(a } " b)|,
       ~S(~S[a } " b]),
       ~S(~S{a " b}),
       ~S(~S<a } " b>),
       ~S|~s(it's)|,
       ~S|~w(a } b)a|,
       ~S|~HOLO(a } " b)|,
       ~S|~A1B2(a } " b)|,
       ~S|~s(a\)}b)|,
       ~S|~S(a\)}b)|,
       ~S|~s{a\}b}|,
       ~S|~S{a\}b}|,
       ~S|~s(a#{")}"}b)|,
       ~S|~S(a#{b)|,
       ~S|~s(a(b)|
     ]},
    {"regexes",
     [
       ~S|Regex.match?(~r/"/, @text)|,
       ~S|~r/{/|,
       ~S|~r/(a)?"b"/|,
       ~S|~r/(a)?\\}/|,
       ~S|~r/ ?\\}/|,
       ~S|~r/\d{2}/|,
       ~S<~r/"(\\"|x)*"/>
     ]},
    {"heredocs",
     [
       ~s("""\na " } ' b\n"""),
       ~s('''\na ' } " b\n'''),
       ~s("""\n  a }\n  """),
       ~s("""\n\ta }\n\t"""),
       ~s("""\r\na }\r\n"""),
       ~s("""\n\n""" <> "}"),
       ~s("""\na """ } b\n"""),
       ~s("""\na\n''' }\n"""),
       ~s("""\na\\\\"}b\n"""),
       ~s("""\n\\""" }\n"""),
       ~s("""\na }\\\n"""),
       ~s("""\na \#{"}"} b\n"""),
       ~s("""\n\#{a}""" }\n"""),
       ~s(~s"""\na " } \#{"}"}\n"""),
       ~s(~s'''\na ' }\n'''),
       ~s(~S"""\na " } \#{\n"""),
       ~s(~S'''\na ' } \#{\n'''),
       ~s(~HOLO"""\na " }\n""")
     ]},
    {"comments",
     [
       "@a # it's\n",
       "@a # a \" b\n",
       "@a # a } b { c\n",
       "@a # b\r\n",
       "# a\n@a # b\n",
       "%{\n  # }\n  a: 1\n}"
     ]},
    # The ones with a quoted bracket call a function named s, and break when the "~" is taken for
    # the start of a sigil.
    {"operators next to a tilde",
     [
       ~S|@a=~s(")")|,
       ~S|a<~s(")")|,
       ~S|a<<~s(")")|,
       ~S|a<~>s(")")|,
       ~S|~~~s(")")|,
       ~S|a~>s(")")|,
       ~S|a=~~s(})|,
       ~S|a==~s(})|,
       ~S|a===~s(})|,
       ~S|a !=~s(})|,
       ~S|a !==~s(})|,
       ~S|a<=~s(})|,
       ~S|a>=~s(})|,
       ~S|a<<<~s(})|,
       ~S|<<>>==~s(})|,
       ~S|<<>>=~s(")")|,
       ~S|<<a>>=~s(")")|,
       ~S|a>>>~s(})|,
       ~S|a<>~s(})|,
       ~S|a!=~s(")")|,
       ~S|:>>>=~s(")")|,
       ~S|:~>>=~s(")")|,
       ~S|:~>=~s(")")|,
       ~S|:<>=~s(")")|,
       ~S{:|>=~s(")")},
       ~S|:->=~s(")")|
     ]}
  ]

  for {group, group_contents} <- contents do
    describe "split/1, #{group}" do
      for content <- group_contents do
        test inspect(content) do
          assert {:ok, content_tokens, [{:symbol, "}"} | _rest] = rest_tokens} =
                   split_text(unquote(content) <> @tail)

          assert join(content_tokens) == unquote(content)
          assert join(rest_tokens) == @tail
        end
      end
    end
  end

  describe "split/1, unclosed" do
    for {label, text} <- [
          {"empty", ""},
          {"code", "@a"},
          {"identifier", "valid?"},
          {"nested brace", "%{a: 1}"},
          {"string", ~S("a})},
          {"charlist", ~S('a})},
          {"string interpolation", ~S("#{a}")},
          {"sigil", "~s(a}"},
          {"sigil name", "~s"},
          {"heredoc", ~s("""\na}""")},
          {"comment", "@a # b}"},
          {"character literal of the brace", "?}"},
          {"escaped character literal of the brace", ~S(?\})}
        ] do
      test label do
        assert split_text(unquote(text)) == :error
      end
    end
  end
end
