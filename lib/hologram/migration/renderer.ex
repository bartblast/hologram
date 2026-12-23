defmodule Hologram.Migration.Renderer do
  @moduledoc false

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Codec
  alias Hologram.DB.EnumRebuild
  alias Hologram.DB.Mapper
  alias Hologram.DB.Preflight
  alias Hologram.DB.QueryCompiler
  alias Hologram.DB.Schema
  alias Hologram.Entity.Model
  alias Hologram.Job
  alias Hologram.Migration.Value
  alias Hologram.Migration.Value.Check
  alias Hologram.Migration.Value.SQL

  # The ops that take an object away - a widening keeps them until its data has moved.
  @drop_ops [:drop_column, :drop_foreign_key, :drop_index]

  # What the walk knows of the names the file's objects had before it - see track_names/2.
  @initial_names %{
    columns: %{},
    fill_count: 0,
    filled: [],
    grant_enum_types: %{},
    grant_relabels: [],
    new_columns: MapSet.new(),
    new_tables: MapSet.new(),
    removals: [],
    tables: %{},
    widened: MapSet.new(),
    widenings: []
  }

  # A name-keyed diff cannot express a rename - it sees a name gone and a name new - so
  # these ops render by pairing the names the mapper derives before and after them.
  @rename_ops [
    :rename_attribute,
    :rename_entity_type,
    :rename_enum_value,
    :rename_relationship,
    :rename_role
  ]

  # Each chunk with the op that cut it from the one before, nil when only the kind of op changed.
  # Public for Check, which bounds a fill by the casts these chunks render, and for History, which
  # tells which model each op's chunk leaves.
  @doc false
  @spec chunks(list(%{atom => any})) :: list({%{atom => any} | nil, list(%{atom => any})})
  def chunks(logical_ops) do
    logical_ops
    |> Enum.reduce([], &place_op/2)
    |> Enum.reverse()
    |> Enum.map(fn {cut, reversed_ops} -> {cut, Enum.reverse(reversed_ops)} end)
  end

  @doc """
  Returns the physical ops applying the given logical ops to a database holding the
  given model, plus the model they leave behind.

  The ops are split by how they execute: :transactional runs inside the migration file's
  transaction, :tail after it commits - index builds on tables that already carry rows
  go concurrently, which PostgreSQL forbids inside a transaction. A unique index the tail
  replaces with one over the same columns is retired rather than dropped in the transaction
  (:retire_index renames it to its retired name), so it keeps enforcing its key while the new
  one builds, and the tail drops it concurrently after every build - unless the transactional
  ops write the key's columns after the drop, where the old index would check those writes too:
  it is dropped then, and the new one built at the end of the transaction. :added_columns names
  each column the transactional ops add, as the file leaves it, for the companion fill
  that runs after them. :created_rows names where the file leaves the rows of each create
  backfill, which is what their log entries are written from at its end: the number its
  :create_rows op carries, the :link column pointing at them, the :pairs_table joining them
  to their source rows once the file widens that link and the :target_table holding them,
  each nil when the file leaves none. :removals names each column and table the file drops that
  stood before it, under the table and column names it had then, for the log entries of the values
  it held - all but a widened to-one's column, whose values move to the join table - and the role
  grant store when the file empties it. The grants a file deletes with a role or an entity type are
  named by the labels they held then. A dropped table's removal takes the place of its columns'
  and its rows' the file removed before it, as an emptied store's does of its grants'. A widened
  to-one whose join table the file drops again is removed as its column, since its values go with
  the join table. :filled names each step that writes a column's values, numbered in the order
  they apply, under the names the file leaves, for the log entries of the rows it wrote: the
  :scope of rows it writes, :all for a constant or computed fill of every row, :non_null for a
  type change and :ids for a fill of the rows holding nil, whose op carries the step's number as
  its :fill_number, for the migrator to keep the ids of the rows it filled under, and :old_nil,
  whether every row it writes held nil before it, because the file added the column or the step
  fills only the rows holding nil. A column or table the file drops again takes its steps with it.
  :widened names the join table of each to-one the file widens to a to-many, as the file leaves
  it, for the log entries of the pairs the widening put in it, with the numbers of the create
  backfills whose link it is as its :link_numbers, whose own entries hold those pairs. A join
  table the file drops again isn't named.

  A required column added without a backfill carries its declared default as one, and a
  column turning required carries it as its :fill, so what the rows that predate it
  receive is settled where the op sits rather than looked up after the file's later ops
  have renamed it. The ops render in chunks, a rename starting a chunk of its own, and the
  default is the one the op's chunk leaves: a default declared or changed in the same
  chunk counts, one declared after a later rename fills nothing - the column is required,
  and refused over rows, before it arrives.

  An add with a computed backfill is a chunk of its own, so it reads the rows as the ops above
  it leave them and no op beside it can change what it fills. An entity type deleted and created
  again starts one too. A member deleted with another added under the same stored name stays in
  its chunk, in either order, and renders as a drop and an add: read as one unchanged column, the
  rows would keep the old values.

  The ops render through the mapping: the model before and after them project to physical
  schema terms, and their difference is what the database must do. Physical names
  therefore never enter the migration history - a change to the derived-name rules
  changes what the same history renders to. Rendering the ops together rather than one by
  one keeps the statements minimal: an entity arriving with its attributes is one CREATE
  TABLE, not a table followed by a column at a time.

  An enum value added to a standing type can't be used until the transaction commits, so right before
  an op using one the file added, a :rebuild_enum_type op creates the type anew with the values it
  has by then (see `Hologram.DB.EnumRebuild.insert/4`).

  The ops are folded whole first, with the given options (see `Hologram.Entity.Model.fold/3`):
  `validate_filled_adds: false` for ops that are the rest of a file folded whole already.
  """
  @spec render(list(%{atom => any}), %{atom => any}, keyword) :: %{atom => any}
  def render(logical_ops, pre_model, fold_opts \\ []) do
    # The file is checked whole here, once: whether a required attribute's entity type was
    # created before it reads the whole file, and a chunk folded below cannot see the ones
    # before it, so the chunks skip that check. They keep the fold's others, which hold per chunk,
    # a chunk counting the grant deletes of the chunks above it, which apply before it.
    # The required to-one cycle check runs once, on the model the file leaves, below.
    _validated_model = Model.fold(pre_model, logical_ops, fold_opts)

    # Judged here rather than in the fold, which every boot runs over the applied history: a rule
    # that tightens in a later release must not stop a database that already applied the file.
    Check.validate_ops!(logical_ops, pre_model)

    chunks =
      logical_ops
      |> Check.put_byte_bounds(pre_model)
      |> chunks()

    {physical_ops, post_model} = render_chunks(chunks, pre_model)

    # Only the model the file leaves has to be free of required to-one cycles: no row can be
    # inserted into one. A cycle between chunks blocks nothing, since the file's NOT NULL foreign
    # keys apply to empty tables or to columns its backfills fill, and it breaks the cycle before
    # it ends.
    _mapping = Mapper.derive_from_model!(post_model)

    Check.validate_added_fills!(physical_ops)

    physical_ops
    |> put_grants_relabeled()
    |> walk_ops(term(pre_model))
    |> Map.put(:post_model, post_model)
  end

  # A backfill rides its logical op, never the model - the physical column it fills is
  # found by the name the mapper derives for that attribute.
  defp attach_backfills(physical_ops, logical_ops, next_model, next_mapping) do
    backfills =
      for {op, index} <- Enum.with_index(logical_ops),
          {:ok, value} <- [Value.fetch_backfill(op)],
          not deleted_later?(op, Enum.drop(logical_ops, index + 1)),
          %{} = entry <- [next_mapping[op.entity_type]],
          %{} = column <- [member_column(entry, op)],
          into: %{} do
        type = filled_type(op, next_model)
        normalized = Value.normalize_constant(value, type)

        {{entry.table, column.name},
         {Codec.encode(normalized, type), fill_target(op, next_model)}}
      end

    Enum.map(physical_ops, &put_backfill(&1, backfills))
  end

  # Clears what the given columns hold from the term a diff starts at: their foreign keys, the
  # indexes over them and the enum types they alone use.
  defp clear_columns(term, table, columns) do
    names = Enum.map(columns, & &1.name)
    enum_types = for %{enum_values: values, sql_type: type} <- columns, values, do: type

    cleared_table =
      term.tables
      |> Map.fetch!(table)
      |> Map.update!(:columns, &Map.drop(&1, names))
      |> Map.update!(:foreign_keys, &Map.drop(&1, names))
      |> Map.update!(:indexes, fn indexes ->
        Map.reject(indexes, fn {_name, index} -> Enum.any?(index.columns, &(&1 in names)) end)
      end)

    %{
      term
      | enum_types: Map.drop(term.enum_types, enum_types),
        tables: Map.put(term.tables, table, cleared_table)
    }
  end

  defp clear_member(term, _op, nil, _next_entry, _next_join_tables), do: term

  defp clear_member(term, %{op: :delete_entity_type}, pre_entry, _next_entry, next_join_tables) do
    %{term | tables: Map.drop(term.tables, kept_join_tables(pre_entry, next_join_tables))}
  end

  defp clear_member(term, %{name: name} = op, pre_entry, next_entry, next_join_tables) do
    next_columns =
      next_entry
      |> then(&if(&1, do: &1.columns, else: []))
      |> MapSet.new(& &1.name)

    columns =
      for %{source: {kind, ^name}} = column <- pre_entry.columns,
          kind in stored_kinds(op),
          MapSet.member?(next_columns, column.name),
          do: column

    join_tables =
      if op.op == :delete_relationship do
        kept_join_tables(
          %{join_tables: Enum.filter(pre_entry.join_tables, &(&1.relationship == name))},
          next_join_tables
        )
      else
        []
      end

    cleared = clear_columns(term, pre_entry.table, columns)

    %{cleared | tables: Map.drop(cleared.tables, join_tables)}
  end

  defp companions(mapping, op) do
    {_entity_type, entity_mapping} =
      Enum.find(mapping, fn {_entity_type, entry} -> entry.table == op.table end)

    # A relationship's column holds an id, which has no companions.
    case Enum.find(entity_mapping.columns, &(&1.name == op.column)).source do
      {:attribute, name} ->
        for %{source: {kind, ^name}} = column <- entity_mapping.columns,
            kind in [:search_key, :sort_key],
            do: {kind, column.name}

      {:relationship, _name} ->
        []
    end
  end

  # The renamed member's derivations live under its new name afterwards, so the pairing
  # follows the rename rather than the name - on the entity type the op names only, since
  # another type may declare members under the same names and keeps them.
  defp corresponding_source(
         {:attribute, name},
         entity_type,
         %{op: :rename_attribute, entity_type: entity_type, from: name} = op
       ) do
    {:attribute, op.to}
  end

  defp corresponding_source(
         {:relationship, name},
         entity_type,
         %{op: :rename_relationship, entity_type: entity_type, from: name} = op
       ) do
    {:relationship, op.to}
  end

  # A companion follows its attribute through a rename as a RENAME COLUMN - a key does not
  # depend on the attribute's name, so the rows keep theirs.
  defp corresponding_source(
         {kind, name},
         entity_type,
         %{op: :rename_attribute, entity_type: entity_type, from: name} = op
       )
       when kind in [:search_key, :sort_key] do
    {kind, op.to}
  end

  defp corresponding_source(source, _entity_type, _op), do: source

  defp computed?(%{op: kind, opts: opts}) when kind in [:add_attribute, :add_relationship] do
    match?(%Value{}, opts[:backfill])
  end

  defp computed?(%{op: kind, changes: changes})
       when kind in [:update_attribute, :update_relationship] do
    match?(%Value{}, changes[:backfill])
  end

  defp computed?(_op), do: false

  # The labels of the grants an op deletes, by column, none for a role or an entity type the chunk
  # added itself, which no grant can hold yet. An entity type can declare a role under a global
  # role's module name, so a global role's grants are told apart by holding no entity type.
  defp deleted_grants(%{op: :delete_entity_type, entity_type: entity_type}, model, entry) do
    if Map.has_key?(model.entity_types, entity_type),
      do: [grant_labels(entry, entity_type: entity_type)],
      else: []
  end

  defp deleted_grants(%{op: :delete_role, entity_type: entity_type, name: name}, model, entry) do
    roles = get_in(model.entity_types, [entity_type, :roles]) || []

    if Keyword.has_key?(roles, name),
      do: [grant_labels(entry, entity_type: entity_type, role: name)],
      else: []
  end

  defp deleted_grants(%{op: :delete_role, role: role}, model, entry) do
    if Keyword.has_key?(model.roles, role),
      do: [grant_labels(entry, entity_type: nil, role: role)],
      else: []
  end

  defp deleted_grants(_op, _model, _entry), do: []

  # One op for all the grants the chunk deletes. Renames sit in chunks of their own, so the labels
  # the chunk's ops name are the ones the rows hold at its start.
  defp deleted_grants_ops(chunk, model, %{RoleGrant => entry}) do
    grants =
      chunk
      |> Enum.flat_map(&deleted_grants(&1, model, entry))
      |> Enum.uniq()

    if grants == [], do: [], else: [%{op: :delete_grants, table: entry.table, grants: grants}]
  end

  defp deleted_grants_ops(_chunk, _model, _pre_mapping), do: []

  # A member added again under the name is another one, which the deleted add's backfill mustn't
  # reach.
  defp deleted_later?(%{entity_type: entity, name: name, op: kind}, later_ops) do
    delete =
      if kind in [:add_attribute, :update_attribute],
        do: :delete_attribute,
        else: :delete_relationship

    Enum.any?(later_ops, &(&1.op == delete and &1.entity_type == entity and &1.name == name))
  end

  # A tightening's backfill, even a constant, fills the rows as the ops above it left them, so it
  # never merges with a type change of the same attribute in the op next to it.
  defp fills_apart?(%{op: kind, changes: changes})
       when kind in [:update_attribute, :update_relationship] do
    carries_backfill?(changes)
  end

  defp fills_apart?(op), do: computed?(op)

  # The enum values an op may write or names in its expression, as pairs of a type and a value.
  # A tightening's fill of a column of another type gives a pair no enum type has.
  defp enum_uses(%{op: :alter_column, fill: value} = op), do: [{op.after.type, value}]

  defp enum_uses(%{op: kind} = op) when kind in [:create_rows, :fill_column], do: op.enum_uses

  defp enum_uses(_op), do: []

  # The type a to-one's id must exist in, nil for an attribute.
  defp fill_target(%{op: kind} = op, next_model)
       when kind in [:add_relationship, :update_relationship] do
    {:relationship, {_name, target, _opts}} = Value.fill_member(op, next_model)

    target
  end

  defp fill_target(_op, _next_model), do: nil

  # A relationship declares no default, so a column filled with one is an attribute's.
  defp filled_member(op, mapping) do
    {entity_type, entry} =
      Enum.find(mapping, fn {_entity_type, entry} -> entry.table == op.table end)

    %{source: {:attribute, name}} = Enum.find(entry.columns, &(&1.name == op.column))

    {entity_type, name}
  end

  defp filled_type(%{op: :add_attribute, type: type}, _next_model), do: type

  defp filled_type(%{op: kind}, _next_model)
       when kind in [:add_relationship, :update_relationship] do
    :id
  end

  defp filled_type(op, next_model) do
    {_name, type, _opts} =
      List.keyfind!(next_model.entity_types[op.entity_type].attributes, op.name, 0)

    type
  end

  defp member_column(entry, %{op: kind, name: name}) do
    source_kind =
      if kind in [:add_attribute, :update_attribute], do: :attribute, else: :relationship

    Enum.find(entry.columns, &(&1.source == {source_kind, name}))
  end

  defp entity_after(entity_type, %{op: :rename_entity_type, from: entity_type} = op), do: op.to

  defp entity_after(entity_type, _op), do: entity_type

  defp enum_type_of(mapping, entity_type, attribute) do
    mapping
    |> Map.fetch!(entity_type)
    |> Map.fetch!(:columns)
    |> Enum.find(&(&1.source == {:attribute, attribute}))
    |> Map.fetch!(:sql_type)
  end

  # The value ops the grant store and the enum attributes take: a role rename moves a
  # value of the grant store's role type, an entity type rename moves one of its entity_type
  # (the value IS the entity type module), and an enum value rename moves one of the
  # attribute's own type. Rows follow the label in every case. A grant's id is derived from
  # its labels, though, so the grants a rename relabels take the ids their new labels derive
  # right after it (grant_relabel_ops/5).
  defp enum_value_ops(%{op: :rename_entity_type} = op, pre_mapping, post_mapping) do
    from = Codec.encode(op.from, :enum)
    to = Codec.encode(op.to, :enum)

    pre_mapping
    |> relabel_ops(post_mapping, :entity_type, from, to)
    |> grant_relabel_ops(post_mapping, :entity_type, from, to)
  end

  defp enum_value_ops(%{op: :rename_enum_value} = op, _pre_mapping, post_mapping) do
    [
      %{
        op: :rename_enum_value,
        enum_type: enum_type_of(post_mapping, op.entity_type, op.attribute),
        from: Codec.encode(op.from, :enum),
        to: Codec.encode(op.to, :enum)
      }
    ]
  end

  # An entity role name is shared: the store tells :editor on one type from :editor on
  # another by entity_type, not by the enum value, which is deduplicated across the
  # model. So renaming one entity's role relabels every type's grants unless the rows are
  # remapped within that entity_type - and the value has to survive for the others.
  defp enum_value_ops(
         %{op: :rename_role, entity_type: entity_type} = op,
         pre_mapping,
         post_mapping
       ) do
    from = Codec.encode(op.from, :enum)
    to = Codec.encode(op.to, :enum)

    relabel_ops =
      if from in role_values(post_mapping) do
        scoped_role_rebuild_ops(post_mapping, entity_type, from, to)
      else
        relabel_ops(pre_mapping, post_mapping, :role, from, to)
      end

    relabel_ops
    |> put_renamed_role_of(pre_mapping, entity_type, to)
    |> grant_relabel_ops(post_mapping, :role, from, to)
  end

  # A global role's value is its module name, which no entity role can collide with, so
  # renaming one always moves a value nothing else holds.
  defp enum_value_ops(%{op: :rename_role} = op, pre_mapping, post_mapping) do
    from = Codec.encode(op.from, :enum)
    to = Codec.encode(op.to, :enum)

    pre_mapping
    |> relabel_ops(post_mapping, :role, from, to)
    |> grant_relabel_ops(post_mapping, :role, from, to)
  end

  defp enum_value_ops(_op, _pre_mapping, _post_mapping), do: []

  defp grant_labels(entry, values) do
    Map.new(values, fn {attribute, value} ->
      {role_grant_column(entry, attribute).name, Codec.encode(value, :enum)}
    end)
  end

  # The relabel, then the re-derivation of the ids of the grants it moved, which the migrator
  # runs - PostgreSQL has no SHA-1 of its own to derive them in SQL. The rows to look at are the
  # ones holding the new label, which is every row the relabel moved, scoped or not; a row that
  # held it already derives the id it has. Right after each relabel rather than once per file:
  # every row's id matches its labels again before the next rename, so a file swapping two
  # labels through a third never moves an id onto one another row still holds.
  # The label the grants held before rides along for a refusal to name them by - the file's
  # transaction takes the relabel back with it, so it is the label they hold again, unless an
  # earlier rename in the same file moved them to it.
  defp grant_relabel_ops([], _post_mapping, _attribute, _from, _to), do: []

  defp grant_relabel_ops(relabel_ops, post_mapping, attribute, from, to) do
    grant_entry = Map.fetch!(post_mapping, RoleGrant)

    rederive_op = %{
      op: :rederive_grant_ids,
      table: grant_entry.table,
      column: role_grant_column(grant_entry, attribute).name,
      from: from,
      value: to
    }

    Enum.concat(relabel_ops, [rederive_op])
  end

  # Every derived name of the entity, paired before and after the rename - whatever
  # differs is renamed. The table goes first, so the column and constraint renames that
  # follow already name it as it now stands.
  defp physical_renames(entity_type, pre_entity, post_entity, op) do
    table = post_entity.table

    table_ops = name_op(:rename_table, nil, pre_entity.table, post_entity.table)

    pk_ops =
      name_op(:rename_constraint, table, pre_entity.pk_constraint, post_entity.pk_constraint)

    column_pairs = column_pairs(entity_type, pre_entity, post_entity, op)

    column_ops =
      column_pairs
      |> Enum.flat_map(fn {pre_column, post_column} ->
        column_renames(pre_column, post_column, table)
      end)
      |> Enum.map(&[&1])
      |> order_renames()

    join_table_ops =
      pre_entity.join_tables
      |> Enum.map(fn pre_join ->
        {:relationship, name} =
          corresponding_source({:relationship, pre_join.relationship}, entity_type, op)

        post_join = Enum.find(post_entity.join_tables, &(&1.relationship == name))

        if post_join, do: join_table_renames(pre_join, post_join), else: []
      end)
      |> order_renames()

    index_ops =
      pre_entity
      |> index_renames(post_entity, column_pairs)
      |> Enum.map(&[&1])
      |> order_renames()

    table_ops ++ pk_ops ++ column_ops ++ join_table_ops ++ index_ops
  end

  # Declared columns and their derived companions pair by source: the system ones share the
  # :system source and carry fixed names, so they never take part in a rename.
  defp column_pairs(entity_type, pre_entity, post_entity, op) do
    pre_entity.columns
    |> Enum.filter(&paired?/1)
    |> Enum.flat_map(fn pre_column ->
      source = corresponding_source(pre_column.source, entity_type, op)

      case Enum.find(post_entity.columns, &(&1.source == source)) do
        nil -> []
        post_column -> [{pre_column, post_column}]
      end
    end)
  end

  # The entity's own indexes - a unique attribute's or a unique to-one's, and the framework's -
  # carry no source of their own, so each pairs with the index over the same columns and the same
  # not-null condition after the rename, a renamed column counting as the column it became.
  # PostgreSQL keeps an index on a column, and its WHERE, through a rename of the column or of its
  # table, so only the name is left to follow.
  defp index_renames(pre_entity, post_entity, column_pairs) do
    column_names =
      Map.new(column_pairs, fn {pre_column, post_column} ->
        {pre_column.name, post_column.name}
      end)

    Enum.flat_map(pre_entity.indexes, fn {pre_name, pre_index} ->
      renamed = %{
        columns: Enum.map(pre_index.columns, &Map.get(column_names, &1, &1)),
        not_null: Enum.map(Map.get(pre_index, :not_null, []), &Map.get(column_names, &1, &1)),
        unique: pre_index.unique
      }

      case Enum.find(post_entity.indexes, &same_index?(&1, renamed)) do
        {post_name, _post_index} -> name_op(:rename_index, nil, pre_name, post_name)
        nil -> []
      end
    end)
  end

  # PostgreSQL refuses a rename to a name still taken, so a rename taking a name another one frees
  # comes after it: with due and item_due, Task becoming TaskItem gives due the name item_due holds.
  # Each group of ops stays together, and the groups keep their order where the names allow it.
  # One rename changes the same part of every name, so the names form chains and never a loop. If
  # they ever did, the groups left would come out as given.
  defp order_renames([]), do: []

  defp order_renames(groups) do
    held =
      for group <- groups, op <- group, into: MapSet.new() do
        scoped_name(op, op.from)
      end

    free? = fn group -> not Enum.any?(group, &(scoped_name(&1, &1.to) in held)) end

    case Enum.find_index(groups, free?) do
      nil ->
        Enum.concat(groups)

      index ->
        {group, left} = List.pop_at(groups, index)
        group ++ order_renames(left)
    end
  end

  defp paired?(%{source: {kind, _name}})
       when kind in [:attribute, :relationship, :search_key, :sort_key],
       do: true

  defp paired?(_column), do: false

  defp same_index?({_name, index}, renamed) do
    index.columns == renamed.columns and Map.get(index, :not_null, []) == renamed.not_null and
      index.unique == renamed.unique
  end

  # A name as PostgreSQL tells it apart: a column's and a foreign key constraint's within its table,
  # any other within the schema - a primary key's too, since the index behind it shares its name.
  defp scoped_name(%{op: :rename_column, table: table}, name), do: {table, name}

  defp scoped_name(%{op: :rename_constraint, table: table}, name) do
    if String.ends_with?(name, "$pk"), do: name, else: {table, name}
  end

  defp scoped_name(_op, name), do: name

  defp column_renames(pre_column, post_column, table) do
    name_op(:rename_column, table, pre_column.name, post_column.name) ++
      name_op(:rename_constraint, table, pre_column.fk_constraint, post_column.fk_constraint) ++
      enum_type_renames(pre_column, post_column)
  end

  defp enum_type_renames(%{type: :enum} = pre_column, post_column) do
    name_op(:rename_enum_type, nil, pre_column.sql_type, post_column.sql_type)
  end

  defp enum_type_renames(_pre_column, _post_column), do: []

  defp join_table_renames(pre_join, post_join) do
    table = post_join.name

    name_op(:rename_table, nil, pre_join.name, post_join.name) ++
      name_op(:rename_constraint, table, pre_join.pk_constraint, post_join.pk_constraint) ++
      name_op(
        :rename_constraint,
        table,
        pre_join.source_fk_constraint,
        post_join.source_fk_constraint
      ) ++
      name_op(
        :rename_constraint,
        table,
        pre_join.target_fk_constraint,
        post_join.target_fk_constraint
      )
  end

  defp name_op(_kind, _table, same, same), do: []

  defp name_op(_kind, _table, nil, _to), do: []

  defp name_op(:rename_constraint, table, from, to) do
    [%{op: :rename_constraint, table: table, from: from, to: to}]
  end

  defp name_op(:rename_column, table, from, to) do
    [%{op: :rename_column, table: table, from: from, to: to, revisions: true}]
  end

  defp name_op(kind, _table, from, to), do: [%{op: kind, from: from, to: to}]

  defp place_op(op, []), do: [{if(fills_apart?(op), do: op), [op]}]

  defp place_op(op, [{cut, [last | _earlier] = current} | done] = placed) do
    cond do
      fills_apart?(op) or recreates_entity?(op, current) or retypes_filled_add?(op, current) ->
        [{op, [op]} | placed]

      fills_apart?(last) or segment_kind(op) != segment_kind(last) ->
        [{nil, [op]} | placed]

      true ->
        [{cut, [op | current]} | done]
    end
  end

  defp put_backfill(%{op: :add_column} = op, backfills) do
    case Map.fetch(backfills, {op.table, op.column}) do
      {:ok, {value, _target}} -> Map.put(op, :backfill, value)
      :error -> op
    end
  end

  defp put_backfill(%{op: :alter_column} = op, backfills) do
    case Map.fetch(backfills, {op.table, op.column}) do
      {:ok, {value, target}} ->
        Map.merge(op, %{fill: value, fill_source: :backfill, fill_target: target})

      :error ->
        op
    end
  end

  # The constant is already in the column when the key is added, so the add is what meets an id
  # no row holds.
  defp put_backfill(%{op: :add_foreign_key} = op, backfills) do
    case Map.fetch(backfills, {op.table, op.column}) do
      {:ok, {_value, target}} -> Map.put(op, :fill_target, target)
      :error -> op
    end
  end

  defp put_backfill(op, _backfills), do: op

  # Looked up in the mapping the op's own chunk leaves, where the column still has the name
  # the op adds it under - a default changed in the same chunk counts, one changed after a
  # later rename does not. An explicit backfill wins: it says what the rows that predate the
  # column receive, the default what every row receives when the app supplies nothing.
  defp put_declared_default(%{op: :add_column, definition: %{null: false}} = op, mapping)
       when not is_map_key(op, :backfill) do
    case Preflight.fill_value(mapping, op.table, op.column) do
      {:ok, value} ->
        validate_default_held!(op, value, mapping)
        Map.put(op, :backfill, value)

      :none ->
        op
    end
  end

  # A tightening's own backfill wins over the declared default, and only needs the companions.
  defp put_declared_default(%{op: :alter_column, fill: _value} = op, mapping) do
    Map.put(op, :fill_companions, companions(mapping, op))
  end

  # A column turning required the same way: its NULLs take the declared default before it
  # tightens. Not with a type change in the same op - the default holds a new-type value
  # while the column still has the old type, so such a change meets its NULLs unfilled.
  # The op also names the column's companions as they stand here, which the filled rows'
  # keys go into, and the member, for a refusal of the default.
  defp put_declared_default(
         %{
           op: :alter_column,
           before: %{null: true, type: type},
           after: %{null: false, type: type}
         } = op,
         mapping
       ) do
    case Preflight.fill_value(mapping, op.table, op.column) do
      {:ok, value} ->
        Map.merge(op, %{
          default_held: default_held?(op, value, mapping),
          fill: value,
          fill_companions: companions(mapping, op),
          fill_member: filled_member(op, mapping)
        })

      :none ->
        op
    end
  end

  defp put_declared_default(op, _mapping), do: op

  # Both of the grant store's enums derive their values SORTED, and PostgreSQL orders a type by
  # the POSITION of a value rather than by its label - while ALTER TYPE ... RENAME VALUE moves the
  # label and leaves the position alone. So a rename whose new label sorts elsewhere leaves the
  # database holding the right values in the wrong order, which the drift check refuses on the
  # next boot - after the file has committed, so nothing revisits it and no generated migration
  # can repair it. Such a rename is rendered as a type REBUILD instead, carrying the rows over
  # with an unscoped remap: the value is an entity type's or a global role's module name, which
  # nothing else holds, so every row holding it is a row that follows the rename.
  #
  # The cheap in-place rename is kept for the case it is correct for - a new label that sorts
  # where the old one sat - because a rebuild rewrites the column.
  defp relabel_ops(pre_mapping, post_mapping, attribute, from, to) do
    if Map.has_key?(pre_mapping, RoleGrant) and Map.has_key?(post_mapping, RoleGrant) do
      pre_column = role_grant_column(Map.fetch!(pre_mapping, RoleGrant), attribute)
      post_entry = Map.fetch!(post_mapping, RoleGrant)
      post_column = role_grant_column(post_entry, attribute)
      renamed_in_place = Enum.map(pre_column.enum_values, &if(&1 == from, do: to, else: &1))

      if renamed_in_place == post_column.enum_values do
        rename_enum_value_ops(post_mapping, attribute, from, to)
      else
        [
          %{
            op: :rebuild_enum_type,
            enum_type: post_column.sql_type,
            values: post_column.enum_values,
            columns: [{post_entry.table, post_column.name}],
            remap: [%{from: from, to: to, scope: nil}]
          }
        ]
      end
    else
      rename_enum_value_ops(post_mapping, attribute, from, to)
    end
  end

  # A refused role rename names grants by the labels they hold right before it, and the refusal
  # takes the file back. With a rename above that moves grants to other labels, the database can
  # then hold other ones than named, so the op says so, for the refusal to warn about it. Whether
  # that rename moved the very grants the refusal names isn't tracked.
  defp put_grants_relabeled(physical_ops) do
    {marked_ops, _relabeled?} =
      Enum.map_reduce(physical_ops, false, fn
        %{op: :rederive_grant_ids} = op, _relabeled? -> {op, true}
        %{renamed_role_of: _of} = op, true -> {Map.put(op, :grants_relabeled, true), true}
        op, relabeled? -> {op, relabeled?}
      end)

    marked_ops
  end

  # An older delete_role left the role's grants in the store, where they keep the label while another
  # entity type declares it. A rename to such a label can give a user one role twice, so its rebuild
  # carries the entity type whose role it renames, in the shape of a remap scope, for the preflight
  # to look for those grants. No grant can hold a label the role type doesn't have yet.
  defp put_renamed_role_of(relabel_ops, pre_mapping, entity_type, to) do
    if to in role_values(pre_mapping) do
      entity_type_column =
        pre_mapping
        |> Map.fetch!(RoleGrant)
        |> role_grant_column(:entity_type)

      renamed_role_of = {entity_type_column.name, Codec.encode(entity_type, :enum)}

      Enum.map(relabel_ops, &Map.put(&1, :renamed_role_of, renamed_role_of))
    else
      relabel_ops
    end
  end

  # By table, since two modules can derive one name, as MyApp.TaskItem and MyApp.Task.Item do.
  defp recreates_entity?(%{op: :create_entity_type, entity_type: entity}, ops) do
    table = Mapper.table_name(entity)

    Enum.any?(ops, &(&1.op == :delete_entity_type and Mapper.table_name(&1.entity_type) == table))
  end

  # The create above it is left to stand alone, which the mapper refuses on the shared table.
  defp recreates_entity?(%{op: :delete_entity_type, entity_type: entity}, ops) do
    table = Mapper.table_name(entity)

    Enum.any?(ops, fn op ->
      op.op == :create_entity_type and op.entity_type != entity and
        Mapper.table_name(op.entity_type) == table
    end)
  end

  defp recreates_entity?(_op, _ops), do: false

  # A backfill holds a value of the type its add declares, so a type change of the attribute after
  # it applies to the filled rows on its own, as a cast, rather than merging into the add. A change
  # restating the add's type casts nothing, so it merges. The add is the one of the attribute as it
  # stands, the latest op above that adds or deletes it - an add deleted since fills nothing the
  # change meets.
  defp retypes_filled_add?(%{op: :update_attribute, changes: changes} = op, ops) do
    Keyword.has_key?(changes, :type) and
      case Enum.find(ops, &adds_or_deletes?(&1, op.entity_type, op.name)) do
        %{op: :add_attribute} = add ->
          Keyword.has_key?(add.opts, :backfill) and add.type != changes[:type]

        _deleted_or_none ->
          false
      end
  end

  defp retypes_filled_add?(_op, _ops), do: false

  defp adds_or_deletes?(%{op: kind, entity_type: entity, name: name}, entity, name)
       when kind in [:add_attribute, :delete_attribute],
       do: true

  defp adds_or_deletes?(_op, _entity, _name), do: false

  defp role_values(mapping) do
    case Map.fetch(mapping, RoleGrant) do
      {:ok, entry} -> role_grant_column(entry, :role).enum_values
      :error -> []
    end
  end

  defp role_grant_column(entry, attribute) do
    Enum.find(entry.columns, &(&1.source == {:attribute, attribute}))
  end

  # The rebuild rather than a value rename: the old value stays for the entity types that
  # still declare it, the new one arrives beside it, and only the rows scoped to this
  # entity type follow. A fresh type also sidesteps PostgreSQL refusing to use a value added
  # by ALTER TYPE in the transaction that added it.
  defp scoped_role_rebuild_ops(mapping, entity_type, from, to) do
    grant_entry = Map.fetch!(mapping, RoleGrant)
    role_column = role_grant_column(grant_entry, :role)
    entity_type_column = role_grant_column(grant_entry, :entity_type)

    [
      %{
        op: :rebuild_enum_type,
        enum_type: role_column.sql_type,
        values: role_column.enum_values,
        columns: [{grant_entry.table, role_column.name}],
        remap: [
          %{
            from: from,
            to: to,
            scope: {entity_type_column.name, Codec.encode(entity_type, :enum)}
          }
        ]
      }
    ]
  end

  defp rename_enum_value_ops(mapping, attribute, from, to) do
    if Map.has_key?(mapping, RoleGrant) do
      [
        %{
          op: :rename_enum_value,
          enum_type: enum_type_of(mapping, RoleGrant, attribute),
          from: from,
          to: to
        }
      ]
    else
      []
    end
  end

  defp render_chunk([%{op: :update_relationship} = first | _rest] = chunk, model, grants_deleted?) do
    cond do
      # An op can state the target a relationship has, which retargets nothing. A backfill sits in
      # a chunk of its own, so it fills even when its op states one. A chunk of other changes can
      # cast an attribute, which is no retarget either.
      retarget?(first) and retargets?(chunk, model) ->
        Enum.reduce(chunk, {[], model}, fn op, {acc, current_model} ->
          next_model = Model.fold(current_model, [op])

          {acc ++ retarget_ops_for(op, current_model, next_model), next_model}
        end)

      computed?(first) ->
        render_computed_tightening(first, model)

      true ->
        render_plain_chunk(chunk, model, grants_deleted?)
    end
  end

  defp render_chunk([%{op: kind} = op] = chunk, model, grants_deleted?)
       when kind in [:add_attribute, :add_relationship] do
    if computed?(op),
      do: render_computed_add(op, model),
      else: render_plain_chunk(chunk, model, grants_deleted?)
  end

  defp render_chunk([%{op: kind} | _rest] = chunk, model, _grants_deleted?)
       when kind in @rename_ops do
    Enum.reduce(chunk, {[], model}, fn op, {acc, current_model} ->
      next_model = Model.fold(current_model, [op])

      {acc ++ rename_ops_for(op, current_model, next_model), next_model}
    end)
  end

  defp render_chunk([%{op: :update_attribute} = op] = chunk, model, grants_deleted?) do
    if computed?(op),
      do: render_computed_tightening(op, model),
      else: render_plain_chunk(chunk, model, grants_deleted?)
  end

  defp render_chunk(chunk, model, grants_deleted?),
    do: render_plain_chunk(chunk, model, grants_deleted?)

  defp render_chunks(chunks, pre_model) do
    validate_cuts!(chunks, pre_model)

    initial = %{added: MapSet.new(), grants_deleted?: false, model: pre_model, ops: []}

    rendered =
      Enum.reduce(chunks, initial, fn {_cut, chunk}, acc ->
        {chunk_ops, next_model} = render_chunk(chunk, acc.model, acc.grants_deleted?)

        {ops, added} =
          chunk_ops
          |> mark_tightenings(chunk, acc.model, next_model)
          |> EnumRebuild.insert(acc.added, fn -> term(next_model) end, &enum_uses/1)

        %{
          added: added,
          grants_deleted?: acc.grants_deleted? or deletes_grants?(chunk),
          model: next_model,
          ops: acc.ops ++ ops
        }
      end)

    {rendered.ops, rendered.model}
  end

  # Each grant delete renders first in its chunk, so a later chunk's user entity type change
  # re-points the store's foreign keys over the rows it already emptied.
  defp deletes_grants?(chunk), do: Enum.any?(chunk, &(&1.op == :delete_role_grants))

  # A tightening nothing fills is refused over rows holding nil, naming what the member can take.
  defp mark_tightenings(ops, chunk, model, next_model) do
    if Enum.any?(ops, &unfilled_tightening?/1) do
      # The chunk's start, where a column being altered stands: a later op of the chunk can drop it.
      mapping = derive_mapping(model)

      type_changes = type_changes(chunk, model)

      Enum.map(ops, &mark_tightening(&1, type_changes, mapping, next_model))
    else
      ops
    end
  end

  defp mark_tightening(op, type_changes, mapping, next_model) do
    if unfilled_tightening?(op),
      do: Map.put(op, :tightening, tightening(op, type_changes, mapping, next_model)),
      else: op
  end

  defp tightening(op, type_changes, mapping, next_model) do
    {entity_type, kind, name} = column_member(mapping, op.table, op.column)

    # A declared default fills a tightening only when the column keeps its type.
    takes_default =
      kind == :attribute and op.before.type == op.after.type and
        not unique_attribute?(next_model, entity_type, name)

    %{
      kind: kind,
      takes_default: takes_default,
      type_stated: MapSet.member?(type_changes, {entity_type, name})
    }
  end

  # The members an op of the given chunk changes the type of, folded op by op from the given
  # model. An op can state the type a member has, which changes nothing.
  defp type_changes(chunk, model) do
    {changed, _model} =
      Enum.reduce(chunk, {MapSet.new(), model}, fn op, {changed, current} ->
        next = Model.fold_op(current, op)

        if changes_type?(op, current, next),
          do: {MapSet.put(changed, {op.entity_type, op.name}), next},
          else: {changed, next}
      end)

    changed
  end

  defp changes_type?(%{op: kind, changes: changes} = op, model, next_model)
       when kind in [:update_attribute, :update_relationship] do
    Keyword.has_key?(changes, :type) and
      member_type(model, op) != member_type(next_model, op)
  end

  defp changes_type?(_op, _model, _next_model), do: false

  defp member_type(model, %{op: kind, entity_type: entity_type, name: name}) do
    list_key = if kind == :update_attribute, do: :attributes, else: :relationships

    case List.keyfind(model.entity_types[entity_type][list_key], name, 0) do
      {^name, type, _opts} -> type
      nil -> nil
    end
  end

  defp unique_attribute?(model, entity_type, name) do
    case List.keyfind(model.entity_types[entity_type][:attributes] || [], name, 0) do
      {^name, _type, opts} -> opts[:unique] == true
      nil -> false
    end
  end

  # A required add nothing fills is refused over rows the way a tightening is, naming what the
  # member can take. A declared default fills an add whatever type the chunk gives it.
  defp mark_unfilled_add(
         %{op: :add_column, definition: %{null: false}} = op,
         type_changes,
         mapping,
         model
       )
       when not is_map_key(op, :backfill) do
    {entity_type, kind, name} = column_member(mapping, op.table, op.column)

    unfilled = %{
      kind: kind,
      takes_default: kind == :attribute and not unique_attribute?(model, entity_type, name),
      type_stated: MapSet.member?(type_changes, {entity_type, name})
    }

    Map.put(op, :unfilled, unfilled)
  end

  defp mark_unfilled_add(op, _type_changes, _mapping, _model), do: op

  # The entity type, kind and name of the member the given table's column stores.
  defp column_member(mapping, table, column) do
    {entity_type, entry} = Enum.find(mapping, fn {_type, entry} -> entry.table == table end)
    {kind, name} = Enum.find(entry.columns, &(&1.name == column)).source

    {entity_type, kind, name}
  end

  defp unfilled_tightening?(
         %{op: :alter_column, before: %{null: true}, after: %{null: false}} = op
       ) do
    not Map.has_key?(op, :fill) and not Map.has_key?(op, :filled)
  end

  defp unfilled_tightening?(_op), do: false

  # Added nullable, filled, then tightened. The tightening is marked filled and takes no declared
  # default: the expression said what each row holds, so a NULL it left is refused rather than
  # replaced.
  defp render_computed_add(op, model) do
    next_model = Model.fold(model, [op], validate_filled_adds: false)
    next_mapping = derive_mapping(next_model)
    entry = Map.fetch!(next_mapping, op.entity_type)
    column = member_column(entry, op)

    diff_ops =
      model
      |> term()
      |> Schema.diff(Schema.from_mapping(next_mapping), renames: false)

    # A chunk of one add leaves its table standing, so the diff always adds the column.
    %{definition: definition} =
      add_op =
      Enum.find(diff_ops, fn diff_op ->
        diff_op.op == :add_column and diff_op.table == entry.table and
          diff_op.column == column.name
      end)

    nullable = %{definition | null: true}

    added_ops =
      Enum.map(diff_ops, &if(&1 == add_op, do: %{add_op | definition: nullable}, else: &1))

    fill_op =
      op
      |> fill_op(model, next_model, next_mapping, entry.table, column.name)
      |> Map.put(:required, not definition.null)

    tighten_ops =
      if definition.null do
        []
      else
        [
          %{
            op: :alter_column,
            table: entry.table,
            column: column.name,
            before: nullable,
            after: definition,
            filled: true
          }
        ]
      end

    {added_ops ++ [fill_op] ++ tighten_ops, next_model}
  end

  # The column stands, so only the rows holding nil fill, right before it tightens. The fold has
  # refused a member already required, so the diff always holds the tightening.
  defp render_computed_tightening(op, model) do
    next_model = Model.fold(model, [op], validate_filled_adds: false)
    next_mapping = derive_mapping(next_model)
    entry = Map.fetch!(next_mapping, op.entity_type)
    table = entry.table
    column = member_column(entry, op).name

    fill_op =
      op
      |> fill_op(model, next_model, next_mapping, table, column)
      |> Map.merge(%{
        companions: companions(next_mapping, %{table: table, column: column}),
        required: true
      })

    diff_ops =
      model
      |> term()
      |> Schema.diff(Schema.from_mapping(next_mapping), renames: false)

    %{op: :alter_column} =
      tightening =
      Enum.find(diff_ops, &match?(%{op: :alter_column, table: ^table, column: ^column}, &1))

    physical_ops =
      Enum.flat_map(diff_ops, fn
        ^tightening -> [fill_op, Map.put(tightening, :filled, true)]
        other -> [other]
      end)

    {physical_ops, next_model}
  end

  defp fill_op(op, model, next_model, mapping, table, column) do
    case Value.fill(op, model) do
      %{create: created} ->
        create_rows_op(op, created, mapping, table, column)

      fill ->
        fill_column_op(op, fill, next_model, mapping, table, column)
    end
  end

  # Each column of the rows made is a fill of the rows holding nil for the read back, which then
  # asks about the new rows alone.
  defp create_rows_op(op, %{columns: columns, target: target} = created, mapping, table, ref) do
    entry = Map.fetch!(mapping, target)
    given = Enum.filter(columns, & &1.given)

    %{
      op: :create_rows,
      table: table,
      column: ref,
      columns: Enum.map(columns, &created_column(&1, op, entry, mapping)),
      entity_type: op.entity_type,
      entry: entry,
      enum_uses: Enum.flat_map(columns, &created_enum_uses(&1, op, target, mapping)),
      fill_target: target,
      given_sql:
        if(created.skip_nil, do: render_created(%{created | columns: given}, op, mapping)),
      line: op.line,
      link_added: op.op == :add_relationship,
      mapping: mapping,
      member: op.name,
      reads:
        columns
        |> Enum.flat_map(&SQL.read_tables(&1.value, op.entity_type, mapping))
        |> Enum.uniq(),
      skipped_times:
        if(created.skip_nil and op.op == :add_relationship,
          do: SQL.render_skipped_times(created, op.entity_type, mapping),
          else: []
        ),
      sort_keys:
        columns
        |> Enum.flat_map(&SQL.sort_keys(&1.value, op.entity_type, mapping))
        |> Enum.uniq(),
      sql: render_created(created, op, mapping),
      times: SQL.render_created_times(created, op.entity_type, mapping)
    }
  end

  defp created_column(%{kind: kind, member: {name, type, opts}}, op, entry, mapping) do
    column = Enum.find(entry.columns, &(&1.source == {kind, name}))

    %{
      column: column.name,
      companions: companions(mapping, %{table: entry.table, column: column.name}),
      kind: kind,
      max_bytes: op.created_max_bytes[name],
      member: name,
      nulls_only: true,
      references: column.references,
      required: opts[:optional] != true,
      rules: if(kind == :attribute, do: opts, else: []),
      table: entry.table,
      type: type
    }
  end

  defp created_enum_uses(%{kind: kind, member: member, value: value}, op, target, mapping) do
    SQL.enum_uses(value, target, mapping, Value.fill_target(kind, member, op))
  end

  defp render_created(created, op, mapping),
    do: SQL.render_created(created, op.entity_type, mapping)

  defp fill_column_op(op, fill, next_model, mapping, table, column) do
    %{backfill: {:computed, value}, kind: kind, nulls_only: nulls_only} = fill

    {^kind, {_name, type, rules} = member} = Value.fill_member(op, next_model)
    target = Value.fill_target(kind, member, op)

    Map.merge(
      %{
        op: :fill_column,
        table: table,
        column: column,
        companions: [],
        entity_type: op.entity_type,
        fill_target: fill_target(op, next_model),
        line: op.line,
        mapping: mapping,
        max_bytes: Map.get(op, :max_bytes),
        member: op.name,
        nulls_only: nulls_only,
        rules: rules,
        type: type
      },
      fill_source(value, op, mapping, column, target)
    )
  end

  # An Elixir fn has no SQL, so the op names what the row-by-row fill reads and writes. It can
  # return any value of an enum, so all of them count as used.
  defp fill_source(
         %{term: {:function, module, function, args, _type}} = value,
         op,
         mapping,
         column,
         _target
       ) do
    entry = Map.fetch!(mapping, op.entity_type)
    filled = Enum.find(entry.columns, &(&1.name == column))

    %{
      arg_columns:
        Enum.map(args, fn name ->
          arg_column = QueryCompiler.name_column(entry, name)

          {arg_column.name, arg_column.type}
        end),
      column_sql_type: filled.sql_type,
      column_type: filled.type,
      enum_uses: Enum.map(filled.enum_values || [], &{filled.sql_type, &1}),
      function: {module, function},
      reads: [],
      sort_keys: [],
      times: SQL.render_times(value, op.entity_type, mapping)
    }
  end

  defp fill_source(value, op, mapping, _column, target) do
    %{
      enum_uses: SQL.enum_uses(value, op.entity_type, mapping, target),
      reads: SQL.read_tables(value, op.entity_type, mapping),
      sort_keys: SQL.sort_keys(value, op.entity_type, mapping),
      sql: SQL.render(value, op.entity_type, mapping, target),
      times: SQL.render_times(value, op.entity_type, mapping)
    }
  end

  # Every Schema.diff here passes renames: false. A migration says what it renames in its
  # model ops, and the rename chunks pair those from the mapping - pairing by definition could
  # turn a relationship deleted and another added in one plain chunk into a rename the file
  # never stated.
  defp render_plain_chunk(chunk, model, grants_deleted?) do
    next_model =
      Model.fold(model, chunk, validate_filled_adds: false, grants_deleted: grants_deleted?)

    next_mapping = derive_mapping(next_model)
    pre_mapping = derive_mapping(model)
    pre_term = Schema.from_mapping(pre_mapping)
    cleared_term = without_recreated(pre_term, chunk, pre_mapping, next_mapping)
    type_changes = type_changes(chunk, model)

    physical_ops =
      pre_term
      |> Schema.diff(cleared_term, renames: false)
      |> Enum.concat(Schema.diff(cleared_term, Schema.from_mapping(next_mapping), renames: false))
      |> attach_backfills(chunk, next_model, next_mapping)
      |> Enum.map(&put_declared_default(&1, next_mapping))
      |> Enum.map(&mark_unfilled_add(&1, type_changes, next_mapping, next_model))
      |> prepend_grant_deletes(chunk, model, pre_mapping, grants_deleted?)

    {physical_ops, next_model}
  end

  # Deleting rows is nothing the schema diff can see, so the physical forms are added here instead.
  # FIRST, because the user entity type change a delete_role_grants accompanies re-points the
  # store's foreign keys, and the new keys validate against the rows still standing: emptying the
  # store after them is emptying it too late. The grants of a deleted role or entity type have to go
  # before the rebuild that drops its label too, which is refused over them. A store the file
  # empties holds none.
  defp prepend_grant_deletes(physical_ops, chunk, model, pre_mapping, grants_deleted?) do
    cond do
      deletes_grants?(chunk) ->
        [%{op: :delete_role_grants, table: Mapper.table_name(RoleGrant)} | physical_ops]

      grants_deleted? ->
        physical_ops

      true ->
        chunk
        |> deleted_grants_ops(model, pre_mapping)
        |> Enum.concat(physical_ops)
    end
  end

  # A cardinality change moves data, which no schema difference expresses: the join table
  # has to exist before the reference values move into it, and the old column has to
  # survive until they have. The phase order the schema diff applies would drop it first.
  defp retarget_ops_for(op, pre_model, post_model) do
    pre_type = relationship_type(pre_model, op.entity_type, op.name)
    post_type = relationship_type(post_model, op.entity_type, op.name)

    physical_ops =
      case {pre_type, post_type} do
        {[_target], to_one} when not is_list(to_one) ->
          raise_narrowing!(op)

        {to_one, [_target]} when not is_list(to_one) ->
          widen_ops(op, pre_model, post_model)

        _same_cardinality ->
          pre_model
          |> term()
          |> Schema.diff(term(post_model), renames: false)
      end

    if unwrap_type(pre_type) == unwrap_type(post_type),
      do: physical_ops,
      else: mark_retarget(physical_ops, op, unwrap_type(pre_type), post_model)
  end

  # A change of target keeps the ids the rows hold, so the op that first makes the new target's
  # key guard them is marked for the check that each id is one of the new target's. With the
  # same cardinality that is the re-added key - the op's own diff adds no other. A widening
  # adds the join table's keys before any link is in it, so it is the move of the ids into it.
  defp mark_retarget(physical_ops, op, old_target, post_model) do
    {_name, post_type, opts} = relationship_member(post_model, op.entity_type, op.name)
    target = unwrap_type(post_type)
    cardinality = if is_list(post_type), do: :many, else: :one

    mark = %{
      entity_type: op.entity_type,
      name: op.name,
      line: op[:line],
      old_target: old_target,
      target: target,
      cardinality: cardinality,
      optional: if(cardinality == :one, do: opts[:optional] == true),
      job_actor: job_actor?(post_model, op.entity_type, op.name, target)
    }

    widens? = Enum.any?(physical_ops, &(&1.op == :widen_to_many))

    Enum.map(physical_ops, fn
      %{op: :widen_to_many} = physical ->
        references = Map.fetch!(derive_mapping(post_model), target).table
        Map.put(physical, :retarget, Map.put(mark, :references, references))

      %{op: :add_foreign_key} = physical when not widens? ->
        Map.put(physical, :retarget, Map.put(mark, :references, physical.references))

      physical ->
        physical
    end)
  end

  # A job type's actor, told from the model rather than the code, since the file names the job type
  # as it was then: the framework's :actor, pointing at the user entity type, on a type holding
  # every framework attribute - names an ordinary entity type may declare too, but not all of them.
  defp job_actor?(model, entity_type, name, target) do
    attribute_names =
      model.entity_types
      |> Map.fetch!(entity_type)
      |> Map.fetch!(:attributes)
      |> Enum.map(&elem(&1, 0))

    name == :actor and target == model.user_entity_type and
      Job.framework_attribute_names() -- attribute_names == []
  end

  defp retarget?(%{op: :update_relationship} = op), do: Keyword.has_key?(op.changes, :type)

  defp retarget?(_op), do: false

  defp retargets?(chunk, model) do
    chunk
    |> type_changes(model)
    |> Enum.any?()
  end

  defp relationship_type(model, entity_type, name) do
    {_name, type, _opts} = relationship_member(model, entity_type, name)
    type
  end

  defp relationship_member(model, entity_type, name) do
    model.entity_types
    |> Map.fetch!(entity_type)
    |> Map.fetch!(:relationships)
    |> Enum.find(fn {member_name, _type, _opts} -> member_name == name end)
  end

  defp unwrap_type([type]), do: type

  defp unwrap_type(type), do: type

  defp raise_narrowing!(op) do
    raise Hologram.CompileError,
      message:
        "changing relationship #{inspect(op.name)} on #{inspect(op.entity_type)} " <>
          "from to-many to to-one is not supported - a row holding several targets " <>
          "has no one target to keep - delete the relationship and add it with the " <>
          "new cardinality, or write the migration that picks the survivors"
  end

  defp segment_kind(op) do
    cond do
      op.op in @rename_ops -> :rename
      retarget?(op) -> :retarget
      true -> :plain
    end
  end

  # The join table first, then the reference values, then the column they came from.
  defp widen_ops(op, pre_model, post_model) do
    physical_ops =
      pre_model
      |> term()
      |> Schema.diff(term(post_model), renames: false)

    {drops, creates} = Enum.split_with(physical_ops, &(&1.op in @drop_ops))
    mapping = derive_mapping(pre_model)
    entity_mapping = Map.fetch!(mapping, op.entity_type)
    column = Enum.find(entity_mapping.columns, &(&1.source == {:relationship, op.name}))

    join_table =
      post_model
      |> derive_mapping()
      |> Map.fetch!(op.entity_type)
      |> Map.fetch!(:join_tables)
      |> Enum.find(&(&1.relationship == op.name))

    widen_op = %{
      op: :widen_to_many,
      table: entity_mapping.table,
      join_table: join_table.name,
      column: column.name
    }

    creates ++ [widen_op] ++ drops
  end

  defp rename_ops_for(op, pre_model, post_model) do
    pre_mapping = derive_mapping(pre_model)
    post_mapping = derive_mapping(post_model)

    entity_ops =
      Enum.flat_map(pre_mapping, fn {entity_type, pre_entity} ->
        post_entity = post_mapping[entity_after(entity_type, op)]

        if post_entity, do: physical_renames(entity_type, pre_entity, post_entity, op), else: []
      end)

    entity_ops ++ enum_value_ops(op, pre_mapping, post_mapping)
  end

  # One forward walk over the file's physical ops, following each to where the rest of the
  # file leaves it.
  #
  # An index on a table born in this file builds inside the transaction - the table is
  # empty, so the build is instant and the file keeps its all-or-nothing shape. Born means
  # born by the index's position in the file: a table renamed away and recreated under its
  # old name later in the file still holds its rows where the index meets it, and a create
  # backfill puts rows in the table, so an index below it is like one on a standing table.
  #
  # Any other index builds in the tail, after every op of the file has run, so it has to be
  # the index those ops leave: a rename after it renames the build itself - nothing stands
  # under the old name to rename yet - and a drop after it takes the build back.
  #
  # A unique index the database holds before the file, dropped on a table the file didn't create
  # while the tail builds a unique index over the same columns on it - a key reordered, gaining,
  # losing or changing its condition - is retired rather than dropped: renamed in the transaction,
  # so it keeps refusing repeats under the old rules until the tail has built the new index, and
  # dropped at the tail's end, from the table the file leaves it on. Dropped
  # instead, nothing would enforce the key between the commit and the end of the build, and a node
  # on the release before could store repeats that fail the build. The rename also frees the name
  # for the new index when both derive the same one. A key over other columns is another key, so
  # its index is dropped as before, and so is one whose column or table a later op drops, which
  # takes the index with it.
  #
  # A file that writes the key's columns after the drop - a fill or a type change of one, an enum
  # rebuild over one, or a create backfill making rows in the table or linking them through one -
  # would have those writes checked under the old rules by a retired index, which refuses valid
  # files, as a key gaining a condition with a fill writing rows the condition leaves out does.
  # Its index is dropped as before, and the new one builds at the end of the transaction instead
  # of in the tail, as the file leaves it: the table is held from the drop on, so no other session
  # meets it without an index, at the cost of keeping it held for the build too.
  #
  # The added columns are the same: their companions fill after every op has run, so each
  # is named as the file leaves it, and one the file drops again has nothing to fill. So are
  # the link and the target table of each create backfill, for the log entries of the rows
  # it makes, and the join table a widening moves the link to. Its op has to know whether
  # the link stays too: a source row whose link the file drops or widens is left unchanged,
  # so it can't take a serial.
  defp walk_ops(physical_ops, pre_term) do
    initial = %{
      added: [],
      born: MapSet.new(),
      created: [],
      indexes: start_indexes(pre_term),
      names: %{@initial_names | grant_enum_types: grant_enum_types(pre_term)},
      pending: [],
      retiring: [],
      transactional: []
    }

    walked =
      Enum.reduce(physical_ops, initial, fn op, acc ->
        op = put_fill_number(op, acc.names)
        walked = %{walk_op(op, acc) | names: track_names(op, acc.names)}

        op
        |> follow_indexes(walked)
        |> note_key_writes(op)
      end)

    {written, unwritten} =
      walked.retiring
      |> Enum.reverse()
      |> Enum.split_with(& &1.written?)

    {moved_builds, tail_builds} =
      walked.pending
      |> Enum.reverse()
      |> Enum.split_with(fn build -> Enum.any?(written, &replaced_by?(&1, build)) end)

    builds = Enum.map(tail_builds, &Map.put(&1, :concurrently, true))
    retired = Enum.filter(unwritten, &replaced?(&1, builds))

    retired_drops =
      Enum.map(
        retired,
        &%{
          op: :drop_index,
          table: &1.table,
          index: &1.retired,
          key_columns: &1.columns,
          concurrently: true,
          if_exists: true
        }
      )

    transactional =
      walked.transactional
      |> Enum.reverse()
      |> retire_drops(retired)
      |> Kernel.++(moved_builds)
      |> Enum.map(&put_link_kept(&1, walked.created))

    %{
      added_columns: Enum.reverse(walked.added),
      created_rows: Enum.reverse(walked.created),
      filled: Enum.reverse(walked.names.filled),
      removals: Enum.reverse(walked.names.removals),
      tail: builds ++ retired_drops,
      widened: widened(walked.names.widenings, walked.created),
      transactional: transactional
    }
  end

  # Only what telling a replaced unique index apart needs: the indexes the database holds before
  # the file, which a retirement can only be one of, and those the file makes.
  defp start_indexes(term) do
    for {table, definition} <- term.tables,
        {name, index} <- definition.indexes,
        into: %{} do
      {name, %{columns: index.columns, start?: true, table: table, unique: index.unique}}
    end
  end

  defp follow_indexes(%{op: :create_index} = op, walked) do
    index = %{columns: op.columns, start?: false, table: op.table, unique: op.unique}

    put_in(walked.indexes[op.index], index)
  end

  defp follow_indexes(%{op: :drop_column} = op, walked) do
    on_column? = &(&1.table == op.table and op.column in &1.columns)

    %{
      walked
      | indexes: Map.reject(walked.indexes, fn {_name, index} -> on_column?.(index) end),
        retiring: Enum.reject(walked.retiring, on_column?)
    }
  end

  defp follow_indexes(%{op: :drop_index} = op, walked) do
    %{walked | indexes: Map.delete(walked.indexes, op.index)}
  end

  defp follow_indexes(%{op: :drop_table} = op, walked) do
    on_table? = &(&1.table == op.table)

    %{
      walked
      | indexes: Map.reject(walked.indexes, fn {_name, index} -> on_table?.(index) end),
        retiring: Enum.reject(walked.retiring, on_table?)
    }
  end

  defp follow_indexes(%{op: :rename_column} = op, walked) do
    rename = fn
      %{table: table} = index when table == op.table ->
        %{index | columns: Enum.map(index.columns, &if(&1 == op.from, do: op.to, else: &1))}

      index ->
        index
    end

    %{
      walked
      | indexes: Map.new(walked.indexes, fn {name, index} -> {name, rename.(index)} end),
        retiring: Enum.map(walked.retiring, rename)
    }
  end

  defp follow_indexes(%{op: :rename_index} = op, walked) do
    case Map.pop(walked.indexes, op.from) do
      {nil, _indexes} -> walked
      {index, indexes} -> %{walked | indexes: Map.put(indexes, op.to, index)}
    end
  end

  defp follow_indexes(%{op: :rename_table} = op, walked) do
    rename = &if(&1.table == op.from, do: %{&1 | table: op.to}, else: &1)

    %{
      walked
      | indexes: Map.new(walked.indexes, fn {name, index} -> {name, rename.(index)} end),
        retiring: Enum.map(walked.retiring, rename)
    }
  end

  defp follow_indexes(_op, walked), do: walked

  # A write of a key's columns, following renames, as the walk meets it after the key's drop.
  defp note_key_writes(walked, op) do
    written = written_columns(op)

    %{walked | retiring: Enum.map(walked.retiring, &note_key_write(&1, written))}
  end

  defp note_key_write(retiring, written) do
    if Enum.any?(written, &writes_key?(&1, retiring)),
      do: %{retiring | written?: true},
      else: retiring
  end

  # A backfilled add writes a column no index the database held before the file is over, and
  # leaves the key's values alone.
  defp written_columns(%{op: :alter_column} = op) do
    if Map.has_key?(op, :fill) or op.before.type != op.after.type,
      do: [{op.table, op.column}],
      else: []
  end

  defp written_columns(%{op: :create_rows} = op),
    do: [{op.entry.table, :rows}, {op.table, op.column}]

  defp written_columns(%{op: :fill_column} = op), do: [{op.table, op.column}]

  defp written_columns(%{op: :rebuild_enum_type} = op), do: op.columns

  defp written_columns(_op), do: []

  defp writes_key?({table, :rows}, retiring), do: table == retiring.table

  defp writes_key?({table, column}, retiring),
    do: table == retiring.table and column in retiring.columns

  defp replaced?(retiring, builds), do: Enum.any?(builds, &replaced_by?(retiring, &1))

  defp replaced_by?(retiring, build) do
    build.unique and build.table == retiring.table and
      MapSet.new(build.columns) == MapSet.new(retiring.columns)
  end

  defp retire_drops(transactional, retired) do
    Enum.reduce(retired, transactional, fn retiring, ops ->
      retire_op = %{
        op: :retire_index,
        table: retiring.dropped_on,
        index: retiring.index,
        retired: retiring.retired,
        key_columns: retiring.key_columns
      }

      List.replace_at(ops, retiring.position, retire_op)
    end)
  end

  # The removals name what the file drops as the database stood before it, which is how the log
  # entries for the dropped values are read at the file's start. Each table and column maps to the
  # name it had then, a name missing from the map being its own. A table or column the file made
  # had no name then, so its drop removes nothing that stood before the file, and neither does
  # the drop of a column a widening moved to a join table. A drop forgets the object, so one the
  # same chunk drops and adds again counts as made by the file from its add on.
  defp track_names(%{op: :add_column} = op, names) do
    names = %{names | new_columns: MapSet.put(names.new_columns, {op.table, op.column})}

    if Map.get(op, :backfill) == nil, do: names, else: put_filled(names, op, :all)
  end

  # A tightening carrying a fill keeps its type - see put_declared_default/2.
  defp track_names(%{op: :alter_column, fill_number: _number} = op, names) do
    put_filled(names, op, :ids)
  end

  defp track_names(%{op: :alter_column, before: %{type: from}, after: %{type: to}} = op, names)
       when from != to do
    put_filled(names, op, :non_null)
  end

  defp track_names(%{op: :fill_column, nulls_only: false} = op, names) do
    put_filled(names, op, :all)
  end

  defp track_names(%{op: :fill_column, fill_number: _number} = op, names) do
    put_filled(names, op, :ids)
  end

  # The grants are named by the labels they held before the file, so the ones a rename above moved
  # to other labels are traced back. A store the file made held none then.
  defp track_names(%{op: :delete_grants} = op, names) do
    grants =
      if MapSet.member?(names.new_tables, op.table),
        do: [],
        else: origin_grants(op.grants, names.grant_relabels)

    if grants == [] do
      names
    else
      removal = %{
        op: :delete_grants,
        table: Map.get(names.tables, op.table, op.table),
        grants: grants
      }

      %{names | removals: [removal | names.removals]}
    end
  end

  # Emptying a table removes its rows the way dropping it does, unless the file made the table. It
  # stands for the grants the file deleted earlier too, by role or all at once, so each is logged
  # once.
  defp track_names(%{op: :delete_role_grants} = op, names) do
    if MapSet.member?(names.new_tables, op.table) do
      names
    else
      origin = Map.get(names.tables, op.table, op.table)

      kept =
        Enum.reject(
          names.removals,
          &(&1.op in [:delete_grants, :delete_rows] and &1.table == origin)
        )

      %{names | removals: [%{op: :delete_rows, table: origin} | kept]}
    end
  end

  defp track_names(%{op: :create_table} = op, names) do
    %{names | new_tables: MapSet.put(names.new_tables, op.table)}
  end

  defp track_names(%{op: :drop_column} = op, names) do
    column = {op.table, op.column}

    made? =
      MapSet.member?(names.new_tables, op.table) or MapSet.member?(names.new_columns, column)

    removals =
      if made? or MapSet.member?(names.widened, column) do
        names.removals
      else
        removal = %{
          op: :drop_column,
          table: Map.get(names.tables, op.table, op.table),
          column: Map.get(names.columns, column, op.column)
        }

        [removal | names.removals]
      end

    %{
      names
      | columns: Map.delete(names.columns, column),
        filled: Enum.reject(names.filled, &({&1.table, &1.column} == column)),
        new_columns: MapSet.delete(names.new_columns, column),
        removals: removals,
        widened: MapSet.delete(names.widened, column)
    }
  end

  # The table's removal stands for every value its rows held, so it takes the place of the removals
  # of its columns, and of its rows, the file took earlier. A widening's join table, which the file
  # made, holds the values its to-one's column held before the file, so they're removed with it.
  # Dropping the widened table takes them along with its rows instead.
  defp track_names(%{op: :drop_table} = op, names) do
    on_table? = fn {table, _column} -> table == op.table end

    {dropped_widenings, widenings} =
      Enum.split_with(names.widenings, &(op.table in [&1.join_table, &1.table]))

    widened_removals =
      for %{join_table: join_table, origin: %{} = origin} <- dropped_widenings,
          join_table == op.table,
          do: origin

    removals =
      if MapSet.member?(names.new_tables, op.table) do
        widened_removals ++ names.removals
      else
        origin = Map.get(names.tables, op.table, op.table)

        kept =
          Enum.reject(
            names.removals,
            &(&1.op in [:delete_rows, :drop_column] and &1.table == origin)
          )

        [%{op: :drop_table, table: origin} | kept]
      end

    %{
      names
      | columns: Map.reject(names.columns, fn {column, _origin} -> on_table?.(column) end),
        filled: Enum.reject(names.filled, &(&1.table == op.table)),
        new_columns: MapSet.reject(names.new_columns, on_table?),
        new_tables: MapSet.delete(names.new_tables, op.table),
        removals: removals,
        tables: Map.delete(names.tables, op.table),
        widened: MapSet.reject(names.widened, on_table?),
        widenings: widenings
    }
  end

  defp track_names(%{op: :rebuild_enum_type} = op, names) do
    op
    |> Map.get(:remap, [])
    |> Enum.reduce(names, &put_grant_relabel(&2, op.enum_type, &1))
  end

  defp track_names(%{op: :rename_column} = op, names) do
    from = {op.table, op.from}
    to = {op.table, op.to}
    rename = &if(&1 == from, do: to, else: &1)
    {origin, columns} = Map.pop(names.columns, from, op.from)

    %{
      names
      | columns: Map.put(columns, to, origin),
        filled:
          Enum.map(names.filled, fn filled ->
            if {filled.table, filled.column} == from, do: %{filled | column: op.to}, else: filled
          end),
        new_columns: MapSet.new(names.new_columns, rename),
        widened: MapSet.new(names.widened, rename)
    }
  end

  defp track_names(%{op: :rename_enum_value} = op, names) do
    put_grant_relabel(names, op.enum_type, %{from: op.from, to: op.to, scope: nil})
  end

  defp track_names(%{op: :rename_table} = op, names) do
    rename = fn
      {table, column} when table == op.from -> {op.to, column}
      column -> column
    end

    {origin, tables} = Map.pop(names.tables, op.from, op.from)

    new_tables =
      MapSet.new(names.new_tables, &if(&1 == op.from, do: op.to, else: &1))

    %{
      names
      | columns: Map.new(names.columns, fn {column, origin} -> {rename.(column), origin} end),
        filled:
          Enum.map(names.filled, &if(&1.table == op.from, do: %{&1 | table: op.to}, else: &1)),
        new_columns: MapSet.new(names.new_columns, rename),
        new_tables: new_tables,
        tables: Map.put(tables, op.to, origin),
        widened: MapSet.new(names.widened, rename),
        widenings: Enum.map(names.widenings, &rename_widening(&1, op.from, op.to))
    }
  end

  # The column's values move to the join table, so they're removed with it if the file drops it. A
  # column the file made held none before it.
  defp track_names(%{op: :widen_to_many} = op, names) do
    column = {op.table, op.column}

    made? =
      MapSet.member?(names.new_tables, op.table) or MapSet.member?(names.new_columns, column)

    origin =
      if not made? do
        %{
          op: :drop_column,
          table: Map.get(names.tables, op.table, op.table),
          column: Map.get(names.columns, column, op.column)
        }
      end

    widening = %{join_table: op.join_table, origin: origin, table: op.table}

    %{
      names
      | widened: MapSet.put(names.widened, column),
        widenings: [widening | names.widenings]
    }
  end

  defp track_names(_op, names), do: names

  # The enum types of the role grant store, each with the column holding its labels. The op
  # renaming a value names only the type, and renders for an app's enum attributes too.
  defp grant_enum_types(term) do
    store = Mapper.table_name(RoleGrant)

    for {enum_type, _values} <- term.enum_types,
        {^store, column} <- Schema.enum_type_columns(enum_type, term.tables),
        into: %{} do
      {enum_type, column}
    end
  end

  # Newest first, the order the labels are traced back in.
  defp put_grant_relabel(names, enum_type, relabel) do
    case names.grant_enum_types do
      %{^enum_type => column} ->
        %{names | grant_relabels: [Map.put(relabel, :column, column) | names.grant_relabels]}

      _other ->
        names
    end
  end

  # The labels the grants holding the given ones held before the given relabels.
  defp origin_grants(grants, relabels) do
    Enum.reduce(relabels, grants, fn relabel, acc ->
      acc
      |> Enum.flat_map(&labels_before(&1, relabel))
      |> Enum.uniq()
    end)
  end

  # No grant holds the old label right after the relabel. One holding the new label held the old
  # one, or the new one already: another entity type can declare a role under it, whose grants keep
  # it.
  defp labels_before(labels, %{column: column, from: from, to: to} = relabel) do
    case {relabeled?(labels, relabel), labels} do
      {true, %{^column => ^from}} -> []
      {true, %{^column => ^to}} -> [Map.put(labels, column, from), labels]
      _untouched -> [labels]
    end
  end

  defp relabeled?(_labels, %{scope: nil}), do: true

  defp relabeled?(labels, %{scope: {column, label}}), do: labels[column] == label

  defp rename_widening(widening, from, to) do
    rename = &if(&1 == from, do: to, else: &1)

    %{widening | join_table: rename.(widening.join_table), table: rename.(widening.table)}
  end

  # A create backfill's link widened has its pairs on the create, see walk_op/2.
  defp widened(widenings, created_rows) do
    widenings
    |> Enum.reverse()
    |> Enum.map(fn widening ->
      %{
        join_table: widening.join_table,
        link_numbers:
          for(
            %{number: number, pairs_table: pairs_table} <- created_rows,
            pairs_table == widening.join_table,
            do: number
          )
      }
    end)
  end

  # A step writing the given scope of a column's rows: :all of them, the :non_null ones a type
  # change converts, or the :ids the migrator keeps of the ones holding nil it fills. The old value
  # of a column the file added was nil in every row, and so was that of each row an :ids step fills.
  defp put_filled(names, op, scope) do
    number = names.fill_count + 1

    filled = %{
      column: op.column,
      number: number,
      old_nil: scope == :ids or MapSet.member?(names.new_columns, {op.table, op.column}),
      scope: scope,
      table: op.table
    }

    %{names | fill_count: number, filled: [filled | names.filled]}
  end

  # A fill of the rows holding nil can't tell them from the others once it has run, so the migrator
  # keeps their ids, under the number its step takes in :filled - see put_filled/3.
  defp put_fill_number(%{op: :fill_column, nulls_only: true} = op, names),
    do: Map.put(op, :fill_number, names.fill_count + 1)

  defp put_fill_number(%{op: :alter_column, fill: _value} = op, names),
    do: Map.put(op, :fill_number, names.fill_count + 1)

  defp put_fill_number(op, _names), do: op

  defp put_link_kept(%{op: :create_rows, number: number} = op, created_rows) do
    created = Enum.find(created_rows, &(&1.number == number))

    Map.put(op, :link_kept, created.link != nil)
  end

  defp put_link_kept(op, _created_rows), do: op

  defp walk_op(%{op: :add_column} = op, walked) do
    added = %{op: :add_column, table: op.table, column: op.column}

    %{keep_op(op, walked) | added: [added | walked.added]}
  end

  defp walk_op(%{op: :create_index} = op, walked) do
    if MapSet.member?(walked.born, op.table),
      do: keep_op(op, walked),
      else: %{walked | pending: [op | walked.pending]}
  end

  defp walk_op(%{op: :create_table} = op, walked) do
    %{keep_op(op, walked) | born: MapSet.put(walked.born, op.table)}
  end

  defp walk_op(%{op: :drop_column} = op, walked) do
    added = Enum.reject(walked.added, &(&1.table == op.table and &1.column == op.column))

    created =
      map_links(walked.created, fn link ->
        if link.table == op.table and link.column == op.column, do: nil, else: link
      end)

    %{keep_op(op, walked) | added: added, created: created}
  end

  # A drop that may retire its index instead is kept where it stands, and the end of the walk
  # tells.
  defp walk_op(%{op: :drop_index} = op, walked) do
    cond do
      Enum.any?(walked.pending, &(&1.index == op.index)) ->
        %{walked | pending: Enum.reject(walked.pending, &(&1.index == op.index))}

      retirable?(walked.indexes[op.index], walked.born) ->
        index = walked.indexes[op.index]

        retiring = %{
          columns: index.columns,
          dropped_on: index.table,
          index: op.index,
          key_columns: index.columns,
          position: length(walked.transactional),
          retired: free_retired_name(op.index, walked.retiring),
          table: index.table,
          written?: false
        }

        # The migrator drops a retired index a stopped node left over the key's columns with it -
        # see its apply_op/2 clause for :drop_index.
        dropped = Map.merge(op, %{columns: index.columns, table: index.table})

        %{keep_op(dropped, walked) | retiring: [retiring | walked.retiring]}

      true ->
        keep_op(op, walked)
    end
  end

  # A dropped table takes its indexes with it, and the diff emits no drop for them.
  defp walk_op(%{op: :drop_table} = op, walked) do
    created =
      walked.created
      |> map_links(&if(&1.table == op.table, do: nil, else: &1))
      |> replace_created_table(op.table, nil)

    %{
      keep_op(op, walked)
      | added: Enum.reject(walked.added, &(&1.table == op.table)),
        born: MapSet.delete(walked.born, op.table),
        created: created,
        pending: Enum.reject(walked.pending, &(&1.table == op.table))
    }
  end

  # The target holds rows from here on, whatever the op finds to make when it applies.
  defp walk_op(%{op: :create_rows} = op, walked) do
    number = length(walked.created) + 1

    created = %{
      link: %{column: op.column, table: op.table},
      number: number,
      pairs_table: nil,
      target_table: op.entry.table
    }

    kept =
      op
      |> Map.put(:number, number)
      |> keep_fill(walked)

    %{
      kept
      | born: MapSet.delete(kept.born, op.entry.table),
        created: [created | walked.created]
    }
  end

  defp walk_op(%{op: :fill_column} = op, walked), do: keep_fill(op, walked)

  defp walk_op(%{op: :rename_column} = op, walked) do
    pending =
      Enum.map(walked.pending, fn
        %{table: table} = build when table == op.table ->
          rename = &if(&1 == op.from, do: op.to, else: &1)
          build = %{build | columns: Enum.map(build.columns, rename)}

          if Map.has_key?(build, :not_null),
            do: %{build | not_null: Enum.map(build.not_null, rename)},
            else: build

        build ->
          build
      end)

    added =
      Enum.map(walked.added, fn
        %{table: table, column: column} = added when table == op.table and column == op.from ->
          %{added | column: op.to}

        added ->
          added
      end)

    created =
      map_links(walked.created, fn link ->
        if link.table == op.table and link.column == op.from,
          do: %{link | column: op.to},
          else: link
      end)

    %{keep_op(op, walked) | added: added, created: created, pending: pending}
  end

  defp walk_op(%{op: :rename_index} = op, walked) do
    if Enum.any?(walked.pending, &(&1.index == op.from)) do
      pending =
        Enum.map(walked.pending, &if(&1.index == op.from, do: %{&1 | index: op.to}, else: &1))

      %{walked | pending: pending}
    else
      keep_op(op, walked)
    end
  end

  defp walk_op(%{op: :rename_table} = op, walked) do
    born =
      if MapSet.member?(walked.born, op.from) do
        walked.born
        |> MapSet.delete(op.from)
        |> MapSet.put(op.to)
      else
        walked.born
      end

    rename = &if(&1.table == op.from, do: %{&1 | table: op.to}, else: &1)

    created =
      walked.created
      |> map_links(rename)
      |> replace_created_table(op.from, op.to)

    %{
      keep_op(op, walked)
      | added: Enum.map(walked.added, rename),
        born: born,
        created: created,
        pending: Enum.map(walked.pending, rename)
    }
  end

  # The drop of the column comes after, and takes the link with it.
  defp walk_op(%{op: :widen_to_many} = op, walked) do
    created =
      Enum.map(walked.created, fn created ->
        if created.link == %{column: op.column, table: op.table},
          do: %{created | pairs_table: op.join_table},
          else: created
      end)

    %{keep_op(op, walked) | created: created}
  end

  defp walk_op(op, walked), do: keep_op(op, walked)

  # The name the key's index is retired under: numbered when a retirement earlier in the file took
  # the plain one - its table or column renames gave this key's index the name that one was retired
  # from.
  defp free_retired_name(index, retiring) do
    taken = MapSet.new(retiring, & &1.retired)

    1
    |> Stream.iterate(&(&1 + 1))
    |> Stream.map(&Mapper.retired_index_name(index, &1))
    |> Enum.find(&(not MapSet.member?(taken, &1)))
  end

  defp retirable?(%{start?: true, unique: true} = index, born) do
    not MapSet.member?(born, index.table)
  end

  defp retirable?(_index, _born), do: false

  # A sort key an earlier op of this file added is filled only after every op, so a fill ordering
  # by it has it filled first. Named by the mapping of the fill's chunk, as the database stands
  # there, since a later rename finds no column under the name the file ends with.
  defp keep_fill(op, walked) do
    fill_op = Map.drop(op, [:enum_uses, :mapping, :sort_keys])

    case Enum.filter(op.sort_keys, &(&1 in walked.added)) do
      [] ->
        keep_op(fill_op, walked)

      columns ->
        companion_fill = %{op: :fill_companions, columns: columns, mapping: op.mapping}

        keep_op(fill_op, keep_op(companion_fill, walked))
    end
  end

  defp keep_op(op, walked), do: %{walked | transactional: [op | walked.transactional]}

  defp map_links(created_rows, fun) do
    Enum.map(created_rows, fn created ->
      %{created | link: created.link && fun.(created.link)}
    end)
  end

  defp replace_created_table(created_rows, from, to) do
    replace = &if(&1 == from, do: to, else: &1)

    Enum.map(created_rows, fn created ->
      %{
        created
        | pairs_table: replace.(created.pairs_table),
          target_table: replace.(created.target_table)
      }
    end)
  end

  # Every model derived here lies inside the file: before or after one of its chunks, or one op of
  # a rename or retarget chunk. Only the file's final model needs to be free of required to-one
  # cycles, which render/3 checks once.
  defp derive_mapping(model), do: Mapper.derive_from_model!(model, validate_cycles: false)

  defp term(model) do
    model
    |> derive_mapping()
    |> Schema.from_mapping()
  end

  # The model takes some ops' options unchecked, so they may be a map as well as a keyword list.
  defp carries_backfill?(options) do
    options
    |> Map.new()
    |> Map.has_key?(:backfill)
  end

  defp stored_kinds(%{op: :delete_attribute}), do: [:attribute, :search_key, :sort_key]

  defp stored_kinds(%{op: :delete_relationship}), do: [:relationship]

  # The diff keys on physical names, so a member deleted with another added under the same name
  # reads as one column left alone, and with another type as one to convert. Starting the diff
  # from a term without what the deleted member held makes it drop that and create the new one.
  defp without_recreated(term, chunk, pre_mapping, next_mapping) do
    # From every entity type: two can derive one join table name.
    next_join_tables =
      for {_entity_type, entry} <- next_mapping,
          join_table <- entry.join_tables,
          into: MapSet.new(),
          do: join_table.name

    chunk
    |> Enum.filter(&(&1.op in [:delete_attribute, :delete_entity_type, :delete_relationship]))
    |> Enum.reduce(term, fn op, acc ->
      clear_member(
        acc,
        op,
        pre_mapping[op.entity_type],
        next_mapping[op.entity_type],
        next_join_tables
      )
    end)
  end

  defp kept_join_tables(entry, next_join_tables) do
    entry.join_tables
    |> Enum.map(& &1.name)
    |> Enum.filter(&MapSet.member?(next_join_tables, &1))
  end

  # A rename or a computed backfill can part a default from the op bringing its value into the
  # type, which then doesn't hold it when the column fills.
  defp validate_default_held!(op, value, mapping) do
    if not default_held?(op, value, mapping) do
      raise Hologram.CompileError,
        message: Preflight.unheld_default_message(op.table, op.column, value, :add)
    end
  end

  defp default_held?(op, value, mapping) do
    {_entity_type, entry} =
      Enum.find(mapping, fn {_entity_type, entry} -> entry.table == op.table end)

    column = Enum.find(entry.columns, &(&1.name == op.column))

    is_nil(column.enum_values) or value in column.enum_values
  end

  # The whole file passed its fold, but a cut makes the ops on each side of it apply on their own,
  # so what the chunks leave has to stand: a delete and its cleanup, or a relationship and the
  # entity type it targets, can't sit on opposite sides. Asked up front rather than around the
  # rendering, whose other refusals aren't about the cut.
  defp validate_cuts!(chunks, pre_model) do
    if cut?(chunks) do
      cuts = for {cut, _chunk} <- chunks, cut, do: cut

      chunks
      |> Enum.with_index()
      |> Enum.reduce({pre_model, false}, fn {{_cut, chunk}, index}, {model, grants_deleted?} ->
        created_later = created_after(chunks, index)
        next_model = fold_apart(model, chunk, cuts, created_later, grants_deleted?)

        validate_targets_standing!(next_model, created_later, cuts)

        {next_model, grants_deleted? or deletes_grants?(chunk)}
      end)
    end
  end

  defp created_after(chunks, index) do
    for {_cut, chunk} <- Enum.drop(chunks, index + 1),
        %{op: :create_entity_type, entity_type: entity} <- chunk,
        do: entity
  end

  defp cut?(chunks), do: Enum.any?(chunks, fn {cut, _chunk} -> cut end)

  defp fold_apart(model, chunk, cuts, created_later, grants_deleted?) do
    next_model =
      Model.fold(model, chunk, validate_filled_adds: false, grants_deleted: grants_deleted?)

    _mapping = derive_mapping(next_model)

    next_model
  rescue
    error in Hologram.CompileError ->
      validate_recreated_targets_free!(model, chunk, created_later)
      raise_apart!(cuts, Exception.message(error))
  end

  defp validate_targets_standing!(model, created_later, cuts) do
    missing =
      for {entity_type, entry} <- model.entity_types,
          {name, type, _opts} <- entry.relationships,
          target <- [relationship_target(type)],
          target in created_later,
          not Map.has_key?(model.entity_types, target) do
        "#{inspect(name)} on #{inspect(entity_type)} targets #{inspect(target)}, created below"
      end

    if missing != [] do
      reason =
        missing
        |> Enum.sort()
        |> Enum.join(", ")

      raise_apart!(cuts, reason)
    end
  end

  # A recreate is a cut of its own, so the delete before it applies while the type is gone, and a
  # relationship still pointing at the type can't stand there wherever the ops around it move.
  defp validate_recreated_targets_free!(model, chunk, created_later) do
    recreated =
      for %{op: :delete_entity_type, entity_type: entity} <- chunk,
          entity in created_later,
          do: entity

    inbound = if recreated == [], do: [], else: recreated_inbound(model, chunk, recreated)

    if inbound != [] do
      message =
        inbound
        |> Enum.sort()
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
        |> Enum.sort()
        |> Enum.map_join("; ", &recreated_target_refusal/1)

      raise Hologram.CompileError, message: message
    end
  end

  # Folded op by op, leaving out the checks over the whole chunk, one of which refused it. An op
  # refusing on its own is left to the refusal of the chunk.
  defp recreated_inbound(model, chunk, recreated) do
    folded = Enum.reduce(chunk, model, &Model.fold_op(&2, &1))

    for {entity_type, entry} <- folded.entity_types,
        {name, type, _opts} <- entry.relationships,
        target <- [relationship_target(type)],
        target in recreated,
        not Map.has_key?(folded.entity_types, target) do
      {target, "#{inspect(name)} on #{inspect(entity_type)}"}
    end
  rescue
    Hologram.CompileError -> []
  end

  defp recreated_target_refusal({target, relationships}) do
    {verb, noun, pronoun} =
      if length(relationships) == 1,
        do: {"targets", "relationship", "it"},
        else: {"target", "relationships", "them"}

    "#{inspect(target)} is deleted and created again in this file while " <>
      "#{Enum.join(relationships, ", ")} still #{verb} it - the delete applies apart from the " <>
      "create, so delete the #{noun} before deleting #{inspect(target)}, and add #{pronoun} " <>
      "again after creating #{inspect(target)}"
  end

  defp relationship_target([target]), do: target

  defp relationship_target(target), do: target

  @spec raise_apart!(list(%{atom => any}), String.t()) :: no_return
  defp raise_apart!(cuts, reason) do
    raise Hologram.CompileError,
      message:
        "these ops apply apart from the ops around them: " <>
          "#{Enum.map_join(cuts, ", ", &describe_op/1)} - the ops above each have to stand " <>
          "without the ones below it, so move the op completing them above it. " <>
          "Refused without it: #{reason}"
  end

  defp describe_op(%{name: name} = op) do
    "#{op.op} #{inspect(name)} on #{inspect(op.entity_type)}#{op_line(op)}"
  end

  defp describe_op(%{entity_type: entity} = op), do: "#{op.op} #{inspect(entity)}#{op_line(op)}"

  defp op_line(%{line: line}), do: " (line #{line})"

  defp op_line(_op), do: ""
end
