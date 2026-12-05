defmodule Hologram.Policy.Validator do
  @moduledoc false

  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Entity.Validator, as: EntityValidator
  alias Hologram.Job
  alias Hologram.MisuseError
  alias Hologram.Policy
  alias Hologram.Query.Expression, as: QueryExpression
  alias Hologram.Query.Stage
  alias Hologram.Reflection

  # The operations gating the grant lifecycle. Their checks run without the row in hand -
  # grant_role/revoke_role know the entity type and the entity id, not the row's data - so
  # only own role references can be honored, and anything else would be silently ignored.
  @gate_operations [:grant_role, :read_roles, :revoke_role]

  # The two gate operations that may name the role (or roles) they cover
  @role_operations [:grant_role, :revoke_role]

  @no_user_entity_message "but no entity type is designated as the user entity - add use Hologram.Entity, user: true to your user module"

  @doc """
  Validates the policy declarations of the given entity type modules and the given global role modules as a whole.

  Returns :ok, or raises Hologram.CompileError naming the first invalid declaration.
  Policy declarations are checked here rather than when they are declared, because they are validated against compiled reflection - neither the declaring module nor the entity types it references are compiled while its body is executing.
  """
  @spec validate_model!(list(module), list(module)) :: :ok
  def validate_model!(entity_types, role_modules) do
    validate_role_modules!(role_modules)
    validate_user_entity!(entity_types, role_modules)

    Enum.each(entity_types, &validate_entity_policies!/1)

    # After the lines are validated: the acting user is looked for in the clauses their conditions
    # build, which only a valid condition builds.
    validate_actor_requirement!(entity_types)

    validate_via_cycles!(entity_types)

    # Before the chains are followed: a can() is no via line for the cycle check to see, and one it
    # could close a cycle through has to reach a rule using new(), which this refuses.
    validate_new_row_delegations!(entity_types)

    # After the cycle check: the chains follow delegation to its end.
    validate_readable_chains!(entity_types)
  end

  @doc """
  Validates the given global role modules as a whole.

  Returns :ok, or raises Hologram.CompileError naming the first invalid declaration (grant-value length, extends targets, extension cycles).
  Extension is checked here rather than at the declaration, because a role module's extends targets are not compiled while its body is executing.
  """
  @spec validate_role_modules!(list(module)) :: :ok
  def validate_role_modules!(role_modules) do
    Enum.each(role_modules, &validate_role_label!/1)
    Enum.each(role_modules, &validate_role_extends_targets!/1)

    validate_role_extends_cycles!(role_modules)
  end

  # Rotates the cycle to start at its alphabetically first role module, so that the same
  # cycle is always reported with the same hop order regardless of where traversal entered it.
  defp canonicalize_role_cycle(cycle) do
    start_index =
      cycle
      |> Enum.with_index()
      |> Enum.min_by(fn {role_module, _index} -> inspect(role_module) end)
      |> elem(1)

    {hops_before_start, hops_from_start} = Enum.split(cycle, start_index)
    hops_from_start ++ hops_before_start
  end

  # Rotates the cycle to start at its alphabetically first entity type, then operation, so that
  # the same cycle is always reported with the same hop order regardless of where traversal
  # entered it.
  defp canonicalize_via_cycle(cycle) do
    start_index =
      cycle
      |> Enum.with_index()
      |> Enum.min_by(fn {{entity_type, operation, via, _source}, _index} ->
        {inspect(entity_type), operation, inspect(via)}
      end)
      |> elem(1)

    {hops_before_start, hops_from_start} = Enum.split(cycle, start_index)
    hops_from_start ++ hops_before_start
  end

  # The type each relationship of a chain leads to, in order, with its position - a set's rows for a
  # to-many or an inverse.
  defp chain_hop_types(entity_type, chain) do
    chain
    |> Enum.scan(entity_type, &Entity.related_type(&2, &1))
    |> Enum.with_index()
  end

  # Where the first line of the given entity type whose condition names the acting user lives,
  # described as it was written, and the word it names them with - signed_in() when that is the only
  # one - or nil when none names them.
  defp actor_line_where(entity_type) do
    entity_type.__policies__()
    |> Enum.zip(entity_type.__policy_sources__())
    |> Enum.find_value(fn {policy, source} -> actor_line(entity_type, policy, source) end)
  end

  defp actor_line(
         entity_type,
         {operation, _to, _via, predicates, _name, _fields} = policy,
         source
       ) do
    clauses = Policy.condition_clauses(entity_type, operation, predicates)

    cond do
      not Stage.names_actor?(clauses) -> nil
      names_user_id?(clauses) -> {line_where(entity_type, policy, source), "user_id()"}
      true -> {line_where(entity_type, policy, source), "signed_in()"}
    end
  end

  # Whether the given clauses compare with the acting user's id anywhere, rather than only ask
  # whether a user is signed in.
  defp names_user_id?(clauses) do
    Enum.any?(clauses, fn
      {:or, alternatives} ->
        Enum.any?(alternatives, &names_user_id?/1)

      {quantifier, {_source, inner}} when quantifier in [:all, :any, :none] ->
        names_user_id?(inner)

      {_name, _operator, {:actor}} ->
        true

      _clause ->
        false
    end)
  end

  defp declared_role_names(entity_type) do
    Enum.map(entity_type.__roles__(), fn {name, _opts} -> name end)
  end

  # TODO: identity features are detected through declarations only - grant_role and can?
  # callsites are not scanned yet, which the compiler's whole-program call graph analysis covers.
  defp declares_identity_features?(entity_type) do
    entity_type.__roles__() != [] or
      Enum.any?(entity_type.__policies__(), fn {_operation, to, _via, _predicates, _name, _fields} ->
        to != nil
      end)
  end

  # A key of the compiled policy as the line behind it was written: a name as the line naming it,
  # a field as the first limited line covering it that the given function picks, anything else as
  # the operation it is.
  defp describe_key(entity_type, key, line_fits? \\ fn _line -> true end) do
    named_line =
      Enum.find(entity_type.__policies__(), fn {_operation, _to, _via, _predicates, name, _fields} ->
        name == key
      end)

    case {key, named_line} do
      {_key, {operation, _to, _via, _predicates, name, _fields}} -> describe_line(operation, name)
      {{:update, field}, nil} -> describe_field_key(entity_type, field, line_fits?)
      {key, nil} -> "allow #{inspect(key)}"
    end
  end

  defp describe_line(operation, nil), do: "allow #{inspect(operation)}"

  defp describe_line(operation, name),
    do: "allow #{inspect(line_operation(operation))}, as: #{inspect(name)}"

  # A field key stands for the limited lines covering the field, described by the first of them
  # the given function picks, or by the first of them when it picks none.
  defp describe_field_key(entity_type, field, line_fits?) do
    [first_line | _later_lines] =
      covering_lines =
      Enum.filter(entity_type.__policies__(), fn {_operation, _to, _via, _predicates, _name,
                                                  fields} ->
        fields != nil and field in covered_fields(entity_type, fields)
      end)

    {_operation, _to, _via, _predicates, name, {key, names}} =
      Enum.find(covering_lines, first_line, line_fits?)

    named = if name, do: ", as: #{inspect(name)}", else: ""

    "allow :update#{named}, #{key}: #{QueryExpression.source_names(names)}"
  end

  defp covered_fields(_entity_type, {:only, names}), do: names

  defp covered_fields(entity_type, {:except, names}),
    do: Policy.update_fields(entity_type) -- names

  # Each field a limited update line lists has to be one an update sets, and an except: line has to
  # leave some field covered. A field spelled the way the row stores it, or one no update sets, is
  # refused with what to write instead.
  defp validate_fields!(_entity_type, nil, _where), do: :ok

  defp validate_fields!(entity_type, {key, names} = fields, where) do
    update_fields = Policy.update_fields(entity_type)

    Enum.each(names, fn name ->
      if name not in update_fields do
        raise Hologram.CompileError,
          message:
            "invalid #{key} option #{QueryExpression.source_names(names)} for #{where} - #{field_reason(entity_type, name, update_fields)}"
      end
    end)

    if covered_fields(entity_type, fields) == [] do
      raise Hologram.CompileError,
        message:
          "invalid #{key} option #{QueryExpression.source_names(names)} for #{where} - it leaves no field of #{inspect(entity_type)} covered"
    end

    :ok
  end

  defp field_reason(entity_type, name, update_fields) do
    reference_relationship =
      Enum.find(entity_type.__relationships__(), fn {relationship_name, type, _opts} ->
        not is_list(type) and Atom.to_string(name) == "#{relationship_name}_id"
      end)

    cond do
      # Asked first, so that a job's actor_id isn't answered with the advice to name actor, which no
      # update sets either.
      framework_field?(entity_type, name) ->
        "#{inspect(name)} is the framework's to set, so no only or except list names it"

      reference_relationship != nil ->
        {relationship_name, _type, _opts} = reference_relationship

        "#{inspect(name)} is the reference field of relationship #{inspect(relationship_name)} - name the relationship: #{relationship_name}"

      Entity.inverse_relationship(entity_type, name) != nil ->
        "#{inspect(name)} is an inverse relationship, which is written through the relationship it reverses"

      Derived.declared?(entity_type, name) ->
        "#{inspect(name)} is a derived field, which no update sets"

      true ->
        "#{inspect(name)} is no field of #{inspect(entity_type)} - the fields an update sets are #{Enum.map_join(update_fields, ", ", &inspect/1)}"
    end
  end

  defp framework_field?(entity_type, name) do
    List.keymember?(entity_type.__system_attributes__(), name, 0) or
      (Reflection.job?(entity_type) and name in Job.framework_field_names())
  end

  # An option as a message quotes it: written as it was, a relationship as inspect/1 spells it and
  # a path dotted - {:update, stop.trip}, {:owner, trip.user}.
  defp describe_reference({role, relationship}),
    do: "{#{inspect(role)}, #{describe_relationship(relationship)}}"

  defp describe_reference(reference), do: inspect(reference)

  defp describe_relationship(relationship_names) when is_list(relationship_names),
    do: Enum.join(relationship_names, ".")

  defp describe_relationship(relationship_name), do: inspect(relationship_name)

  defp describe_role_cycle([first_role_module | _later_hops] = cycle) do
    hops = Enum.map_join(cycle, " -> ", &inspect/1)

    "  * #{hops} -> #{inspect(first_role_module)}"
  end

  defp describe_via({operation, relationship}),
    do: "{#{inspect(operation)}, #{describe_relationship(relationship)}}"

  defp describe_via(via), do: describe_relationship(via)

  defp describe_via_cycle([{first_entity_type, _operation, _via, _source} | _later_hops] = cycle) do
    hops = Enum.map_join(cycle, " -> ", &describe_via_cycle_hop/1)

    "  * #{hops} -> #{inspect(first_entity_type)}"
  end

  # A hop quotes its via option as written, so a delegation naming its operation shows the
  # operation each hop asks. A hop whose via line the entity type wrote itself reads as it always
  # did, and one taken from a policy names it, so a cycle formed out of a shared delegation says
  # where the line lives.
  defp describe_via_cycle_hop({entity_type, _operation, via, entity_type}) do
    "#{inspect(entity_type)} (via #{describe_via(via)})"
  end

  defp describe_via_cycle_hop({entity_type, _operation, via, source}) do
    "#{inspect(entity_type)} (via #{describe_via(via)}, from #{inspect(source)})"
  end

  # Depth-first traversal over the extends edges. The path holds the roles walked to reach the
  # current one (most recent first) - reaching a role already on the path closes a cycle.
  # Fully explored roles are marked visited and never re-entered, so each cycle is reported once.
  defp find_role_cycles(role_module, path, {cycles, visited}) do
    if MapSet.member?(visited, role_module) do
      {cycles, visited}
    else
      {cycles, visited} =
        Enum.reduce(role_module.__extends__(), {cycles, visited}, fn target_module, acc ->
          follow_role_edge(role_module, target_module, path, acc)
        end)

      {cycles, MapSet.put(visited, role_module)}
    end
  end

  # Depth-first traversal over the delegation edges. A node is an entity type under one operation,
  # since a delegation leads from the operation of its line to the operation it asks the related
  # row. The path holds the hops taken to reach the current node (most recent first) - reaching a
  # node already on the path closes a cycle. Fully explored nodes are marked visited and never
  # re-entered, so each cycle is reported once.
  defp find_via_cycles({entity_type, operation} = node, path, edges, {cycles, visited}) do
    if MapSet.member?(visited, node) do
      {cycles, visited}
    else
      {cycles, visited} =
        edges
        |> Map.get(node, [])
        |> Enum.reduce({cycles, visited}, fn {via, target_node, source}, acc ->
          follow_via_edge({entity_type, operation, via, source}, target_node, path, edges, acc)
        end)

      {cycles, MapSet.put(visited, node)}
    end
  end

  # The name a gate line's condition names first, read off the data form - an attribute or a path,
  # or {:signed_in} - and a disjunction names what its first alternative does, since or names no
  # attribute. The condition was validated before the gate is judged, so an or: entry holding a list
  # is a disjunction here.
  defp first_predicate_name([]), do: nil

  defp first_predicate_name([{:signed_in} | _later_predicates]), do: {:signed_in}

  defp first_predicate_name([
         {:or, [first_alternative | _later_alternatives]} | _later_predicates
       ])
       when is_list(first_alternative),
       do: first_predicate_name(first_alternative)

  defp first_predicate_name([{name, _value} | _later_predicates]), do: name

  # Closes a cycle when the target is already on the path, descends into the target otherwise.
  defp follow_role_edge(role_module, target_module, path, {cycles, visited}) do
    new_path = [role_module | path]

    if target_module in new_path do
      {hops_beyond_target, [target_hop | _earlier_hops]} =
        Enum.split_while(new_path, &(&1 != target_module))

      cycle = [target_hop | Enum.reverse(hops_beyond_target)]

      {[cycle | cycles], visited}
    else
      find_role_cycles(target_module, new_path, {cycles, visited})
    end
  end

  # Closes a cycle when the target is already on the path, descends into the target otherwise.
  defp follow_via_edge(hop, target_node, path, edges, {cycles, visited}) do
    new_path = [hop | path]

    if Enum.any?(new_path, &(hop_node(&1) == target_node)) do
      {hops_beyond_target, [target_hop | _earlier_hops]} =
        Enum.split_while(new_path, &(hop_node(&1) != target_node))

      cycle = [target_hop | Enum.reverse(hops_beyond_target)]

      {[cycle | cycles], visited}
    else
      find_via_cycles(target_node, new_path, edges, {cycles, visited})
    end
  end

  defp predicate_spelling({:signed_in}), do: "signed_in()"

  defp predicate_spelling(name), do: Stage.inspect_name(name)

  defp gate_operation_reason(operation) do
    "#{inspect(operation)} is checked without loading the row, so it takes own role names and global role modules only"
  end

  defp hop_node({entity_type, operation, _via, _source}), do: {entity_type, operation}

  # A line the entity type wrote itself reads exactly as it always did. One that arrived through
  # a policy names the module whose BODY wrote it - the file the dev has to open - because after
  # composition the entity type's own source may hold no such line at all.
  defp location(entity_type, entity_type), do: inspect(entity_type)

  defp location(entity_type, source), do: "#{inspect(entity_type)}, taken from #{inspect(source)}"

  # Reported for one operation at a time, the alphabetically first among the operations the cycles
  # start from once rotated - one message names one operation, which is what its header says.
  defp raise_via_cycles!(cycles) do
    # Grouped by the key and by the line it stands for on the type a cycle starts from, so a name
    # labelling a different operation on another type heads a message of its own.
    {{_operation, line}, operation_cycles} =
      cycles
      |> Enum.map(&canonicalize_via_cycle/1)
      |> Enum.uniq()
      |> Enum.group_by(fn [{entity_type, operation, _via, _source} | _later_hops] ->
        {operation, describe_key(entity_type, operation)}
      end)
      |> Enum.min_by(fn {key, _operation_cycles} -> key end)

    descriptions =
      operation_cycles
      |> Enum.sort()
      |> Enum.map_join("\n", &describe_via_cycle/1)

    raise Hologram.CompileError,
      message:
        "cyclic policy delegation for #{line} - a via chain can't return to the entity type it starts from:\n#{descriptions}"
  end

  # A named line's chains sit under its name and its operation alike, so the names come first: the
  # first unreadable hop is then reported as the line that was written, whatever its name sorts as.
  defp related_chain_operations(entity_type) do
    names =
      Enum.map(entity_type.__policies__(), fn {_operation, _to, _via, _predicates, name, _fields} ->
        name
      end)

    entity_type
    |> Policy.build()
    |> Map.keys()
    |> Enum.reject(&(&1 == :read))
    |> Enum.sort_by(&{&1 not in names, &1})
  end

  # A relationship name, or a path - two or more of them.
  defp relationship_shape?(relationship_name) when is_atom(relationship_name), do: true

  defp relationship_shape?([_hop, _name | _later_names] = path), do: Enum.all?(path, &is_atom/1)

  defp relationship_shape?(_relationship), do: false

  # An attribute of the row as inspect/1 spells it, a path as it is written.
  defp server_only_spelling([name]), do: inspect(name)

  defp server_only_spelling(path), do: Stage.inspect_name(path)

  defp stored_to_one?(entity_type, name) do
    Enum.any?(entity_type.__relationships__(), fn {relationship_name, target, _opts} ->
      relationship_name == name and is_atom(target)
    end)
  end

  # Whether every name of a chain is a to-one relationship holding its reference, each on the type
  # the names before it lead to.
  defp to_one_chain?(entity_type, relationship_names) do
    {all_to_one?, _end_type} =
      Enum.reduce(relationship_names, {true, entity_type}, fn name, {acc, type} ->
        if acc and stored_to_one?(type, name),
          do: {true, Entity.related_type(type, name)},
          else: {false, type}
      end)

    all_to_one?
  end

  # The names of the row after the change the given clauses read outside any quantifier, each
  # judged as the same name of the stored row is, and a stored name compared with one written
  # first: the stored row's names are read from the comparisons each starts, so it would go
  # unread.
  defp new_row_names(clauses) do
    Enum.flat_map(clauses, fn
      {:or, alternatives} -> Enum.flat_map(alternatives, &new_row_names/1)
      {check, {_asked, _chain}} when check in [:can, :has_role] -> []
      {quantifier, {_source, _inner}} when quantifier in [:all, :any, :none] -> []
      {:signed_in} -> []
      {{:outer, 1, name}, _operator, {:attribute, other}} -> [name | compared_name(other)]
      {name, _operator, {:attribute, other}} -> new_row_name(name) ++ new_row_name(other)
      {name, _operator, _value} -> new_row_name(name)
    end)
  end

  defp compared_name({:outer, 1, name}), do: [name]

  defp compared_name(name), do: [name]

  defp new_row_name({:outer, 1, name}), do: [name]

  defp new_row_name(_name), do: []

  # A role asked of the row a change leads to is one that row's type declares, along to-one
  # relationships, and an operation one it can be asked about - judged the way a to: reference and
  # a delegation are.
  defp validate_new_row_check!(entity_type, {:has_role, {role_name, chain}} = check, where) do
    target_type = validate_chain!(entity_type, chain, new_row_check_context(check, where))
    declared_names = declared_role_names(target_type)

    if role_name not in declared_names do
      declared_roles = Enum.map_join(declared_names, ", ", &inspect/1)

      raise Hologram.CompileError,
        message:
          "unknown role #{inspect(role_name)} in #{describe_new_row_check(check)} of #{where} - declared roles of #{inspect(target_type)} are: #{declared_roles}"
    end
  end

  defp validate_new_row_check!(entity_type, {:can, {operation, chain}} = check, where) do
    target_type = validate_chain!(entity_type, chain, new_row_check_context(check, where))

    # A field's or a role's operation tuple reaches rules no refusal of a delegation looks at.
    if not is_atom(operation) or operation in [nil, true, false] do
      raise Hologram.CompileError,
        message:
          "invalid when option #{describe_new_row_check(check)} for #{where} - can names an operation with an atom"
    end

    Policy.validate_operation!(target_type, operation)
  rescue
    error in [MisuseError] ->
      message =
        "invalid when option #{describe_new_row_check(check)} for #{where} - #{Exception.message(error)}"

      reraise Hologram.CompileError, [message: message], __STACKTRACE__
  end

  defp new_row_check_context({word, _asked_and_chain} = check, where) do
    %{
      option: "when",
      requirement: "#{word} requires a to-one relationship",
      where: where,
      written: describe_new_row_check(check)
    }
  end

  defp describe_new_row_check({word, {asked, chain}}) do
    "#{word}(#{inspect(asked)}, new(#{Enum.join(chain, ".")}))"
  end

  # A delegation and a can() ask a related row's rules about that row as it stands, and this write
  # changes nothing there, so a rule of it judging a change has nothing to judge. Refused rather
  # than read one way or the other: taken as could-pass it would grant, and with new() read as the
  # stored value a transition rule would silently never hold.
  defp validate_new_row_delegations!(entity_types) do
    for entity_type <- Enum.sort(entity_types),
        {policy, source} <- Enum.zip(entity_type.__policies__(), entity_type.__policy_sources__()),
        delegation <- line_delegations(entity_type, policy) do
      validate_new_row_delegation!(entity_type, policy, source, delegation)
    end

    :ok
  end

  defp validate_new_row_delegation!(entity_type, policy, source, {word, operation, chain}) do
    target_type = Entity.path_target(entity_type, chain)

    judges_a_change? =
      target_type
      |> Policy.build()
      |> Map.get(operation, [])
      |> Enum.any?(&Map.has_key?(&1, :exact))

    if judges_a_change? do
      spelled_chain = Enum.join(chain, ".")

      asked =
        case word do
          :can -> "can(:edit, new(#{spelled_chain}))"
          :via -> "via: {:edit, #{spelled_chain}}"
        end

      raise Hologram.CompileError,
        message:
          "#{line_where(entity_type, policy, source)} asks #{describe_key(target_type, operation)} in #{inspect(target_type)} through #{spelled_chain}, whose rules read the row after a change with new(), but nothing changes that row here - give it a line without new() and ask that one, like allow :update, as: :edit, except: [field], ... with #{asked}"
    end
  end

  # What a line asks of related rows: its delegation, and each can() of its condition.
  defp line_delegations(entity_type, {operation, _to, via, predicates, _name, _fields}) do
    via_delegation =
      case Policy.delegation(operation, via) do
        nil -> []
        {delegated_operation, chain} -> [{:via, delegated_operation, chain}]
      end

    can_delegations =
      for {:can, {delegated_operation, chain}} <-
            entity_type
            |> Policy.condition_clauses(operation, predicates)
            |> Policy.new_row_checks(),
          do: {:can, delegated_operation, chain}

    via_delegation ++ can_delegations
  end

  # The given data-form predicates without their quantifiers, in a disjunction's alternatives too -
  # a quantifier's source and condition are judged when the predicates are read as a filter.
  defp unquantified_predicates(predicates) do
    Enum.flat_map(predicates, fn
      {:or, alternatives} when is_list(alternatives) ->
        if Enum.all?(alternatives, &is_list/1),
          do: [{:or, Enum.map(alternatives, &unquantified_predicates/1)}],
          else: [{:or, alternatives}]

      {quantifier, {source, inner}}
      when quantifier in [:all, :any, :none] and is_list(inner) and
             (is_list(source) or (is_tuple(source) and elem(source, 0) == :outer)) ->
        []

      entry ->
        [entry]
    end)
  end

  # Follows a relationship, or each relationship of a path, from the given type and returns the type
  # it leads to. Every hop is a to-one relationship of the type the hops before it lead to, and a
  # refusal past the first hop names that type, so the message says where along the path it broke.
  defp validate_chain!(entity_type, relationship, context) do
    relationship
    |> List.wrap()
    |> Enum.with_index()
    |> Enum.reduce(entity_type, fn {relationship_name, index}, type ->
      validate_chain_hop!(type, relationship_name, index, context)
    end)
  end

  defp validate_chain_hop!(entity_type, relationship_name, index, context) do
    definitions = entity_type.__relationships__()
    in_type = if index == 0, do: "", else: " in #{inspect(entity_type)}"

    if Derived.declared?(entity_type, relationship_name) do
      raise Hologram.CompileError,
        message:
          "invalid #{context.option} option #{context.written} for #{context.where} - #{inspect(relationship_name)}#{in_type} is a derived field, but #{context.requirement}"
    end

    if Entity.inverse_relationship(entity_type, relationship_name) do
      raise Hologram.CompileError,
        message:
          "invalid #{context.option} option #{context.written} for #{context.where} - relationship #{inspect(relationship_name)}#{in_type} is an inverse that reads #{Entity.describe_inverse(entity_type, relationship_name)}, but #{context.requirement}"
    end

    case Enum.find(definitions, fn {name, _type, _opts} -> name == relationship_name end) do
      {_name, [_target], _opts} ->
        raise Hologram.CompileError,
          message:
            "invalid #{context.option} option #{context.written} for #{context.where} - relationship #{inspect(relationship_name)}#{in_type} is to-many, but #{context.requirement}"

      {_name, target_type, _opts} ->
        target_type

      nil ->
        declared_relationships =
          Enum.map_join(definitions, ", ", fn {name, _type, _opts} -> inspect(name) end)

        declared_of = if index == 0, do: "", else: " of #{inspect(entity_type)}"

        raise Hologram.CompileError,
          message:
            "unknown relationship #{inspect(relationship_name)}#{in_type} in the #{context.option} option of #{context.where} - declared relationships#{declared_of} are: #{declared_relationships}"
    end
  end

  # A line asks the related type an operation it has to be askable about, the way can? refuses one
  # it is not, so a typo or a name no line of the type carries fails the build rather than every
  # check that reaches it. A per-role gate line is left to the gate check, which refuses its via
  # option and says why - asked here, the related type would be judged on a role of the line's own
  # type. A bare gate operation needs no exception, since every type can be asked about it.
  defp validate_delegated_operation!(
         _target_type,
         {name, _roles},
         _via,
         _delegated_operation,
         _where
       )
       when name in @role_operations,
       do: :ok

  defp validate_delegated_operation!(target_type, _operation, via, delegated_operation, where) do
    Policy.validate_operation!(target_type, delegated_operation)
  rescue
    error in [ArgumentError, MisuseError] ->
      message =
        "invalid via option #{describe_via(via)} for #{where} - #{Exception.message(error)}"

      reraise Hologram.CompileError, [message: message], __STACKTRACE__
  end

  defp validate_delete_line!(entity_type, :delete, where) do
    if Reflection.user_entity?(entity_type) do
      raise Hologram.CompileError,
        message: "unsupported #{where} - #{EntityValidator.user_delete_explanation()}"
    end

    :ok
  end

  defp validate_delete_line!(_entity_type, _operation, _where), do: :ok

  defp validate_entity_policies!(entity_type) do
    lines = Enum.zip(entity_type.__policies__(), entity_type.__policy_sources__())

    lines
    |> Enum.zip(entity_type.__policy_hints__())
    |> Enum.each(&validate_policy_line!(entity_type, &1))

    validate_rule_names!(entity_type, lines)
  end

  defp validate_gate_line!(operation, to, via, predicates, where) do
    references = List.wrap(to)

    # A global role is held app-wide, so it is checked without the row as well - what the gate
    # cannot honor is a reference through the row's data: a relationship or a typed reference.
    Enum.each(references, fn reference ->
      if not is_atom(reference) do
        raise Hologram.CompileError,
          message:
            "invalid to option #{describe_reference(reference)} for #{where} - #{gate_operation_reason(operation)}"
      end
    end)

    if via do
      raise Hologram.CompileError,
        message:
          "invalid via option #{describe_via(via)} for #{where} - #{gate_operation_reason(operation)}"
    end

    case first_predicate_name(predicates) do
      nil ->
        :ok

      name ->
        raise Hologram.CompileError,
          message:
            "invalid predicate #{predicate_spelling(name)} for #{where} - #{gate_operation_reason(operation)}"
    end

    # A line naming no own role reads as an unconditional grant and qualifies nobody - the same
    # declaration-versus-effect mismatch the reference check catches, in the fail-closed direction.
    # Checked last, so a line that did name something unusable reports what it named.
    if references == [] do
      raise Hologram.CompileError,
        message: "missing to option for #{where} - #{gate_operation_reason(operation)}"
    end

    :ok
  end

  defp validate_gate_operation!(
         entity_type,
         {name, roles} = operation,
         to,
         via,
         predicates,
         where
       )
       when name in @role_operations do
    roles
    |> List.wrap()
    |> Enum.each(&validate_gate_role!(entity_type, &1, where))

    validate_gate_line!(operation, to, via, predicates, where)
  end

  defp validate_gate_operation!(_entity_type, operation, to, via, predicates, where)
       when operation in @gate_operations do
    validate_gate_line!(operation, to, via, predicates, where)
  end

  defp validate_gate_operation!(_entity_type, _operation, _to, _via, _predicates, _where),
    do: :ok

  defp validate_gate_role!(entity_type, role_name, where) do
    declared_names = declared_role_names(entity_type)

    if role_name not in declared_names do
      declared_roles = Enum.map_join(declared_names, ", ", &inspect/1)

      raise Hologram.CompileError,
        message:
          "unknown role #{inspect(role_name)} in #{where} - declared roles are: #{declared_roles}"
    end
  end

  defp validate_global_reference!(role_module, where) do
    if not Reflection.role?(role_module) do
      raise Hologram.CompileError,
        message:
          "invalid to option #{inspect(role_module)} for #{where} - #{inspect(role_module)} is not a role module (define it with use Hologram.Role)"
    end
  end

  # An operation of job types alone is refused on any other type, and as a name on a job type, where
  # can? and via ask the operation by the same atom. Both wait for the whole model, since a policy
  # module doesn't know who takes it.
  defp validate_job_operation!(entity_type, operation, name, where) do
    job? = Reflection.job?(entity_type)

    cond do
      operation in Policy.job_operations() and not job? ->
        raise Hologram.CompileError,
          message:
            "unsupported #{where} - #{inspect(operation)} is an operation of job types alone, and #{inspect(entity_type)} is not a job type. To keep #{inspect(operation)} as a name can? and via: ask by, put it on a line of the operation the rule grants in #{inspect(entity_type)}, like allow :update, as: #{inspect(operation)}"

      name in Policy.job_operations() and job? ->
        raise Hologram.CompileError,
          message:
            "invalid as option #{inspect(name)} for #{where} - a name can't be a framework operation, since can? and via ask those by the same atom, and on a job type #{inspect(name)} is one. To say who may #{name} the job, declare allow #{inspect(name)} in #{inspect(entity_type)}"

      true ->
        :ok
    end
  end

  defp validate_own_reference!(entity_type, role_name, where) do
    declared_names = declared_role_names(entity_type)

    if role_name not in declared_names do
      declared_roles = Enum.map_join(declared_names, ", ", &inspect/1)

      raise Hologram.CompileError,
        message:
          "unknown role #{inspect(role_name)} in the to option of #{where} - declared roles are: #{declared_roles}"
    end
  end

  defp validate_policy_line!(
         entity_type,
         {{{operation, to, via, predicates, name, fields}, source}, hints}
       ) do
    # Every refusal below names the line as written and where it lives (line_where/3), so two lines
    # of one operation can be told apart. The refusals of the fields themselves leave the fields
    # out, since they name them.
    policy = {operation, to, via, predicates, name, fields}
    where = line_where(entity_type, policy, source)

    # Checked first, so a line that can't stay isn't asked to be fixed.
    validate_delete_line!(entity_type, operation, where)
    validate_job_operation!(entity_type, operation, name, where)

    validate_fields!(
      entity_type,
      fields,
      "#{written_line(policy)} in #{location(entity_type, source)}"
    )

    validate_to!(entity_type, to, where)
    validate_via!(entity_type, operation, via, where)
    validate_predicates!(entity_type, operation, name, predicates, hints, where)
    validate_gate_operation!(entity_type, operation, to, via, predicates, where)
  end

  # The given line of the given entity type as it was written and where it lives, a named line by
  # its name and a field-limited one with its fields:
  # allow :update, as: :publish, only: [published] in MyApp.Post.
  defp line_where(
         entity_type,
         {_operation, _to, _via, _predicates, _name, fields} = policy,
         source
       ) do
    limited =
      if fields,
        do: ", #{elem(fields, 0)}: #{QueryExpression.source_names(elem(fields, 1))}",
        else: ""

    "#{written_line(policy)}#{limited} in #{location(entity_type, source)}"
  end

  defp written_line({operation, _to, _via, _predicates, name, _fields}) do
    named = if name, do: ", as: #{inspect(name)}", else: ""

    "allow #{inspect(operation)}#{named}"
  end

  defp validate_predicates!(entity_type, operation, name, predicates, hints, where) do
    predicates
    |> unquantified_predicates()
    |> Stage.written_names()
    |> Enum.each(&validate_set_free_name!(entity_type, &1))

    clauses = Policy.condition_clauses(entity_type, operation, predicates, hints)

    clauses
    |> new_row_names()
    |> Enum.each(&validate_set_free_name!(entity_type, &1))

    stored_clauses = Policy.stored_spelling(clauses)

    validate_server_only_predicates!(entity_type, {operation, name}, stored_clauses, where)
    validate_sequence_predicates!(stored_clauses, where)

    clauses
    |> Policy.new_row_checks()
    |> Enum.each(&validate_new_row_check!(entity_type, &1, where))

    :ok
  rescue
    error in [ArgumentError, MisuseError] ->
      message =
        "invalid predicate for #{where} - #{Exception.message(error)}"

      reraise Hologram.CompileError, [message: message], __STACKTRACE__
  end

  # A rule reading a related row through a type nobody may read answers no in every browser on a new
  # or changed struct - the row never reaches one, and the server's verdict on the operation speaks
  # only for the row as stored - while the server may answer yes, the client-locality defect
  # validate_server_only_predicates!/4 refuses for a value, one relationship away. With a read line,
  # a browser holding the row answers such a check itself, and one whose user may not read it
  # answers as for a related row of any readable type. A type's own read rules are left out: a
  # condition, a role reference or a delegation they read through such a type is a deciding item,
  # which a browser answers as unknown, leaving the rule to the server's verdict on the operation
  # (see Hologram.Policy.deciding_quantifier?/3). A rule delegating to a read rule is not a read
  # rule, so its own chains stay checked, while the delegated read rules are answered by the read
  # verdict on the row it delegates to. The chains a deciding item reads are not checked, since the
  # server's verdict answers the operation over the rows as stored (see
  # Hologram.Policy.held_chains/2), or, for a clause reading the row after a change, which no verdict
  # speaks for, the server's check of the write, a browser leaving it unknown. Like any verdict, it
  # answers no in a browser while a write it has not answered names a type the operation reads,
  # until the server's answer brings the verdict anew.
  defp validate_readable_chains!(entity_types) do
    unreadable_hops =
      for entity_type <- Enum.sort(entity_types),
          operation <- related_chain_operations(entity_type),
          chain <- Policy.held_chains(entity_type, operation),
          {hop_type, index} <- chain_hop_types(entity_type, chain),
          not Policy.readable_type?(hop_type) do
        {entity_type, operation, chain, Enum.take(chain, index + 1), hop_type}
      end

    case unreadable_hops do
      [] ->
        :ok

      [{entity_type, operation, full_chain, chain, hop_type} | _later_hops] ->
        # Several limited lines share a field's key, so the line named is one reading the chain.
        line =
          describe_key(
            entity_type,
            operation,
            &(full_chain in Policy.line_held_chains(entity_type, &1))
          )

        raise Hologram.CompileError,
          message:
            "#{line} in #{inspect(entity_type)} reads #{inspect(hop_type)} through #{Enum.join(chain, ".")}, which declares no allow :read line - no browser ever holds such a row, so a check on a new or changed struct answers no in every browser while the server may answer yes. Declare an allow :read line on #{inspect(hop_type)}: a browser holding the row answers such a check itself"
    end
  end

  defp validate_relationship_reference!(entity_type, relationship, role_name, where) do
    target_type =
      validate_chain!(entity_type, relationship, %{
        where: where,
        option: "to",
        requirement: "a role reference requires a to-one relationship",
        written: describe_reference({role_name, relationship})
      })

    validate_target_role!(target_type, role_name, where)
  end

  defp validate_role_extends_cycles!(role_modules) do
    {cycles, _visited} =
      Enum.reduce(role_modules, {[], MapSet.new()}, fn role_module, acc ->
        find_role_cycles(role_module, [], acc)
      end)

    if cycles != [] do
      descriptions =
        cycles
        |> Enum.map(&canonicalize_role_cycle/1)
        |> Enum.uniq()
        |> Enum.sort()
        |> Enum.map_join("\n", &describe_role_cycle/1)

      raise Hologram.CompileError,
        message:
          "cyclic role extension - an extends chain can't return to the role it starts from:\n#{descriptions}"
    end

    :ok
  end

  defp validate_role_extends_targets!(role_module) do
    Enum.each(role_module.__extends__(), fn target_module ->
      if not Reflection.role?(target_module) do
        raise Hologram.CompileError,
          message:
            "invalid extends target #{inspect(target_module)} in use Hologram.Role for #{inspect(role_module)} - extends targets must be modules defined with use Hologram.Role"
      end
    end)
  end

  # Role modules are stored as grant values in a Postgres enum, whose labels are capped at 63
  # bytes and silently truncated above it - a truncated label would no longer decode back to
  # the module.
  defp validate_role_label!(role_module) do
    label =
      role_module
      |> Atom.to_string()
      |> String.replace_prefix("Elixir.", "")

    label_size = byte_size(label)

    if label_size > 63 do
      raise Hologram.CompileError,
        message:
          "role module name #{inspect(role_module)} is too long to store as a grant value (#{label_size} bytes, limit 63) - shorten the module name"
    end

    :ok
  end

  # No rule reads a sequence number, whatever its operation. A browser and the server read one
  # differently until it's final, so they'd answer the rule differently. What a derived field reads
  # is left to Hologram.Entity.Derived.Validator, which sees it resolved.
  defp validate_sequence_predicates!(clauses, where) do
    clauses
    |> Stage.predicate_references()
    |> Enum.each(&validate_sequence_reference!(&1, where))
  end

  defp validate_sequence_reference!({relationship_names, name}, where) do
    if Entity.sequence_attribute?(name) do
      spelled = server_only_spelling(List.insert_at(relationship_names, -1, name))

      raise Hologram.CompileError,
        message:
          "invalid predicate #{spelled} for #{where} - #{spelled} is a sequence number. A browser and the server can read one differently until it's final, so no rule can depend on it. A rule about time can read server_created_at or server_updated_at"
    end
  end

  # Read predicates may reference server-only attributes: a client answers one as unknown, and the
  # server's verdict on the operation answers when the rest of the rules leave the answer open, over
  # the row it was sent (see Hologram.Policy.deciding_quantifier?/3), and a read is asked about rows
  # as they were sent - a named read line's verdict is sent under its name too. Every other
  # operation is asked about a struct being changed, which the verdict on the stored row says
  # nothing about, so there the reference is rejected.
  defp validate_server_only_predicates!(_entity_type, {:read, _name}, _clauses, _where), do: :ok

  # A derived field reads what its definition reads, written in place, so the refusal names the
  # field the condition wrote and the attribute it reads. A quantifier over a derived set is unknown
  # to a client, answered by the server's verdict on the operation, never over rows a client holds,
  # so what it reads there is left out.
  defp validate_server_only_predicates!(entity_type, line, clauses, where) do
    clauses
    |> Stage.predicate_references()
    |> Enum.reject(fn {written_names, _name} ->
      Derived.through_set?(entity_type, written_names)
    end)
    |> Enum.each(fn {written_names, written_name} = written ->
      written_spelled = server_only_spelling(List.insert_at(written_names, -1, written_name))

      entity_type
      |> Derived.expanded_references([written])
      |> Enum.each(
        &validate_server_only_reference!(entity_type, line, &1, written_spelled, where)
      )
    end)
  end

  # A path reads the attribute of the row it leads to, so that row's type says whether the attribute
  # is server-only.
  defp validate_server_only_reference!(
         entity_type,
         {operation, rule_name},
         {relationship_names, name},
         written_spelled,
         where
       ) do
    subject_type = Entity.path_target(entity_type, relationship_names)

    if name in Entity.server_only_attribute_names(subject_type) do
      spelled = server_only_spelling(List.insert_at(relationship_names, -1, name))

      what =
        if spelled == written_spelled,
          do: spelled,
          else: "#{written_spelled} reads #{spelled}, which"

      raise Hologram.CompileError,
        message:
          "invalid predicate #{written_spelled} for #{where} - #{what} is server_only, and the client cannot decide #{inspect(rule_name || operation)} locally over a value it never holds. Server-only predicates are legal on allow :read only, which a client answers from the server's verdict on the row it was sent"
    end
  end

  # A derived field holding a value is read in a condition as its definition, written in place, so
  # it reads what a condition reads - one reading a related set is refused, naming what it counts.
  # Checked on the names as written, before the condition is read as a filter. A path is followed
  # through the to-one relationships holding their reference, the ones a condition's path takes, so
  # a path breaking earlier, or going through a derived field, is left to the filter's refusal.
  defp validate_set_free_name!(entity_type, name) when is_atom(name) do
    validate_set_free_name!(entity_type, [name])
  end

  defp validate_set_free_name!(entity_type, [_name | _later_names] = path) do
    {relationship_names, [name]} = Enum.split(path, -1)

    if Enum.all?(path, &is_atom/1) and to_one_chain?(entity_type, relationship_names) do
      read_type = Entity.path_target(entity_type, relationship_names)

      with true <- Derived.value_field?(read_type, name),
           reading when is_binary(reading) <- Derived.set_reading(read_type, name) do
        raise MisuseError,
          message:
            "#{server_only_spelling(path)} #{reading} - a policy condition reads a related set only through any, none or all"
      end
    end

    :ok
  end

  defp validate_set_free_name!(_entity_type, _name), do: :ok

  defp validate_target_role!(target_type, role_name, where) do
    declared_names = declared_role_names(target_type)

    if role_name not in declared_names do
      declared_roles = Enum.map_join(declared_names, ", ", &inspect/1)

      raise Hologram.CompileError,
        message:
          "unknown role #{inspect(role_name)} in the to option of #{where} - declared roles of #{inspect(target_type)} are: #{declared_roles}"
    end
  end

  defp validate_to!(_entity_type, nil, _where), do: :ok

  defp validate_to!(entity_type, to, where) do
    to
    |> List.wrap()
    |> Enum.each(&validate_to_reference!(entity_type, &1, where))
  end

  defp validate_to_reference!(entity_type, {role_name, reference}, where) do
    if Reflection.alias?(reference) do
      validate_type_reference!(reference, role_name, where)
    else
      validate_relationship_reference!(entity_type, reference, role_name, where)
    end
  end

  defp validate_to_reference!(entity_type, role_module, where)
       when is_atom(role_module) do
    if Reflection.alias?(role_module) do
      validate_global_reference!(role_module, where)
    else
      validate_own_reference!(entity_type, role_module, where)
    end
  end

  defp validate_type_reference!(target_type, role_name, where) do
    if not Reflection.entity?(target_type) do
      raise Hologram.CompileError,
        message:
          "invalid to option #{inspect({role_name, target_type})} for #{where} - #{inspect(target_type)} is not an entity type module"
    end

    validate_target_role!(target_type, role_name, where)
  end

  defp validate_user_entity!(entity_types, role_modules) do
    designated =
      entity_types
      |> Enum.filter(&Reflection.user_entity?/1)
      |> Enum.sort_by(&inspect/1)

    cond do
      length(designated) > 1 ->
        modules = Enum.map_join(designated, ", ", &inspect/1)

        raise Hologram.CompileError,
          message:
            "multiple user entity designations in the data model: #{modules} - exactly one entity type can be designated with use Hologram.Entity, user: true"

      designated == [] ->
        validate_user_entity_requirement!(entity_types, role_modules)

      true ->
        :ok
    end
  end

  # A model with no user entity reads every session as a visitor, so everything that tells one
  # session from another is refused: roles and grant references, a global role, whose grants would
  # have no store to go in, and a rule naming the acting user (validate_actor_requirement!/1).
  defp validate_user_entity_requirement!(entity_types, role_modules) do
    entity_type =
      entity_types
      |> Enum.sort_by(&inspect/1)
      |> Enum.find(&declares_identity_features?/1)

    if entity_type do
      raise Hologram.CompileError,
        message:
          "#{inspect(entity_type)} declares roles or policy grant references, #{@no_user_entity_message}"
    end

    role_module = Enum.min_by(role_modules, &inspect/1, fn -> nil end)

    if role_module do
      raise Hologram.CompileError,
        message: "#{inspect(role_module)} is a global role, #{@no_user_entity_message}"
    end
  end

  # The third thing a model with no user entity refuses, apart from the two
  # validate_user_entity_requirement!/2 checks, since it reads the clauses validated lines build.
  defp validate_actor_requirement!(entity_types) do
    if not Enum.any?(entity_types, &Reflection.user_entity?/1) do
      found =
        entity_types
        |> Enum.sort_by(&inspect/1)
        |> Enum.find_value(&actor_line_where/1)

      if found do
        {where, word} = found

        raise Hologram.CompileError,
          message: "invalid predicate for #{where} - it names #{word}, #{@no_user_entity_message}"
      end
    end

    :ok
  end

  defp validate_via!(_entity_type, _operation, nil, _where), do: :ok

  defp validate_via!(entity_type, operation, via, where) do
    if not via_shape?(via) do
      raise Hologram.CompileError,
        message:
          "invalid via option #{inspect(via)} for #{where} - the via option must be a relationship name, a path, or an {operation, relationship} tuple"
    end

    {delegated_operation, relationship_names} = Policy.delegation(operation, via)

    target_type =
      validate_chain!(entity_type, relationship_names, %{
        where: where,
        option: "via",
        requirement: "delegation requires a to-one relationship",
        written: describe_via(via)
      })

    validate_delegated_operation!(target_type, operation, via, delegated_operation, where)
  end

  defp validate_via_cycles!(entity_types) do
    edges = via_edges(entity_types)

    {cycles, _visited} =
      edges
      |> Map.keys()
      |> Enum.reduce({[], MapSet.new()}, fn node, acc ->
        find_via_cycles(node, [], edges, acc)
      end)

    if cycles != [] do
      raise_via_cycles!(cycles)
    end

    :ok
  end

  # The source rides the EDGE rather than being looked up when the cycle is described: by then
  # the hop is only a node and a via option, and an entity type can carry several via lines from
  # different policies.
  defp via_declarations(entity_type) do
    entity_type.__policies__()
    |> Enum.zip(entity_type.__policy_sources__())
    |> Enum.reject(fn {{_operation, _to, via, _predicates, _name, _fields}, _source} ->
      is_nil(via)
    end)
    |> Enum.flat_map(fn {{operation, _to, via, _predicates, name, fields}, source} ->
      {delegated_operation, relationship_names} = Policy.delegation(operation, via)
      target_type = Entity.path_target(entity_type, relationship_names)
      edge = {via, {target_type, delegated_operation}, source}

      # A named line is keyed under its name as well, so a delegation asking for the name leaves
      # from there too. A line limited to some fields is keyed under none of its operation's keys a
      # delegation can ask, so only its name leads anywhere.
      keys = if fields, do: [name], else: [operation, name]

      keys
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&{{entity_type, &1}, edge})
    end)
  end

  # Delegation edges grouped by the node they leave, as
  # %{{entity type, operation} => [{via as written, {target type, operation asked}, source}]} - one
  # graph for every operation, since a delegation naming its operation leads from one operation's
  # rules to another's.
  defp via_edges(entity_types) do
    entity_types
    |> Enum.flat_map(&via_declarations/1)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp other_operation_line?({first_operation, _source}, operation),
    do: first_operation != operation

  defp other_operation_line?(nil, _operation), do: false

  # The operation a line belongs to: a per-role grant lifecycle line is its operation's, so one name
  # may label the bare line and the per-role ones alike.
  defp line_operation({operation, _role_or_roles}), do: operation

  defp line_operation(operation), do: operation

  # A name is a key of the compiled policy, as an operation is, so it must mean one thing: the
  # lines of one operation. A name labelling lines of two would make can? ask about both at once.
  # A name spelling an operation is refused where the line is written (see
  # Hologram.Entity.Validator), one spelling an operation of job types alone in
  # validate_job_operation!/4.
  defp validate_rule_names!(entity_type, lines) do
    _first_line_by_name =
      lines
      |> Enum.filter(fn {{_operation, _to, _via, _predicates, name, _fields}, _source} ->
        name
      end)
      |> Enum.reduce(%{}, fn {{operation, _to, _via, _predicates, name, _fields}, source}, seen ->
        validate_rule_name!(entity_type, operation, name, source, seen)

        Map.put_new(seen, name, {line_operation(operation), source})
      end)

    :ok
  end

  defp validate_rule_name!(entity_type, operation, name, source, seen) do
    if other_operation_line?(Map.get(seen, name), line_operation(operation)) do
      {first_operation, first_source} = Map.fetch!(seen, name)

      raise Hologram.CompileError,
        message:
          "invalid as option #{inspect(name)} for allow #{inspect(operation)} in #{location(entity_type, source)} - #{inspect(name)} already names allow #{inspect(first_operation)} in #{location(entity_type, first_source)}, and a name labels the lines of one operation"
    end

    :ok
  end

  # A relationship or a path, alone or in an {operation, relationship} tuple naming the operation
  # with an atom.
  defp via_shape?({operation, relationship}) do
    is_atom(operation) and operation not in [nil, true, false] and
      relationship_shape?(relationship)
  end

  defp via_shape?(via), do: relationship_shape?(via)
end
