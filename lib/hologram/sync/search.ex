defmodule Hologram.Sync.Search do
  @moduledoc false

  # The backwards search: from the rows a batch of effects changed to the rows whose read access or
  # verdicts the change may have moved, without those rows changing themselves. A read rule, and
  # the rules of an operation the server answers for browsers, point forward, from the row they
  # decide about to the rows they read, and `Hologram.Policy.Edges` names what they read. The
  # search follows those edges the other way. What a tab of an older model is given for a member the
  # model no longer has can be read from related rows too, and its edges are followed the same way.
  #
  # It runs after commit, against the tables as they now stand. Running it inside the write misses
  # rows: one transaction moves a milestone into a project while another adds a member to it, and
  # the member's search runs before the milestone's move is visible, while the move's search runs
  # before the member is. Read after both commit, either search finds the other's row. A link the
  # walk reads that changes after it ran is an effect of its own, in this batch or a later one, and
  # every link a chain is followed through is named by an edge - so its own search covers it.
  #
  # Each step back is one query on an indexed column, for all the ids that reached it at once, so
  # the cost follows the rows a change reaches rather than the size of the tables. For a lazy type
  # (`sync_mode: :lazy`) it is bounded too: there can be millions of its rows, and a session holds
  # few of them. A walk that reaches too many lists none, and the type is named whole.

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.Entity
  alias Hologram.Policy.Edges
  alias Hologram.Reflection

  # The most ids a step of a walk for a lazy type reads: as many rows as one statement of the recheck
  # asks about (see `Hologram.Sync.Live`).
  @max_lazy_step_ids 5_000

  # The fields an update moves beside the ones its new data names. A migration's update keeps the row's
  # updated_at, and counts as moving it all the same, which only rechecks more.
  @update_system_names [:server_updated_at, :server_updated_seq, :updated_at]

  @whole_row_ops [:create, :delete]

  @pair_ops [:add_relationship, :delete_relationship]

  @known_ops [:update | @whole_row_ops ++ @pair_ops]

  @grant_kinds [:global_grants, :named_grants, :own_grants, :relationship_grants, :type_grants]

  @doc """
  Returns the rows whose read access or verdicts the given effects may have moved, per entity type,
  and the users for whom every row of a type may have: `:all` for every user, the anonymous one
  included, which a lazy type has when the rows listed would be too many.

  Effects come as `Hologram.DB.Oplog.read_unsent/2` reads them: new and old data keyed by strings, as
  stored. A create, an update, a delete or a pair without the data its op fills (see
  `Hologram.DB.Oplog.data/1`) - the shape `read_after/2` returns the first three in - raises when a
  read, verdict or stand-in edge leads to its type, since a search without the values a write left
  misses rows. An effect of an entity type or an op this node does not know is passed over, with or
  without data.

  Edges are the policy dependency index (see `Hologram.Policy.Edges.index/1`), passed in rather
  than read here. The read rules' edges are followed, and the verdicts' (`{type, {:verdicts}}`): a
  row whose verdicts may have moved is checked again like one whose access may have, and a check
  gives its verdicts beside its readers (see `Hologram.Sync.Recheck.run/2`). A build where no
  client checks permissions sends no verdicts, so its caller leaves their edges out. The verdicts'
  edges name every rule of each operation the server sends a verdict on but read, whose edges are
  followed already, so no other operation's edges are followed: a browser answers an operation
  with no verdict from the rows it holds.

  Edges of stand-ins (`{type, {:stand_ins}}`, see `Hologram.Policy.Edges.derive_stand_ins/2`) are
  followed too, for a caller that puts them in. They list the rows whose value given to a tab of an
  older model may have moved.

  The rows the effects wrote are not listed - they are rows to check whatever their rules read, and
  the caller has them. So a change to a column no edge followed names lists nothing. A listed
  row may be gone, which reading it again answers.
  """
  @spec candidates(list(map), Edges.t()) :: %{
          rows: %{module => MapSet.t(String.t())},
          whole_types: %{module => MapSet.t(String.t()) | :all}
        }
  def candidates(effects, edges) do
    triggers = triggers(edges)

    mapping = DB.mapping()

    entries =
      Enum.flat_map(effects, fn effect ->
        data = Oplog.data(effect)

        triggers
        |> Map.get(effect.entity_type, [])
        |> Enum.flat_map(&entries(effect, data, &1))
      end)

    {walked_rows, unwalked_types} =
      entries
      |> Enum.filter(&(elem(&1, 0) == :walk))
      |> walk_entries(mapping)

    rows =
      entries
      |> Enum.filter(&(elem(&1, 0) == :named))
      |> named_rows(mapping)
      |> Map.merge(walked_rows, fn _entity_type, named, walked -> MapSet.union(named, walked) end)

    %{rows: rows, whole_types: whole_types(entries, unwalked_types)}
  end

  # An id the log holds in a payload is stored as the write was given it, so it is put into the form
  # every id the log decodes has before it can be listed as one.
  defp canonical_id(id) do
    id
    |> Codec.encode(:id)
    |> Codec.decode(:id)
  end

  # An entry is what one effect asks of the search along one edge: a walk to run (ids at the end of
  # a chain prefix, to be followed back to the rows of the type the prefix starts from), a user for
  # whom every row of a type may have moved, or the grants naming a row. The data is the one the
  # effect's op fills.
  #
  # A row reached through an inverse of a to-one is in the set of whichever row its reference names,
  # so the step back from it reads that reference. As the table now stands it names the set the row
  # is in, which the walk reads - and what the effect recorded names the sets it was in: the row an
  # update moved it away from, and the row a deleted one held, which the table no longer has. Those
  # enter the walk past that step, at the rows the reference names.
  defp entries(
         effect,
         data,
         {entity_type, {kind, chain, _target_type, names}, recorded_reference}
       )
       when kind in [:relationship_attributes, :set_attributes] do
    if touches?(effect, data, names) do
      [
        {:walk, entity_type, chain, [effect.entity_id]}
        | recorded_entries(effect, entity_type, recorded_reference)
      ]
    else
      []
    end
  end

  # A pair of the to-many puts its target into its source's set, and the source into the target's
  # inverse of it - so the chain's last link says which end of the pair is the row holding the set.
  # The pair names both ends whether it was added or removed, so neither needs the table.
  defp entries(
         %{op: op} = effect,
         data,
         {entity_type, {:set_edges, _chain, _owner_type, relationship_names}, {prefix, side}}
       )
       when op in @pair_ops and is_map(data) do
    if Enum.any?(relationship_names, &(Atom.to_string(&1) == data["relationship"])) do
      [{:walk, entity_type, prefix, [pair_end(effect, data, side)]}]
    else
      []
    end
  end

  defp entries(
         %{op: op},
         _data,
         {_entity_type, {:set_edges, _chain, _owner_type, _names}, _last_step}
       )
       when op not in @pair_ops,
       do: []

  # A grant given or taken changes what its holder alone may read, so what it reaches across a
  # whole type is asked again for that user rather than listed row by row for everyone. It matches
  # a rule's reference the way the checks match it (`Hologram.Auth`, and the SQL the rules compile
  # to): an own role on the row or on its whole type, a type role and a global role held without a
  # row, a role on a related row - or on its whole type, which a delegated own role matches - and
  # the grant store's named role on the row a grant names or on its whole type.
  defp entries(%{op: op}, data, {entity_type, edge, labels})
       when elem(edge, 0) in @grant_kinds and op in @whole_row_ops and is_map(data) do
    grant_entries(entity_type, edge, labels, data)
  end

  # A grant is never updated (`Hologram.DB.EntityOperations.update/4` refuses it), and an op this
  # node does not know moved nothing it can follow.
  defp entries(%{op: op}, _data, {_entity_type, edge, _labels})
       when elem(edge, 0) in @grant_kinds and op not in @whole_row_ops,
       do: []

  defp enum_labels(values), do: MapSet.new(values, &Codec.encode_enum_value/1)

  defp field_value(nil, _field), do: nil

  defp field_value(values, field), do: Map.get(values, field)

  defp grant_entries(entity_type, {:global_grants, _modules}, %{roles: roles}, grant) do
    if grant["entity_type"] == nil and grant["entity_id"] == nil and grant["role"] in roles do
      [{:whole_type, entity_type, grant["user_id"]}]
    else
      []
    end
  end

  # The grant store's own rule reads the role on the row a grant names or on its whole type. A
  # type-wide grant moves what its holder alone may read, across every row of the type. So does any
  # grant read through a delegation to a grant, which carries the edge to its own type unchanged,
  # without the chain to the grant, so there the rows can't be found. That holder rereads the type.
  defp grant_entries(entity_type, {:named_grants, _target_type, _roles}, labels, grant) do
    cond do
      not held_on?(grant, labels) ->
        []

      grant["entity_id"] == nil or entity_type != RoleGrant ->
        [{:whole_type, entity_type, grant["user_id"]}]

      true ->
        [{:named, entity_type, labels.type, canonical_id(grant["entity_id"])}]
    end
  end

  defp grant_entries(entity_type, {:own_grants, _roles}, labels, grant) do
    cond do
      not held_on?(grant, labels) -> []
      grant["entity_id"] == nil -> [{:whole_type, entity_type, grant["user_id"]}]
      true -> [{:walk, entity_type, [], [canonical_id(grant["entity_id"])]}]
    end
  end

  defp grant_entries(
         entity_type,
         {:relationship_grants, chain, _target_type, _roles},
         labels,
         grant
       ) do
    cond do
      not held_on?(grant, labels) -> []
      grant["entity_id"] == nil -> [{:whole_type, entity_type, grant["user_id"]}]
      true -> [{:walk, entity_type, chain, [grant["entity_id"]]}]
    end
  end

  defp grant_entries(entity_type, {:type_grants, _target_type, _roles}, labels, grant) do
    if held_on?(grant, labels) and grant["entity_id"] == nil do
      [{:whole_type, entity_type, grant["user_id"]}]
    else
      []
    end
  end

  # What a grant edge matches a grant by, as the log spells it: the label of the type the role is
  # held on (nil for a global role) and the labels of the roles. Resolved once per edge.
  defp grant_labels(_entity_type, {:global_grants, role_modules}) do
    %{roles: enum_labels(role_modules), type: nil}
  end

  defp grant_labels(entity_type, {:own_grants, role_names}) do
    %{roles: enum_labels(role_names), type: Codec.encode_enum_value(entity_type)}
  end

  defp grant_labels(_entity_type, {kind, target_type, role_names})
       when kind in [:named_grants, :type_grants] do
    %{roles: enum_labels(role_names), type: Codec.encode_enum_value(target_type)}
  end

  defp grant_labels(_entity_type, {:relationship_grants, _chain, target_type, role_names}) do
    %{roles: enum_labels(role_names), type: Codec.encode_enum_value(target_type)}
  end

  defp held_on?(grant, %{roles: roles, type: type}) do
    grant["entity_type"] == type and grant["role"] in roles
  end

  @doc false
  # The join table storing the pairs of the given to-many of the given entity type - a to-many the
  # model declares, so one the mapping has no table for is this build being wrong about itself.
  @spec join_table(%{module => map}, module, atom) :: String.t()
  def join_table(mapping, entity_type, relationship_name) do
    join_tables =
      mapping
      |> Map.fetch!(entity_type)
      |> Map.fetch!(:join_tables)

    case Enum.find(join_tables, &(&1.relationship == relationship_name)) do
      %{name: name} ->
        name

      nil ->
        raise ArgumentError,
              "no join table for #{inspect(entity_type)}.#{relationship_name} in the mapping"
    end
  end

  # What the walk's last step needs from an effect, resolved once per edge.
  defp last_step(entity_type, {:set_edges, chain, _owner_type, _relationship_names}),
    do: pair_side(entity_type, chain)

  defp last_step(entity_type, edge) when elem(edge, 0) in @grant_kinds,
    do: grant_labels(entity_type, edge)

  defp last_step(entity_type, edge), do: recorded_reference(entity_type, edge)

  # What following a relationship from the given type reads, by where the fact lives: the row's own
  # reference column, the type's own join table, the other type's reference column (an inverse of a
  # to-one, a single inverse or a set), or the other type's join table (an inverse of a to-many). A
  # type with the name of its to-one is an inverse of it no entity type has to declare.
  defp link_kind(_owner_type, {type, name}), do: {:inverse_to_one, type, name}

  defp link_kind(owner_type, link) do
    case Entity.inverse_relationship(owner_type, link) do
      %{reference?: true, forward: forward, target: target_type} ->
        {:inverse_to_one, target_type, forward}

      %{reference?: false, forward: forward, target: target_type} ->
        {:inverse_to_many, target_type, forward}

      nil ->
        if is_list(Entity.relationship_target(owner_type, link)), do: :to_many, else: :to_one
    end
  end

  # The types a chain passes through, each with the relationship followed from it - in walking
  # order, from the type the chain starts at.
  defp link_owners(entity_type, chain) do
    {owners, _last_type} =
      Enum.map_reduce(chain, entity_type, fn link, owner_type ->
        {{owner_type, link}, Entity.related_type(owner_type, link)}
      end)

    owners
  end

  # The grants naming the rows the named entries name, one lookup per type the rows are of. The
  # store is read raw: which of these grants a user may see is what the recheck decides.
  # sobelow_skip ["SQL.Query"]
  defp named_rows([], _mapping), do: %{}

  defp named_rows(entries, mapping) do
    %{table: table, columns: columns} = Map.fetch!(mapping, RoleGrant)

    enum_type =
      columns
      |> Enum.find(&(&1.name == "entity_type"))
      |> Map.fetch!(:sql_type)

    qualified_enum_type =
      "#{Mapper.quote_identifier(Mapper.data_schema())}.#{Mapper.quote_identifier(enum_type)}"

    statement =
      ~s|SELECT "id" FROM #{qualified_table(table)} | <>
        ~s|WHERE "entity_type" = $1::#{qualified_enum_type} AND "entity_id" = ANY($2::uuid[])|

    entries
    |> Enum.group_by(
      fn {:named, entity_type, type_label, _id} -> {entity_type, type_label} end,
      &elem(&1, 3)
    )
    |> Enum.reduce(%{}, fn {{entity_type, type_label}, entity_ids}, rows ->
      encoded_ids =
        entity_ids
        |> Enum.uniq()
        |> Enum.map(&Codec.encode(&1, :id))

      {:ok, %Postgrex.Result{rows: found}} =
        Connection.query(statement, [type_label, encoded_ids])

      reached = MapSet.new(found, fn [id] -> Codec.decode(id, :id) end)

      Map.update(rows, entity_type, reached, &MapSet.union(&1, reached))
    end)
    |> Map.reject(fn {_entity_type, ids} -> MapSet.size(ids) == 0 end)
  end

  defp pair_end(effect, _data, :source), do: effect.entity_id

  defp pair_end(_effect, data, :target), do: canonical_id(data["target_id"])

  # Which end of a pair of the to-many the edge names is the row holding the set its chain's last
  # link reads: the source for the to-many itself, the target for an inverse of it. Resolved once
  # per edge rather than once per effect.
  defp pair_side(entity_type, chain) do
    {prefix, [link]} = Enum.split(chain, -1)

    case link_kind(Entity.path_target(entity_type, prefix), link) do
      :to_many -> {prefix, :source}
      {:inverse_to_many, _target_type, _forward} -> {prefix, :target}
    end
  end

  defp put_reached(rows, entity_type, reached) do
    if MapSet.size(reached) == 0,
      do: rows,
      else: Map.update(rows, entity_type, reached, &MapSet.union(&1, reached))
  end

  @doc false
  # The given table of the data schema, quoted the way every statement spells it.
  @spec qualified_table(String.t()) :: String.t()
  def qualified_table(table) do
    "#{Mapper.quote_identifier(Mapper.data_schema())}.#{Mapper.quote_identifier(table)}"
  end

  # The ids the effect recorded in the reference the walk's last step reads - see entries/2.
  defp recorded_entries(_effect, _entity_type, nil), do: []

  defp recorded_entries(effect, entity_type, {prefix, field}) do
    ids = [field_value(effect.new_data, field), field_value(effect.old_data, field)]

    [{:walk, entity_type, prefix, ids}]
  end

  # The reference a walk along the edge reads at its last step, when that step is an inverse of a
  # to-one: the chain before the link, and the field the other type holds the reference in. Resolved
  # once per edge rather than once per effect.
  defp recorded_reference(entity_type, {kind, chain, _target_type, _names})
       when kind in [:relationship_attributes, :set_attributes] do
    {prefix, [link]} = Enum.split(chain, -1)

    case link_kind(Entity.path_target(entity_type, prefix), link) do
      {:inverse_to_one, _target_type, forward} -> {prefix, "#{forward}_id"}
      _other_kind -> nil
    end
  end

  defp reference_column(mapping, entity_type, link) do
    mapping
    |> Map.fetch!(entity_type)
    |> Map.fetch!(:columns)
    |> Enum.find(&(&1.source == {:relationship, link}))
    |> Map.fetch!(:name)
  end

  # Given a limit, one row past it is asked for, which tells that there are more than it.
  # sobelow_skip ["SQL.Query"]
  defp select_ids(statement, ids, max_ids) do
    params = [Enum.map(ids, &Codec.encode(&1, :id))]
    limit = if max_ids, do: " LIMIT #{max_ids + 1}", else: ""

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement <> limit, params)

    if max_ids && length(rows) > max_ids do
      :too_many
    else
      {:ok, for([id] <- rows, id != nil, into: MapSet.new(), do: Codec.decode(id, :id))}
    end
  end

  # One step back along a chain: from the rows a link leads to, to the rows it is followed from.
  # A step reached by no ids asks nothing.
  defp step(mapping, owner_type, link, ids, max_ids) do
    if MapSet.size(ids) == 0 do
      {:ok, ids}
    else
      mapping
      |> step_statement(owner_type, link)
      |> select_ids(MapSet.to_list(ids), max_ids)
    end
  end

  defp step_statement(mapping, owner_type, link) do
    step_statement(mapping, owner_type, link, link_kind(owner_type, link))
  end

  # A stored to-one: the rows whose reference column holds one of the ids.
  # sobelow_skip ["SQL.Query"]
  defp step_statement(mapping, owner_type, link, :to_one) do
    %{table: table} = Map.fetch!(mapping, owner_type)

    column =
      mapping
      |> reference_column(owner_type, link)
      |> Mapper.quote_identifier()

    ~s|SELECT "id" FROM #{qualified_table(table)} WHERE #{column} = ANY($1::uuid[])|
  end

  # A stored to-many: the rows holding a pair with one of the ids as its target.
  # sobelow_skip ["SQL.Query"]
  defp step_statement(mapping, owner_type, link, :to_many) do
    table = join_table(mapping, owner_type, link)

    ~s|SELECT "source_id" FROM #{qualified_table(table)} WHERE "target_id" = ANY($1::uuid[])|
  end

  # An inverse of a to-many: the targets of the pairs the ids hold in the other type's to-many.
  # sobelow_skip ["SQL.Query"]
  defp step_statement(mapping, _owner_type, _link, {:inverse_to_many, target_type, forward}) do
    table = join_table(mapping, target_type, forward)

    ~s|SELECT "target_id" FROM #{qualified_table(table)} WHERE "source_id" = ANY($1::uuid[])|
  end

  # An inverse of a to-one: the rows the ids' reference columns name.
  # sobelow_skip ["SQL.Query"]
  defp step_statement(mapping, _owner_type, _link, {:inverse_to_one, target_type, forward}) do
    %{table: table} = Map.fetch!(mapping, target_type)

    column =
      mapping
      |> reference_column(target_type, forward)
      |> Mapper.quote_identifier()

    ~s|SELECT #{column} FROM #{qualified_table(table)} WHERE "id" = ANY($1::uuid[])|
  end

  # A create makes the whole row and a delete removes it, so they touch every name. An update
  # touches the fields in its new and old data and the ones in @update_system_names: the old data
  # of an update a migration logged by dropping fields names them, and a deploy whose files declare
  # them again reads it under the same model. An app update's old data holds only references its
  # new data names too. No rule reads server_updated_seq, but a stand-in can. Names are matched as
  # the log spells them, so nothing read from it becomes an atom.
  defp touches?(%{op: op}, data, _names) when op in @whole_row_ops and is_map(data), do: true

  defp touches?(%{op: :update} = effect, data, names) when is_map(data) do
    old_data = if is_map(effect.old_data), do: effect.old_data, else: %{}

    Enum.any?(names, fn name ->
      key = Atom.to_string(name)

      name in @update_system_names or Map.has_key?(data, key) or Map.has_key?(old_data, key)
    end)
  end

  defp touches?(%{op: op}, data, _names) when op in @pair_ops and is_map(data), do: false

  # An op a newer peer wrote stays the label it was written with, or becomes an atom this node
  # happens to know for something else - either way it moved nothing this build can follow.
  defp touches?(%{op: op}, _data, _names) when op not in @known_ops, do: false

  defp trigger_type({kind, _chain, target_type, _names})
       when kind in [:relationship_attributes, :set_attributes],
       do: target_type

  defp trigger_type({:set_edges, _chain, owner_type, _relationship_names}), do: owner_type

  defp trigger_type(edge) when elem(edge, 0) in @grant_kinds, do: RoleGrant

  defp trigger_type(_edge), do: nil

  # The read, verdict and stand-in edges, keyed by the entity type whose effects can start a walk
  # along them. An edge can be named under several keys - a verdict operation's rule reading a chain
  # a read rule reads, or a named read line's rules, which are its name's operation too - and walks
  # are grouped by chain (see walk_entries/2), so it walks once.
  defp triggers(edges) do
    edges
    |> Enum.flat_map(fn
      {{entity_type, key}, key_edges} when key in [:read, {:stand_ins}, {:verdicts}] ->
        Enum.map(key_edges, &{entity_type, &1})

      {_pair, _edges} ->
        []
    end)
    |> Enum.flat_map(fn {entity_type, edge} ->
      case trigger_type(edge) do
        nil ->
          []

        trigger_type ->
          [{trigger_type, {entity_type, edge, last_step(entity_type, edge)}}]
      end
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # The rows the given ids are followed back to, or `:too_many` when the type is lazy and a step
  # reads more ids than one may.
  defp walk(mapping, entity_type, chain, ids) do
    max_ids = if Reflection.lazy_entity?(entity_type), do: @max_lazy_step_ids

    entity_type
    |> link_owners(chain)
    |> Enum.reverse()
    |> Enum.reduce_while({:ok, ids}, fn {owner_type, link}, {:ok, step_ids} ->
      case step(mapping, owner_type, link, step_ids, max_ids) do
        {:ok, reached} -> {:cont, {:ok, reached}}
        :too_many -> {:halt, :too_many}
      end
    end)
  end

  # Entries sharing a type and a chain walk once, for all their ids together. Returns the rows
  # reached, per entity type, and the types a walk reached too many of. Those list no rows: naming the
  # type covers every row of it.
  defp walk_entries(entries, mapping) do
    entries
    |> Enum.group_by(
      fn {:walk, entity_type, chain, _ids} -> {entity_type, chain} end,
      &elem(&1, 3)
    )
    |> Enum.reduce({%{}, MapSet.new()}, fn {{entity_type, chain}, id_lists}, {rows, unwalked} ->
      ids =
        id_lists
        |> List.flatten()
        |> Enum.reject(&is_nil/1)
        |> MapSet.new()

      case walk(mapping, entity_type, chain, ids) do
        {:ok, reached} -> {put_reached(rows, entity_type, reached), unwalked}
        :too_many -> {rows, MapSet.put(unwalked, entity_type)}
      end
    end)
    |> then(fn {rows, unwalked} -> {Map.drop(rows, MapSet.to_list(unwalked)), unwalked} end)
  end

  defp whole_types(entries, unwalked_types) do
    granted =
      entries
      |> Enum.filter(&(elem(&1, 0) == :whole_type))
      |> Enum.group_by(&elem(&1, 1), &elem(&1, 2))
      |> Map.new(fn {entity_type, user_ids} -> {entity_type, MapSet.new(user_ids)} end)

    Map.merge(granted, Map.new(unwalked_types, &{&1, :all}))
  end
end
