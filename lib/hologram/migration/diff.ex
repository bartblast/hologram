defmodule Hologram.Migration.Diff do
  @moduledoc false

  alias Hologram.DB.Mapper
  alias Hologram.Entity.Model
  alias Hologram.Job
  alias Hologram.Reflection

  @doc """
  Returns the migration plan from the replayed model term to the current one - :ops,
  the unambiguous changes, and :questions, the detected ambiguities whose resolution
  ops are withheld pending a human answer.

  A question carries the detected facts (:kind plus the deleted/created member lists),
  :hints (resolutions that look likely, never auto-selected), and :withheld_ops (the
  no-intent interpretation, emitted only if the human confirms it). A :fill question also
  carries :freeing_ops, the ops taking away a member whose column a fill of the same entity
  type takes. Ops carry no lines - the generator assigns them at render.
  """
  @spec diff(%{atom => any}, %{atom => any}) :: %{atom => any}
  def diff(replayed, current) do
    {entity_ops, entity_questions} = diff_entities(replayed, current)
    {member_ops, member_questions} = diff_members(replayed, current)
    {role_ops, role_questions} = diff_global_roles(replayed, current)

    {designation_ops, designation_questions} = designation_plan(replayed, current)

    %{
      ops: entity_ops ++ member_ops ++ role_ops ++ designation_ops,
      questions: entity_questions ++ member_questions ++ role_questions ++ designation_questions
    }
  end

  defp add_role_opts(%{extends: []}), do: []

  defp add_role_opts(%{extends: extends}), do: [extends: extends]

  # The column a fill's op adds, or nil for a tightening, whose column is already there.
  defp added_column(%{op: :add_attribute, name: name}), do: Atom.to_string(name)

  defp added_column(%{op: :add_relationship, name: name}), do: Mapper.reference_column_name(name)

  defp added_column(_op), do: nil

  defp attribute_changes(old_type, new_type, old_opts, new_opts) do
    type_changes = if old_type == new_type, do: [], else: [type: new_type]

    # values: belongs to the enum value ops - the one exception is a type change TO
    # :enum, which must bring the initial value list.
    becoming_enum? = old_type != :enum and new_type == :enum
    excluded_keys = if becoming_enum?, do: [], else: [:values]

    Enum.sort(type_changes ++ opts_delta(old_opts, new_opts, excluded_keys))
  end

  defp attribute_names(entry), do: Enum.map(entry.attributes, &elem(&1, 0))

  defp class_plan(add_ops, change_ops, delete_ops, deleted, added, question_fun) do
    if deleted != [] and added != [] do
      question = question_fun.(add_ops ++ delete_ops)

      {change_ops, [question]}
    else
      {add_ops ++ change_ops ++ delete_ops, []}
    end
  end

  defp creation_ops(entity_type, entry) do
    attribute_ops =
      Enum.map(entry.attributes, fn {name, type, opts} ->
        %{op: :add_attribute, entity: entity_type, name: name, type: type, opts: opts}
      end)

    relationship_ops =
      Enum.map(entry.relationships, fn {name, type, opts} ->
        %{op: :add_relationship, entity: entity_type, name: name, type: type, opts: opts}
      end)

    role_ops =
      Enum.map(entry.roles, fn {name, opts} ->
        %{op: :add_role, entity: entity_type, name: name, opts: opts}
      end)

    member_ops = attribute_ops ++ relationship_ops ++ role_ops

    [
      %{op: :create_entity, entity: entity_type}
      | member_ops ++ key_ops(:add_unique, entity_type, entry.uniques)
    ]
  end

  # Emitted last, so the designation lands after the ops creating the entity type it names.
  #
  # A designation ARRIVING is emitted: there is no store yet, so nothing is destroyed.
  # Every departure from a designation already in place is withheld into a question -
  # grants reference its rows whether the type survives the migration or is deleted by it,
  # so resolving one means writing the line that empties the role grant store, which the
  # generator never writes itself. Whether the type was deleted is therefore not asked.
  #
  # A rename is the one departure moving no row, and it never reaches here anyway - renames
  # arrive as answers to questions. When the entity's disappearance is itself an entities
  # question, the designation question rides alongside it, and answering that one with
  # rename_entity retargets the designation while folding - which is why a designation op
  # naming what the model already holds must fold as a no-op rather than an error.
  defp designation_plan(replayed, current) do
    cond do
      replayed.user_entity == current.user_entity ->
        {[], []}

      replayed.user_entity == nil ->
        {[%{op: :designate_user_entity, entity: current.user_entity}], []}

      true ->
        {[], [designation_question(replayed.user_entity, current.user_entity)]}
    end
  end

  defp designation_question(from, to) do
    %{
      kind: :user_entity,
      from: from,
      to: to,
      withheld_ops: [
        %{op: :delete_role_grants},
        %{op: :designate_user_entity, entity: to}
      ]
    }
  end

  defp attribute_change_op(entity_type, old_by_name, {name, new_type, new_opts}) do
    case old_by_name[name] do
      nil ->
        []

      {old_type, old_opts} ->
        changes = attribute_changes(old_type, new_type, old_opts, new_opts)

        if changes == [] do
          []
        else
          [%{op: :change_attribute, entity: entity_type, name: name, changes: changes}]
        end
    end
  end

  defp diff_attributes(entity_type, old_members, new_members) do
    old_names = Enum.map(old_members, &elem(&1, 0))
    new_names = Enum.map(new_members, &elem(&1, 0))
    deleted = old_names -- new_names
    added = new_names -- old_names

    add_ops =
      for {name, type, opts} <- new_members, name in added do
        %{op: :add_attribute, entity: entity_type, name: name, type: type, opts: opts}
      end

    delete_ops = Enum.map(deleted, &%{op: :delete_attribute, entity: entity_type, name: &1})

    old_by_name = Map.new(old_members, fn {name, type, opts} -> {name, {type, opts}} end)
    change_ops = Enum.flat_map(new_members, &attribute_change_op(entity_type, old_by_name, &1))

    enum_plans = Enum.map(new_members, &enum_value_plan(entity_type, old_by_name, &1))

    question_fun = fn withheld_ops ->
      deleted_members = Enum.filter(old_members, &(elem(&1, 0) in deleted))
      added_members = Enum.filter(new_members, &(elem(&1, 0) in added))

      %{
        kind: :attributes,
        entity: entity_type,
        deleted: deleted,
        added: added,
        hints: member_rename_hints(entity_type, deleted_members, added_members),
        withheld_ops: withheld_ops
      }
    end

    class_plan =
      add_ops
      |> class_plan(change_ops, delete_ops, deleted, added, question_fun)
      |> withhold_unfilled(entity_type, new_members, old_members)

    merge_plans([class_plan | enum_plans])
  end

  defp diff_entities(replayed, current) do
    deleted = Enum.sort(Map.keys(replayed.entities) -- Map.keys(current.entities))
    created = Enum.sort(Map.keys(current.entities) -- Map.keys(replayed.entities))

    create_ops = Enum.flat_map(created, &creation_ops(&1, current.entities[&1]))
    delete_ops = Enum.map(deleted, &%{op: :delete_entity, entity: &1})

    if deleted != [] and created != [] do
      question = %{
        kind: :entities,
        deleted: deleted,
        added: created,
        hints: entity_rename_hints(deleted, created, replayed, current),
        withheld_ops: create_ops ++ delete_ops
      }

      {[], [question]}
    else
      {create_ops ++ delete_ops, []}
    end
  end

  defp diff_entity_members(entity_type, old_entry, new_entry) do
    plans = [
      diff_attributes(entity_type, old_entry.attributes, new_entry.attributes),
      diff_relationships(entity_type, old_entry.relationships, new_entry.relationships),
      diff_entity_roles(entity_type, old_entry.roles, new_entry.roles)
    ]

    plans
    |> merge_plans()
    |> put_key_ops(entity_type, old_entry, new_entry)
    |> put_freeing_ops(old_entry)
  end

  defp diff_entity_roles(entity_type, old_members, new_members) do
    old_names = Enum.map(old_members, &elem(&1, 0))
    new_names = Enum.map(new_members, &elem(&1, 0))
    deleted = old_names -- new_names
    added = new_names -- old_names

    add_ops =
      for {name, opts} <- new_members, name in added do
        %{op: :add_role, entity: entity_type, name: name, opts: opts}
      end

    delete_ops = Enum.map(deleted, &%{op: :delete_role, entity: entity_type, name: &1})

    old_by_name = Map.new(old_members)
    change_ops = Enum.flat_map(new_members, &entity_role_change_op(entity_type, old_by_name, &1))

    question_fun = fn withheld_ops ->
      %{
        kind: :roles,
        entity: entity_type,
        deleted: deleted,
        added: added,
        hints: pair_hint(deleted, added),
        withheld_ops: withheld_ops
      }
    end

    class_plan(add_ops, change_ops, delete_ops, deleted, added, question_fun)
  end

  defp diff_global_roles(replayed, current) do
    deleted = Enum.sort(Map.keys(replayed.roles) -- Map.keys(current.roles))
    added = Enum.sort(Map.keys(current.roles) -- Map.keys(replayed.roles))

    surviving =
      replayed.roles
      |> Map.keys()
      |> Enum.filter(&Map.has_key?(current.roles, &1))
      |> Enum.sort()

    add_ops = Enum.map(added, &%{op: :add_role, role: &1, opts: add_role_opts(current.roles[&1])})
    delete_ops = Enum.map(deleted, &%{op: :delete_role, role: &1})

    change_ops =
      for module <- surviving, replayed.roles[module] != current.roles[module] do
        %{
          op: :change_role,
          role: module,
          changes: [extends: extends_delta(current.roles[module])]
        }
      end

    if deleted != [] and added != [] do
      question = %{
        kind: :roles,
        deleted: deleted,
        added: added,
        hints: pair_hint(deleted, added),
        withheld_ops: add_ops ++ delete_ops
      }

      {change_ops, [question]}
    else
      {add_ops ++ change_ops ++ delete_ops, []}
    end
  end

  defp diff_members(replayed, current) do
    surviving =
      replayed.entities
      |> Map.keys()
      |> Enum.filter(&Map.has_key?(current.entities, &1))
      |> Enum.sort()

    Enum.reduce(surviving, {[], []}, fn entity_type, {acc_ops, acc_questions} ->
      {ops, questions} =
        diff_entity_members(
          entity_type,
          replayed.entities[entity_type],
          current.entities[entity_type]
        )

      {acc_ops ++ ops, acc_questions ++ questions}
    end)
  end

  defp diff_relationships(entity_type, old_members, new_members) do
    old_names = Enum.map(old_members, &elem(&1, 0))
    new_names = Enum.map(new_members, &elem(&1, 0))
    deleted = old_names -- new_names
    added = new_names -- old_names

    add_ops =
      for {name, type, opts} <- new_members, name in added do
        %{op: :add_relationship, entity: entity_type, name: name, type: type, opts: opts}
      end

    delete_ops = Enum.map(deleted, &%{op: :delete_relationship, entity: entity_type, name: &1})

    old_by_name = Map.new(old_members, fn {name, type, opts} -> {name, {type, opts}} end)
    change_ops = Enum.flat_map(new_members, &relationship_change_op(entity_type, old_by_name, &1))

    question_fun = fn withheld_ops ->
      deleted_members = Enum.filter(old_members, &(elem(&1, 0) in deleted))
      added_members = Enum.filter(new_members, &(elem(&1, 0) in added))

      %{
        kind: :relationships,
        entity: entity_type,
        deleted: deleted,
        added: added,
        hints: member_rename_hints(entity_type, deleted_members, added_members),
        withheld_ops: withheld_ops
      }
    end

    add_ops
    |> class_plan(change_ops, delete_ops, deleted, added, question_fun)
    |> withhold_unfilled(entity_type, new_members, old_members)
  end

  # A created entity type whose attribute name set equals a deleted one's looks like a
  # rename - empty sets stay unpaired, matching nothing is no signal.
  defp entity_rename_hints(deleted, created, replayed, current) do
    for old <- deleted,
        new <- created,
        names = attribute_names(replayed.entities[old]),
        names != [],
        names == attribute_names(current.entities[new]) do
      {:rename, old, new}
    end
  end

  # The replace interpretation of an enum value change: drop what left, add what arrived
  # positioned against the values already in place, and reorder when the surviving
  # values also moved (positions alone cannot express that).
  defp enum_replace_ops(entity_type, attribute, old_values, new_values) do
    deleted = old_values -- new_values
    surviving = old_values -- deleted

    delete_ops =
      Enum.map(deleted, fn value ->
        %{op: :delete_enum_value, entity: entity_type, attribute: attribute, value: value}
      end)

    {add_ops, placed} = enum_add_ops(entity_type, attribute, surviving, new_values)

    reorder_ops =
      if placed == new_values do
        []
      else
        [
          %{
            op: :reorder_enum_values,
            entity: entity_type,
            attribute: attribute,
            values: new_values
          }
        ]
      end

    delete_ops ++ add_ops ++ reorder_ops
  end

  defp enum_add_ops(entity_type, attribute, surviving, new_values) do
    added = Enum.reject(new_values, &(&1 in surviving))

    {reversed_ops, placed} =
      Enum.reduce(added, {[], surviving}, fn value, {ops, placed} ->
        opts = enum_position_opts(value, new_values, placed)

        op = %{
          op: :add_enum_value,
          entity: entity_type,
          attribute: attribute,
          value: value,
          opts: opts
        }

        {[op | ops], place_enum_value(placed, value, opts)}
      end)

    {Enum.reverse(reversed_ops), placed}
  end

  # A new value is placed after the nearest already-placed value preceding it, or before
  # the nearest one following it when it comes first - an all-new list just appends.
  defp enum_position_opts(value, new_values, placed) do
    index = Enum.find_index(new_values, &(&1 == value))
    {preceding, [_value | following]} = Enum.split(new_values, index)

    preceding_ref =
      preceding
      |> Enum.reverse()
      |> Enum.find(&(&1 in placed))

    following_ref = Enum.find(following, &(&1 in placed))

    cond do
      preceding_ref -> [after: preceding_ref]
      following_ref -> [before: following_ref]
      true -> []
    end
  end

  defp enum_value_plan(entity_type, old_by_name, {name, :enum, new_opts}) do
    case old_by_name[name] do
      {:enum, old_opts} ->
        old_values = Keyword.fetch!(old_opts, :values)
        new_values = Keyword.fetch!(new_opts, :values)

        enum_values_plan(entity_type, name, old_values, new_values)

      _other ->
        {[], []}
    end
  end

  defp enum_value_plan(_entity_type, _old_by_name, _member), do: {[], []}

  defp enum_values_plan(entity_type, attribute, old_values, new_values) do
    deleted = old_values -- new_values
    added = new_values -- old_values
    ops = enum_replace_ops(entity_type, attribute, old_values, new_values)

    if deleted != [] and added != [] do
      question = %{
        kind: :enum_values,
        entity: entity_type,
        attribute: attribute,
        deleted: deleted,
        added: added,
        hints: pair_hint(deleted, added),
        withheld_ops: ops
      }

      {[], [question]}
    else
      {ops, []}
    end
  end

  defp entity_role_change_op(entity_type, old_by_name, {name, new_opts}) do
    case old_by_name[name] do
      nil ->
        []

      old_opts ->
        changes = opts_delta(old_opts, new_opts, [])

        if changes == [] do
          []
        else
          [%{op: :change_role, entity: entity_type, name: name, changes: changes}]
        end
    end
  end

  defp extends_delta(%{extends: []}), do: nil

  defp extends_delta(%{extends: extends}), do: extends

  defp fill_member(%{changes: changes} = op), do: {op.op, op.name, changes}

  defp fill_member(op), do: {op.op, op.name, op.type, op.opts}

  defp framework_names(entity_type) do
    if Reflection.job?(entity_type), do: Job.framework_field_names(), else: []
  end

  defp frees_column?(%{op: op}) when op in [:delete_attribute, :delete_relationship], do: true

  # A to-one turning into a to-many leaves its column for a join table.
  defp frees_column?(%{op: :change_relationship, changes: changes}),
    do: is_list(Keyword.get(changes, :type))

  defp frees_column?(_op), do: false

  defp key_ops(kind, entity_type, keys) do
    Enum.map(keys, &%{op: kind, entity: entity_type, fields: &1})
  end

  # A deleted and an added member of the same type look like a rename - only when each
  # is the single member of that type on its side, so the pairing is unambiguous. A job's framework
  # fields are left out: the framework sets them, so none of them is an app's member renamed.
  defp member_rename_hints(entity_type, deleted_members, added_members) do
    framework_names = framework_names(entity_type)
    deleted_by_type = rename_candidates(deleted_members, framework_names)
    added_by_type = rename_candidates(added_members, framework_names)

    deleted_by_type
    |> Enum.flat_map(fn {type, deleted_of_type} ->
      case {deleted_of_type, added_by_type[type]} do
        {[old], [new]} -> [{:rename, elem(old, 0), elem(new, 0)}]
        _other -> []
      end
    end)
    |> Enum.sort()
  end

  defp opts_delta(old_opts, new_opts, excluded_keys) do
    keys = Enum.uniq(Keyword.keys(old_opts) ++ Keyword.keys(new_opts)) -- excluded_keys

    keys
    |> Enum.flat_map(fn key ->
      old_value = Keyword.fetch(old_opts, key)
      new_value = Keyword.fetch(new_opts, key)

      cond do
        # Strict, since 1 == 1.0 would keep an integer default on an attribute turning float.
        old_value === new_value -> []
        new_value == :error -> [{key, Model.neutral_value(key)}]
        true -> [{key, elem(new_value, 1)}]
      end
    end)
    |> Enum.sort()
  end

  defp member_names(members), do: Enum.map(members, &elem(&1, 0))

  defp merge_plans(plans) do
    Enum.reduce(plans, {[], []}, fn {ops, questions}, {acc_ops, acc_questions} ->
      {acc_ops ++ ops, acc_questions ++ questions}
    end)
  end

  defp names_any?(fields, names), do: Enum.any?(fields, &(&1 in names))

  defp pair_hint([old], [new]), do: [{:rename, old, new}]

  defp pair_hint(_deleted, _added), do: []

  defp place_enum_value(placed, value, opts) do
    cond do
      opts[:after] ->
        List.insert_at(placed, Enum.find_index(placed, &(&1 == opts[:after])) + 1, value)

      opts[:before] ->
        List.insert_at(placed, Enum.find_index(placed, &(&1 == opts[:before])), value)

      true ->
        List.insert_at(placed, -1, value)
    end
  end

  # A backfill answering a fill applies apart from the ops around it, so a member a fill adds
  # can't take the column of one the ops below it take away. Every fill question of the entity
  # type names the ops freeing such a column, since moving them above the fills changes what each
  # fill can read.
  defp put_freeing_ops({ops, questions}, old_entry) do
    attribute_columns =
      for {name, _type, _opts} <- old_entry.attributes, do: {name, Atom.to_string(name)}

    to_one_columns =
      for {name, type, _opts} <- old_entry.relationships,
          not is_list(type),
          do: {name, Mapper.reference_column_name(name)}

    old_columns = Map.new(attribute_columns ++ to_one_columns)

    taken =
      questions
      |> Enum.filter(&(&1.kind == :fill))
      |> Enum.flat_map(& &1.withheld_ops)
      |> Enum.map(&added_column/1)
      |> Enum.reject(&is_nil/1)

    freeing_ops =
      Enum.filter(ops, &(frees_column?(&1) and Map.get(old_columns, &1.name) in taken))

    questions =
      Enum.map(questions, fn
        %{kind: :fill} = question -> %{question | freeing_ops: freeing_ops}
        question -> question
      end)

    {ops, questions}
  end

  # A key leaves before the members it names and arrives after them: the replay refuses a
  # field deleted from under a key, and a key over a field that is not there yet.
  #
  # A key spelled the same on both sides still leaves and comes back when a member it names
  # is deleted: the name returned as the other kind of member, an attribute where a to-one
  # was or the reverse, and the key's index is over another column now.
  #
  # A key that names a member a question asks about waits with that question. Answered as a
  # rename, the key follows the field and there is nothing left to delete - a delete_unique
  # written ahead of the answer would name a key the rename just respelled, and the
  # add_unique of its new spelling a key already there. So the delete is withheld, and with
  # it the adds naming what the same question saw arrive. Every question whose members the
  # key names carries it, since each is answered on its own. Whatever the answers leave
  # undone is the next generated file's to say.
  defp put_key_ops({ops, questions}, entity_type, old_entry, new_entry) do
    rebuilt = Enum.filter(old_entry.uniques, &rebuilt_key?(&1, old_entry, new_entry))

    delete_ops =
      key_ops(:delete_unique, entity_type, (old_entry.uniques -- new_entry.uniques) ++ rebuilt)

    add_ops =
      key_ops(:add_unique, entity_type, (new_entry.uniques -- old_entry.uniques) ++ rebuilt)

    asked = Enum.map(questions, &withhold_key_ops(&1, delete_ops, add_ops))
    held = Enum.flat_map(asked, fn {_question, held_ops} -> held_ops end)

    {(delete_ops -- held) ++ ops ++ (add_ops -- held), Enum.map(asked, &elem(&1, 0))}
  end

  defp rebuilt_key?(fields, old_entry, new_entry) do
    deleted_names =
      (member_names(old_entry.attributes) -- member_names(new_entry.attributes)) ++
        (member_names(old_entry.relationships) -- member_names(new_entry.relationships))

    fields in new_entry.uniques and names_any?(fields, deleted_names)
  end

  defp relationship_change_op(entity_type, old_by_name, {name, new_type, new_opts}) do
    case old_by_name[name] do
      nil ->
        []

      {old_type, old_opts} ->
        type_changes = if old_type == new_type, do: [], else: [type: new_type]
        changes = Enum.sort(type_changes ++ opts_delta(old_opts, new_opts, []))

        if changes == [] do
          []
        else
          [%{op: :change_relationship, entity: entity_type, name: name, changes: changes}]
        end
    end
  end

  # The given members by type, with the named ones left out.
  defp rename_candidates(members, left_out_names) do
    members
    |> Enum.reject(&(elem(&1, 0) in left_out_names))
    |> Enum.group_by(&elem(&1, 1))
  end

  defp unfilled_add?(%{op: :add_attribute} = op) do
    op.opts[:optional] != true and not Keyword.has_key?(op.opts, :default)
  end

  defp unfilled_add?(%{op: :add_relationship, type: type} = op) when not is_list(type) do
    op.opts[:optional] != true
  end

  defp unfilled_add?(_op), do: false

  # A member turning required with nothing to fill its nils: no default, or one that can't fill
  # them because the type changes in the same op. A to-many holds no nil, and one narrowing to a
  # to-one is refused whatever the answer, so it isn't asked about.
  defp unfilled_tightening?(%{op: :change_attribute} = op, members, _old_members) do
    {_name, _type, opts} = List.keyfind!(members, op.name, 0)

    op.changes[:optional] == false and
      (is_nil(opts[:default]) or Keyword.has_key?(op.changes, :type))
  end

  defp unfilled_tightening?(%{op: :change_relationship} = op, members, old_members) do
    {_name, type, _opts} = List.keyfind!(members, op.name, 0)
    {_name, old_type, _opts} = List.keyfind!(old_members, op.name, 0)

    op.changes[:optional] == false and not is_list(type) and not is_list(old_type)
  end

  defp unfilled_tightening?(_op, _members, _old_members), do: false

  defp withhold_key_ops(%{kind: kind} = question, delete_ops, add_ops)
       when kind in [:attributes, :relationships] do
    held_deletes = Enum.filter(delete_ops, &names_any?(&1.fields, question.deleted))

    held_adds =
      if held_deletes == [],
        do: [],
        else: Enum.filter(add_ops, &names_any?(&1.fields, question.added))

    withheld_ops = held_deletes ++ question.withheld_ops ++ held_adds

    {%{question | withheld_ops: withheld_ops}, held_deletes ++ held_adds}
  end

  defp withhold_key_ops(question, _delete_ops, _add_ops), do: {question, []}

  # An attribute or to-one added to an entity the history already carries meets rows that predate
  # it, and a required one leaves them without a value, as a member turning required does for the
  # rows holding nil. Which value is the author's to know - the model cannot hold it, and the
  # database it will meet is not the one being generated against - so the op is withheld and
  # asked about, the same way an ambiguous rename is. Entities created in this file are exempt:
  # their table is born empty.
  defp withhold_unfilled({ops, questions}, entity_type, members, old_members) do
    {unfilled, filled} =
      Enum.split_with(ops, &(unfilled_add?(&1) or unfilled_tightening?(&1, members, old_members)))

    if unfilled == [] do
      {ops, questions}
    else
      question = %{
        kind: :fill,
        entity: entity_type,
        attributes: Enum.map(unfilled, & &1.name),
        members: Enum.map(unfilled, &fill_member/1),
        withheld_ops: unfilled,
        freeing_ops: []
      }

      {filled, Enum.concat(questions, [question])}
    end
  end
end
