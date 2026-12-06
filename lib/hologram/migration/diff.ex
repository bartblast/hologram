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
  no-intent interpretation, emitted only if the human confirms it). A :fill or :move question
  also carries :freeing_ops, the ops taking away a member whose column a fill of the same entity
  type takes. Ops carry no lines - the generator assigns them at render.

  A question carries :moves when attributes of one entity type look moved to another, or back:
  each names the :op a backfill of the given :value goes on, the :target type at the other end and
  the :attributes it moves. The value is {:create, pairs}, the target's members with the field of
  the source row each takes, or {:path, names}, what a field reads through a to-one. Its :notes say
  what the op needs besides: {:gives, names}, target members the create has to give too,
  {:values_first, names}, enums gaining values here that a create can't write yet,
  {:nils_refused, names}, required target members a create gives a nil some rows hold, :nil_refused,
  a required attribute a path gives a nil, and {:name_taken, name}, a to-one the path reads through
  whose name a new attribute takes. A :move question, unlike the others, withholds nothing: its op
  is among the plan's ops, or, when the link points from the target, it's a temporary one followed
  by its :later_ops.

  A :delete question is about what tabs opened before the deploy get for what its :op deletes. It
  withholds nothing either: the op is among the plan's ops, and the answer goes in its place. Its
  :old_clients_get lists what the option can be there: {:path, names} and
  {:most_common, target, link, name}, reading the place a suggested backfill moves the values to,
  :value, one the author writes, nil, and []. An :attributes, :relationships or :entity_types
  question carries :old_clients_get too, the same list by deleted member or type, without those
  that can't take the option. A plan that changes, adds or removes the user entity type has
  neither, since those tabs reload then whatever the option says.
  """
  @spec diff(%{atom => any}, %{atom => any}) :: %{atom => any}
  def diff(replayed, current) do
    {entity_ops, entity_questions} = diff_entities(replayed, current)
    {member_ops, member_questions} = diff_members(replayed, current)
    {role_ops, role_questions} = diff_global_roles(replayed, current)

    {user_entity_type_ops, user_entity_type_questions} = user_entity_type_plan(replayed, current)

    ops = entity_ops ++ member_ops ++ role_ops ++ user_entity_type_ops

    questions =
      entity_questions ++ member_questions ++ role_questions ++ user_entity_type_questions

    if user_entity_type_changes?(replayed, current) do
      %{ops: ops, questions: questions}
    else
      %{
        ops: ops,
        questions:
          Enum.map(questions, &put_old_values(&1, questions, replayed, current)) ++
            delete_questions(ops, questions, replayed, current)
      }
    end
  end

  @doc """
  Returns true if the user entity type changes between the given models whatever the questions are
  answered with. One that disappeared as another type appeared can be a rename, which isn't such a
  change.
  """
  @spec user_entity_type_changes?(%{atom => any}, %{atom => any}) :: boolean
  def user_entity_type_changes?(%{user_entity_type: type}, %{user_entity_type: type}),
    do: false

  def user_entity_type_changes?(
        %{user_entity_type: from} = replayed,
        %{user_entity_type: to} = current
      ) do
    from == nil or to == nil or is_map_key(current.entity_types, from) or
      is_map_key(replayed.entity_types, to)
  end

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

  # The to-ones the target gains to the given type, with those it had to another type. A job's actor
  # is left out, since the framework sets it.
  defp arriving_links(entity_type, target, replayed, current) do
    old_links =
      case replayed.entity_types[target] do
        nil -> []
        old_entry -> Enum.map(old_entry.relationships, &{elem(&1, 0), elem(&1, 1)})
      end

    framework_names = framework_names(target)

    for {name, ^entity_type, _opts} <- current.entity_types[target].relationships,
        name not in framework_names,
        {name, entity_type} not in old_links,
        do: name
  end

  defp attribute_names(entry), do: Enum.map(entry.attributes, &elem(&1, 0))

  # The to-ones a row created from a row of the given type points back at it with: those the target
  # gains, and the required ones it had, which the create can't leave out.
  defp back_links(entity_type, target, replayed, current) do
    arriving = arriving_links(entity_type, target, replayed, current)

    for {name, ^entity_type, opts} <- current.entity_types[target].relationships,
        name in arriving or opts[:optional] != true,
        do: name
  end

  defp class_plan(add_ops, update_ops, delete_ops, deleted, added, question_fun) do
    if deleted != [] and added != [] do
      question = question_fun.(add_ops ++ delete_ops)

      {update_ops, [question]}
    else
      {add_ops ++ update_ops ++ delete_ops, []}
    end
  end

  defp creation_ops(entity_type, entry) do
    attribute_ops =
      Enum.map(entry.attributes, fn {name, type, opts} ->
        %{op: :add_attribute, entity_type: entity_type, name: name, type: type, opts: opts}
      end)

    relationship_ops =
      Enum.map(entry.relationships, fn {name, type, opts} ->
        %{op: :add_relationship, entity_type: entity_type, name: name, type: type, opts: opts}
      end)

    role_ops =
      Enum.map(entry.roles, fn {name, opts} ->
        %{op: :add_role, entity_type: entity_type, name: name, opts: opts}
      end)

    member_ops = attribute_ops ++ relationship_ops ++ role_ops

    [
      %{op: :create_entity_type, entity_type: entity_type}
      | member_ops ++ key_ops(:add_unique, entity_type, entry.uniques)
    ]
  end

  # A delete takes away what tabs opened before the deploy still read, and only the author knows what
  # they can be given for it.
  defp delete_questions(ops, questions, replayed, current) do
    for op <- ops,
        values = old_values(op, questions, replayed, current),
        values != [],
        do: %{
          kind: :delete,
          entity_type: op.entity_type,
          op: op,
          old_clients_get: values,
          withheld_ops: []
        }
  end

  defp attribute_update_op(entity_type, old_by_name, {name, new_type, new_opts}) do
    case old_by_name[name] do
      nil ->
        []

      {old_type, old_opts} ->
        changes = attribute_changes(old_type, new_type, old_opts, new_opts)

        if changes == [] do
          []
        else
          [%{op: :update_attribute, entity_type: entity_type, name: name, changes: changes}]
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
        %{op: :add_attribute, entity_type: entity_type, name: name, type: type, opts: opts}
      end

    delete_ops = Enum.map(deleted, &%{op: :delete_attribute, entity_type: entity_type, name: &1})

    old_by_name = Map.new(old_members, fn {name, type, opts} -> {name, {type, opts}} end)
    update_ops = Enum.flat_map(new_members, &attribute_update_op(entity_type, old_by_name, &1))

    enum_plans = Enum.map(new_members, &enum_value_plan(entity_type, old_by_name, &1))

    question_fun = fn withheld_ops ->
      deleted_members = Enum.filter(old_members, &(elem(&1, 0) in deleted))
      added_members = Enum.filter(new_members, &(elem(&1, 0) in added))

      %{
        kind: :attributes,
        entity_type: entity_type,
        deleted: deleted,
        added: added,
        hints: member_rename_hints(entity_type, deleted_members, added_members),
        withheld_ops: withheld_ops
      }
    end

    class_plan =
      add_ops
      |> class_plan(update_ops, delete_ops, deleted, added, question_fun)
      |> withhold_unfilled(entity_type, new_members, old_members)

    merge_plans([class_plan | enum_plans])
  end

  defp diff_entities(replayed, current) do
    deleted = Enum.sort(Map.keys(replayed.entity_types) -- Map.keys(current.entity_types))
    created = Enum.sort(Map.keys(current.entity_types) -- Map.keys(replayed.entity_types))

    create_ops = Enum.flat_map(created, &creation_ops(&1, current.entity_types[&1]))
    delete_ops = Enum.map(deleted, &%{op: :delete_entity_type, entity_type: &1})

    if deleted != [] and created != [] do
      question = %{
        kind: :entity_types,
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

  # The required attributes of the target the source rows can hold nil for, which the create is
  # refused over. The target's declared default doesn't step in for a nil given. A create on an
  # optional to-one passes over a row whose every given value is nil, so a value is never refused when
  # it's the only one, with none to be added by hand.
  defp create_nil_notes(op, pairs, notes, source_members, target_members) do
    passes_over_nil? = op.op == :add_relationship and op.opts[:optional] == true

    names =
      for {name, field} <- pairs,
          field != :id,
          {_name, _type, source_opts} = List.keyfind!(source_members, name, 0),
          {_name, _type, target_opts} = List.keyfind!(target_members, name, 0),
          source_opts[:optional] == true and target_opts[:optional] != true,
          do: name

    lone? = match?([_pair], pairs) and not Keyword.has_key?(notes, :gives)

    if names == [] or (passes_over_nil? and lone?),
      do: [],
      else: [nils_refused: names]
  end

  # What a create with the given pairs needs besides them. A create can't write an enum value that
  # the file adds, as a value it gives or as the default of an attribute it leaves out, so the values
  # have to be in the history first.
  defp create_notes(pairs, source_members, old_target, new_target) do
    required =
      for {name, _type, opts} <- new_target.attributes,
          opts[:optional] != true and not Keyword.has_key?(opts, :default),
          do: name

    required_links =
      for {name, type, opts} <- new_target.relationships,
          not is_list(type) and opts[:optional] != true,
          do: name

    given = Keyword.keys(pairs)

    gives = Enum.reject(required ++ required_links, &(&1 in given))

    given_enums =
      for {name, :enum, opts} <- source_members, name in given, do: {name, opts[:values]}

    default_enums =
      for {name, :enum, opts} <- new_target.attributes,
          name not in given and opts[:default] != nil,
          do: {name, [opts[:default]]}

    values_first =
      for {name, written} <- given_enums ++ default_enums,
          old_target != nil,
          {_name, :enum, old_opts} <- [List.keyfind(old_target.attributes, name, 0)],
          written -- Keyword.fetch!(old_opts, :values) != [],
          do: name

    Enum.reject([gives: gives, values_first: values_first], &match?({_note, []}, &1))
  end

  defp diff_entity_members(entity_type, replayed, current) do
    old_entry = replayed.entity_types[entity_type]
    new_entry = current.entity_types[entity_type]

    plans = [
      diff_attributes(entity_type, old_entry.attributes, new_entry.attributes),
      diff_relationships(entity_type, old_entry.relationships, new_entry.relationships),
      diff_entity_roles(entity_type, old_entry.roles, new_entry.roles)
    ]

    plans
    |> merge_plans()
    |> put_key_ops(entity_type, old_entry, new_entry)
    |> put_extracts(entity_type, replayed, current)
    |> put_merges(entity_type, replayed, current)
    |> put_freeing_ops(old_entry)
  end

  defp diff_entity_roles(entity_type, old_members, new_members) do
    old_names = Enum.map(old_members, &elem(&1, 0))
    new_names = Enum.map(new_members, &elem(&1, 0))
    deleted = old_names -- new_names
    added = new_names -- old_names

    add_ops =
      for {name, opts} <- new_members, name in added do
        %{op: :add_role, entity_type: entity_type, name: name, opts: opts}
      end

    delete_ops =
      deleted
      |> order_role_deletes(old_members)
      |> Enum.map(&%{op: :delete_role, entity_type: entity_type, name: &1})

    old_by_name = Map.new(old_members)
    update_ops = Enum.flat_map(new_members, &entity_role_update_op(entity_type, old_by_name, &1))

    question_fun = fn withheld_ops ->
      %{
        kind: :roles,
        entity_type: entity_type,
        deleted: deleted,
        added: added,
        hints: pair_hint(deleted, added),
        withheld_ops: withheld_ops
      }
    end

    class_plan(add_ops, update_ops, delete_ops, deleted, added, question_fun)
  end

  defp diff_global_roles(replayed, current) do
    old_modules = member_names(replayed.roles)
    new_modules = member_names(current.roles)
    deleted = old_modules -- new_modules
    added = new_modules -- old_modules

    create_ops =
      for {module, opts} <- current.roles, module in added do
        %{op: :create_role, role: module, opts: opts}
      end

    delete_ops =
      deleted
      |> order_role_deletes(replayed.roles)
      |> Enum.map(&%{op: :delete_role, role: &1})

    update_ops =
      for {module, new_opts} <- current.roles,
          {:ok, old_opts} <- [Keyword.fetch(replayed.roles, module)],
          changes = opts_delta(old_opts, new_opts, []),
          changes != [] do
        %{op: :update_role, role: module, changes: changes}
      end

    if deleted != [] and added != [] do
      question = %{
        kind: :roles,
        deleted: deleted,
        added: added,
        hints: pair_hint(deleted, added),
        withheld_ops: create_ops ++ delete_ops
      }

      {update_ops, [question]}
    else
      {create_ops ++ update_ops ++ delete_ops, []}
    end
  end

  defp diff_members(replayed, current) do
    surviving =
      replayed.entity_types
      |> Map.keys()
      |> Enum.filter(&Map.has_key?(current.entity_types, &1))
      |> Enum.sort()

    Enum.reduce(surviving, {[], []}, fn entity_type, {acc_ops, acc_questions} ->
      {ops, questions} = diff_entity_members(entity_type, replayed, current)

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
        %{op: :add_relationship, entity_type: entity_type, name: name, type: type, opts: opts}
      end

    delete_ops =
      Enum.map(deleted, &%{op: :delete_relationship, entity_type: entity_type, name: &1})

    old_by_name = Map.new(old_members, fn {name, type, opts} -> {name, {type, opts}} end)
    update_ops = Enum.flat_map(new_members, &relationship_update_op(entity_type, old_by_name, &1))

    question_fun = fn withheld_ops ->
      deleted_members = Enum.filter(old_members, &(elem(&1, 0) in deleted))
      added_members = Enum.filter(new_members, &(elem(&1, 0) in added))

      %{
        kind: :relationships,
        entity_type: entity_type,
        deleted: deleted,
        added: added,
        hints: member_rename_hints(entity_type, deleted_members, added_members),
        withheld_ops: withheld_ops
      }
    end

    add_ops
    |> class_plan(update_ops, delete_ops, deleted, added, question_fun)
    |> withhold_unfilled(entity_type, new_members, old_members)
  end

  # A created entity type whose attribute name set equals a deleted one's looks like a
  # rename - empty sets stay unpaired, matching nothing is no signal.
  defp entity_rename_hints(deleted, created, replayed, current) do
    for old <- deleted,
        new <- created,
        names = attribute_names(replayed.entity_types[old]),
        names != [],
        names == attribute_names(current.entity_types[new]) do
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
        %{op: :delete_enum_value, entity_type: entity_type, attribute: attribute, value: value}
      end)

    {add_ops, placed} = enum_add_ops(entity_type, attribute, surviving, new_values)

    reorder_ops =
      if placed == new_values do
        []
      else
        [
          %{
            op: :reorder_enum_values,
            entity_type: entity_type,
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
          entity_type: entity_type,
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
        entity_type: entity_type,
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

  defp entity_role_update_op(entity_type, old_by_name, {name, new_opts}) do
    case old_by_name[name] do
      nil ->
        []

      old_opts ->
        changes = opts_delta(old_opts, new_opts, [])

        if changes == [] do
          []
        else
          [%{op: :update_role, entity_type: entity_type, name: name, changes: changes}]
        end
    end
  end

  # The created rows hold what the source rows hold in the attributes both types declare, and
  # point back at them through the to-ones the target gains. The framework fields of a job take no
  # values, since the framework sets them.
  defp extract_moves(op, entity_type, target, deleted_members, replayed, current) do
    with %{attributes: target_members} <- current.entity_types[target],
         [_name | _names] = names <-
           deleted_members
           |> shared_names(target_members)
           |> Enum.filter(&(readable?(&1) and &1 not in framework_names(target))) do
      links = back_links(entity_type, target, replayed, current)
      pairs = Enum.map(names, &{&1, &1}) ++ Enum.map(links, &{&1, :id})

      notes =
        create_notes(
          pairs,
          deleted_members,
          replayed.entity_types[target],
          current.entity_types[target]
        )

      nil_notes = create_nil_notes(op, pairs, notes, deleted_members, target_members)

      [
        %{
          op: op,
          value: {:create, pairs},
          target: target,
          attributes: names,
          later_ops: [],
          notes: notes ++ nil_notes
        }
      ]
    else
      _no_match -> []
    end
  end

  # The type a create backfill on the op would make rows of. A to-one turning required takes one
  # for its rows holding nil, and is withheld whenever it can. A job's actor takes none, since the
  # framework sets it.
  defp extract_target(%{op: :add_relationship, type: type}, _new_entry, _withheld?)
       when not is_list(type),
       do: type

  defp extract_target(%{op: :update_relationship, name: name}, new_entry, true) do
    {_name, type, _opts} = List.keyfind!(new_entry.relationships, name, 0)

    type
  end

  defp extract_target(_op, _new_entry, _withheld?), do: nil

  defp fill_member(%{changes: changes} = op), do: {op.op, op.name, changes}

  defp fill_member(op), do: {op.op, op.name, op.type, op.opts}

  defp fill_question(entity_type, ops) do
    %{
      kind: :fill,
      entity_type: entity_type,
      attributes: Enum.map(ops, & &1.name),
      members: Enum.map(ops, &fill_member/1),
      withheld_ops: ops,
      freeing_ops: []
    }
  end

  # Whether a filter can name the link's field, which it can't for a link named with ? or !.
  defp filterable?(link), do: readable?(link) and not String.ends_with?("#{link}", ["?", "!"])

  defp framework_names(entity_type) do
    if Reflection.job?(entity_type), do: Job.framework_field_names(), else: []
  end

  defp frees_column?(%{op: op}) when op in [:delete_attribute, :delete_relationship], do: true

  # A to-one turning into a to-many leaves its column for a join table.
  defp frees_column?(%{op: :update_relationship, changes: changes}),
    do: is_list(Keyword.get(changes, :type))

  defp frees_column?(_op), do: false

  # A delete names a key by its fields alone, since two keys can't share them.
  defp key_ops(:add_unique, entity_type, keys) do
    Enum.map(keys, fn {fields, opts} ->
      %{op: :add_unique, entity_type: entity_type, fields: fields, opts: opts}
    end)
  end

  defp key_ops(:delete_unique, entity_type, keys) do
    Enum.map(keys, fn {fields, _opts} ->
      %{op: :delete_unique, entity_type: entity_type, fields: fields}
    end)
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

  # Whether only the rows a create makes hold a row of the source type in the to-one. One the target
  # had is held by its own rows too, and so is a required one it gains, once those are filled. The
  # same goes for what the target or the to-one can have been called before.
  defp made_only?(link, target, replayed, current) do
    case replayed.entity_types[target] do
      nil ->
        Map.keys(replayed.entity_types) -- Map.keys(current.entity_types) == []

      old_entry ->
        {_name, _type, opts} = List.keyfind!(current.entity_types[target].relationships, link, 0)

        not List.keymember?(old_entry.relationships, link, 0) and opts[:optional] == true and
          not maybe_renamed?(link, target, replayed, current)
    end
  end

  # Whether an added to-one can be a deleted one of the entity type under a new name, also when their
  # target can be renamed itself.
  defp maybe_renamed?(link, entity_type, replayed, current) do
    new_members = current.entity_types[entity_type].relationships
    {_name, target, _opts} = List.keyfind!(new_members, link, 0)

    Enum.any?(replayed.entity_types[entity_type].relationships, fn {name, old_target, _opts} ->
      not List.keymember?(new_members, name, 0) and
        (old_target == target or
           (is_atom(old_target) and not is_map_key(current.entity_types, old_target) and
              not is_map_key(replayed.entity_types, target)))
    end)
  end

  # What the attribute's values can be read as where the suggested backfills move them. An op freeing
  # a column a fill takes is above the fill, so there's nothing to read there yet. A to-one turning
  # required moves only the values of the rows with no link, so the others would read a row that
  # holds another value.
  defp moved_values(op, old_member, questions, replayed, current) do
    for %{entity_type: entity_type, moves: moves} = question <- questions,
        entity_type == op.entity_type,
        op not in Map.get(question, :freeing_ops, []),
        %{op: %{op: :add_relationship}, value: {:create, pairs}} = move <- moves,
        {op.name, op.name} in pairs,
        target_member =
          List.keyfind!(current.entity_types[move.target].attributes, op.name, 0),
        sent?(target_member) and same_type?(target_member, old_member),
        value = moved_value(op, move, target_member, replayed, current),
        value != nil,
        uniq: true,
        do: value
  end

  # A to-one can't be read through while an attribute of its name is there, nor above the delete
  # freeing its column. One that can be renamed leads to rows holding values of their own.
  defp moved_value(op, %{later_ops: []} = move, {name, _type, _opts}, replayed, current) do
    link = move.op.name
    old_names = attribute_names(replayed.entity_types[op.entity_type])

    if readable?(link) and link not in old_names and
         Atom.to_string(op.name) != Mapper.reference_column_name(link) and
         not maybe_renamed?(link, op.entity_type, replayed, current),
       do: {:path, [link, name]}
  end

  # The temporary to-one is gone by then, so it's read from the rows pointing at this one. The most
  # common float isn't well defined.
  defp moved_value(_op, _move, {_name, :float, _opts}, _replayed, _current), do: nil

  defp moved_value(_op, move, {name, _type, _opts}, replayed, current) do
    {:create, pairs} = move.value

    Enum.find_value(pairs, fn {link, field} ->
      if field == :id and filterable?(link) and made_only?(link, move.target, replayed, current),
        do: {:most_common, move.target, link, name}
    end)
  end

  # What old_clients_get can be on the delete, or [] when it isn't for it. Old tabs reload when the
  # user entity type goes, whatever the option says.
  defp old_values(
         %{op: :delete_entity_type, entity_type: entity_type},
         _questions,
         replayed,
         _current
       ) do
    if entity_type == replayed.user_entity_type, do: [], else: [[]]
  end

  defp old_values(%{op: kind, entity_type: entity_type} = op, questions, replayed, current)
       when kind in [:delete_attribute, :delete_relationship] do
    entry = replayed.entity_types[entity_type]
    members = if kind == :delete_attribute, do: entry.attributes, else: entry.relationships
    {name, type, opts} = member = List.keyfind!(members, op.name, 0)

    cond do
      not sent?(member) or name in framework_names(entity_type) ->
        []

      is_list(type) ->
        [[]]

      true ->
        moved =
          if kind == :delete_attribute,
            do: moved_values(op, member, questions, replayed, current),
            else: []

        moved ++ [:value] ++ if(opts[:optional] == true, do: [nil], else: [])
    end
  end

  defp old_values(_op, _questions, _replayed, _current), do: []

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

  defp merge_moves(%{op: :add_attribute, name: name} = op, links, new_names, replayed) do
    for {link, target, link_opts} <- links,
        %{attributes: target_members} <- [replayed.entity_types[target]],
        shared_names(target_members, [{name, op.type, op.opts}]) != [] do
      {_name, _type, target_opts} = List.keyfind!(target_members, name, 0)

      # The declared default of the attribute doesn't step in for a nil the path gives.
      nil_refused? =
        op.opts[:optional] != true and
          (link_opts[:optional] == true or target_opts[:optional] == true)

      notes =
        if(nil_refused?, do: [:nil_refused], else: []) ++
          if(link in new_names, do: [name_taken: link], else: [])

      %{
        op: op,
        value: {:path, [link, name]},
        target: target,
        attributes: [name],
        later_ops: [],
        notes: notes
      }
    end
  end

  defp merge_moves(_op, _links, _new_names, _replayed), do: []

  defp move_question(entity_type, target, moves) do
    %{
      kind: :move,
      entity_type: entity_type,
      target: target,
      attributes: hd(moves).attributes,
      moves: moves,
      withheld_ops: [],
      freeing_ops: []
    }
  end

  defp names_any?(fields, names), do: Enum.any?(fields, &(&1 in names))

  # The replay refuses the delete of a role another one still extends, so a role comes after the
  # deleted ones extending it. The alphabet decides where that leaves a choice.
  defp order_role_deletes([], _old_roles), do: []

  defp order_role_deletes(names, old_roles) do
    extended =
      for {name, opts} <- old_roles,
          name in names,
          target <- List.wrap(opts[:extends]),
          target != name,
          do: target

    # Every role left is extended only when hand-written ops made roles extend each other in a
    # cycle, which the declarations can't hold. The first one is taken then.
    next = Enum.find(names, hd(names), &(&1 not in extended))

    [next | order_role_deletes(List.delete(names, next), old_roles)]
  end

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

  # Attributes that disappear from a type gaining a to-one, whose target declares the same ones,
  # look extracted into the target. The values go with the attributes unless a create backfill
  # moves them, so the question is asked of an optional to-one too. The target gaining a to-one to
  # the type is the same move with the link the other way around, and its rows are made through a
  # to-one that lives for the file alone.
  defp put_extracts({ops, questions}, entity_type, replayed, current) do
    old_entry = replayed.entity_types[entity_type]
    new_entry = current.entity_types[entity_type]
    new_names = attribute_names(new_entry)
    deleted_members = Enum.reject(old_entry.attributes, &(elem(&1, 0) in new_names))
    framework_names = framework_names(entity_type)

    moves_fun = fn op, withheld? ->
      target =
        if op[:name] not in framework_names, do: extract_target(op, new_entry, withheld?)

      extract_moves(op, entity_type, target, deleted_members, replayed, current)
    end

    asked = put_question_moves(questions, [:fill, :relationships], &moves_fun.(&1, true))
    asked_moves = Enum.flat_map(asked, &Map.get(&1, :moves, []))

    # A new required to-one makes a row of its target for every row, so another link to that target
    # asks nothing. One turning required fills only the rows holding nil.
    filled_targets =
      for %{op: %{op: :add_relationship} = op, target: target} <- asked_moves,
          op.opts[:optional] != true,
          do: target

    emitted =
      ops
      |> Enum.flat_map(&moves_fun.(&1, false))
      |> Enum.reject(&(&1.target in filled_targets))

    linked = Enum.map(asked_moves ++ emitted, & &1.target)

    emitted_questions =
      emitted
      |> Enum.group_by(& &1.target)
      |> Enum.sort()
      |> Enum.map(fn {target, moves} -> move_question(entity_type, target, moves) end)

    # With nothing deleted there's nothing to move, whatever the targets gain.
    entries = if deleted_members == [], do: [], else: Enum.sort(current.entity_types)

    reverse_questions =
      for {target, _entry} <- entries,
          target != entity_type and target not in linked,
          arriving_links(entity_type, target, replayed, current) != [],
          op = temporary_link(entity_type, target, old_entry, new_entry),
          [move] <- [
            extract_moves(op, entity_type, target, deleted_members, replayed, current)
          ] do
        delete_op = %{op: :delete_relationship, entity_type: entity_type, name: op.name}

        move_question(entity_type, target, [%{move | later_ops: [delete_op]}])
      end

    {ops, asked ++ emitted_questions ++ reverse_questions}
  end

  # An attribute that appears on a type as a to-one whose target declares the same one disappears
  # looks merged back from the target. It's asked about as a fill even when it needs no value, since
  # the values go with the to-one unless a backfill reads them through it.
  defp put_merges({ops, questions}, entity_type, replayed, current) do
    new_entry = current.entity_types[entity_type]
    kept_names = member_names(new_entry.relationships)

    links =
      for {name, type, _opts} = link <- replayed.entity_types[entity_type].relationships,
          not is_list(type) and name not in kept_names and readable?(name),
          do: link

    moves_fun = &merge_moves(&1, links, attribute_names(new_entry), replayed)
    asked = put_question_moves(questions, [:attributes, :fill], moves_fun)

    case Enum.split_with(ops, &(moves_fun.(&1) != [])) do
      {[], ops} ->
        {ops, asked}

      {merged, ops} ->
        question =
          entity_type
          |> fill_question(merged)
          |> Map.put(:moves, Enum.flat_map(merged, moves_fun))

        {ops, Enum.concat(asked, [question])}
    end
  end

  defp put_old_values(%{kind: kind} = question, questions, replayed, current)
       when kind in [:attributes, :entity_types, :relationships] do
    values =
      for op <- question.withheld_ops,
          values = old_values(op, questions, replayed, current),
          values != [],
          do: {Map.get(op, :name, op.entity_type), values}

    if values == [], do: question, else: Map.put(question, :old_clients_get, values)
  end

  defp put_old_values(question, _questions, _replayed, _current), do: question

  defp put_question_moves(questions, kinds, moves_fun) do
    Enum.map(questions, fn question ->
      moves =
        if question.kind in kinds,
          do: Enum.flat_map(question.withheld_ops, moves_fun),
          else: []

      if moves == [], do: question, else: Map.update(question, :moves, moves, &(&1 ++ moves))
    end)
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
      |> Enum.flat_map(fn
        %{kind: :fill} = question -> question.withheld_ops
        %{kind: :move} = question -> Enum.map(question.moves, & &1.op)
        _question -> []
      end)
      |> Enum.map(&added_column/1)
      |> Enum.reject(&is_nil/1)

    freeing_ops =
      Enum.filter(ops, &(frees_column?(&1) and Map.get(old_columns, &1.name) in taken))

    questions =
      Enum.map(questions, fn
        %{kind: kind} = question when kind in [:fill, :move] ->
          %{question | freeing_ops: freeing_ops}

        question ->
          question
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

  defp rebuilt_key?({fields, _opts} = key, old_entry, new_entry) do
    deleted_names =
      (member_names(old_entry.attributes) -- member_names(new_entry.attributes)) ++
        (member_names(old_entry.relationships) -- member_names(new_entry.relationships))

    key in new_entry.uniques and names_any?(fields, deleted_names)
  end

  defp relationship_update_op(entity_type, old_by_name, {name, new_type, new_opts}) do
    case old_by_name[name] do
      nil ->
        []

      {old_type, old_opts} ->
        type_changes = if old_type == new_type, do: [], else: [type: new_type]
        changes = Enum.sort(type_changes ++ opts_delta(old_opts, new_opts, []))

        if changes == [] do
          []
        else
          [%{op: :update_relationship, entity_type: entity_type, name: name, changes: changes}]
        end
    end
  end

  # A field a backfill can name bare, which a word of the language, like end, can't be.
  defp readable?(name) do
    name
    |> Atom.to_string()
    |> Code.string_to_quoted()
    |> then(&match?({:ok, {^name, _meta, nil}}, &1))
  end

  # The given members by type, with the named ones left out.
  defp rename_candidates(members, left_out_names) do
    members
    |> Enum.reject(&(elem(&1, 0) in left_out_names))
    |> Enum.group_by(&elem(&1, 1))
  end

  # A backfill is typed strictly, and an enum's values only go into one holding them all.
  defp same_type?({_name, :enum, opts}, {_target_name, :enum, target_opts}) do
    Keyword.fetch!(opts, :values) -- Keyword.fetch!(target_opts, :values) == []
  end

  defp same_type?({_name, type, _opts}, {_target_name, target_type, _target_opts}),
    do: type == target_type

  # A client is never sent a server_only attribute.
  defp sent?({_name, _type, opts}), do: opts[:server_only] != true

  # The names of the attributes whose values fit the attribute of that name among the others.
  defp shared_names(members, target_members) do
    for {name, _type, _opts} = member <- members,
        target_member = List.keyfind(target_members, name, 0),
        same_type?(member, target_member),
        do: name
  end

  # The to-one a file adds and deletes again, under a name the type holds on neither side.
  defp temporary_link(entity_type, target, old_entry, new_entry) do
    base =
      target
      |> Module.split()
      |> List.last()
      |> Macro.underscore()

    taken =
      for entry <- [old_entry, new_entry],
          members <- [entry.attributes, entry.relationships],
          {name, _type, _opts} <- members,
          do: Atom.to_string(name)

    name =
      1
      |> Stream.iterate(&(&1 + 1))
      |> Stream.map(fn
        1 -> "tmp_#{base}"
        number -> "tmp_#{base}_#{number}"
      end)
      |> Enum.find(&(&1 not in taken and Mapper.fit_identifier([], [&1], "id") not in taken))
      |> temporary_name()

    %{
      op: :add_relationship,
      entity_type: entity_type,
      name: name,
      type: target,
      opts: [optional: true]
    }
  end

  # Made by a developer's task run, one per type pair, never from a request.
  # sobelow_skip ["DOS.StringToAtom"]
  # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
  defp temporary_name(name), do: String.to_atom(name)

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
  defp unfilled_tightening?(%{op: :update_attribute} = op, members, _old_members) do
    {_name, _type, opts} = List.keyfind!(members, op.name, 0)

    op.changes[:optional] == false and
      (is_nil(opts[:default]) or Keyword.has_key?(op.changes, :type))
  end

  defp unfilled_tightening?(%{op: :update_relationship} = op, members, old_members) do
    {_name, type, _opts} = List.keyfind!(members, op.name, 0)
    {_name, old_type, _opts} = List.keyfind!(old_members, op.name, 0)

    op.changes[:optional] == false and not is_list(type) and not is_list(old_type)
  end

  defp unfilled_tightening?(_op, _members, _old_members), do: false

  # Emitted last, so set_user_entity_type lands after the ops creating the entity type it names.
  #
  # A first user entity type is emitted: there is no store yet, so nothing is destroyed.
  # Every departure from one already in place is withheld into a question -
  # grants reference its rows whether the type survives the migration or is deleted by it,
  # so resolving one means writing the line that empties the role grant store, which the
  # generator never writes itself. Whether the type was deleted is therefore not asked.
  #
  # A rename is the one departure moving no row, and it never reaches here anyway - renames
  # arrive as answers to questions. When the type's disappearance is itself an :entity_types
  # question, the user entity type question rides alongside it, and answering the :entity_types one
  # with rename_entity_type retargets the user entity type while folding - which is why a
  # set_user_entity_type op naming what the model already holds must fold as a no-op rather than
  # an error.
  defp user_entity_type_plan(replayed, current) do
    cond do
      replayed.user_entity_type == current.user_entity_type ->
        {[], []}

      replayed.user_entity_type == nil ->
        {[%{op: :set_user_entity_type, entity_type: current.user_entity_type}], []}

      true ->
        {[], [user_entity_type_question(replayed.user_entity_type, current.user_entity_type)]}
    end
  end

  defp user_entity_type_question(from, to) do
    %{
      kind: :user_entity_type,
      from: from,
      to: to,
      withheld_ops: [
        %{op: :delete_role_grants},
        %{op: :set_user_entity_type, entity_type: to}
      ]
    }
  end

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
      {filled, Enum.concat(questions, [fill_question(entity_type, unfilled)])}
    end
  end
end
