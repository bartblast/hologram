defmodule Hologram.Migration.Value.RowCreate do
  @moduledoc false

  # Makes the rows of a create backfill: one row of the target for each source row that qualifies,
  # with the source row pointing at it. What the rows would hold is asked about before any of them
  # is written, since PostgreSQL's own errors name neither the backfill nor a way out.

  alias Hologram.DB.Clock
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.DB.Preflight
  alias Hologram.Entity
  alias Hologram.Migration.Value.FillCheck
  alias Hologram.Migration.Value.SQL

  # Each qualifying source row with the id of the row made for it. Named in pg_temp for the reason
  # FillCheck's table is.
  @created ~s(pg_temp."$created")

  @page_size 1000

  @doc """
  Drops the pairs run!/1 kept, so another create of the same file can keep its own.
  """
  @spec drop_created!() :: :ok
  def drop_created! do
    {:ok, _result} = Connection.query("DROP TABLE #{@created}")

    :ok
  end

  @doc """
  Keeps the ids of the rows run!/1 made among the rows FillCheck reads back, and returns :ok.
  """
  @spec keep_filled_ids!() :: :ok
  def keep_filled_ids! do
    FillCheck.keep_filled_ids_of!(~s|SELECT "id" FROM #{@created}|)
  end

  @doc """
  Makes the rows of the given `create_rows` op and points their source rows at them. A source row
  already pointing at one is left alone, and so is one whose every given value is nil when the op
  skips those. Returns how many rows it made, keeping each with its source row until
  drop_created!/0, for the current transaction at most. With none to make it keeps nothing, so an
  empty database needs no temporary table. A tightening's source table is locked first, with or
  without rows to make.

  A `:before_write` function is called once the rows to make are known, before their keys are
  checked and anything is written, with a query giving the rows and the parameters it binds.

  Raises before writing anything on a required field or to-one left nil, a value its unique index
  can't carry, an id no row of its target holds and a key that would repeat. Raises as it writes on
  a key that repeats after another session changed the data meanwhile.
  """
  @spec run!(%{atom => any}, keyword) :: non_neg_integer
  def run!(op, opts \\ []) do
    lock_source!(op)

    if qualifying?(op) do
      keep_source_ids!(op)

      nil
      |> put_ids!(0)
      |> make_rows!(op, opts[:before_write])
    else
      0
    end
  end

  # One pass over the rows for every count, in the order the refusals are raised.
  # sobelow_skip ["SQL.Query"]
  defp check_values!(op) do
    case Enum.flat_map(op.columns, &value_checks/1) do
      [] ->
        :ok

      checks ->
        {rows_sql, params} = created_rows(op)

        counts =
          Enum.map_join(checks, ", ", fn {condition, _column, _reason} ->
            "COUNT(*) FILTER (WHERE #{condition})"
          end)

        {:ok, %{rows: [counted]}} =
          Connection.query(~s|SELECT #{counts} FROM (#{rows_sql}) AS "$new"|, params)

        checks
        |> Enum.zip(counted)
        |> Enum.each(&refuse_counted!/1)
    end
  end

  # What the new rows hold, as a query naming each value by its column.
  defp created_rows(op) do
    {values, joins, params} = op.sql

    selected =
      Enum.map_join(values, ", ", fn {column, sql} ->
        "#{sql} AS #{Mapper.quote_identifier(column)}"
      end)

    {~s|SELECT #{selected} FROM #{qualified(op.table)} AS "$r0" | <>
       ~s|JOIN #{@created} AS "$c" ON "$c"."source_id" = "$r0"."id" #{joins}|, params}
  end

  # The keys were free when they were asked about, but another session can take one, or change what
  # the op reads through a path or an aggregate. The target isn't locked: a request saving a row of
  # it and then a source row in one transaction would deadlock with that. An index that wasn't
  # asked about, like one over an expression, says nothing about another session.
  defp insert_rows!(op, checked_indexes, insert, params) do
    case Connection.query(insert, params) do
      {:ok, _result} ->
        :ok

      {:error, %{postgres: %{code: :unique_violation, constraint: index}} = error} ->
        if index in checked_indexes, do: raise_taken_key!(op, index), else: raise(error)

      {:error, error} ->
        raise error
    end
  end

  # The source table is locked by now, so the statements after this one read the same rows.
  # sobelow_skip ["SQL.Query"]
  defp keep_source_ids!(op) do
    FillCheck.create_temp_table!(
      ~s|CREATE TEMP TABLE #{@created} ("source_id" uuid PRIMARY KEY, "id" uuid) ON COMMIT DROP|,
      "a backfill creating rows"
    )

    {from_where, params} = qualifying(op)

    {:ok, _result} =
      Connection.query(
        ~s|INSERT INTO #{@created} ("source_id") SELECT "$r0"."id" #{from_where} | <>
          ~s|ORDER BY "$r0"."id"|,
        params
      )

    :ok
  end

  # The tightening below takes this lock anyway, and raising a weaker one to it can deadlock. Until
  # it's held, another session could add a row that would miss its value. An added to-one needs no
  # lock here: its ADD COLUMN holds this one.
  # sobelow_skip ["SQL.Query"]
  defp lock_source!(%{nulls_only: true} = op) do
    {:ok, _result} =
      Connection.query("LOCK TABLE #{qualified(op.table)} IN ACCESS EXCLUSIVE MODE")

    :ok
  end

  defp lock_source!(_op), do: :ok

  # What an op skipping nils reads through a path or an aggregate isn't locked, so a row that
  # qualified may no longer do.
  defp make_rows!(0, _op, _before_write) do
    drop_created!()

    0
  end

  defp make_rows!(count, op, before_write) do
    rows = created_rows(op)

    check_values!(op)
    if before_write, do: before_write.(rows)
    checked_indexes = Preflight.check_created_keys!(op, rows)
    write!(op, checked_indexes)

    count
  end

  defp pluralize_rows(1), do: "1 row"

  defp pluralize_rows(count), do: "#{count} rows"

  # sobelow_skip ["SQL.Query"]
  defp put_ids!(after_id, count) do
    {:ok, %{rows: rows}} =
      Connection.query(
        ~s|SELECT "source_id" FROM #{@created} WHERE ($1::uuid IS NULL OR "source_id" > $1::uuid) | <>
          ~s|ORDER BY "source_id" LIMIT $2|,
        [after_id, @page_size]
      )

    source_ids = List.flatten(rows)
    ids = Enum.map(source_ids, fn _source_id -> Codec.encode(Entity.generate_id(), :id) end)

    {:ok, _result} =
      Connection.query(
        ~s|UPDATE #{@created} AS "$c" SET "id" = "$v".id | <>
          ~s|FROM unnest($1::uuid[], $2::uuid[]) AS "$v"(source_id, id) | <>
          ~s|WHERE "$c"."source_id" = "$v".source_id|,
        [source_ids, ids]
      )

    new_count = count + length(source_ids)

    if length(source_ids) == @page_size,
      do: put_ids!(List.last(source_ids), new_count),
      else: new_count
  end

  defp qualified(table), do: ~s("#{Mapper.data_schema()}".#{Mapper.quote_identifier(table)})

  # The source rows a row is made for, as a FROM clause with its condition. A created to-one is nil
  # in all of them when the op adds it, so the condition covers both kinds of op.
  defp qualifying(op) do
    unset = ~s|"$r0".#{Mapper.quote_identifier(op.column)} IS NULL|
    {values, joins, params} = op.given_sql || {[], "", []}
    all_nil = Enum.map_join(values, " AND ", fn {_column, sql} -> "#{sql} IS NULL" end)
    not_skipped = if values == [], do: "", else: " AND NOT (#{all_nil})"

    {~s|FROM #{qualified(op.table)} AS "$r0" #{joins} WHERE #{unset}#{not_skipped}|, params}
  end

  # sobelow_skip ["SQL.Query"]
  defp qualifying?(op) do
    {from_where, params} = qualifying(op)

    {:ok, %{rows: [[exists?]]}} =
      Connection.query("SELECT EXISTS (SELECT 1 #{from_where})", params)

    exists?
  end

  @spec raise_taken_key!(%{atom => any}, String.t()) :: no_return
  defp raise_taken_key!(op, index) do
    refuse!(
      op,
      ~s(creates rows in "#{op.entry.table}" repeating a key of the unique index "#{index}" ) <>
        "after another session changed the data meanwhile - nothing was changed by this file - " <>
        "fix the data or the backfill, or drop the unique declaration before the op"
    )
  end

  @spec refuse!(%{atom => any}, String.t()) :: no_return
  defp refuse!(column, message) do
    raise ~s|the backfill of column "#{column.column}" on table "#{column.table}" | <> message
  end

  defp refuse_counted!({_check, 0}), do: :ok

  defp refuse_counted!({{_condition, column, {:max_bytes, _max_bytes} = reason}, count}) do
    FillCheck.raise_broken!(column, %{reason => count})
  end

  defp refuse_counted!({{_condition, column, :missing}, count}) do
    refuse!(
      column,
      "writes an id no #{inspect(column.type)} holds in #{pluralize_rows(count)} - change the " <>
        "backfill or add the rows it names"
    )
  end

  defp refuse_counted!({{_condition, column, :required}, count}) do
    refuse!(
      column,
      "leaves #{pluralize_rows(count)} without a value - give its expression a value for them, " <>
        "like coalesce(..., <value>), or make the #{column.kind} optional: true"
    )
  end

  # Each as a condition over a new row, with the column and what a row meeting it breaks.
  defp value_checks(column) do
    quoted = ~s("$new".#{Mapper.quote_identifier(column.column)})

    required_checks = if column.required, do: [{"#{quoted} IS NULL", column, :required}], else: []

    required_checks ++ value_checks(column.kind, column, quoted)
  end

  defp value_checks(:attribute, %{max_bytes: max_bytes, type: :string} = column, quoted)
       when is_integer(max_bytes) do
    [{"octet_length(#{quoted}) > #{max_bytes}", column, {:max_bytes, max_bytes}}]
  end

  defp value_checks(:relationship, column, quoted) do
    [
      {~s|#{quoted} IS NOT NULL AND NOT EXISTS (SELECT 1 FROM #{qualified(column.references)} | <>
         ~s|AS "$t" WHERE "$t"."id" = #{quoted})|, column, :missing}
    ]
  end

  defp value_checks(_kind, _column, _quoted), do: []

  # The source row keeps its updated_at, as under any fill.
  # sobelow_skip ["SQL.Query"]
  defp write!(op, checked_indexes) do
    # A migration can run before the node has made its clock.
    Clock.init()

    stamp = Clock.stamp()
    written_at = DateTime.from_unix!(Clock.wall_clock_ms(stamp) * 1000, :microsecond)

    {insert, params} =
      SQL.insert_statement(op.table, op.entry, op.sql, @created, %{
        stamp: stamp,
        written_at: written_at
      })

    insert_rows!(op, checked_indexes, insert, params)

    {:ok, _result} =
      Connection.query(
        ~s|UPDATE #{qualified(op.table)} AS "$t" SET | <>
          ~s|#{Mapper.quote_identifier(op.column)} = "$c"."id", "server_updated_at" = $1, | <>
          ~s|"server_updated_seq" = #{Oplog.next_seq_sql()}, | <>
          ~s|"$revisions" = "$t"."$revisions" \|\| $2::jsonb | <>
          ~s|FROM #{@created} AS "$c" WHERE "$t"."id" = "$c"."source_id"|,
        [written_at, %{op.column => stamp}]
      )

    :ok
  end
end
