defmodule Hologram.Template.DOMTest do
  use Hologram.Test.BasicCase, async: true
  import ExUnit.CaptureIO
  import Hologram.Template.DOM

  alias Hologram.Compiler.AST
  alias Hologram.Template.Parser
  alias Hologram.Template.Tokenizer

  # The key an element carries for the place it holds in the given template, counted over the
  # elements in source order. Built the way the compiler builds it rather than written out, so that
  # editing a template in a test doesn't silently invalidate the hash - the hash itself is asserted
  # verbatim by the marker tests.
  defp key(tags, index) do
    {"$key", [text: "#{template_hash(tags)}:#{index}"]}
  end

  # The attributes a tag carries for its place in the template: one for an element, none for a
  # component, which renders the nodes of its own template rather than a node of its own.
  defp key_attrs(:element, tags, index), do: [key(tags, index)]

  defp key_attrs(_tag_type, _tags, _index), do: []

  # How far the keys of a tag's children are shifted by the tag itself: by one when it took a key,
  # by none when it didn't.
  defp key_offset(:element), do: 1

  defp key_offset(_tag_type), do: 0

  # Drops the line metadata, which differs when the compared templates have different line breaks.
  defp without_lines(ast) do
    Macro.prewalk(ast, fn node ->
      Macro.update_meta(node, &Keyword.delete(&1, :line))
    end)
  end

  describe "build_ast/1, text node" do
    test "without double quotes" do
      assert build_ast([{:text, "abc"}]) == [{:text, "abc"}]
    end

    test "with double quotes" do
      assert build_ast([{:text, "aaa\"bbb\"ccc"}]) == [text: "aaa\"bbb\"ccc"]
    end

    test "with HTML entities" do
      assert build_ast([{:text, "Tom &amp; Jerry"}]) == [{:text, "Tom & Jerry"}]
    end

    test "escapes doubles quotes coming from &quot; HTML entity" do
      result = build_ast([{:text, "aaa &quot;bbb&quot; ccc"}])

      assert result == [{:text, ~s'aaa "bbb" ccc'}]
    end

    test "with backslashes" do
      text = ~S(a\nb \d \\ \u{41} c)

      assert build_ast([{:text, text}]) == [{:text, text}]
    end

    test "ending with a backslash" do
      assert build_ast([{:text, "C:\\"}]) == [{:text, "C:\\"}]
    end

    test "with a backslash before a double quote" do
      text = ~S(a\"b "C:\\")

      assert build_ast([{:text, text}]) == [{:text, text}]
    end

    test "with a backslash coming from an HTML entity" do
      assert build_ast([{:text, "a&#92;nb"}]) == [{:text, ~S(a\nb)}]
    end

    test "with Elixir interpolation syntax" do
      text = ~S(a #{1 + 1} \#{b})

      assert build_ast([{:text, text}]) == [{:text, text}]
    end

    test "with Elixir interpolation syntax coming from an HTML entity" do
      assert build_ast([{:text, "a &#35;{1 + 1}"}]) == [{:text, ~S(a #{1 + 1})}]
    end

    test "with line breaks" do
      text = "a\nb\r\nc\rd"

      assert build_ast([{:text, text}]) == [{:text, text}]
    end

    test "with line break characters other than a newline" do
      text = "a\u000Bb\u000Cc\u0085d\u2028e\u2029f"

      assert build_ast([{:text, text}]) == [{:text, text}]
    end

    test "with bidirectional formatting characters" do
      text =
        "\u202A \u202B \u202C \u202D \u202E \u2066 \u2067 \u2068 \u2069"

      assert build_ast([{:text, text}]) == [{:text, text}]
    end

    test "line breaks move the line of the code that follows" do
      assert [{:text, "a\n\nb"}, {:expression, {:{}, [line: 3], [{:c, [line: 3], nil}]}}] =
               build_ast([{:text, "a\n\nb"}, {:expression, "{c}"}])
    end
  end

  describe "build_ast/1, text in script and style elements" do
    for tag_name <- ["script", "style"] do
      test "#{tag_name}, with backslashes and double quotes" do
        text = ~S(a = "b\nc \"d\" \d C:\\")

        tags = [
          {:start_tag, {unquote(tag_name), []}},
          {:text, text},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1], [:element, unquote(tag_name), [key(tags, 0)], [text: text]]}
               ]
      end

      test "#{tag_name}, with Elixir interpolation syntax" do
        text = ~S(a #{1 + 1})

        tags = [
          {:start_tag, {unquote(tag_name), []}},
          {:text, text},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1], [:element, unquote(tag_name), [key(tags, 0)], [text: text]]}
               ]
      end

      test "#{tag_name}, doesn't decode HTML entities" do
        text = "a &amp; &quot;b&quot; &#92;"

        tags = [
          {:start_tag, {unquote(tag_name), []}},
          {:text, text},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1], [:element, unquote(tag_name), [key(tags, 0)], [text: text]]}
               ]
      end

      test "#{tag_name}, doesn't decode HTML entities inside a block" do
        tags = [
          {:start_tag, {unquote(tag_name), []}},
          {:block_start, {"if", "{ true}"}},
          {:text, "&lt;"},
          {:block_start, "else"},
          {:text, "&gt;"},
          {:block_end, "if"},
          {:text, "&amp;"},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    :element,
                    unquote(tag_name),
                    [key(tags, 0)],
                    [
                      {:if, [line: 1], [true, [do: [text: "&lt;"], else: [text: "&gt;"]]]},
                      {:text, "&amp;"}
                    ]
                  ]}
               ]
      end

      test "#{tag_name}, decodes HTML entities in an attribute" do
        tags = [
          {:start_tag, {unquote(tag_name), [{"title", [text: "a &amp; b"]}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [:element, unquote(tag_name), [{"title", [text: "a & b"]}, key(tags, 0)], []]}
               ]
      end

      test "#{tag_name}, decodes HTML entities in the text after it" do
        tags = [
          {:start_tag, {unquote(tag_name), []}},
          {:end_tag, unquote(tag_name)},
          {:text, "a &amp; b"}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1], [:element, unquote(tag_name), [key(tags, 0)], []]},
                 {:text, "a & b"}
               ]
      end
    end

    test "decodes HTML entities in a component whose name spells script" do
      tags = [{:start_tag, {"Script", []}}, {:text, "a &amp; b"}, {:end_tag, "Script"}]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :component,
                  {:alias!, [line: 1], [{:__aliases__, [line: 1], [:Script]}]},
                  [],
                  [text: "a & b"]
                ]}
             ]
    end

    test "decodes HTML entities in a dynamic tag" do
      tags = [
        {:start_tag, {{:expression, ~s({"script"})}, []}},
        {:text, "a &amp; b"},
        {:end_tag, {:expression, ~s({"script"})}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], ["script"]},
                  [key(tags, 0)],
                  [text: "a & b"]
                ]}
             ]
    end
  end

  describe "build_ast/1, text in script and style elements inside SVG and MathML" do
    for tag_name <- ["script", "style"], root_tag_name <- ["math", "svg"] do
      test "#{tag_name} in #{root_tag_name}, decodes HTML entities" do
        # <svg><style>g &gt; path</style></svg>
        assert text_in([unquote(root_tag_name), unquote(tag_name)], "g &gt; path") == "g > path"
      end

      test "#{tag_name} in an element in #{root_tag_name}, decodes HTML entities" do
        # <svg><g><style>g &gt; path</style></g></svg>
        assert text_in([unquote(root_tag_name), "g", unquote(tag_name)], "g &gt; path") ==
                 "g > path"
      end
    end

    for tag_name <- ["script", "style"] do
      test "#{tag_name} in foreignObject, doesn't decode HTML entities" do
        # <svg><foreignObject><style>g &gt; path</style></foreignObject></svg>
        assert text_in(["svg", "foreignObject", unquote(tag_name)], "g &gt; path") ==
                 "g &gt; path"
      end

      test "#{tag_name} in a MathML text integration point, doesn't decode HTML entities" do
        # <math><mi><style>g &gt; path</style></mi></math>
        assert text_in(["math", "mi", unquote(tag_name)], "g &gt; path") == "g &gt; path"
      end

      test "#{tag_name} after svg, doesn't decode HTML entities" do
        # <svg></svg><style>g &gt; path</style>
        tags = [
          {:start_tag, {"svg", []}},
          {:end_tag, "svg"},
          {:start_tag, {unquote(tag_name), []}},
          {:text, "g &gt; path"},
          {:end_tag, unquote(tag_name)}
        ]

        assert [_svg, {:{}, _meta, [:element, _tag_name, _attributes, [text: "g &gt; path"]]}] =
                 build_ast(tags)
      end
    end

    test "in a component in svg, decodes HTML entities" do
      assert text_in(["svg", "MyComponent", "style"], "g &gt; path") == "g > path"
    end

    test "in a dynamic tag in svg, decodes HTML entities" do
      assert text_in(["svg", {:expression, "{@tag}"}, "style"], "g &gt; path") == "g > path"
    end

    test "in annotation-xml, goes by its encoding" do
      html_tag = {"annotation-xml", [{"encoding", [text: "text/html"]}]}
      mathml_tag = {"annotation-xml", [{"encoding", [text: "MathML-Content"]}]}
      valueless_tag = {"annotation-xml", [{"encoding", []}]}
      expression_tag = {"annotation-xml", [{"encoding", [expression: "{@encoding}"]}]}
      spread_tag = {"annotation-xml", [{:spread, "{@attrs}"}]}

      assert text_in(["math", html_tag, "style"], "g &gt; path") == "g &gt; path"
      assert text_in(["math", mathml_tag, "style"], "g &gt; path") == "g > path"
      assert text_in(["math", valueless_tag, "style"], "g &gt; path") == "g > path"
      assert text_in(["math", expression_tag, "style"], "g &gt; path") == "g > path"
      assert text_in(["math", spread_tag, "style"], "g &gt; path") == "g > path"
    end

    for tag_name <- ["script", "style"] do
      test "#{tag_name} in svg, CDATA section" do
        # <svg><style><![CDATA[a > b &gt; c]]></style></svg>
        assert text_in(["svg", unquote(tag_name)], "<![CDATA[a > b &gt; c]]>") == "a > b &gt; c"
      end

      test "#{tag_name} in math, CDATA section" do
        # <math><style><![CDATA[a > b &gt; c]]></style></math>
        assert text_in(["math", unquote(tag_name)], "<![CDATA[a > b &gt; c]]>") == "a > b &gt; c"
      end

      test "#{tag_name} in svg, text around CDATA sections" do
        text = "1 &gt; 2<![CDATA[3 &gt; 4]]>5 &gt; 6<![CDATA[7 <![CDATA[ 8]]>9 ]]> 10"

        assert text_in(["svg", unquote(tag_name)], text) ==
                 "1 > 23 &gt; 45 > 67 <![CDATA[ 89 ]]> 10"
      end

      test "#{tag_name} in svg, CDATA section with an expression and a block inside" do
        # <svg><style><![CDATA[a &gt; {@x}{%if @y}b &gt; c{/if}]]>d &gt; e</style></svg>
        tags = [
          {:start_tag, {"svg", []}},
          {:start_tag, {unquote(tag_name), []}},
          {:text, "<![CDATA[a &gt; "},
          {:expression, "{@x}"},
          {:block_start, {"if", "{ @y}"}},
          {:text, "b &gt; c"},
          {:block_end, "if"},
          {:text, "]]>d &gt; e"},
          {:end_tag, unquote(tag_name)},
          {:end_tag, "svg"}
        ]

        assert built_texts(tags) == ["a &gt; ", "b &gt; c", "d > e"]
      end

      test "#{tag_name} in svg, CDATA markers alone leave no text" do
        # <svg><style><![CDATA[{@x}]]></style></svg>
        tags = [
          {:start_tag, {"svg", []}},
          {:start_tag, {unquote(tag_name), []}},
          {:text, "<![CDATA["},
          {:expression, "{@x}"},
          {:text, "]]>"},
          {:end_tag, unquote(tag_name)},
          {:end_tag, "svg"}
        ]

        assert built_texts(tags) == []
      end

      test "#{tag_name} in HTML, keeps CDATA markers" do
        # <style><![CDATA[a &gt; b]]></style>
        assert text_in([unquote(tag_name)], "<![CDATA[a &gt; b]]>") == "<![CDATA[a &gt; b]]>"

        assert text_in(["svg", "foreignObject", unquote(tag_name)], "<![CDATA[a &gt; b]]>") ==
                 "<![CDATA[a &gt; b]]>"
      end
    end

    test "a CDATA section closed in each branch of an if block" do
      # <svg><style><![CDATA[{%if @x}a &gt; b]]>{%else}c &gt; d]]>{/if}e &gt; f</style></svg>
      tags = [
        {:start_tag, {"svg", []}},
        {:start_tag, {"style", []}},
        {:text, "<![CDATA["},
        {:block_start, {"if", "{ @x}"}},
        {:text, "a &gt; b]]>"},
        {:block_start, "else"},
        {:text, "c &gt; d]]>"},
        {:block_end, "if"},
        {:text, "e &gt; f"},
        {:end_tag, "style"},
        {:end_tag, "svg"}
      ]

      assert built_texts(tags) == ["a &gt; b", "c &gt; d", "e > f"]
    end

    test "a CDATA section closed in each branch of nested if blocks" do
      # <svg><style>
      #   <![CDATA[{%if @x}{%if @y}a &gt; b]]>{%else}c &gt; d]]>{/if}{%else}e &gt; f]]>{/if}g &gt; h
      # </style></svg>
      tags = [
        {:start_tag, {"svg", []}},
        {:start_tag, {"style", []}},
        {:text, "<![CDATA["},
        {:block_start, {"if", "{ @x}"}},
        {:block_start, {"if", "{ @y}"}},
        {:text, "a &gt; b]]>"},
        {:block_start, "else"},
        {:text, "c &gt; d]]>"},
        {:block_end, "if"},
        {:block_start, "else"},
        {:text, "e &gt; f]]>"},
        {:block_end, "if"},
        {:text, "g &gt; h"},
        {:end_tag, "style"},
        {:end_tag, "svg"}
      ]

      assert built_texts(tags) == ["a &gt; b", "c &gt; d", "e &gt; f", "g > h"]
    end

    test "a CDATA section opened in the first branch of an if block" do
      # <svg><style>{%if @x}<![CDATA[a &gt; b{%else}c &gt; d{/if}</style></svg>
      tags = [
        {:start_tag, {"svg", []}},
        {:start_tag, {"style", []}},
        {:block_start, {"if", "{ @x}"}},
        {:text, "<![CDATA[a &gt; b"},
        {:block_start, "else"},
        {:text, "c &gt; d"},
        {:block_end, "if"},
        {:end_tag, "style"},
        {:end_tag, "svg"}
      ]

      assert built_texts(tags) == ["a &gt; b", "c > d"]
    end

    test "an escaped CDATA marker is text" do
      assert text_in(["svg", "style"], "&lt;![CDATA[a &gt; b]]>") == "<![CDATA[a > b]]>"
    end

    test "a CDATA section left open ends with its element" do
      # <svg><style><![CDATA[a</style><style>b &gt; c</style></svg>
      tags = [
        {:start_tag, {"svg", []}},
        {:start_tag, {"style", []}},
        {:text, "<![CDATA[a"},
        {:end_tag, "style"},
        {:start_tag, {"style", []}},
        {:text, "b &gt; c"},
        {:end_tag, "style"},
        {:end_tag, "svg"}
      ]

      assert built_texts(tags) == ["a", "b > c"]
    end

    # Builds the given tags and returns the texts the AST has outside attributes, in source order.
    defp built_texts(tags) do
      {_ast, texts} =
        tags
        |> build_ast()
        |> Macro.prewalk([], fn
          {:text, text} = node, acc when is_binary(text) -> {node, [text | acc]}
          {"$key", _value}, acc -> {nil, acc}
          {"encoding", _value}, acc -> {nil, acc}
          node, acc -> {node, acc}
        end)

      Enum.reverse(texts)
    end

    # Builds the given text inside the given tags, outermost first, and returns it as the AST has it.
    defp text_in(open_tags, text) do
      start_tags =
        Enum.map(open_tags, fn
          {tag_name, attributes} when is_list(attributes) -> {:start_tag, {tag_name, attributes}}
          tag_name -> {:start_tag, {tag_name, []}}
        end)

      end_tags =
        start_tags
        |> Enum.reverse()
        |> Enum.map(fn {:start_tag, {tag_name, _attributes}} -> {:end_tag, tag_name} end)

      [built_text] = built_texts(start_tags ++ [{:text, text}] ++ end_tags)

      built_text
    end
  end

  describe "build_ast/1, line break right after a start tag" do
    for tag_name <- ["listing", "pre", "textarea"] do
      test "#{tag_name}, drops a line feed" do
        # <pre>\nx</pre>
        assert child_texts(unquote(tag_name), [{:text, "\nx"}]) == ["x"]
      end

      test "#{tag_name}, drops a carriage return and a line feed" do
        # <pre>\r\nx</pre>
        assert child_texts(unquote(tag_name), [{:text, "\r\nx"}]) == ["x"]
      end

      test "#{tag_name}, drops a carriage return" do
        # <pre>\rx</pre>
        assert child_texts(unquote(tag_name), [{:text, "\rx"}]) == ["x"]
      end
    end

    test "drops only the first line break" do
      assert child_texts("pre", [{:text, "\n\nx\n"}]) == ["\nx\n"]
      assert child_texts("pre", [{:text, "\r\n\r\nx"}]) == ["\r\nx"]
      assert child_texts("pre", [{:text, "\r\rx"}]) == ["\rx"]
      assert child_texts("pre", [{:text, "\n&#10;x"}]) == ["\nx"]
    end

    test "text that is only a line break leaves no node" do
      for line_break <- ["\n", "\r\n", "\r", "&#10;"] do
        # <pre>\n</pre>
        assert children("pre", [{:text, line_break}]) == []

        # <pre>\n{c}</pre>
        assert [{:expression, _value}] =
                 children("pre", [{:text, line_break}, {:expression, "{c}"}])
      end
    end

    test "keeps a line break after spaces" do
      assert child_texts("pre", [{:text, " \nx"}]) == [" \nx"]
    end

    test "keeps a line break after an expression" do
      # <pre>{c}\nx</pre>
      assert child_texts("pre", [{:expression, "{c}"}, {:text, "\nx"}]) == ["\nx"]
    end

    test "keeps a line break after a dropped one and an expression" do
      # <pre>\n{c}\nx</pre>
      tags = [{:text, "\n"}, {:expression, "{c}"}, {:text, "\nx"}]

      assert child_texts("pre", tags) == ["\nx"]
    end

    test "keeps a line break after a comment" do
      # <pre><!--a-->\nx</pre>
      tags = [:public_comment_start, {:text, "a"}, :public_comment_end, {:text, "\nx"}]

      assert child_texts("pre", tags) == ["a", "\nx"]
    end

    test "keeps a line break in and after a child element" do
      # <pre><b>\na</b>\nx</pre>
      tags = [{:start_tag, {"b", []}}, {:text, "\na"}, {:end_tag, "b"}, {:text, "\nx"}]

      assert child_texts("pre", tags) == ["\na", "\nx"]
    end

    test "keeps a line break after a self-closing child element" do
      # <pre><br />\nx</pre>
      assert child_texts("pre", [{:self_closing_tag, {"br", []}}, {:text, "\nx"}]) == ["\nx"]
    end

    test "keeps a line break in each branch of an if block and after the block" do
      # <pre>{%if @a}\nx{%else}\ny{/if}\nz</pre>
      tags = [
        {:block_start, {"if", "{ @a}"}},
        {:text, "\nx"},
        {:block_start, "else"},
        {:text, "\ny"},
        {:block_end, "if"},
        {:text, "\nz"}
      ]

      assert child_texts("pre", tags) == ["\nx", "\ny", "\nz"]
    end

    test "keeps a line break after an empty if block" do
      # <pre>{%if @a}{/if}\nx</pre>
      tags = [{:block_start, {"if", "{ @a}"}}, {:block_end, "if"}, {:text, "\nx"}]

      assert child_texts("pre", tags) == ["\nx"]
    end

    test "keeps a line break in a for block and after the block" do
      # <pre>{%for a <- @b}\nx{/for}\ny</pre>
      tags = [
        {:block_start, {"for", "{ a <- @b}"}},
        {:text, "\nx"},
        {:block_end, "for"},
        {:text, "\ny"}
      ]

      assert child_texts("pre", tags) == ["\nx", "\ny"]
    end

    test "drops a line break in a raw block" do
      # <pre>{%raw}\nx{/raw}\ny</pre>
      tags = [
        {:block_start, "raw"},
        {:text, "\nx"},
        {:block_end, "raw"},
        {:text, "\ny"}
      ]

      assert child_texts("pre", tags) == ["x", "\ny"]
    end

    test "drops a line break after an empty raw block" do
      # <pre>{%raw}{/raw}\nx</pre>
      tags = [{:block_start, "raw"}, {:block_end, "raw"}, {:text, "\nx"}]

      assert child_texts("pre", tags) == ["x"]
    end

    test "drops an encoded line feed" do
      assert child_texts("pre", [{:text, "&#10;x"}]) == ["x"]
      assert child_texts("pre", [{:text, "&#xA;x"}]) == ["x"]
    end

    test "keeps an encoded carriage return" do
      assert child_texts("pre", [{:text, "&#13;x"}]) == ["\rx"]
      assert child_texts("pre", [{:text, "&#13;&#10;x"}]) == ["\r\nx"]
    end

    test "decodes the HTML entities in the rest of the text once" do
      assert child_texts("pre", [{:text, "\n&amp;lt;"}]) == ["&lt;"]
      assert child_texts("pre", [{:text, "&#10;&amp;lt;"}]) == ["&lt;"]
    end

    for tag_name <- ["math", "svg"] do
      test "keeps a line break in textarea in #{tag_name}" do
        # <svg><textarea>\nx</textarea></svg>
        tags = [{:start_tag, {"textarea", []}}, {:text, "\nx"}, {:end_tag, "textarea"}]

        assert child_texts(unquote(tag_name), tags) == ["\nx"]
      end
    end

    test "drops a line break in textarea in foreignObject" do
      # <svg><foreignObject><textarea>\nx</textarea></foreignObject></svg>
      tags = [
        {:start_tag, {"foreignObject", []}},
        {:start_tag, {"textarea", []}},
        {:text, "\nx"},
        {:end_tag, "textarea"},
        {:end_tag, "foreignObject"}
      ]

      assert child_texts("svg", tags) == ["x"]
    end

    test "keeps a line break in other elements and in components" do
      assert child_texts("div", [{:text, "\nx"}]) == ["\nx"]
      assert child_texts("Pre", [{:text, "\nx"}]) == ["\nx"]
    end

    test "keeps a line break in a component in pre" do
      # <pre><MyComponent>\nx</MyComponent></pre>
      tags = [{:start_tag, {"MyComponent", []}}, {:text, "\nx"}, {:end_tag, "MyComponent"}]

      assert child_texts("pre", tags) == ["\nx"]
    end

    test "drops a line break in each of two elements, and keeps the one between them" do
      # <div><pre>\na</pre>\n<pre>\nb</pre></div>
      tags = [
        {:start_tag, {"pre", []}},
        {:text, "\na"},
        {:end_tag, "pre"},
        {:text, "\n"},
        {:start_tag, {"pre", []}},
        {:text, "\nb"},
        {:end_tag, "pre"}
      ]

      assert child_texts("div", tags) == ["a", "\n", "b"]
    end

    test "the element's key is the one of the template as written" do
      tags = [{:start_tag, {"pre", []}}, {:text, "\nx"}, {:end_tag, "pre"}]

      assert build_ast(tags) == [
               {:{}, [line: 1], [:element, "pre", [key(tags, 0)], [text: "x"]]}
             ]
    end

    test "a dropped line break moves the line of the code that follows" do
      for line_break <- ["\n", "\r\n"] do
        # <pre>\n{c}</pre>
        assert [{:expression, {:{}, [line: 2], [{:c, [line: 2], nil}]}}] =
                 children("pre", [{:text, line_break}, {:expression, "{c}"}])

        # <pre>\na\n{c}</pre>
        assert [{:text, "a\n"}, {:expression, {:{}, [line: 3], [{:c, [line: 3], nil}]}}] =
                 children("pre", [{:text, line_break <> "a\n"}, {:expression, "{c}"}])
      end
    end

    # Builds the given tags inside the given tag, and returns the tag's children in the AST.
    defp children(tag_name, tags) do
      [{:{}, _meta, [_type, _name, _attributes, children]}] =
        build_ast(wrap(tag_name, tags))

      children
    end

    # Builds the given tags inside the given tag, and returns the texts in it, in source order.
    defp child_texts(tag_name, tags) do
      built_texts(wrap(tag_name, tags))
    end

    defp wrap(tag_name, tags) do
      Enum.concat([[{:start_tag, {tag_name, []}}], tags, [{:end_tag, tag_name}]])
    end
  end

  describe "build_ast/1, public comment node" do
    test "empty" do
      # "<!---->"
      tags = [:public_comment_start, :public_comment_end]

      assert build_ast(tags) == [public_comment: []]
    end

    test "with text child" do
      # <!--abc-->
      tags = [:public_comment_start, {:text, "abc"}, :public_comment_end]

      assert build_ast(tags) == [public_comment: [{:text, "abc"}]]
    end

    test "with element child" do
      # <!--<div></div>-->
      tags = [
        :public_comment_start,
        {:start_tag, {"div", []}},
        {:end_tag, "div"},
        :public_comment_end
      ]

      assert build_ast(tags) == [
               public_comment: [{:{}, [line: 1], [:element, "div", [key(tags, 0)], []]}]
             ]
    end

    test "with component child" do
      # <!--<MyComponent></MyComponent>-->
      tags = [
        :public_comment_start,
        {:start_tag, {"MyComponent", []}},
        {:end_tag, "MyComponent"},
        :public_comment_end
      ]

      assert build_ast(tags) == [
               public_comment: [
                 {:{}, [line: 1],
                  [
                    :component,
                    {:alias!, [line: 1], [{:__aliases__, [line: 1], [:MyComponent]}]},
                    [],
                    []
                  ]}
               ]
             ]
    end

    test "with multiple children" do
      # <!--abc<div></div>-->
      tags = [
        :public_comment_start,
        {:text, "abc"},
        {:start_tag, {"div", []}},
        {:end_tag, "div"},
        :public_comment_end
      ]

      assert build_ast(tags) == [
               public_comment: [
                 {:text, "abc"},
                 {:{}, [line: 1], [:element, "div", [key(tags, 0)], []]}
               ]
             ]
    end

    test "inside text node" do
      # aaa<!--bbb-->ccc
      tags = [
        {:text, "aaa"},
        :public_comment_start,
        {:text, "bbb"},
        :public_comment_end,
        {:text, "ccc"}
      ]

      assert build_ast(tags) == [text: "aaa", public_comment: [text: "bbb"], text: "ccc"]
    end

    test "inside element node" do
      # <div><!--abc--></div>
      tags = [
        {:start_tag, {"div", []}},
        :public_comment_start,
        {:text, "abc"},
        :public_comment_end,
        {:end_tag, "div"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [:element, "div", [key(tags, 0)], [public_comment: [text: "abc"]]]}
             ]
    end

    test "inside component node" do
      # <MyComponent><!--abc--></MyComponent>
      tags = [
        {:start_tag, {"MyComponent", []}},
        :public_comment_start,
        {:text, "abc"},
        :public_comment_end,
        {:end_tag, "MyComponent"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :component,
                  {:alias!, [line: 1], [{:__aliases__, [line: 1], [:MyComponent]}]},
                  [],
                  [public_comment: [text: "abc"]]
                ]}
             ]
    end

    test "after text node" do
      # aaa<!--bbb-->
      tags = [{:text, "aaa"}, :public_comment_start, {:text, "bbb"}, :public_comment_end]

      assert build_ast(tags) == [text: "aaa", public_comment: [text: "bbb"]]
    end

    test "after element node" do
      # <div></div><!--abc-->
      tags = [
        {:start_tag, {"div", []}},
        {:end_tag, "div"},
        :public_comment_start,
        {:text, "abc"},
        :public_comment_end
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1], [:element, "div", [key(tags, 0)], []]},
               {:public_comment, [text: "abc"]}
             ]
    end

    test "after component node" do
      # <MyComponent></MyComponent><!--abc-->
      tags = [
        {:start_tag, {"MyComponent", []}},
        {:end_tag, "MyComponent"},
        :public_comment_start,
        {:text, "abc"},
        :public_comment_end
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :component,
                  {:alias!, [line: 1], [{:__aliases__, [line: 1], [:MyComponent]}]},
                  [],
                  []
                ]},
               {:public_comment, [text: "abc"]}
             ]
    end

    test "before text node" do
      # <!--aaa-->bbb
      tags = [:public_comment_start, {:text, "aaa"}, :public_comment_end, {:text, "bbb"}]

      assert build_ast(tags) == [public_comment: [text: "aaa"], text: "bbb"]
    end

    test "before element node" do
      # <!--aaa--><div></div>
      tags = [
        :public_comment_start,
        {:text, "aaa"},
        :public_comment_end,
        {:start_tag, {"div", []}},
        {:end_tag, "div"}
      ]

      assert build_ast(tags) == [
               {:public_comment, [text: "aaa"]},
               {:{}, [line: 1], [:element, "div", [key(tags, 0)], []]}
             ]
    end

    test "before component node" do
      # <!--abc--><MyComponent></MyComponent>
      tags = [
        :public_comment_start,
        {:text, "abc"},
        :public_comment_end,
        {:start_tag, {"MyComponent", []}},
        {:end_tag, "MyComponent"}
      ]

      assert build_ast(tags) == [
               {:public_comment, [text: "abc"]},
               {:{}, [line: 1],
                [
                  :component,
                  {:alias!, [line: 1], [{:__aliases__, [line: 1], [:MyComponent]}]},
                  [],
                  []
                ]}
             ]
    end

    test "with an if block, before element node" do
      tags = Parser.parse_markup("<!-- {%if true}abc{/if} --><div></div>")

      assert [
               {:public_comment, [{:text, " "}, if_block, {:text, " "}]},
               {:{}, [line: 1], [:element, "div", [_key], []]}
             ] = build_ast(tags)

      assert [if_block] ==
               build_ast([
                 {:block_start, {"if", "{ true}"}},
                 {:text, "abc"},
                 {:block_end, "if"}
               ])
    end
  end

  describe "build_ast/1, DOCTYPE node" do
    test "empty" do
      # "<!DOCTYPE>"
      tags = [doctype: "html"]

      assert build_ast(tags) == [doctype: "html"]
    end

    test "with double quotes" do
      # <!DOCTYPE html SYSTEM "about:legacy-compat">
      tags = [doctype: ~s(html SYSTEM "about:legacy-compat")]

      assert build_ast(tags) == [doctype: ~s(html SYSTEM "about:legacy-compat")]
    end

    test "with backslashes and Elixir interpolation syntax" do
      content = ~S(html SYSTEM "a\nb #{1 + 1}")

      assert build_ast(doctype: content) == [doctype: content]
    end

    test "inside component node" do
      # <MyComponent><!DOCTYPE html></MyComponent>
      tags = [
        {:start_tag, {"MyComponent", []}},
        {:doctype, "html"},
        {:end_tag, "MyComponent"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :component,
                  {:alias!, [line: 1], [{:__aliases__, [line: 1], [:MyComponent]}]},
                  [],
                  [doctype: "html"]
                ]}
             ]
    end

    test "after text node with whitespaces" do
      # \r\n <!DOCTYPE html>
      tags = [text: "\r\n ", doctype: "html"]

      assert build_ast(tags) == [text: "\r\n ", doctype: "html"]
    end

    test "before text node with whitespaces" do
      # <!DOCTYPE html> \r\n
      tags = [doctype: "html", text: " \r\n"]

      assert build_ast(tags) == [doctype: "html", text: " \r\n"]
    end

    test "before element node" do
      # <!DOCTYPE html><div></div>
      tags = [
        {:doctype, "html"},
        {:start_tag, {"div", []}},
        {:end_tag, "div"}
      ]

      assert build_ast(tags) == [
               {:doctype, "html"},
               {:{}, [line: 1], [:element, "div", [key(tags, 0)], []]}
             ]
    end

    test "before component node" do
      # <!DOCTYPE html><MyComponent></MyComponent>
      tags = [
        {:doctype, "html"},
        {:start_tag, {"MyComponent", []}},
        {:end_tag, "MyComponent"}
      ]

      assert build_ast(tags) == [
               {:doctype, "html"},
               {:{}, [line: 1],
                [
                  :component,
                  {:alias!, [line: 1], [{:__aliases__, [line: 1], [:MyComponent]}]},
                  [],
                  []
                ]}
             ]
    end
  end

  describe "build_ast/1, element node & component node" do
    nodes = [
      {:element, "attribute", "div", "div"},
      {:component, "property", "Aaa.Bbb",
       quote do
         {:alias!, [line: 1], [{:__aliases__, [line: 1], [:Aaa, :Bbb]}]}
       end}
    ]

    Enum.each(nodes, fn {tag_type, attr_or_prop, tag_name, expected_tag_name_ast} ->
      test "#{tag_type} node without #{attr_or_prop}(s) or children" do
        # <div></div>
        # or
        # <Aaa.Bbb></Aaa.Bbb>
        tags = [{:start_tag, {unquote(tag_name), []}}, {:end_tag, unquote(tag_name)}]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "#{tag_type} node with single #{attr_or_prop}" do
        # <div my_key="my_value"></div>
        # or
        # <Aaa.Bbb my_key="my_value"></Aaa.Bbb>
        tags = [
          {:start_tag, {unquote(tag_name), [{"my_key", [text: "my_value"]}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) ==
                 [
                   {:{}, [line: 1],
                    [
                      unquote(tag_type),
                      unquote(expected_tag_name_ast),
                      [{"my_key", [text: "my_value"]}] ++ key_attrs(unquote(tag_type), tags, 0),
                      []
                    ]}
                 ]
      end

      test "#{tag_type} node, with multiple #{attr_or_prop}(s)" do
        # <div my_key_1="my_value_1" my_key_2="my_value_2"></div>
        # or
        # <Aaa.Bbb my_key_1="my_value_1" my_key_2="my_value_2"></Aaa.Bbb>
        tags = [
          {:start_tag,
           {unquote(tag_name),
            [{"my_key_1", [text: "my_value_1"]}, {"my_key_2", [text: "my_value_2"]}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [{"my_key_1", [text: "my_value_1"]}, {"my_key_2", [text: "my_value_2"]}] ++
                      key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "#{tag_type} node #{attr_or_prop} with backslashes, double quotes and Elixir interpolation syntax" do
        text = ~S(a\nb \d \"c\" #{1 + 1} "C:\\")

        tags = [
          {:start_tag, {unquote(tag_name), [{"my_key", [text: text]}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [{"my_key", [text: text]}] ++ key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "#{tag_type} node #{attr_or_prop} with HTML entities" do
        tags = [
          {:start_tag, {unquote(tag_name), [{"my_key", [text: "a &amp; &quot;b&quot; &#92;n"]}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [{"my_key", [text: ~S(a & "b" \n)]}] ++ key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "#{tag_type} node #{attr_or_prop} with multiple value parts" do
        tags = [
          {:start_tag,
           {unquote(tag_name), [{"my_key", [text: "my_value_1", text: "my_value_2"]}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [{"my_key", [text: "my_value_1", text: "my_value_2"]}] ++
                      key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "#{tag_type} node with text child" do
        tags = [
          {:start_tag, {unquote(tag_name), []}},
          {:text, "abc"},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    key_attrs(unquote(tag_type), tags, 0),
                    [{:text, "abc"}]
                  ]}
               ]
      end

      test "#{tag_type} node with element child" do
        tags = [
          {:start_tag, {unquote(tag_name), []}},
          {:start_tag, {"span", []}},
          {:end_tag, "span"},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    key_attrs(unquote(tag_type), tags, 0),
                    [
                      {:{}, [line: 1],
                       [:element, "span", [key(tags, key_offset(unquote(tag_type)))], []]}
                    ]
                  ]}
               ]
      end

      test "#{tag_type} node with component child" do
        tags = [
          {:start_tag, {unquote(tag_name), []}},
          {:start_tag, {"Xxx.Yyy", []}},
          {:end_tag, "Xxx.Yyy"},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    key_attrs(unquote(tag_type), tags, 0),
                    [
                      {:{}, [line: 1],
                       [
                         :component,
                         {:alias!, [line: 1], [{:__aliases__, [line: 1], [:Xxx, :Yyy]}]},
                         [],
                         []
                       ]}
                    ]
                  ]}
               ]
      end

      test "#{tag_type} node with multiple children" do
        tags = [
          {:start_tag, {unquote(tag_name), []}},
          {:start_tag, {"span", []}},
          {:end_tag, "span"},
          {:text, "abc"},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    key_attrs(unquote(tag_type), tags, 0),
                    [
                      {:{}, [line: 1],
                       [:element, "span", [key(tags, key_offset(unquote(tag_type)))], []]},
                      {:text, "abc"}
                    ]
                  ]}
               ]
      end

      test "self-closing #{tag_type} node, not nested, without siblings" do
        tags = [
          {:self_closing_tag,
           {unquote(tag_name),
            [{"my_key_1", [text: "my_value_1"]}, {"my_key_2", [text: "my_value_2"]}]}}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [{"my_key_1", [text: "my_value_1"]}, {"my_key_2", [text: "my_value_2"]}] ++
                      key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "self-closing #{tag_type} node, not nested, with siblings" do
        tags = [
          {:text, "abc"},
          {:self_closing_tag,
           {unquote(tag_name),
            [{"my_key_1", [text: "my_value_1"]}, {"my_key_2", [text: "my_value_2"]}]}},
          {:text, "xyz"}
        ]

        assert build_ast(tags) == [
                 {:text, "abc"},
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [{"my_key_1", [text: "my_value_1"]}, {"my_key_2", [text: "my_value_2"]}] ++
                      key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]},
                 {:text, "xyz"}
               ]
      end

      test "self-closing #{tag_type} node, nested, without siblings" do
        tags = [
          {:start_tag, {"div", []}},
          {:self_closing_tag,
           {unquote(tag_name),
            [{"my_key_1", [text: "my_value_1"]}, {"my_key_2", [text: "my_value_2"]}]}},
          {:end_tag, "div"}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    :element,
                    "div",
                    [key(tags, 0)],
                    [
                      {:{}, [line: 1],
                       [
                         unquote(tag_type),
                         unquote(expected_tag_name_ast),
                         [
                           {"my_key_1", [text: "my_value_1"]},
                           {"my_key_2", [text: "my_value_2"]}
                         ] ++ key_attrs(unquote(tag_type), tags, 1),
                         []
                       ]}
                    ]
                  ]}
               ]
      end

      test "self-closing #{tag_type} node, nested, with siblings" do
        tags = [
          {:start_tag, {"div", []}},
          {:text, "abc"},
          {:self_closing_tag,
           {unquote(tag_name),
            [{"my_key_1", [text: "my_value_1"]}, {"my_key_2", [text: "my_value_2"]}]}},
          {:text, "xyz"},
          {:end_tag, "div"}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    :element,
                    "div",
                    [key(tags, 0)],
                    [
                      {:text, "abc"},
                      {:{}, [line: 1],
                       [
                         unquote(tag_type),
                         unquote(expected_tag_name_ast),
                         [
                           {"my_key_1", [text: "my_value_1"]},
                           {"my_key_2", [text: "my_value_2"]}
                         ] ++ key_attrs(unquote(tag_type), tags, 1),
                         []
                       ]},
                      {:text, "xyz"}
                    ]
                  ]}
               ]
      end
    end)

    test "element node keeps its tag name as written" do
      # <lineargradient></lineargradient>
      tags = [{:start_tag, {"lineargradient", []}}, {:end_tag, "lineargradient"}]

      assert build_ast(tags) == [
               {:{}, [line: 1], [:element, "lineargradient", [key(tags, 0)], []]}
             ]
    end

    test "element node with an SVG tag name already spelled the way the parser spells it" do
      # <linearGradient></linearGradient>
      tags = [{:start_tag, {"linearGradient", []}}, {:end_tag, "linearGradient"}]

      assert build_ast(tags) == [
               {:{}, [line: 1], [:element, "linearGradient", [key(tags, 0)], []]}
             ]
    end
  end

  describe "build_ast/1, dynamic tag node" do
    test "without attributes or children" do
      # <{"div"}></{"div"}>
      tags = [
        {:start_tag, {{:expression, ~s({"div"})}, []}},
        {:end_tag, {:expression, ~s({"div"})}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1], [:dynamic_tag, {:{}, [line: 1], ["div"]}, [key(tags, 0)], []]}
             ]
    end

    test "with module attribute in tag name expression" do
      # <{@module}></{@module}>
      tags = [
        {:start_tag, {{:expression, "{@module}"}, []}},
        {:end_tag, {:expression, "{@module}"}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1],
                   [
                     {{:., [line: 1], [{:vars, [line: 1], nil}, :module]},
                      [no_parens: true, line: 1], []}
                   ]},
                  [key(tags, 0)],
                  []
                ]}
             ]
    end

    test "with alias in tag name expression" do
      # <{Aaa.Bbb}></{Aaa.Bbb}>
      tags = [
        {:start_tag, {{:expression, "{Aaa.Bbb}"}, []}},
        {:end_tag, {:expression, "{Aaa.Bbb}"}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], [{:__aliases__, [line: 1], [:Aaa, :Bbb]}]},
                  [key(tags, 0)],
                  []
                ]}
             ]
    end

    test "with function call in tag name expression" do
      # <{my_fun(1)}></{my_fun(1)}>
      tags = [
        {:start_tag, {{:expression, "{my_fun(1)}"}, []}},
        {:end_tag, {:expression, "{my_fun(1)}"}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], [{:my_fun, [line: 1], [1]}]},
                  [key(tags, 0)],
                  []
                ]}
             ]
    end

    test "with single attribute" do
      # <{"div"} my_key="my_value"></{"div"}>
      tags = [
        {:start_tag, {{:expression, ~s({"div"})}, [{"my_key", [text: "my_value"]}]}},
        {:end_tag, {:expression, ~s({"div"})}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], ["div"]},
                  [{"my_key", [text: "my_value"]}] ++ [key(tags, 0)],
                  []
                ]}
             ]
    end

    test "with multiple attributes" do
      tags = [
        {:start_tag,
         {{:expression, ~s({"div"})},
          [{"my_key_1", [text: "my_value_1"]}, {"my_key_2", [text: "my_value_2"]}]}},
        {:end_tag, {:expression, ~s({"div"})}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], ["div"]},
                  [
                    {"my_key_1", [text: "my_value_1"]},
                    {"my_key_2", [text: "my_value_2"]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with attribute having expression value" do
      tags = [
        {:start_tag, {{:expression, ~s({"div"})}, [{"my_key", [expression: "{1 + 2}"]}]}},
        {:end_tag, {:expression, ~s({"div"})}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], ["div"]},
                  [{"my_key", [expression: {:{}, [line: 1], [{:+, [line: 1], [1, 2]}]}]}] ++
                    [key(tags, 0)],
                  []
                ]}
             ]
    end

    test "with event attribute" do
      tags = [
        {:start_tag, {{:expression, ~s({"div"})}, [{"$click", [text: "my_action"]}]}},
        {:end_tag, {:expression, ~s({"div"})}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], ["div"]},
                  [{"$click", [text: "my_action"]}] ++ [key(tags, 0)],
                  []
                ]}
             ]
    end

    # Event modifiers are decomposed the element way, since the element branch is the only one
    # that can consume events.
    test "with event attribute having modifiers" do
      tags = [
        {:start_tag,
         {{:expression, ~s({"div"})}, [{"$click.debounce(500)", [text: "my_action"]}]}},
        {:end_tag, {:expression, ~s({"div"})}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], ["div"]},
                  [
                    {:{}, [line: 1],
                     ["$click", [text: "my_action"], {:%{}, [line: 1], [debounce: 500]}]}
                  ] ++ [key(tags, 0)],
                  []
                ]}
             ]
    end

    test "with spread" do
      # <{"div"} ...{@my_var}></{"div"}>
      tags = [
        {:start_tag, {{:expression, ~s({"div"})}, [{:spread, "{@my_var}"}]}},
        {:end_tag, {:expression, ~s({"div"})}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], ["div"]},
                  [
                    spread:
                      {:{}, [line: 1],
                       [
                         {{:., [line: 1], [{:vars, [line: 1], nil}, :my_var]},
                          [no_parens: true, line: 1], []}
                       ]}
                  ] ++ [key(tags, 0)],
                  []
                ]}
             ]
    end

    test "with text child" do
      tags = [
        {:start_tag, {{:expression, ~s({"div"})}, []}},
        {:text, "abc"},
        {:end_tag, {:expression, ~s({"div"})}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [:dynamic_tag, {:{}, [line: 1], ["div"]}, [key(tags, 0)], [{:text, "abc"}]]}
             ]
    end

    test "with element child" do
      tags = [
        {:start_tag, {{:expression, ~s({"div"})}, []}},
        {:start_tag, {"span", []}},
        {:end_tag, "span"},
        {:end_tag, {:expression, ~s({"div"})}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], ["div"]},
                  [key(tags, 0)],
                  [{:{}, [line: 1], [:element, "span", [key(tags, 1)], []]}]
                ]}
             ]
    end

    test "with dynamic tag child" do
      tags = [
        {:start_tag, {{:expression, ~s({"div"})}, []}},
        {:start_tag, {{:expression, ~s({"span"})}, []}},
        {:end_tag, {:expression, ~s({"span"})}},
        {:end_tag, {:expression, ~s({"div"})}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], ["div"]},
                  [key(tags, 0)],
                  [
                    {:{}, [line: 1],
                     [:dynamic_tag, {:{}, [line: 1], ["span"]}, [key(tags, 1)], []]}
                  ]
                ]}
             ]
    end

    test "self-closing, not nested, without siblings" do
      # <{"div"} my_key="my_value" />
      tags = [
        {:self_closing_tag, {{:expression, ~s({"div"})}, [{"my_key", [text: "my_value"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], ["div"]},
                  [{"my_key", [text: "my_value"]}] ++ [key(tags, 0)],
                  []
                ]}
             ]
    end

    test "self-closing, nested, with siblings" do
      tags = [
        {:start_tag, {"div", []}},
        {:text, "abc"},
        {:self_closing_tag, {{:expression, ~s({"span"})}, []}},
        {:text, "xyz"},
        {:end_tag, "div"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [key(tags, 0)],
                  [
                    {:text, "abc"},
                    {:{}, [line: 1],
                     [:dynamic_tag, {:{}, [line: 1], ["span"]}, [key(tags, 1)], []]},
                    {:text, "xyz"}
                  ]
                ]}
             ]
    end

    test "inside if block" do
      tags = [
        {:block_start, {"if", "{ @flag}"}},
        {:self_closing_tag, {{:expression, ~s({"div"})}, []}},
        {:block_end, "if"}
      ]

      assert build_ast(tags) == [
               {:if, [line: 1],
                [
                  {{:., [line: 1], [{:vars, [line: 1], nil}, :flag]}, [no_parens: true, line: 1],
                   []},
                  [
                    do: [
                      {:{}, [line: 1],
                       [:dynamic_tag, {:{}, [line: 1], ["div"]}, [key(tags, 0)], []]}
                    ]
                  ]
                ]}
             ]
    end
  end

  describe "build_ast/1, spread" do
    nodes = [
      {:element, "attribute", "div", "div"},
      {:component, "property", "Aaa.Bbb",
       quote do
         {:alias!, [line: 1], [{:__aliases__, [line: 1], [:Aaa, :Bbb]}]}
       end}
    ]

    Enum.each(nodes, fn {tag_type, attr_or_prop, tag_name, expected_tag_name_ast} ->
      test "single spread in #{tag_type} node" do
        # <div ...{@my_var}></div>
        # or
        # <Aaa.Bbb ...{@my_var}></Aaa.Bbb>
        tags = [
          {:start_tag, {unquote(tag_name), [{:spread, "{@my_var}"}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [
                      spread:
                        {:{}, [line: 1],
                         [
                           {{:., [line: 1], [{:vars, [line: 1], nil}, :my_var]},
                            [no_parens: true, line: 1], []}
                         ]}
                    ] ++ key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "multiple spreads in #{tag_type} node" do
        tags = [
          {:start_tag, {unquote(tag_name), [{:spread, "{1 + 2}"}, {:spread, "{3 + 4}"}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [
                      spread: {:{}, [line: 1], [{:+, [line: 1], [1, 2]}]},
                      spread: {:{}, [line: 1], [{:+, [line: 1], [3, 4]}]}
                    ] ++ key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "spread interleaved with named #{tag_type} #{attr_or_prop}(s), preserving order" do
        tags = [
          {:start_tag,
           {unquote(tag_name),
            [
              {"my_key_1", [text: "my_value_1"]},
              {:spread, "{1 + 2}"},
              {"my_key_2", [text: "my_value_2"]}
            ]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [
                      {"my_key_1", [text: "my_value_1"]},
                      {:spread, {:{}, [line: 1], [{:+, [line: 1], [1, 2]}]}},
                      {"my_key_2", [text: "my_value_2"]}
                    ] ++ key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "spread in self-closing #{tag_type} node" do
        tags = [{:self_closing_tag, {unquote(tag_name), [{:spread, "{1 + 2}"}]}}]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [spread: {:{}, [line: 1], [{:+, [line: 1], [1, 2]}]}] ++
                      key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "spread with map expression in #{tag_type} node" do
        tags = [
          {:start_tag, {unquote(tag_name), [{:spread, "{%{my_key: 1}}"}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [spread: {:{}, [line: 1], [{:%{}, [line: 1], [my_key: 1]}]}] ++
                      key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "spread with implicit keyword list in #{tag_type} node" do
        tags = [
          {:start_tag, {unquote(tag_name), [{:spread, "{my_key_1: 1, my_key_2: 2}"}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [spread: {:{}, [line: 1], [[my_key_1: 1, my_key_2: 2]]}] ++
                      key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end
    end)

    test "spread with implicit keyword list, spanning multiple lines" do
      tags = [
        {:start_tag, {"div", [{:spread, "{\n  my_key_1: 1,\n  my_key_2: 2\n}"}]}},
        {:end_tag, "div"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [spread: {:{}, [line: 1], [[my_key_1: 1, my_key_2: 2]]}] ++ [key(tags, 0)],
                  []
                ]}
             ]
    end

    test "spread with implicit keyword list, starting with a key with double quotes" do
      tags = [
        {:start_tag, {"div", [{:spread, ~s'{"aaa bbb": 1, c: 2}'}]}},
        {:end_tag, "div"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [spread: {:{}, [line: 1], [["aaa bbb": 1, c: 2]]}] ++ [key(tags, 0)],
                  []
                ]}
             ]
    end
  end

  describe "build_ast/1, element event attribute with modifiers" do
    test "no modifier stays a 2-tuple" do
      # <div $key_down="my_value"></div>
      tags = [
        {:start_tag, {"div", [{"$key_down", [text: "my_value"]}]}},
        {:end_tag, "div"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [:element, "div", [{"$key_down", [text: "my_value"]}, key(tags, 0)], []]}
             ]
    end

    test "keyboard event with a single key filter" do
      # <div $key_down.enter="my_value"></div>
      tags = [
        {:start_tag, {"div", [{"$key_down.enter", [text: "my_value"]}]}},
        {:end_tag, "div"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {:{}, [line: 1],
                     [
                       "$key_down",
                       [text: "my_value"],
                       {:%{}, [line: 1], [key: [["enter"]]]}
                     ]}
                  ] ++ [key(tags, 0)],
                  []
                ]}
             ]
    end

    test "keyboard event with a combined key filter" do
      # <div $key_down.ctrl+k="my_value"></div>
      tags = [
        {:start_tag, {"div", [{"$key_down.ctrl+k", [text: "my_value"]}]}},
        {:end_tag, "div"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {:{}, [line: 1],
                     [
                       "$key_down",
                       [text: "my_value"],
                       {:%{}, [line: 1], [key: [["ctrl", "k"]]]}
                     ]}
                  ] ++ [key(tags, 0)],
                  []
                ]}
             ]
    end

    test "non-keyboard event with a debounce modifier" do
      # <div $click.debounce(500)="my_value"></div>
      tags = [
        {:start_tag, {"div", [{"$click.debounce(500)", [text: "my_value"]}]}},
        {:end_tag, "div"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {:{}, [line: 1],
                     [
                       "$click",
                       [text: "my_value"],
                       {:%{}, [line: 1], [debounce: 500]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "non-keyboard event with a once modifier" do
      # The boolean modifier's `true` value survives inspect -> code -> AST.for_code quoted, reaching
      # the client as the atom true rather than a string.
      # <div $click.once="my_value"></div>
      tags = [
        {:start_tag, {"div", [{"$click.once", [text: "my_value"]}]}},
        {:end_tag, "div"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {:{}, [line: 1],
                     [
                       "$click",
                       [text: "my_value"],
                       {:%{}, [line: 1], [once: true]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "reach event with a px within modifier" do
      # <div $reach_bottom.within(200px)="my_value"></div>
      tags = [
        {:start_tag, {"div", [{"$reach_bottom.within(200px)", [text: "my_value"]}]}},
        {:end_tag, "div"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {:{}, [line: 1],
                     [
                       "$reach_bottom",
                       [text: "my_value"],
                       {:%{}, [line: 1], [within: "200px"]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "reach event with a percentage within modifier" do
      # The "%" character is map syntax in Elixir source, so this locks that a within value survives
      # inspect -> code -> AST.for_code quoted, reaching the client as the plain string "50%".
      # <div $reach_top.within(50%)="my_value"></div>
      tags = [
        {:start_tag, {"div", [{"$reach_top.within(50%)", [text: "my_value"]}]}},
        {:end_tag, "div"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {:{}, [line: 1],
                     [
                       "$reach_top",
                       [text: "my_value"],
                       {:%{}, [line: 1], [within: "50%"]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "raises for an unknown key in a keyboard event" do
      # <div $key_down.entr="my_value"></div>
      tags = [
        {:start_tag, {"div", [{"$key_down.entr", [text: "my_value"]}]}},
        {:end_tag, "div"}
      ]

      assert_raise Hologram.TemplateSyntaxError,
                   ~s'unknown keyboard key "entr". Did you mean "enter"?',
                   fn -> build_ast(tags) end
    end

    test "component $-attribute is not decomposed" do
      # <Aaa.Bbb $key_down.enter="my_value"></Aaa.Bbb>
      tags = [
        {:start_tag, {"Aaa.Bbb", [{"$key_down.enter", [text: "my_value"]}]}},
        {:end_tag, "Aaa.Bbb"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :component,
                  {:alias!, [line: 1], [{:__aliases__, [line: 1], [:Aaa, :Bbb]}]},
                  [{"$key_down.enter", [text: "my_value"]}],
                  []
                ]}
             ]
    end
  end

  describe "build_ast/1, $data_transfer attribute" do
    test "with a drop effect on a drop target" do
      # <div $drop="dropped" $data_transfer={drop_effect: :move} />
      tags = [
        {:self_closing_tag,
         {"div",
          [{"$drop", [text: "dropped"]}, {"$data_transfer", [expression: "{drop_effect: :move}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$drop", [text: "dropped"]},
                    {"$data_transfer", [expression: {:{}, [line: 1], [[drop_effect: :move]]}]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a map" do
      # <div $drop="dropped" $data_transfer={%{drop_effect: :copy}} />
      tags = [
        {:self_closing_tag,
         {"div",
          [
            {"$drop", [text: "dropped"]},
            {"$data_transfer", [expression: "{%{drop_effect: :copy}}"]}
          ]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$drop", [text: "dropped"]},
                    {"$data_transfer",
                     [expression: {:{}, [line: 1], [{:%{}, [line: 1], [drop_effect: :copy]}]}]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a value only the render knows" do
      # <div $data_transfer={@data_transfer} />
      tags = [
        {:self_closing_tag, {"div", [{"$data_transfer", [expression: "{@data_transfer}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [
                            {{:., [line: 1], [{:vars, [line: 1], nil}, :data_transfer]},
                             [no_parens: true, line: 1], []}
                          ]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a variable" do
      # <div $data_transfer={data_transfer} />
      tags = [{:self_closing_tag, {"div", [{"$data_transfer", [expression: "{data_transfer}"]}]}}]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [expression: {:{}, [line: 1], [{:data_transfer, [line: 1], nil}]}]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with several expressions, which the render judges" do
      # <div $data_transfer={@a, @b} />
      tags = [{:self_closing_tag, {"div", [{"$data_transfer", [expression: "{@a, @b}"]}]}}]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [
                       expression:
                         {{{:., [line: 1], [{:vars, [line: 1], nil}, :a]},
                           [no_parens: true, line: 1], []},
                          {{:., [line: 1], [{:vars, [line: 1], nil}, :b]},
                           [no_parens: true, line: 1], []}}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a drop effect only the render knows" do
      # <div $drop="dropped" $data_transfer={drop_effect: @effect} />
      tags = [
        {:self_closing_tag,
         {"div",
          [
            {"$drop", [text: "dropped"]},
            {"$data_transfer", [expression: "{drop_effect: @effect}"]}
          ]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$drop", [text: "dropped"]},
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [
                            [
                              drop_effect:
                                {{:., [line: 1], [{:vars, [line: 1], nil}, :effect]},
                                 [no_parens: true, line: 1], []}
                            ]
                          ]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a drop effect only the render knows on a tag with no $drop binding" do
      # <div $data_transfer={drop_effect: @effect} />
      tags = [
        {:self_closing_tag, {"div", [{"$data_transfer", [expression: "{drop_effect: @effect}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [
                            [
                              drop_effect:
                                {{:., [line: 1], [{:vars, [line: 1], nil}, :effect]},
                                 [no_parens: true, line: 1], []}
                            ]
                          ]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a drop effect on a tag whose $drop binding has modifiers" do
      # <div $drop.once="dropped" $data_transfer={drop_effect: :move} />
      tags = [
        {:self_closing_tag,
         {"div",
          [
            {"$drop.once", [text: "dropped"]},
            {"$data_transfer", [expression: "{drop_effect: :move}"]}
          ]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {:{}, [line: 1],
                     ["$drop", [text: "dropped"], {:%{}, [line: 1], [once: true]}]},
                    {"$data_transfer", [expression: {:{}, [line: 1], [[drop_effect: :move]]}]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a map that repeats a key, which keeps the last value" do
      # <div $drop="dropped" $data_transfer={%{drop_effect: :all, drop_effect: :move}} />
      tags = [
        {:self_closing_tag,
         {"div",
          [
            {"$drop", [text: "dropped"]},
            {"$data_transfer", [expression: "{%{drop_effect: :all, drop_effect: :move}}"]}
          ]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$drop", [text: "dropped"]},
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [{:%{}, [line: 1], [drop_effect: :all, drop_effect: :move]}]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a drop effect on a <document> drop target" do
      # <document $drop="dropped" $data_transfer={drop_effect: :move} />
      tags = [
        {:self_closing_tag,
         {"document",
          [{"$drop", [text: "dropped"]}, {"$data_transfer", [expression: "{drop_effect: :move}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "document",
                  [
                    {"$drop", [text: "dropped"]},
                    {"$data_transfer", [expression: {:{}, [line: 1], [[drop_effect: :move]]}]}
                  ],
                  []
                ]}
             ]
    end

    test "with a drop effect on a <window> drop target" do
      # <window $drop="dropped" $data_transfer={drop_effect: :move} />
      tags = [
        {:self_closing_tag,
         {"window",
          [{"$drop", [text: "dropped"]}, {"$data_transfer", [expression: "{drop_effect: :move}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "window",
                  [
                    {"$drop", [text: "dropped"]},
                    {"$data_transfer", [expression: {:{}, [line: 1], [[drop_effect: :move]]}]}
                  ],
                  []
                ]}
             ]
    end

    test "on a dynamic tag" do
      # <{"div"} $drop="dropped" $data_transfer={drop_effect: :move} />
      tags = [
        {:self_closing_tag,
         {{:expression, ~s({"div"})},
          [{"$drop", [text: "dropped"]}, {"$data_transfer", [expression: "{drop_effect: :move}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], ["div"]},
                  [
                    {"$drop", [text: "dropped"]},
                    {"$data_transfer", [expression: {:{}, [line: 1], [[drop_effect: :move]]}]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "judges a map's entries in the order of their keys" do
      # <div $drop="dropped" $data_transfer={%{effect: :move, drop_effect: :all}} />
      tags = [
        {:self_closing_tag,
         {"div",
          [
            {"$drop", [text: "dropped"]},
            {"$data_transfer", [expression: "{%{effect: :move, drop_effect: :all}}"]}
          ]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer drop_effect takes :none, :copy, :move or :link, got :all",
                   fn -> build_ast(tags) end
    end

    test "with drag data and allowed effects" do
      # <div $data_transfer={data: %{"text/plain" => "Buy milk"}, effects_allowed: [:copy, :move]} />
      tags = [
        {:self_closing_tag,
         {"div",
          [
            {"$data_transfer",
             [
               expression:
                 "{data: %{\"text/plain\" => \"Buy milk\"}, effects_allowed: [:copy, :move]}"
             ]}
          ]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [
                            [
                              data: {:%{}, [line: 1], [{"text/plain", "Buy milk"}]},
                              effects_allowed: [:copy, :move]
                            ]
                          ]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with drag data only the render knows" do
      # <div $data_transfer={data: %{"text/plain" => @title}} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$data_transfer", [expression: "{data: %{\"text/plain\" => @title}}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [
                            [
                              data:
                                {:%{}, [line: 1],
                                 [
                                   {"text/plain",
                                    {{:., [line: 1], [{:vars, [line: 1], nil}, :title]},
                                     [no_parens: true, line: 1], []}}
                                 ]}
                            ]
                          ]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with an allowed effect" do
      # <div $data_transfer={effects_allowed: :move} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$data_transfer", [expression: "{effects_allowed: :move}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [expression: {:{}, [line: 1], [[effects_allowed: :move]]}]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with an empty list of allowed effects" do
      # <div $data_transfer={effects_allowed: []} />
      tags = [
        {:self_closing_tag, {"div", [{"$data_transfer", [expression: "{effects_allowed: []}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer", [expression: {:{}, [line: 1], [[effects_allowed: []]]}]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with drag data only the render knows before an allowed effect it would refuse" do
      # <div $data_transfer={data: @data, effects_allowed: :all} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$data_transfer", [expression: "{data: @data, effects_allowed: :all}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [
                            [
                              data:
                                {{:., [line: 1], [{:vars, [line: 1], nil}, :data]},
                                 [no_parens: true, line: 1], []},
                              effects_allowed: :all
                            ]
                          ]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with drag data on a dynamic tag, which only the render knows to be an element" do
      # <{@tag} $data_transfer={data: "Buy milk"} />
      tags = [
        {:self_closing_tag,
         {{:expression, "{@tag}"}, [{"$data_transfer", [expression: "{data: \"Buy milk\"}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1],
                   [
                     {{:., [line: 1], [{:vars, [line: 1], nil}, :tag]},
                      [no_parens: true, line: 1], []}
                   ]},
                  [
                    {"$data_transfer", [expression: {:{}, [line: 1], [[data: "Buy milk"]]}]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a drag image" do
      # <div $data_transfer={image: %{ref: :task_preview, x: 16}} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$data_transfer", [expression: "{image: %{ref: :task_preview, x: 16}}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [[image: {:%{}, [line: 1], [ref: :task_preview, x: 16]}]]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a drag image whose ref only the render knows" do
      # <div $data_transfer={image: %{ref: {:task_preview, @id}}} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$data_transfer", [expression: "{image: %{ref: {:task_preview, @id}}}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [
                            [
                              image:
                                {:%{}, [line: 1],
                                 [
                                   ref:
                                     {:task_preview,
                                      {{:., [line: 1], [{:vars, [line: 1], nil}, :id]},
                                       [no_parens: true, line: 1], []}}
                                 ]}
                            ]
                          ]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a struct, which only the render can build" do
      # <div $data_transfer={%MyStruct{}} />
      tags = [{:self_closing_tag, {"div", [{"$data_transfer", [expression: "{%MyStruct{}}"]}]}}]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [
                            {:%, [line: 1],
                             [{:__aliases__, [line: 1], [:MyStruct]}, {:%{}, [line: 1], []}]}
                          ]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with drag data holding a struct, which only the render can build" do
      # <div $data_transfer={data: %MyStruct{}} />
      tags = [
        {:self_closing_tag, {"div", [{"$data_transfer", [expression: "{data: %MyStruct{}}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [
                            [
                              data:
                                {:%, [line: 1],
                                 [{:__aliases__, [line: 1], [:MyStruct]}, {:%{}, [line: 1], []}]}
                            ]
                          ]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a struct nested in a drag image, which only the render can build" do
      # <div $data_transfer={image: %{ref: %MyStruct{}}} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$data_transfer", [expression: "{image: %{ref: %MyStruct{}}}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [
                            [
                              image:
                                {:%{}, [line: 1],
                                 [
                                   ref:
                                     {:%, [line: 1],
                                      [
                                        {:__aliases__, [line: 1], [:MyStruct]},
                                        {:%{}, [line: 1], []}
                                      ]}
                                 ]}
                            ]
                          ]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a map holding a struct, which only the render can build" do
      # <div $data_transfer={%{data: %MyStruct{}}} />
      tags = [
        {:self_closing_tag, {"div", [{"$data_transfer", [expression: "{%{data: %MyStruct{}}}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [
                            {:%{}, [line: 1],
                             [
                               data:
                                 {:%, [line: 1],
                                  [{:__aliases__, [line: 1], [:MyStruct]}, {:%{}, [line: 1], []}]}
                             ]}
                          ]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a value only the render knows, like __MODULE__" do
      # <div $data_transfer={data: __MODULE__} />
      tags = [
        {:self_closing_tag, {"div", [{"$data_transfer", [expression: "{data: __MODULE__}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [expression: {:{}, [line: 1], [[data: {:__MODULE__, [line: 1], nil}]]}]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "with a drag image at a negative offset" do
      # <div $data_transfer={image: %{ref: :task_preview, x: -16}} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$data_transfer", [expression: "{image: %{ref: :task_preview, x: -16}}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [
                    {"$data_transfer",
                     [
                       expression:
                         {:{}, [line: 1],
                          [
                            [
                              image:
                                {:%{}, [line: 1], [ref: :task_preview, x: {:-, [line: 1], [16]}]}
                            ]
                          ]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "raises for modifiers" do
      # <div $drop="dropped" $data_transfer.once={drop_effect: :move} />
      tags = [
        {:self_closing_tag,
         {"div",
          [
            {"$drop", [text: "dropped"]},
            {"$data_transfer.once", [expression: "{drop_effect: :move}"]}
          ]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   ~s'the $data_transfer attribute takes no modifiers, got "once"',
                   fn -> build_ast(tags) end
    end

    test "raises for modifiers on a tag with no $drop binding" do
      # <div $data_transfer.once={drop_effect: :move} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$data_transfer.once", [expression: "{drop_effect: :move}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   ~s'the $data_transfer attribute takes no modifiers, got "once"',
                   fn -> build_ast(tags) end
    end

    test "raises for a text value" do
      # <div $data_transfer="move" />
      tags = [{:self_closing_tag, {"div", [{"$data_transfer", [text: "move"]}]}}]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer attribute takes a single expression, like $data_transfer={drop_effect: :move}",
                   fn -> build_ast(tags) end
    end

    test "raises for no value" do
      # <div $data_transfer />
      tags = [{:self_closing_tag, {"div", [{"$data_transfer", []}]}}]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer attribute takes a single expression, like $data_transfer={drop_effect: :move}",
                   fn -> build_ast(tags) end
    end

    test "raises for a value that is neither a keyword list nor a map" do
      # <div $drop="dropped" $data_transfer={:move} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$drop", [text: "dropped"]}, {"$data_transfer", [expression: "{:move}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer attribute takes a keyword list or a map, got :move",
                   fn -> build_ast(tags) end
    end

    test "raises for nil" do
      # <div $drop="dropped" $data_transfer={nil} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$drop", [text: "dropped"]}, {"$data_transfer", [expression: "{nil}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer attribute takes a keyword list or a map, got nil",
                   fn -> build_ast(tags) end
    end

    test "raises for empty braces" do
      # <div $drop="dropped" $data_transfer={} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$drop", [text: "dropped"]}, {"$data_transfer", [expression: "{}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer attribute takes a keyword list or a map, got {}",
                   fn -> build_ast(tags) end
    end

    test "raises for a literal tuple of several elements" do
      # <div $drop="dropped" $data_transfer={:copy, :move} />
      tags = [
        {:self_closing_tag,
         {"div",
          [{"$drop", [text: "dropped"]}, {"$data_transfer", [expression: "{:copy, :move}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer attribute takes a keyword list or a map, got {:copy, :move}",
                   fn -> build_ast(tags) end
    end

    test "raises for an unknown key" do
      # <div $data_transfer={effect: :move} />
      tags = [{:self_closing_tag, {"div", [{"$data_transfer", [expression: "{effect: :move}"]}]}}]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer attribute takes the :data, :drop_effect, :effects_allowed and :image keys, got :effect",
                   fn -> build_ast(tags) end
    end

    test "raises for an unknown key in a map" do
      # <div $data_transfer={%{effect: :move}} />
      tags = [
        {:self_closing_tag, {"div", [{"$data_transfer", [expression: "{%{effect: :move}}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer attribute takes the :data, :drop_effect, :effects_allowed and :image keys, got :effect",
                   fn -> build_ast(tags) end
    end

    test "raises for an unknown key after a value only the render knows" do
      # <div $drop="dropped" $data_transfer={effect: @x, drop_effect: :all} />
      tags = [
        {:self_closing_tag,
         {"div",
          [
            {"$drop", [text: "dropped"]},
            {"$data_transfer", [expression: "{effect: @x, drop_effect: :all}"]}
          ]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer attribute takes the :data, :drop_effect, :effects_allowed and :image keys, got :effect",
                   fn -> build_ast(tags) end
    end

    test "raises for a key given twice before judging the entries" do
      # <div $drop="dropped" $data_transfer={drop_effect: :all, drop_effect: :move} />
      tags = [
        {:self_closing_tag,
         {"div",
          [
            {"$drop", [text: "dropped"]},
            {"$data_transfer", [expression: "{drop_effect: :all, drop_effect: :move}"]}
          ]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer attribute takes each key once, but got the :drop_effect key twice",
                   fn -> build_ast(tags) end
    end

    test "raises for an unknown key given twice" do
      # <div $data_transfer={effect: 1, effect: 2} />
      tags = [
        {:self_closing_tag, {"div", [{"$data_transfer", [expression: "{effect: 1, effect: 2}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer attribute takes each key once, but got the :effect key twice",
                   fn -> build_ast(tags) end
    end

    test "raises for a drop effect outside the drop effects" do
      # <div $drop="dropped" $data_transfer={drop_effect: :all} />
      tags = [
        {:self_closing_tag,
         {"div",
          [{"$drop", [text: "dropped"]}, {"$data_transfer", [expression: "{drop_effect: :all}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer drop_effect takes :none, :copy, :move or :link, got :all",
                   fn -> build_ast(tags) end
    end

    test "raises for a drop effect that isn't an atom" do
      # <div $drop="dropped" $data_transfer={drop_effect: "move"} />
      tags = [
        {:self_closing_tag,
         {"div",
          [
            {"$drop", [text: "dropped"]},
            {"$data_transfer", [expression: "{drop_effect: \"move\"}"]}
          ]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer drop_effect takes :none, :copy, :move or :link, got \"move\"",
                   fn -> build_ast(tags) end
    end

    test "raises for a drop effect outside the drop effects before the missing $drop binding" do
      # <div $data_transfer={drop_effect: :all} />
      tags = [
        {:self_closing_tag, {"div", [{"$data_transfer", [expression: "{drop_effect: :all}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer drop_effect takes :none, :copy, :move or :link, got :all",
                   fn -> build_ast(tags) end
    end

    test "raises for a drop effect on a tag with no $drop binding" do
      # <div $data_transfer={drop_effect: :move} />
      tags = [
        {:self_closing_tag, {"div", [{"$data_transfer", [expression: "{drop_effect: :move}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer drop_effect goes on a tag with a $drop binding, which makes it a drop target",
                   fn -> build_ast(tags) end
    end

    test "raises for a drop effect on a <document> tag with no $drop binding" do
      # <document $data_transfer={drop_effect: :move} />
      tags = [
        {:self_closing_tag,
         {"document", [{"$data_transfer", [expression: "{drop_effect: :move}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer drop_effect goes on a tag with a $drop binding, which makes it a drop target",
                   fn -> build_ast(tags) end
    end

    test "raises for a drop effect on a <window> tag with no $drop binding" do
      # <window $data_transfer={drop_effect: :move} />
      tags = [
        {:self_closing_tag,
         {"window", [{"$data_transfer", [expression: "{drop_effect: :move}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer drop_effect goes on a tag with a $drop binding, which makes it a drop target",
                   fn -> build_ast(tags) end
    end

    test "raises for a drop effect on a dynamic tag with no $drop binding" do
      # <{"div"} $data_transfer={drop_effect: :move} />
      tags = [
        {:self_closing_tag,
         {{:expression, ~s({"div"})}, [{"$data_transfer", [expression: "{drop_effect: :move}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer drop_effect goes on a tag with a $drop binding, which makes it a drop target",
                   fn -> build_ast(tags) end
    end

    test "raises for two $data_transfer attributes" do
      # <div $drop="dropped" $data_transfer={drop_effect: :move} $data_transfer={drop_effect: :copy} />
      tags = [
        {:self_closing_tag,
         {"div",
          [
            {"$drop", [text: "dropped"]},
            {"$data_transfer", [expression: "{drop_effect: :move}"]},
            {"$data_transfer", [expression: "{drop_effect: :copy}"]}
          ]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "a tag takes one $data_transfer attribute",
                   fn -> build_ast(tags) end
    end

    test "raises for a $data_transfer attribute and one with modifiers" do
      # <div $drop="dropped" $data_transfer={drop_effect: :move} $data_transfer.once={drop_effect: :copy} />
      tags = [
        {:self_closing_tag,
         {"div",
          [
            {"$drop", [text: "dropped"]},
            {"$data_transfer", [expression: "{drop_effect: :move}"]},
            {"$data_transfer.once", [expression: "{drop_effect: :copy}"]}
          ]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "a tag takes one $data_transfer attribute",
                   fn -> build_ast(tags) end
    end

    test "raises for drag data that isn't a map" do
      # <div $data_transfer={data: "Buy milk"} />
      tags = [
        {:self_closing_tag, {"div", [{"$data_transfer", [expression: "{data: \"Buy milk\"}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   ~s'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got "Buy milk"',
                   fn -> build_ast(tags) end
    end

    test "raises for drag data whose type isn't a string" do
      # <div $data_transfer={data: %{text: "Buy milk"}} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$data_transfer", [expression: "{data: %{text: \"Buy milk\"}}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   ~s'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got %{text: "Buy milk"}',
                   fn -> build_ast(tags) end
    end

    test "raises for drag data whose value isn't a string or nil" do
      # <div $data_transfer={data: %{"application/x-task" => 42}} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$data_transfer", [expression: "{data: %{\"application/x-task\" => 42}}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   ~s'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got %{"application/x-task" => 42}',
                   fn -> build_ast(tags) end
    end

    test "raises for an allowed effect outside the effects" do
      # <div $data_transfer={effects_allowed: :all} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$data_transfer", [expression: "{effects_allowed: :all}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer effects_allowed takes :copy, :move or :link, or a list of them, got :all",
                   fn -> build_ast(tags) end
    end

    test "raises for a list of allowed effects holding one outside the effects" do
      # <div $data_transfer={effects_allowed: [:move, :none]} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$data_transfer", [expression: "{effects_allowed: [:move, :none]}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer effects_allowed takes :copy, :move or :link, or a list of them, got [:move, :none]",
                   fn -> build_ast(tags) end
    end

    test "raises for drag data on a <document> tag" do
      # <document $data_transfer={data: %{"text/plain" => "Buy milk"}} />
      tags = [
        {:self_closing_tag,
         {"document",
          [{"$data_transfer", [expression: "{data: %{\"text/plain\" => \"Buy milk\"}}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer data goes on the element a drag starts from, so a <document> tag can't take it",
                   fn -> build_ast(tags) end
    end

    test "raises for allowed effects only the render knows on a <document> tag" do
      # <document $data_transfer={effects_allowed: @effects} />
      tags = [
        {:self_closing_tag,
         {"document", [{"$data_transfer", [expression: "{effects_allowed: @effects}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer effects_allowed goes on the element a drag starts from, so a <document> tag can't take it",
                   fn -> build_ast(tags) end
    end

    test "raises for drag data on a <window> tag" do
      # <window $data_transfer={data: %{"text/plain" => "Buy milk"}} />
      tags = [
        {:self_closing_tag,
         {"window",
          [{"$data_transfer", [expression: "{data: %{\"text/plain\" => \"Buy milk\"}}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer data goes on the element a drag starts from, so a <window> tag can't take it",
                   fn -> build_ast(tags) end
    end

    test "raises for allowed effects only the render knows on a <window> tag" do
      # <window $data_transfer={effects_allowed: @effects} />
      tags = [
        {:self_closing_tag,
         {"window", [{"$data_transfer", [expression: "{effects_allowed: @effects}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer effects_allowed goes on the element a drag starts from, so a <window> tag can't take it",
                   fn -> build_ast(tags) end
    end

    test "raises for a drag image at a negative offset with a key it doesn't take" do
      # <div $data_transfer={image: %{ref: :task_preview, x: -16, width: 1}} />
      tags = [
        {:self_closing_tag,
         {"div",
          [{"$data_transfer", [expression: "{image: %{ref: :task_preview, x: -16, width: 1}}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got %{ref: :task_preview, width: 1, x: -16}",
                   fn -> build_ast(tags) end
    end

    test "raises for a drag image with no ref" do
      # <div $data_transfer={image: %{x: 16}} />
      tags = [
        {:self_closing_tag, {"div", [{"$data_transfer", [expression: "{image: %{x: 16}}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   ~s'the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got %{x: 16}',
                   fn -> build_ast(tags) end
    end

    test "raises for a drag image ref that isn't an identifier" do
      # <div $data_transfer={image: %{ref: "task_preview"}} />
      tags = [
        {:self_closing_tag,
         {"div", [{"$data_transfer", [expression: "{image: %{ref: \"task_preview\"}}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   ~s'the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got %{ref: "task_preview"}',
                   fn -> build_ast(tags) end
    end

    test "raises for a drag image on a <document> tag" do
      # <document $data_transfer={image: %{ref: :task_preview}} />
      tags = [
        {:self_closing_tag,
         {"document", [{"$data_transfer", [expression: "{image: %{ref: :task_preview}}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer image goes on the element a drag starts from, so a <document> tag can't take it",
                   fn -> build_ast(tags) end
    end

    test "raises for a drag image on a <window> tag" do
      # <window $data_transfer={image: %{ref: :task_preview}} />
      tags = [
        {:self_closing_tag,
         {"window", [{"$data_transfer", [expression: "{image: %{ref: :task_preview}}"]}]}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the $data_transfer image goes on the element a drag starts from, so a <window> tag can't take it",
                   fn -> build_ast(tags) end
    end
  end

  describe "build_ast/1, $focused attribute" do
    test "with an expression stays a 2-tuple" do
      # <input $focused={true} />
      tags = [{:self_closing_tag, {"input", [{"$focused", [expression: "{true}"]}]}}]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "input",
                  [{"$focused", [expression: {:{}, [line: 1], [true]}]}, key(tags, 0)],
                  []
                ]}
             ]
    end

    test "bare stays a 2-tuple with an empty value" do
      # <input $focused />
      tags = [{:self_closing_tag, {"input", [{"$focused", []}]}}]

      assert build_ast(tags) == [
               {:{}, [line: 1], [:element, "input", [{"$focused", []}, key(tags, 0)], []]}
             ]
    end

    test "on a dynamic tag" do
      # <{"input"} $focused={true} />
      tags = [
        {:self_closing_tag,
         {{:expression, ~s({"input"})}, [{"$focused", [expression: "{true}"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], ["input"]},
                  [{"$focused", [expression: {:{}, [line: 1], [true]}]}, key(tags, 0)],
                  []
                ]}
             ]
    end

    test "raises for a text value" do
      # <input $focused="handler" />
      tags = [{:self_closing_tag, {"input", [{"$focused", [text: "handler"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   "the $focused attribute takes a single expression, like $focused={@editing?}",
                   fn -> build_ast(tags) end
    end

    test "raises for a mixed value" do
      # <input $focused="a{true}" />
      tags = [
        {:self_closing_tag, {"input", [{"$focused", [text: "a", expression: "{true}"]}]}}
      ]

      assert_raise Hologram.TemplateSyntaxError,
                   "the $focused attribute takes a single expression, like $focused={@editing?}",
                   fn -> build_ast(tags) end
    end

    test "raises for a modifier" do
      # <input $focused.once={true} />
      tags = [{:self_closing_tag, {"input", [{"$focused.once", [expression: "{true}"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   ~s'the $focused attribute takes no modifiers, got "once"',
                   fn -> build_ast(tags) end
    end

    test "raises next to a literal autofocus" do
      # <input autofocus $focused={true} />
      tags = [
        {:self_closing_tag, {"input", [{"autofocus", []}, {"$focused", [expression: "{true}"]}]}}
      ]

      assert_raise Hologram.TemplateSyntaxError,
                   "an element takes either the autofocus attribute or $focused, not both",
                   fn -> build_ast(tags) end
    end

    test "raises next to a literal autofocus on a dynamic tag" do
      # <{"input"} $focused={true} autofocus={true} />
      tags = [
        {:self_closing_tag,
         {{:expression, ~s({"input"})},
          [{"$focused", [expression: "{true}"]}, {"autofocus", [expression: "{true}"]}]}}
      ]

      assert_raise Hologram.TemplateSyntaxError,
                   "an element takes either the autofocus attribute or $focused, not both",
                   fn -> build_ast(tags) end
    end

    test "a literal autofocus alone passes" do
      # <input autofocus />
      tags = [{:self_closing_tag, {"input", [{"autofocus", []}]}}]

      assert build_ast(tags) == [
               {:{}, [line: 1], [:element, "input", [{"autofocus", []}, key(tags, 0)], []]}
             ]
    end

    test "raises on the window tag" do
      # <window $focused={true} />
      tags = [{:self_closing_tag, {"window", [{"$focused", [expression: "{true}"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   ~s'the <window> tag accepts only event bindings, but got the "$focused" attribute',
                   fn -> build_ast(tags) end
    end

    test "raises on the window tag with a modifier" do
      # <window $focused.once={true} />
      tags = [{:self_closing_tag, {"window", [{"$focused.once", [expression: "{true}"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   ~s'the <window> tag accepts only event bindings, but got the "$focused.once" attribute',
                   fn -> build_ast(tags) end
    end

    test "raises on the document tag" do
      # <document $focused={true} />
      tags = [{:self_closing_tag, {"document", [{"$focused", [expression: "{true}"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   ~s'the <document> tag accepts only event bindings, but got the "$focused" attribute',
                   fn -> build_ast(tags) end
    end
  end

  describe "build_ast/1, $ref attribute" do
    test "text form becomes the atom it spells" do
      # <input $ref="search" />
      tags = [{:self_closing_tag, {"input", [{"$ref", [text: "search"]}]}}]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "input",
                  [{"$ref", [expression: {:{}, [line: 1], [:search]}]}, key(tags, 0)],
                  []
                ]}
             ]
    end

    test "text form takes any name an atom can be written with without quotes" do
      # <input $ref="café?" />
      tags = [{:self_closing_tag, {"input", [{"$ref", [text: "café?"]}]}}]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "input",
                  [{"$ref", [expression: {:{}, [line: 1], [:café?]}]}, key(tags, 0)],
                  []
                ]}
             ]
    end

    test "expression form stays as written" do
      # <li $ref={:message, 42} />
      tags = [{:self_closing_tag, {"li", [{"$ref", [expression: "{:message, 42}"]}]}}]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [:element, "li", [{"$ref", [expression: {:message, 42}]}, key(tags, 0)], []]}
             ]
    end

    test "a tuple wrapped in its own braces stays as written" do
      # <li $ref={{:message, 42}} />
      tags = [{:self_closing_tag, {"li", [{"$ref", [expression: "{{:message, 42}}"]}]}}]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "li",
                  [{"$ref", [expression: {:{}, [line: 1], [{:message, 42}]}]}, key(tags, 0)],
                  []
                ]}
             ]
    end

    test "on a dynamic tag" do
      # <{"input"} $ref="search" />
      tags = [
        {:self_closing_tag, {{:expression, ~s({"input"})}, [{"$ref", [text: "search"]}]}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1], ["input"]},
                  [{"$ref", [expression: {:{}, [line: 1], [:search]}]}, key(tags, 0)],
                  []
                ]}
             ]
    end

    test "raises for text form that isn't a plain atom name" do
      for {text, hint} <- [{"my-search", ~s'{:"my-search"}'}, {"Search", "{:Search}"}] do
        # <input $ref="my-search" />
        tags = [{:self_closing_tag, {"input", [{"$ref", [text: text]}]}}]

        assert_raise Hologram.TemplateSyntaxError,
                     ~s'the text form of $ref takes a plain atom name, like $ref="search", got "#{text}" - ' <>
                       "write any other ref as an expression, like $ref=#{hint}",
                     fn -> build_ast(tags) end
      end
    end

    test "raises for text form that names nil, true or false" do
      for text <- ["nil", "true", "false"] do
        # <input $ref="nil" />
        tags = [{:self_closing_tag, {"input", [{"$ref", [text: text]}]}}]

        assert_raise Hologram.TemplateSyntaxError,
                     "$ref takes an identifier, like :search or {:message, 42}, got: #{text} - nil, true and false can't be in an identifier",
                     fn -> build_ast(tags) end
      end
    end

    test "raises for a built-in ref in text form" do
      # <div $ref="window" />
      tags = [{:self_closing_tag, {"div", [{"$ref", [text: "window"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   ":window is a built-in ref, so a template can't name an element with it - JS.element(:window) returns the window",
                   fn -> build_ast(tags) end
    end

    test "raises for a built-in ref written as a literal expression" do
      # <div $ref={:document} />
      tags = [{:self_closing_tag, {"div", [{"$ref", [expression: "{:document}"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   ":document is a built-in ref, so a template can't name an element with it - JS.element(:document) returns the document",
                   fn -> build_ast(tags) end
    end

    test "raises for a built-in ref on a dynamic tag" do
      # <{"div"} $ref="document" />
      tags = [
        {:self_closing_tag, {{:expression, ~s({"div"})}, [{"$ref", [text: "document"]}]}}
      ]

      assert_raise Hologram.TemplateSyntaxError,
                   ":document is a built-in ref, so a template can't name an element with it - JS.element(:document) returns the document",
                   fn -> build_ast(tags) end
    end

    test "raises for a missing value and a mixed value" do
      # <input $ref /> and <input $ref="a{@ref}" />
      for value_parts <- [[], [text: "a", expression: "{@ref}"]] do
        tags = [{:self_closing_tag, {"input", [{"$ref", value_parts}]}}]

        assert_raise Hologram.TemplateSyntaxError,
                     ~s'the $ref attribute takes a name, like $ref="search", or a single expression, like $ref={:message, message.id}',
                     fn -> build_ast(tags) end
      end
    end

    test "raises for an empty text form" do
      # <input $ref="" />
      tags = [{:self_closing_tag, {"input", [{"$ref", [text: ""]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   ~s'the text form of $ref takes a plain atom name, like $ref="search", got "" - ' <>
                     ~s'write any other ref as an expression, like $ref={:""}',
                   fn -> build_ast(tags) end
    end

    test "raises for a quoted expression" do
      tags = Parser.parse_markup(~s'<input $ref="{@ref}" />')

      assert_raise Hologram.TemplateSyntaxError,
                   ~s'the $ref attribute takes a name, like $ref="search", or a single expression, like $ref={:message, message.id}',
                   fn -> build_ast(tags) end
    end

    test "raises for a modifier" do
      # <input $ref.once="search" />
      tags = [{:self_closing_tag, {"input", [{"$ref.once", [text: "search"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   ~s'the $ref attribute takes no modifiers, got "once"',
                   fn -> build_ast(tags) end
    end

    test "raises for two $ref attributes" do
      # <input $ref="a" $ref="b" />
      tags = [
        {:self_closing_tag, {"input", [{"$ref", [text: "a"]}, {"$ref", [text: "b"]}]}}
      ]

      assert_raise Hologram.TemplateSyntaxError,
                   "a tag takes one $ref attribute",
                   fn -> build_ast(tags) end
    end

    test "raises for two $ref attributes on a dynamic tag" do
      # <{"input"} $ref="a" $ref="b" />
      tags = [
        {:self_closing_tag,
         {{:expression, ~s({"input"})}, [{"$ref", [text: "a"]}, {"$ref", [text: "b"]}]}}
      ]

      assert_raise Hologram.TemplateSyntaxError,
                   "a tag takes one $ref attribute",
                   fn -> build_ast(tags) end
    end

    test "raises on a component tag" do
      # <SearchBox $ref="search" />
      tags = [{:self_closing_tag, {"SearchBox", [{"$ref", [text: "search"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   "$ref can't go on the <SearchBox> component tag - a component renders no element of its own, " <>
                     "so put $ref on an element in its template and pass the ref as a prop, like input_ref={:search}",
                   fn -> build_ast(tags) end
    end

    test "raises on the window and document tags" do
      for tag_name <- ["window", "document"] do
        # <window $ref="viewport" />
        tags = [{:self_closing_tag, {tag_name, [{"$ref", [text: "viewport"]}]}}]

        assert_raise Hologram.TemplateSyntaxError,
                     "$ref can't go on a <#{tag_name}> tag, which renders no element - JS.element(:#{tag_name}) returns the #{tag_name}",
                     fn -> build_ast(tags) end
      end
    end

    test "raises on the slot tag" do
      # <slot $ref="content" />
      tags = [{:self_closing_tag, {"slot", [{"$ref", [text: "content"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   "$ref can't go on a <slot> tag, which renders no element of its own - put it on an element in the slot content",
                   fn -> build_ast(tags) end
    end

    test "raises on the html tag" do
      # <html $ref="root"></html>
      tags = [{:start_tag, {"html", [{"$ref", [text: "root"]}]}}, {:end_tag, "html"}]

      assert_raise Hologram.TemplateSyntaxError,
                   "$ref can't go on the <html> tag - JS.element(:document) returns the document, whose documentElement is the <html> element",
                   fn -> build_ast(tags) end
    end

    test "can go on the head and body tags" do
      for tag_name <- ["head", "body"] do
        # <body $ref="page_part"></body>
        tags = [{:start_tag, {tag_name, [{"$ref", [text: "page_part"]}]}}, {:end_tag, tag_name}]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    :element,
                    tag_name,
                    [{"$ref", [expression: {:{}, [line: 1], [:page_part]}]}],
                    []
                  ]}
               ]
      end
    end
  end

  describe "build_ast/1, true event binding value" do
    test "raises for a literal true" do
      # <button $click={true}></button>
      tags = [
        {:start_tag, {"button", [{"$click", [expression: "{true}"]}]}},
        {:end_tag, "button"}
      ]

      assert_raise Hologram.TemplateSyntaxError,
                   "the $click binding takes an action or command, got true",
                   fn -> build_ast(tags) end
    end

    test "a literal false passes" do
      # <button $click={false}></button>
      tags = [
        {:start_tag, {"button", [{"$click", [expression: "{false}"]}]}},
        {:end_tag, "button"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "button",
                  [{"$click", [expression: {:{}, [line: 1], [false]}]}, key(tags, 0)],
                  []
                ]}
             ]
    end

    test "raises with the $focused hint for $focus" do
      # <input $focus={true} />
      tags = [{:self_closing_tag, {"input", [{"$focus", [expression: "{true}"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   "the $focus binding takes an action or command, got true - to control focus, use $focused",
                   fn -> build_ast(tags) end
    end

    test "raises for a modifier form too" do
      # <button $click.once={true}></button>
      tags = [
        {:start_tag, {"button", [{"$click.once", [expression: "{true}"]}]}},
        {:end_tag, "button"}
      ]

      assert_raise Hologram.TemplateSyntaxError,
                   "the $click binding takes an action or command, got true",
                   fn -> build_ast(tags) end
    end

    test "an expression that is not a literal boolean passes" do
      # <button $click={@action}></button>
      tags = [
        {:start_tag, {"button", [{"$click", [expression: "{@action}"]}]}},
        {:end_tag, "button"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "button",
                  [
                    {"$click",
                     [
                       expression:
                         {:{}, [line: 1],
                          [
                            {{:., [line: 1], [{:vars, [line: 1], nil}, :action]},
                             [no_parens: true, line: 1], []}
                          ]}
                     ]},
                    key(tags, 0)
                  ],
                  []
                ]}
             ]
    end

    test "raises for a literal atom-syntax boolean" do
      # <button $click={:true}></button>
      tags = [
        {:start_tag, {"button", [{"$click", [expression: "{:true}"]}]}},
        {:end_tag, "button"}
      ]

      assert_raise Hologram.TemplateSyntaxError,
                   "the $click binding takes an action or command, got :true",
                   fn -> build_ast(tags) end
    end

    test "a plain attribute with a literal boolean passes" do
      # <button disabled={true}></button>
      tags = [
        {:start_tag, {"button", [{"disabled", [expression: "{true}"]}]}},
        {:end_tag, "button"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "button",
                  [{"disabled", [expression: {:{}, [line: 1], [true]}]}, key(tags, 0)],
                  []
                ]}
             ]
    end
  end

  describe "build_ast/1, page-level tags" do
    # Each is the only one of its kind, so a key cannot tell it from a sibling, and the patch
    # reaches all three by name rather than through an ordinary children diff - a key there would
    # make it rebuild them instead.
    test "carry no key" do
      # <html><head></head><body></body></html>
      tags = [
        {:start_tag, {"html", []}},
        {:start_tag, {"head", []}},
        {:end_tag, "head"},
        {:start_tag, {"body", []}},
        {:end_tag, "body"},
        {:end_tag, "html"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "html",
                  [],
                  [
                    {:{}, [line: 1], [:element, "head", [], []]},
                    {:{}, [line: 1], [:element, "body", [], []]}
                  ]
                ]}
             ]
    end

    test "don't take a key index from the elements they hold" do
      # <html><body><div></div></body></html>
      tags = [
        {:start_tag, {"html", []}},
        {:start_tag, {"body", []}},
        {:start_tag, {"div", []}},
        {:end_tag, "div"},
        {:end_tag, "body"},
        {:end_tag, "html"}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "html",
                  [],
                  [
                    {:{}, [line: 1],
                     [
                       :element,
                       "body",
                       [],
                       [{:{}, [line: 1], [:element, "div", [key(tags, 0)], []]}]
                     ]}
                  ]
                ]}
             ]
    end
  end

  describe "build_ast/1, window tag" do
    test "with an event binding" do
      # <window $key_down.ctrl+k="open_palette" />
      tags = [{:self_closing_tag, {"window", [{"$key_down.ctrl+k", [text: "open_palette"]}]}}]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "window",
                  [
                    {:{}, [line: 1],
                     [
                       "$key_down",
                       [text: "open_palette"],
                       {:%{}, [line: 1], [key: [["ctrl", "k"]]]}
                     ]}
                  ],
                  []
                ]}
             ]
    end

    test "raises for a non-event attribute" do
      # <window class="my_class" />
      tags = [{:self_closing_tag, {"window", [{"class", [text: "my_class"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   ~s'the <window> tag accepts only event bindings, but got the "class" attribute',
                   fn -> build_ast(tags) end
    end

    test "raises for a spread" do
      # <window ...{@my_var} />
      tags = [{:self_closing_tag, {"window", [{:spread, "{@my_var}"}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   ~s'the <window> tag accepts only event bindings, but got a spread',
                   fn -> build_ast(tags) end
    end
  end

  describe "build_ast/1, document tag" do
    test "with an event binding" do
      # <document $key_down.ctrl+k="open_palette" />
      tags = [{:self_closing_tag, {"document", [{"$key_down.ctrl+k", [text: "open_palette"]}]}}]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "document",
                  [
                    {:{}, [line: 1],
                     [
                       "$key_down",
                       [text: "open_palette"],
                       {:%{}, [line: 1], [key: [["ctrl", "k"]]]}
                     ]}
                  ],
                  []
                ]}
             ]
    end

    test "raises for a non-event attribute" do
      # <document class="my_class" />
      tags = [{:self_closing_tag, {"document", [{"class", [text: "my_class"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   ~s'the <document> tag accepts only event bindings, but got the "class" attribute',
                   fn -> build_ast(tags) end
    end

    test "raises for a spread" do
      # <document ...{@my_var} />
      tags = [{:self_closing_tag, {"document", [{:spread, "{@my_var}"}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   ~s'the <document> tag accepts only event bindings, but got a spread',
                   fn -> build_ast(tags) end
    end
  end

  describe "build_ast/1, expression node" do
    test "in text" do
      tags = [{:text, "abc"}, {:expression, "{1 + 2}"}, {:text, "xyz"}]

      assert build_ast(tags) == [
               text: "abc",
               expression: {:{}, [line: 1], [{:+, [line: 1], [1, 2]}]},
               text: "xyz"
             ]
    end

    nodes = [
      {:element, "attribute", "div", "div"},
      {:component, "property", "Aaa.Bbb",
       quote do
         {:alias!, [line: 1], [{:__aliases__, [line: 1], [:Aaa, :Bbb]}]}
       end}
    ]

    Enum.each(nodes, fn {tag_type, attr_or_prop, tag_name, expected_tag_name_ast} ->
      test "in #{tag_type} #{attr_or_prop} value, with one part only" do
        tags = [
          {:start_tag, {unquote(tag_name), [{"my_key", [expression: "{1 + 2}"]}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [{"my_key", [expression: {:{}, [line: 1], [{:+, [line: 1], [1, 2]}]}]}] ++
                      key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "in #{tag_type} #{attr_or_prop} value, after text part" do
        tags = [
          {:start_tag,
           {unquote(tag_name), [{"my_key", [text: "my_value", expression: "{1 + 2}"]}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [
                      {"my_key",
                       [
                         text: "my_value",
                         expression: {:{}, [line: 1], [{:+, [line: 1], [1, 2]}]}
                       ]}
                    ] ++ key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "in #{tag_type} #{attr_or_prop} value, before text part" do
        tags = [
          {:start_tag,
           {unquote(tag_name), [{"my_key", [expression: "{1 + 2}", text: "my_value"]}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [
                      {"my_key",
                       [
                         expression: {:{}, [line: 1], [{:+, [line: 1], [1, 2]}]},
                         text: "my_value"
                       ]}
                    ] ++ key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end

      test "in #{tag_type} #{attr_or_prop} value, after another expression part" do
        tags = [
          {:start_tag,
           {unquote(tag_name), [{"my_key", [expression: "{1 + 2}", expression: "{@my_var * 9}"]}]}},
          {:end_tag, unquote(tag_name)}
        ]

        assert build_ast(tags) == [
                 {:{}, [line: 1],
                  [
                    unquote(tag_type),
                    unquote(expected_tag_name_ast),
                    [
                      {"my_key",
                       [
                         expression: {:{}, [line: 1], [{:+, [line: 1], [1, 2]}]},
                         expression:
                           {:{}, [line: 1],
                            [
                              {:*, [line: 1],
                               [
                                 {{:., [line: 1], [{:vars, [line: 1], nil}, :my_var]},
                                  [no_parens: true, line: 1], []},
                                 9
                               ]}
                            ]}
                       ]}
                    ] ++ key_attrs(unquote(tag_type), tags, 0),
                    []
                  ]}
               ]
      end
    end)

    test "with implicit keyword list, starting with a key without double quotes" do
      tags = [{:expression, "{a: 1, b: 2}"}]

      assert build_ast(tags) == [expression: {:{}, [line: 1], [[a: 1, b: 2]]}]
    end

    test "with implicit keyword list, starting with a key with double quotes" do
      tags = [{:expression, ~s'{"aaa bbb": 1, c: 2}'}]

      assert build_ast(tags) == [expression: {:{}, [line: 1], [["aaa bbb": 1, c: 2]]}]
    end

    test "with implicit keyword list, starting with a key containing underscores" do
      tags = [{:expression, "{my_key_1: 1, my_key_2: 2}"}]

      assert build_ast(tags) == [expression: {:{}, [line: 1], [[my_key_1: 1, my_key_2: 2]]}]
    end

    test "with implicit keyword list, starting with a key with a trailing question mark" do
      tags = [{:expression, "{my_key?: 1, b: 2}"}]

      assert build_ast(tags) == [expression: {:{}, [line: 1], [[my_key?: 1, b: 2]]}]
    end

    test "with implicit keyword list, starting with a key with a trailing exclamation mark" do
      tags = [{:expression, "{my_key!: 1, b: 2}"}]

      assert build_ast(tags) == [expression: {:{}, [line: 1], [[my_key!: 1, b: 2]]}]
    end

    test "with implicit keyword list, having whitespace after the opening curly bracket" do
      tags = [{:expression, "{ my_key_1: 1, my_key_2: 2}"}]

      assert build_ast(tags) == [expression: {:{}, [line: 1], [[my_key_1: 1, my_key_2: 2]]}]
    end

    test "with implicit keyword list, spanning multiple lines" do
      tags = [{:expression, "{\n  my_key_1: 1,\n  my_key_2: 2\n}"}]

      assert build_ast(tags) == [expression: {:{}, [line: 1], [[my_key_1: 1, my_key_2: 2]]}]
    end

    test "with implicit keyword list, having a newline after the colon" do
      tags = [{:expression, "{my_key:\n  1}"}]

      assert build_ast(tags) == [expression: {:{}, [line: 1], [[my_key: 1]]}]
    end

    test "with implicit keyword list, having comments before it" do
      for list <- ["a: 1, b: 2", ~s'"aaa bbb": 1, c: 2'],
          comments <- ["# it's\n", " # it's\n  # b: 3\n ", "\n# it's\r\n"] do
        tags = Parser.parse_markup("{#{comments}#{list}}")
        expected_tags = Parser.parse_markup("{#{list}}")

        assert without_lines(build_ast(tags)) == without_lines(build_ast(expected_tags)),
               inspect({list, comments})
      end
    end

    test "with a comment that looks like an implicit keyword list" do
      tags = Parser.parse_markup("{# a: 1\n @b}")
      expected_tags = Parser.parse_markup("{@b}")

      assert without_lines(build_ast(tags)) == without_lines(build_ast(expected_tags))
    end
  end

  describe "build_ast/1, for block" do
    # The for block's loop item: the one-tuple holding the item the generator binds whole, and the
    # body's nodes.
    defp loop_item(nodes) do
      {:{}, [line: 1], [:loop_item, {:{}, [line: 1], [{:holo_loop_item, [line: 1], nil}]}, nodes]}
    end

    defp loop_item_var, do: {:holo_loop_item, [line: 1], nil}

    defp items_ast do
      {{:., [line: 1], [{:vars, [line: 1], nil}, :items]}, [no_parens: true, line: 1], []}
    end

    test "with one child" do
      tags = [{:block_start, {"for", "{ item <- @items}"}}, {:text, "abc"}, {:block_end, "for"}]

      assert build_ast(tags) == [
               {:for, [line: 1],
                [
                  {:<-, [line: 1],
                   [{:=, [line: 1], [{:item, [line: 1], nil}, loop_item_var()]}, items_ast()]},
                  [do: {:__block__, [], [loop_item(text: "abc")]}]
                ]}
             ]
    end

    test "with multiple children" do
      tags = [
        {:block_start, {"for", "{ item <- @items}"}},
        {:text, "abc"},
        {:start_tag, {"div", []}},
        {:end_tag, "div"},
        {:block_end, "for"}
      ]

      assert build_ast(tags) == [
               {:for, [line: 1],
                [
                  {:<-, [line: 1],
                   [{:=, [line: 1], [{:item, [line: 1], nil}, loop_item_var()]}, items_ast()]},
                  [
                    do:
                      {:__block__, [],
                       [
                         loop_item([
                           {:text, "abc"},
                           {:{}, [line: 1], [:element, "div", [key(tags, 0)], []]}
                         ])
                       ]}
                  ]
                ]}
             ]
    end

    test "without children" do
      tags = [{:block_start, {"for", "{ item <- @items}"}}, {:block_end, "for"}]

      assert [{:for, [line: 1], [_generator, [do: {:__block__, [], [loop_item]}]]}] =
               build_ast(tags)

      assert loop_item == loop_item([])
    end

    test "a destructuring pattern still binds the whole item" do
      tags = [
        {:block_start, {"for", "{ %{name: name} <- @items}"}},
        {:expression, "{name}"},
        {:block_end, "for"}
      ]

      assert [
               {:for, [line: 1],
                [
                  {:<-, [line: 1],
                   [
                     {:=, [line: 1], [{:%{}, [line: 1], [name: {:name, [line: 1], nil}]}, var]},
                     _enum
                   ]},
                  _do
                ]}
             ] = build_ast(tags)

      assert var == loop_item_var()
    end

    test "a guard stays outside the match" do
      tags = [
        {:block_start, {"for", "{ item when item > 1 <- @items}"}},
        {:block_end, "for"}
      ]

      assert [
               {:for, [line: 1],
                [
                  {:<-, [line: 1],
                   [
                     {:when, [line: 1],
                      [
                        {:=, [line: 1], [{:item, [line: 1], nil}, var]},
                        {:>, [line: 1], [{:item, [line: 1], nil}, 1]}
                      ]},
                     _enum
                   ]},
                  _do
                ]}
             ] = build_ast(tags)

      assert var == loop_item_var()
    end

    test "filters and options are kept" do
      tags = [
        {:block_start, {"for", "{ item <- @items, item != nil, into: []}"}},
        {:block_end, "for"}
      ]

      assert [
               {:for, [line: 1],
                [
                  {:<-, [line: 1], [{:=, [line: 1], [{:item, [line: 1], nil}, _var]}, enum]},
                  {:!=, [line: 1], [{:item, [line: 1], nil}, nil]},
                  [into: []],
                  [do: {:__block__, [], [body]}]
                ]}
             ] = build_ast(tags)

      assert enum == items_ast()
      assert body == loop_item([])
    end

    test "two generators give no item" do
      tags = [
        {:block_start, {"for", "{ x <- @xs, y <- @ys}"}},
        {:block_end, "for"}
      ]

      assert [
               {:for, [line: 1],
                [
                  {:<-, [line: 1], [{:x, [line: 1], nil}, _xs]},
                  {:<-, [line: 1], [{:y, [line: 1], nil}, _ys]},
                  [do: {:__block__, [], [{:{}, [line: 1], [:loop_item, nil, []]}]}]
                ]}
             ] = build_ast(tags)
    end

    test "patterns and qualifiers survive being printed back" do
      for {source, expected_qualifiers} <- [
            {"^x <- @items", "^x = holo_loop_item <- vars.items"},
            {"1 <- @items", "1 = holo_loop_item <- vars.items"},
            {~S|"a\"#b" <> rest <- @items|, ~S|"a\"#b" <> rest = holo_loop_item <- vars.items|},
            {"<<a::8, rest::binary>> <- @items",
             "<<a::8, rest::binary>> = holo_loop_item <- vars.items"},
            {"x <- ~w(a b)", "x = holo_loop_item <- ~w(a b)"},
            {"x <- @items, y = x * 2", "x = holo_loop_item <- vars.items, y = x * 2"},
            {"x <-\n  @items", "x = holo_loop_item <- vars.items"},
            {"x <- @items, into: @acc", "x = holo_loop_item <- vars.items, into: vars.acc"}
          ] do
        tags = [{:block_start, {"for", "{ #{source}}"}}, {:block_end, "for"}]

        expected =
          AST.for_code("[(for #{expected_qualifiers} do {:loop_item, {holo_loop_item}, []} end)]")

        assert build_ast(tags) == expected, "for #{source}"
      end
    end

    test "the uniq option gives no item" do
      tags = [
        {:block_start, {"for", "{ item <- @items, uniq: true}"}},
        {:block_end, "for"}
      ]

      assert [
               {:for, [line: 1],
                [
                  {:<-, [line: 1], [{:item, [line: 1], nil}, _items]},
                  [uniq: true],
                  [do: {:__block__, [], [{:{}, [line: 1], [:loop_item, nil, []]}]}]
                ]}
             ] = build_ast(tags)
    end

    test "a bitstring generator next to a list generator gives no item" do
      tags = [
        {:block_start, {"for", "{ <<c <- @bytes>>, item <- @items}"}},
        {:block_end, "for"}
      ]

      assert [
               {:for, [line: 1],
                [
                  {:<<>>, [line: 1], [{:<-, [line: 1], [{:c, [line: 1], nil}, _bytes]}]},
                  {:<-, [line: 1], [{:item, [line: 1], nil}, _items]},
                  [do: {:__block__, [], [{:{}, [line: 1], [:loop_item, nil, []]}]}]
                ]}
             ] = build_ast(tags)
    end

    test "a bitstring generator gives no item" do
      tags = [
        {:block_start, {"for", "{ <<c <- @bytes>>}"}},
        {:block_end, "for"}
      ]

      assert [
               {:for, [line: 1],
                [
                  {:<<>>, [line: 1], [{:<-, [line: 1], [{:c, [line: 1], nil}, _bytes]}]},
                  [do: {:__block__, [], [{:{}, [line: 1], [:loop_item, nil, []]}]}]
                ]}
             ] = build_ast(tags)
    end

    test "a nested for block binds its own item" do
      tags = [
        {:block_start, {"for", "{ group <- @groups}"}},
        {:block_start, {"for", "{ item <- group.items}"}},
        {:text, "abc"},
        {:block_end, "for"},
        {:block_end, "for"}
      ]

      assert [
               {:for, [line: 1],
                [
                  {:<-, [line: 1],
                   [{:=, [line: 1], [{:group, [line: 1], nil}, _outer_var]}, _groups]},
                  [
                    do:
                      {:__block__, [],
                       [
                         {:{}, [line: 1],
                          [
                            :loop_item,
                            outer_item,
                            [
                              {:for, [line: 1],
                               [
                                 {:<-, [line: 1],
                                  [{:=, [line: 1], [{:item, [line: 1], nil}, _inner_var]}, _items]},
                                 [do: {:__block__, [], [inner_loop_item]}]
                               ]}
                            ]
                          ]}
                       ]}
                  ]
                ]}
             ] = build_ast(tags)

      assert outer_item == {:{}, [line: 1], [loop_item_var()]}
      assert inner_loop_item == loop_item(text: "abc")
    end

    test "with a comment before the closing brace on the next line" do
      tags = Parser.parse_markup("{%for item <- @items # note\n}abc{/for}")
      ast = build_ast(tags)

      assert ast == build_ast(Parser.parse_markup("{%for item <- @items}abc{/for}"))

      assert [{:for, _meta, [_generator, [do: {:__block__, [], [loop_item]}]]}] = ast
      assert loop_item == loop_item(text: "abc")
    end

    test "giving no item, with a comment before the closing brace on the next line" do
      tags = Parser.parse_markup("{%for x <- @xs, y <- @ys # note\n}abc{/for}")
      expected_tags = Parser.parse_markup("{%for x <- @xs, y <- @ys\n}abc{/for}")

      assert build_ast(tags) == build_ast(expected_tags)
    end

    test "with comments at the start" do
      expected_ast = build_ast(Parser.parse_markup("{%for item <- @items}abc{/for}"))

      assert [{:for, _meta, [_generator, [do: {:__block__, [], [loop_item]}]]}] = expected_ast
      assert loop_item == loop_item(text: "abc")

      for comments <- [" # it's\n", "\n  # it's\n  # note\n  ", " # it's\r\n"] do
        tags = Parser.parse_markup("{%for#{comments}item <- @items}abc{/for}")

        assert build_ast(tags) == expected_ast, inspect(comments)
      end
    end

    test "with comments at the start and at the end" do
      tags = Parser.parse_markup("{%for # it's\nitem <- @items # it's\n}abc{/for}")
      expected_tags = Parser.parse_markup("{%for item <- @items}abc{/for}")

      assert without_lines(build_ast(tags)) == without_lines(build_ast(expected_tags))
    end

    test "with whitespace other than a space or a newline at the end" do
      expected_ast = build_ast(Parser.parse_markup("{%for item <- @items}abc{/for}"))

      for whitespace <- ["\u00A0", "\r"] do
        tags = Parser.parse_markup("{%for item <- @items#{whitespace}}abc{/for}")

        assert build_ast(tags) == expected_ast, inspect(whitespace)
      end
    end

    test "with a hash in a string at the end" do
      qualifiers = ~s'x = holo_loop_item <- vars.items, x != "#"'

      expected =
        AST.for_code(
          "[(for #{qualifiers} do {:loop_item, {holo_loop_item}, [{:text, \"abc\"}]} end)]"
        )

      for closing <- ["}", "\n}"] do
        tags = Parser.parse_markup(~s'{%for x <- @items, x != "#"#{closing}abc{/for}')

        assert build_ast(tags) == expected, inspect(closing)
      end
    end
  end

  describe "build_ast/1, $key attribute" do
    # The nodes of the one loop item a single for block's body compiles to.
    defp loop_body(tags) do
      assert [{:for, [line: 1], [_generator, [do: {:__block__, [], [loop_item]}]]}] =
               build_ast(tags)

      {:{}, [line: 1], [:loop_item, _source, nodes]} = loop_item
      nodes
    end

    defp item_expression, do: {:{}, [line: 1], [{:item, [line: 1], nil}]}

    # The attributes of every element with the given tag name, wherever it sits in the AST.
    defp element_attrs(ast, tag_name) do
      {_ast, attrs} =
        Macro.prewalk(ast, [], fn
          {:{}, _meta, [:element, ^tag_name, attrs, _children]} = node, acc ->
            {node, [attrs | acc]}

          node, acc ->
            {node, acc}
        end)

      Enum.reverse(attrs)
    end

    defp merged_key(tags, index, expression) do
      {"$key", [text: "#{template_hash(tags)}:#{index}", expression: expression]}
    end

    defp in_for(tags) do
      Enum.concat([[{:block_start, {"for", "{ item <- @items}"}}], tags, [{:block_end, "for"}]])
    end

    test "on an element, follows the key of the element's place" do
      # {%for item <- @items}<li $key={item}></li>{/for}
      tags = in_for([{:self_closing_tag, {"li", [{"$key", [expression: "{item}"]}]}}])

      assert loop_body(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "li",
                  [{"$key", [text: "#{template_hash(tags)}:0", expression: item_expression()]}],
                  []
                ]}
             ]
    end

    test "on an element, trails the other attributes" do
      # {%for item <- @items}<li $key={item} class="a"></li>{/for}
      tags =
        in_for([
          {:self_closing_tag, {"li", [{"$key", [expression: "{item}"]}, {"class", [text: "a"]}]}}
        ])

      assert [{:{}, [line: 1], [:element, "li", attrs, []]}] = loop_body(tags)

      assert attrs == [
               {"class", [text: "a"]},
               {"$key", [text: "#{template_hash(tags)}:0", expression: item_expression()]}
             ]
    end

    test "on a dynamic tag, follows the key of the tag's place" do
      # {%for item <- @items}<{@tag} $key={item} />{/for}
      tags =
        in_for([
          {:self_closing_tag, {{:expression, "{@tag}"}, [{"$key", [expression: "{item}"]}]}}
        ])

      assert [{:{}, [line: 1], [:dynamic_tag, _tag, attrs, []]}] = loop_body(tags)

      assert attrs == [
               {"$key", [text: "#{template_hash(tags)}:0", expression: item_expression()]}
             ]
    end

    test "on a component, stays as a prop" do
      # {%for item <- @items}<Card $key={item} />{/for}
      tags = in_for([{:self_closing_tag, {"Card", [{"$key", [expression: "{item}"]}]}}])

      assert [{:{}, [line: 1], [:component, _module, props, []]}] = loop_body(tags)
      assert props == [{"$key", [expression: item_expression()]}]
    end

    test "inside an if block in a for block's body" do
      # {%for item <- @items}{%if true}<li $key={item}></li>{/if}{/for}
      tags =
        in_for([
          {:block_start, {"if", "{ true}"}},
          {:self_closing_tag, {"li", [{"$key", [expression: "{item}"]}]}},
          {:block_end, "if"}
        ])

      assert element_attrs(build_ast(tags), "li") == [[merged_key(tags, 0, item_expression())]]
    end

    test "inside an else block in a for block's body" do
      # {%for item <- @items}{%if true}a{%else}<li $key={item}></li>{/if}{/for}
      tags =
        in_for([
          {:block_start, {"if", "{ true}"}},
          {:text, "a"},
          {:block_start, "else"},
          {:self_closing_tag, {"li", [{"$key", [expression: "{item}"]}]}},
          {:block_end, "if"}
        ])

      assert element_attrs(build_ast(tags), "li") == [[merged_key(tags, 0, item_expression())]]
    end

    test "on a tag directly inside a nested for block" do
      # {%for item <- @items}{%for x <- item.xs}<li $key={x}></li>{/for}{/for}
      tags =
        in_for([
          {:block_start, {"for", "{ x <- item.xs}"}},
          {:self_closing_tag, {"li", [{"$key", [expression: "{x}"]}]}},
          {:block_end, "for"}
        ])

      x_expression = {:{}, [line: 1], [{:x, [line: 1], nil}]}

      assert element_attrs(build_ast(tags), "li") == [[merged_key(tags, 0, x_expression)]]
    end

    test "after a closed sibling tag" do
      # {%for item <- @items}<span></span><li $key={item}></li>{/for}
      tags =
        in_for([
          {:start_tag, {"span", []}},
          {:end_tag, "span"},
          {:self_closing_tag, {"li", [{"$key", [expression: "{item}"]}]}}
        ])

      assert element_attrs(build_ast(tags), "li") == [[merged_key(tags, 1, item_expression())]]
    end

    test "after a comment in a for block's body" do
      tags = Parser.parse_markup("{%for item <- @items}<!-- c --><li $key={item}></li>{/for}")

      assert element_attrs(build_ast(tags), "li") == [[merged_key(tags, 0, item_expression())]]
    end

    test "after a raw block in a for block's body" do
      tags =
        Parser.parse_markup("{%for item <- @items}{%raw}<b></b>{/raw}<li $key={item}></li>{/for}")

      # The tag inside the raw block is an element the template renders, so it takes index 0.
      assert element_attrs(build_ast(tags), "li") == [[merged_key(tags, 1, item_expression())]]
    end

    test "a binding sharing the prefix is not a $key" do
      # <input $key_down="go" />
      tags = [{:self_closing_tag, {"input", [{"$key_down", [text: "go"]}]}}]

      assert [{:{}, [line: 1], [:element, "input", [{"$key_down", [text: "go"]}, _key], []]}] =
               build_ast(tags)
    end

    test "raises outside a for block" do
      # <li $key={item}></li>
      tags = [{:self_closing_tag, {"li", [{"$key", [expression: "{item}"]}]}}]

      assert_raise Hologram.TemplateSyntaxError,
                   "$key goes on a tag directly inside a {%for} block",
                   fn -> build_ast(tags) end
    end

    test "raises on a tag nested in an element of a for block's body" do
      # {%for item <- @items}<ul><li $key={item}></li></ul>{/for}
      tags =
        in_for([
          {:start_tag, {"ul", []}},
          {:self_closing_tag, {"li", [{"$key", [expression: "{item}"]}]}},
          {:end_tag, "ul"}
        ])

      assert_raise Hologram.TemplateSyntaxError,
                   "$key goes on a tag directly inside a {%for} block",
                   fn -> build_ast(tags) end
    end

    test "raises on a tag in a component's children in a for block's body" do
      # {%for item <- @items}<Card><li $key={item}></li></Card>{/for}
      tags =
        in_for([
          {:start_tag, {"Card", []}},
          {:self_closing_tag, {"li", [{"$key", [expression: "{item}"]}]}},
          {:end_tag, "Card"}
        ])

      assert_raise Hologram.TemplateSyntaxError,
                   "$key goes on a tag directly inside a {%for} block",
                   fn -> build_ast(tags) end
    end

    test "raises after the for block ends" do
      # {%for item <- @items}a{/for}<li $key={item}></li>
      tags =
        [{:text, "a"}]
        |> in_for()
        |> Enum.concat([{:self_closing_tag, {"li", [{"$key", [expression: "{item}"]}]}}])

      assert_raise Hologram.TemplateSyntaxError,
                   "$key goes on a tag directly inside a {%for} block",
                   fn -> build_ast(tags) end
    end

    test "raises on a tag a key would name nothing new on" do
      for tag_name <- ["document", "slot", "window"] do
        # e.g. {%for item <- @items}<slot $key={item} />{/for}
        tags = in_for([{:self_closing_tag, {tag_name, [{"$key", [expression: "{item}"]}]}}])

        assert_raise Hologram.TemplateSyntaxError,
                     "$key can't go on a <#{tag_name}> tag",
                     fn -> build_ast(tags) end
      end

      for tag_name <- ["body", "head", "html"] do
        # e.g. {%for item <- @items}<body $key={item}></body>{/for}
        tags =
          in_for([
            {:start_tag, {tag_name, [{"$key", [expression: "{item}"]}]}},
            {:end_tag, tag_name}
          ])

        assert_raise Hologram.TemplateSyntaxError,
                     "$key can't go on a <#{tag_name}> tag",
                     fn -> build_ast(tags) end
      end
    end

    test "raises on a component with a literal cid" do
      # {%for item <- @items}<Card cid="card" $key={item} />{/for}
      tags =
        in_for([
          {:self_closing_tag,
           {"Card", [{"cid", [text: "card"]}, {"$key", [expression: "{item}"]}]}}
        ])

      assert_raise Hologram.TemplateSyntaxError,
                   "a stateful component is keyed by its cid, so it can't take $key",
                   fn -> build_ast(tags) end
    end

    test "raises for a modifier" do
      # {%for item <- @items}<li $key.once={item}></li>{/for}
      tags = in_for([{:self_closing_tag, {"li", [{"$key.once", [expression: "{item}"]}]}}])

      assert_raise Hologram.TemplateSyntaxError,
                   ~s'the $key attribute takes no modifiers, got "once"',
                   fn -> build_ast(tags) end
    end

    test "raises for a missing value, a text value and a mixed value" do
      for value_parts <- [[], [text: "a"], [text: "a", expression: "{item}"]] do
        # {%for item <- @items}<li $key="a"></li>{/for}
        tags = in_for([{:self_closing_tag, {"li", [{"$key", value_parts}]}}])

        assert_raise Hologram.TemplateSyntaxError,
                     "the $key attribute takes a single expression, like $key={item.slug}",
                     fn -> build_ast(tags) end
      end
    end

    test "raises for a quoted expression, as $focused does" do
      tags = Parser.parse_markup(~s'{%for item <- @items}<li $key="{item}"></li>{/for}')

      assert_raise Hologram.TemplateSyntaxError,
                   "the $key attribute takes a single expression, like $key={item.slug}",
                   fn -> build_ast(tags) end
    end

    test "raises for two $key attributes" do
      # {%for item <- @items}<li $key={item} $key={item}></li>{/for}
      tags =
        in_for([
          {:self_closing_tag,
           {"li", [{"$key", [expression: "{item}"]}, {"$key", [expression: "{item}"]}]}}
        ])

      assert_raise Hologram.TemplateSyntaxError,
                   "a tag takes one $key attribute",
                   fn -> build_ast(tags) end
    end
  end

  describe "build_ast/1, if block" do
    test "with one child" do
      # {%if @xyz == 123}abc{/if}
      tags = [{:block_start, {"if", "{ @xyz == 123}"}}, {:text, "abc"}, {:block_end, "if"}]

      assert build_ast(tags) == [
               {:if, [line: 1],
                [
                  {:==, [line: 1],
                   [
                     {{:., [line: 1], [{:vars, [line: 1], nil}, :xyz]},
                      [no_parens: true, line: 1], []},
                     123
                   ]},
                  [do: [text: "abc"]]
                ]}
             ]
    end

    test "with multiple children" do
      # {%if @xyz == 123}abc<div></div>{/if}
      tags = [
        {:block_start, {"if", "{ @xyz == 123}"}},
        {:text, "abc"},
        {:start_tag, {"div", []}},
        {:end_tag, "div"},
        {:block_end, "if"}
      ]

      assert build_ast(tags) == [
               {:if, [line: 1],
                [
                  {:==, [line: 1],
                   [
                     {{:., [line: 1], [{:vars, [line: 1], nil}, :xyz]},
                      [no_parens: true, line: 1], []},
                     123
                   ]},
                  [
                    do: [{:text, "abc"}, {:{}, [line: 1], [:element, "div", [key(tags, 0)], []]}]
                  ]
                ]}
             ]
    end

    test "with else subblock having single child" do
      # {%if @xyz == 123}aaa{%else}bbb{/if}
      tags = [
        {:block_start, {"if", "{ @xyz == 123}"}},
        {:text, "aaa"},
        {:block_start, "else"},
        {:text, "bbb"},
        {:block_end, "if"}
      ]

      assert build_ast(tags) == [
               {:if, [line: 1],
                [
                  {:==, [line: 1],
                   [
                     {{:., [line: 1], [{:vars, [line: 1], nil}, :xyz]},
                      [no_parens: true, line: 1], []},
                     123
                   ]},
                  [do: [{:text, "aaa"}], else: [{:text, "bbb"}]]
                ]}
             ]
    end

    test "with else subblock having multiple children" do
      # {%if @xyz == 123}aaa{%else}bbb<div></div>{/if}
      tags = [
        {:block_start, {"if", "{ @xyz == 123}"}},
        {:text, "aaa"},
        {:block_start, "else"},
        {:text, "bbb"},
        {:start_tag, {"div", []}},
        {:end_tag, "div"},
        {:block_end, "if"}
      ]

      assert build_ast(tags) == [
               {:if, [line: 1],
                [
                  {:==, [line: 1],
                   [
                     {{:., [line: 1], [{:vars, [line: 1], nil}, :xyz]},
                      [no_parens: true, line: 1], []},
                     123
                   ]},
                  [
                    do: [{:text, "aaa"}],
                    else: [
                      {:text, "bbb"},
                      {:{}, [line: 1], [:element, "div", [key(tags, 0)], []]}
                    ]
                  ]
                ]}
             ]
    end

    test "nested in element node, as the only child" do
      # <div>{%if @aaa == 123}bbb{/if}</div>
      tags = [
        start_tag: {"div", []},
        block_start: {"if", "{ @aaa == 123}"},
        text: "bbb",
        block_end: "if",
        end_tag: "div"
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [key(tags, 0)],
                  [
                    {:if, [line: 1],
                     [
                       {:==, [line: 1],
                        [
                          {{:., [line: 1], [{:vars, [line: 1], nil}, :aaa]},
                           [no_parens: true, line: 1], []},
                          123
                        ]},
                       [do: [text: "bbb"]]
                     ]}
                  ]
                ]}
             ]
    end

    test "nested in component node, as the only child" do
      # <MyComponent>{%if @aaa == 123}bbb{/if}</MyComponent>
      tags = [
        start_tag: {"MyComponent", []},
        block_start: {"if", "{ @aaa == 123}"},
        text: "bbb",
        block_end: "if",
        end_tag: "MyComponent"
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :component,
                  {:alias!, [line: 1], [{:__aliases__, [line: 1], [:MyComponent]}]},
                  [],
                  [
                    {:if, [line: 1],
                     [
                       {:==, [line: 1],
                        [
                          {{:., [line: 1], [{:vars, [line: 1], nil}, :aaa]},
                           [no_parens: true, line: 1], []},
                          123
                        ]},
                       [do: [text: "bbb"]]
                     ]}
                  ]
                ]}
             ]
    end

    test "nested in element node, as the first child of many" do
      # <div>{%if @aaa == 123}bbb{/if}ccc</div>
      tags = [
        start_tag: {"div", []},
        block_start: {"if", "{ @aaa == 123}"},
        text: "bbb",
        block_end: "if",
        text: "ccc",
        end_tag: "div"
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [key(tags, 0)],
                  [
                    {:if, [line: 1],
                     [
                       {:==, [line: 1],
                        [
                          {{:., [line: 1], [{:vars, [line: 1], nil}, :aaa]},
                           [no_parens: true, line: 1], []},
                          123
                        ]},
                       [do: [text: "bbb"]]
                     ]},
                    {:text, "ccc"}
                  ]
                ]}
             ]
    end

    test "nested in component node, as the first child of many" do
      # <MyComponent>{%if @aaa == 123}bbb{/if}ccc</MyComponent>
      tags = [
        start_tag: {"MyComponent", []},
        block_start: {"if", "{ @aaa == 123}"},
        text: "bbb",
        block_end: "if",
        text: "ccc",
        end_tag: "MyComponent"
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :component,
                  {:alias!, [line: 1], [{:__aliases__, [line: 1], [:MyComponent]}]},
                  [],
                  [
                    {:if, [line: 1],
                     [
                       {:==, [line: 1],
                        [
                          {{:., [line: 1], [{:vars, [line: 1], nil}, :aaa]},
                           [no_parens: true, line: 1], []},
                          123
                        ]},
                       [do: [text: "bbb"]]
                     ]},
                    {:text, "ccc"}
                  ]
                ]}
             ]
    end

    test "nested in element node, as the last child of many" do
      # <div>ccc{%if @aaa == 123}bbb{/if}</div>
      tags = [
        start_tag: {"div", []},
        text: "ccc",
        block_start: {"if", "{ @aaa == 123}"},
        text: "bbb",
        block_end: "if",
        end_tag: "div"
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :element,
                  "div",
                  [key(tags, 0)],
                  [
                    {:text, "ccc"},
                    {:if, [line: 1],
                     [
                       {:==, [line: 1],
                        [
                          {{:., [line: 1], [{:vars, [line: 1], nil}, :aaa]},
                           [no_parens: true, line: 1], []},
                          123
                        ]},
                       [do: [text: "bbb"]]
                     ]}
                  ]
                ]}
             ]
    end

    test "nested in component node, as the last child of many" do
      # <MyComponent>ccc{%if @aaa == 123}bbb{/if}</MyComponent>
      tags = [
        start_tag: {"MyComponent", []},
        text: "ccc",
        block_start: {"if", "{ @aaa == 123}"},
        text: "bbb",
        block_end: "if",
        end_tag: "MyComponent"
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :component,
                  {:alias!, [line: 1], [{:__aliases__, [line: 1], [:MyComponent]}]},
                  [],
                  [
                    {:text, "ccc"},
                    {:if, [line: 1],
                     [
                       {:==, [line: 1],
                        [
                          {{:., [line: 1], [{:vars, [line: 1], nil}, :aaa]},
                           [no_parens: true, line: 1], []},
                          123
                        ]},
                       [do: [text: "bbb"]]
                     ]}
                  ]
                ]}
             ]
    end

    test "with a comment before the closing brace on the next line" do
      tags = Parser.parse_markup("{%if @a # note\n}abc{/if}")

      assert build_ast(tags) == build_ast(Parser.parse_markup("{%if @a}abc{/if}"))
    end

    test "with comments at the start" do
      expected_ast = build_ast(Parser.parse_markup("{%if @a}abc{/if}"))

      for comments <- [" # it's\n", "\n  # it's\n  # note\n  ", " # it's\r\n"] do
        tags = Parser.parse_markup("{%if#{comments}@a}abc{/if}")

        assert build_ast(tags) == expected_ast, inspect(comments)
      end
    end

    test "with comments at the start and at the end" do
      tags = Parser.parse_markup("{%if # it's\n@a # it's\n}abc{/if}")
      expected_tags = Parser.parse_markup("{%if @a}abc{/if}")

      assert without_lines(build_ast(tags)) == without_lines(build_ast(expected_tags))
    end

    test "with whitespace other than a space or a newline at the end" do
      expected_ast = build_ast(Parser.parse_markup("{%if @a}abc{/if}"))

      for whitespace <- ["\u00A0", "\r"] do
        tags = Parser.parse_markup("{%if @a#{whitespace}}abc{/if}")

        assert build_ast(tags) == expected_ast, inspect(whitespace)
      end
    end

    test "with a space character literal at the end" do
      for closing <- ["}", "\n}"] do
        tags = Parser.parse_markup("{%if @c == ? #{closing}abc{/if}")

        # Elixir warns that the character should be written as ?\s.
        {ast, _warnings} = with_io(:stderr, fn -> build_ast(tags) end)

        assert without_lines(ast) ==
                 without_lines(AST.for_code(~s'[(if vars.c == 32 do [{:text, "abc"}] end)]')),
               inspect(closing)
      end
    end

    test "with a hash in a string at the end" do
      for closing <- ["}", "\n}"] do
        tags = Parser.parse_markup(~s'{%if @a == "#"#{closing}abc{/if}')

        assert build_ast(tags) == AST.for_code(~s'[(if vars.a == "#" do [{:text, "abc"}] end)]'),
               inspect(closing)
      end
    end
  end

  describe "build_ast/1, keys" do
    test "do not depend on line endings" do
      # <div>bbb
      # ccc</div>, checked out with Unix and with Windows line endings
      lf_tags = [{:start_tag, {"div", []}}, {:text, "bbb\nccc"}, {:end_tag, "div"}]
      crlf_tags = [{:start_tag, {"div", []}}, {:text, "bbb\r\nccc"}, {:end_tag, "div"}]

      assert keys(build_ast(lf_tags)) == keys(build_ast(crlf_tags))
    end
  end

  describe "build_ast/1, raw block" do
    test "empty raw block renders nothing" do
      parse = [
        {:block_start, "raw"},
        {:block_end, "raw"}
      ]

      assert build_ast(parse) == []
    end

    test "preserves text inside raw block as separate text nodes without merging" do
      parse = [
        {:text, "before"},
        {:block_start, "raw"},
        {:text, "during"},
        {:block_end, "raw"},
        {:text, "after"}
      ]

      assert build_ast(parse) == [{:text, "before"}, {:text, "during"}, {:text, "after"}]
    end

    test "literal string \"raw\" as text content does not interfere with raw block processing" do
      parse = [
        {:text, "raw"},
        {:block_start, "raw"},
        {:text, "raw"},
        {:block_end, "raw"},
        {:text, "raw"}
      ]

      assert build_ast(parse) == [{:text, "raw"}, {:text, "raw"}, {:text, "raw"}]
    end

    test "keeps Elixir interpolation syntax inside raw block" do
      parse = [{:block_start, "raw"}, {:text, ~S(#{1 + 1})}, {:block_end, "raw"}]

      assert build_ast(parse) == [{:text, ~S(#{1 + 1})}]
    end
  end

  describe "build_ast/1, substitute module attributes" do
    test "non-nested list" do
      tags = [{:expression, "{[1, @a, 2, @b]}"}]

      assert build_ast(tags) == [
               {
                 :expression,
                 {:{}, [line: 1],
                  [
                    [
                      1,
                      {{:., [line: 1], [{:vars, [line: 1], nil}, :a]}, [no_parens: true, line: 1],
                       []},
                      2,
                      {{:., [line: 1], [{:vars, [line: 1], nil}, :b]}, [no_parens: true, line: 1],
                       []}
                    ]
                  ]}
               }
             ]
    end

    test "nested list" do
      tags = [{:expression, "{[1, @a, [2, @b, 3, @c]]}"}]

      assert build_ast(tags) == [
               {
                 :expression,
                 {:{}, [line: 1],
                  [
                    [
                      1,
                      {{:., [line: 1], [{:vars, [line: 1], nil}, :a]}, [no_parens: true, line: 1],
                       []},
                      [
                        2,
                        {{:., [line: 1], [{:vars, [line: 1], nil}, :b]},
                         [no_parens: true, line: 1], []},
                        3,
                        {{:., [line: 1], [{:vars, [line: 1], nil}, :c]},
                         [no_parens: true, line: 1], []}
                      ]
                    ]
                  ]}
               }
             ]
    end

    test "non-nested 2-element tuple" do
      tags = [{:expression, "{{@a, @b}}"}]

      assert build_ast(tags) == [
               {:expression,
                {:{}, [line: 1],
                 [
                   {{{:., [line: 1], [{:vars, [line: 1], nil}, :a]}, [no_parens: true, line: 1],
                     []},
                    {{:., [line: 1], [{:vars, [line: 1], nil}, :b]}, [no_parens: true, line: 1],
                     []}}
                 ]}}
             ]
    end

    test "nested 2-element tuple" do
      tags = [{:expression, "{{1, {@a, @b}}}"}]

      assert build_ast(tags) == [
               {:expression,
                {:{}, [line: 1],
                 [
                   {1,
                    {{{:., [line: 1], [{:vars, [line: 1], nil}, :a]}, [no_parens: true, line: 1],
                      []},
                     {{:., [line: 1], [{:vars, [line: 1], nil}, :b]}, [no_parens: true, line: 1],
                      []}}}
                 ]}}
             ]
    end

    test "non-nested 4-element tuple" do
      tags = [{:expression, "{{1, @a, 2, @b}}"}]

      assert build_ast(tags) == [
               {:expression,
                {:{}, [line: 1],
                 [
                   {:{}, [line: 1],
                    [
                      1,
                      {{:., [line: 1], [{:vars, [line: 1], nil}, :a]}, [no_parens: true, line: 1],
                       []},
                      2,
                      {{:., [line: 1], [{:vars, [line: 1], nil}, :b]}, [no_parens: true, line: 1],
                       []}
                    ]}
                 ]}}
             ]
    end

    test "nested 4-element tuple" do
      tags = [{:expression, "{{1, @a, {2, @b, 3, @c}, 4}}"}]

      assert build_ast(tags) == [
               {:expression,
                {:{}, [line: 1],
                 [
                   {:{}, [line: 1],
                    [
                      1,
                      {{:., [line: 1], [{:vars, [line: 1], nil}, :a]}, [no_parens: true, line: 1],
                       []},
                      {:{}, [line: 1],
                       [
                         2,
                         {{:., [line: 1], [{:vars, [line: 1], nil}, :b]},
                          [no_parens: true, line: 1], []},
                         3,
                         {{:., [line: 1], [{:vars, [line: 1], nil}, :c]},
                          [no_parens: true, line: 1], []}
                       ]},
                      4
                    ]}
                 ]}}
             ]
    end
  end

  describe "build_ast/1, block pairing" do
    test "raises on an if block left unclosed" do
      # {%if true}abc
      tags = [{:block_start, {"if", "{ true}"}}, {:text, "abc"}]

      assert_error Hologram.TemplateSyntaxError,
                   "the {%if} block isn't closed, add {/if}",
                   fn -> build_ast(tags) end
    end

    test "raises on an if block left unclosed after its else" do
      # {%if true}a{%else}b
      tags = [
        {:block_start, {"if", "{ true}"}},
        {:text, "a"},
        {:block_start, "else"},
        {:text, "b"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the {%if} block isn't closed, add {/if}",
                   fn -> build_ast(tags) end
    end

    test "raises on a for block left unclosed" do
      # {%for x <- @xs}abc
      tags = [{:block_start, {"for", "{ x <- @xs}"}}, {:text, "abc"}]

      assert_error Hologram.TemplateSyntaxError,
                   "the {%for} block isn't closed, add {/for}",
                   fn -> build_ast(tags) end
    end

    test "raises on a raw block left unclosed" do
      # {%raw}abc
      tags = [{:block_start, "raw"}, {:text, "abc"}]

      assert_error Hologram.TemplateSyntaxError,
                   "the {%raw} block isn't closed, add {/raw}",
                   fn -> build_ast(tags) end
    end

    test "raises on a block left unclosed before its parent's end tag" do
      # <div>{%if true}</div>{/if}
      tags = [
        {:start_tag, {"div", []}},
        {:block_start, {"if", "{ true}"}},
        {:end_tag, "div"},
        {:block_end, "if"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the {%if} block isn't closed before </div>, add {/if}",
                   fn -> build_ast(tags) end
    end

    test "raises on an element left unclosed before its block's end" do
      # {%if true}<div>{/if}</div>
      tags = [
        {:block_start, {"if", "{ true}"}},
        {:start_tag, {"div", []}},
        {:block_end, "if"},
        {:end_tag, "div"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the <div> tag isn't closed before {/if}, add </div>",
                   fn -> build_ast(tags) end
    end

    test "raises on a raw block ending inside an element it started outside of" do
      # {%raw}<div>{/raw}</div>
      tags = [
        {:block_start, "raw"},
        {:start_tag, {"div", []}},
        {:block_end, "raw"},
        {:end_tag, "div"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the <div> tag isn't closed before {/raw}, add </div>",
                   fn -> build_ast(tags) end
    end

    test "raises on a raw block ending outside an element it started inside of" do
      # <div>{%raw}</div>{/raw}
      tags = [
        {:start_tag, {"div", []}},
        {:block_start, "raw"},
        {:end_tag, "div"},
        {:block_end, "raw"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the {%raw} block isn't closed before </div>, add {/raw}",
                   fn -> build_ast(tags) end
    end

    test "raises on a stray block end" do
      # {/if}
      tags = [{:block_end, "if"}]

      assert_error Hologram.TemplateSyntaxError,
                   "{/if} has no matching {%if}",
                   fn -> build_ast(tags) end
    end

    test "raises on a for block end in an if block" do
      # {%if true}{/for}
      tags = [{:block_start, {"if", "{ true}"}}, {:block_end, "for"}]

      assert_error Hologram.TemplateSyntaxError,
                   "{/for} has no matching {%for} inside the {%if} block",
                   fn -> build_ast(tags) end
    end

    test "raises on an if block end in a for block" do
      # {%for x <- @xs}a{/if}
      tags = [{:block_start, {"for", "{ x <- @xs}"}}, {:text, "a"}, {:block_end, "if"}]

      assert_error Hologram.TemplateSyntaxError,
                   "{/if} has no matching {%if} inside the {%for} block",
                   fn -> build_ast(tags) end
    end

    test "raises on an else outside any block" do
      # {%else}
      tags = [{:block_start, "else"}]

      assert_error Hologram.TemplateSyntaxError,
                   "{%else} can only be used in an {%if} block",
                   fn -> build_ast(tags) end
    end

    test "raises on an else in a for block" do
      # {%for x <- @xs}{%else}{/for}
      tags = [{:block_start, {"for", "{ x <- @xs}"}}, {:block_start, "else"}, {:block_end, "for"}]

      assert_error Hologram.TemplateSyntaxError,
                   "{%else} can only be used in an {%if} block",
                   fn -> build_ast(tags) end
    end

    test "raises on an else in a for block inside an if block" do
      # {%if a}{%for x <- @xs}b{%else}c{/for}{/if}
      tags = [
        {:block_start, {"if", "{ a}"}},
        {:block_start, {"for", "{ x <- @xs}"}},
        {:text, "b"},
        {:block_start, "else"},
        {:text, "c"},
        {:block_end, "for"},
        {:block_end, "if"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "{%else} can only be used in an {%if} block",
                   fn -> build_ast(tags) end
    end

    test "raises on an if block with two elses" do
      # {%if true}a{%else}b{%else}c{/if}
      tags = [
        {:block_start, {"if", "{ true}"}},
        {:text, "a"},
        {:block_start, "else"},
        {:text, "b"},
        {:block_start, "else"},
        {:text, "c"},
        {:block_end, "if"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the {%if} block has more than one {%else}",
                   fn -> build_ast(tags) end
    end

    test "raises on an else inside an element inside an if block" do
      # {%if true}<div>{%else}</div>{/if}
      tags = [
        {:block_start, {"if", "{ true}"}},
        {:start_tag, {"div", []}},
        {:block_start, "else"},
        {:end_tag, "div"},
        {:block_end, "if"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the <div> tag isn't closed before {%else}, add </div>",
                   fn -> build_ast(tags) end
    end

    test "raises on an else inside a public comment, for an if block outside it" do
      # {%if true}<!-- {%else} -->{/if}
      tags = [
        {:block_start, {"if", "{ true}"}},
        :public_comment_start,
        {:text, " "},
        {:block_start, "else"},
        {:text, " "},
        :public_comment_end,
        {:block_end, "if"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "{%else} belongs to the {%if} block outside the public comment",
                   fn -> build_ast(tags) end
    end

    test "raises on a block end inside a public comment, for a block outside it" do
      # {%if true}<!-- {/if} -->
      tags = [
        {:block_start, {"if", "{ true}"}},
        :public_comment_start,
        {:text, " "},
        {:block_end, "if"},
        {:text, " "},
        :public_comment_end
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "{/if} belongs to the {%if} block outside the public comment",
                   fn -> build_ast(tags) end
    end

    test "raises on a raw block end inside a public comment, for a raw block outside it" do
      # {%raw}<!-- {/raw} -->
      tags = [
        {:block_start, "raw"},
        :public_comment_start,
        {:text, " "},
        {:block_end, "raw"},
        {:text, " "},
        :public_comment_end
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "{/raw} belongs to the {%raw} block outside the public comment",
                   fn -> build_ast(tags) end
    end

    test "raises on a block left unclosed inside a public comment" do
      # <!-- {%raw} -->{/raw}
      tags = [
        :public_comment_start,
        {:block_start, "raw"},
        {:text, "  "},
        :public_comment_end,
        {:block_end, "raw"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the {%raw} block isn't closed before -->, add {/raw}",
                   fn -> build_ast(tags) end
    end

    test "raises on a stray public comment end" do
      # -->, which the parser reads as text, so only a hand-built tag list holds it
      tags = [:public_comment_end]

      assert_error Hologram.TemplateSyntaxError,
                   "--> has no matching <!--",
                   fn -> build_ast(tags) end
    end

    test "raises on a stray public comment end inside an element" do
      # <div>-->, which the parser reads as text, so only a hand-built tag list holds it
      tags = [{:start_tag, {"div", []}}, :public_comment_end]

      assert_error Hologram.TemplateSyntaxError,
                   "--> has no matching <!-- inside the <div> tag",
                   fn -> build_ast(tags) end
    end

    test "raises on a public comment left unclosed" do
      # <!-- {%if true}a{/if} -->, with the comment's end as text,
      # so only a hand-built tag list holds it
      tags = [
        :public_comment_start,
        {:text, " "},
        {:block_start, {"if", "{ true}"}},
        {:text, "a"},
        {:block_end, "if"},
        {:text, " -->"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the public comment isn't closed, add -->",
                   fn -> build_ast(tags) end
    end

    test "raises on a public comment left unclosed before its parent's end tag" do
      # <div><!-- {%if a}{/if} --></div>, with the comment's end as text,
      # so only a hand-built tag list holds it
      tags = [
        {:start_tag, {"div", []}},
        :public_comment_start,
        {:text, " "},
        {:block_start, {"if", "{ a}"}},
        {:block_end, "if"},
        {:text, " -->"},
        {:end_tag, "div"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the public comment isn't closed before </div>, add -->",
                   fn -> build_ast(tags) end
    end

    test "raises on a public comment left unclosed before a stray end tag" do
      # <!-- {%if a}{/if} --></div>, with the comment's end as text,
      # so only a hand-built tag list holds it
      tags = [
        :public_comment_start,
        {:text, " "},
        {:block_start, {"if", "{ a}"}},
        {:block_end, "if"},
        {:text, " -->"},
        {:end_tag, "div"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the public comment isn't closed before </div>, add -->",
                   fn -> build_ast(tags) end
    end
  end

  describe "build_ast/1, tag pairing" do
    test "raises on an element end tag spelled in another case" do
      # <div>a</DIV>
      tags = [{:start_tag, {"div", []}}, {:text, "a"}, {:end_tag, "DIV"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</DIV> has to be written </div>, like its start tag",
                   fn -> build_ast(tags) end
    end

    test "raises on an element end tag in lowercase for an element whose name has case" do
      # <foreignObject></foreignobject>
      tags = [{:start_tag, {"foreignObject", []}}, {:end_tag, "foreignobject"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</foreignobject> has to be written </foreignObject>, like its start tag",
                   fn -> build_ast(tags) end
    end

    test "raises on a misspelled start tag before its end tag" do
      # <iNPUT></input>
      tags = [{:start_tag, {"iNPUT", []}}, {:end_tag, "input"}]

      assert_error Hologram.TemplateSyntaxError,
                   "<iNPUT> has to be written <input>",
                   fn -> build_ast(tags) end
    end

    test "dynamic tag closed with the same expression spaced differently" do
      # <{@tag}></{ @tag }>
      tags = [
        {:start_tag, {{:expression, "{@tag}"}, []}},
        {:end_tag, {:expression, "{ @tag }"}}
      ]

      assert build_ast(tags) == [
               {:{}, [line: 1],
                [
                  :dynamic_tag,
                  {:{}, [line: 1],
                   [
                     {{:., [line: 1], [{:vars, [line: 1], nil}, :tag]},
                      [no_parens: true, line: 1], []}
                   ]},
                  [key(tags, 0)],
                  []
                ]}
             ]
    end

    test "dynamic tag's expression warns once when compared with its end tag's" do
      # <{'div'}></{'div'}>
      tags = [
        {:start_tag, {{:expression, "{'div'}"}, []}},
        {:end_tag, {:expression, "{'div'}"}}
      ]

      {_ast, diagnostics} = Code.with_diagnostics(fn -> build_ast(tags) end)

      assert Enum.map(diagnostics, & &1.severity) == [:warning]
    end

    test "raises on an element left unclosed at the end" do
      # <div>abc
      tags = [{:start_tag, {"div", []}}, {:text, "abc"}]

      assert_error Hologram.TemplateSyntaxError,
                   "the <div> tag isn't closed, add </div>",
                   fn -> build_ast(tags) end
    end

    test "raises on an element left unclosed before its parent's end tag" do
      # <div><span>abc</div>
      tags = [
        {:start_tag, {"div", []}},
        {:start_tag, {"span", []}},
        {:text, "abc"},
        {:end_tag, "div"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the <span> tag isn't closed before </div>, add </span>",
                   fn -> build_ast(tags) end
    end

    test "raises on a stray end tag at the top level" do
      # <div></div></div>
      tags = [{:start_tag, {"div", []}}, {:end_tag, "div"}, {:end_tag, "div"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</div> has no matching <div>",
                   fn -> build_ast(tags) end
    end

    test "raises on a stray end tag inside an element" do
      # <div></span></div>
      tags = [{:start_tag, {"div", []}}, {:end_tag, "span"}, {:end_tag, "div"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</span> has no matching <span> inside the <div> tag",
                   fn -> build_ast(tags) end
    end

    test "raises on an end tag naming another element" do
      # <div>abc</span>
      tags = [{:start_tag, {"div", []}}, {:text, "abc"}, {:end_tag, "span"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</span> has no matching <span> inside the <div> tag",
                   fn -> build_ast(tags) end
    end

    test "raises on the end tag of a void element" do
      # <input></input>
      tags = [{:self_closing_tag, {"input", []}}, {:end_tag, "input"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</input> isn't allowed, since <input> has no end tag",
                   fn -> build_ast(tags) end
    end

    test "raises on a misspelled end tag of a void element" do
      # <input></iNPUT>
      tags = [{:self_closing_tag, {"input", []}}, {:end_tag, "iNPUT"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</iNPUT> has to be written </input>",
                   fn -> build_ast(tags) end
    end

    test "raises on the end tag of a slot" do
      # <slot></slot>
      tags = [{:self_closing_tag, {"slot", []}}, {:end_tag, "slot"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</slot> isn't allowed, since <slot> has no end tag",
                   fn -> build_ast(tags) end
    end

    test "raises on the end tag of a window tag" do
      # <window></window>
      tags = [{:self_closing_tag, {"window", []}}, {:end_tag, "window"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</window> isn't allowed, since <window> has no end tag",
                   fn -> build_ast(tags) end
    end

    test "raises on a component left unclosed" do
      # <MyComponent>abc
      tags = [{:start_tag, {"MyComponent", []}}, {:text, "abc"}]

      assert_error Hologram.TemplateSyntaxError,
                   "the <MyComponent> tag isn't closed, add </MyComponent>",
                   fn -> build_ast(tags) end
    end

    test "raises on a component end tag spelled in another case" do
      # <MyComponent></mycomponent>
      tags = [{:start_tag, {"MyComponent", []}}, {:end_tag, "mycomponent"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</mycomponent> has no matching <mycomponent> inside the <MyComponent> tag",
                   fn -> build_ast(tags) end
    end

    test "raises on a stray component end tag named like a void element" do
      # <div></Link></div>
      tags = [{:start_tag, {"div", []}}, {:end_tag, "Link"}, {:end_tag, "div"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</Link> has no matching <Link> inside the <div> tag",
                   fn -> build_ast(tags) end
    end

    test "raises on a dynamic tag left unclosed" do
      # <{@tag}>abc
      tags = [{:start_tag, {{:expression, "{@tag}"}, []}}, {:text, "abc"}]

      assert_error Hologram.TemplateSyntaxError,
                   "the <{@tag}> tag isn't closed, add </{@tag}>",
                   fn -> build_ast(tags) end
    end

    test "raises on a dynamic tag closed with another expression" do
      # <{@a}></{@b}>
      tags = [
        {:start_tag, {{:expression, "{@a}"}, []}},
        {:end_tag, {:expression, "{@b}"}}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "</{@b}> has no matching <{@b}> inside the <{@a}> tag",
                   fn -> build_ast(tags) end
    end

    test "raises on a dynamic tag closed with a static end tag" do
      # <{@a}></div>
      tags = [{:start_tag, {{:expression, "{@a}"}, []}}, {:end_tag, "div"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</div> has no matching <div> inside the <{@a}> tag",
                   fn -> build_ast(tags) end
    end
  end

  test "build_ast/1, nested AST" do
    tags = [{:expression, "{(fn x -> [x | @acc] end).(@value)}"}]

    assert build_ast(tags) == [
             {
               :expression,
               {:{}, [line: 1],
                [
                  {{:., [line: 1],
                    [
                      {:fn, [line: 1],
                       [
                         {:->, [line: 1],
                          [
                            [{:x, [line: 1], nil}],
                            {:__block__, [],
                             [
                               [
                                 {:|, [line: 1],
                                  [
                                    {:x, [line: 1], nil},
                                    {{:., [line: 1], [{:vars, [line: 1], nil}, :acc]},
                                     [no_parens: true, line: 1], []}
                                  ]}
                               ]
                             ]}
                          ]}
                       ]}
                    ]}, [line: 1],
                   [
                     {{:., [line: 1], [{:vars, [line: 1], nil}, :value]},
                      [no_parens: true, line: 1], []}
                   ]}
                ]}
             }
           ]
  end

  describe "build_ast/2, pairing error location" do
    @source %{file: "lib/a.ex", module: nil}

    test "names the file, the module and the lines of both tags" do
      # <div>
      #   <span>
      # </div>
      tags = [
        {:start_tag, {"div", []}},
        {:text, "\n  "},
        {:start_tag, {"span", []}},
        {:text, "\n"},
        {:end_tag, "div"}
      ]

      opts = [
        lines: [10, 10, 11, 11, 12],
        source: %{file: "lib/my_app/home_page.ex", module: MyApp.HomePage}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the <span> tag isn't closed before </div>, add </span>: " <>
                     "<span> on line 11 and </div> on line 12 of lib/my_app/home_page.ex (MyApp.HomePage)",
                   fn -> build_ast(tags, opts) end
    end

    test "names the line of the one tag the error is about" do
      # <div></div>
      # </div>
      tags = [{:start_tag, {"div", []}}, {:end_tag, "div"}, {:text, "\n"}, {:end_tag, "div"}]

      opts = [
        lines: [3, 3, 3, 4],
        source: %{file: "lib/my_app/home_page.ex", module: MyApp.HomePage}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "</div> has no matching <div>: " <>
                     "</div> on line 4 of lib/my_app/home_page.ex (MyApp.HomePage)",
                   fn -> build_ast(tags, opts) end
    end

    test "locates an {%if} block reopened by {%else} at its {%if}" do
      # <div>{%if @a}
      # {%else}
      # </div>
      tags = [
        {:start_tag, {"div", []}},
        {:block_start, {"if", "{@a}"}},
        {:text, "\n"},
        {:block_start, "else"},
        {:text, "\n"},
        {:end_tag, "div"}
      ]

      opts = [lines: [1, 1, 1, 2, 2, 3], source: %{file: "lib/my_app/home_page.ex", module: nil}]

      assert_error Hologram.TemplateSyntaxError,
                   "the {%if} block isn't closed before </div>, add {/if}: " <>
                     "{%if} on line 1 and </div> on line 3 of lib/my_app/home_page.ex",
                   fn -> build_ast(tags, opts) end
    end

    test "locates {%else} outside an {%if} block" do
      # {%for x <- @xs}
      # {%else}
      tags = [{:block_start, {"for", "{x <- @xs}"}}, {:text, "\n"}, {:block_start, "else"}]

      assert_error Hologram.TemplateSyntaxError,
                   "{%else} can only be used in an {%if} block: {%else} on line 2 of lib/a.ex",
                   fn -> build_ast(tags, lines: [1, 1, 2], source: @source) end
    end

    test "locates a void element's end tag" do
      # <div>
      # </input></div>
      tags = [{:start_tag, {"div", []}}, {:text, "\n"}, {:end_tag, "input"}, {:end_tag, "div"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</input> isn't allowed, since <input> has no end tag: " <>
                     "</input> on line 2 of lib/a.ex",
                   fn -> build_ast(tags, lines: [1, 1, 2, 2], source: @source) end
    end

    test "locates a closer that belongs outside a public comment" do
      # {%raw}<!--
      # {/raw}
      tags = [
        {:block_start, "raw"},
        :public_comment_start,
        {:text, "\n"},
        {:block_end, "raw"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "{/raw} belongs to the {%raw} block outside the public comment: " <>
                     "{/raw} on line 2 of lib/a.ex",
                   fn -> build_ast(tags, lines: [1, 1, 1, 2], source: @source) end
    end

    test "locates a closer with no opener inside an open entry" do
      # {%raw}
      # </div>
      tags = [{:block_start, "raw"}, {:text, "\n"}, {:end_tag, "div"}]

      assert_error Hologram.TemplateSyntaxError,
                   "</div> has no matching <div> inside the {%raw} block: " <>
                     "</div> on line 2 of lib/a.ex",
                   fn -> build_ast(tags, lines: [1, 1, 2], source: @source) end
    end

    test "locates an unclosed public comment" do
      # <div><!--
      # </div>
      tags = [
        {:start_tag, {"div", []}},
        :public_comment_start,
        {:text, "\n"},
        {:end_tag, "div"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "the public comment isn't closed before </div>, add -->: " <>
                     "<!-- on line 1 and </div> on line 2 of lib/a.ex",
                   fn -> build_ast(tags, lines: [1, 1, 1, 2], source: @source) end
    end

    test "names no location without a source" do
      # <div>abc
      tags = [{:start_tag, {"div", []}}, {:text, "abc"}]

      assert_error Hologram.TemplateSyntaxError,
                   "the <div> tag isn't closed, add </div>",
                   fn -> build_ast(tags, lines: [1, 1]) end
    end
  end

  describe "build_ast/2, HTML nesting" do
    @source %{file: "lib/a.ex", module: nil}

    # Builds the markup with the lines its tags start on, in lib/a.ex.
    defp build_markup(markup) do
      {tags, lines} =
        markup
        |> Tokenizer.tokenize()
        |> Parser.parse()

      build_ast(tags, lines: lines, source: @source)
    end

    test "refuses an element the browser's HTML parser moves, with its location" do
      markup = """
      <p>
        <form></form>
      </p>\
      """

      {tags, lines} =
        markup
        |> Tokenizer.tokenize()
        |> Parser.parse()

      source = %{file: "lib/my_app/home_page.ex", module: MyApp.HomePage}

      assert_error Hologram.TemplateSyntaxError,
                   "<form> can't be inside <p>, since the browser's HTML parser closes the <p> before it: " <>
                     "<p> on line 1 and <form> on line 2 of lib/my_app/home_page.ex (MyApp.HomePage)",
                   fn -> build_ast(tags, lines: lines, source: source) end
    end

    test "names the ancestor the rule is about, not the parent" do
      assert_error Hologram.TemplateSyntaxError,
                   "<div> can't be inside <p>, since the browser's HTML parser closes the <p> before it: " <>
                     "<p> on line 1 and <div> on line 2 of lib/a.ex",
                   fn -> build_markup("<p><span>\n<div></div></span></p>") end
    end

    test "refuses text the browser's HTML parser moves" do
      assert_error Hologram.TemplateSyntaxError,
                   "text can't be directly inside <table>, since the browser's HTML parser moves the text out of the <table>: " <>
                     "<table> on line 1 and text on line 2 of lib/a.ex",
                   fn -> build_markup("<table>\n  abc\n</table>") end
    end

    test "refuses an HTML comment the browser's HTML parser reads as text" do
      assert_error Hologram.TemplateSyntaxError,
                   "an HTML comment can't be inside <textarea>, since the browser's HTML parser reads it as text: " <>
                     "<textarea> on line 1 and HTML comment on line 2 of lib/a.ex",
                   fn -> build_markup("<textarea>\n<!-- a --></textarea>") end
    end

    test "accepts an HTML comment in an element the browser keeps comments in" do
      assert build_markup("<div><!-- a --></div>")
    end

    test "names only the tag when the rule is about no ancestor" do
      assert_error Hologram.TemplateSyntaxError,
                   "<plaintext> can't be used, since the browser's HTML parser never closes it, so the rest of the page turns into text: " <>
                     "<plaintext> on line 2 of lib/a.ex",
                   fn -> build_markup("<div>\n<plaintext></plaintext></div>") end
    end

    test "names no location without a source" do
      tags = [
        {:start_tag, {"p", []}},
        {:start_tag, {"div", []}},
        {:end_tag, "div"},
        {:end_tag, "p"}
      ]

      assert_error Hologram.TemplateSyntaxError,
                   "<div> can't be inside <p>, since the browser's HTML parser closes the <p> before it",
                   fn -> build_ast(tags) end
    end

    test "refuses an element in an {%if} branch" do
      assert_error Hologram.TemplateSyntaxError,
                   "<div> can't be inside <p>, since the browser's HTML parser closes the <p> before it: " <>
                     "<p> on line 1 and <div> on line 1 of lib/a.ex",
                   fn -> build_markup("<p>{%if @a}<div></div>{/if}</p>") end
    end

    test "reads an {%else} branch from where the block starts" do
      assert_error Hologram.TemplateSyntaxError,
                   "<div> can't be inside <p>, since the browser's HTML parser closes the <p> before it: " <>
                     "<p> on line 1 and <div> on line 1 of lib/a.ex",
                   fn -> build_markup("<p>{%if @a}<span></span>{%else}<div></div>{/if}</p>") end
    end

    test "reads the tags after a block from where the block starts" do
      assert_error Hologram.TemplateSyntaxError,
                   "<tr> can't be inside <table>, since the browser's HTML parser wraps it in a <tbody>: " <>
                     "<table> on line 1 and <tr> on line 1 of lib/a.ex",
                   fn -> build_markup("<table>{%if @a}<tbody></tbody>{/if}<tr></tr></table>") end
    end

    test "refuses an element in a {%for} block" do
      assert_error Hologram.TemplateSyntaxError,
                   "<tr> can't be inside <table>, since the browser's HTML parser wraps it in a <tbody>: " <>
                     "<table> on line 1 and <tr> on line 1 of lib/a.ex",
                   fn -> build_markup("<table>{%for x <- @xs}<tr></tr>{/for}</table>") end
    end

    test "checks a self-closing element without opening it" do
      assert_error Hologram.TemplateSyntaxError,
                   "<col> can't be inside <table>, since the browser's HTML parser wraps it in a <colgroup>: " <>
                     "<table> on line 1 and <col> on line 1 of lib/a.ex",
                   fn -> build_markup("<table><col /></table>") end

      assert build_markup("<table><colgroup><col /><col /></colgroup></table>")
    end

    test "doesn't check a component's children against the elements around it" do
      assert build_markup("<p><MyComponent><div></div></MyComponent></p>")
    end

    test "still checks the elements inside a component's children" do
      assert_error Hologram.TemplateSyntaxError,
                   "<div> can't be inside <p>, since the browser's HTML parser closes the <p> before it: " <>
                     "<p> on line 1 and <div> on line 1 of lib/a.ex",
                   fn -> build_markup("<MyComponent><p><div></div></p></MyComponent>") end
    end

    test "doesn't check a dynamic tag's children against the elements around it" do
      assert build_markup("<p><{@tag}><div></div></{@tag}></p>")
    end

    test "doesn't check what a slot, a fill, a window or a document tag sit in" do
      assert build_markup(~s(<head><slot /><hologram-fill name="a" /></head>))
      assert build_markup("<table><window /><document /></table>")
    end

    test "refuses an element in a {%raw} block" do
      assert_error Hologram.TemplateSyntaxError,
                   "<tr> can't be inside <table>, since the browser's HTML parser wraps it in a <tbody>: " <>
                     "<table> on line 1 and <tr> on line 1 of lib/a.ex",
                   fn -> build_markup("<table>{%raw}<tr></tr>{/raw}</table>") end
    end

    test "doesn't check a component's text against the elements around it" do
      assert build_markup("<table><MyComponent>abc</MyComponent></table>")
    end

    test "doesn't check a component's or dynamic tag's children in SVG or MathML" do
      assert build_markup("<svg><MyComponent><g><div></div></g></MyComponent></svg>")
      assert build_markup("<math><MyComponent><mrow><div></div></mrow></MyComponent></math>")
      assert build_markup("<svg><{@tag}><g><div></div></g></{@tag}></svg>")

      assert build_markup(
               "<math><mi><MyComponent><mglyph><div></div></mglyph></MyComponent></mi></math>"
             )
    end

    test "allows whitespace written as entities where only whitespace is kept" do
      assert build_markup("<table>&#32;&#10;</table>")
    end

    test "allows an input in a table whose type a spread may set" do
      assert build_markup(~s(<table><input ...{@attrs}><tbody></tbody></table>))
      assert build_markup(~s(<table><input type="text" ...{@attrs}><tbody></tbody></table>))
    end

    test "refuses an input in a table whose literal type follows a spread" do
      assert_error Hologram.TemplateSyntaxError,
                   "<input> can't be inside <table>, since the browser's HTML parser moves it out of the <table>: " <>
                     "<table> on line 1 and <input> on line 1 of lib/a.ex",
                   fn ->
                     build_markup(
                       ~s(<table><input ...{@attrs} type="text"><tbody></tbody></table>)
                     )
                   end
    end

    test "allows a font in SVG whose color, face or size a spread may remove" do
      assert build_markup(~s(<svg><font color="red" ...{@attrs}>x</font></svg>))
      assert build_markup(~s(<svg><font face="serif" ...{@attrs}>x</font></svg>))
      assert build_markup(~s(<svg><font size="3" ...{@attrs}>x</font></svg>))
    end

    test "refuses a font in SVG whose literal color follows a spread" do
      assert_error Hologram.TemplateSyntaxError,
                   "<font> can't be inside <svg>, since the browser's HTML parser ends the <svg> before it: " <>
                     "<svg> on line 1 and <font> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<svg><font ...{@attrs} color="red">x</font></svg>)) end
    end

    test "doesn't check what's inside a noscript element" do
      assert build_markup("<body><noscript><table><tr></tr></table></noscript></body>")
      assert build_markup("<body><noscript><table>abc</table></noscript></body>")
    end

    test "doesn't check what's inside a noscript element past a component" do
      assert build_markup(
               "<body><noscript><MyComponent><table><tr></tr></table></MyComponent></noscript></body>"
             )
    end

    test "refuses a noscript element inside a noscript element" do
      assert_error Hologram.TemplateSyntaxError,
                   "<noscript> can't be inside <noscript>, since the browser's HTML parser ends the outer <noscript> at the inner one's end tag: " <>
                     "<noscript> on line 1 and <noscript> on line 2 of lib/a.ex",
                   fn ->
                     build_markup(
                       "<body><noscript><div>\n<noscript>b</noscript></div></noscript></body>"
                     )
                   end
    end

    test "refuses a noscript element inside a noscript element past a component" do
      assert_error Hologram.TemplateSyntaxError,
                   "<noscript> can't be inside <noscript>, since the browser's HTML parser ends the outer <noscript> at the inner one's end tag: " <>
                     "<noscript> on line 1 and <noscript> on line 1 of lib/a.ex",
                   fn ->
                     build_markup(
                       "<body><noscript><MyComponent><noscript>b</noscript></MyComponent></noscript></body>"
                     )
                   end
    end

    test "refuses a noscript element in SVG inside a noscript element" do
      assert_error Hologram.TemplateSyntaxError,
                   "<noscript> can't be inside <noscript>, since the browser's HTML parser ends the outer <noscript> at the inner one's end tag: " <>
                     "<noscript> on line 1 and <noscript> on line 1 of lib/a.ex",
                   fn ->
                     build_markup(
                       "<body><noscript><svg><noscript></noscript></svg></noscript></body>"
                     )
                   end
    end

    test "allows noscript elements next to each other" do
      assert build_markup("<body><noscript>a</noscript><noscript>b</noscript></body>")
    end

    test "refuses an HTML element in SVG" do
      assert_error Hologram.TemplateSyntaxError,
                   "<div> can't be inside <svg>, since the browser's HTML parser ends the <svg> before it: " <>
                     "<svg> on line 1 and <div> on line 1 of lib/a.ex",
                   fn -> build_markup("<svg><g><div></div></g></svg>") end
    end

    test "allows an HTML element in an SVG foreignObject" do
      assert build_markup("<svg><foreignObject><div></div></foreignObject></svg>")
    end

    test "doesn't check what's inside annotation-xml with an encoding that isn't literal" do
      assert build_markup(
               ~s(<math><annotation-xml encoding={@e}><div>x</div></annotation-xml></math>)
             )

      assert build_markup(
               ~s(<math><annotation-xml ...{@attrs}><div>x</div></annotation-xml></math>)
             )
    end

    test "still checks the elements after annotation-xml with an encoding that isn't literal" do
      assert_error Hologram.TemplateSyntaxError,
                   "<div> can't be inside <math>, since the browser's HTML parser ends the <math> before it: " <>
                     "<math> on line 1 and <div> on line 1 of lib/a.ex",
                   fn ->
                     build_markup(
                       ~s(<math><annotation-xml encoding={@e}></annotation-xml><div></div></math>)
                     )
                   end
    end

    test "checks what's inside annotation-xml with a literal encoding" do
      assert build_markup(
               ~s(<math><annotation-xml encoding="text/html"><div>x</div></annotation-xml></math>)
             )

      assert_error Hologram.TemplateSyntaxError,
                   "<div> can't be inside <math>, since the browser's HTML parser ends the <math> before it: " <>
                     "<math> on line 1 and <div> on line 1 of lib/a.ex",
                   fn ->
                     build_markup(
                       ~s(<math><annotation-xml encoding="MathML-Content"><div>x</div></annotation-xml></math>)
                     )
                   end
    end

    test "allows font with an attribute that isn't literal in SVG" do
      assert build_markup("<svg><font color={@c}>x</font></svg>")
    end

    test "refuses font with a literal color attribute in SVG" do
      assert_error Hologram.TemplateSyntaxError,
                   "<font> can't be inside <svg>, since the browser's HTML parser ends the <svg> before it: " <>
                     "<svg> on line 1 and <font> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<svg><font color="red">x</font></svg>)) end
    end

    test "doesn't check a public comment's content" do
      assert build_markup("<table><!-- abc --></table>")
      assert build_markup("<p><!--<div></div>--></p>")
    end

    test "builds valid markup" do
      assert build_markup("""
             <!DOCTYPE html>
             <html>
               <head><title>abc</title></head>
               <body>
                 <table><tbody><tr><td><div>abc</div></td></tr></tbody></table>
                 <p><span>abc</span></p>
               </body>
             </html>
             """)
    end
  end

  describe "build_ast/2, attribute written twice" do
    test "refuses an element attribute written twice, with its location" do
      assert_error Hologram.TemplateSyntaxError,
                   "the class attribute is written twice on <div>: <div> on line 2 of lib/a.ex",
                   fn -> build_markup(~s(<p>\n<div class="a" id="b" class="c"></div></p>)) end
    end

    test "accepts element attribute names that differ only in the case of a non-ASCII letter" do
      assert build_markup(~s(<div data-É="a" data-é="b"></div>))
    end

    test "refuses an attribute written twice on a self-closing tag" do
      assert_error Hologram.TemplateSyntaxError,
                   "the src attribute is written twice on <img>: <img> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<img src="a" src={@b} />)) end
    end

    # A dynamic tag can name a component, whose props keep their case. When it renders an element,
    # the render refuses the wrongly spelled name.
    test "allows dynamic tag attributes that differ in case" do
      assert build_markup(~s(<{@tag} id="a" Id="b"></{@tag}>))
    end

    test "refuses a component prop written twice" do
      assert_error Hologram.TemplateSyntaxError,
                   "the label attribute is written twice on <MyComponent>: <MyComponent> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<MyComponent label="a" label="b" />)) end
    end

    test "allows component props that differ in case" do
      assert build_markup(~s(<MyComponent label="a" Label="b" />))
    end

    test "allows an event binding written twice" do
      assert build_markup(~s(<button $click="a" $click="b"></button>))
    end

    test "allows a spread next to a literal attribute with the same name" do
      assert build_markup(~s(<div class="a" ...{@attrs}></div>))
    end

    test "allows the same attribute on two tags" do
      assert build_markup(~s(<div class="a"><span class="b"></span></div>))
    end
  end

  describe "build_ast/2, name spelling" do
    test "refuses an upper-case HTML attribute name, with its location" do
      assert_error Hologram.TemplateSyntaxError,
                   "the CLASS attribute on <span> has to be written class: <span> on line 2 of lib/a.ex",
                   fn -> build_markup(~s(<div>\n<span CLASS="a"></span></div>)) end
    end

    test "refuses a mixed-case HTML attribute name" do
      assert_error Hologram.TemplateSyntaxError,
                   "the tabIndex attribute on <div> has to be written tabindex: <div> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<div tabIndex="0"></div>)) end
    end

    test "refuses a misspelled attribute name on a self-closing tag" do
      assert_error Hologram.TemplateSyntaxError,
                   "the SRC attribute on <img> has to be written src: <img> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<img SRC="a" />)) end
    end

    test "allows an SVG attribute name spelled with its case on an SVG element" do
      assert build_markup(~s(<div><svg viewBox="0 0 1 1"></svg></div>))
    end

    test "refuses an SVG attribute name in lower case on an SVG element" do
      assert_error Hologram.TemplateSyntaxError,
                   "the viewbox attribute on <svg> has to be written viewBox in SVG: <svg> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<div><svg viewbox="0 0 1 1"></svg></div>)) end
    end

    test "refuses an SVG attribute name spelled with its case on an HTML element" do
      assert_error Hologram.TemplateSyntaxError,
                   "the viewBox attribute on <a> has to be written viewbox outside SVG: <a> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<div><a viewBox="0 0 1 1"></a></div>)) end
    end

    test "refuses an SVG attribute name spelled with its case in a foreignObject" do
      assert_error Hologram.TemplateSyntaxError,
                   "the viewBox attribute on <a> has to be written viewbox outside SVG: <a> on line 1 of lib/a.ex",
                   fn ->
                     build_markup(
                       ~s(<div><svg><foreignObject><a viewBox="0 0 1 1"></a></foreignObject></svg></div>)
                     )
                   end
    end

    test "allows the MathML attribute name spelled with its case on a MathML element" do
      assert build_markup(~s(<div><math definitionURL="a"></math></div>))
    end

    test "refuses the MathML attribute name in lower case on a MathML element" do
      assert_error Hologram.TemplateSyntaxError,
                   "the definitionurl attribute on <math> has to be written definitionURL in MathML: <math> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<div><math definitionurl="a"></math></div>)) end
    end

    test "refuses the MathML attribute name spelled with its case on an HTML element" do
      assert_error Hologram.TemplateSyntaxError,
                   "the definitionURL attribute on <a> has to be written definitionurl outside MathML: <a> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<div><a definitionURL="a"></a></div>)) end
    end

    test "refuses an element tag name with upper-case letters" do
      assert_error Hologram.TemplateSyntaxError,
                   "<dIV> has to be written <div>: <dIV> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<dIV></dIV>)) end
    end

    test "refuses an SVG tag name in lower case inside svg" do
      assert_error Hologram.TemplateSyntaxError,
                   "<lineargradient> has to be written <linearGradient> in SVG: <lineargradient> on line 1 of lib/a.ex",
                   fn ->
                     build_markup(~s(<div><svg><lineargradient></lineargradient></svg></div>))
                   end
    end

    test "allows an SVG tag name spelled with its case inside svg" do
      assert build_markup(~s(<div><svg><linearGradient></linearGradient></svg></div>))
    end

    test "refuses an SVG tag name spelled with its case outside svg" do
      assert_error Hologram.TemplateSyntaxError,
                   "<linearGradient> has to be written <lineargradient> outside SVG: <linearGradient> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<div><linearGradient></linearGradient></div>)) end
    end

    test "allows either spelling of a namespace-dependent name where the template doesn't tell the namespace" do
      assert build_markup(~s(<path viewBox="0 0 1 1" />))
      assert build_markup(~s(<path viewbox="0 0 1 1" />))
      assert build_markup(~s(<linearGradient></linearGradient>))
      assert build_markup(~s(<lineargradient></lineargradient>))
    end

    test "allows either spelling of a namespace-dependent name in a component's content" do
      assert build_markup(~s(<div><MyComponent><path viewBox="0 0 1 1" /></MyComponent></div>))

      assert build_markup(
               ~s(<div><svg><MyComponent><path viewbox="0 0 1 1" /></MyComponent></svg></div>)
             )
    end

    test "refuses a name spelled wrong in every namespace where the template doesn't tell the namespace" do
      assert_error Hologram.TemplateSyntaxError,
                   "the tabIndex attribute on <path> has to be written tabindex: <path> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<path tabIndex="0" />)) end

      assert_error Hologram.TemplateSyntaxError,
                   "the VIEWBOX attribute on <path> has to be written viewBox in SVG and viewbox outside it: " <>
                     "<path> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<path VIEWBOX="0 0 1 1" />)) end

      assert_error Hologram.TemplateSyntaxError,
                   "<lINEARGRADIENT> has to be written <linearGradient> in SVG and <lineargradient> outside it: " <>
                     "<lINEARGRADIENT> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<lINEARGRADIENT></lINEARGRADIENT>)) end
    end

    test "takes an element whose start tag ends SVG content to be in HTML" do
      assert build_markup(~s(<a viewBox="0 0 1 1"></a>))

      assert_error Hologram.TemplateSyntaxError,
                   "the viewBox attribute on <div> has to be written viewbox outside SVG: <div> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<div viewBox="0 0 1 1"></div>)) end
    end

    test "leaves component props, dynamic tag attributes and event bindings alone" do
      assert build_markup(~s(<MyComponent tabIndex="a" viewBox="b" />))
      assert build_markup(~s(<{@tag} tabIndex="a"></{@tag}>))
      assert build_markup(~s(<div><button $click="a"></button></div>))
    end

    test "checks an element's attributes and children for the namespaces its name is spelled for" do
      assert_error Hologram.TemplateSyntaxError,
                   "the viewbox attribute on <linearGradient> has to be written viewBox in SVG: " <>
                     "<linearGradient> on line 1 of lib/a.ex",
                   fn -> build_markup(~s(<linearGradient viewbox="a"></linearGradient>)) end

      assert_error Hologram.TemplateSyntaxError,
                   "the viewbox attribute on <stop> has to be written viewBox in SVG: <stop> on line 1 of lib/a.ex",
                   fn ->
                     build_markup(~s(<linearGradient><stop viewbox="a" /></linearGradient>))
                   end
    end

    test "takes a font in SVG whose color only the render knows to be in SVG" do
      assert_error Hologram.TemplateSyntaxError,
                   "the viewbox attribute on <font> has to be written viewBox in SVG: <font> on line 1 of lib/a.ex",
                   fn ->
                     build_markup(~s(<div><svg><font color={@c} viewbox="a"></font></svg></div>))
                   end

      assert build_markup(~s(<div><svg><font color={@c} viewBox="a"></font></svg></div>))

      assert_error Hologram.TemplateSyntaxError,
                   "the viewbox attribute on <font> has to be written viewBox in SVG: <font> on line 1 of lib/a.ex",
                   fn ->
                     build_markup(~s(<div><svg><font ...{@attrs} viewbox="a"></font></svg></div>))
                   end

      assert_error Hologram.TemplateSyntaxError,
                   "the viewbox attribute on <a> has to be written viewBox in SVG: <a> on line 1 of lib/a.ex",
                   fn ->
                     build_markup(
                       ~s(<div><svg><font color={@c}><a viewbox="a"></a></font></svg></div>)
                     )
                   end

      assert_error Hologram.TemplateSyntaxError,
                   "<foreignobject> has to be written <foreignObject> in SVG: <foreignobject> on line 1 of lib/a.ex",
                   fn ->
                     build_markup(
                       ~s(<div><svg><font color={@c}><foreignobject><div></div></foreignobject></font></svg></div>)
                     )
                   end
    end

    test "takes a font in SVG with a literal color to be in HTML" do
      assert_error Hologram.TemplateSyntaxError,
                   "the viewBox attribute on <font> has to be written viewbox outside SVG: <font> on line 1 of lib/a.ex",
                   fn ->
                     build_markup(~s(<div><svg><font color="red" viewBox="a"></font></svg></div>))
                   end
    end
  end

  defp keys(ast) do
    ast
    |> inspect(limit: :infinity)
    |> then(&Regex.scan(~r/"\$key", \[text: "([a-z0-9]+:\d+)"\]/, &1))
    |> Enum.map(&List.last/1)
  end
end
