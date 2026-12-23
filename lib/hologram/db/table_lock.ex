defmodule Hologram.DB.TableLock do
  @moduledoc false

  # The table locks a run of schema ops needs, taken before the first of them: what an op checks
  # or reads then holds until it commits, and no op raises a lock an earlier one took, which can
  # deadlock with a session that read the table and then writes it.

  require Logger

  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper

  # What each mode is called in a statement, and how strong it is against the others: each one
  # conflicts with everything a weaker one conflicts with.
  @modes %{
    share: {1, "SHARE"},
    share_row_exclusive: {2, "SHARE ROW EXCLUSIVE"},
    exclusive: {3, "EXCLUSIVE"},
    access_exclusive: {4, "ACCESS EXCLUSIVE"}
  }

  # The ops that ask for no lock beside their own table's.
  @table_change_ops [:add_column, :alter_column, :rename_column, :rename_constraint]

  @typedoc """
  How a table is locked, weakest first.
  """
  @type mode :: :share | :share_row_exclusive | :exclusive | :access_exclusive

  @doc """
  Takes the locks of the given plan and returns :ok once it holds them all. Call it inside a
  transaction, which holds them until it ends: with none around it they are gone on return. Runs no
  query for an empty plan.

  The first table is waited for as long as the session's lock_timeout lets it. The others are
  waited for, all together, for half of deadlock_timeout. When one is still in use after that, every
  table is let go, the busy one goes first, and it starts again, for as long as it takes. A wait that
  holds another table thus ends before PostgreSQL looks for a deadlock in it, so a session taking the
  same tables in another order never makes this transaction the one PostgreSQL stops. That holds only
  when the transaction holds no other lock such a session waits for, since the savepoint rolled back
  here lets go of the plan's tables alone.
  """
  @spec lock!(%{String.t() => mode}) :: :ok
  def lock!(plan) when plan == %{}, do: :ok

  def lock!(plan) do
    plan
    |> Enum.sort()
    |> lock_in_order!(false)
  end

  @doc """
  Returns the mode each table has to be locked in before the given schema ops run, by the name the
  table has before the first of them. The given schema is the physical schema term as it stands then
  (see `Hologram.DB.Introspection.schema/0`), and the given index names those of its invalid unique
  indexes, which a :create_rows op may drop from its target, as it may a retired one (see
  `Hologram.DB.Mapper.retired_index_name/2`).

  A table keeps the strongest mode any op asks for. An op names its tables, columns, indexes and
  constraints as the ops before it left them, so the names are followed through renames, drops and
  creates. A table that doesn't exist at the start is locked by nothing.

  An op that updates rows an earlier one updated or rewrote makes PostgreSQL check every reference
  those rows hold, so the tables they point at are locked too. The ops have to state every such
  write: an :add_column that fills its column carries :backfill, a filling :alter_column carries
  :fill, and a :fill_companions op naming them stands where companions are filled in a pass of their
  own that no other op counts, as the added ones are at the end. The schema diff's ops carry none of
  these.
  """
  @spec plan(list(map), %{atom => any}, list(String.t())) :: %{String.t() => mode}
  def plan(ops, schema, invalid_unique_indexes \\ []) do
    walked = %{
      indexes: start_indexes(schema),
      invalid_index_tables: invalid_index_tables(schema, invalid_unique_indexes),
      locks: %{},
      tables: start_tables(schema)
    }

    ops
    |> Enum.reduce(walked, fn op, acc ->
      acc
      |> lock_for(op)
      |> lock_reads(op)
      |> follow_writes(op)
      |> follow(op)
    end)
    |> Map.fetch!(:locks)
  end

  # The table the given column's foreign key points at, by its name at the start.
  defp column_reference(walked, table, column) do
    case walked.tables[table] do
      %{foreign_keys: %{^column => foreign_key}} -> foreign_key.references
      _no_foreign_key -> nil
    end
  end

  # An added companion's rows are written only where its source holds a value.
  defp companion_written?(walked, column, mapping) do
    Enum.any?(mapping, fn {_entity_type, entry} ->
      entry.table == column.table and
        Enum.any?(entry.columns, fn companion ->
          companion.name == column.column and Mapper.derived?(companion) and
            holds_values?(walked, entry, companion)
        end)
    end)
  end

  # Leaves the names as they stand once the given op ran. A dropped key or index stays: what it leads
  # to is locked in the strongest mode by its drop, and one made under its name replaces it.
  defp follow(walked, %{op: :add_column} = op) do
    filled? = Map.has_key?(op, :backfill)

    update_table(walked, op.table, &put_in(&1.added[op.column], %{filled?: filled?}))
  end

  defp follow(walked, %{op: :add_foreign_key} = op) do
    foreign_key = %{
      constraint: op.constraint,
      references: start_name(walked, op.references)
    }

    update_table(walked, op.table, &put_in(&1.foreign_keys[op.column], foreign_key))
  end

  defp follow(walked, %{op: :alter_column, fill: _fill} = op), do: follow_fill(walked, op)

  defp follow(walked, %{op: :create_index} = op) do
    put_in(walked.indexes[op.index], start_name(walked, op.table))
  end

  defp follow(walked, %{op: :create_rows} = op) do
    walked
    |> follow_link(op)
    |> update_table(op.entry.table, &%{&1 | rows?: true})
  end

  defp follow(walked, %{op: :create_table} = op) do
    put_in(walked.tables[op.table], %{
      added: %{},
      foreign_keys: %{},
      rows?: false,
      start: nil,
      written?: false
    })
  end

  # It deletes every row, and no session can add one until the commit.
  defp follow(walked, %{op: :delete_role_grants} = op) do
    update_table(walked, op.table, &%{&1 | rows?: false, written?: false})
  end

  defp follow(walked, %{op: :drop_column} = op) do
    update_table(walked, op.table, &%{&1 | added: Map.delete(&1.added, op.column)})
  end

  defp follow(walked, %{op: :drop_table} = op) do
    %{walked | tables: Map.delete(walked.tables, op.table)}
  end

  defp follow(walked, %{op: :fill_column} = op), do: follow_fill(walked, op)

  defp follow(walked, %{op: :rename_column} = op) do
    update_table(walked, op.table, fn table ->
      %{
        table
        | added: rename_key(table.added, op.from, op.to),
          foreign_keys: rename_key(table.foreign_keys, op.from, op.to)
      }
    end)
  end

  defp follow(walked, %{op: :rename_constraint} = op) do
    update_table(walked, op.table, fn table ->
      foreign_keys =
        Map.new(table.foreign_keys, fn
          {column, %{constraint: constraint} = key} when constraint == op.from ->
            {column, %{key | constraint: op.to}}

          entry ->
            entry
        end)

      %{table | foreign_keys: foreign_keys}
    end)
  end

  defp follow(walked, %{op: :rename_index} = op) do
    %{walked | indexes: rename_key(walked.indexes, op.from, op.to)}
  end

  defp follow(walked, %{op: :retire_index} = op) do
    %{walked | indexes: rename_key(walked.indexes, op.index, op.retired)}
  end

  defp follow(walked, %{op: :rename_table} = op) do
    %{walked | tables: rename_key(walked.tables, op.from, op.to)}
  end

  defp follow(walked, _op), do: walked

  defp follow_fill(walked, op) do
    update_table(walked, op.table, fn table ->
      %{table | added: Map.replace(table.added, op.column, %{filled?: true})}
    end)
  end

  defp follow_link(walked, %{link_kept: false}), do: walked

  # The link's revisions are written with it, as those of a column from before.
  defp follow_link(walked, op) do
    update_table(walked, op.table, &%{&1 | added: Map.delete(&1.added, op.column)})
  end

  defp follow_writes(walked, op) do
    walked
    |> row_writes(op)
    |> Enum.reduce(walked, fn {kind, table}, acc ->
      acc
      |> lock_rechecked(kind, table)
      |> update_table(table, &%{&1 | written?: &1.rows?})
    end)
  end

  defp foreign_keys(walked, table) do
    case walked.tables[table] do
      nil -> %{}
      %{foreign_keys: foreign_keys} -> foreign_keys
    end
  end

  # One block, since a round trip for each table would count towards the time they may take. Once that
  # is up, a table is still tried, without a wait: giving up on one that is free could go on forever,
  # when the time is too short for them all. It names the table it found busy in its error. The
  # lock_timeout it sets is back to what it was when the block ends, or when the savepoint is rolled
  # back.
  defp further_statement(locks) do
    values =
      Enum.map_join(locks, ", ", fn {table, _mode} = lock ->
        "(#{literal(table)}, #{literal(lock_statement(lock))})"
      end)

    block = """
    DECLARE
      "deadline" timestamptz := clock_timestamp() + (
        SELECT "setting"::int * interval '0.5 milliseconds'
        FROM pg_catalog.pg_settings
        WHERE "name" = 'deadlock_timeout'
      );
      "left" int;
      "lock_timeout" text := current_setting('lock_timeout');
      "statement" text;
      "table" text;
    BEGIN
      FOR "table", "statement" IN VALUES #{values} LOOP
        "left" := floor(extract(epoch FROM "deadline" - clock_timestamp()) * 1000);

        IF "left" < 1 THEN
          EXECUTE "statement" || ' NOWAIT';
        ELSE
          PERFORM set_config('lock_timeout', "left" || 'ms', true);
          EXECUTE "statement";
        END IF;
      END LOOP;

      PERFORM set_config('lock_timeout', "lock_timeout", true);
    EXCEPTION WHEN lock_not_available THEN
      RAISE lock_not_available USING TABLE = "table";
    END
    """

    "DO #{literal(block)}"
  end

  # Whether the column a companion is made from can hold a value in a row from before the ops.
  defp holds_values?(walked, entry, %{source: {_kind, name}}) do
    source = Enum.find(entry.columns, &(&1.source == {:attribute, name}))

    case walked.tables[entry.table] do
      nil -> false
      table -> Map.get(table.added, source.name, %{filled?: true}).filled?
    end
  end

  defp invalid_index_tables(schema, invalid_unique_indexes) do
    for {table, definition} <- schema.tables,
        definition.indexes
        |> Map.keys()
        |> Enum.any?(&(&1 in invalid_unique_indexes or Mapper.retired_index?(&1))),
        into: MapSet.new() do
      table
    end
  end

  defp literal(text), do: "'" <> String.replace(text, "'", "''") <> "'"

  defp lock_for(walked, %{op: :add_foreign_key} = op) do
    walked
    |> put_lock(op.table, :share_row_exclusive)
    |> put_lock(op.references, :share_row_exclusive)
  end

  defp lock_for(walked, %{op: :alter_column, fill: _fill} = op) do
    walked
    |> put_lock(op.table, :access_exclusive)
    |> lock_references(op.table, [op.column])
  end

  defp lock_for(walked, %{op: :create_index} = op), do: put_lock(walked, op.table, :share)

  # The reference the op fills in its source points only at rows the op made, which no session can
  # hold, so it asks for nothing on the target.
  defp lock_for(walked, %{op: :create_rows} = op) do
    target = op.entry.table

    target_mode =
      if MapSet.member?(walked.invalid_index_tables, start_name(walked, target)),
        do: :access_exclusive,
        else: :share_row_exclusive

    walked
    |> put_lock(op.table, :access_exclusive)
    |> put_lock(target, target_mode)
    |> lock_references(target, Enum.map(op.columns, & &1.column))
  end

  # A grant gate holds rows FOR SHARE, which every weaker mode lets in.
  defp lock_for(walked, %{op: op, table: table})
       when op in [:delete_grants, :delete_role_grants, :rederive_grant_ids] do
    put_lock(walked, table, :exclusive)
  end

  # Dropping a foreign key drops its triggers on the table it points at too.
  defp lock_for(walked, %{op: :drop_column} = op) do
    reference = column_reference(walked, op.table, op.column)

    walked
    |> put_lock(op.table, :access_exclusive)
    |> put_start_lock(reference, :access_exclusive)
  end

  defp lock_for(walked, %{op: :drop_foreign_key} = op) do
    references =
      for {_column, key} <- foreign_keys(walked, op.table),
          key.constraint == op.constraint,
          do: key.references

    walked
    |> put_lock(op.table, :access_exclusive)
    |> put_start_locks(references, :access_exclusive)
  end

  # A retired index stays, but its rename locks the table like a drop. A drop that names its
  # table locks it even when the index is gone, for the retired index it takes along.
  defp lock_for(walked, %{op: kind} = op) when kind in [:drop_index, :retire_index] do
    table = walked.indexes[op.index] || (op[:columns] && start_name(walked, op.table))

    put_start_lock(walked, table, :access_exclusive)
  end

  defp lock_for(walked, %{op: :drop_table} = op) do
    references =
      walked
      |> foreign_keys(op.table)
      |> Enum.map(fn {_column, key} -> key.references end)

    walked
    |> put_lock(op.table, :access_exclusive)
    |> put_start_locks(references, :access_exclusive)
  end

  defp lock_for(walked, %{op: :fill_column} = op) do
    walked
    |> put_lock(op.table, :access_exclusive)
    |> lock_references(op.table, [op.column])
  end

  defp lock_for(walked, %{op: :rebuild_enum_type} = op) do
    Enum.reduce(op.columns, walked, fn {table, _column}, acc ->
      put_lock(acc, table, :access_exclusive)
    end)
  end

  defp lock_for(walked, %{op: :rename_table} = op) do
    put_lock(walked, op.from, :access_exclusive)
  end

  # The join table is the ops' own, and its references may point at another table than the widened
  # column's, which the drop of that column doesn't lock.
  defp lock_for(walked, %{op: :widen_to_many} = op) do
    columns =
      walked
      |> foreign_keys(op.join_table)
      |> Map.keys()

    walked
    |> put_lock(op.table, :access_exclusive)
    |> lock_references(op.join_table, columns)
  end

  defp lock_for(walked, %{op: op, table: table}) when op in @table_change_ops do
    put_lock(walked, table, :access_exclusive)
  end

  defp lock_for(walked, _op), do: walked

  defp lock_further!([]), do: :ok

  defp lock_further!(locks) do
    statement = further_statement(locks)

    case Connection.query(statement) do
      {:error, %Postgrex.Error{postgres: %{code: :lock_not_available, table: table}}} ->
        Connection.rollback({:busy, table})

      result ->
        {:ok, _result} = result

        :ok
    end
  end

  defp lock_in_order!([first | further] = locks, retried?) do
    result =
      Connection.transaction(fn ->
        statement = lock_statement(first)
        {:ok, _result} = Connection.query(statement)

        lock_further!(further)
      end)

    case result do
      {:ok, :ok} ->
        :ok

      {:error, {:busy, table}} ->
        if not retried?, do: log_retry(table)

        {[busy], others} = Enum.split_with(locks, fn {name, _mode} -> name == table end)
        lock_in_order!([busy | others], true)
    end
  end

  # The tables an op's values are read from: they are only read, so a write to them has to wait and
  # nothing else.
  defp lock_reads(walked, op) do
    op
    |> Map.get(:reads, [])
    |> Enum.reduce(walked, &put_lock(&2, &1, :share))
  end

  # An update of a row whose version this transaction made checks all its references, unchanged ones
  # too, where a single update checks the changed ones alone. A rewrite makes new versions and checks
  # nothing.
  defp lock_rechecked(walked, :update, table) do
    case walked.tables[table] do
      %{written?: true} = entry -> lock_references(walked, table, Map.keys(entry.foreign_keys))
      _not_written -> walked
    end
  end

  defp lock_rechecked(walked, :rewrite, _table), do: walked

  # A foreign key check of a filled reference locks the row it points at, and so waits for a session
  # holding that row, which may be waiting for a table locked here. EXCLUSIVE lets no session hold
  # one.
  defp lock_references(walked, table, columns) do
    references = Enum.map(columns, &column_reference(walked, table, &1))

    put_start_locks(walked, references, :exclusive)
  end

  defp lock_statement({table, mode}) do
    {_strength, mode_sql} = Map.fetch!(@modes, mode)

    ~s(LOCK TABLE "#{Mapper.data_schema()}".#{Mapper.quote_identifier(table)} IN #{mode_sql} MODE)
  end

  defp log_retry(table) do
    Logger.info(
      ~s(Hologram: table "#{table}" is in use, starting the table locks again with it first)
    )
  end

  defp put_lock(walked, table, mode) do
    put_start_lock(walked, start_name(walked, table), mode)
  end

  # A table made by an earlier op has no name at the start, and nothing else can reach it before the
  # commit.
  defp put_start_lock(walked, nil, _mode), do: walked

  defp put_start_lock(walked, table, mode) do
    update_in(walked.locks, &Map.update(&1, table, mode, fn held -> stronger(held, mode) end))
  end

  defp put_start_locks(walked, tables, mode) do
    Enum.reduce(tables, walked, &put_start_lock(&2, &1, mode))
  end

  defp rename_key(map, from, to) do
    case Map.pop(map, from) do
      {nil, map} -> map
      {value, rest} -> Map.put(rest, to, value)
    end
  end

  # A revision key is kept under a declared column alone, and only for rows where an update set the
  # column. Of the columns the ops add, only a link's is set by one, see follow_link/2.
  defp revised?(walked, table, column) do
    case walked.tables[table] do
      nil -> false
      %{added: added} -> not String.contains?(column, "$") and not Map.has_key?(added, column)
    end
  end

  # The updates and rewrites of rows from before the op that the given op makes, in order, by the
  # tables' names at the op. Those of the rows a :create_rows made in the same op don't count: what
  # they point at is locked by their insert.
  defp row_writes(_walked, %{op: :add_column, backfill: _value} = op), do: [{:update, op.table}]

  defp row_writes(_walked, %{op: :alter_column, fill: _value} = op), do: [{:update, op.table}]

  defp row_writes(_walked, %{op: :alter_column} = op) do
    if op.before.type != op.after.type, do: [{:rewrite, op.table}], else: []
  end

  defp row_writes(_walked, %{op: :create_rows} = op), do: [{:update, op.table}]

  defp row_writes(walked, %{op: :drop_column, revisions: true} = op) do
    if revised?(walked, op.table, op.column), do: [{:update, op.table}], else: []
  end

  # The companions of a fill that leaves the other rows alone are written in a pass of their own.
  defp row_writes(_walked, %{op: :fill_column, companions: [_first | _rest]} = op) do
    [{:update, op.table}, {:update, op.table}]
  end

  defp row_writes(_walked, %{op: :fill_column} = op), do: [{:update, op.table}]

  defp row_writes(walked, %{op: :fill_companions} = op) do
    for column <- op.columns, companion_written?(walked, column, op.mapping) do
      {:update, column.table}
    end
  end

  defp row_writes(_walked, %{op: :rebuild_enum_type} = op) do
    Enum.map(op.columns, fn {table, _column} -> {:rewrite, table} end)
  end

  defp row_writes(_walked, %{op: :rederive_grant_ids} = op), do: [{:update, op.table}]

  defp row_writes(walked, %{op: :rename_column, revisions: true} = op) do
    if revised?(walked, op.table, op.from), do: [{:update, op.table}], else: []
  end

  defp row_writes(_walked, _op), do: []

  # Each index's table, by its name at the start.
  defp start_indexes(schema) do
    for {table, definition} <- schema.tables,
        {index, _index_definition} <- definition.indexes,
        into: %{} do
      {index, table}
    end
  end

  defp start_name(walked, table) do
    case walked.tables[table] do
      nil -> nil
      %{start: start} -> start
    end
  end

  # Each table by the name it has at the moment: the columns the ops added to it, its foreign keys by
  # column, whether it holds rows, the name it had at the start, and whether the ops updated or
  # rewrote its rows. A hand-made key can point at a table of another schema, which isn't locked.
  defp start_tables(schema) do
    Map.new(schema.tables, fn {table, definition} ->
      foreign_keys =
        Map.new(definition.foreign_keys, fn {column, key} ->
          references = if Map.has_key?(schema.tables, key.references), do: key.references

          {column, %{constraint: key.constraint, references: references}}
        end)

      {table,
       %{added: %{}, foreign_keys: foreign_keys, rows?: true, start: table, written?: false}}
    end)
  end

  defp stronger(mode_1, mode_2) do
    Enum.max_by([mode_1, mode_2], fn mode -> elem(@modes[mode], 0) end)
  end

  defp update_table(walked, table, fun) do
    case walked.tables do
      %{^table => entry} -> put_in(walked.tables[table], fun.(entry))
      _no_table -> walked
    end
  end
end
