defmodule Hologram.Template.HTMLNormalizer do
  @moduledoc false

  # Where content sits, as the browser's parser sees it when it reads a start tag there:
  #
  #   :html           - HTML content, where <svg> and <math> open foreign content
  #   :svg            - SVG content
  #   :math           - MathML content
  #   :annotation_xml - MathML content of an annotation-xml element without an HTML encoding,
  #                     where <svg> opens SVG content
  #   :mathml_text    - content of a MathML text integration point (mi, mo, ...), read as HTML
  #                     except for <mglyph> and <malignmark>, which stay MathML
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#tree-construction-dispatcher
  @type context :: :annotation_xml | :html | :math | :mathml_text | :svg

  @type namespace :: :html | :math | :svg

  # The text of the comments a trusted HTML range is printed between. The client finds the range in
  # a server-rendered page by them, so content carrying a comment with the same text could end the
  # range early - such comments are dropped from the content.
  #
  # WARNING: must match TRUSTED_HTML_RANGE_START and TRUSTED_HTML_RANGE_END in the client (vdom.mjs).
  @range_start_marker "hologram-html"
  @range_end_marker "/hologram-html"

  # The parents whose content the browser's parser reads in an insertion mode of its own - a table
  # one, the column group one, or the template one - with the elements that put the parser in that
  # mode. Plain parsing reads in body mode, which drops <tr>, <td>, <col> and the like as misplaced.
  # Inside the real table structure the parser also adds the elements a table implies, as the
  # browser does - a <tbody> around rows put straight into a <table>, a <tr> around cells put
  # straight into a <tbody> - and the client's innerHTML adds the same ones.
  @mode_wrappers %{
    "colgroup" => ["table", "colgroup"],
    "table" => ["table"],
    "tbody" => ["table", "tbody"],
    "template" => ["template"],
    "tfoot" => ["table", "tfoot"],
    "thead" => ["table", "thead"],
    "tr" => ["table", "tbody", "tr"]
  }

  @mode_wrapped_parents Map.keys(@mode_wrappers)

  # The elements dropped from the content, wherever they are, because they would behave differently
  # on a first page than after a client update, which inserts content through innerHTML:
  #
  #   script    - runs when the browser parses the page, never through innerHTML
  #   plaintext - turns everything after it on the page into text
  #   noscript  - lexbor parses with scripting off, so its content is markup in the tree, while
  #               the browser reads it as raw text up to the first </noscript, so printed markup
  #               could end it early and let what follows out - a script included. It shows
  #               nothing to a browser running JavaScript anyway.
  #
  # WARNING: must match TRUSTED_HTML_DROPPED_ELEMENTS in the client (vdom.mjs), as must the
  # shadowroot* attributes removed in print_element/4, or a range the server printed wouldn't be the
  # range the client builds from the same HTML.
  @dropped_elements ~w(noscript plaintext script)

  # The characters the browser's parser reads as whitespace inside a tag and between tags. A carriage
  # return counts too, since the parser turns it into a line feed before reading.
  @whitespace_chars [?\t, ?\n, ?\f, ?\r, ?\s]

  # The characters that end a tag name, besides the end of the content.
  @tag_name_ends ["\t", "\n", "\f", "\r", " ", "/", ">"]

  # The HTML elements serialized without an end tag or content.
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#serializes-as-void
  @void_elements ~w(area base basefont bgsound br col embed frame hr img input keygen link meta param source track wbr)

  # The HTML elements whose text is serialized as it is, since the parser reads it without decoding
  # entities. plaintext is dropped before it gets here.
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#serialising-html-fragments
  @raw_text_elements ~w(iframe noembed noframes style xmp)

  # The HTML elements whose content loses a line feed right after the start tag when parsed.
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#parsing-main-inbody
  @leading_line_feed_elements ~w(listing pre textarea)

  # The SVG elements whose content the parser reads as HTML.
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#html-integration-point
  @svg_html_integration_points ~w(desc foreignObject title)

  # See: https://html.spec.whatwg.org/multipage/parsing.html#mathml-text-integration-point
  @mathml_text_integration_points ~w(mi mn mo ms mtext)

  # WARNING: must match Nesting.childrenContext() in the client (nesting.mjs).
  @doc """
  Returns the context the content of an element with the given tag name, attributes and namespace
  sits in (see `t:context/0`).

  ## Examples

      iex> children_context("foreignObject", [], :svg)
      :html

      iex> children_context("g", [], :svg)
      :svg
  """
  @spec children_context(String.t(), [{String.t(), String.t()}], namespace) :: context
  def children_context(tag_name, attrs, namespace)

  def children_context(_tag_name, _attrs, :html), do: :html

  def children_context(tag_name, _attrs, :svg) when tag_name in @svg_html_integration_points,
    do: :html

  def children_context(_tag_name, _attrs, :svg), do: :svg

  def children_context(tag_name, _attrs, :math) when tag_name in @mathml_text_integration_points,
    do: :mathml_text

  # The parser reads attribute names without regard to case, and takes the first of two with one name.
  def children_context("annotation-xml", attrs, :math) do
    encoding =
      attrs
      |> Enum.find_value("", fn {name, value} -> String.downcase(name) == "encoding" && value end)
      |> String.downcase()

    if encoding in ["text/html", "application/xhtml+xml"], do: :html, else: :annotation_xml
  end

  def children_context(_tag_name, _attrs, :math), do: :math

  # WARNING: must match Nesting.elementNamespace() in the client (nesting.mjs).
  @doc """
  Returns the namespace an element with the given tag name is in when it sits in the given context
  (see `t:context/0`).

  ## Examples

      iex> element_namespace("svg", :html)
      :svg

      iex> element_namespace("p", :svg)
      :svg
  """
  @spec element_namespace(String.t(), context) :: namespace
  def element_namespace(tag_name, context)

  def element_namespace("svg", context) when context in [:annotation_xml, :html, :mathml_text],
    do: :svg

  def element_namespace("math", context) when context in [:html, :mathml_text], do: :math

  def element_namespace(tag_name, :mathml_text) when tag_name in ["malignmark", "mglyph"],
    do: :math

  def element_namespace(_tag_name, context) when context in [:html, :mathml_text], do: :html

  def element_namespace(_tag_name, :svg), do: :svg

  def element_namespace(_tag_name, context) when context in [:annotation_xml, :math], do: :math

  @doc """
  Returns the given trusted HTML the way the browser's parser reads it when the client inserts it
  under a parent with the given tag name, in the given context (see `t:context/0`), so the markup
  around it on the page stays as the template wrote it: unclosed elements are closed and stray end
  tags dropped. Content that isn't valid where it's placed - a <div> inside a <p> - is refused
  when rendering (see `page_nodes/3`), and what the browser moves anyway when it parses the page
  the client reports at hydration.

  What would behave differently on a first page than after a client update is dropped or
  neutralized: script, plaintext and noscript elements (see `@dropped_elements`), and the
  shadowroot* attributes of template elements, which would attach a shadow root to the parent
  when the browser parses the page and are ignored by innerHTML. So are comments whose text is a
  range marker.

  ## Examples

      iex> normalize("<div><b>bold", "p", :html)
      "<div><b>bold</b></div>"

      iex> normalize("<tr><td>cell</td></tr>", "tbody", :html)
      "<tr><td>cell</td></tr>"

      iex> normalize("<tr><td>cell</td></tr>", "table", :html)
      "<tbody><tr><td>cell</td></tr></tbody>"

      iex> normalize("<p>text</p><script>alert(1)</script>", "div", :html)
      "<p>text</p>"
  """
  @spec normalize(String.t(), String.t() | nil, context) :: String.t()
  def normalize(html, parent_tag_name, context) do
    wrappers = wrappers(parent_tag_name, context)

    # Content the parser puts outside the wrappers sits in HTML content, see parse_in_wrappers/2.
    outer_context = if wrappers == [], do: context, else: :html

    html
    |> parse_in_wrappers(wrappers)
    |> print_unwrapped(wrappers, outer_context)
    |> IO.iodata_to_binary()
  end

  # WARNING: must match the nodes Vdom.parseTrustedHtml() returns in the client (vdom.mjs).
  @doc """
  Returns the nodes the given trusted HTML puts on the page under a parent with the given tag name,
  in the given context (see `t:context/0`), as `LazyHTML.to_tree/1` gives them: the tree
  `normalize/3` prints, with what it drops left out at every depth. The nodes the parser puts
  outside the wrappers the content is parsed in are siblings of the rest, as they are on the page.
  A template's content is its children.

  ## Examples

      iex> page_nodes("<tr><td>a</td></tr>", "table", :html)
      [{"tbody", [], [{"tr", [], [{"td", [], ["a"]}]}]}]

      iex> page_nodes("<g></g><p>a</p>", "svg", :svg)
      [{"g", [], []}, {"p", [], ["a"]}]
  """
  @spec page_nodes(String.t(), String.t() | nil, context) :: [LazyHTML.Tree.html_node()]
  def page_nodes(html, parent_tag_name, context) do
    wrappers = wrappers(parent_tag_name, context)
    {wrapper_tag_names, _contexts} = Enum.unzip(wrappers)

    html
    |> parse_in_wrappers(wrappers)
    |> unwrap(wrapper_tag_names)
    |> reject_dropped_nodes(context)
  end

  @doc """
  Returns the text of the comment a trusted HTML range ends with.
  """
  @spec range_end_marker() :: String.t()
  def range_end_marker, do: @range_end_marker

  @doc """
  Returns the text of the comment a trusted HTML range starts with.
  """
  @spec range_start_marker() :: String.t()
  def range_start_marker, do: @range_start_marker

  # Whether a node is left out of the printed content: an element in @dropped_elements, or a comment
  # carrying a range marker.
  defp dropped_node?({:comment, text}), do: text in [@range_start_marker, @range_end_marker]

  defp dropped_node?({tag_name, _attrs, _children}), do: tag_name in @dropped_elements

  defp dropped_node?(_text), do: false

  # Returns what follows the end of an end tag whose name has been read, following the tokenizer's
  # states after the tag name, so a > inside a quoted attribute value doesn't end it. Returns nil
  # when the content ends in the middle of the tag, which the parser then drops.
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#before-attribute-name-state
  defp end_tag_rest("", _state), do: nil

  defp end_tag_rest(<<?>, rest::binary>>, state) when not is_tuple(state), do: rest

  defp end_tag_rest(<<char, rest::binary>>, state),
    do: end_tag_rest(rest, next_end_tag_state(state, char))

  defp escape_attribute_value(value) do
    value
    |> String.replace("&", "&amp;")
    |> String.replace(" ", "&nbsp;")
    |> String.replace("\"", "&quot;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  defp escape_text(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace(" ", "&nbsp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  # The parser drops a line feed right after a pre, a textarea or a listing start tag, so content
  # that starts with one is printed with another in front of it, which the browser drops instead.
  defp leading_line_feed(tag_name, :html, [<<"\n", _rest::binary>> | _nodes])
       when tag_name in @leading_line_feed_elements,
       do: "\n"

  defp leading_line_feed(_tag_name, _namespace, _children), do: ""

  # A quoted attribute value is {:quoted, quote}. The states after a quoted value and after a / read
  # the next character as the state before an attribute name does.
  defp next_end_tag_state({:quoted, quote}, quote), do: :before_attribute_name

  defp next_end_tag_state({:quoted, _quote} = state, _char), do: state

  defp next_end_tag_state(:before_attribute_value, char) when char in @whitespace_chars,
    do: :before_attribute_value

  defp next_end_tag_state(:before_attribute_value, char) when char in [?", ?'],
    do: {:quoted, char}

  defp next_end_tag_state(:before_attribute_value, _char), do: :unquoted_attribute_value

  defp next_end_tag_state(:unquoted_attribute_value, char) when char in @whitespace_chars,
    do: :before_attribute_name

  defp next_end_tag_state(:unquoted_attribute_value, _char), do: :unquoted_attribute_value

  defp next_end_tag_state(:before_attribute_name, char)
       when char in @whitespace_chars or char == ?/,
       do: :before_attribute_name

  defp next_end_tag_state(:before_attribute_name, _char), do: :attribute_name

  # The rest are :attribute_name and :after_attribute_name.
  defp next_end_tag_state(_state, ?/), do: :before_attribute_name

  defp next_end_tag_state(_state, ?=), do: :before_attribute_value

  defp next_end_tag_state(_state, char) when char in @whitespace_chars, do: :after_attribute_name

  defp next_end_tag_state(_state, _char), do: :attribute_name

  # Content for a parent the browser reads in a mode of its own is parsed inside wrappers that put
  # the parser in that mode, each given with the context its content sits in. The parser can put
  # content outside a wrapper, and what it puts there is content too, printed in the context around
  # the wrapper: a stray end tag for a wrapper later in the content ends it early, so what follows
  # becomes its siblings, an HTML start tag such as <div> breaks out of an <svg> or a <math> wrapper
  # the same way, and what a table can't hold is moved before it. The end tags starting the content
  # are dealt with first, see split_leading_end_tags/4, after the line endings are normalized, as the
  # parser normalizes them before it reads any tag: a CR and an LF around a dropped end tag stay two
  # line breaks.
  defp parse_in_wrappers(html, wrappers) do
    {wrapper_tag_names, _contexts} = Enum.unzip(wrappers)

    {before_wrappers, html} =
      html
      |> normalize_line_endings()
      |> split_leading_end_tags(List.last(wrapper_tag_names))

    opening = Enum.map(wrapper_tag_names, &"<#{&1}>")

    closing =
      wrapper_tag_names
      |> Enum.reverse()
      |> Enum.map(&"</#{&1}>")

    [before_wrappers, opening, html, closing]
    |> IO.iodata_to_binary()
    |> parse()
  end

  defp normalize_line_endings(html) do
    if String.contains?(html, "\r") do
      html
      |> String.replace("\r\n", "\n")
      |> String.replace("\r", "\n")
    else
      html
    end
  end

  # Parses the given HTML in the body of a document, as the browser parses a page. Lexbor's fragment
  # parsing doesn't break out of foreign content - an HTML start tag such as <p> stays inside an
  # <svg> - while browsers do, in fragments as well as documents. The body takes the content even
  # where a document's head would: a <title> or a <meta> starting the content stays in it.
  defp parse(html) do
    tree =
      ("<!DOCTYPE html><body>" <> html)
      |> LazyHTML.from_document()
      |> LazyHTML.to_tree()

    # A comment after a closing </html> in the content is put after the html element, outside the
    # body, so it's lost.
    {"html", _attrs, html_children} = Enum.find(tree, &match?({"html", _attrs, _children}, &1))
    {"body", _attrs, body_children} = List.keyfind(html_children, "body", 0)

    body_children
  end

  defp print_attributes(attrs) do
    Enum.map(attrs, fn {name, value} ->
      [" ", name, "=\"", escape_attribute_value(value), "\""]
    end)
  end

  defp print_element(tag_name, attrs, children, context) do
    namespace = element_namespace(tag_name, context)

    attrs = reject_shadowroot_attrs(attrs, tag_name, namespace)
    start_tag = ["<", tag_name, print_attributes(attrs), ">"]

    # Dropped before the leading line feed check, which a dropped node in front of the text would
    # otherwise hide.
    children = Enum.reject(children, &dropped_node?/1)

    if namespace == :html and tag_name in @void_elements do
      start_tag
    else
      raw_text_parent = if namespace == :html, do: tag_name
      children_context = children_context(tag_name, attrs, namespace)

      [
        start_tag,
        leading_line_feed(tag_name, namespace, children),
        print_nodes(children, children_context, raw_text_parent),
        "</",
        tag_name,
        ">"
      ]
    end
  end

  # Serializes the nodes of a tree LazyHTML.to_tree/1 returns, following the HTML fragment
  # serialization algorithm. LazyHTML.from_tree/1 can't be used to print them back: it knows no
  # MathML and doesn't switch back to HTML inside SVG's integration points, so it would print HTML
  # with foreign rules and the other way round - a <style> in SVG unescaped, a <br> in a
  # <foreignObject> with an end tag.
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#serialising-html-fragments
  defp print_nodes(nodes, context, raw_text_parent) do
    nodes
    |> Enum.reject(&dropped_node?/1)
    |> Enum.map(fn
      {:comment, text} ->
        ["<!--", text, "-->"]

      {tag_name, attrs, children} ->
        print_element(tag_name, attrs, children, context)

      text when raw_text_parent in @raw_text_elements ->
        text

      text ->
        escape_text(text)
    end)
  end

  defp print_unwrapped(nodes, [], context), do: print_nodes(nodes, context, nil)

  # A wrapper is the first element with its tag name at its level: what the parser moves before a
  # table is never a table - a <table> the content opens in a table mode closes the open table
  # instead - and nothing is moved before any other wrapper.
  defp print_unwrapped(nodes, [{tag_name, inner_context} | inner_wrappers], context) do
    {preceding_nodes, [{^tag_name, _attrs, children} | following_nodes]} =
      Enum.split_while(nodes, &(not match?({^tag_name, _attrs, _children}, &1)))

    [
      print_nodes(preceding_nodes, context, nil),
      print_unwrapped(children, inner_wrappers, inner_context),
      print_nodes(following_nodes, context, nil)
    ]
  end

  # Also drops the shadowroot* attributes of template elements, as print_element/4 does.
  defp reject_dropped_nodes(nodes, context) do
    nodes
    |> Enum.reject(&dropped_node?/1)
    |> Enum.map(fn
      {tag_name, attrs, children} ->
        namespace = element_namespace(tag_name, context)
        children_context = children_context(tag_name, attrs, namespace)

        {tag_name, reject_shadowroot_attrs(attrs, tag_name, namespace),
         reject_dropped_nodes(children, children_context)}

      comment_or_text ->
        comment_or_text
    end)
  end

  defp reject_shadowroot_attrs(attrs, "template", :html) do
    Enum.reject(attrs, fn {name, _value} -> String.starts_with?(name, "shadowroot") end)
  end

  defp reject_shadowroot_attrs(attrs, _tag_name, _namespace), do: attrs

  # Returns what follows the first match of one of the given patterns, or nothing when none matches.
  defp rest_after(binary, patterns) do
    case :binary.match(binary, patterns) do
      {index, length} -> binary_part(binary, index + length, byte_size(binary) - index - length)
      :nomatch -> ""
    end
  end

  # The client's innerHTML parses content in the context of its parent, which the parser doesn't keep
  # among its open elements, so an end tag that comes before the content opens anything closes
  # nothing and is ignored, while inside the wrappers an end tag for a wrapper would end it and put
  # the rest of the content outside it. So the end tags starting the content are dropped, with only
  # whitespace, comments, bogus comments such as <?x>, doctypes and </> before them, which close
  # nothing either: </> is dropped too, the rest is kept. In SVG or MathML content a <![CDATA[
  # section is text and stops the dropping; elsewhere it's a bogus comment.
  #
  # A </p> or a </br> is the exception: the parser reads it as an element, an empty <p> or a <br>,
  # outside any table or SVG or MathML content, as the parser puts it outside the wrappers. It's
  # kept, with what comes before it, in front of the wrappers, and the end tags after it are dropped
  # too, since it leaves nothing open. The column group and the template insertion modes ignore it,
  # so in their wrappers it's dropped.
  #
  # Takes the tag name of the innermost wrapper, nil when there are none. Returns the HTML to put in
  # front of the wrappers and the content to put inside them.
  defp split_leading_end_tags(html, innermost_wrapper, before_wrappers \\ [], kept \\ [])

  defp split_leading_end_tags(<<char, rest::binary>>, innermost_wrapper, before_wrappers, kept)
       when char in @whitespace_chars do
    split_leading_end_tags(rest, innermost_wrapper, before_wrappers, [kept, char])
  end

  defp split_leading_end_tags(
         "<![CDATA[" <> _rest = html,
         innermost_wrapper,
         before_wrappers,
         kept
       )
       when innermost_wrapper in ["annotation-xml", "math", "svg"] do
    {IO.iodata_to_binary(before_wrappers), IO.iodata_to_binary([kept, html])}
  end

  # The parser ignores it.
  defp split_leading_end_tags("</>" <> rest, innermost_wrapper, before_wrappers, kept) do
    split_leading_end_tags(rest, innermost_wrapper, before_wrappers, kept)
  end

  defp split_leading_end_tags(
         <<"</", first_char, _rest::binary>> = html,
         innermost_wrapper,
         before_wrappers,
         kept
       )
       when first_char in ?a..?z or first_char in ?A..?Z do
    <<"</", after_slash::binary>> = html

    {raw_tag_name, after_tag_name} =
      case :binary.match(after_slash, @tag_name_ends) do
        {index, _length} -> :erlang.split_binary(after_slash, index)
        :nomatch -> {after_slash, ""}
      end

    tag_name = String.downcase(raw_tag_name, :ascii)

    case end_tag_rest(after_tag_name, :before_attribute_name) do
      nil ->
        split_leading_end_tags("", innermost_wrapper, before_wrappers, kept)

      rest when tag_name in ["br", "p"] and innermost_wrapper not in ["colgroup", "template"] ->
        before_wrappers = [before_wrappers, kept, "</", tag_name, ">"]
        split_leading_end_tags(rest, innermost_wrapper, before_wrappers, [])

      rest ->
        split_leading_end_tags(rest, innermost_wrapper, before_wrappers, kept)
    end
  end

  # A comment, a bogus comment such as <?x> or </ x>, or a doctype.
  defp split_leading_end_tags(
         <<"<", char, _rest::binary>> = html,
         innermost_wrapper,
         before_wrappers,
         kept
       )
       when char in [?!, ?/, ??] do
    rest =
      case html do
        "<!-->" <> rest -> rest
        "<!--->" <> rest -> rest
        "<!--" <> rest -> rest_after(rest, ["-->", "--!>"])
        <<_lt, _char, rest::binary>> -> rest_after(rest, [">"])
      end

    token = binary_part(html, 0, byte_size(html) - byte_size(rest))

    split_leading_end_tags(rest, innermost_wrapper, before_wrappers, [kept, token])
  end

  defp split_leading_end_tags(html, _innermost_wrapper, before_wrappers, kept) do
    {IO.iodata_to_binary(before_wrappers), IO.iodata_to_binary([kept, html])}
  end

  # The nodes of a parsed tree inside the given wrappers, outermost first, with the nodes around
  # each wrapper at its level. A wrapper is the first element with its tag name at its level, as in
  # print_unwrapped/3.
  defp unwrap(nodes, []), do: nodes

  defp unwrap(nodes, [tag_name | inner_tag_names]) do
    {preceding_nodes, [{^tag_name, _attrs, children} | following_nodes]} =
      Enum.split_while(nodes, &(not match?({^tag_name, _attrs, _children}, &1)))

    preceding_nodes ++ unwrap(children, inner_tag_names) ++ following_nodes
  end

  # The wrappers content for a parent with the given tag name, in the given context, is parsed in,
  # each with the context its content sits in. See parse_in_wrappers/2.
  defp wrappers(parent_tag_name, context)
       when context in [:html, :mathml_text] and parent_tag_name in @mode_wrapped_parents do
    Enum.map(@mode_wrappers[parent_tag_name], &{&1, context})
  end

  defp wrappers(_parent_tag_name, context) when context in [:html, :mathml_text], do: []

  defp wrappers(_parent_tag_name, :svg), do: [{"svg", :svg}]

  defp wrappers(_parent_tag_name, :math), do: [{"math", :math}]

  defp wrappers(_parent_tag_name, :annotation_xml),
    do: [{"math", :math}, {"annotation-xml", :annotation_xml}]
end
