defmodule Hologram.Template.Nesting do
  @moduledoc false

  # Answers one question: would the browser's HTML parser (standards mode, scripting on) put a node
  # somewhere other than as the last child of its parent? Templates must be markup the browser keeps
  # as written, or the page the browser builds differs from the tree Hologram renders and patches.
  #
  # The ancestors are innermost first, each with its normalized tag name, its namespace, the context
  # its children sit in (see Hologram.Template.HTMLNormalizer) and the scopes put_scopes/2 works out
  # for its children. A partial stack is fine: the rules fire on what they find in it. An empty one
  # means the parent is unknown.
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
          required(:scopes) => scopes,
          optional(atom) => any
        }

  # What the children of an element find in scope from where they sit, so a check doesn't walk the
  # ancestors: the index in the children's ancestors of the nearest HTML a, button, dd or dt, li, p
  # and select each rule looks for in its scope (nil when it finds none), and whether an HTML
  # noscript is among them.
  @type scopes :: %{
          a: non_neg_integer | nil,
          button: non_neg_integer | nil,
          dd_dt: non_neg_integer | nil,
          li: non_neg_integer | nil,
          p: non_neg_integer | nil,
          select: non_neg_integer | nil,
          noscript?: boolean
        }

  @type result :: :ok | {:error, non_neg_integer | nil, String.t()}

  # The elements whose start tag ends foreign content, with font when it has a color, face or size
  # attribute.
  #
  # See: https://html.spec.whatwg.org/multipage/parsing.html#parsing-main-inforeign
  @foreign_breakout_tags ~w(b big blockquote body br center code dd div dl dt em embed h1 h2 h3 h4 h5 h6 head hr i img li listing menu meta nobr ol p pre ruby s small span strong strike sub sup table tt u ul var)

  # The elements the parser's "generate implied end tags" step pops.
  @implied_end_tags ~w(dd dt li optgroup option p rb rp rt rtc)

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
  default_scope_boundaries =
    Enum.map(
      ~w(applet caption html marquee object select table td template th),
      &{:html, &1}
    ) ++
      Enum.map(~w(annotation-xml mi mn mo ms mtext), &{:math, &1}) ++
      Enum.map(~w(desc foreignObject title), &{:svg, &1})

  button_scope_boundaries = [{:html, "button"} | default_scope_boundaries]

  @table_scope_boundaries Enum.map(~w(html table template), &{:html, &1})

  # See: https://html.spec.whatwg.org/multipage/parsing.html#special
  special_elements =
    Enum.map(
      ~w(address applet area article aside base basefont bgsound blockquote body br button caption center col colgroup dd details dir div dl dt embed fieldset figcaption figure footer form frame frameset h1 h2 h3 h4 h5 h6 head header hgroup hr html iframe img input keygen li link listing main marquee menu meta nav noembed noframes noscript object ol p param plaintext pre script search section select source style summary table tbody td template textarea tfoot th thead title tr track ul wbr xmp),
      &{:html, &1}
    ) ++
      Enum.map(~w(annotation-xml mi mn mo ms mtext), &{:math, &1}) ++
      Enum.map(~w(desc foreignObject title), &{:svg, &1})

  # The parser looks for an open list item up to a special element other than these.
  list_item_scope_boundaries = special_elements -- Enum.map(~w(address div p), &{:html, &1})

  # The elements that put a marker on the list of active formatting elements, which an <a> start tag
  # doesn't look past for an open <a>.
  formatting_marker_boundaries =
    Enum.map(~w(applet caption marquee object template td th), &{:html, &1})

  @no_scopes %{
    a: nil,
    button: nil,
    dd_dt: nil,
    li: nil,
    p: nil,
    select: nil,
    noscript?: false
  }

  # Which scopes an element bounds: the default scope, button scope, the list item scope and the
  # formatting markers, with a function clause per element, see the predicates below.
  for {namespace, tag_name} = element <-
        Enum.uniq(
          button_scope_boundaries ++ list_item_scope_boundaries ++ formatting_marker_boundaries
        ) do
    defp scope_boundary_kind(unquote(namespace), unquote(tag_name)) do
      unquote(
        Macro.escape(
          {element in default_scope_boundaries, element in button_scope_boundaries,
           element in list_item_scope_boundaries, element in formatting_marker_boundaries}
        )
      )
    end
  end

  defp scope_boundary_kind(_namespace, _tag_name), do: {false, false, false, false}

  # Which scope an HTML element is the target of, or nil.
  for {tag_name, target} <- [
        {"a", :a},
        {"button", :button},
        {"dd", :dd_dt},
        {"dt", :dd_dt},
        {"li", :li},
        {"p", :p},
        {"noscript", :noscript},
        {"select", :select}
      ] do
    defp scope_target(:html, unquote(tag_name)), do: unquote(target)
  end

  defp scope_target(_namespace, _tag_name), do: nil

  # A predicate for each tag list, with a function clause per tag, which the compiler matches by the
  # tag's size first and so faster than a lookup in a list or a map.
  for {name, tag_names} <- [
        document_structure_tag?: @document_structure_tags,
        foreign_breakout_tag?: @foreign_breakout_tags,
        head_child?: @head_children,
        heading_tag?: @heading_tags,
        html_child?: @html_children,
        p_closer_tag?: @p_closer_tags,
        table_child?: @table_children,
        table_row_child?: @table_row_children,
        table_section_child?: @table_section_children,
        table_structure_tag?: @table_structure_tags,
        text_only_parent?: @text_only_parents
      ] do
    for tag_name <- tag_names do
      defp unquote(name)(unquote(tag_name)), do: true
    end

    defp unquote(name)(_tag_name), do: false
  end

  @doc """
  Checks whether the browser's HTML parser keeps an element with the given normalized tag name and
  attributes as the last child of the innermost ancestor. An attribute value is nil when it isn't
  literal.

  ## Examples

      iex> table = put_scopes(%{tag: "table", namespace: :html, context: :html}, [])
      iex> check_element("tr", [], [table])
      {:error, 0, "wraps it in a <tbody>"}
  """
  @spec check_element(String.t(), [{String.t(), String.t() | nil}], [ancestor]) :: result
  def check_element(tag_name, attrs, ancestors)

  def check_element(tag_name, _attrs, []), do: check_without_ancestors(tag_name)

  # With scripting on the browser reads a <noscript>'s content as text up to the first </noscript,
  # so a noscript inside one, in any namespace, ends the outer one early and what follows it is
  # parsed as elements.
  def check_element("noscript", _attrs, [%{scopes: %{noscript?: true}} | _ancestors] = ancestors) do
    {:error, outermost_noscript_index(ancestors),
     "ends the outer <noscript> at the inner one's end tag"}
  end

  # Nothing else below a <noscript> is checked: with scripting on the browser reads its content as
  # text.
  def check_element(_tag_name, _attrs, [%{scopes: %{noscript?: true}} | _ancestors]), do: :ok

  def check_element(tag_name, attrs, [parent | _ancestors] = ancestors) do
    check_in_context(tag_name, attrs, ancestors, parent.context)
  end

  @doc """
  Checks whether the browser's HTML parser keeps an HTML comment as the last child of the innermost
  ancestor. Inside an element it reads as text, it reads the comment as text too.

  ## Examples

      iex> textarea = put_scopes(%{tag: "textarea", namespace: :html, context: :html}, [])
      iex> check_comment([textarea])
      {:error, 0, "reads it as text"}
  """
  @spec check_comment([ancestor]) :: result
  def check_comment(ancestors)

  def check_comment([]), do: :ok

  def check_comment([%{scopes: %{noscript?: true}} | _ancestors]), do: :ok

  def check_comment([parent | _ancestors] = ancestors) do
    if text_only_html_parent?(parent, ancestors),
      do: {:error, 0, "reads it as text"},
      else: :ok
  end

  @doc """
  Checks the code of an HTML script or style element, given the elements the element sits in. The
  code is printed raw, and with scripting on the browser reads a <noscript>'s content as text up to
  the first </noscript, so code holding one ends a noscript around it early.

  ## Examples

      iex> noscript = put_scopes(%{tag: "noscript", namespace: :html, context: :html}, [])
      iex> check_code("a = '</noscript>'", [noscript])
      {:error, 0, "ends the <noscript> there"}
  """
  @spec check_code(String.t(), [ancestor]) :: result
  def check_code(code, ancestors)

  def check_code(code, [%{scopes: %{noscript?: true}} | _ancestors] = ancestors) do
    if Regex.match?(~r"</noscript[\t\n\f\r />]"i, code),
      do: {:error, outermost_noscript_index(ancestors), "ends the <noscript> there"},
      else: :ok
  end

  def check_code(_code, _ancestors), do: :ok

  @doc """
  Checks whether the browser's HTML parser keeps the given text as the last child of the innermost
  ancestor.

  ## Examples

      iex> table = put_scopes(%{tag: "table", namespace: :html, context: :html}, [])
      iex> check_text("abc", [table])
      {:error, 0, "moves the text out of the <table>"}
  """
  @spec check_text(String.t(), [ancestor]) :: result
  def check_text(text, ancestors)

  def check_text(_text, []), do: :ok

  def check_text(text, [parent | _ancestors] = ancestors) do
    if parent.scopes.noscript? or parent.namespace != :html or whitespace?(text) do
      :ok
    else
      check_text_in_parent(parent.tag, ancestors)
    end
  end

  @doc """
  Whether the start tag of an element with the given tag name and attributes ends SVG or
  MathML content around it, so that the browser's HTML parser puts the element in HTML. An
  attribute value is nil when it isn't literal, and then doesn't count, since a nil or false value
  leaves the attribute out.

  ## Examples

      iex> foreign_breakout?("div", [])
      true

      iex> foreign_breakout?("font", [{"color", nil}])
      false
  """
  @spec foreign_breakout?(String.t(), [{String.t(), String.t() | nil}]) :: boolean
  def foreign_breakout?(tag_name, attrs)

  def foreign_breakout?("font", attrs) do
    Enum.any?(attrs, fn {name, value} ->
      value != nil and name in @font_breakout_attrs
    end)
  end

  def foreign_breakout?(tag_name, _attrs), do: foreign_breakout_tag?(tag_name)

  @doc """
  Adds to an element with its normalized tag name, namespace and children context the scopes its
  children find from where they sit, given the ancestors the element itself sits in. Only the
  innermost ancestor is read, so building the ancestors one element at a time costs the same at any
  depth.

  ## Examples

      iex> div = put_scopes(%{tag: "div", namespace: :html, context: :html}, [])
      iex> p = put_scopes(%{tag: "p", namespace: :html, context: :html}, [div])
      iex> p.scopes.p
      0
  """
  @spec put_scopes(map, [ancestor]) :: ancestor
  def put_scopes(%{tag: tag_name, namespace: namespace} = element, ancestors) do
    parent_scopes =
      case ancestors do
        [] -> @no_scopes
        [parent | _ancestors] -> parent.scopes
      end

    target = scope_target(namespace, tag_name)

    {default_boundary?, button_boundary?, list_item_boundary?, marker?} =
      scope_boundary_kind(namespace, tag_name)

    scopes = %{
      a: scope_index(target == :a, marker?, parent_scopes.a),
      button: scope_index(target == :button, default_boundary?, parent_scopes.button),
      dd_dt: scope_index(target == :dd_dt, list_item_boundary?, parent_scopes.dd_dt),
      li: scope_index(target == :li, list_item_boundary?, parent_scopes.li),
      p: scope_index(target == :p, button_boundary?, parent_scopes.p),
      select: scope_index(target == :select, default_boundary?, parent_scopes.select),
      noscript?: target == :noscript or parent_scopes.noscript?
    }

    Map.put(element, :scopes, scopes)
  end

  # The index of the outermost HTML noscript, the one the browser reads as text: the last of the
  # ancestors with the noscript scope, which holds from that noscript inwards.
  defp outermost_noscript_index(ancestors) do
    count =
      ancestors
      |> Enum.take_while(& &1.scopes.noscript?)
      |> Enum.count()

    count - 1
  end

  # Rule 5: table structure and document structure tags anywhere else, then rules 6 to 9.
  defp check_anywhere(tag_name, ancestors) do
    cond do
      table_structure_tag?(tag_name) ->
        case find_in_table_scope(ancestors, @table_cell_tags) do
          nil ->
            {:error, 0, "drops the <#{tag_name}> start tag outside a table"}

          index ->
            {:error, index, "closes the <#{Enum.at(ancestors, index).tag}> before it"}
        end

      document_structure_tag?(tag_name) ->
        dropped_start_tag_error(tag_name)

      true ->
        with :ok <- check_closed_by_tag(tag_name, ancestors) do
          check_closed_p(tag_name, ancestors)
        end
    end
  end

  # Rules 7 to 9: start tags that close an open element of their own kind. The parser handles these
  # before closing a <p>, so they're checked first.
  defp check_closed_by_tag("li", [parent | _rest] = ancestors) do
    closed_ancestor_error(parent.scopes.li, ancestors)
  end

  defp check_closed_by_tag(tag_name, [parent | _rest] = ancestors)
       when tag_name in ["dd", "dt"] do
    closed_ancestor_error(parent.scopes.dd_dt, ancestors)
  end

  defp check_closed_by_tag("button", [parent | _rest] = ancestors) do
    closed_ancestor_error(parent.scopes.button, ancestors)
  end

  defp check_closed_by_tag("a", [parent | _rest] = ancestors) do
    closed_ancestor_error(parent.scopes.a, ancestors)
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
  defp check_closed_p(tag_name, [parent | _rest] = ancestors) do
    if p_closer_tag?(tag_name), do: closed_ancestor_error(parent.scopes.p, ancestors), else: :ok
  end

  # Rule 1: foreign content.
  defp check_in_context(tag_name, attrs, ancestors, context)
       when context in [:annotation_xml, :math, :svg] do
    if foreign_breakout?(tag_name, attrs) do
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
      text_only_html_parent?(parent, ancestors) ->
        {:error, 0, "reads it as text"}

      tag_name == "plaintext" ->
        plaintext_error()

      # Rule 3b.
      tag_name == "image" and html_context_known?(ancestors) ->
        {:error, 0, "renames it to <img>, use <img>"}

      true ->
        check_structure(tag_name, attrs, ancestors)
    end
  end

  # Rule 4: parent-only rules.
  defp check_in_html_parent(tag_name, _attrs, "html", _ancestors) do
    cond do
      html_child?(tag_name) ->
        :ok

      # The parser puts head content into the <head> while the <body> hasn't started yet and into
      # the <body> after it, and the ancestors don't tell which. A <noscript> after the <head> goes
      # into the <body>, which is where a layout usually has it.
      head_child?(tag_name) and tag_name != "noscript" ->
        {:error, 0, "moves it into the <head> or the <body>"}

      tag_name in ["frame", "html"] ->
        dropped_start_tag_error(tag_name)

      true ->
        {:error, 0, "moves it into the <body>"}
    end
  end

  defp check_in_html_parent(tag_name, _attrs, "head", _ancestors) do
    cond do
      head_child?(tag_name) -> :ok
      tag_name in ["body", "frameset"] -> {:error, 0, "closes the <head> before it"}
      tag_name in ["frame", "head", "html"] -> dropped_start_tag_error(tag_name)
      true -> {:error, 0, "moves it into the <body>"}
    end
  end

  defp check_in_html_parent(tag_name, attrs, "table", ancestors) do
    cond do
      table_child?(tag_name) or hidden_input?(tag_name, attrs) -> :ok
      tag_name == "col" -> {:error, 0, "wraps it in a <colgroup>"}
      tag_name in ["td", "th", "tr"] -> {:error, 0, "wraps it in a <tbody>"}
      true -> check_in_table(tag_name, ancestors)
    end
  end

  # A clause per table section tag, so the parent tags all dispatch as function clauses.
  for section_tag <- @table_section_tags do
    defp check_in_html_parent(tag_name, attrs, unquote(section_tag), ancestors),
      do: check_in_table_section(tag_name, attrs, unquote(section_tag), ancestors)
  end

  defp check_in_html_parent(tag_name, attrs, "tr", ancestors) do
    cond do
      table_row_child?(tag_name) or hidden_input?(tag_name, attrs) -> :ok
      table_structure_tag?(tag_name) -> {:error, 0, "closes the <tr> before it"}
      true -> check_in_table(tag_name, ancestors)
    end
  end

  defp check_in_html_parent(tag_name, _attrs, "colgroup", _ancestors) do
    if tag_name in ["col", "template"],
      do: :ok,
      else: {:error, 0, "closes the <colgroup> before it"}
  end

  # A frameset keeps only frames, framesets and noframes. The parser drops any other start tag in it.
  defp check_in_html_parent(tag_name, _attrs, "frameset", _ancestors) do
    if tag_name in ["frame", "frameset", "noframes"],
      do: :ok,
      else: dropped_start_tag_error(tag_name)
  end

  defp check_in_html_parent(tag_name, _attrs, "option", _ancestors)
       when tag_name in ["optgroup", "option"],
       do: {:error, 0, "closes the <option> before it"}

  defp check_in_html_parent(tag_name, _attrs, parent_tag, ancestors) do
    if heading_tag?(tag_name) and heading_tag?(parent_tag),
      do: {:error, 0, "closes the <#{parent_tag}> before it"},
      else: check_anywhere(tag_name, ancestors)
  end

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

      Enum.any?(ancestors, &html?(&1, "template")) ->
        dropped_start_tag_error(tag_name)

      # Named at the outer form, like outside a table, so trusted HTML's check sees it's a template's
      # element the parser acts on.
      form_index = Enum.find_index(ancestors, &html?(&1, "form")) ->
        {:error, form_index, "drops the inner <form> start tag"}

      true ->
        {:error, index,
         "closes the <form> right away and moves its content out of the <#{table_tag}>"}
    end
  end

  defp check_in_table_section(tag_name, attrs, section_tag, ancestors) do
    cond do
      table_section_child?(tag_name) or hidden_input?(tag_name, attrs) ->
        :ok

      tag_name in ["td", "th"] ->
        {:error, 0, "wraps it in a <tr>"}

      tag_name in ["caption", "col", "colgroup" | @table_section_tags] ->
        {:error, 0, "closes the <#{section_tag}> before it"}

      true ->
        check_in_table(tag_name, ancestors)
    end
  end

  defp check_structure(tag_name, attrs, [parent | _rest] = ancestors) do
    cond do
      # Rule 2: template content is parsed in a mode its first element picks, which isn't modelled.
      html?(parent, "template") ->
        :ok

      # Rule 4: <select> content isn't modelled, since customizable select differs across browsers,
      # except what every browser's parser does in it, see check_in_select/3. Past a scope boundary,
      # like a <template>, the parser no longer sees the <select>.
      parent.scopes.select != nil ->
        check_in_select(tag_name, parent, ancestors)

      parent.namespace == :html ->
        check_in_html_parent(tag_name, attrs, parent.tag, ancestors)

      true ->
        check_anywhere(tag_name, ancestors)
    end
  end

  # A <select> or <input> start tag ends the <select> in scope. An <option>, <optgroup> or <hr> one
  # pops the run of elements with implied end tags it's in (a browser without customizable select
  # drops the others, like a <p>, so they never stop it), and the error names the outermost
  # <option> or <optgroup> in it. An <option> one leaves an <optgroup> open.
  defp check_in_select("select", parent, _ancestors),
    do: {:error, parent.scopes.select, "ends the <select> at it and drops the inner one"}

  defp check_in_select("input", parent, _ancestors),
    do: {:error, parent.scopes.select, "closes the <select> before it"}

  defp check_in_select(tag_name, _parent, ancestors)
       when tag_name in ["option", "optgroup", "hr"] do
    {run_tags, closed_tags} =
      if tag_name == "option",
        do: {@implied_end_tags -- ["optgroup"], ["option"]},
        else: {@implied_end_tags, ["option", "optgroup"]}

    closed =
      ancestors
      |> Enum.with_index()
      |> Enum.take_while(fn {ancestor, _index} ->
        ancestor.namespace == :html and ancestor.tag in run_tags
      end)
      |> Enum.filter(fn {ancestor, _index} -> ancestor.tag in closed_tags end)
      |> List.last()

    case closed do
      nil -> :ok
      {ancestor, index} -> {:error, index, "closes the <#{ancestor.tag}> before it"}
    end
  end

  # A table structure tag ends the <select> and gets the treatment it gets anywhere else, since a
  # browser with customizable select reads it in the table cell the <select> sits in, and one without
  # closes the <select> first.
  defp check_in_select(tag_name, _parent, ancestors) when tag_name in @table_structure_tags,
    do: check_anywhere(tag_name, ancestors)

  defp check_in_select(_tag_name, _parent, _ancestors), do: :ok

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

  defp check_text_in_parent("frameset", _ancestors), do: {:error, 0, "drops the text"}

  defp check_text_in_parent(_parent_tag, _ancestors), do: :ok

  defp check_without_ancestors("plaintext"), do: plaintext_error()

  defp check_without_ancestors(_tag_name), do: :ok

  defp closed_ancestor_error(nil, _ancestors), do: :ok

  defp closed_ancestor_error(index, ancestors) do
    {:error, index, "closes the <#{Enum.at(ancestors, index).tag}> before it"}
  end

  defp dropped_start_tag_error(tag_name), do: {:error, 0, "drops the <#{tag_name}> start tag"}

  # The index of the nearest HTML ancestor with one of the given tag names, unless a table scope
  # boundary other than one of them comes first.
  defp find_in_table_scope(ancestors, tag_names, index \\ 0)

  defp find_in_table_scope([], _tag_names, _index), do: nil

  defp find_in_table_scope([ancestor | rest], tag_names, index) do
    cond do
      ancestor.namespace == :html and ancestor.tag in tag_names -> index
      {ancestor.namespace, ancestor.tag} in @table_scope_boundaries -> nil
      true -> find_in_table_scope(rest, tag_names, index + 1)
    end
  end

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

  # A type value is read in any case, as the browser reads it. An input whose type isn't literal
  # counts as hidden, since its type isn't known yet.
  defp hidden_input?("input", attrs) do
    case List.keyfind(attrs, "type", 0) do
      {_name, nil} -> true
      {_name, value} -> String.downcase(value) == "hidden"
      nil -> false
    end
  end

  defp hidden_input?(_tag_name, _attrs), do: false

  defp html?(ancestor, tag_name) do
    ancestor.namespace == :html and ancestor.tag == tag_name
  end

  # Whether the parent is an HTML element the browser reads the content of as text. A <title> is
  # one only in HTML, see html_context_known?/1.
  defp text_only_html_parent?(parent, ancestors) do
    parent.namespace == :html and text_only_parent?(parent.tag) and
      (parent.tag != "title" or html_context_known?(ancestors))
  end

  # Whether the stack shows the element sits in HTML: it reaches the <html>, the <head> or the
  # <body>, or an SVG or MathML element whose HTML integration point the element is in. A template
  # for a part of an SVG image can't see the <svg> another template puts it in, so its root looks
  # like HTML.
  defp html_context_known?(ancestors) do
    Enum.any?(
      ancestors,
      &(html?(&1, "html") or html?(&1, "head") or html?(&1, "body") or &1.namespace != :html)
    )
  end

  defp plaintext_error do
    {:error, nil, "never closes it, so the rest of the page turns into text"}
  end

  # The index of the nearest element a rule looks for in a scope, given the one for the element's
  # parent: the element itself when it's one, none when it bounds the scope, and otherwise the
  # parent's one, a step further away.
  @compile {:inline, scope_index: 3}

  defp scope_index(true, _boundary?, _parent_index), do: 0

  defp scope_index(false, true, _parent_index), do: nil

  defp scope_index(false, false, nil), do: nil

  defp scope_index(false, false, parent_index), do: parent_index + 1

  # HTML whitespace: tab, line feed, form feed, carriage return and space.
  defp whitespace?(<<char, rest::binary>>) when char in [?\t, ?\n, ?\f, ?\r, ?\s],
    do: whitespace?(rest)

  defp whitespace?(<<>>), do: true

  defp whitespace?(_text), do: false
end
