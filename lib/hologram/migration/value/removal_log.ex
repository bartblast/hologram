defmodule Hologram.Migration.Value.RemovalLog do
  @moduledoc false

  # Writes the log entries of what a migration file removes, read at the file's start, before its
  # ops run, so every removed value is still there and named as the model before the file names it.
  # The entries are what app code would log for the same loss, and take serials of their own: the
  # rows keep their numbers, as they do for a fill.

  alias Hologram.DB.Clock
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.Revisions
  alias Hologram.Migration.Value.LogRows

  # The system columns an app delete's entry holds beside the declared fields.
  @delete_times ~w(created_at server_created_at server_updated_at updated_at)

  @doc """
  Writes the log entries of the given removals of a rendered file (its `:removals`), given the
  mapping of the model before the file and that data model's digest, and returns :ok. Call it in the
  file's transaction before its ops run. The entries go in four parts: the updates of the dropped
  fields, all of a table's where its first one comes in the removals, then the pairs of the join
  tables dropped on their own, then the rows of the role grant store the file deletes, then the rows
  of the deleted entity types. Every grant points at a user row, and a file changing the user entity type
  may delete the old one, so the grants go ahead of the types. Of two deleted types, the one
  pointing at the other goes first, as app code would have to delete them.

  A row holding a value in a field the file drops gets one `update` for all its dropped fields, with
  an empty new_data and the values the fields held in old_data, each field that held nil left out.
  A row holding nil in every dropped field gets none. Only the fields the app declared count, so a
  dropped companion of one, like a sort key, logs nothing.

  A row of an entity type the file deletes gets what an app delete of it logs: a
  `delete_relationship` for each pair it holds in a to-many, then a `delete`. A join table the file
  drops while the entity type holding the to-many stays gets a `delete_relationship` per pair. A
  grant the file deletes, with its role or the entity type it's held on, or emptying the store on a
  user entity type change, gets the `delete` a revoke logs, one however many of the removals name
  it.
  """
  @spec log!(list(map), %{module => map}, String.t()) :: :ok
  def log!(removals, mapping, data_model_digest) do
    written_at = DateTime.from_unix!(Clock.stamp(), :microsecond)

    %{
      delete_grants: deleted_grants,
      delete_rows: emptied,
      drop_column: dropped_columns,
      drop_table: dropped_tables
    } =
      Map.merge(
        %{delete_grants: [], delete_rows: [], drop_column: [], drop_table: []},
        Enum.group_by(removals, & &1.op)
      )

    columns = Enum.group_by(dropped_columns, & &1.table, & &1.column)
    tables = Enum.map(dropped_tables, & &1.table)
    dropped = Enum.map(tables, &{&1, dropped_table(mapping, &1)})

    dropped_columns
    |> Enum.map(& &1.table)
    |> Enum.uniq()
    |> Enum.each(fn table ->
      log_dropped_columns!(
        table,
        Map.fetch!(columns, table),
        mapping,
        written_at,
        data_model_digest
      )
    end)

    for {_table, {:join_table, entity_type, join_table}} <- dropped,
        join_table.source_table not in tables do
      log_pairs!(entity_type, join_table, written_at, data_model_digest)
    end

    for %{table: table} <- emptied,
        {entity_type, entry} <- [LogRows.table_entry(mapping, table)] do
      log_entity_deletes!(table, entity_type, entry, written_at, data_model_digest)
    end

    for {table, grants} <- Enum.group_by(deleted_grants, & &1.table, & &1.grants),
        {entity_type, entry} <- [LogRows.table_entry(mapping, table)] do
      filter = grants_filter(Enum.concat(grants))

      log_entity_deletes!(table, entity_type, entry, written_at, data_model_digest, filter)
    end

    entities =
      for {table, {:entity, entity_type, entry}} <- dropped, do: {table, entity_type, entry}

    entities
    |> pointing_first()
    |> Enum.each(fn {table, entity_type, entry} ->
      log_entity_deletes!(table, entity_type, entry, written_at, data_model_digest)
    end)
  end

  defp delete_effect([id | values], entity_type, columns, written_at) do
    old_data =
      columns
      |> Enum.zip(values)
      |> Map.new(fn {column, value} ->
        {delete_field_name(column), LogRows.json(value, column)}
      end)

    %{
      op: :delete,
      entity_type: entity_type,
      entity_id: Codec.decode(id, :id),
      old_data: old_data,
      server_written_at: written_at,
      written_at: written_at
    }
  end

  defp delete_field_name(%{source: :system, name: name}), do: name

  defp delete_field_name(column), do: LogRows.field_name(column)

  defp dropped_update([id | values], entity_type, columns, written_at) do
    old_data =
      for {column, value} <- Enum.zip(columns, values), value != nil, into: %{} do
        {LogRows.field_name(column), LogRows.json(value, column)}
      end

    %{
      op: :update,
      entity_type: entity_type,
      entity_id: Codec.decode(id, :id),
      new_data: %{},
      old_data: old_data,
      server_written_at: written_at,
      written_at: written_at
    }
  end

  defp dropped_table(mapping, table) do
    case LogRows.table_entry(mapping, table) do
      {entity_type, entry} -> {:entity, entity_type, entry}
      nil -> Enum.find_value(mapping, &join_table_entry(&1, table))
    end
  end

  # The condition matching the grants that hold every label of one of the given maps of column names
  # to labels, a nil one standing for a column holding none, with its parameters. Compared as text,
  # since a label a later op of the file adds isn't in the enum yet.
  defp grants_filter(grants) do
    {conditions, params} =
      grants
      |> Enum.uniq()
      |> Enum.map_reduce([], fn labels, params ->
        {checks, params} = Enum.map_reduce(labels, params, &label_check/2)

        {"(#{Enum.join(checks, " AND ")})", params}
      end)

    {"(#{Enum.join(conditions, " OR ")})", Enum.reverse(params)}
  end

  defp join_table_entry({entity_type, entry}, table) do
    join_table = Enum.find(entry.join_tables, &(&1.name == table))

    if join_table, do: {:join_table, entity_type, join_table}
  end

  # Takes and returns the parameters so far newest first.
  defp label_check({column, nil}, params) do
    {~s|"$t".#{Mapper.quote_identifier(column)} IS NULL|, params}
  end

  defp label_check({column, label}, params) do
    check = ~s|"$t".#{Mapper.quote_identifier(column)}::text = $#{length(params) + 1}|

    {check, [label | params]}
  end

  # A foreign key keeps app code from deleting a row while a row or a pair still points at it, so a
  # deleted type pointing at another logs ahead of it, while the diff drops tables by name. Each
  # next type is the first in the given order no other one left points at. On a loop of types
  # pointing at each other, it's the first that every type pointing at it can be reached from, so a
  # type the loop points at still goes after it.
  defp pointing_first([]), do: []

  defp pointing_first(entities) do
    tables = Enum.map(entities, &elem(&1, 0))

    pointed_at =
      Map.new(entities, fn {table, _entity_type, entry} ->
        {table, pointed_at(entry, table, tables)}
      end)

    reached = Map.new(tables, &{&1, reached(pointed_at, [&1], [])})

    {next, _entity_type, _entry} =
      entity =
      Enum.find(entities, fn {table, _entity_type, _entry} ->
        Enum.all?(tables, &(table not in reached[&1] or &1 in reached[table]))
      end)

    [entity | pointing_first(Enum.reject(entities, &(elem(&1, 0) == next)))]
  end

  # The other given tables the given entity type's columns and to-manys point at.
  defp pointed_at(entry, table, tables) do
    entry.columns
    |> Enum.map(& &1.references)
    |> Enum.concat(Enum.map(entry.join_tables, & &1.target_table))
    |> Enum.filter(&(&1 != table and &1 in tables))
    |> Enum.uniq()
  end

  # The tables reachable from the given ones through what each points at, themselves excluded unless
  # a loop leads back to them.
  defp reached(_pointed_at, [], seen), do: seen

  defp reached(pointed_at, [table | rest], seen) do
    new =
      pointed_at
      |> Map.fetch!(table)
      |> Enum.reject(&(&1 in seen))

    reached(pointed_at, new ++ rest, new ++ seen)
  end

  defp log_dropped_columns!(table, names, mapping, written_at, data_model_digest) do
    {entity_type, entry} = LogRows.table_entry(mapping, table)
    columns = Enum.filter(entry.columns, &(&1.name in names and Revisions.settable?(&1)))

    if columns != [] do
      quoted = Enum.map(columns, &~s("$t".#{Mapper.quote_identifier(&1.name)}))
      held = Enum.map_join(quoted, " OR ", &"#{&1} IS NOT NULL")

      sql =
        ~s|SELECT "$t"."id", #{Enum.join(quoted, ", ")} FROM #{LogRows.qualified(table)} AS "$t" | <>
          ~s|WHERE (#{held}) AND ($1::uuid IS NULL OR "$t"."id" > $1) ORDER BY "$t"."id" LIMIT $2|

      LogRows.append_pages!(
        sql,
        [],
        fn rows -> Enum.map(rows, &dropped_update(&1, entity_type, columns, written_at)) end,
        data_model_digest
      )
    end

    :ok
  end

  # Each page of rows takes the pairs of its rows along, each row's in the order an app delete logs
  # them: by to-many, then by target. The filter is a condition on the rows with its parameters,
  # which the page's come after.
  defp log_entity_deletes!(
         table,
         entity_type,
         entry,
         written_at,
         data_model_digest,
         {condition, params} \\ {"TRUE", []}
       ) do
    columns =
      Enum.filter(entry.columns, &(Revisions.settable?(&1) or &1.name in @delete_times))

    selected =
      Enum.map_join(columns, fn column -> ~s(, "$t".#{Mapper.quote_identifier(column.name)}) end)

    after_id = "$#{length(params) + 1}"
    page_size = "$#{length(params) + 2}"

    sql =
      ~s|SELECT "$t"."id"#{selected} FROM #{LogRows.qualified(table)} AS "$t" | <>
        ~s|WHERE #{condition} AND (#{after_id}::uuid IS NULL OR "$t"."id" > #{after_id}) | <>
        ~s|ORDER BY "$t"."id" LIMIT #{page_size}|

    LogRows.append_pages!(
      sql,
      params,
      fn rows ->
        ids = Enum.map(rows, &hd/1)
        pairs = Enum.map(entry.join_tables, &{&1, page_pairs(&1, ids)})

        Enum.flat_map(rows, fn [id | _values] = row ->
          pairs
          |> Enum.flat_map(&row_pair_effects(&1, entity_type, id, written_at))
          |> Enum.concat([delete_effect(row, entity_type, columns, written_at)])
        end)
      end,
      data_model_digest
    )
  end

  # Paged by owner, so a page holds all of its owners' pairs.
  defp log_pairs!(entity_type, join_table, written_at, data_model_digest) do
    sql =
      ~s|SELECT DISTINCT "source_id" FROM #{LogRows.qualified(join_table.name)} | <>
        ~s|WHERE ($1::uuid IS NULL OR "source_id" > $1) ORDER BY "source_id" LIMIT $2|

    LogRows.append_pages!(
      sql,
      [],
      fn rows ->
        ids = Enum.map(rows, &hd/1)
        targets = page_pairs(join_table, ids)

        Enum.flat_map(ids, fn id ->
          targets
          |> Map.fetch!(id)
          |> Enum.map(&pair_effect(entity_type, join_table, id, &1, written_at))
        end)
      end,
      data_model_digest
    )
  end

  # The targets each of the given owners holds in the given join table, in order.
  # sobelow_skip ["SQL.Query"]
  defp page_pairs(join_table, ids) do
    {:ok, %{rows: rows}} =
      Connection.query(
        ~s|SELECT "source_id", "target_id" FROM #{LogRows.qualified(join_table.name)} | <>
          ~s|WHERE "source_id" = ANY($1) ORDER BY "source_id", "target_id"|,
        [ids]
      )

    Enum.group_by(rows, &hd/1, &List.last/1)
  end

  defp pair_effect(entity_type, join_table, owner_id, target_id, written_at) do
    %{
      op: :delete_relationship,
      entity_type: entity_type,
      entity_id: Codec.decode(owner_id, :id),
      old_data: %{relationship: join_table.relationship, target_id: Codec.decode(target_id, :id)},
      server_written_at: written_at,
      written_at: written_at
    }
  end

  defp row_pair_effects({join_table, targets}, entity_type, id, written_at) do
    targets
    |> Map.get(id, [])
    |> Enum.map(&pair_effect(entity_type, join_table, id, &1, written_at))
  end
end
