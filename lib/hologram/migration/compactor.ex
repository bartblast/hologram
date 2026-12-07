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
  # Every rule needs the statements between the two it merges to leave the member alone: none of
  # them names it, under any name the rule handles, in any entity type, and none creates, renames
  # or deletes its entity type. Options moving up to an earlier statement need more, see
  # moves_clear?/2, and every edit needs the file's fills to keep their defaults, see
  # chunks_clear?/4.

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

  @defs [:def, :defmacro, :defmacrop, :defp]

  @line_meta [:closing, :column, :do, :end, :end_of_expression, :last, :line, :newlines, :parens]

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
      not (Map.has_key?(edit.replace, entry.id) and Enum.any?(dropped, &default_change?/1) and
             member_named_above?(entries, index, entry))
  end

  defp default_change?(entry) do
    entry.class == :member and entry.action == :update and has?(entry, :default)
  end

  defp member_named_above?(entries, index, entry) do
    entries
    |> Enum.take(index)
    |> Enum.any?(&(member_on?(&1, entry) and entry.name in [&1.name, Map.get(&1, :to)]))
  end

  defp checked_edit(rule, entry, index, entries) do
    edit = rule.(entry, index, entries)
    if edit && chunks_clear?(edit, entry, index, entries), do: edit
  end

  defp has?(entry, key), do: List.keymember?(entry.opts, key, 0)

  defp item_entries(%{kind: :block} = item, index, comment_lines) do
    header =
      if item.op == :create_entity_type,
        do: [%{id: {index, :header}, class: :type_op, types: [item.type], ast: item.type_ast}],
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
    case Map.fetch(@member_ops, name) do
      {:ok, {action, kind}} ->
        {:ok, parsed} = parse_member(action, args)

        Map.merge(parsed, %{
          commented?: commented?(ast, comment_lines),
          id: id,
          class: :member,
          type: item.type,
          block: item.op,
          action: action,
          kind: kind,
          ast: ast
        })

      :error ->
        %{id: id, class: :op, ast: ast}
    end
  end

  defp member_on?(entry, other) do
    entry.class == :member and entry.type == other.type and entry.kind == other.kind
  end

  # Whether the given statement names any of the given members, as an atom or a bare name anywhere
  # in it - a field in another member's backfill or a path through a relationship included.
  defp mentions?(entry, names) do
    strings = Enum.flat_map(names, &[Atom.to_string(&1), "#{&1}_id"])

    contains?(entry.ast, fn
      atom when is_atom(atom) -> Atom.to_string(atom) in strings
      {name, _meta, _args} when is_atom(name) -> Atom.to_string(name) in strings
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

  defp rules do
    [
      &merge_renames/3,
      &rename_add/3,
      &drop_added_deleted/3,
      &merge_add_update/3,
      &merge_updates/3
    ]
  end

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

  defp type_name({:__aliases__, _meta, segments}), do: Enum.map_join(segments, ".", &to_string/1)

  defp type_name(ast) do
    ast
    |> strip_literals()
    |> Macro.to_string()
  end

  defp type_op_on?(entry, type) do
    entry.class == :type_op and type in entry.types
  end

  ## Reading the draft

  defp migration_module?({:defmodule, _meta, [_alias, [{_do, body}]]}) do
    body
    |> statements()
    |> Enum.any?(
      &match?({:use, _meta, [{:__aliases__, _alias_meta, [:Hologram, :Migration]}]}, &1)
    )
  end

  defp migration_module?(_form), do: false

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
      case read_item(statement) do
        {:ok, item} -> {:cont, {:ok, [item | items]}}
        :error -> {:halt, :error}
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

  # Rule 3. Only an add in an update_entity_type block: one in a create_entity_type block adds to a
  # type the draft creates, where a backfill moved in has to pass the fold's check of fills on such
  # a type first.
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
  #     the default, or the merged add is optional, which a default doesn't fill
  #   * an update turning the member optional leaves no rows unfilled that the add filled with its
  #     default
  #   * no comment stands inside the update, see commented?/2
  defp merge_add_update(
         %{class: :member, action: :add, block: :update_entity_type} = entry,
         index,
         entries
       ) do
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
      fills_merge?(add, update) and
      (not has?(update, :default) or has?(add, :backfill) or merged_optional?(add, update)) and
      not (fills_with_default?(add) and merged_optional?(add, update))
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
  # as the statements above them leave them. A backfill that isn't a constant reads the rows, which
  # those statements may change, so it moves past none. An option reading a module attribute moves
  # past no other code, which could set the attribute.
  defp moves_clear?(update, between) do
    backfill = option(update, :backfill)

    reads_attribute? =
      Enum.any?(update.opts, fn {_key, {_key_ast, value}} ->
        contains?(value, &match?({:@, _meta, _args}, &1))
      end)

    cond do
      reads_attribute? and Enum.any?(between, &(&1.class == :other)) -> false
      Enum.any?(between, &creates_rows?/1) -> false
      backfill == nil or constant?(backfill) -> true
      true -> between == []
    end
  end

  defp moved_opts(entry) do
    Enum.map(entry.opts, fn {key, pair} -> {key, strip_lines(pair)} end)
  end

  defp creates_rows?(entry) do
    contains?(entry.ast, &match?({:create, _meta, [_pairs]}, &1))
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

  ## Writing the draft

  # Returns the edited items and the line ranges of the statements the edit removed.
  defp apply_edit(items, edit) do
    {items, ranges} =
      items
      |> Enum.with_index()
      |> Enum.map(fn {item, index} -> edit_item(item, index, edit) end)
      |> Enum.unzip()

    {Enum.concat(items), Enum.concat(ranges)}
  end

  defp edit_item(%{kind: :block} = item, index, edit) do
    {dropped, kept} =
      item.members
      |> Enum.with_index()
      |> Enum.split_with(fn {_member, member_index} -> {index, member_index} in edit.drop end)

    members =
      Enum.map(kept, fn {member, member_index} ->
        Map.get(edit.replace, {index, member_index}, member)
      end)

    ranges = Enum.map(dropped, fn {member, _member_index} -> line_range(member) end)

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

  defp edit_item(item, index, edit) do
    if {index} in edit.drop, do: {[], [line_range(item.node)]}, else: {[item], []}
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
