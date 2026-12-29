defmodule Hologram.Template.DOM do
  @moduledoc false

  alias Hologram.Commons.StringUtils
  alias Hologram.Compiler.AST
  alias Hologram.Identifier
  alias Hologram.Template.DataTransfer
  alias Hologram.Template.EventModifiers
  alias Hologram.Template.Helpers
  alias Hologram.Template.HTMLNormalizer
  alias Hologram.Template.Nesting
  alias Hologram.Template.Parser
  alias Hologram.TemplateSyntaxError

  # The refs that name the window and the document, which a template can't give an element.
  @built_in_refs [:window, :document]

  # The contexts a tag can sit in, see Hologram.Template.HTMLNormalizer.t:context/0.
  @contexts [:annotation_xml, :html, :math, :mathml_text, :svg]

  # The tags that look like elements but render no element of their own here: <window> and
  # <document> render nothing, <slot> renders content another template places, and <hologram-fill>
  # is printed as whatever HTML fills it.
  @html_nesting_unknown_tags ["document", "hologram-fill", "slot", "window"]

  # The HTML elements whose content loses a line feed right after the start tag when the HTML parser
  # reads it.
  @leading_line_feed_tags ["listing", "pre", "textarea"]

  # The namespaces an element can be in.
  @namespaces [:html, :math, :svg]

  # The attributes a nesting rule reads: an input's type, and a font's color, face and size.
  @nesting_attribute_names ["color", "face", "size", "type"]

  # The elements whose text the HTML parser reads as it is written, without decoding entities in it,
  # unless they are SVG or MathML elements.
  @raw_text_tags ["script", "style"]

  @ref_expectation "$ref takes an identifier, like :search or {:message, 42}"

  # Tags a key would name nothing new. "document" and "window" render no node at all, and "slot"
  # renders whatever is put in its place. The three page-level elements are each the only one of
  # their kind, so a key cannot tell them from a sibling - and the patch reaches them by name
  # rather than through an ordinary children diff, which a key would make it refuse: the root is
  # rebuilt into a document that allows only one element, and head and body would be thrown away
  # and rebuilt on every navigation, taking the stylesheets and the scroll position with them.
  @unkeyable_tags ["body", "document", "head", "html", "slot", "window"]

  # The variable a loop's generator binds the whole item to, so that the renderers can key the item
  # by its :id however the generator's pattern takes it apart. Not underscore-prefixed, since the
  # transpiler turns such a name into a wildcard that binds nothing.
  @loop_item_var :holo_loop_item

  # The prop tuples with a third element hold what Hologram.Template.PropReads records.
  @type attribute ::
          {String.t(), t}
          | {String.t(), t, prop_reads}
          | {:spread, {any}}
          | {:spread, {any}, prop_reads}

  # 'dom_node' name used instead of 'node" because type node/0 is a built-in type and it cannot be redefined.
  @type dom_node ::
          {:component, module, list(attribute), t}
          | {:dynamic_tag, {any}, list(attribute), t}
          | {:element, String.t(), list(attribute), t}
          | {:expression, {any}}
          | {:loop_item, {any} | nil, t}
          | {:page, module, list(attribute), []}
          | {:public_comment, t}
          | {:text, String.t()}

  @type prop_reads :: :all | list(atom)

  @type t :: dom_node | list(dom_node())

  @doc """
  Builds DOM AST from the given parsed tags.

  ## Options

    * `:lines` - the file line each tag starts on, in a list parallel to the tags
    * `:source` - where the template is written, a map with the `:file` and the `:module` (or
      nil), which, given with `:lines`, lets an error about a tag name the file and the line it's
      on. Errors name no location when either option is missing

  ## Examples

      iex> tags = [{:start_tag, {"div", []}}, {:text, "abc"}, {:end_tag, "div"}]
      iex> build_ast(tags)
      [{:{}, [line: 1], [:element, "div", [{"$key", [text: "kqd760:0"]}], [text: "abc"]]}]
  """
  @spec build_ast(list(Parser.parsed_tag()), keyword) :: AST.t()
  def build_ast(tags, opts \\ []) do
    lines = Keyword.get(opts, :lines, Enum.map(tags, fn _tag -> nil end))
    source = opts[:source]

    # The code below is built from fragments that pair up only when the tags do, so tags that don't
    # are refused here, with a message about the template rather than about the generated code.
    validate_nesting(tags, lines, source)

    validate_name_spellings(tags, lines, source)

    validate_unique_attributes(tags, lines, source)

    validate_html_nesting(tags, lines, source)

    # The keys name places in this template, so they are built from the hash of the template as
    # written, before any of them has been added to it.
    hash = template_hash(tags)

    {code, _last_tag_type} =
      tags
      |> add_slot_keys(hash)
      |> mark_raw_text()
      |> Enum.reduce({"", nil}, fn tag, {code_acc, last_tag_type} ->
        current_tag_type = if is_tuple(tag), do: elem(tag, 0), else: tag

        # :skip items are fully elided, as if they did not appear
        case render_code(tag) do
          :skip ->
            {code_acc, last_tag_type}

          current_tag_code ->
            {append_code(code_acc, current_tag_code, last_tag_type), current_tag_type}
        end
      end)

    "[#{code}]"
    |> AST.for_code()
    |> substitute_module_attributes()
  end

  @doc """
  Names the template a key belongs to.

  Distinguishes a key from another template's, since slot content is spliced into the surrounding
  template's children and bare indexes would collide there. Derived from the tags rather than the
  module name so that it stays stable across renames and needs no caller context. Two byte-identical
  templates share a hash, which leaves their keys to be told apart by their position among siblings,
  the same way a loop's repeats are.

  `:erlang.phash2/2` is documented to return the same value for a given term regardless of machine
  architecture and ERTS version, which is what lets tests assert key text verbatim.
  """
  @spec template_hash(list(Parser.parsed_tag())) :: String.t()
  def template_hash(tags) do
    tags
    |> normalize_newlines()
    |> :erlang.phash2(4_294_967_296)
    |> Integer.to_string(36)
    |> String.downcase()
  end

  # The key trails the attributes the template author wrote, so that reading a tag reads what was
  # written first, and appending is the point rather than an oversight. A $key the author wrote
  # follows the key of the place inside the same attribute, where the renderers read it.
  defp add_slot_key(attributes, hash, index, author_key_parts) do
    # credo:disable-for-next-line Credo.Check.Refactor.AppendSingleItem
    attributes ++ [slot_key_attribute(hash, index, author_key_parts)]
  end

  # Gives every element the key of the place it holds in this template, counted in source order.
  #
  # A key is what lets the diff pair an element with itself across renders whatever happens around
  # it: a block that starts rendering an extra node shifts its siblings' positions but not their
  # keys, so the sibling is still matched with itself rather than with the block's content.
  #
  # Counted per template rather than globally, and prefixed with the template's hash, because slot
  # content is spliced into a children list belonging to another template, where bare counters
  # would collide.
  #
  # Only elements are keyed for their place. A component has no node of its own - it renders the
  # nodes of its own template, which carry their own keys - and the tags that produce no node at all
  # have nothing to key.
  #
  # A $key the template author writes keys a loop item's tag by the item's identity instead of its
  # position, so it goes only on a tag that renders straight into the loop's children list: one
  # whose nearest enclosing tag or block, past any if blocks, is the for block. On an element it
  # joins the key of the element's place, and on a component it stays as a prop the renderers read
  # to key every node the component renders.
  defp add_slot_keys(tags, hash) do
    {keyed_tags, _acc} = Enum.map_reduce(tags, {0, []}, &inject_slot_key(&1, &2, hash))

    keyed_tags
  end

  defp append_code(code_acc, code, last_tag_type)
       when last_tag_type in [
              :block_end,
              :doctype,
              :end_tag,
              :expression,
              :public_comment_end,
              :raw_text,
              :self_closing_tag,
              :text
            ] do
    code_acc <> ", " <> code
  end

  defp append_code(code_acc, code, _last_tag_type) do
    code_acc <> code
  end

  # Takes the open tags as mark_raw_text/2 keeps them, and returns them with content written in the
  # innermost one, so that a line break after that content stays.
  defp add_content([{:line_start, context} | rest]), do: [{:markup, context} | rest]

  defp add_content(open_tags), do: open_tags

  # Checks the tag against the open elements, and returns the open elements its next tag sits in.
  #
  # The stack holds the open tags, innermost first: an element as the ancestor Nesting takes, with
  # the line it starts on, a component, dynamic tag or tag in @html_nesting_unknown_tags as
  # {:unknown, context}, and a public comment, an element whose children sit in a context only the
  # render knows, or a component or dynamic tag in SVG or MathML, as :unchecked. Blocks leave no
  # entry: the tags in an {%if} branch, an {%else} branch or a loop are closed inside it, so each
  # branch starts from the elements the block sits in, as do the tags after the block.
  defp check_html_nesting({{:start_tag, {tag_name, attributes}}, line}, stack, source) do
    [html_nesting_entry(tag_name, attributes, line, stack, source) | stack]
  end

  defp check_html_nesting({{:self_closing_tag, {tag_name, attributes}}, line}, stack, source) do
    html_nesting_entry(tag_name, attributes, line, stack, source)

    stack
  end

  defp check_html_nesting({{:end_tag, _tag_name}, _line}, [_entry | rest], _source), do: rest

  defp check_html_nesting({:public_comment_start, line}, stack, source) do
    with {:ok, ancestors} <- known_nesting_ancestors(stack),
         {:error, index, explanation} <- Nesting.check_comment(ancestors) do
      parent = Enum.at(ancestors, index)

      raise_syntax_error(
        "an HTML comment can't be inside <#{parent.tag}>, since the browser's HTML parser #{explanation}",
        [{"<#{parent.tag}>", parent.line}, {"HTML comment", line}],
        source
      )
    end

    [:unchecked | stack]
  end

  defp check_html_nesting({:public_comment_end, _line}, [_entry | rest], _source), do: rest

  defp check_html_nesting({{:text, text}, line}, stack, source) do
    # The browser reads whitespace written as entities as whitespace, which it keeps where only
    # whitespace is kept.
    decoded_text = HtmlEntities.decode(text)

    with {:ok, ancestors} <- known_nesting_ancestors(stack),
         {:error, index, explanation} <- Nesting.check_text(decoded_text, ancestors) do
      parent = Enum.at(ancestors, index)

      raise_syntax_error(
        "text can't be directly inside <#{parent.tag}>, since the browser's HTML parser #{explanation}",
        [{"<#{parent.tag}>", parent.line}, {"text", line}],
        source
      )
    end

    stack
  end

  defp check_html_nesting(_tag_with_line, stack, _source), do: stack

  # Checks the spelling of the tag's name and attribute names, and returns the stack its next tag
  # sits in.
  #
  # The stack holds, innermost first, for each open tag the contexts its children can sit in. A
  # template's own content, a component's content and a dynamic tag's content can sit in any
  # context: they go where another template, or the render, puts them.
  defp check_name_spellings(
         {{:start_tag, {tag_name, attributes}}, line},
         [contexts | _rest] = stack,
         source
       ) do
    [check_tag_spellings(tag_name, attributes, line, contexts, source) | stack]
  end

  defp check_name_spellings(
         {{:self_closing_tag, {tag_name, attributes}}, line},
         [contexts | _rest] = stack,
         source
       ) do
    check_tag_spellings(tag_name, attributes, line, contexts, source)

    stack
  end

  defp check_name_spellings({{:end_tag, _tag_name}, _line}, [_contexts | rest], _source),
    do: rest

  defp check_name_spellings(_tag_with_line, stack, _source), do: stack

  # Checks the spelling of an element opened in one of the given contexts, and returns the contexts
  # its children can sit in. A component's props and a dynamic tag's attributes are left alone,
  # since a dynamic tag can name a component.
  defp check_tag_spellings(tag_name, attributes, line, contexts, source) do
    if is_binary(tag_name) and Helpers.tag_type(tag_name) == :element do
      namespaces = spelling_namespaces(tag_name, attributes, contexts)

      validate_tag_name_spelling(tag_name, namespaces, line, source)

      # The element can only be in a namespace its name is spelled for, since the render refuses it
      # in any other, so its attributes and children are checked for those.
      namespaces = Enum.filter(namespaces, &(Helpers.tag_name_spelling(tag_name, &1) == tag_name))

      Enum.each(attributes, fn
        {"$" <> _rest, _value_parts} ->
          :ok

        {name, _value_parts} when is_binary(name) ->
          validate_attribute_name_spelling(name, tag_name, namespaces, line, source)

        _spread ->
          :ok
      end)

      spelling_children_contexts(tag_name, attributes, namespaces)
    else
      @contexts
    end
  end

  # Whether the name is spelled the way the browser's HTML parser spells it in one of the given
  # namespaces, or else how it has to be written, each spelling formatted with the given function.
  defp check_spelling(name, namespaces, spell, format) do
    spellings = Enum.map(namespaces, &{&1, spell.(name, &1)})

    if Enum.any?(spellings, fn {_namespace, spelling} -> spelling == name end) do
      :ok
    else
      {:error, describe_spellings(name, spellings, spell, format)}
    end
  end

  # Closes the innermost open entry with the given closer, or refuses the closer when it can't.
  # Each stack item is an entry with the line it was opened on.
  defp close_entry([], closer, closer_line, source) do
    raise_syntax_error(
      "#{describe_closer(closer)} has no matching #{describe_opener(closer)}",
      [{describe_closer(closer), closer_line}],
      source
    )
  end

  defp close_entry([{top, top_line} | rest], closer, closer_line, source) do
    if matches_closer?(top, closer) do
      reopen_entry(rest, closer, top_line)
    else
      match =
        Enum.find_value(rest, fn {entry, _line} -> matches_closer?(entry, closer) && entry end)

      refuse_closer({top, top_line}, match, {closer, closer_line}, source)
    end
  end

  # Whether the quoted expression is plain data: atoms, numbers, negative numbers, strings, and
  # lists, tuples and maps of them. A struct is left out, since building it needs its module, which
  # only the template's aliases may name, and so is a module name, for the same reason.
  defp data_literal?(ast) when is_atom(ast) or is_number(ast) or is_binary(ast), do: true

  defp data_literal?(ast) when is_list(ast), do: Enum.all?(ast, &data_literal?/1)

  defp data_literal?({:-, _meta, [number]}) when is_number(number), do: true

  defp data_literal?({left, right}), do: data_literal?(left) and data_literal?(right)

  defp data_literal?({:{}, _meta, elements}), do: data_literal?(elements)

  defp data_literal?({:%{}, _meta, pairs}), do: data_literal?(pairs)

  defp data_literal?(_ast), do: false

  # Whether the attribute is a $data_transfer, with modifiers or without.
  defp data_transfer_attribute?({name, _value_parts}) when is_binary(name) do
    match?({"$data_transfer", _modifiers}, decompose_event_attribute_name(name))
  end

  defp data_transfer_attribute?(_spread), do: false

  defp data_transfer_entry({key, value_ast}) do
    if data_literal?(value_ast) do
      {key, literal_value(value_ast)}
    else
      {key, %DataTransfer.Unknown{}}
    end
  end

  # The value a $data_transfer expression gives, read off its source as far as the source tells it:
  # {:ok, value}, with %DataTransfer.Unknown{} in place of each value of a keyword list or map that
  # only the render knows, like an assign. :unknown when the source doesn't tell even the shape. The
  # braces holding one value give that value, and holding none or several give the tuple, as the
  # renderers read them.
  defp data_transfer_literal(expr_str) do
    case expr_str
         |> normalize_implicit_keyword_list()
         |> Code.string_to_quoted(emit_warnings: false) do
      {:ok, {:{}, _meta, [value_ast]}} -> data_transfer_term(value_ast)
      {:ok, tuple_ast} -> data_transfer_term(tuple_ast)
      {:error, _reason} -> :unknown
    end
  end

  defp data_transfer_pairs?(ast) when is_list(ast) do
    Enum.all?(ast, &match?({key, _value_ast} when is_atom(key), &1))
  end

  defp data_transfer_pairs?(_ast), do: false

  # A map is built entry by entry, before the literal case, so a repeated key keeps the last value
  # the way the map does when it renders, without evaluating the map.
  defp data_transfer_term(ast) do
    cond do
      match?({:%{}, _meta, _pairs}, ast) and data_transfer_pairs?(elem(ast, 2)) ->
        entries =
          ast
          |> elem(2)
          |> Map.new(&data_transfer_entry/1)

        {:ok, entries}

      data_literal?(ast) ->
        {:ok, literal_value(ast)}

      data_transfer_pairs?(ast) ->
        {:ok, Enum.map(ast, &data_transfer_entry/1)}

      true ->
        :unknown
    end
  end

  # Splits a "$"-prefixed event attribute name on "." into the bare name and its
  # raw modifier segments. Names without "$" (or without ".") carry no modifiers.
  defp decompose_event_attribute_name("$" <> _rest = name) do
    case String.split(name, ".") do
      [base_name] -> {base_name, []}
      [base_name | modifiers] -> {base_name, modifiers}
    end
  end

  defp decompose_event_attribute_name(name), do: {name, []}

  defp describe_closer({:block_end, block_name}), do: "{/#{block_name}}"

  defp describe_closer({:block_start, "else"}), do: "{%else}"

  defp describe_closer({:end_tag, tag_name}), do: "</#{tag_name_source(tag_name)}>"

  defp describe_closer(:public_comment_end), do: "-->"

  # How a name has to be written in the namespaces of the given spellings. Only SVG and MathML give
  # a name its case back, so there are two spellings at most, and one is all lower case. When that
  # one is the only one, and the name has another spelling in a namespace the element isn't in, the
  # text says so.
  defp describe_spellings(name, spellings, spell, format) do
    downcased = String.downcase(name, :ascii)

    case Enum.split_with(spellings, fn {_namespace, spelling} -> spelling == downcased end) do
      {_downcased_spellings, []} ->
        hint =
          Enum.find_value([:svg, :math], "", fn namespace ->
            spell.(name, namespace) != downcased && " outside #{namespace_label(namespace)}"
          end)

        format.(downcased) <> hint

      {[], [{namespace, spelling} | _rest]} ->
        "#{format.(spelling)} in #{namespace_label(namespace)}"

      {_downcased_spellings, [{namespace, spelling} | _rest]} ->
        "#{format.(spelling)} in #{namespace_label(namespace)} and #{format.(downcased)} outside it"
    end
  end

  # An {%if} block that has reached its {%else} is still the {%if} block to the person who wrote it.
  defp describe_entry({:block, "else"}), do: "the {%if} block"

  defp describe_entry({:block, block_name}), do: "the {%#{block_name}} block"

  defp describe_entry(:public_comment), do: "the public comment"

  defp describe_entry({:tag, tag_name}), do: "the <#{tag_name_source(tag_name)}> tag"

  defp describe_entry_closer({:block, "else"}), do: "{/if}"

  defp describe_entry_closer({:block, block_name}), do: "{/#{block_name}}"

  defp describe_entry_closer(:public_comment), do: "-->"

  defp describe_entry_closer({:tag, tag_name}), do: "</#{tag_name_source(tag_name)}>"

  # How a location names the tag that opened the entry. An {%if} block that has reached its
  # {%else} is located at its {%if}, which is what describe_entry/1 calls it.
  defp describe_entry_opener({:block, "else"}), do: "{%if}"

  defp describe_entry_opener({:block, block_name}), do: "{%#{block_name}}"

  defp describe_entry_opener(:public_comment), do: "<!--"

  defp describe_entry_opener({:tag, tag_name}), do: "<#{tag_name_source(tag_name)}>"

  defp describe_opener({:block_end, block_name}), do: "{%#{block_name}}"

  defp describe_opener({:end_tag, tag_name}), do: "<#{tag_name_source(tag_name)}>"

  defp describe_opener(:public_comment_end), do: "<!--"

  # Whether the attribute is a $drop binding, with modifiers or without.
  defp drop_attribute?({name, _value_parts}) when is_binary(name) do
    match?({"$drop", _modifiers}, decompose_event_attribute_name(name))
  end

  defp drop_attribute?(_spread), do: false

  # The namespace of an element opened in the given context, and the context its children sit in.
  defp element_contexts(tag_name, attributes, context) do
    namespace = HTMLNormalizer.element_namespace(tag_name, context)

    children_context =
      HTMLNormalizer.children_context(tag_name, literal_attributes(attributes), namespace)

    {namespace, children_context}
  end

  # Drops the line break the HTML parser drops at the start of a pre, a textarea or a listing, and
  # returns the tags for the rest of the text. The parser turns "\r\n" and "\r" into a line feed
  # first, but only as written, so of the entities only an encoded line feed is dropped.
  #
  # A dropped newline leaves a :line_break tag, so that the lines of the generated code still follow
  # the template's.
  defp drop_leading_line_break("\r\n" <> rest), do: [:line_break | text_tags(:text, rest)]

  defp drop_leading_line_break("\n" <> rest), do: [:line_break | text_tags(:text, rest)]

  defp drop_leading_line_break("\r" <> rest), do: text_tags(:text, rest)

  defp drop_leading_line_break(text) do
    case HtmlEntities.decode(text) do
      "\n" <> decoded_rest -> text_tags(:raw_text, decoded_rest)
      _decoded_text -> [{:text, text}]
    end
  end

  # Escapes the text for a double-quoted string in the generated code, so that the string's value is
  # the text exactly. Besides the characters that mean something in such a string, those are the line
  # break and bidirectional formatting characters Elixir refuses in one unless they are escaped. A
  # newline stays as it is, so that the lines of the generated code follow the template's.
  defp escape_string_content(text) do
    text
    |> String.replace(["\\", "\"", "\#{"], &"\\#{&1}")
    |> String.replace(
      ~r/[\x{B}\x{C}\x{D}\x{85}\x{2028}\x{2029}\x{202A}-\x{202E}\x{2066}-\x{2069}]/u,
      fn <<code_point::utf8>> -> "\\u{#{Integer.to_string(code_point, 16)}}" end
    )
  end

  # The content goes between a block's keyword and its do. Comments at the start are removed, because
  # the keyword can't be followed by a newline. The newlines at the end stay, because one of them may
  # end a comment, which would take in the do otherwise. The space before them keeps "? " the space
  # character, which would be the newline character otherwise.
  defp extract_block_expression_content(expr_str) do
    # No + on the \s: nested repeats backtrack exponentially.
    content =
      expr_str
      |> strip_expression_braces()
      |> String.replace(~r/\A(?:\s|#[^\n]*\n)+/u, "")

    trimmed_content = String.trim_trailing(content)

    newlines =
      content
      |> String.replace_prefix(trimmed_content, "")
      |> String.replace(~r/[^\n]/u, "")

    if newlines == "", do: trimmed_content, else: "#{trimmed_content} #{newlines}"
  end

  defp extract_expression_content(expr_str) do
    expr_str
    |> strip_expression_braces()
    |> String.trim()
  end

  # The generator's pattern is matched against the item as before, and the item is bound whole
  # beside it. A guard stays outside the match, where the generator's syntax puts it.
  defp bind_loop_item({:<-, meta, [{:when, when_meta, [pattern, guard]}, enum]}) do
    {:<-, meta, [{:when, when_meta, [bind_loop_item_pattern(pattern), guard]}, enum]}
  end

  defp bind_loop_item({:<-, meta, [pattern, enum]}) do
    {:<-, meta, [bind_loop_item_pattern(pattern), enum]}
  end

  defp bind_loop_item(qualifier), do: qualifier

  defp bind_loop_item_pattern(pattern) do
    {:=, [], [pattern, {@loop_item_var, [], nil}]}
  end

  # The context the children of the innermost open tag sit in. A component's or dynamic tag's
  # content is taken to sit where the tag does, as in open_tag/3, and so is an unchecked entry's,
  # whose content isn't checked anyway.
  defp html_nesting_context(stack) do
    Enum.find_value(stack, :html, fn
      %{context: context} -> context
      {:unknown, context} -> context
      :unchecked -> nil
    end)
  end

  # Checks the element against the open elements, and returns the entry it opens for its children.
  defp html_nesting_entry(tag_name, attributes, line, stack, source) do
    context = html_nesting_context(stack)

    with true <- is_binary(tag_name) and Helpers.tag_type(tag_name) == :element,
         true <- tag_name not in @html_nesting_unknown_tags,
         {namespace, children_context} <- element_contexts(tag_name, attributes, context) do
      entry = %{
        tag: tag_name,
        namespace: namespace,
        context: children_context,
        line: line
      }

      checked_html_nesting_entry(entry, attributes, stack, source)
    else
      _unknown -> unknown_html_nesting_entry(context)
    end
  end

  # A component or dynamic tag in SVG or MathML, a MathML text point included, may put its content in
  # a foreignObject or another element that switches it to HTML, so the content is left to the
  # render, which knows.
  defp unknown_html_nesting_entry(context)
       when context in [:annotation_xml, :math, :mathml_text, :svg],
       do: :unchecked

  defp unknown_html_nesting_entry(context), do: {:unknown, context}

  defp checked_html_nesting_entry(entry, attributes, stack, source) do
    case known_nesting_ancestors(stack) do
      {:ok, ancestors} ->
        entry = Nesting.put_scopes(entry, ancestors)
        validate_element_nesting(entry, attributes, ancestors, source)
        if unknown_children_context?(entry, attributes), do: :unchecked, else: entry

      :skip ->
        validate_nested_noscript(entry, attributes, stack, source)
        :unchecked
    end
  end

  # The accumulator holds the index of the next keyed element and the stack of tags and blocks open
  # around the current tag, innermost first.
  defp inject_slot_key({tag_type, {tag_name, attributes}}, {index, contexts}, hash)
       when tag_type in [:start_tag, :self_closing_tag] do
    {author_key_parts, other_attributes} = take_author_key(attributes)

    if author_key_parts do
      validate_author_key(tag_name, attributes, contexts)
    end

    {keyed_attributes, next_index} =
      if keyable_tag?(tag_name) do
        {add_slot_key(other_attributes, hash, index, author_key_parts || []), index + 1}
      else
        {attributes, index}
      end

    next_contexts = if tag_type == :start_tag, do: [:tag | contexts], else: contexts

    {{tag_type, {tag_name, keyed_attributes}}, {next_index, next_contexts}}
  end

  defp inject_slot_key({:block_start, {"for", _expr_str}} = tag, {index, contexts}, _hash) do
    {tag, {index, [:for | contexts]}}
  end

  defp inject_slot_key({:block_start, {"if", _expr_str}} = tag, {index, contexts}, _hash) do
    {tag, {index, [:if | contexts]}}
  end

  defp inject_slot_key({:block_start, "raw"} = tag, {index, contexts}, _hash) do
    {tag, {index, [:raw | contexts]}}
  end

  defp inject_slot_key(:public_comment_start = tag, {index, contexts}, _hash) do
    {tag, {index, [:comment | contexts]}}
  end

  defp inject_slot_key(tag, {index, contexts}, _hash)
       when tag == :public_comment_end or elem(tag, 0) in [:end_tag, :block_end] do
    {tag, {index, Enum.drop(contexts, 1)}}
  end

  defp inject_slot_key(tag, acc, _hash), do: {tag, acc}

  # A dynamic tag is keyed too: it renders an element whenever its expression names one. When it
  # names a component instead, the key of its place is dropped with the rest of the props the
  # component doesn't declare, and a $key the template author wrote keys the component's nodes.
  defp keyable_tag?({:expression, _templ_expr}), do: true

  defp keyable_tag?(tag_name) do
    Helpers.tag_type(tag_name) == :element and tag_name not in @unkeyable_tags
  end

  # The loop's qualifiers with its one generator binding the whole item, printed back as source, or
  # :error when the loop has no single list generator to take the item from. A trailing keyword
  # list of options prints as a list, which parses to the same AST.
  #
  # The uniq option compares what each iteration renders, so it gets no item either: binding the
  # item into every iteration would make two that render the same nodes count as different.
  defp keyed_for_qualifiers(content) do
    with {:ok, {:for, _meta, args}} <- Code.string_to_quoted("for #{content} do nil end"),
         {qualifiers, [[do: nil]]} <- Enum.split(args, -1),
         [{:<-, _meta, _args}] <- Enum.filter(qualifiers, &generator?/1),
         false <- Enum.any?(qualifiers, &uniq_option?/1) do
      {:ok, Enum.map_join(qualifiers, ", ", &Macro.to_string(bind_loop_item(&1)))}
    else
      _no_single_list_generator -> :error
    end
  end

  # A list generator, or a bitstring generator: the last part of a binary in qualifier position that
  # holds a <-, as the transformer reads it.
  defp generator?({:<-, _meta, _args}), do: true

  defp generator?({:<<>>, _meta, parts}) when is_list(parts) do
    match?({:<-, _meta, _args}, List.last(parts))
  end

  defp generator?(_qualifier), do: false

  # The open elements known here, innermost first, cut at the innermost component or dynamic tag:
  # its content is slot content another template places, or sits in an element only the render
  # knows. Nothing inside a public comment is checked, since the browser reads its content as text,
  # and nothing inside an element whose children sit in a context only the render knows. Nor is
  # anything below a <noscript>, also past a component, see Nesting.check_element/3, but another
  # <noscript>, see validate_nested_noscript/4.
  defp known_nesting_ancestors(stack) do
    if Enum.any?(stack, &(&1 == :unchecked or match?(%{scopes: %{noscript?: true}}, &1))) do
      :skip
    else
      {:ok, Enum.take_while(stack, &is_map/1)}
    end
  end

  # A <noscript> below another one is refused even where nothing else is checked, also past a
  # component, whose slot content renders inside the outer one too: the browser ends the outer one at
  # its end tag, see Nesting.check_element/3. The ancestors are the ones the outer one was checked
  # against, with it in front.
  defp validate_nested_noscript(%{tag: "noscript"} = entry, attributes, stack, source) do
    case Enum.drop_while(stack, &(not match?(%{scopes: %{noscript?: true}}, &1))) do
      [] ->
        :ok

      [noscript | rest] ->
        ancestors = [noscript | Enum.take_while(rest, &is_map/1)]
        validate_element_nesting(entry, attributes, ancestors, source)
    end
  end

  defp validate_nested_noscript(_entry, _attributes, _stack, _source), do: :ok

  # Whether the context the element's children sit in depends on an attribute value only the render
  # knows: an annotation-xml's children are HTML only with an HTML encoding.
  defp unknown_children_context?(%{tag: "annotation-xml", namespace: :math}, attributes) do
    Enum.any?(attributes, fn
      {name, value_parts} when is_binary(name) ->
        name == "encoding" and
          !Enum.all?(value_parts, &match?({:text, _text}, &1))

      _spread ->
        true
    end)
  end

  defp unknown_children_context?(_entry, _attributes), do: false

  # The attributes whose values are known from the source, each with its value as a string.
  defp literal_attributes(attributes) do
    Enum.flat_map(attributes, fn
      {name, []} when is_binary(name) -> [{name, ""}]
      {name, [text: value]} -> [{name, HtmlEntities.decode(value)}]
      _expression_or_spread -> []
    end)
  end

  # The value a quoted data literal stands for, built from its source without evaluating it. A map
  # keeps the last value of a repeated key, as the map does when it renders.
  defp literal_value(ast) when is_list(ast), do: Enum.map(ast, &literal_value/1)

  defp literal_value({:-, _meta, [number]}), do: -number

  defp literal_value({left, right}), do: {literal_value(left), literal_value(right)}

  defp literal_value({:{}, _meta, elements}) do
    elements
    |> Enum.map(&literal_value/1)
    |> List.to_tuple()
  end

  defp literal_value({:%{}, _meta, pairs}) do
    Map.new(pairs, fn {key, value} -> {literal_value(key), literal_value(value)} end)
  end

  defp literal_value(ast), do: ast

  # Where the given tags are, like ": <p> on line 10 and <div> on line 12 of lib/my_app/page.ex
  # (MyApp.Page)", or nothing when the template's source or a tag's line isn't known.
  defp location(_located_tags, nil), do: ""

  defp location(located_tags, source) do
    if Enum.any?(located_tags, fn {_label, line} -> is_nil(line) end) do
      ""
    else
      tags_text =
        Enum.map_join(located_tags, " and ", fn {label, line} -> "#{label} on line #{line}" end)

      module_text = if source.module, do: " (#{inspect(source.module)})", else: ""

      ": #{tags_text} of #{source.file}#{module_text}"
    end
  end

  # Gives the text directly in a script or style element the value the HTML parser reads it as, since
  # the parser decodes no entities there. Inside <svg> and <math> it does, except in CDATA sections,
  # which it reads there only: it drops their markers and takes what is between them as written.
  #
  # Also drops the line break written right after the start tag of an HTML pre, textarea or listing,
  # since the parser drops it. {%raw} and {/raw} leave nothing in the DOM, so the line break can
  # follow them too.
  #
  # The stack holds the open tags, innermost first, each as how its text is read and the context its
  # content sits in (see Hologram.Template.HTMLNormalizer.t:context/0). An <svg> or a <math> in another
  # template can't be seen from here, so a template's own content starts in HTML.
  #
  # The text is read in one of these ways:
  #
  #   * :cdata - inside a CDATA section of a script or style in SVG or MathML
  #   * :foreign - in a script or style in SVG or MathML, outside CDATA sections
  #   * :line_start - in an HTML pre, textarea or listing, with no content written in it yet
  #   * :markup - anywhere else
  #   * :raw - in an HTML script or style
  defp mark_raw_text(tags) do
    {marked_tags, _open_tags} = Enum.flat_map_reduce(tags, [], &mark_raw_text/2)

    marked_tags
  end

  # Only one branch of an if block renders, so each is read from where the block starts. The open tag
  # is kept twice for that while the block is open: as the branch leaves it, and as the block found it.
  # What follows the block is read from where its last branch ends. The block itself is content of the
  # open tag, so it's added before the tag is copied, and an {%else} branch keeps its line break too.
  defp mark_raw_text({:block_start, {"if", _expr_str}} = tag, [_open_tag | _rest] = open_tags) do
    [open_tag | _rest] = open_tags_with_block = add_content(open_tags)

    {[tag], [open_tag | open_tags_with_block]}
  end

  defp mark_raw_text({:block_start, "else"} = tag, [_branch_open_tag, open_tag | rest]) do
    {[tag], [open_tag, open_tag | rest]}
  end

  defp mark_raw_text({:block_end, "if"} = tag, [branch_open_tag, _open_tag | rest]) do
    {[tag], [branch_open_tag | rest]}
  end

  defp mark_raw_text({block_tag_type, "raw"} = tag, open_tags)
       when block_tag_type in [:block_end, :block_start] do
    {[tag], open_tags}
  end

  defp mark_raw_text({:end_tag, _tag_name} = tag, [_open_tag | rest]), do: {[tag], rest}

  defp mark_raw_text({:start_tag, {tag_name, attributes}} = tag, open_tags) do
    context =
      case open_tags do
        [{_text_mode, context} | _rest] -> context
        [] -> :html
      end

    {[tag], [open_tag(tag_name, attributes, context) | add_content(open_tags)]}
  end

  defp mark_raw_text({:text, text}, [{:line_start, _context} | _rest] = open_tags) do
    {drop_leading_line_break(text), add_content(open_tags)}
  end

  defp mark_raw_text({:text, text}, [{:raw, _context} | _rest] = open_tags) do
    {[{:raw_text, text}], open_tags}
  end

  # An expression or a block can split a CDATA section, so whether one is open carries over to the
  # element's next text. Text that was only markers leaves no node, as it leaves none in the browser.
  defp mark_raw_text({:text, text}, [{text_mode, context} | rest])
       when text_mode in [:cdata, :foreign] do
    {read_text, next_text_mode} = read_foreign_text(text, text_mode)

    {text_tags(:raw_text, read_text), [{next_text_mode, context} | rest]}
  end

  defp mark_raw_text(tag, open_tags), do: {[tag], add_content(open_tags)}

  defp matches_closer?({:block, "else"}, {:block_end, "if"}), do: true

  defp matches_closer?({:block, block_name}, {:block_end, block_name}), do: true

  defp matches_closer?({:block, block_name}, {:block_start, "else"})
       when block_name in ["if", "else"],
       do: true

  defp matches_closer?(:public_comment, :public_comment_end), do: true

  defp matches_closer?({:tag, open_tag_name}, {:end_tag, tag_name}) do
    same_tag_name?(open_tag_name, tag_name)
  end

  defp matches_closer?(_entry, _closer), do: false

  # The attributes as Nesting takes them, each with its value as a string, or nil when an expression
  # gives it. Spreads are left out, since what they give is only known at render time.
  # A spread can set any attribute, and the last value written wins, so an attribute a nesting rule
  # reads that no literal one follows the last spread with is known only to the render, which the
  # nil value says.
  defp nesting_attributes(attributes) do
    literal_attributes =
      Enum.flat_map(attributes, fn
        {name, value_parts} when is_binary(name) -> [{name, nesting_attribute_value(value_parts)}]
        _spread -> []
      end)

    spread_set_names =
      attributes
      |> Enum.reduce(MapSet.new(), fn
        {:spread, _expression}, _acc ->
          MapSet.new(@nesting_attribute_names)

        {name, _value_parts}, acc when is_binary(name) ->
          MapSet.delete(acc, name)
      end)
      |> Enum.sort()

    Enum.map(spread_set_names, &{&1, nil}) ++
      Enum.reject(literal_attributes, &(elem(&1, 0) in spread_set_names))
  end

  defp nesting_attribute_value(value_parts) do
    if Enum.all?(value_parts, &match?({:text, _text}, &1)) do
      value_parts
      |> Enum.map_join(fn {:text, text} -> text end)
      |> HtmlEntities.decode()
    end
  end

  defp namespace_label(:math), do: "MathML"

  defp namespace_label(:svg), do: "SVG"

  # Wraps implicit keyword list.
  # {a: 1, b: 2} is not valid Elixir code, although {123, a: 1, b: 2} is allowed.
  # The whitespace and the comments before the list stay in front of it.
  defp normalize_implicit_keyword_list(templ_expr) do
    # No + on the first \s: nested repeats backtrack exponentially.
    regex = ~r/^\{((?:\s|#[^\n]*\n)*)(([a-zA-Z_][a-zA-Z0-9_]*[?!]?|"[^"]+"):\s.+)\}$/s

    case Regex.run(regex, templ_expr) do
      [_full, leading, content, _beginning] ->
        "{#{leading}[#{content}]}"

      nil ->
        templ_expr
    end
  end

  defp uniq_option?(qualifier) when is_list(qualifier), do: Keyword.has_key?(qualifier, :uniq)

  defp uniq_option?(_qualifier), do: false

  # Templates checked out on Windows carry CRLF line endings, which would otherwise give the same
  # template a different hash per platform, so keys could not be asserted verbatim.
  defp normalize_newlines(term) when is_binary(term) do
    StringUtils.normalize_newlines(term)
  end

  defp normalize_newlines(term) when is_list(term) do
    Enum.map(term, &normalize_newlines/1)
  end

  defp normalize_newlines(term) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> Enum.map(&normalize_newlines/1)
    |> List.to_tuple()
  end

  defp normalize_newlines(term), do: term

  # What mark_raw_text/2 keeps of a tag opened in the given context. What a dynamic tag renders isn't
  # known here, and a component renders its content wherever its slot is, so the content of both is
  # taken to sit where the tag does.
  defp open_tag({:expression, _templ_expr}, _attributes, context), do: {:markup, context}

  defp open_tag(tag_name, attributes, context) do
    # A component's name is a module alias, so <SCRIPT> is a component rather than a script element.
    if Helpers.tag_type(tag_name) == :element do
      {namespace, children_context} = element_contexts(tag_name, attributes, context)

      text_mode =
        cond do
          namespace == :html and tag_name in @leading_line_feed_tags -> :line_start
          tag_name not in @raw_text_tags -> :markup
          namespace == :html -> :raw
          true -> :foreign
        end

      {text_mode, children_context}
    else
      {:markup, context}
    end
  end

  # Raises a syntax error with the message followed by where the given tags are, each a label like
  # "<div>" with its line, when the template's source and the lines are known.
  @spec raise_syntax_error(String.t(), list({String.t(), pos_integer | nil}), map | nil) ::
          no_return
  defp raise_syntax_error(message, located_tags, source) do
    raise TemplateSyntaxError, message: message <> location(located_tags, source)
  end

  @spec raise_unclosed_before({term, pos_integer | nil}, {term, pos_integer | nil}, map | nil) ::
          no_return
  defp raise_unclosed_before({top, top_line}, {closer, closer_line}, source) do
    raise_syntax_error(
      "#{describe_entry(top)} isn't closed before #{describe_closer(closer)}, add #{describe_entry_closer(top)}",
      [{describe_entry_opener(top), top_line}, {describe_closer(closer), closer_line}],
      source
    )
  end

  # Reads the text of a script or style in SVG or MathML up to its end, and returns it with the way the
  # text after it is read.
  defp read_foreign_text(text, :cdata) do
    case String.split(text, "]]>", parts: 2) do
      [section, rest] ->
        {read_rest, text_mode} = read_foreign_text(rest, :foreign)
        {section <> read_rest, text_mode}

      [section] ->
        {section, :cdata}
    end
  end

  defp read_foreign_text(text, :foreign) do
    case String.split(text, "<![CDATA[", parts: 2) do
      [markup, rest] ->
        {read_rest, text_mode} = read_foreign_text(rest, :cdata)
        {HtmlEntities.decode(markup) <> read_rest, text_mode}

      [markup] ->
        {HtmlEntities.decode(markup), :foreign}
    end
  end

  # The text form names the ref the atom spells, so it takes only a name that can be written as an
  # atom without quotes. Any other identifier is an expression's to give. It runs when the template
  # compiles, on text the template author wrote.
  # sobelow_skip ["DOS.StringToAtom"]
  defp ref_text_atom(text) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    atom = String.to_atom(text)

    if Macro.classify_atom(atom) != :identifier do
      raise TemplateSyntaxError,
        message:
          ~s'the text form of $ref takes a plain atom name, like $ref="search", got "#{text}" - ' <>
            "write any other ref as an expression, like $ref={#{inspect(atom)}}"
    end

    case Identifier.check(atom) do
      :ok ->
        validate_ref_not_built_in(atom)
        atom

      {:error, hint} ->
        raise TemplateSyntaxError, message: Identifier.message(@ref_expectation, atom, hint)
    end
  end

  # The build judges an expression only when it's a literal built-in ref. Every other value is
  # checked when the element renders, since only then is it known.
  defp ref_value_code([text: text], _value_code) do
    "{:expression, {#{inspect(ref_text_atom(text))}}}"
  end

  defp ref_value_code([expression: expr_str], value_code) do
    case expr_str
         |> extract_expression_content()
         |> Code.string_to_quoted(emit_warnings: false) do
      {:ok, atom} when atom in @built_in_refs -> validate_ref_not_built_in(atom)
      _other -> :ok
    end

    value_code
  end

  defp ref_value_code(_value_parts, _value_code) do
    raise TemplateSyntaxError,
      message:
        ~s'the $ref attribute takes a name, like $ref="search", or a single expression, like $ref={:message, message.id}'
  end

  # Refuses a closer that doesn't close the innermost open entry, given the deeper entry it closes,
  # if any.
  #
  # Tags inside a public comment are text, and the parser raises on a comment that isn't closed, so
  # only a hand-built tag list has an end tag inside an open comment. The end tag is told the comment
  # isn't closed, whether or not it closes something outside the comment.
  @spec refuse_closer({term, pos_integer | nil}, term, {term, pos_integer | nil}, map | nil) ::
          no_return
  defp refuse_closer(
         {:public_comment, _top_line} = top,
         _match,
         {{:end_tag, _tag_name}, _line} = closer,
         source
       ) do
    raise_unclosed_before(top, closer, source)
  end

  defp refuse_closer({top, _top_line}, nil, {closer, closer_line}, source) do
    raise_syntax_error(
      "#{describe_closer(closer)} has no matching #{describe_opener(closer)} inside #{describe_entry(top)}",
      [{describe_closer(closer), closer_line}],
      source
    )
  end

  # The parser reads block markers inside a public comment, so a commented-out {%else} or {/if}
  # reaches here as one.
  defp refuse_closer({:public_comment, _top_line}, match, {closer, closer_line}, source) do
    raise_syntax_error(
      "#{describe_closer(closer)} belongs to #{describe_entry(match)} outside the public comment",
      [{describe_closer(closer), closer_line}],
      source
    )
  end

  defp refuse_closer(top, _match, closer, source) do
    raise_unclosed_before(top, closer, source)
  end

  defp render_attribute_code({:spread, templ_expr}, _tag_type) do
    "{:spread, #{normalize_implicit_keyword_list(templ_expr)}}"
  end

  defp render_attribute_code({name, value_parts}, :element) do
    value_code = Enum.map_join(value_parts, ", ", &render_code/1)

    case decompose_event_attribute_name(name) do
      # $ref names the element for a lookup rather than something that happens to it. Its text form
      # is the atom it spells, so both renderers read one expression either way.
      {"$ref", []} ->
        "{\"$ref\", [#{ref_value_code(value_parts, value_code)}]}"

      {"$ref", [modifier | _rest]} ->
        raise TemplateSyntaxError,
          message: ~s'the $ref attribute takes no modifiers, got "#{modifier}"'

      # $data_transfer declares what a drag carries and how a drop target takes it, which the client
      # applies while the drag events run, so it binds nothing and the modifier syntax has nothing
      # to mean on it.
      {"$data_transfer", []} ->
        validate_data_transfer_value(value_parts)
        "{\"$data_transfer\", [#{value_code}]}"

      {"$data_transfer", [modifier | _rest]} ->
        raise TemplateSyntaxError,
          message: ~s'the $data_transfer attribute takes no modifiers, got "#{modifier}"'

      # $focused says where focus should be, so it is a boolean attribute the client reads rather
      # than an event binding, and the modifier syntax has nothing to mean on it.
      {"$focused", []} ->
        validate_focused_attribute_value(value_parts)
        "{\"$focused\", [#{value_code}]}"

      {"$focused", [modifier | _rest]} ->
        raise TemplateSyntaxError,
          message: ~s'the $focused attribute takes no modifiers, got "#{modifier}"'

      {base_name, []} ->
        validate_event_binding_value(base_name, value_parts)
        "{\"#{base_name}\", [#{value_code}]}"

      {base_name, modifiers} ->
        validate_event_binding_value(base_name, value_parts)
        "{\"#{base_name}\", [#{value_code}], #{render_event_modifiers(base_name, modifiers)}}"
    end
  end

  defp render_attribute_code({name, value_parts}, _tag_type) do
    "{\"#{name}\", [" <> Enum.map_join(value_parts, ", ", &render_code/1) <> "]}"
  end

  defp render_code({:block_start, "else"}) do
    "] else ["
  end

  # Each iteration renders as a loop item, which the renderers key by the item's :id. Only a loop
  # with one list generator has a single value that is the item. A loop with a bitstring generator
  # or several generators, a loop with the uniq option, or one that doesn't parse gets no item: it
  # still renders as a loop item, so that an enclosing item's key stays an outer part, and a source
  # that doesn't parse fails the build as it did before.
  defp render_code({:block_start, {"for", expr_str}}) do
    content = extract_block_expression_content(expr_str)

    case keyed_for_qualifiers(content) do
      {:ok, qualifiers} ->
        "(for #{qualifiers} do {:loop_item, {#{@loop_item_var}}, ["

      :error ->
        "(for #{content} do {:loop_item, nil, ["
    end
  end

  defp render_code({:block_end, "for"}) do
    "]} end)"
  end

  defp render_code({:block_start, {"if", expr_str}}) do
    "(if #{extract_block_expression_content(expr_str)} do ["
  end

  defp render_code({:block_end, "if"}) do
    "] end)"
  end

  # `raw` blocks are useful only in the handling of template sources.
  # `Parser` emits them so that such source can be reconstructed.
  # They can be skipped in the building of the AST here.
  defp render_code({:block_start, "raw"}) do
    :skip
  end

  defp render_code({:block_end, "raw"}) do
    :skip
  end

  defp render_code({:doctype, content}) do
    ~s({:doctype, "#{escape_string_content(content)}"})
  end

  defp render_code({:end_tag, _tag_name}) do
    "]}"
  end

  defp render_code({:expression, templ_expr}) do
    "{:expression, #{normalize_implicit_keyword_list(templ_expr)}}"
  end

  # Only moves the line of the code that follows, see drop_leading_line_break/1. It comes first in its
  # element's children, and append_code/3 puts no comma after it.
  defp render_code(:line_break), do: "\n"

  defp render_code(:public_comment_end) do
    "]}"
  end

  defp render_code(:public_comment_start) do
    "{:public_comment, ["
  end

  defp render_code({:raw_text, str}) do
    ~s({:text, "#{escape_string_content(str)}"})
  end

  defp render_code({:self_closing_tag, {tag_name, attributes}}) do
    render_code({:start_tag, {tag_name, attributes}}) <> render_code({:end_tag, tag_name})
  end

  # The tag name expression is already brace-wrapped, so emitting its source produces the one-tuple
  # holding the runtime value. Attributes use element-style event decomposition, since the element
  # branch is the only one that can consume events - the component branch filters them out anyway.
  defp render_code({:start_tag, {{:expression, templ_expr}, attributes}}) do
    validate_data_transfer_attributes(%DataTransfer.Unknown{}, attributes)
    validate_focus_attributes(attributes)
    validate_ref_attributes(attributes)

    attributes_code = Enum.map_join(attributes, ", ", &render_attribute_code(&1, :element))

    "{:dynamic_tag, #{templ_expr}, [#{attributes_code}], ["
  end

  defp render_code({:start_tag, {tag_name, attributes}}) do
    tag_type = Helpers.tag_type(tag_name)

    if has_ref_attribute?(attributes) do
      validate_ref_tag(tag_name, tag_type)
    end

    validate_ref_attributes(attributes)

    if tag_name in ["window", "document"] do
      validate_reserved_tag_attributes(tag_name, attributes)
    end

    if tag_type == :element do
      reserved_tag = if tag_name in ["window", "document"], do: tag_name
      validate_data_transfer_attributes(reserved_tag, attributes)

      validate_focus_attributes(attributes)
    end

    tag_name_code =
      if tag_type == :element do
        "\"#{tag_name}\""
      else
        "alias!(#{tag_name})"
      end

    attributes_code =
      Enum.map_join(attributes, ", ", &render_attribute_code(&1, tag_type))

    "{:#{tag_type}, #{tag_name_code}, [#{attributes_code}], ["
  end

  defp render_code({:text, str}) do
    render_code({:raw_text, HtmlEntities.decode(str)})
  end

  # Every event's raw segments are parsed and validated into tagged modifiers at compile time.
  defp render_event_modifiers(base_name, modifiers) do
    inspect(EventModifiers.parse(base_name, modifiers))
  end

  # An {%else} closes the branch of its {%if} block before it and opens the one after it, which can
  # only be closed by {/if}.
  defp reopen_entry(rest, {:block_start, "else"}, if_line),
    do: [{{:block, "else"}, if_line} | rest]

  defp reopen_entry(rest, _closer, _top_line), do: rest

  # Two sources of a dynamic tag name name the same tag when they are the same code, however they
  # are spaced. A source that isn't valid code can only be the same as itself. Their warnings aren't
  # reported here: the start tag's source is parsed again when the template's code is built, which
  # reports them, and the end tag's source is never compiled.
  defp same_expression?(source_1, source_2) do
    with {:ok, ast_1} <- Code.string_to_quoted(source_1, emit_warnings: false),
         {:ok, ast_2} <- Code.string_to_quoted(source_2, emit_warnings: false) do
      Macro.to_string(ast_1) == Macro.to_string(ast_2)
    else
      _error -> source_1 == source_2
    end
  end

  defp same_tag_name?({:expression, open_source}, {:expression, source}) do
    same_expression?(open_source, source)
  end

  # An element's name is spelled one way, see validate_name_spellings/3, and so is a component's,
  # which is a module alias.
  defp same_tag_name?(open_tag_name, tag_name)
       when is_binary(open_tag_name) and is_binary(tag_name) do
    open_tag_name == tag_name
  end

  defp same_tag_name?(_open_tag_name, _tag_name), do: false

  defp slot_key_attribute(hash, index, author_key_parts) do
    {"$key", [{:text, "#{hash}:#{index}"} | author_key_parts]}
  end

  # Splits the $key the template author wrote off the other attributes, returning its value parts,
  # or nil when there is none. Bindings such as $key_down share the prefix but not the name.
  defp take_author_key(attributes) do
    case Enum.split_with(attributes, &author_key_attribute?/1) do
      {[], attributes} ->
        {nil, attributes}

      {[{name, value_parts}], other_attributes} ->
        validate_author_key_value(name, value_parts)
        {value_parts, other_attributes}

      {_author_keys, _other_attributes} ->
        raise TemplateSyntaxError, message: "a tag takes one $key attribute"
    end
  end

  defp author_key_attribute?({name, _value_parts}) when is_binary(name) do
    match?({"$key", _modifiers}, decompose_event_attribute_name(name))
  end

  defp author_key_attribute?(_spread), do: false

  # The contexts the children of an element in one of the given namespaces can sit in. The content of
  # a tag that renders no element of its own goes where something else puts it.
  defp spelling_children_contexts(tag_name, _attributes, _namespaces)
       when tag_name in @html_nesting_unknown_tags,
       do: @contexts

  defp spelling_children_contexts(tag_name, attributes, namespaces) do
    namespaces
    |> Enum.flat_map(fn namespace ->
      if unknown_children_context?(%{tag: tag_name, namespace: namespace}, attributes) do
        [:annotation_xml, :html]
      else
        [HTMLNormalizer.children_context(tag_name, literal_attributes(attributes), namespace)]
      end
    end)
    |> Enum.uniq()
  end

  # The namespaces an element opened in one of the given contexts can be in. An element whose start
  # tag ends SVG or MathML content is taken to be in HTML, since the nesting checks refuse it
  # anywhere else, where the browser's HTML parser would move it out. A <font> whose color, face or
  # size only the render knows takes its namespace from its context, since the render refuses it in
  # SVG or MathML when the value is given.
  defp spelling_namespaces(tag_name, attributes, contexts) do
    if Nesting.foreign_breakout?(tag_name, nesting_attributes(attributes)) do
      [:html]
    else
      contexts
      |> Enum.map(&HTMLNormalizer.element_namespace(tag_name, &1))
      |> Enum.uniq()
    end
  end

  defp strip_expression_braces(expr_str) do
    String.slice(expr_str, 1, String.length(expr_str) - 2)
  end

  defp substitute_module_attributes({:@, meta_1, [{name, _meta_2, _args}]}) do
    {{:., meta_1, [{:vars, meta_1, nil}, name]}, [{:no_parens, true} | meta_1], []}
  end

  defp substitute_module_attributes(ast) when is_list(ast) do
    Enum.map(ast, &substitute_module_attributes/1)
  end

  defp substitute_module_attributes(ast) when is_tuple(ast) do
    ast
    |> Tuple.to_list()
    |> Enum.map(&substitute_module_attributes/1)
    |> List.to_tuple()
  end

  defp substitute_module_attributes(ast), do: ast

  defp tag_name_source({:expression, source}), do: source

  defp tag_name_source(tag_name), do: tag_name

  # Empty text leaves no node, as it leaves none in the browser.
  defp text_tags(_tag_type, ""), do: []

  defp text_tags(tag_type, text), do: [{tag_type, text}]

  defp track_nesting({{:block_end, _block_name} = closer, line}, stack, source) do
    close_entry(stack, closer, line, source)
  end

  defp track_nesting({{:block_start, "else"} = closer, line}, stack, source) do
    # Found past the tags and comments open inside it, so that an {%else} in an element in an {%if}
    # block is told it's inside the element, and one in a {%for} block is told it belongs in an if.
    innermost_block =
      Enum.find_value(stack, fn {entry, _line} ->
        match?({:block, _block_name}, entry) && entry
      end)

    cond do
      innermost_block not in [{:block, "if"}, {:block, "else"}] ->
        raise_syntax_error(
          "{%else} can only be used in an {%if} block",
          [{"{%else}", line}],
          source
        )

      match?([{{:block, "else"}, _line} | _rest], stack) ->
        raise_syntax_error(
          "the {%if} block has more than one {%else}",
          [{"{%else}", line}],
          source
        )

      true ->
        close_entry(stack, closer, line, source)
    end
  end

  defp track_nesting({{:block_start, "raw"}, line}, stack, _source) do
    [{{:block, "raw"}, line} | stack]
  end

  defp track_nesting({{:block_start, {block_name, _expression}}, line}, stack, _source) do
    [{{:block, block_name}, line} | stack]
  end

  defp track_nesting({{:end_tag, tag_name} = closer, line}, stack, source) do
    validate_end_tag_spelling(tag_name, line, stack, source)

    # The parser reads the start tag of a void element as self-closing, so a void element's end tag
    # closes nothing. It's refused as an end tag the element can't have.
    if void_end_tag?(tag_name) and
         not Enum.any?(stack, fn {entry, _line} -> matches_closer?(entry, closer) end) do
      raise_syntax_error(
        "</#{tag_name}> isn't allowed, since <#{tag_name}> has no end tag",
        [{describe_closer(closer), line}],
        source
      )
    end

    close_entry(stack, closer, line, source)
  end

  defp track_nesting({:public_comment_end = closer, line}, stack, source) do
    close_entry(stack, closer, line, source)
  end

  defp track_nesting({:public_comment_start, line}, stack, _source) do
    [{:public_comment, line} | stack]
  end

  # A start tag spelled wrong in every namespace is refused here, before its end tag is matched,
  # so that <dIV></div> is told how to spell the <dIV>. The spelling of the rest is checked once
  # the tags are known to pair up, see validate_name_spellings/3.
  defp track_nesting({{:start_tag, {tag_name, _attributes}}, line}, stack, source) do
    if is_binary(tag_name) and Helpers.tag_type(tag_name) == :element do
      validate_tag_name_spelling(tag_name, @namespaces, line, source)
    end

    [{{:tag, tag_name}, line} | stack]
  end

  defp track_nesting(_tag_with_line, stack, _source), do: stack

  defp validate_closed([], _source), do: :ok

  defp validate_closed([{top, top_line} | _rest], source) do
    raise_syntax_error(
      "#{describe_entry(top)} isn't closed, add #{describe_entry_closer(top)}",
      [{describe_entry_opener(top), top_line}],
      source
    )
  end

  defp validate_element_nesting(entry, attributes, ancestors, source) do
    case Nesting.check_element(entry.tag, nesting_attributes(attributes), ancestors) do
      :ok ->
        :ok

      {:error, nil, explanation} ->
        raise_syntax_error(
          "<#{entry.tag}> can't be used, since the browser's HTML parser #{explanation}",
          [{"<#{entry.tag}>", entry.line}],
          source
        )

      {:error, index, explanation} ->
        ancestor = Enum.at(ancestors, index)

        raise_syntax_error(
          "<#{entry.tag}> can't be inside <#{ancestor.tag}>, since the browser's HTML parser #{explanation}",
          [{"<#{ancestor.tag}>", ancestor.line}, {"<#{entry.tag}>", entry.line}],
          source
        )
    end
  end

  # An element's end tag is spelled the way the browser's HTML parser spells the element's name in
  # some namespace, and like its start tag, which validate_name_spellings/3 checks.
  defp validate_end_tag_spelling(tag_name, line, stack, source) do
    if is_binary(tag_name) and Helpers.tag_type(tag_name) == :element do
      with {:error, spelling} <-
             check_spelling(tag_name, @namespaces, &Helpers.tag_name_spelling/2, &"</#{&1}>") do
        raise_syntax_error(
          "</#{tag_name}> has to be written #{spelling}",
          [{"</#{tag_name}>", line}],
          source
        )
      end
    end

    case stack do
      [{{:tag, open_tag_name}, _open_line} | _rest]
      when is_binary(tag_name) and is_binary(open_tag_name) and tag_name != open_tag_name ->
        validate_end_tag_like_start_tag(tag_name, open_tag_name, line, source)

      _stack ->
        :ok
    end
  end

  defp validate_end_tag_like_start_tag(tag_name, open_tag_name, line, source) do
    if Helpers.tag_type(open_tag_name) == :element and
         String.downcase(tag_name, :ascii) == String.downcase(open_tag_name, :ascii) do
      raise_syntax_error(
        "</#{tag_name}> has to be written </#{open_tag_name}>, like its start tag",
        [{"</#{tag_name}>", line}],
        source
      )
    end
  end

  # Checks that the elements written in the template are each kept by the browser's HTML parser where
  # the template puts them, as far as this template alone tells. Expressions are left to the render,
  # which knows their values.
  defp validate_html_nesting(tags, lines, source) do
    _open_tags =
      tags
      |> Enum.zip(lines)
      |> Enum.reduce([], &check_html_nesting(&1, &2, source))

    :ok
  end

  # Checks that element and attribute names are spelled the way the browser's HTML parser stores
  # them, so that the name the renderers write is the one the browser reads: an element's tag name
  # and attribute names all in lower case, except the ones the parser gives back their case in SVG
  # or MathML. Nothing is respelled, so the template reads like the page. Where the template doesn't
  # tell the element's namespace, a name is refused only when it's spelled wrong in every namespace
  # the element can be in, and the render checks the rest. Event bindings, $-prefixed attributes and
  # component props are left alone.
  defp validate_name_spellings(tags, lines, source) do
    _stack =
      tags
      |> Enum.zip(lines)
      |> Enum.reduce([@contexts], &check_name_spellings(&1, &2, source))

    :ok
  end

  # Checks that every start tag, block and public comment is closed by its own closer, and every
  # closer closes an open one, innermost first.
  defp validate_nesting(tags, lines, source) do
    tags
    |> Enum.zip(lines)
    |> Enum.reduce([], &track_nesting(&1, &2, source))
    |> validate_closed(source)
  end

  defp validate_attribute_name_spelling(name, tag_name, namespaces, line, source) do
    with {:error, spelling} <-
           check_spelling(name, namespaces, &Helpers.attribute_name_spelling/2, & &1) do
      raise_syntax_error(
        "the #{name} attribute on <#{tag_name}> has to be written #{spelling}",
        [{"<#{tag_name}>", line}],
        source
      )
    end
  end

  defp validate_tag_name_spelling(tag_name, namespaces, line, source) do
    with {:error, spelling} <-
           check_spelling(tag_name, namespaces, &Helpers.tag_name_spelling/2, &"<#{&1}>") do
      raise_syntax_error(
        "<#{tag_name}> has to be written #{spelling}",
        [{"<#{tag_name}>", line}],
        source
      )
    end
  end

  # A tag takes each attribute once, since the browser's HTML parser keeps only the first of two
  # with the same name. Element and dynamic tag attribute
  # names are compared the way the browser reads them, regardless of case, and component props as
  # written, since they become atoms. Event bindings are left out, since an element takes several,
  # and so are $key, $ref and $data_transfer, which refuse a second one themselves. Spreads are left
  # to the renderers, which keep the last value.
  defp validate_unique_attributes(tags, lines, source) do
    tags
    |> Enum.zip(lines)
    |> Enum.each(fn
      {{tag_type, {tag_name, attributes}}, line}
      when tag_type in [:start_tag, :self_closing_tag] ->
        validate_unique_tag_attributes(tag_name, attributes, line, source)

      _tag_with_line ->
        :ok
    end)
  end

  defp validate_unique_tag_attributes(tag_name, attributes, line, source) do
    _seen_names =
      attributes
      |> Enum.flat_map(fn
        {"$" <> _rest, _value_parts} -> []
        {name, _value_parts} when is_binary(name) -> [name]
        _spread -> []
      end)
      |> Enum.reduce(MapSet.new(), fn name, seen ->
        if MapSet.member?(seen, name) do
          tag_text = "<#{tag_name_source(tag_name)}>"

          raise_syntax_error(
            "the #{name} attribute is written twice on #{tag_text}",
            [{tag_text, line}],
            source
          )
        end

        MapSet.put(seen, name)
      end)

    :ok
  end

  # An event binding names an action or a command. A literal true names neither, and is almost
  # always $focused written as the event it is one letter away from. Only the literal is judged
  # here. An expression that evaluates to true is caught at event time on the client. False is
  # left alone: whether it should disable a binding the way nil does is a separate question.
  defp validate_event_binding_value("$" <> _rest = base_name, expression: expr_str) do
    literal = extract_expression_content(expr_str)

    if literal in ["true", ":true"] do
      hint = if base_name == "$focus", do: " - to control focus, use $focused", else: ""

      raise TemplateSyntaxError,
        message: "the #{base_name} binding takes an action or command, got #{literal}#{hint}"
    end
  end

  defp validate_event_binding_value(_name, _value_parts), do: :ok

  # A $key keys a loop item's tag, so it goes on a tag that renders straight into the loop's
  # children list, on a tag that renders a node, and not next to the cid that already is a stateful
  # component's identity.
  defp validate_author_key(tag_name, attributes, contexts) do
    unless Enum.find(contexts, &(&1 != :if)) == :for do
      raise TemplateSyntaxError, message: "$key goes on a tag directly inside a {%for} block"
    end

    if is_binary(tag_name) and tag_name in @unkeyable_tags do
      raise TemplateSyntaxError, message: "$key can't go on a <#{tag_name}> tag"
    end

    if is_binary(tag_name) and Helpers.tag_type(tag_name) == :component and
         List.keymember?(attributes, "cid", 0) do
      raise TemplateSyntaxError,
        message: "a stateful component is keyed by its cid, so it can't take $key"
    end
  end

  defp validate_author_key_value(name, value_parts) do
    case decompose_event_attribute_name(name) do
      {"$key", [modifier | _rest]} ->
        raise TemplateSyntaxError,
          message: ~s'the $key attribute takes no modifiers, got "#{modifier}"'

      {"$key", []} ->
        unless match?([expression: _expr_str], value_parts) do
          raise TemplateSyntaxError,
            message: "the $key attribute takes a single expression, like $key={item.slug}"
        end
    end
  end

  # One attribute declares it all, so a second would leave the renderers to pick between them. A
  # literal value is judged here, the way the renderers judge it, with whether the tag has a $drop
  # binding, which the value's drop effect needs, and the <window> or <document> tag it is on,
  # where no drag starts (nil for an element, %DataTransfer.Unknown{} for a dynamic tag).
  defp validate_data_transfer_attributes(tag, attributes) do
    if Enum.count(attributes, &data_transfer_attribute?/1) > 1 do
      raise TemplateSyntaxError, message: "a tag takes one $data_transfer attribute"
    end

    has_drop? = Enum.any?(attributes, &drop_attribute?/1)

    with {"$data_transfer", [expression: expr_str]} <-
           List.keyfind(attributes, "$data_transfer", 0),
         {:ok, value} <- data_transfer_literal(expr_str),
         {:error, message} <- DataTransfer.check(value, has_drop?, tag) do
      raise TemplateSyntaxError, message: message
    end

    :ok
  end

  # $data_transfer takes one expression. What it gives is judged with the tag's other attributes.
  defp validate_data_transfer_value(expression: _expr_str), do: :ok

  defp validate_data_transfer_value(_value_parts) do
    raise TemplateSyntaxError,
      message:
        "the $data_transfer attribute takes a single expression, like $data_transfer={drop_effect: :move}"
  end

  # autofocus is what $focused renders as, so an element carrying both would have the markup and
  # the state disagree about it. Only literal attributes are judged here: an autofocus arriving
  # through a spread yields to $focused at render time instead.
  defp validate_focus_attributes(attributes) do
    names = for {name, _value_parts} <- attributes, do: name

    if "autofocus" in names and "$focused" in names do
      raise TemplateSyntaxError,
        message: "an element takes either the autofocus attribute or $focused, not both"
    end
  end

  # $focused takes the value of a boolean attribute: nothing (true), or one expression.
  defp validate_focused_attribute_value(value_parts)

  defp validate_focused_attribute_value([]), do: :ok

  defp validate_focused_attribute_value(expression: _expr_str), do: :ok

  defp validate_focused_attribute_value(_value_parts) do
    raise TemplateSyntaxError,
      message: "the $focused attribute takes a single expression, like $focused={@editing?}"
  end

  defp validate_ref_attributes(attributes) do
    if Enum.count(attributes, &ref_attribute?/1) > 1 do
      raise TemplateSyntaxError, message: "a tag takes one $ref attribute"
    end
  end

  defp has_ref_attribute?(attributes), do: Enum.any?(attributes, &ref_attribute?/1)

  defp ref_attribute?({name, _value_parts}) when is_binary(name) do
    match?({"$ref", _modifiers}, decompose_event_attribute_name(name))
  end

  defp ref_attribute?(_spread), do: false

  # :window and :document name the window and the document, which no template renders.
  defp validate_ref_not_built_in(:window) do
    raise TemplateSyntaxError,
      message:
        ":window is a built-in ref, so a template can't name an element with it - JS.element(:window) returns the window"
  end

  defp validate_ref_not_built_in(:document) do
    raise TemplateSyntaxError,
      message:
        ":document is a built-in ref, so a template can't name an element with it - JS.element(:document) returns the document"
  end

  defp validate_ref_not_built_in(_atom), do: :ok

  # A ref names an element, so it goes only on a tag that renders one the client can reach. The
  # client patches the <html> element's attributes through a node of its own rather than the
  # rendered one, so a ref there would name nothing.
  defp validate_ref_tag(tag_name, :component) do
    raise TemplateSyntaxError,
      message:
        "$ref can't go on the <#{tag_name}> component tag - a component renders no element of its own, " <>
          "so put $ref on an element in its template and pass the ref as a prop, like input_ref={:search}"
  end

  defp validate_ref_tag(tag_name, _tag_type) when tag_name in ["window", "document"] do
    raise TemplateSyntaxError,
      message:
        "$ref can't go on a <#{tag_name}> tag, which renders no element - JS.element(:#{tag_name}) returns the #{tag_name}"
  end

  defp validate_ref_tag("slot", _tag_type) do
    raise TemplateSyntaxError,
      message:
        "$ref can't go on a <slot> tag, which renders no element of its own - put it on an element in the slot content"
  end

  defp validate_ref_tag("html", _tag_type) do
    raise TemplateSyntaxError,
      message:
        "$ref can't go on the <html> tag - JS.element(:document) returns the document, whose documentElement is the <html> element"
  end

  defp validate_ref_tag(_tag_name, _tag_type), do: :ok

  # The <window> and <document> tags bind events to the window or document and nothing else, so each
  # attribute must be an event binding (a "$"-prefixed name). Any other attribute fails the build.
  # $focused is "$"-prefixed and still not a binding: there is no element for it to focus.
  defp validate_reserved_tag_attributes(tag_name, attributes) do
    Enum.each(attributes, fn
      # Spread entries can't carry event bindings, since "$"-prefixed keys are rejected at runtime.
      {:spread, _templ_expr} ->
        raise TemplateSyntaxError,
          message: ~s'the <#{tag_name}> tag accepts only event bindings, but got a spread'

      {name, _value_parts} ->
        {base_name, _modifiers} = decompose_event_attribute_name(name)

        unless String.starts_with?(name, "$") and base_name != "$focused" do
          raise TemplateSyntaxError,
            message:
              ~s'the <#{tag_name}> tag accepts only event bindings, but got the "#{name}" attribute'
        end
    end)
  end

  defp void_end_tag?({:expression, _source}), do: false

  # A component's name is a module alias, and a component always has an end tag.
  defp void_end_tag?(tag_name) do
    Helpers.tag_type(tag_name) == :element and Helpers.void_element?(tag_name)
  end
end
