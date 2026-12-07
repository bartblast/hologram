defmodule Hologram.Template.Nesting do
  @moduledoc false

  # Answers one question: would the browser's HTML parser (standards mode, scripting on) put a node
  # somewhere other than as the last child of its parent? Templates must be markup the browser keeps
  # as written, or the page the browser builds differs from the tree Hologram renders and patches.
  #
  # The ancestors are innermost first, each with its normalized tag name, its namespace and the
  # context its children sit in (see Hologram.Template.HTMLNormalizer). A partial stack is fine: the
  # rules fire on what they find in it. An empty one means the parent is unknown.
  #
  # An error carries the index in the ancestors of the element the rule is about (nil when the
  # message names no ancestor) and a clause completing "..., since the browser's HTML parser ...".
  #
  # WARNING: must match the client's nesting rules (nesting.mjs) rule for rule, since the build
  # check, the server render check and the client render check must agree.
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#tree-construction

  alias Hologram.Template.HTMLNormalizer

  @type ancestor :: %{
          required(:tag) => String.t(),
          required(:namespace) => HTMLNormalizer.namespace(),
          required(:context) => HTMLNormalizer.context(),
          optional(atom) => any
        }

  @type result :: :ok | {:error, non_neg_integer | nil, String.t()}

  # The elements whose start tag ends foreign content, with font when it has a color, face or size
  # attribute.
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#parsing-main-inforeign
  @foreign_breakout_tags ~w(b big blockquote body br center code dd div dl dt em embed h1 h2 h3 h4 h5 h6 head hr i img li listing menu meta nobr ol p pre ruby s small span strong strike sub sup table tt u ul var)

  @font_breakout_attrs ~w(color face size)

  # The elements whose content the parser reads as text, so tags in it don't become elements.
  @text_only_parents ~w(iframe noembed noframes textarea title xmp)

  @head_children ~w(base basefont bgsound link meta noframes noscript script style template title)

  @html_children ~w(body frameset head)

  @table_children ~w(caption colgroup script style tbody template tfoot thead)

  @table_section_tags ~w(tbody tfoot thead)

  @table_section_children ~w(script style template tr)

  @table_row_children ~w(script style td template th)

  # caption, col, colgroup, tbody, thead, tfoot, tr, td and th.
  @table_structure_tags ~w(caption col colgroup tbody td tfoot th thead tr)

  @table_cell_tags ~w(caption td th)

  @heading_tags ~w(h1 h2 h3 h4 h5 h6)

  @document_structure_tags ~w(body frame frameset head html)

  # The elements whose start tag closes a <p> in button scope.
  @p_closer_tags ~w(address article aside blockquote center dd details dialog dir div dl dt fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hgroup hr li listing main menu nav ol p plaintext pre search section summary table ul xmp)

  # Scope boundaries, as {namespace, tag name} pairs.
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#has-an-element-in-the-specific-scope
  @default_scope_boundaries Enum.map(
                              ~w(applet caption html marquee object select table td template th),
                              &{:html, &1}
                            ) ++
                              Enum.map(~w(annotation-xml mi mn mo ms mtext), &{:math, &1}) ++
                              Enum.map(~w(desc foreignObject title), &{:svg, &1})

  @button_scope_boundaries [{:html, "button"} | @default_scope_boundaries]

  @table_scope_boundaries Enum.map(~w(html table template), &{:html, &1})

  # See: https://html.spec.whatwg.org/multipage/parsing.html#special
  @special_elements Enum.map(
                      ~w(address applet area article aside base basefont bgsound blockquote body br button caption center col colgroup dd details dir div dl dt embed fieldset figcaption figure footer form frame frameset h1 h2 h3 h4 h5 h6 head header hgroup hr html iframe img input keygen li link listing main marquee menu meta nav noembed noframes noscript object ol p param plaintext pre script search section select source style summary table tbody td template textarea tfoot th thead title tr track ul wbr xmp),
                      &{:html, &1}
                    ) ++
                      Enum.map(~w(annotation-xml mi mn mo ms mtext), &{:math, &1}) ++
                      Enum.map(~w(desc foreignObject title), &{:svg, &1})

  # The parser looks for an open list item up to a special element other than these.
  @list_item_scope_boundaries @special_elements --
                                Enum.map(~w(address div p), &{:html, &1})

  # The elements that put a marker on the list of active formatting elements, which an <a> start tag
  # doesn't look past for an open <a>.
  @formatting_marker_boundaries Enum.map(
                                  ~w(applet caption marquee object template td th),
                                  &{:html, &1}
                                )

  @doc """
  Checks whether the browser's HTML parser keeps an element with the given normalized tag name and
  attributes as the last child of the innermost ancestor. An attribute value is nil when it isn't
  literal.

  ## Examples

      iex> check_element("tr", [], [%{tag: "table", namespace: :html, context: :html}])
      {:error, 0, "wraps it in a <tbody>"}
  """
  @spec check_element(String.t(), [{String.t(), String.t() | nil}], [ancestor]) :: result
  def check_element(tag_name, attrs, ancestors) do
    cond do
      noscript_ancestor?(ancestors) ->
        :ok

      ancestors == [] ->
        check_without_ancestors(tag_name)

      true ->
        check_in_context(tag_name, attrs, ancestors, hd(ancestors).context)
    end
  end

  @doc """
  Checks whether the browser's HTML parser keeps the given text as the last child of the innermost
  ancestor.

  ## Examples

      iex> check_text("abc", [%{tag: "table", namespace: :html, context: :html}])
      {:error, 0, "moves the text out of the <table>"}
  """
  @spec check_text(String.t(), [ancestor]) :: result
  def check_text(text, ancestors)

  def check_text(_text, []), do: :ok

  def check_text(text, [parent | _ancestors] = ancestors) do
    if whitespace?(text) or noscript_ancestor?(ancestors) or parent.namespace != :html do
      :ok
    else
      check_text_in_parent(parent.tag, ancestors)
    end
  end

  # Rule 5: table structure and document structure tags anywhere else, then rules 6 to 9.
  defp check_anywhere(tag_name, ancestors) when tag_name in @table_structure_tags do
    case find_in_table_scope(ancestors, @table_cell_tags) do
      nil ->
        {:error, 0, "drops the <#{tag_name}> start tag outside a table"}

      index ->
        {:error, index, "closes the <#{Enum.at(ancestors, index).tag}> before it"}
    end
  end

  defp check_anywhere(tag_name, _ancestors) when tag_name in @document_structure_tags,
    do: dropped_start_tag_error(tag_name)

  defp check_anywhere(tag_name, ancestors) do
    with :ok <- check_closed_by_tag(tag_name, ancestors) do
      check_closed_p(tag_name, ancestors)
    end
  end

  # Rules 7 to 9: start tags that close an open element of their own kind. The parser handles these
  # before closing a <p>, so they're checked first.
  defp check_closed_by_tag("li", ancestors) do
    ancestors
    |> find_in_scope(["li"], @list_item_scope_boundaries)
    |> closed_ancestor_error(ancestors)
  end

  defp check_closed_by_tag(tag_name, ancestors) when tag_name in ["dd", "dt"] do
    ancestors
    |> find_in_scope(["dd", "dt"], @list_item_scope_boundaries)
    |> closed_ancestor_error(ancestors)
  end

  defp check_closed_by_tag("button", ancestors) do
    ancestors
    |> find_in_scope(["button"], @default_scope_boundaries)
    |> closed_ancestor_error(ancestors)
  end

  defp check_closed_by_tag("a", ancestors) do
    ancestors
    |> find_in_scope(["a"], @formatting_marker_boundaries)
    |> closed_ancestor_error(ancestors)
  end

  defp check_closed_by_tag("form", ancestors) do
    index = Enum.find_index(ancestors, &html?(&1, "form"))

    if index && !Enum.any?(ancestors, &html?(&1, "template")) do
      {:error, index, "drops the inner <form> start tag"}
    else
      :ok
    end
  end

  defp check_closed_by_tag(_tag_name, _ancestors), do: :ok

  # Rule 6: start tags that close a <p>.
  defp check_closed_p(tag_name, ancestors) when tag_name in @p_closer_tags do
    ancestors
    |> find_in_scope(["p"], @button_scope_boundaries)
    |> closed_ancestor_error(ancestors)
  end

  defp check_closed_p(_tag_name, _ancestors), do: :ok

  # Rule 1: foreign content.
  defp check_in_context(tag_name, attrs, ancestors, context)
       when context in [:annotation_xml, :math, :svg] do
    if foreign_breakout?(String.downcase(tag_name), attrs) do
      index = foreign_root_index(ancestors)
      {:error, index, "ends the <#{Enum.at(ancestors, index).tag}> before it"}
    else
      :ok
    end
  end

  defp check_in_context(tag_name, _attrs, _ancestors, :mathml_text)
       when tag_name in ["malignmark", "mglyph"],
       do: :ok

  defp check_in_context(tag_name, attrs, [parent | _rest] = ancestors, _context) do
    cond do
      # Rule 3: text-only elements. plaintext and image are checked before the template rule, since
      # the parser reads them inside template content the same way as anywhere else in HTML.
      parent.namespace == :html and parent.tag in @text_only_parents ->
        {:error, 0, "reads it as text"}

      tag_name == "plaintext" ->
        plaintext_error()

      # Rule 3b.
      tag_name == "image" and in_html_document?(ancestors) ->
        {:error, 0, "renames it to <img>, use <img>"}

      true ->
        check_structure(tag_name, attrs, ancestors)
    end
  end

  # Rule 4: parent-only rules.
  defp check_in_html_parent(tag_name, _attrs, "html", _ancestors) do
    cond do
      tag_name in @html_children ->
        :ok

      # The parser puts head content into the <head> only before the <head> exists, while a
      # <noscript> after it goes into the <body>, which is where a layout usually has it.
      tag_name in @head_children and tag_name != "noscript" ->
        {:error, 0, "moves it into the <head>"}

      tag_name in ["frame", "html"] ->
        dropped_start_tag_error(tag_name)

      true ->
        {:error, 0, "moves it into the <body>"}
    end
  end

  defp check_in_html_parent(tag_name, _attrs, "head", _ancestors) do
    cond do
      tag_name in @head_children -> :ok
      tag_name in ["body", "frameset"] -> {:error, 0, "closes the <head> before it"}
      tag_name in ["frame", "head", "html"] -> dropped_start_tag_error(tag_name)
      true -> {:error, 0, "moves it into the <body>"}
    end
  end

  defp check_in_html_parent(tag_name, attrs, "table", ancestors) do
    cond do
      tag_name in @table_children or hidden_input?(tag_name, attrs) -> :ok
      tag_name == "col" -> {:error, 0, "wraps it in a <colgroup>"}
      tag_name in ["td", "th", "tr"] -> {:error, 0, "wraps it in a <tbody>"}
      true -> check_in_table(tag_name, ancestors)
    end
  end

  defp check_in_html_parent(tag_name, attrs, section_tag, ancestors)
       when section_tag in @table_section_tags do
    cond do
      tag_name in @table_section_children or hidden_input?(tag_name, attrs) ->
        :ok

      tag_name in ["td", "th"] ->
        {:error, 0, "wraps it in a <tr>"}

      tag_name in ["caption", "col", "colgroup" | @table_section_tags] ->
        {:error, 0, "closes the <#{section_tag}> before it"}

      true ->
        check_in_table(tag_name, ancestors)
    end
  end

  defp check_in_html_parent(tag_name, attrs, "tr", ancestors) do
    cond do
      tag_name in @table_row_children or hidden_input?(tag_name, attrs) -> :ok
      tag_name in @table_structure_tags -> {:error, 0, "closes the <tr> before it"}
      true -> check_in_table(tag_name, ancestors)
    end
  end

  defp check_in_html_parent(tag_name, _attrs, "colgroup", _ancestors) do
    if tag_name in ["col", "template"],
      do: :ok,
      else: {:error, 0, "closes the <colgroup> before it"}
  end

  defp check_in_html_parent(tag_name, _attrs, "option", _ancestors)
       when tag_name in ["optgroup", "option"],
       do: {:error, 0, "closes the <option> before it"}

  defp check_in_html_parent(tag_name, _attrs, parent_tag, _ancestors)
       when tag_name in @heading_tags and parent_tag in @heading_tags,
       do: {:error, 0, "closes the <#{parent_tag}> before it"}

  defp check_in_html_parent(tag_name, _attrs, _parent_tag, ancestors),
    do: check_anywhere(tag_name, ancestors)

  # What the parser does with a start tag it reads in a table, outside the tags the table mode keeps.
  # The tags a table section or row doesn't keep get the same treatment.
  defp check_in_table("table", ancestors) do
    case find_in_table_scope(ancestors, ["table"]) do
      nil -> dropped_start_tag_error("table")
      index -> {:error, index, "closes the <table> before it"}
    end
  end

  defp check_in_table(tag_name, ancestors) do
    index = find_in_table_scope(ancestors, ["table"]) || 0
    table_tag = Enum.at(ancestors, index).tag

    cond do
      tag_name != "form" ->
        {:error, index, "moves it out of the <#{table_tag}>"}

      Enum.any?(ancestors, &(html?(&1, "form") or html?(&1, "template"))) ->
        dropped_start_tag_error(tag_name)

      true ->
        {:error, index,
         "closes the <form> right away and moves its content out of the <#{table_tag}>"}
    end
  end

  defp check_structure(tag_name, attrs, [parent | _rest] = ancestors) do
    cond do
      # Rule 2: template content is parsed in a mode its first element picks, which isn't modelled.
      html?(parent, "template") ->
        :ok

      # Rule 4: <select> content isn't modelled, since customizable select differs across browsers.
      Enum.any?(ancestors, &html?(&1, "select")) ->
        :ok

      parent.namespace == :html ->
        check_in_html_parent(tag_name, attrs, parent.tag, ancestors)

      true ->
        check_anywhere(tag_name, ancestors)
    end
  end

  # The text points at its parent, since it can't be directly inside it, while the explanation names
  # the table the text is moved out of.
  defp check_text_in_parent(parent_tag, ancestors)
       when parent_tag in ["table", "tr" | @table_section_tags] do
    table_tag = Enum.at(ancestors, find_in_table_scope(ancestors, ["table"]) || 0).tag
    {:error, 0, "moves the text out of the <#{table_tag}>"}
  end

  defp check_text_in_parent("colgroup", _ancestors),
    do: {:error, 0, "closes the <colgroup> before it"}

  defp check_text_in_parent(parent_tag, _ancestors) when parent_tag in ["head", "html"],
    do: {:error, 0, "moves the text into the <body>"}

  defp check_text_in_parent(_parent_tag, _ancestors), do: :ok

  defp check_without_ancestors("plaintext"), do: plaintext_error()

  defp check_without_ancestors(_tag_name), do: :ok

  defp closed_ancestor_error(nil, _ancestors), do: :ok

  defp closed_ancestor_error(index, ancestors) do
    {:error, index, "closes the <#{Enum.at(ancestors, index).tag}> before it"}
  end

  defp dropped_start_tag_error(tag_name), do: {:error, 0, "drops the <#{tag_name}> start tag"}

  # The index of the nearest HTML ancestor with one of the given tag names, unless one of the given
  # boundaries other than one of them comes first.
  defp find_in_scope(ancestors, tag_names, boundaries) do
    ancestors
    |> Enum.with_index()
    |> Enum.reduce_while(nil, fn {ancestor, index}, nil ->
      cond do
        ancestor.namespace == :html and ancestor.tag in tag_names -> {:halt, index}
        {ancestor.namespace, ancestor.tag} in boundaries -> {:halt, nil}
        true -> {:cont, nil}
      end
    end)
  end

  defp find_in_table_scope(ancestors, tag_names) do
    find_in_scope(ancestors, tag_names, @table_scope_boundaries)
  end

  defp foreign_breakout?("font", attrs) do
    Enum.any?(attrs, fn {name, _value} -> String.downcase(name) in @font_breakout_attrs end)
  end

  defp foreign_breakout?(tag_name, _attrs), do: tag_name in @foreign_breakout_tags

  # The parser pops foreign elements until it reaches an HTML element or an integration point, so
  # this is the outermost ancestor of the unbroken run of foreign content around the node - an <svg>
  # or a <math>, or the outermost one the stack has when it doesn't reach that far.
  defp foreign_root_index(ancestors) do
    run =
      Enum.take_while(ancestors, fn ancestor ->
        ancestor.namespace != :html and ancestor.context in [:annotation_xml, :math, :svg]
      end)

    max(length(run) - 1, 0)
  end

  # The parser reads attribute names without regard to case, and takes the first of two with one
  # name. An input whose type isn't literal counts as hidden, since its type isn't known yet.
  defp hidden_input?("input", attrs) do
    case Enum.find(attrs, fn {name, _value} -> String.downcase(name) == "type" end) do
      {_name, nil} -> true
      {_name, value} -> String.downcase(value) == "hidden"
      nil -> false
    end
  end

  defp hidden_input?(_tag_name, _attrs), do: false

  defp html?(ancestor, tag_name) do
    ancestor.namespace == :html and ancestor.tag == tag_name
  end

  # Whether the stack shows the element sits in an HTML document. A template for a part of an SVG
  # image can't see the <svg> another template puts it in, so its root looks like HTML.
  defp in_html_document?(ancestors) do
    Enum.any?(ancestors, &(html?(&1, "html") or html?(&1, "body")))
  end

  # Nothing below a <noscript> is checked: with scripting on the browser reads its content as text.
  defp noscript_ancestor?(ancestors) do
    Enum.any?(ancestors, &html?(&1, "noscript"))
  end

  defp plaintext_error do
    {:error, nil, "never closes it, so the rest of the page turns into text"}
  end

  # HTML whitespace: tab, line feed, form feed, carriage return and space.
  defp whitespace?(text) do
    String.match?(text, ~r/\A[\t\n\f\r ]*\z/)
  end
end
