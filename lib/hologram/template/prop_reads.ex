defmodule Hologram.Template.PropReads do
  @moduledoc false

  # Records, next to each prop expression of a component node, the names of the props and derived
  # fields of the template's own module that the expression reads, so that a renderer can tell
  # whether the prop rests on a field that isn't ready. A prop that reads none of them is left as it
  # is, which keeps the DOM of most templates free of any record.

  alias Hologram.Compiler.AST

  # The names of the fields read, or :all when the reads can't be told apart.
  @type reads :: :all | MapSet.t(atom)

  # The variables a template binds itself, in its loops and conditions, with what each was bound
  # from. Any other variable holds no field.
  @type scope :: %{atom => reads}

  @no_reads MapSet.new()

  @doc """
  Adds the names of the fields read to each prop expression in the given DOM AST, as the third
  element of the prop's tuple: a sorted list of names, or :all for an expression that takes the
  whole vars. Nothing is added where only the fields in unrecorded_names are read.

  ## Examples

      iex> ast = Hologram.Template.dom_ast("<MyComponent title={@title} />")
      iex> [{:{}, _meta, [:component, _module, props, []]}] = record(ast, [])
      iex> [{:{}, [], ["title", _value, [:title]]} | _rest] = props
  """
  @spec record(AST.t(), Enumerable.t(atom)) :: AST.t()
  def record(dom_ast, unrecorded_names) do
    record_node(dom_ast, %{}, MapSet.new(unrecorded_names))
  end

  @doc """
  Adds the names of the fields read to each prop expression in the given DOM AST of a template
  written in the given module, which is nil outside a module.

  Plain state and page params are always ready, so they aren't recorded. A name that isn't declared
  yet is recorded, since it may be a prop or a derived field declared below the template. When it's
  state or a param declared below, the record changes nothing, as such a name is always ready.
  Nothing is recorded outside a component or a page, where there are no fields.
  """
  @spec record_in_module(AST.t(), module | nil) :: AST.t()
  def record_in_module(dom_ast, module) do
    if has_fields?(module) do
      record(dom_ast, declared_names(module, :__params__) ++ declared_names(module, :__state__))
    else
      dom_ast
    end
  end

  # A generator's pattern is bound after the generator's source ran, so a variable in the source is
  # the outer one. What the pattern takes a value by is read by all its variables.
  defp bind_generator(scope, pattern, source) do
    scope = bind_matches(scope, source)

    bound_reads = reads([source | pattern_selectors(pattern)], scope)

    pattern
    |> pattern_vars()
    |> Enum.reduce(scope, &Map.put(&2, &1, bound_reads))
  end

  # A match anywhere in a condition binds its variables for what follows. All of them are taken to
  # read what the whole condition reads, on top of what they read before.
  defp bind_matches(scope, expr) do
    expr_reads = reads(expr, scope)

    expr
    |> match_patterns()
    |> Enum.flat_map(&pattern_vars/1)
    |> Enum.reduce(scope, fn name, acc ->
      Map.update(acc, name, expr_reads, &union(&1, expr_reads))
    end)
  end

  defp bind_qualifier({:<-, _meta, [pattern, source]}, scope) do
    bind_generator(scope, pattern, source)
  end

  defp bind_qualifier({:<<>>, _meta, segments} = bitstring, scope) do
    case List.last(segments) do
      {:<-, _arrow_meta, [pattern, source]} ->
        patterns = List.replace_at(segments, -1, pattern)
        bind_generator(scope, patterns, source)

      _segment ->
        bind_matches(scope, bitstring)
    end
  end

  defp bind_qualifier(filter, scope), do: bind_matches(scope, filter)

  defp declared_names(module, attribute) do
    module
    |> Module.get_attribute(attribute, [])
    |> Enum.map(&elem(&1, 0))
  end

  defp has_fields?(nil), do: false

  defp has_fields?(module) do
    Module.open?(module) &&
      (Module.has_attribute?(module, :__props__) || Module.has_attribute?(module, :__params__))
  end

  defp match_patterns(expr) do
    {_expr, patterns} =
      Macro.prewalk(expr, [], fn
        {name, _meta, [pattern, _value]} = match, acc when name in [:=, :destructure] ->
          {match, [pattern | acc]}

        node, acc ->
          {node, acc}
      end)

    patterns
  end

  # What tells which part of the source the variables of a pattern are bound to: the specs of
  # bitstring segments and the keys of maps.
  defp pattern_selectors(pattern) do
    {_pattern, selectors} =
      Macro.prewalk(pattern, [], fn
        {:"::", _meta, [_segment, spec]} = node, acc -> {node, [spec | acc]}
        {:%{}, _meta, pairs} = node, acc -> {node, Enum.map(pairs, &elem(&1, 0)) ++ acc}
        node, acc -> {node, acc}
      end)

    selectors
  end

  # A pinned variable and a size in a bitstring segment are read, not bound, and so are the
  # variables of a guard. What is kept goes back in a list, as the walk goes on with the children of
  # what it gets.
  defp pattern_vars(pattern) do
    {_pattern, names} =
      Macro.prewalk(pattern, [], fn
        {:^, _meta, [_pinned]}, acc -> {nil, acc}
        {:when, _meta, [guarded, _guard]}, acc -> {[guarded], acc}
        {:"::", _meta, [segment, _spec]}, acc -> {[segment], acc}
        {name, _meta, context}, acc when is_atom(name) and is_atom(context) -> {nil, [name | acc]}
        node, acc -> {node, acc}
      end)

    names
  end

  # What a variable bound in an expression itself reads is read by the expression too, so only the
  # variables bound around it are looked up. One bound in it under the name of such a variable is
  # taken for that variable.
  defp reads({{:., _dot_meta, [{:vars, _vars_meta, context}, name]}, _meta, []}, scope)
       when is_atom(context) and is_atom(name) do
    Map.get(scope, :vars, MapSet.new([name]))
  end

  # A loop variable of this name hides the template's vars.
  defp reads({:vars, _meta, context}, scope) when is_atom(context) do
    Map.get(scope, :vars, :all)
  end

  defp reads(
         {{:., _dot_meta, [{:__aliases__, _alias_meta, [:Kernel]}, name]}, _meta, args},
         _scope
       )
       when (name == :binding and is_list(args)) or (name == :dbg and args == []) do
    :all
  end

  defp reads({:binding, _meta, args}, _scope) when is_list(args), do: :all

  defp reads({:dbg, _meta, []}, _scope), do: :all

  # A piped dbg is given the left side, so it isn't the one that takes the whole vars.
  defp reads({:|>, _meta, [left, {:dbg, _dbg_meta, []}]}, scope), do: reads(left, scope)

  defp reads(
         {:|>, _meta,
          [left, {{:., _dot_meta, [{:__aliases__, _alias_meta, [:Kernel]}, :dbg]}, _dbg_meta, []}]},
         scope
       ) do
    reads(left, scope)
  end

  defp reads({name, _meta, context}, scope) when is_atom(name) and is_atom(context) do
    Map.get(scope, name, @no_reads)
  end

  defp reads({fun, _meta, args}, scope) when is_list(args), do: reads([fun | args], scope)

  defp reads({left, right}, scope), do: reads([left, right], scope)

  defp reads(nodes, scope) when is_list(nodes) do
    Enum.reduce(nodes, @no_reads, &union(&2, reads(&1, scope)))
  end

  defp reads(_literal, _scope), do: @no_reads

  defp record_blocks(blocks, scope, unrecorded) do
    Enum.map(blocks, fn {name, nodes} -> {name, record_node(nodes, scope, unrecorded)} end)
  end

  defp record_node(nodes, scope, unrecorded) when is_list(nodes) do
    Enum.map(nodes, &record_node(&1, scope, unrecorded))
  end

  defp record_node({:__block__, meta, nodes}, scope, unrecorded) do
    {:__block__, meta, record_node(nodes, scope, unrecorded)}
  end

  # A dynamic tag may turn out to be a component, so what it is given may be props.
  defp record_node({:{}, meta, [type, tag, props, children]}, scope, unrecorded)
       when type in [:component, :dynamic_tag] do
    recorded_props = Enum.map(props, &record_prop(&1, scope, unrecorded))

    {:{}, meta, [type, tag, recorded_props, record_node(children, scope, unrecorded)]}
  end

  defp record_node({:{}, meta, [:element, tag, attributes, children]}, scope, unrecorded) do
    {:{}, meta, [:element, tag, attributes, record_node(children, scope, unrecorded)]}
  end

  defp record_node({:{}, meta, [:loop_item, source, children]}, scope, unrecorded) do
    {:{}, meta, [:loop_item, source, record_node(children, scope, unrecorded)]}
  end

  defp record_node({:public_comment, children}, scope, unrecorded) do
    {:public_comment, record_node(children, scope, unrecorded)}
  end

  defp record_node({:for, meta, args}, scope, unrecorded) do
    {qualifiers, [blocks]} = Enum.split(args, -1)
    inner_scope = Enum.reduce(qualifiers, scope, &bind_qualifier/2)
    recorded_blocks = record_blocks(blocks, inner_scope, unrecorded)

    {:for, meta, List.replace_at(args, -1, recorded_blocks)}
  end

  defp record_node({:if, meta, [condition, blocks]}, scope, unrecorded) do
    inner_scope = bind_matches(scope, condition)

    {:if, meta, [condition, record_blocks(blocks, inner_scope, unrecorded)]}
  end

  defp record_node(node, _scope, _unrecorded), do: node

  # The names the framework gives a meaning of its own ($key, $ref and the events) set no prop.
  defp record_prop({"$" <> _name, _value} = prop, _scope, _unrecorded), do: prop

  defp record_prop({name, value} = prop, scope, unrecorded) do
    case recorded(value, scope, unrecorded) do
      [] -> prop
      names -> {:{}, [], [name, value, names]}
    end
  end

  # An event with modifiers.
  defp record_prop(prop, _scope, _unrecorded), do: prop

  defp recorded(value, scope, unrecorded) do
    case reads(value, scope) do
      :all ->
        :all

      names ->
        names
        |> MapSet.difference(unrecorded)
        |> Enum.sort()
    end
  end

  defp union(:all, _reads), do: :all

  defp union(_reads, :all), do: :all

  defp union(reads_1, reads_2), do: MapSet.union(reads_1, reads_2)
end
