defmodule Hologram.Migration.Compactor do
  @moduledoc false

  # Rewrites the migration draft's text to the end state of what it changes, so a member added,
  # renamed twice and then made required reads as the one line that adds it required. The draft
  # grows a section per generator run, and the dev database applied each step in turn. Production
  # runs the compacted lines instead, so each rule merges statements only where the rows end
  # alike, and a case the rules don't cover stays as written.
  #
  # The text is read as the formatter reads it, comments included, and the module body is
  # rewritten in its code tree, so comments and hand-written code stay. Statements other than
  # migration ops, like functions and attributes, stay in place. A draft the rules can't read
  # safely - an op hidden in other code, an alias that could respell an entity type, an op whose
  # member name isn't a literal atom, a question - is left as it is.
  #
  # Members, within one entity type, to a fixpoint:
  #
  #   1. rename X->Y then rename Y->Z: rename X->Z, or nothing when Z is X
  #   2. add X then rename X->Y: add Y
  #   3. add X then update X: the update's options merge into the add, the later winning, when the
  #      rows the add and the update fill end as the merged add fills them (see merge_add_update/3)
  #   4. add X ... delete X: the add, its updates and renames, and the delete all go
  #   5. update X twice, with no add of X above: merged into the first, on the same terms
  #   6. an update_entity_type block left empty goes, and a create_entity_type block left empty
  #      becomes the plain create
  #
  # Entity types, to the same fixpoint:
  #
  #   7. create T do ... end, then update_entity_type T: the update's members move to the end of
  #      the create block, where the member rules apply to them
  #   8. create T, then rename T->U: the create names U, and so do T's blocks between them
  #   9. create T ... delete T: every statement on T goes
  #  10. update_entity_type T twice: the second block's members move to the end of the first
  #  11. rename T->U then rename U->V: rename T->V, or nothing when V is T
  #
  # Every rule needs the statements between the two it merges to leave the member alone: none of
  # them names it, under any name the rule handles, in any entity type, and none creates, renames
  # or deletes its entity type. Options moving up to an earlier statement need more, see
  # moves_clear?/2, and every edit needs the file's fills to keep their defaults and its fills and
  # casts to stay apart, see chunks_clear?/4.

  alias Hologram.DB.Mapper
  alias Hologram.Migration

  @member_ops %{
    add_attribute: {:add, :attribute},
    add_relationship: {:add, :relationship},
    delete_attribute: {:delete, :attribute},
    delete_relationship: {:delete, :relationship},
    rename_attribute: {:rename, :attribute},
    rename_relationship: {:rename, :relationship},
    update_attribute: {:update, :attribute},
    update_relationship: {:update, :relationship}
  }

  @block_ops [:create_entity_type, :update_entity_type]

  @empty_edit %{drop: [], move: %{}, replace: %{}, retype: %{}}

  @defs [:def, :defmacro, :defmacrop, :defp]

  @line_meta [:closing, :column, :do, :end, :end_of_expression, :last, :line, :newlines, :parens]

  # The attribute rules a fill's values are checked against, see FillCheck.
  @rule_keys [:format, :in, :length, :max, :max_length, :min, :min_length]

  @type_ops [:create_entity_type, :delete_entity_type, :rename_entity_type]

  # As Code.format_string!/2 reads the text it formats, so printing it back changes nothing the
  # rules didn't change.
  @to_quoted_opts [
    unescape: false,
    literal_encoder: &__MODULE__.encode_literal/2,
    token_metadata: true,
    emit_warnings: false
  ]

  @doc """
  Returns the given migration draft text compacted, printed with the given formatter options, or
  the text as it is when no rule applies or the draft can't be read safely.
  """
  @spec compact(String.t(), keyword) :: String.t()
  def compact(source, formatter_opts) do
    with {:ok, ast, comments} <- parse(source),
         {:ok, items, rebuild} <- read_draft(ast),
         comment_lines = MapSet.new(comments, & &1.line),
         {compacted, [_range | _ranges] = removed} <- compact_items(items, [], comment_lines) do
      compacted
      |> rebuild.()
      |> print(kept_comments(comments, removed), formatter_opts)
    else
      _not_compacted -> source
    end
  end

  @doc """
  Returns the given migration draft text with the last segment of its migration module's name
  replaced by the given one, its module's code naming it or a module nested in it in full naming
  the new one, and an alias of it with no `as:` given one with the old last segment, so code using
  the short name still reaches it - also outside the module, as in an alias above it - printed
  with the given formatter options as `compact/2` prints, so comments and hand-written code stay,
  and the new module name - or :error when the text holds no migration module.
  """
  @spec rename_module(String.t(), String.t(), keyword) :: {:ok, String.t(), module} | :error
  # sobelow_skip ["DOS.StringToAtom", "DOS.ModuleConcat"]
  def rename_module(source, last_segment, formatter_opts) do
    with {:ok, ast, comments} <- parse(source),
         forms = statements(ast),
         index when index != nil <- Enum.find_index(forms, &migration_module?/1),
         {:defmodule, meta, [{:__aliases__, alias_meta, segments}, body]} <- Enum.at(forms, index),
         true <- Enum.all?(segments, &is_atom/1),
         [_last | namespace] <- Enum.reverse(segments) do
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      new_segments = Enum.reverse([String.to_atom(last_segment) | namespace])

      {_prefix, root} = split_root(segments)
      {_prefix, new_root} = split_root(new_segments)

      body =
        body
        |> keep_module_alias(root)
        |> rename_references(root, new_root)

      module = {:defmodule, meta, [{:__aliases__, alias_meta, new_segments}, body]}

      # The file's other forms, as an alias above the module that its code uses, name the new
      # module too, since the old one is gone once the draft is finalized.
      new_forms =
        forms
        |> Enum.map(&rename_references(&1, root, new_root))
        |> List.replace_at(index, module)

      text =
        ast
        |> block(new_forms)
        |> print(comments, formatter_opts)

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      {:ok, text, Module.concat(new_segments)}
    else
      _unreadable -> :error
    end
  end

  @doc false
  @spec encode_literal(term, keyword) :: {:ok, Macro.t()}
  def encode_literal(literal, meta), do: {:ok, {:__block__, meta, [literal]}}

  # Statements the rules leave alone between the two they merge: no entity type op on the type,
  # and no mention of the given member names, or of the _id column a relationship of one reads as.
  defp clear?(between, entry, names) do
    not Enum.any?(between, &(type_op_on?(&1, entry.type) or mentions?(&1, names)))
  end

  # Returns the compacted items and the line ranges of the statements the rules removed.
  defp compact_items(items, removed, comment_lines) do
    case find_edit(entries(items, comment_lines)) do
      nil ->
        {items, removed}

      edit ->
        {items, ranges} = apply_edit(items, edit)
        compact_items(items, ranges ++ removed, comment_lines)
    end
  end

  # A literal, a pinned one included, means the same anywhere in the file.
  defp constant?({:^, _meta, [value]}), do: constant?(value)

  defp constant?(value) do
    value
    |> strip_literals()
    |> Macro.quoted_literal?()
  end

  # Whether a comment stands inside the given statement, as inside a backfill's function. The
  # comments of a statement merged away go with it, and its options moving to another statement
  # lose their lines (see strip_lines/1), so such a comment would be lost, and it stays.
  defp commented?(ast, comment_lines) do
    {first, last} = line_range(ast)
    Enum.any?(first..last//1, &MapSet.member?(comment_lines, &1))
  end

  defp contains?(ast, fun) do
    ast
    |> Macro.prewalk(false, fn node, found? -> {node, found? or fun.(node)} end)
    |> elem(1)
  end

  defp contains_op?(ast) do
    contains?(ast, fn
      {name, _meta, args} when is_atom(name) and is_list(args) -> op?(name)
      _node -> false
    end)
  end

  defp entries(items, comment_lines) do
    items
    |> Enum.with_index()
    |> Enum.flat_map(fn {item, index} -> item_entries(item, index, comment_lines) end)
  end

  defp find_edit(entries) do
    indexed = Enum.with_index(entries)

    Enum.find_value(rules(), fn rule ->
      Enum.find_value(indexed, fn {entry, index} -> checked_edit(rule, entry, index, entries) end)
    end)
  end

  # The ops of a migration file render in chunks, and a required column's fill takes the default
  # its chunk leaves rather than the one its op sees (see Hologram.Migration.Renderer.render/3). An
  # edit can join, split or move chunks below its first statement - the ones above stay, as the
  # ops place into chunks from the top. So it changes no fill's default when no update below its
  # first statement changes a default, other than the ones it merges away. A default it moves up
  # lands in the chunk of the statement it merges into, so it also needs no statement above that
  # one on the member, like a fill that would read it.
  defp chunks_clear?(edit, entry, index, entries) do
    below = Enum.drop(entries, index + 1)
    {dropped, kept} = Enum.split_with(below, &(&1.id in edit.drop))

    not Enum.any?(kept, &default_change?/1) and
      not (entry.class == :member and Map.has_key?(edit.replace, entry.id) and
             Enum.any?(dropped, &default_change?/1) and member_named_above?(entries, index, entry)) and
      joined_chunks_clear?(edit, entries)
  end

  # A statement that cuts the chunks - a rename, an op that fills or retargets apart, an entity
  # type op - joins the chunks around it when it goes, and two updates landing in one chunk render
  # as one change: a column made required and then optional again fills no nils, a type changed
  # and changed back casts nothing, a column added required to a type's rows and then made optional
  # fills them with nothing. So an edit dropping one needs at most one update or add filling rows
  # left in the file, counting ops the rules don't read, wherever they stand - the chunk it joins
  # from above can start above its first statement.
  defp joined_chunks_clear?(edit, entries) do
    {dropped, kept} = Enum.split_with(entries, &(&1.id in edit.drop))

    not Enum.any?(dropped, &cuts_chunks?/1) or Enum.count(kept, &changes_rows?/1) < 2
  end

  defp cuts_chunks?(%{class: :member} = entry) do
    entry.action == :rename or has?(entry, :backfill) or
      (entry.action == :update and entry.kind == :relationship)
  end

  defp cuts_chunks?(_entry), do: true

  defp changes_rows?(%{class: :member, action: :update}), do: true

  # An entity type created has no rows to fill.
  defp changes_rows?(%{class: :member, action: :add, kind: :attribute} = entry) do
    entry.block == :update_entity_type and fills_with_default?(entry)
  end

  defp changes_rows?(entry), do: entry.class == :op

  defp default_change?(entry) do
    entry.class == :member and entry.action == :update and has?(entry, :default)
  end

  defp member_named_above?(entries, index, entry) do
    entries
    |> Enum.take(index)
    |> Enum.any?(&(member_on?(&1, entry) and entry.name in [&1.name, Map.get(&1, :to)]))
  end

  defp checked_edit(rule, entry, index, entries) do
    with %{} = edit <- rule.(entry, index, entries),
         edit = Map.merge(@empty_edit, edit),
         true <- chunks_clear?(edit, entry, index, entries) do
      edit
    else
      _no_edit -> nil
    end
  end

  defp has?(entry, key), do: List.keymember?(entry.opts, key, 0)

  defp item_entries(%{kind: :block} = item, index, comment_lines) do
    item =
      Map.merge(item, %{
        commented?: block_commented?(item, comment_lines),
        ends_commented?: block_ends_commented?(item, comment_lines)
      })

    header =
      if item.op == :create_entity_type,
        do: [
          %{
            id: {index, :header},
            class: :type_op,
            types: [item.type],
            block_ends_commented?: item.ends_commented?,
            ast: item.type_ast
          }
        ],
        else: []

    members =
      item.members
      |> Enum.with_index()
      |> Enum.map(fn {ast, member_index} ->
        member_entry(ast, {index, member_index}, item, comment_lines)
      end)

    header ++ members
  end

  defp item_entries(%{kind: :statement, node: node}, index, _comment_lines) do
    [statement_entry(node, {index})]
  end

  defp member_entry({name, _meta, args} = ast, id, item, comment_lines) do
    entry = %{
      id: id,
      class: :op,
      type: item.type,
      block: item.op,
      block_commented?: item.commented?,
      block_ends_commented?: item.ends_commented?,
      ast: ast
    }

    case Map.fetch(@member_ops, name) do
      {:ok, {action, kind}} ->
        {:ok, parsed} = parse_member(action, args)

        entry
        |> Map.merge(parsed)
        |> Map.merge(%{
          commented?: commented?(ast, comment_lines),
          class: :member,
          action: action,
          kind: kind
        })

      :error ->
        entry
    end
  end

  # Whether a comment stands inside the given block, or right above it, where it describes the
  # block. A block whose members move to another one keeps its place for such a comment, see
  # move_block/4.
  defp block_commented?(item, comment_lines) do
    node = item_node(item)
    {first, _last} = line_range(node)

    commented?(node, comment_lines) or MapSet.member?(comment_lines, first - 1)
  end

  # Whether a comment stands below the given block's last member, before its end, or anywhere in
  # a block with no members. The members moving in come after it, so it would read as about them.
  # Members moved in before carry no lines, so the last member with lines counts.
  defp block_ends_commented?(item, comment_lines) do
    {first, last} = line_range(item_node(item))
    member_ends = Enum.map(item.members, &elem(line_range(&1), 1))
    after_members = Enum.max([first | member_ends])

    Enum.any?((after_members + 1)..last//1, &MapSet.member?(comment_lines, &1))
  end

  defp member_on?(entry, other) do
    entry.class == :member and entry.type == other.type and entry.kind == other.kind
  end

  # Whether the given statement names any of the given members, as an atom or a bare name anywhere
  # in it - a field in another member's backfill or a path through a relationship included.
  # A name ending in _id can be the column of a to-one named without it, so that to-one mentions
  # the name too.
  defp mentions?(entry, names) do
    strings = Enum.flat_map(names, &[Atom.to_string(&1), "#{&1}_id"])

    named? = fn atom ->
      string = Atom.to_string(atom)
      string in strings or "#{string}_id" in strings
    end

    contains?(entry.ast, fn
      atom when is_atom(atom) -> named?.(atom)
      {name, _meta, _args} when is_atom(name) -> named?.(name)
      _node -> false
    end)
  end

  # The first statement below the given one about the given member of its entity type, with its
  # index, and the statements between them.
  defp next_on(entries, index, entry, name) do
    found =
      entries
      |> Enum.with_index()
      |> Enum.drop(index + 1)
      |> Enum.find(fn {other, _other_index} ->
        member_on?(other, entry) and other.name == name
      end)

    case found do
      nil -> nil
      {other, other_index} -> {other, Enum.slice(entries, (index + 1)..(other_index - 1)//1)}
    end
  end

  defp op?(name) do
    Keyword.has_key?(Migration.locals_without_parens(), name) or
      name in [:delete_role_grants, :update_entity_type]
  end

  defp option(entry, key) do
    case List.keyfind(entry.opts, key, 0) do
      {^key, {_key_ast, value}} -> value
      nil -> nil
    end
  end

  defp parse(source) do
    {ast, comments} = Code.string_to_quoted_with_comments!(source, @to_quoted_opts)
    {:ok, ast, comments}
  rescue
    _error -> :error
  end

  # An alias of the module with no as: binds its last segment, which the renamed module's alias
  # wouldn't, so it gets as: with that segment and code using the short name still reaches it.
  defp keep_alias_name(
         {:alias, meta, [{:__aliases__, _alias_meta, names} = target | rest]} = node,
         root
       )
       when rest == [] or (tl(rest) == [] and is_list(hd(rest))) do
    {_prefix, segments} = split_root(names)
    opts = List.first(rest, [])

    if segments == root and not Enum.any?(opts, &as_option?/1) do
      as = {{:__block__, [format: :keyword], [:as]}, {:__aliases__, [], [List.last(root)]}}
      {:alias, meta, [target, [as | opts]]}
    else
      node
    end
  end

  # So does an alias of an atom naming the module, as alias :"Elixir.MyApp.Migrations.Draft".
  defp keep_alias_name(
         {:alias, meta, [{:__block__, _atom_meta, [module]} = target | rest]} = node,
         root
       )
       when is_atom(module) and (rest == [] or (tl(rest) == [] and is_list(hd(rest)))) do
    opts = List.first(rest, [])

    if module_names(module) == Enum.map(root, &Atom.to_string/1) and
         not Enum.any?(opts, &as_option?/1) do
      as = {{:__block__, [format: :keyword], [:as]}, {:__aliases__, [], [List.last(root)]}}
      {:alias, meta, [target, [as | opts]]}
    else
      node
    end
  end

  # A grouped alias binds the last segment of each of its members, so a member naming the module,
  # or a module nested in it, gets an alias of its own, which the clause above and rename_alias/3
  # then rewrite as they rewrite any alias. A grouped import or require of a module nested in it
  # gets its own the same way, for rename_alias/3.
  defp keep_alias_name({:__block__, meta, statements}, root) when is_list(statements) do
    {:__block__, meta, Enum.flat_map(statements, &split_group(&1, root))}
  end

  defp keep_alias_name(node, _root), do: node

  # Inside the module, __MODULE__ names the new one, whose last segment its alias would bind. Not
  # inside a module nested in it, where __MODULE__ names that module, or inside a quote.
  defp keep_module_alias({form, _meta, _args} = node, _root) when form in [:defmodule, :quote],
    do: node

  defp keep_module_alias(
         {:alias, meta, [{:__MODULE__, _module_meta, context} = target | rest]} = node,
         root
       )
       when is_atom(context) do
    with_as(node, meta, target, rest, root)
  end

  defp keep_module_alias({form, meta, args}, root) when is_list(args) do
    {keep_module_alias(form, root), meta, Enum.map(args, &keep_module_alias(&1, root))}
  end

  defp keep_module_alias({left, right}, root) do
    {keep_module_alias(left, root), keep_module_alias(right, root)}
  end

  defp keep_module_alias(list, root) when is_list(list),
    do: Enum.map(list, &keep_module_alias(&1, root))

  defp keep_module_alias(node, _root), do: node

  defp with_as(node, meta, target, rest, root) do
    opts = List.first(rest, [])

    if alias_opts?(rest) and not Enum.any?(opts, &as_option?/1) do
      as = {{:__block__, [format: :keyword], [:as]}, {:__aliases__, [], [List.last(root)]}}
      {:alias, meta, [target, [as | opts]]}
    else
      node
    end
  end

  defp alias_opts?(rest), do: rest == [] or (tl(rest) == [] and is_list(hd(rest)))

  defp split_group(
         {op, _meta,
          [
            {{:., _dot_meta, [{:__aliases__, _alias_meta, names}, :{}]}, _group_meta, members}
            | _rest
          ]} =
           node,
         root
       )
       when op in [:alias, :import, :require] and is_list(names) and is_list(members) do
    {_prefix, segments} = split_root(names)
    own? = &own_member?(&1, segments, root)

    # A group under the module itself names the new one once its prefix is renamed.
    if List.starts_with?(segments, root) or not Enum.any?(members, own?) do
      [node]
    else
      split_runs(node, own?)
    end
  end

  defp split_group(statement, _root), do: [statement]

  defp own_member?({:__aliases__, _meta, member_names}, segments, root)
       when is_list(member_names) do
    List.starts_with?(segments ++ member_names, root)
  end

  defp own_member?(_member, _segments, _root), do: false

  # The pieces keep the members' order, as a later member binding the same name wins, and each
  # its first member's line, which the comments above it go with. A run of the group closes at its
  # last member's line when a piece follows it, so that piece's comments don't stay inside its
  # braces. Only the last piece keeps the blank line after the group.
  defp split_runs(
         {_op, meta, [{{:., _dot_meta, _args}, _group_meta, members} | _rest]} = node,
         own?
       ) do
    runs = Enum.chunk_by(members, own?)
    last_index = length(runs) - 1

    runs
    |> Enum.with_index()
    |> Enum.flat_map(fn {run, index} -> run_pieces(node, run, index < last_index, own?) end)
    |> List.update_at(-1, &keep_end_of_expression(&1, meta))
  end

  defp keep_end_of_expression({op, piece_meta, args}, meta) do
    case Keyword.fetch(meta, :end_of_expression) do
      {:ok, end_of_expression} ->
        {op, Keyword.put(piece_meta, :end_of_expression, end_of_expression), args}

      :error ->
        {op, piece_meta, args}
    end
  end

  defp run_pieces(
         {op, meta, [{{:., dot_meta, [prefix, :{}]}, group_meta, _members} | rest]},
         [first | _more] = run,
         followed?,
         own?
       ) do
    if own?.(first) do
      Enum.map(run, &own_piece(&1, op, meta, prefix, rest))
    else
      run_group_meta = if followed?, do: run_meta(group_meta, run), else: group_meta
      group = {{:., dot_meta, [prefix, :{}]}, run_group_meta, run}
      [{op, piece_meta(meta, member_meta(first)), [group | rest]}]
    end
  end

  defp own_piece(
         {:__aliases__, member_meta, member_names},
         op,
         meta,
         {:__aliases__, _meta, names},
         rest
       ) do
    {op, piece_meta(meta, member_meta),
     [{:__aliases__, member_meta, names ++ member_names} | rest]}
  end

  defp run_meta(group_meta, run) do
    line =
      run
      |> List.last()
      |> member_meta()
      |> Keyword.get(:line)

    case Keyword.fetch(group_meta, :closing) do
      {:ok, closing} when is_integer(line) ->
        Keyword.put(group_meta, :closing, Keyword.put(closing, :line, line))

      _no_line ->
        group_meta
    end
  end

  defp member_meta({_name, meta, _args}) when is_list(meta), do: meta

  defp member_meta(_member), do: []

  defp piece_meta(meta, member_meta) do
    meta
    |> Keyword.delete(:end_of_expression)
    |> Keyword.put(:line, Keyword.get(member_meta, :line, meta[:line]))
  end

  defp as_option?({{:__block__, _meta, [:as]}, _value}), do: true

  defp as_option?(_pair), do: false

  # Code naming the module in full, as a capture of its own helper might, or a module nested in it,
  # names the new one, keeping a leading Elixir segment.
  defp rename_alias({:__aliases__, meta, names} = node, segments, new_segments)
       when is_list(names) do
    {prefix, rest} = split_root(names)

    if List.starts_with?(rest, segments) do
      {:__aliases__, meta, prefix ++ new_segments ++ Enum.drop(rest, length(segments))}
    else
      node
    end
  end

  # A remote call or capture through an atom naming the module, or a module nested in it, as
  # :"Elixir.MyApp.Migrations.Draft".label(x), names the new one, and so does a delegation to such
  # an atom. An atom anywhere else is data.
  defp rename_alias(
         {:., dot_meta, [{:__block__, atom_meta, [module]}, function]},
         segments,
         new_segments
       )
       when is_atom(module) and is_atom(function) do
    {:., dot_meta,
     [{:__block__, atom_meta, [rename_atom(module, segments, new_segments)]}, function]}
  end

  # An alias, import or require of such an atom names the new one, keeping its as:.
  defp rename_alias(
         {op, meta, [{:__block__, atom_meta, [module]} | rest]},
         segments,
         new_segments
       )
       when op in [:alias, :import, :require] and is_atom(module) do
    {op, meta, [{:__block__, atom_meta, [rename_atom(module, segments, new_segments)]} | rest]}
  end

  defp rename_alias({:defdelegate, meta, [head, opts]}, segments, new_segments)
       when is_list(opts) do
    opts =
      Enum.map(opts, fn
        {{:__block__, _key_meta, [:to]} = key, {:__block__, atom_meta, [module]}}
        when is_atom(module) ->
          {key, {:__block__, atom_meta, [rename_atom(module, segments, new_segments)]}}

        pair ->
          pair
      end)

    {:defdelegate, meta, [head, opts]}
  end

  defp rename_alias(node, _segments, _new_segments), do: node

  # sobelow_skip ["DOS.ModuleConcat"]
  defp rename_atom(module, segments, new_segments) do
    names = module_names(module)

    if List.starts_with?(names, Enum.map(segments, &Atom.to_string/1)) do
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      Module.concat(new_segments ++ Enum.drop(names, length(segments)))
    else
      module
    end
  end

  # The segments of an Elixir module atom's name, as ["MyApp", "Trip"] for MyApp.Trip, or none for
  # an atom that names no Elixir module, as :erlang.
  defp module_names(module) do
    names =
      module
      |> Atom.to_string()
      |> String.split(".")

    case names do
      ["Elixir" | segments] -> segments
      _other -> []
    end
  end

  # Code naming the module, or a module nested in it, names the new one, and an alias of it keeps
  # the short name it binds.
  defp rename_references(ast, root, new_root) do
    ast
    |> Macro.prewalk(&keep_alias_name(&1, root))
    |> Macro.prewalk(&rename_alias(&1, root, new_root))
  end

  defp rules do
    [
      &merge_renames/3,
      &rename_add/3,
      &drop_added_deleted/3,
      &merge_add_update/3,
      &merge_updates/3,
      &drop_created_deleted/3,
      &merge_type_renames/3,
      &create_renamed/3,
      &merge_into_create/3,
      &merge_update_blocks/3
    ]
  end

  # A leading Elixir segment spells the same module, so Elixir.MyApp.Trip is MyApp.Trip.
  defp split_root([Elixir | segments]) when segments != [], do: {[Elixir], segments}

  defp split_root(segments), do: {[], segments}

  defp statement_entry({op, _meta, args} = node, id) when op in @type_ops do
    %{id: id, class: :type_op, types: Enum.map(args, &type_name/1), ast: node}
  end

  defp statement_entry(node, id) do
    class = if contains_op?(node), do: :op, else: :other
    %{id: id, class: class, ast: node}
  end

  # A block of statements, told apart from a literal's wrapper (see encode_literal/2) by holding
  # other than one literal.
  defp statements({:__block__, _meta, [literal]} = node) when not is_tuple(literal), do: [node]

  defp statements({:__block__, _meta, [{_left, _right}]} = node), do: [node]

  defp statements({:__block__, _meta, statements}) when is_list(statements), do: statements

  defp statements(node), do: [node]

  defp strip_literals(ast) do
    Macro.prewalk(ast, fn
      {:__block__, _meta, [literal]} -> literal
      node -> node
    end)
  end

  # A leading Elixir segment spells the same module, so Elixir.MyApp.Trip is MyApp.Trip.
  defp type_name({:__aliases__, meta, [Elixir | segments]}) when segments != [],
    do: alias_name({:__aliases__, meta, segments})

  defp type_name({:__aliases__, _meta, _segments} = ast), do: alias_name(ast)

  defp type_name(ast) do
    ast
    |> strip_literals()
    |> Macro.to_string()
  end

  defp alias_name({:__aliases__, _meta, segments} = ast) do
    if Enum.all?(segments, &is_atom/1),
      do: Enum.map_join(segments, ".", &to_string/1),
      else: Macro.to_string(ast)
  end

  defp type_op_on?(entry, type) do
    entry.class == :type_op and type in entry.types
  end

  ## Reading the draft

  defp migration_module?({:defmodule, _meta, [_alias, [{_do, body}]]}) do
    body
    |> statements()
    |> Enum.any?(&migration_use?/1)
  end

  defp migration_module?(_form), do: false

  defp migration_use?({:use, _meta, [{:__aliases__, _alias_meta, names} | _opts]}) do
    match?({_prefix, [:Hologram, :Migration]}, split_root(names))
  end

  defp migration_use?(_statement), do: false

  # Member ops whose arguments aren't the ones the generator writes, or whose member name isn't a
  # literal atom, fail the read, as they could be about any member.
  defp parse_member(action, [name | rest]) do
    with {:ok, name} <- literal_atom(name) do
      parse_member_rest(action, name, rest)
    end
  end

  defp parse_member(_action, _args), do: :error

  defp parse_member_rest(:add, name, [type_ast]) do
    {:ok, %{name: name, type_ast: type_ast, opts: []}}
  end

  defp parse_member_rest(:add, name, [type_ast, opts]) do
    with {:ok, opts} <- read_opts(opts) do
      {:ok, %{name: name, type_ast: type_ast, opts: opts}}
    end
  end

  defp parse_member_rest(:update, name, [opts]) do
    with {:ok, opts} <- read_opts(opts) do
      {:ok, %{name: name, opts: opts}}
    end
  end

  defp parse_member_rest(:rename, name, [to]) do
    with {:ok, to_name} <- literal_atom(to) do
      {:ok, %{name: name, to: to_name, opts: []}}
    end
  end

  defp parse_member_rest(:delete, name, []), do: {:ok, %{name: name, opts: []}}

  defp parse_member_rest(:delete, name, [opts]) do
    with {:ok, opts} <- read_opts(opts) do
      {:ok, %{name: name, opts: opts}}
    end
  end

  defp parse_member_rest(_action, _name, _args), do: :error

  # Whether a type op names its entity types with literal aliases. A runtime value, like a module
  # attribute, can name a different type each time it's used, so its source text doesn't tell
  # which type an op is on.
  defp literal_types?({op, _meta, [type | _rest] = args})
       when op in @type_ops or op in @block_ops do
    types = if op == :rename_entity_type, do: Enum.take(args, 2), else: [type]
    Enum.all?(types, &literal_type?/1)
  end

  defp literal_types?(_statement), do: true

  defp literal_type?({:__aliases__, _meta, segments}), do: Enum.all?(segments, &is_atom/1)

  defp literal_type?(_ast), do: false

  defp literal_atom({:__block__, _meta, [atom]}) when is_atom(atom), do: {:ok, atom}

  defp literal_atom(_ast), do: :error

  defp read_draft(ast) do
    forms = statements(ast)

    with index when index != nil <- Enum.find_index(forms, &migration_module?/1),
         {:defmodule, meta, [alias, [{do_key, body}]]} = Enum.at(forms, index),
         {:ok, items} <- read_items(statements(body)) do
      rebuild = fn items ->
        nodes = Enum.map(items, &item_node/1)
        module = {:defmodule, meta, [alias, [{do_key, block(body, nodes)}]]}

        block(ast, List.replace_at(forms, index, module))
      end

      {:ok, items, rebuild}
    else
      _unreadable -> :error
    end
  end

  defp read_item({op, meta, [type_ast, [{do_key, body}]]}) when op in @block_ops do
    with {:ok, members} <- read_members(statements(body)) do
      {:ok,
       %{
         kind: :block,
         op: op,
         meta: meta,
         type_ast: type_ast,
         type: type_name(type_ast),
         do_key: do_key,
         body: body,
         members: members
       }}
    end
  end

  # An alias could respell an entity type, so two names the rules tell apart could be one type.
  defp read_item({op, _meta, _args}) when op in [:alias, :resolve!], do: :error

  defp read_item({op, _meta, args} = node) when is_atom(op) and is_list(args) do
    if op?(op) or not contains_op?(node), do: {:ok, %{kind: :statement, node: node}}, else: :error
  end

  defp read_item(node) do
    if contains_op?(node), do: :error, else: {:ok, %{kind: :statement, node: node}}
  end

  defp read_items(statements) do
    statements
    |> Enum.reduce_while({:ok, []}, fn statement, {:ok, items} ->
      with true <- literal_types?(statement),
           {:ok, item} <- read_item(statement) do
        {:cont, {:ok, [item | items]}}
      else
        _unreadable -> {:halt, :error}
      end
    end)
    |> reverse_read()
  end

  defp read_member({name, _meta, args} = ast) when is_atom(name) and is_list(args) do
    cond do
      name == :resolve! -> :error
      Map.has_key?(@member_ops, name) -> read_member_op(ast)
      op?(name) -> {:ok, ast}
      true -> :error
    end
  end

  defp read_member(_ast), do: :error

  defp read_member_op({name, _meta, args} = ast) do
    {action, _kind} = Map.fetch!(@member_ops, name)

    case parse_member(action, args) do
      {:ok, _parsed} -> {:ok, ast}
      :error -> :error
    end
  end

  defp read_members(statements) do
    statements
    |> Enum.reduce_while({:ok, []}, fn statement, {:ok, members} ->
      case read_member(statement) do
        {:ok, member} -> {:cont, {:ok, [member | members]}}
        :error -> {:halt, :error}
      end
    end)
    |> reverse_read()
  end

  # A keyword list written as an op's last argument, each option with its pair, so a merge moves
  # the pair as written.
  defp read_opts(opts) when is_list(opts) do
    opts
    |> Enum.reduce_while({:ok, []}, fn
      {key_ast, _value} = pair, {:ok, acc} ->
        case literal_atom(key_ast) do
          {:ok, key} -> {:cont, {:ok, [{key, pair} | acc]}}
          :error -> {:halt, :error}
        end

      _element, _acc ->
        {:halt, :error}
    end)
    |> reverse_read()
  end

  defp read_opts(_opts), do: :error

  defp reverse_read({:ok, read}), do: {:ok, Enum.reverse(read)}

  defp reverse_read(:error), do: :error

  ## The rules

  # Rule 1. The renames take the place of the first.
  defp merge_renames(%{class: :member, action: :rename} = entry, index, entries) do
    with {%{action: :rename} = next, between} <- next_on(entries, index, entry, entry.to),
         true <- clear?(between, entry, [entry.name, entry.to, next.to]) do
      if next.to == entry.name do
        %{drop: [entry.id, next.id], replace: %{}}
      else
        {name, meta, [from, _to]} = entry.ast
        {_next_name, _next_meta, [_next_from, to]} = next.ast

        %{drop: [next.id], replace: %{entry.id => {name, meta, [from, strip_lines(to)]}}}
      end
    else
      _not_merged -> nil
    end
  end

  defp merge_renames(_entry, _index, _entries), do: nil

  # Rule 2.
  defp rename_add(%{class: :member, action: :add} = entry, index, entries) do
    with {%{action: :rename} = next, between} <- next_on(entries, index, entry, entry.name),
         true <- clear?(between, entry, [entry.name, next.to]) do
      {name, meta, [_name, type_ast | opts]} = entry.ast
      {_next_name, _next_meta, [_from, to]} = next.ast

      %{drop: [next.id], replace: %{entry.id => {name, meta, [strip_lines(to), type_ast | opts]}}}
    else
      _not_renamed -> nil
    end
  end

  defp rename_add(_entry, _index, _entries), do: nil

  # Rule 4. The member's statements are followed down through its renames to the delete, and any
  # other statement naming it under one of its names stops the rule. A chain making rows with
  # create(...) stays, as those rows outlive the member, and so does one whose going could leave
  # the draft's code unused.
  defp drop_added_deleted(%{class: :member, action: :add} = entry, index, entries) do
    with %{drop: ids} = edit <-
           entries
           |> Enum.drop(index + 1)
           |> deleted_chain(entry, entry.name, [entry.name], [entry.id]),
         dropped = Enum.filter(entries, &(&1.id in ids)),
         false <- Enum.any?(dropped, &creates_rows?/1),
         false <- leaves_unused?(entries, dropped) do
      edit
    else
      _kept -> nil
    end
  end

  defp drop_added_deleted(_entry, _index, _entries), do: nil

  defp follow_chain(entry, entries, added, names, ids) do
    case entry.action do
      :update -> deleted_chain(entries, added, entry.name, names, [entry.id | ids])
      :rename -> deleted_chain(entries, added, entry.to, [entry.to | names], [entry.id | ids])
      :delete -> %{drop: [entry.id | ids], replace: %{}}
      :add -> nil
    end
  end

  # Whether dropping the given statements could leave a function or module attribute the draft
  # defines unused, or an import, a compile warning: they name one, or the draft imports a module.
  defp leaves_unused?(entries, dropped) do
    others = for %{class: :other, ast: ast} <- entries, do: ast
    names = Enum.flat_map(others, &defined_name/1)

    Enum.any?(others, &match?({:import, _meta, _args}, &1)) or
      (names != [] and Enum.any?(dropped, &mentions?(&1, names)))
  end

  defp defined_name({:@, _meta, [{name, _attribute_meta, [_value]}]}) when is_atom(name),
    do: [name]

  defp defined_name(ast) do
    case function_name(ast) do
      nil -> []
      name -> [name]
    end
  end

  defp function_name({def, _meta, [{:when, _when_meta, [head | _guards]} | _body]})
       when def in @defs,
       do: function_name({def, [], [head]})

  defp function_name({def, _meta, [{name, _head_meta, _args} | _body]})
       when def in @defs and is_atom(name),
       do: name

  defp function_name(_ast), do: nil

  defp deleted_chain([], _added, _name, _names, _ids), do: nil

  defp deleted_chain([entry | entries], added, name, names, ids) do
    cond do
      member_on?(entry, added) and entry.name == name ->
        follow_chain(entry, entries, added, names, ids)

      type_op_on?(entry, added.type) or mentions?(entry, names) ->
        nil

      true ->
        deleted_chain(entries, added, name, names, ids)
    end
  end

  # Rule 3. An add in a create_entity_type block meets no rows, as its table is born there and no
  # create(...) between the two makes any, see moves_clear?/2, so the terms below hold there too.
  #
  # The rows an add fills get its backfill, or else, when it's required, its default. An update
  # fills the rows holding nil when it turns the member required, with its backfill or else the
  # default, converts the rows' values when it changes the type, and changes the default only for
  # rows made later. So the merged add fills the rows as the add and the update did when:
  #   * the update carries no old_clients_get, which an add never takes
  #   * at most one of them carries a backfill
  #   * an update's backfill or type change meets rows the add left nil: the add has neither a
  #     backfill nor a default
  #   * an update's default fills no rows it didn't fill: the add has a backfill, which wins over
  #     the default as long as the next point holds, or the merged add is optional, which a
  #     default doesn't fill
  #   * an update turning the member required fills no nil an add's backfill left with a default:
  #     the add has no backfill, or it was required already, or neither of them has a default. A
  #     required add refuses what its backfill leaves nil, as a default never fills it
  #   * an update turning the member optional leaves no rows unfilled that the add filled with its
  #     default
  #   * an update changing optional: makes or skips no rows the add's create(...) skipped or made:
  #     the add makes no rows with create(...), which skips a source row whose given values are all
  #     nil only when the member is optional
  #   * the update's backfill doesn't read the member, as fn trip -> trip.city end does: the merged
  #     add's backfill runs before the member is there
  #   * an update changing a rule, as min_length:, meets no add's backfill: the values an add's
  #     backfill gives are checked against the add's rules, and an update's rules check no rows
  #   * no comment stands inside the update, see commented?/2
  defp merge_add_update(%{class: :member, action: :add} = entry, index, entries) do
    with {%{action: :update} = update, between} <- next_on(entries, index, entry, entry.name),
         true <- add_update_merges?(entry, update),
         true <- clear?(between, entry, [entry.name]),
         true <- moves_clear?(update, between) do
      %{drop: [update.id], replace: %{entry.id => merged_add(entry, update)}}
    else
      _not_merged -> nil
    end
  end

  defp merge_add_update(_entry, _index, _entries), do: nil

  defp add_update_merges?(add, update) do
    not update.commented? and not has?(update, :old_clients_get) and
      not mentions?(%{ast: option(update, :backfill)}, [add.name]) and
      not (has?(add, :backfill) and changes_rules?(update)) and
      fills_merge?(add, update) and defaults_merge?(add, update)
  end

  defp changes_rules?(update) do
    Enum.any?(@rule_keys, &has?(update, &1))
  end

  defp defaults_merge?(add, update) do
    (not has?(update, :default) or has?(add, :backfill) or merged_optional?(add, update)) and
      not (fills_with_default?(add) and may_turn_optional?(update)) and
      not (has?(add, :backfill) and leaves_nil_to_default?(add, update)) and
      not (creates_rows?(add) and changes_optional?(add, update))
  end

  # Whether the update may change the member's optional:, which an add making rows with create(...)
  # reads: optional, it makes no row for a source row whose given values are all nil.
  defp changes_optional?(add, update) do
    has?(update, :optional) and
      (optional_literal(update) == :unknown or optional_literal(update) != optional_literal(add))
  end

  defp optional_literal(entry) do
    value = option(entry, :optional)

    cond do
      value == nil or literal?(value, false) -> false
      literal?(value, true) -> true
      true -> :unknown
    end
  end

  # Whether the add's backfill may leave nils, as an optional add's can, that the update turning
  # the member required fills with a default.
  defp leaves_nil_to_default?(add, update) do
    may_be_optional?(add) and not merged_optional?(add, update) and
      (has?(add, :default) or has?(update, :default))
  end

  defp may_be_optional?(add) do
    has?(add, :optional) and not literal?(option(add, :optional), false)
  end

  # A required add with no backfill fills its rows with its default, which an optional one doesn't.
  defp fills_with_default?(add) do
    not literal?(option(add, :optional), true) and not has?(add, :backfill)
  end

  defp fills_merge?(add, update) do
    add_fills? = has?(add, :backfill) or has?(add, :default)

    not (has?(add, :backfill) and has?(update, :backfill)) and
      not (add_fills? and (has?(update, :backfill) or has?(update, :type)))
  end

  defp merged_optional?(add, update) do
    value = option(update, :optional) || option(add, :optional)
    literal?(value, true)
  end

  # An optional: value that isn't a literal may be true when the migration runs.
  defp may_turn_optional?(update) do
    has?(update, :optional) and not literal?(option(update, :optional), false)
  end

  # The update's type replaces the add's, and optional: false, what an add is without it, goes.
  defp merged_add(add, update) do
    {name, meta, [name_ast, add_type_ast | _opts]} = add.ast
    changes = moved_opts(update)
    type_ast = if has?(update, :type), do: strip_lines(option(update, :type)), else: add_type_ast

    opts =
      add.opts
      |> merge_opts(List.keydelete(changes, :type, 0))
      |> Enum.reject(fn {key, {_key_ast, value}} ->
        key == :optional and literal?(value, false)
      end)
      |> Enum.map(fn {_key, pair} -> pair end)

    args = if opts == [], do: [name_ast, type_ast], else: [name_ast, type_ast, opts]

    {name, meta, args}
  end

  # Rule 5. An update of a member the draft adds is rule 3's. Two type changes in a row convert the
  # rows twice, which one change needn't match, and an update turning a member required fills its
  # nils with the default only when the same op changes no type. An update after one changing
  # whether the member is optional changes neither that nor the default: a later optional: true
  # would undo the fill, and a later default would fill the rows in its place.
  defp merge_updates(%{class: :member, action: :update} = entry, index, entries) do
    with false <- added_above?(entries, index, entry),
         {%{action: :update} = update, between} <- next_on(entries, index, entry, entry.name),
         true <- updates_merge?(entry, update),
         true <- clear?(between, entry, [entry.name]),
         true <- moves_clear?(update, between) do
      {name, meta, [name_ast, _opts]} = entry.ast

      opts =
        entry.opts
        |> merge_opts(moved_opts(update))
        |> Enum.map(fn {_key, pair} -> pair end)

      %{drop: [update.id], replace: %{entry.id => {name, meta, [name_ast, opts]}}}
    else
      _not_merged -> nil
    end
  end

  defp merge_updates(_entry, _index, _entries), do: nil

  defp added_above?(entries, index, entry) do
    entries
    |> Enum.take(index)
    |> Enum.any?(&(member_on?(&1, entry) and &1.action == :add and &1.name == entry.name))
  end

  defp updates_merge?(first, second) do
    not second.commented? and not has?(first, :backfill) and
      not has?(first, :old_clients_get) and type_changes_merge?(first, second) and
      not (has?(first, :optional) and (has?(second, :optional) or has?(second, :default)))
  end

  defp type_changes_merge?(first, second) do
    not (has?(first, :type) and has?(second, :type)) and
      not (has?(first, :type) and (has?(second, :optional) or has?(second, :backfill))) and
      not (has?(second, :type) and has?(first, :optional))
  end

  # The later statement's options move up to the earlier one, past the statements between. None
  # moves past a statement making rows with create(...), which take the member's default and value
  # as the statements above them leave them. A backfill or old_clients_get that isn't a constant
  # reads the rows, which those statements may change, as by adding a member it reads, so it moves
  # past none. An option reading a module attribute moves past no other code, which could set the
  # attribute.
  defp moves_clear?(update, between) do
    reads_rows? =
      Enum.any?([:backfill, :old_clients_get], fn key ->
        value = option(update, key)
        value != nil and not constant?(value)
      end)

    reads_attribute? =
      Enum.any?(update.opts, fn {_key, {_key_ast, value}} ->
        contains?(value, &match?({:@, _meta, _args}, &1))
      end)

    cond do
      reads_attribute? and Enum.any?(between, &(&1.class == :other)) -> false
      Enum.any?(between, &creates_rows?/1) -> false
      reads_rows? -> between == []
      true -> true
    end
  end

  defp moved_opts(entry) do
    Enum.map(entry.opts, fn {key, pair} -> {key, strip_lines(pair)} end)
  end

  # Direct, as create(street: name), or piped, as [street: name] |> create().
  defp creates_rows?(entry) do
    contains?(entry.ast, &match?({:create, _meta, args} when is_list(args), &1))
  end

  defp literal?({:__block__, _meta, [value]}, value), do: true

  defp literal?(_ast, _value), do: false

  # The later options win, each in the earlier one's place, and the ones it didn't have come after.
  defp merge_opts(opts, changes) do
    replaced =
      Enum.map(opts, fn {key, pair} ->
        case List.keyfind(changes, key, 0) do
          {^key, change} -> {key, change}
          nil -> {key, pair}
        end
      end)

    replaced ++ Enum.reject(changes, fn {key, _pair} -> List.keymember?(opts, key, 0) end)
  end

  ## The entity type rules

  # Rule 9. The statements on T between the create and the delete go with them, and any other
  # statement naming T stops the rule, as one reading T's rows would. Like rule 4, it keeps
  # statements making rows with create(...), and ones whose going could leave the draft's code
  # unused.
  defp drop_created_deleted(%{class: :type_op} = entry, index, entries) do
    with {:ok, type, _item_index} <- created_type(entry),
         {%{ast: {:delete_entity_type, _meta, _args}} = delete, between} <-
           next_type_op(entries, index, type),
         {on_type, others} = Enum.split_with(between, &(Map.get(&1, :type) == type)),
         false <- Enum.any?(others, &mentions_type?(&1, [type])),
         dropped = [entry | on_type] ++ [delete],
         false <- Enum.any?(dropped, &creates_rows?/1),
         false <- leaves_unused?(entries, dropped) do
      %{drop: Enum.map(dropped, & &1.id)}
    else
      _kept -> nil
    end
  end

  defp drop_created_deleted(_entry, _index, _entries), do: nil

  # Rule 11. The renames take the place of the first, when no statement between them names any of
  # the three types, as a block on the middle name would, or is on a type whose table is the last
  # name's, as a delete freeing it before the second rename (see create_renamed/3).
  defp merge_type_renames(
         %{class: :type_op, ast: {:rename_entity_type, meta, [from_ast, _to_ast]}} = entry,
         index,
         entries
       ) do
    [from, to] = entry.types

    with {%{ast: {:rename_entity_type, _next_meta, [_next_from, last_ast]}} = next, between} <-
           next_type_op(entries, index, to),
         [^to, last] <- next.types,
         false <- Enum.any?(between, &on_types?(&1, [from, to, last])),
         false <- Enum.any?(between, &on_table?(&1, table_name(last))) do
      if last == from do
        %{drop: [entry.id, next.id]}
      else
        renamed = {:rename_entity_type, meta, [from_ast, strip_lines(last_ast)]}
        %{drop: [next.id], replace: %{entry.id => renamed}}
      end
    else
      _not_merged -> nil
    end
  end

  defp merge_type_renames(_entry, _index, _entries), do: nil

  # Rule 8. A rename keeps the rows and what the type holds, so creating the type under the new name
  # ends alike. T's blocks between the two follow the name, and any other statement naming T or U
  # stops the rule - one targeting T would have to follow too, and U is another type until the
  # rename. So does a block of T naming T itself, and any statement between them on a type whose
  # table is U's, as a delete freeing it before the rename - two modules can derive one table name,
  # as MyApp.TaskItem and MyApp.Task.Item do, and the create moving above it would clash with it.
  defp create_renamed(%{class: :type_op} = entry, index, entries) do
    with {:ok, type, item_index} <- created_type(entry),
         {%{ast: {:rename_entity_type, _meta, [_from_ast, to_ast]}} = rename, between} <-
           next_type_op(entries, index, type),
         [^type, to] <- rename.types,
         false <- Enum.any?(between, &mentions_type?(&1, [type, to])),
         false <- Enum.any?(between, &on_table?(&1, table_name(to))) do
      to_ast = strip_lines(to_ast)

      retyped =
        for %{type: ^type, id: id} <- between,
            into: %{},
            do: {elem(id, 0), to_ast}

      case entry.id do
        {^item_index, :header} ->
          %{drop: [rename.id], retype: Map.put(retyped, item_index, to_ast)}

        {^item_index} ->
          {:create_entity_type, meta, [_type_ast]} = entry.ast
          created = {:create_entity_type, meta, [to_ast]}
          %{drop: [rename.id], replace: %{entry.id => created}, retype: retyped}
      end
    else
      _not_renamed -> nil
    end
  end

  defp create_renamed(_entry, _index, _entries), do: nil

  # Rule 7. The table is born at the create and stays empty up to the update, as no create(...)
  # between them makes rows, see move_block/4, so the members fill what they did. A plain create
  # stays, as the block it would become is new code to print.
  defp merge_into_create(%{class: :type_op, id: {item_index, :header}} = entry, index, entries) do
    [type] = entry.types
    if not entry.block_ends_commented?, do: move_block(entries, index, item_index, type)
  end

  defp merge_into_create(_entry, _index, _entries), do: nil

  # Rule 10.
  defp merge_update_blocks(
         %{block: :update_entity_type, id: {item_index, 0}} = entry,
         index,
         entries
       ) do
    if not entry.block_ends_commented?, do: move_block(entries, index, item_index, entry.type)
  end

  defp merge_update_blocks(_entry, _index, _entries), do: nil

  # Moves the members of the next update_entity_type block of the given type, below the given
  # block, to the end of that block, past the statements between, which need to leave the type
  # alone:
  #   * none creates, renames or deletes the type, or makes rows with create(...)
  #   * none names a moved member, as rule 3 needs of the statements between the two it merges
  #   * none names the type other than a member op of another type, like a relationship targeting
  #     it, which reads none of its members
  #   * none creates, renames or deletes a type a moved member names, like a relationship's target
  #   * a moved member that isn't one the rules read, like add_unique, moves past none
  #   * a moved update moves past none, as the statements between can cut the renderer's chunks,
  #     and updates in one chunk render as one change from the chunk's start to its end: type
  #     changes ending on the type the chunk started with cast nothing, and a tightening next to a
  #     type change fills no nils with the default (see Hologram.Migration.Renderer)
  #   * a moved add filling the rows with its default moves past none either, as it fills with the
  #     default its chunk leaves: a later update in the chunk it would leave, like one turning the
  #     member optional, would no longer change what it fills
  #   * a moved member that cuts the chunks, like a rename, moves past none either, as it would
  #     join the chunks around the place it leaves
  #   * each moved member's options move past them as moves_clear?/2 allows
  #   * no comment stands inside the moved block or right above it, as the block goes, and none
  #     below the last member of the block they move to, see block_ends_commented?/2
  defp move_block(entries, index, item_index, type) do
    rest =
      entries
      |> Enum.drop(index + 1)
      |> Enum.drop_while(&(elem(&1.id, 0) == item_index))

    with {between, [%{id: {source_index, _member_index}} | _rest] = from_source} <-
           Enum.split_while(rest, &(not update_block_of?(&1, type))),
         source = Enum.take_while(from_source, &(elem(&1.id, 0) == source_index)),
         true <- block_moves?(source, between, type) do
      %{move: %{item_index => Enum.map(source, & &1.id)}}
    else
      _not_moved -> nil
    end
  end

  defp block_moves?([first | _rest] = source, between, type) do
    names = for %{class: :member} = member <- source, name <- moved_names(member), do: name
    between_types = for %{class: :type_op, types: types} <- between, type <- types, do: type

    not first.block_commented? and
      not Enum.any?(between, &blocks_move?(&1, type, names)) and
      Enum.all?(source, &member_moves?(&1, between, between_types))
  end

  defp member_moves?(%{class: :member} = member, between, between_types) do
    not mentions_type?(member, between_types) and moves_clear?(member, between) and
      (between == [] or not (changes_rows?(member) or cuts_chunks?(member)))
  end

  defp member_moves?(member, between, between_types) do
    between == [] and not mentions_type?(member, between_types)
  end

  defp blocks_move?(entry, type, names) do
    type_op_on?(entry, type) or creates_rows?(entry) or mentions?(entry, names) or
      (entry.class != :member and mentions_type?(entry, [type]))
  end

  defp moved_names(%{action: :rename} = member), do: [member.name, member.to]

  defp moved_names(member), do: [member.name]

  defp update_block_of?(entry, type) do
    Map.get(entry, :block) == :update_entity_type and entry.type == type
  end

  # The entity type the given entry creates, and the index of its item.
  defp created_type(%{class: :type_op, id: {item_index, :header}, types: [type]}),
    do: {:ok, type, item_index}

  defp created_type(%{
         id: {item_index},
         ast: {:create_entity_type, _meta, [_ast]},
         types: [type]
       }),
       do: {:ok, type, item_index}

  defp created_type(_entry), do: :error

  # The first entity type op below the given entry on the given type, and the statements between.
  defp next_type_op(entries, index, type) do
    {between, found} =
      entries
      |> Enum.drop(index + 1)
      |> Enum.split_while(&(not type_op_on?(&1, type)))

    case found do
      [type_op | _rest] -> {type_op, between}
      [] -> nil
    end
  end

  # Whether the given statement is an entity type op on, or a statement in a block of, a type whose
  # table is the given one. A type whose table name can't be derived counts as one.
  defp on_table?(entry, table) do
    block_type =
      entry
      |> Map.get(:type)
      |> List.wrap()

    entry
    |> Map.get(:types, [])
    |> Enum.concat(block_type)
    |> Enum.any?(&(table_name(&1) in [table, nil]))
  end

  defp table_name(type) do
    [type]
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    |> Module.concat()
    |> Mapper.table_name()
  rescue
    _error -> nil
  end

  # Whether the given statement names any of the given entity types, or is a member op on one.
  defp on_types?(entry, types) do
    Map.get(entry, :type) in types or mentions_type?(entry, types)
  end

  # Whether the given statement names any of the given entity types, as an alias or a module atom.
  defp mentions_type?(entry, types) do
    atoms = Enum.map(types, &"Elixir.#{&1}")

    contains?(entry.ast, fn
      {:__aliases__, _meta, _segments} = alias -> type_name(alias) in types
      atom when is_atom(atom) -> Atom.to_string(atom) in atoms
      _node -> false
    end)
  end

  ## Writing the draft

  # Returns the edited items and the line ranges of the statements the edit removed.
  defp apply_edit(items, edit) do
    edit = Map.put(edit, :moved, moved_members(items, edit.move))

    {items, ranges} =
      items
      |> Enum.with_index()
      |> Enum.map(fn {item, index} -> edit_item(item, index, edit) end)
      |> Enum.unzip()

    {Enum.concat(items), Enum.concat(ranges)}
  end

  # The members each block takes from others, as the moves name them by their entry ids, with no
  # lines, as they move.
  defp moved_members(items, moves) do
    Map.new(moves, fn {target, ids} ->
      members =
        Enum.map(ids, fn {item_index, member_index} ->
          items
          |> Enum.at(item_index)
          |> Map.fetch!(:members)
          |> Enum.at(member_index)
          |> strip_lines()
        end)

      {target, members}
    end)
  end

  defp edit_item(%{kind: :block} = item, index, edit) do
    if {index, :header} in edit.drop,
      do: {[], [line_range(item_node(item))]},
      else: edit_block(item, index, edit)
  end

  defp edit_item(item, index, edit) do
    cond do
      {index} in edit.drop -> {[], [line_range(item.node)]}
      Map.has_key?(edit.replace, {index}) -> {[%{item | node: edit.replace[{index}]}], []}
      true -> {[item], []}
    end
  end

  defp edit_block(item, index, edit) do
    moved_ids =
      edit.move
      |> Map.values()
      |> Enum.concat()

    {dropped, kept} =
      item.members
      |> Enum.with_index()
      |> Enum.reject(fn {_member, member_index} -> {index, member_index} in moved_ids end)
      |> Enum.split_with(fn {_member, member_index} -> {index, member_index} in edit.drop end)

    members =
      Enum.map(kept, fn {member, member_index} ->
        Map.get(edit.replace, {index, member_index}, member)
      end) ++ Map.get(edit.moved, index, [])

    ranges = Enum.map(dropped, fn {member, _member_index} -> line_range(member) end)

    item =
      case Map.fetch(edit.retype, index) do
        {:ok, type_ast} -> %{item | type_ast: type_ast, type: type_name(type_ast)}
        :error -> item
      end

    cond do
      members != [] or item.members == [] ->
        {[%{item | members: members}], ranges}

      item.op == :create_entity_type ->
        meta = Keyword.drop(item.meta, [:do, :end])
        {[%{kind: :statement, node: {:create_entity_type, meta, [item.type_ast]}}], ranges}

      true ->
        {[], [line_range(item_node(item)) | ranges]}
    end
  end

  # The comments of the statements the rules removed go with them: the ones inside them, and the
  # ones right above them, with no blank line between, which describe them - as the generator's
  # notes about tabs opened before the deploy do.
  defp kept_comments(comments, removed) do
    removed_lines =
      Enum.reduce(removed, MapSet.new(), fn {first, last}, lines ->
        comments
        |> lines_above(first)
        |> Enum.concat(first..last//1)
        |> MapSet.new()
        |> MapSet.union(lines)
      end)

    Enum.reject(comments, &MapSet.member?(removed_lines, &1.line))
  end

  # The lines of the comments right above the given line, up to a blank line or code.
  defp lines_above(comments, line) do
    case Enum.find(comments, &(&1.line == line - 1)) do
      %{next_eol_count: 1} -> [line - 1 | lines_above(comments, line - 1)]
      _no_comment -> []
    end
  end

  # The first and last line of the given statement, read from the metadata of its nodes, those of
  # its closing parts included.
  defp line_range(ast) do
    {_ast, lines} =
      Macro.prewalk(ast, [], fn
        {_form, meta, _args} = node, lines when is_list(meta) -> {node, meta_lines(meta) ++ lines}
        node, lines -> {node, lines}
      end)

    Enum.min_max(lines, fn -> {0, -1} end)
  end

  defp meta_lines(meta) do
    nested =
      for key <- [:closing, :do, :end, :end_of_expression, :last],
          line = get_in(meta, [key, :line]),
          do: line

    if meta[:line], do: [meta[:line] | nested], else: nested
  end

  # What moves to another statement loses its lines: the formatter places comments and line breaks
  # by them, and the statement it moves into stands elsewhere.
  defp strip_lines(ast) do
    Macro.prewalk(ast, fn
      {form, meta, args} when is_list(meta) -> {form, Keyword.drop(meta, @line_meta), args}
      node -> node
    end)
  end

  defp block(_original, [statement]), do: statement

  defp block({:__block__, meta, statements}, new_statements) when is_list(statements) do
    {:__block__, meta, new_statements}
  end

  defp block(_original, new_statements), do: {:__block__, [], new_statements}

  defp item_node(%{kind: :block} = item) do
    {item.op, item.meta, [item.type_ast, [{item.do_key, block(item.body, item.members)}]]}
  end

  defp item_node(%{kind: :statement, node: node}), do: node

  defp print(ast, comments, formatter_opts) do
    line_length = Keyword.get(formatter_opts, :line_length, 98)

    ast
    |> Code.quoted_to_algebra([comments: comments, escape: false] ++ formatter_opts)
    |> Inspect.Algebra.format(line_length)
    |> IO.iodata_to_binary()
    |> Kernel.<>("\n")
  end
end
