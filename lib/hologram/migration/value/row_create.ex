defmodule Hologram.Migration.Value.RowCreate do
  @moduledoc false

  # Makes the rows of a create backfill: one row of the target for each source row that qualifies,
  # with the source row pointing at it. What the rows would hold is asked about before any of them
  # is written, since PostgreSQL's own errors name neither the backfill nor a way out.
  #
  # Each row made takes a serial, and so does each source row whose link the file keeps. The log has
  # to hold an entry under each. The entries are written once the whole file has run, see log!/3.

  alias Hologram.DB.Clock
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.DB.Preflight
  alias Hologram.DB.Revisions
  alias Hologram.Entity
  alias Hologram.Migration.Value.FillCheck
  alias Hologram.Migration.Value.SQL

  # Each qualifying source row with the id of the row made for it. Named in pg_temp for the reason
  # FillCheck's table is.
  @created ~s(pg_temp."$created")

  # Every row the file's creates made, until its end: the number of the op, the source row and the
  # serial its link took, which a later create linking the same row overwrites. NULL is a link the
  # file drops or widens.
  @logged ~s(pg_temp."$logged")

  @page_size 1000

  @doc """
  Drops the pairs run!/2 kept, so another create of the same file can keep its own.
  """
  @spec drop_created!() :: :ok
  def drop_created! do
    {:ok, _result} = Connection.query("DROP TABLE #{@created}")

    :ok
  end

  @doc """
  Keeps the ids of the rows run!/2 made among the rows FillCheck reads back, and returns :ok.
  """
  @spec keep_filled_ids!() :: :ok
  def keep_filled_ids! do
    FillCheck.keep_filled_ids_of!(~s|SELECT "id" FROM #{@created}|)
  end

  @doc """
  Writes the log entries of the rows the file's creates made, given the rendered file's
  `:created_rows`, the mapping of the model the file leaves and that data model's digest, and
  returns :ok. Each row made gets a `create` and each source row linked an `update` with its new
  reference, under the serial it took. They hold what the rows hold now, under the names the file
  leaves. A link the file widened to a to-many gets an `add_relationship` instead. So does each pair
  a row made holds in a to-many, whatever op gave it. A row, a link or a to-many the file dropped
  again gets none. Drops what run!/2 kept for this.
  """
  @spec log!(list(map), %{module => map}, String.t()) :: :ok
  def log!([], _mapping, _data_model_digest), do: :ok

  def log!(created_rows, mapping, data_model_digest) do
    if logged?() do
      reads = Enum.flat_map(created_rows, &log_reads(&1, created_rows, mapping))

      Enum.each(reads, &log_pages!(&1, data_model_digest, nil))

      {:ok, _result} = Connection.query("DROP TABLE #{@logged}")
    end

    :ok
  end

  @doc """
  Makes the rows of the given `create_rows` op and points their source rows at them. A source row
  already pointing at one is left alone, and so is one whose every given value is nil when the op
  skips those, though the link of a to-one the op adds gets the newest time of the values there.
  Returns how many rows it made, keeping each with its source row until drop_created!/0 and for
  log!/3, for the current transaction at most. With none to make it keeps nothing, so an empty
  database needs no temporary table. The caller holds the locks that keep other sessions from
  changing the source table, the target and what the op reads, until the transaction ends.

  A `:before_link` function is called before source rows are written, with a query giving their ids and
  the parameters it binds: once for the rows no row is made for whose link gets a time, and once for the
  ones pointed at the rows made. A `:before_insert` function is called once the rows to make are known,
  before their keys are checked and they're written, with a query giving them and the parameters it
  binds.

  Raises before making any row on a required field or to-one left nil, a value its unique index
  can't carry, an id no row of its target holds and a key that would repeat.
  """
  @spec run!(%{atom => any}, keyword) :: non_neg_integer
  def run!(op, opts \\ []) do
    store_skipped_times!(op, opts[:before_link])

    if qualifying?(op) do
      keep_source_ids!(op)

      nil
      |> put_ids!(0)
      |> make_rows!(op, opts)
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

  # The columns EntityOperations logs of a row it creates.
  defp create_read(created, mapping) do
    {entity_type, entry} = table_entry(mapping, created.target_table)

    columns =
      Enum.reject(
        entry.columns,
        &(Mapper.derived?(&1) or Mapper.sequence?(&1) or &1.source == :revisions)
      )

    %{
      columns: columns,
      entity_type: entity_type,
      number: created.number,
      old: nil,
      op: :create,
      sql: read_sql(entry.table, ~s("$w"."id"), ~s("$t"."server_created_seq"), columns)
    }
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

  defp field_name(%{source: {:attribute, name}}), do: Atom.to_string(name)

  defp field_name(%{source: {:relationship, name}}), do: "#{name}_id"

  defp field_name(%{source: :system, name: name}), do: name

  defp json(nil, _column), do: nil

  # Stored and logged as the same label, which the running code may hold no atom for.
  defp json(label, %{type: :enum}), do: label

  defp json(value, %{type: type}) do
    value
    |> Codec.decode(type)
    |> Codec.encode_json(type)
  end

  # The source rows' serials come from the statement that takes them.
  # sobelow_skip ["SQL.Query"]
  defp keep_logged!(op, link, params) do
    FillCheck.create_temp_table!(
      ~s|CREATE TEMP TABLE IF NOT EXISTS #{@logged} ("number" bigint, "source_id" uuid, | <>
        ~s|"id" uuid, "link_seq" bigint, PRIMARY KEY ("number", "source_id")) ON COMMIT DROP|,
      "a backfill creating rows"
    )

    {:ok, _result} =
      Connection.query(
        ~s|WITH "$linked" AS (#{link}) INSERT INTO #{@logged} | <>
          ~s|SELECT $1::bigint, "source_id", "id", "link_seq" FROM "$linked"|,
        [op.number | params]
      )

    :ok
  end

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

  # The widening moved each link as it was made, so the rows kept are the pairs.
  defp link_pair_read(created, mapping) do
    {entity_type, join_table} =
      Enum.find_value(mapping, fn {entity_type, entry} ->
        join_table = Enum.find(entry.join_tables, &(&1.name == created.pairs_table))

        join_table && {entity_type, join_table}
      end)

    sql = ~s|SELECT "source_id", "source_id", "id" FROM #{page_sql()} ORDER BY "source_id"|

    pair_read(entity_type, join_table, created.number, sql)
  end

  # Points the source rows at the rows made, with parameters from $2 on. A source row keeps its
  # updated_at, as under any fill. One whose link the file drops or widens ends up unchanged, so
  # nothing else of it is written.
  #
  # The link of a to-one the op adds gets no revision of its own, so it has the source row's created_at,
  # since no client could have changed it yet. With the migration's, an older change of a moved value would
  # lose to the link leading to it. Where no row is made it can have one, see store_skipped_times!/2. One
  # that was there before gets the migration's, or a late change of it would leave the row made with nothing
  # pointing at it. Its revision can be above the stamp already, from a node whose clock ran ahead. GREATEST
  # keeps that from going down.
  defp link_statement(%{link_kept: false} = op, _stamp, _written_at) do
    {~s|UPDATE #{qualified(op.table)} AS "$t" SET | <>
       ~s|#{Mapper.quote_identifier(op.column)} = "$c"."id" | <>
       ~s|FROM #{@created} AS "$c" WHERE "$t"."id" = "$c"."source_id" | <>
       ~s|RETURNING "$c"."source_id", "$c"."id", NULL::bigint AS "link_seq"|, []}
  end

  defp link_statement(op, stamp, written_at) do
    {revision, params} =
      if op.link_added do
        {"", []}
      else
        stored = Revisions.stored_sql("$3::text", ~s("$t".))

        {~s|, "$revisions" = "$t"."$revisions" \|\| jsonb_build_object($3::text, | <>
           ~s|GREATEST($4::int8, #{stored} + 1))|, [op.column, stamp]}
      end

    {~s|UPDATE #{qualified(op.table)} AS "$t" SET | <>
       ~s|#{Mapper.quote_identifier(op.column)} = "$c"."id", "server_updated_at" = $2, | <>
       ~s|"server_updated_seq" = #{Oplog.next_seq_sql()}#{revision} | <>
       ~s|FROM #{@created} AS "$c" WHERE "$t"."id" = "$c"."source_id" | <>
       ~s|RETURNING "$c"."source_id", "$c"."id", "$t"."server_updated_seq" AS "link_seq"|,
     [written_at | params]}
  end

  defp log_effect([_source_id, owner_id, target_id], %{op: :add_relationship} = read) do
    %{
      op: read.op,
      entity_type: read.entity_type,
      entity_id: Codec.decode(owner_id, :id),
      data: %{relationship: read.relationship, target_id: Codec.decode(target_id, :id)}
    }
  end

  defp log_effect([_source_id, id, seq, stored, created_at | values], read) do
    revisions = Revisions.effective(read.columns, stored, created_at)

    %{
      op: read.op,
      entity_type: read.entity_type,
      entity_id: Codec.decode(id, :id),
      data:
        read.columns
        |> Enum.zip(values)
        |> Map.new(fn {column, value} -> {field_name(column), json(value, column)} end),
      old: read.old,
      revisions: Map.new(revisions, fn {column, revision} -> {field_name(column), revision} end),
      seq: seq
    }
  end

  # sobelow_skip ["SQL.Query"]
  defp log_pages!(read, data_model_digest, after_id) do
    {:ok, %{rows: rows}} =
      Connection.query(read.sql, [read.number, after_id, @page_size])

    rows
    |> Enum.map(&log_effect(&1, read))
    |> Oplog.append_encoded(data_model_digest)

    if length(rows) == @page_size do
      [last_id | _rest] = List.last(rows)

      log_pages!(read, data_model_digest, last_id)
    end

    :ok
  end

  defp log_reads(created, created_rows, mapping) do
    create_reads = if created.target_table, do: [create_read(created, mapping)], else: []
    update_reads = if created.link, do: [update_read(created, mapping)], else: []
    link_reads = if created.pairs_table, do: [link_pair_read(created, mapping)], else: []

    create_reads ++ update_reads ++ link_reads ++ owned_pair_reads(created, created_rows, mapping)
  end

  defp logged? do
    {:ok, %{rows: [[table]]}} = Connection.query("SELECT to_regclass('#{@logged}')::text")

    table != nil
  end

  defp make_rows!(count, op, opts) do
    rows = created_rows(op)

    check_values!(op)
    if opts[:before_link], do: opts[:before_link].({~s|SELECT "source_id" FROM #{@created}|, []})
    if opts[:before_insert], do: opts[:before_insert].(rows)
    Preflight.check_created_keys!(op, rows)
    write!(op)

    count
  end

  # Only a widening puts pairs in a join table, so a row made holds one pair in each at most, and
  # paging by its source row reads them all. The pairs are paged, not the rows, since a row can hold
  # none. A row made can be the source row of another create, whose link is logged already.
  defp owned_pair_read(entity_type, join_table, created, created_rows) do
    link_numbers =
      for %{number: number, pairs_table: name} <- created_rows,
          name == join_table.name,
          do: number

    not_linked =
      if link_numbers == [],
        do: "",
        else:
          ~s| AND NOT EXISTS (SELECT 1 FROM #{@logged} AS "$l" WHERE | <>
            ~s|"$l"."number" IN (#{Enum.join(link_numbers, ", ")}) | <>
            ~s|AND "$l"."source_id" = "$j"."source_id" AND "$l"."id" = "$j"."target_id")|

    sql =
      ~s|SELECT "$w"."source_id" AS "$source_id", "$j"."source_id", "$j"."target_id" | <>
        ~s|FROM #{@logged} AS "$w" | <>
        ~s|JOIN #{qualified(join_table.name)} AS "$j" ON "$j"."source_id" = "$w"."id" | <>
        ~s|WHERE "$w"."number" = $1 AND ($2::uuid IS NULL OR "$w"."source_id" > $2::uuid)| <>
        ~s|#{not_linked} ORDER BY "$w"."source_id" LIMIT $3|

    pair_read(entity_type, join_table, created.number, sql)
  end

  # Read from the join tables the file leaves, for the rows made alone, so a to-many the file drops
  # again and another row's pairs are left out.
  defp owned_pair_reads(%{target_table: nil}, _created_rows, _mapping), do: []

  defp owned_pair_reads(created, created_rows, mapping) do
    {entity_type, entry} = table_entry(mapping, created.target_table)

    Enum.map(entry.join_tables, &owned_pair_read(entity_type, &1, created, created_rows))
  end

  defp page_sql do
    ~s|(SELECT * FROM #{@logged} WHERE "number" = $1 | <>
      ~s|AND ($2::uuid IS NULL OR "source_id" > $2::uuid) ORDER BY "source_id" LIMIT $3) AS "$w"|
  end

  defp pair_read(entity_type, join_table, number, sql) do
    %{
      entity_type: entity_type,
      number: number,
      op: :add_relationship,
      relationship: join_table.relationship,
      sql: sql
    }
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
  defp qualifying(%{given_sql: {[_value | _values], _joins, _params}} = op),
    do: unlinked(op, "NOT ")

  defp qualifying(op) do
    {~s|FROM #{qualified(op.table)} AS "$r0" WHERE #{unset(op)}|, []}
  end

  # sobelow_skip ["SQL.Query"]
  defp qualifying?(op) do
    {from_where, params} = qualifying(op)

    {:ok, %{rows: [[exists?]]}} =
      Connection.query("SELECT EXISTS (SELECT 1 #{from_where})", params)

    exists?
  end

  # Paged by the source row ahead of the join, so each page reads its own rows and not the table.
  defp read_sql(table, id, seq, columns) do
    selected = Enum.map_join(columns, ", ", &~s("$t".#{Mapper.quote_identifier(&1.name)}))

    ~s|SELECT "$w"."source_id" AS "$source_id", #{id}, #{seq}, "$t"."$revisions", | <>
      ~s|"$t"."created_at", #{selected} FROM #{page_sql()} | <>
      ~s|JOIN #{qualified(table)} AS "$t" ON "$t"."id" = #{id} ORDER BY "$w"."source_id"|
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

  # A value cleared before the migration makes no row, so its time would be gone with it, and an older
  # write of the value would then make the row after all. The link keeps the time instead. A source row
  # keeps its updated_at and its serials, as under any fill. One whose values no update set isn't written.
  # sobelow_skip ["SQL.Query"]
  defp store_skipped_times!(
         %{link_kept: true, skipped_times: [_time | _times] = times} = op,
         before_link
       ) do
    {from_where, params} = unlinked(op, "")
    timed = "#{SQL.filled_revision_sql(~s("$r0"), op.column, times)} IS NOT NULL"
    source_ids = ~s|SELECT "$r0"."id" #{from_where} AND #{timed}|
    revision = SQL.set_revision_sql(~s("$r0"), op.column, times)

    if before_link, do: before_link.({source_ids, params})

    Connection.query!(
      ~s|UPDATE #{qualified(op.table)} AS "$r0" SET #{Mapper.quote_identifier(op.column)} = NULL| <>
        ~s|#{revision} WHERE "$r0"."id" IN (#{source_ids})|,
      params
    )

    :ok
  end

  defp store_skipped_times!(_op, _before_link), do: :ok

  defp table_entry(mapping, table) do
    Enum.find(mapping, fn {_entity_type, entry} -> entry.table == table end)
  end

  # The source rows pointing at no row whose given values are all nil, or with "NOT " the others.
  defp unlinked(op, negation) do
    {values, joins, params} = op.given_sql
    all_nil = Enum.map_join(values, " AND ", fn {_column, sql} -> "#{sql} IS NULL" end)

    {~s|FROM #{qualified(op.table)} AS "$r0" #{joins} WHERE #{unset(op)} AND #{negation}(#{all_nil})|,
     params}
  end

  defp unset(op), do: ~s|"$r0".#{Mapper.quote_identifier(op.column)} IS NULL|

  # What the write changes on a source row, as an update's entry holds it, without the updated_at
  # the row keeps.
  defp update_read(created, mapping) do
    {entity_type, entry} = table_entry(mapping, created.link.table)
    link = Enum.find(entry.columns, &(&1.name == created.link.column))
    server_updated_at = Enum.find(entry.columns, &(&1.name == "server_updated_at"))
    columns = [link, server_updated_at]

    %{
      columns: columns,
      entity_type: entity_type,
      number: created.number,
      old: %{field_name(link) => nil},
      op: :update,
      sql: read_sql(entry.table, ~s("$w"."source_id"), ~s("$w"."link_seq"), columns)
    }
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

  defp write!(op) do
    stamp = Clock.stamp()
    written_at = DateTime.from_unix!(stamp, :microsecond)

    {insert, params} =
      SQL.insert_statement(op.table, op.entry, op.sql, @created, %{
        times: op.times,
        written_at: written_at
      })

    Connection.query!(insert, params)

    {link, link_params} = link_statement(op, stamp, written_at)

    keep_logged!(op, link, link_params)
  end
end
