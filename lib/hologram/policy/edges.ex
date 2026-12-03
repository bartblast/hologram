defmodule Hologram.Policy.Edges do
  @moduledoc false

  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Entity.Model
  alias Hologram.Policy

  @typedoc """
  What the stand-ins of one entity type read of related rows (see `derive_stand_ins/2`).
  """
  @type paths :: list({list(atom | {module, atom}), module, list(atom)})

  @typedoc """
  The edges of a data model, keyed by entity type and operation or allow line name, by entity type
  and `{:verdicts}` (see `derive/1`), or by entity type and `{:stand_ins}` (see
  `derive_stand_ins/2`).
  """
  @type t :: %{{module, Entity.operation() | {:stand_ins} | {:verdicts}} => list(tuple)}

  @index_key {__MODULE__, :index}

  @index_without_verdicts_key {__MODULE__, :index_without_verdicts}

  @stand_ins_index_key {__MODULE__, :stand_ins_index}

  @universal_edges [:auth_change, :deploy]

  @doc """
  Derives the policy-to-data dependency edges of the given entity type modules: a map from
  {entity type, operation} to the sorted list of structural edges naming the data whose
  changes can change the operation's answers for some row and user.

  Edge kinds:

    * `{:attributes, names}` - attributes of the row itself, predicate operands and the
      `<relationship>_id` columns relationship-shaped rules read through.
    * `{:own_grants, role_names}` - grants of these roles held on the entity type's own rows
      or on the whole type.
    * `{:global_grants, role_modules}` - grants of these global role modules, held app-wide.
    * `{:type_grants, entity_type, role_names}` - grants of these roles held on another
      entity type as a whole.
    * `{:relationship_grants, chain, entity_type, role_names}` - grants of these roles held
      on the related row (or its whole type) reached by following the chain of to-one
      relationships.
    * `{:relationship_attributes, chain, entity_type, names}` - attributes of the related
      row reached by following the chain: what a path in a condition reads, a reference field a
      longer path is followed through, or what a delegated predicate reads.
    * `{:set_attributes, chain, entity_type, names}` - attributes of the rows of the set the
      chain reaches through a to-many or an inverse relationship: what a quantifier's condition
      reads on them, a reference field followed further from them, or the reference field an
      inverse of a to-one reads its rows by, which a row joining or leaving the set changes.
    * `{:set_edges, chain, entity_type, relationship_names}` - pairs of these to-many
      relationships stored on the entity type, which put rows into the set the chain reaches -
      the owner's to-many, or the to-many an inverse of one reverses.
    * `{:named_grants, entity_type, role_names}` - grants of these roles held on the
      entity a grant-store row names or on its whole type, deciding that row's visibility.

  Beside the operations, `{entity type, {:verdicts}}` names what the server's verdicts sent with
  its rows read, when they read anything: the edges of every rule `Hologram.Policy.operation_rules/2`
  gives each operation the server sends a verdict on (see `Hologram.Policy.verdict_operations/1`),
  not only of its deciding items, since a verdict answers the whole operation. `:read` is left out:
  its verdict is true for every row a client is sent, and a change that would make it false takes
  the row away, which the read edges already follow. It is a tuple rather than an atom so that no
  operation or allow line name can take its key.

  Delegations expand transitively: a via chain contributes the target policy's edges for the
  operation each delegation names, with the chain prefixed, so every pair's list is complete on
  its own. Edges may over-approximate the affected data - re-checking everything an edge names
  is slower than necessary, never wrong - and they never under-approximate.

  Takes a validated data model: the transitive expansion follows delegation to its end, so a
  via cycle would not terminate. Cycles are a compile error, raised by
  `Hologram.Policy.Validator.validate_model!/2` before anything reads the model - the same
  guarantee SQL composition relies on to terminate. A model under a hold, whose loaded code no
  compile may have validated, raises rather than loops: the policies are built through
  `Hologram.Policy.build/1`, which refuses it (see `Hologram.Entity.Model.hold/0`).
  """
  @spec derive(list(module)) :: t()
  def derive(entity_types) do
    entity_types
    |> Enum.flat_map(fn entity_type ->
      policy = Policy.build(entity_type)

      operation_pairs =
        for {operation, rules} <- policy,
            do: {{entity_type, operation}, operation_edges(entity_type, rules)}

      case verdict_edges(entity_type, policy) do
        [] -> operation_pairs
        edges -> [{{entity_type, {:verdicts}}, edges} | operation_pairs]
      end
    end)
    |> Map.new()
  end

  @doc """
  Derives what the stand-ins of the given entity type read of related rows, which a tab built
  against an older data model is given for a row of it (see `Hologram.Sync.Lens.StandIn`): the list
  of edges naming the data whose changes can change what's given for some row to some user. It goes
  under `{entity type, {:stand_ins}}`.

  Takes the paths of the stand-ins, as `Hologram.Sync.Lens.StandIn.paths/1` gives them. Each names
  the related rows a chain leads to, at every step of it, so a chain through two relationships comes
  with the path of the first one alone.

  The edges are of the kinds `derive/1` names: the links each chain is followed through, the
  attributes read of the rows it leads to, and everything the read rules of those rows read, since
  the tab is given nothing from a row the user may not read.

  A chain can hold a type with the name of its to-one, `{type, name}`, for the rows of that type
  pointing at the row, which is followed as an inverse of the to-one is.
  """
  @spec derive_stand_ins(module, paths) :: list(tuple)
  def derive_stand_ins(entity_type, paths) do
    paths
    |> Enum.flat_map(&stand_in_edges(entity_type, &1))
    |> merge_edges()
  end

  @doc """
  Returns the dependency edges of every entity type in the project's compiled data model - without
  the verdicts' (`{entity type, {:verdicts}}`) when `verdicts?` is false, the operations' kept as
  they are.

  The edges without the verdicts' are the ones to follow in a build where no client checks
  permissions: its rows carry no verdicts (see `Hologram.Sync.Frame.row_verdicts/2`), so there is
  none a change could leave stale.

  Cached for the lifetime of the runtime and derived on the first call, each form apart: deriving
  grows with the model, tens of milliseconds for hundreds of entity types. Resetting the cache drops
  every form, so a recompiled data model is picked up by the next call. Raises while the data model
  is under a hold, cached or not (see `Hologram.Entity.Model.ensure_released!/0`).
  """
  @spec index(boolean) :: t()
  def index(verdicts? \\ true)

  def index(true) do
    Model.ensure_released!()

    case :persistent_term.get(@index_key, nil) do
      nil ->
        index = derive(Model.entity_types())

        :persistent_term.put(@index_key, index)

        index

      index ->
        index
    end
  end

  def index(false) do
    Model.ensure_released!()

    case :persistent_term.get(@index_without_verdicts_key, nil) do
      nil ->
        index =
          true
          |> index()
          |> Map.reject(&match?({{_entity_type, {:verdicts}}, _edges}, &1))

        :persistent_term.put(@index_without_verdicts_key, index)

        index

      index ->
        index
    end
  end

  @doc """
  Returns the edges `index/1` returns, with those of the stand-ins reading the given paths, by
  entity type, beside them (see `derive_stand_ins/2`) - the edges to follow for tabs built against
  an older data model.

  Cached like the others, apart for each set of paths, which are as many as the older models with
  open tabs.
  """
  @spec index(boolean, %{module => paths}) :: t()
  def index(verdicts?, paths_by_type) when paths_by_type == %{}, do: index(verdicts?)

  def index(verdicts?, paths_by_type) do
    Model.ensure_released!()

    key = {@stand_ins_index_key, verdicts?, paths_by_type}

    case :persistent_term.get(key, nil) do
      nil ->
        stand_ins =
          Map.new(paths_by_type, fn {entity_type, paths} ->
            {{entity_type, {:stand_ins}}, derive_stand_ins(entity_type, paths)}
          end)

        index =
          verdicts?
          |> index()
          |> Map.merge(stand_ins)

        :persistent_term.put(key, index)

        index

      index ->
        index
    end
  end

  @doc false
  @spec reset_index_cache() :: :ok
  def reset_index_cache do
    :persistent_term.erase(@index_key)
    :persistent_term.erase(@index_without_verdicts_key)

    for {{@stand_ins_index_key, _verdicts?, _paths_by_type} = key, _index} <-
          :persistent_term.get(),
        do: :persistent_term.erase(key)

    :ok
  end

  @doc """
  Returns the invalidation kinds applying to every {entity type, operation} pair: an auth
  change invalidates the session's visibility wholesale, and a deploy re-evaluates
  everything under the new build's policies.
  """
  @spec universal_edges() :: list(atom)
  def universal_edges, do: @universal_edges

  # The reference fields a chain of to-one relationships is followed through: the first on the row
  # itself, every later one on the row the relationships before it lead to - so a related row
  # moving to another one is a change the edges name.
  defp chain_edges(entity_type, [first_relationship_name | _later_names] = relationship_names) do
    later_edges =
      relationship_names
      |> Enum.with_index()
      |> Enum.drop(1)
      |> Enum.map(fn {relationship_name, index} ->
        chain = Enum.take(relationship_names, index)

        {:relationship_attributes, chain, Entity.path_target(entity_type, chain),
         [reference_field_name(relationship_name)]}
      end)

    [{:attributes, [reference_field_name(first_relationship_name)]} | later_edges]
  end

  # A delegated edge names the same data as many relationship hops further away as the delegation
  # follows: the target's own-row dependencies become related-row dependencies through the chain,
  # its own grants become related-row grants, and edges naming absolute targets (global,
  # type-wide, named) pass through unchanged - a global grant event affects the delegating type
  # exactly as it affects the target.
  defp lift_edge({:attributes, names}, relationship_names, target_type) do
    {:relationship_attributes, relationship_names, target_type, names}
  end

  defp lift_edge({:own_grants, role_names}, relationship_names, target_type) do
    {:relationship_grants, relationship_names, target_type, role_names}
  end

  defp lift_edge(
         {:relationship_attributes, chain, chain_target, names},
         relationship_names,
         _target
       ) do
    {:relationship_attributes, relationship_names ++ chain, chain_target, names}
  end

  defp lift_edge(
         {:relationship_grants, chain, chain_target, role_names},
         relationship_names,
         _target
       ) do
    {:relationship_grants, relationship_names ++ chain, chain_target, role_names}
  end

  defp lift_edge({kind, chain, chain_target, names}, relationship_names, _target)
       when kind in [:set_attributes, :set_edges] do
    {kind, relationship_names ++ chain, chain_target, names}
  end

  defp lift_edge(edge, _relationship_names, _target_type), do: edge

  # Edges sharing a kind, target, and chain merge by unioning their name lists, so each
  # pair's list states every dependency of one shape exactly once.
  defp merge_edges(edges) do
    edges
    |> Enum.group_by(&Tuple.delete_at(&1, tuple_size(&1) - 1))
    |> Enum.map(fn {discriminator, group} ->
      names =
        group
        |> Enum.flat_map(&elem(&1, tuple_size(&1) - 1))
        |> Enum.uniq()
        |> Enum.sort()

      Tuple.insert_at(discriminator, tuple_size(discriminator), names)
    end)
    |> Enum.sort()
  end

  # The edges of the given operation of the type a chain leads to, as edges of the type it starts at.
  defp lifted_edges(target_type, operation, relationship_names) do
    target_rules =
      target_type
      |> Policy.build()
      |> Map.get(operation, [])

    target_type
    |> operation_edges(target_rules)
    |> Enum.map(&lift_edge(&1, relationship_names, target_type))
  end

  defp operation_edges(entity_type, rules) do
    rules
    |> Enum.flat_map(&rule_edges(entity_type, &1))
    |> merge_edges()
  end

  # A disjunction reads the row's own attributes like any other condition, and so does a comparison
  # between two of them, so neither adds an edge kind - their attributes join the rule's. A path
  # reads the attribute of the row its relationships lead to, and the reference fields it is
  # followed through. A derived field reads what its definition reads, written in place. A
  # quantifier reads the attributes its condition names on the rows of its set, and the rows its
  # source follows to get there, whether or not its condition reads any - through a derived set,
  # the rows its definition reads and what it reads on them (see
  # Hologram.Entity.Derived.set_reads/2).
  defp predicate_edges(entity_type, predicates) do
    {references, chains} = Derived.set_reads(entity_type, predicates)

    {own_references, path_references} =
      entity_type
      |> Derived.expanded_references(references)
      |> Enum.split_with(fn {relationship_names, _name} -> relationship_names == [] end)

    own_edges =
      case Enum.map(own_references, fn {_relationship_names, name} -> name end) do
        [] -> []
        names -> [{:attributes, names}]
      end

    path_edges =
      Enum.flat_map(path_references, fn {relationship_names, name} ->
        target_type = Entity.path_target(entity_type, relationship_names)
        {walked_edges, through_set?} = walked_edges(entity_type, relationship_names)
        kind = if through_set?, do: :set_attributes, else: :relationship_attributes

        [{kind, relationship_names, target_type, [name]} | walked_edges]
      end)

    source_edges =
      Enum.flat_map(chains, fn chain ->
        {walked_edges, _through_set?} = walked_edges(entity_type, chain)

        walked_edges
      end)

    own_edges ++ path_edges ++ source_edges
  end

  defp reference_edges(_entity_type, nil), do: []

  defp reference_edges(entity_type, references) do
    Enum.flat_map(references, &reference_edges_for(entity_type, &1))
  end

  defp reference_edges_for(_entity_type, {:global, role_modules}) do
    [{:global_grants, role_modules}]
  end

  defp reference_edges_for(_entity_type, {:own, role_names}) do
    [{:own_grants, role_names}]
  end

  defp reference_edges_for(_entity_type, {:type, target_type, role_names}) do
    [{:type_grants, target_type, role_names}]
  end

  # A role held on the row a chain of relationships leads to reads the reference fields the chain is
  # followed through, and the grants held on that row.
  defp reference_edges_for(entity_type, {:rel, relationship_names, role_names}) do
    target_type = Entity.path_target(entity_type, relationship_names)

    [
      {:relationship_grants, relationship_names, target_type, role_names}
      | chain_edges(entity_type, relationship_names)
    ]
  end

  defp reference_edges_for(_entity_type, {:named, target_type, role_names}) do
    [{:named_grants, target_type, role_names}]
  end

  # The `<name>_id` atoms exist wherever entity structs do - they are the structs' reference
  # fields.
  defp reference_field_name(relationship_name) do
    String.to_existing_atom("#{relationship_name}_id")
  end

  defp rule_edges(entity_type, %{predicates: predicates, to: to, via: via}) do
    predicate_edges(entity_type, predicates) ++
      reference_edges(entity_type, to) ++
      via_edges(entity_type, via)
  end

  defp set_edge({:relationship_attributes, chain, target_type, names}),
    do: {:set_attributes, chain, target_type, names}

  defp set_edge(edge), do: edge

  defp stand_in_edges(entity_type, {chain, target_type, names}) do
    {walked_edges, through_set?} = walked_edges(entity_type, chain)

    own_edges =
      if names == [], do: [], else: [lift_edge({:attributes, names}, chain, target_type)]

    related_edges = own_edges ++ lifted_edges(target_type, :read, chain)

    if through_set?,
      do: walked_edges ++ Enum.map(related_edges, &set_edge/1),
      else: walked_edges ++ related_edges
  end

  # What the rules of the operations the server sends verdicts on read, each operation's as can?
  # reads them, from the given compiled policy of the type. The read verdict is true for every row a
  # client is sent, so it reads nothing: a change that would make it false takes the row away, which
  # the read rules' own edges follow.
  defp verdict_edges(entity_type, policy) do
    entity_type
    |> Policy.verdict_operations()
    |> Enum.reject(fn {_key, operation} -> operation == :read end)
    |> Enum.flat_map(fn {_key, operation} -> Policy.operation_rules(policy, operation) end)
    |> Enum.uniq()
    |> then(&operation_edges(entity_type, &1))
  end

  defp via_edges(_entity_type, nil), do: []

  # The target's edges are those of the operation the delegation asks it, which need not be the
  # delegating rule's own, lifted through the chain the delegation follows - beside the reference
  # fields it is followed through.
  defp via_edges(entity_type, {delegated_operation, relationship_names}) do
    target_type = Entity.path_target(entity_type, relationship_names)

    chain_edges(entity_type, relationship_names) ++
      lifted_edges(target_type, delegated_operation, relationship_names)
  end

  defp walked_edge(_type, {target_type, name}, _chain, link_chain, _through_set?) do
    {{:set_attributes, link_chain, target_type, [reference_field_name(name)]}, true}
  end

  defp walked_edge(type, name, chain, link_chain, through_set?) do
    case Entity.inverse_relationship(type, name) do
      %{reference?: true, forward: forward, target: target_type} ->
        {{:set_attributes, link_chain, target_type, [reference_field_name(forward)]}, true}

      %{forward: forward, target: target_type} ->
        {{:set_edges, link_chain, target_type, [forward]}, true}

      nil ->
        cond do
          is_list(Entity.relationship_target(type, name)) ->
            {{:set_edges, link_chain, type, [name]}, true}

          through_set? ->
            {{:set_attributes, chain, type, [reference_field_name(name)]}, false}

          chain == [] ->
            {{:attributes, [reference_field_name(name)]}, false}

          true ->
            {{:relationship_attributes, chain, type, [reference_field_name(name)]}, false}
        end
    end
  end

  # What following each relationship of a chain from the given type reads, and whether the chain
  # went through a set: a stored to-one its reference field, on the row itself for the first one and
  # on the row the relationships before it lead to after that - on the rows of a set once one is
  # behind - an inverse of a to-one the reference field its rows are read by, and a to-many or an
  # inverse of one the pairs that hold its rows.
  defp walked_edges(entity_type, relationship_names) do
    {edges, _type, through_set?} =
      relationship_names
      |> Enum.with_index()
      |> Enum.reduce({[], entity_type, false}, fn {name, index}, {acc, type, through_set?} ->
        chain = Enum.take(relationship_names, index)
        link_chain = Enum.take(relationship_names, index + 1)

        {edge, set_link?} = walked_edge(type, name, chain, link_chain, through_set?)

        {[edge | acc], Entity.related_type(type, name), through_set? or set_link?}
      end)

    {Enum.reverse(edges), through_set?}
  end
end
