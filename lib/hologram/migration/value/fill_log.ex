defmodule Hologram.Migration.Value.FillLog do
  @moduledoc false

  # Writes the log entries of the rows a migration file's fills and type changes wrote, and of the
  # pairs its widenings of a to-one to a to-many made, read at the file's end, once every op has
  # run, so each entry holds what the row holds as the file leaves it, named as the model the file
  # leaves names it. The entries take serials of their own: the rows keep their numbers, since a
  # fill isn't a write their revisions record.

  alias Hologram.DB.Clock
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.Revisions
  alias Hologram.Migration.Value.FillCheck
  alias Hologram.Migration.Value.LogRows

  # The rows the file's fills of the rows holding nil wrote, by the number of the step - see
  # keep_filled_ids!/1. Named in pg_temp for the reason FillCheck names its own there.
  @filled ~s(pg_temp."$fill_logged")

  # The rows a fill of the rows holding nil wrote while it runs - see FillCheck.fill_nulls!/1.
  @filled_ids ~s(pg_temp."$fill_ids")

  # The rows the file's creates made, which their create entries log - see RowCreate.
  @logged ~s(pg_temp."$logged")

  @doc """
  Creates the temporary table that keeps the rows the fill steps of the rows holding nil wrote, for
  the current transaction at most, unless it exists already, and returns :ok. log!/4 drops it.

  Raises naming the grant when the role may not create temporary tables, which turning a column
  required with a value over rows holding nil needs, as any fill of the rows holding nil does.
  """
  @spec create_filled!() :: :ok
  def create_filled! do
    FillCheck.create_temp_table!(
      ~s|CREATE TEMP TABLE IF NOT EXISTS #{@filled} | <>
        ~s|("number" bigint, "id" uuid, PRIMARY KEY ("number", "id")) ON COMMIT DROP|,
      "a backfill filling the rows holding nil"
    )
  end

  @doc """
  Returns the start of a statement keeping the rows a query selects an "id" column from as written
  by the fill step of the given number, to be followed by its FROM clause. Call create_filled!/0
  first.
  """
  @spec insert_filled(pos_integer) :: String.t()
  def insert_filled(number) when is_integer(number),
    do: ~s|INSERT INTO #{@filled} ("number", "id") SELECT #{number}, "id"|

  @doc """
  Keeps the rows whose ids FillCheck keeps for a fill of the rows holding nil as written by the fill
  step of the given number, and returns :ok. Call it before FillCheck.drop_filled_ids!/0.
  """
  @spec keep_filled_ids!(pos_integer) :: :ok
  # sobelow_skip ["SQL.Query"]
  def keep_filled_ids!(number) do
    create_filled!()

    {:ok, _result} = Connection.query("#{insert_filled(number)} FROM #{@filled_ids}")

    :ok
  end

  @doc """
  Writes the log entries of the given fill steps and widenings of a rendered file (its `:filled` and
  `:widened`), given the mapping of the model the file leaves and that data model's digest, and
  returns :ok. Call it in the file's transaction once its ops have run and that model is recorded,
  before RowCreate.log!/3, which drops what tells the rows the file's creates made.

  Each row a step wrote gets one `update` holding every field the file wrote on it, with the value
  it holds now. A step writes every row, for a type change every row holding a value, or for a fill
  of the rows holding nil the rows kept with keep_filled_ids!/1 or insert_filled/1, whether the
  value came out new or not. Its old_data holds nil for each to-one among them that every step
  writing it knew held nil, a step coming after the file added it or filling only rows holding nil,
  and is nil when there are none: the value that another to-one held is gone by now. A row a create
  of the file made gets none, its `create` holds the values already. Only the fields the app
  declared count.

  Each pair a widening's join table holds gets an `add_relationship`, except the pairs of the rows
  the file's creates made and those of a create's link the file widened, which RowCreate logs.
  """
  @spec log!(list(map), list(map), %{module => map}, String.t()) :: :ok
  def log!(filled, widened, mapping, data_model_digest) do
    kept_filled = exists?(@filled)

    if filled != [] or widened != [] do
      written_at = DateTime.from_unix!(Clock.stamp(), :microsecond)
      skip_created = exists?(@logged)

      if skip_created, do: index_logged!()

      filled
      |> Enum.group_by(& &1.table)
      |> Enum.sort_by(fn {_table, [first | _rest]} -> first.number end)
      |> Enum.each(fn {table, steps} ->
        log_table!(
          table,
          steps,
          mapping,
          {skip_created, kept_filled},
          written_at,
          data_model_digest
        )
      end)

      Enum.each(widened, &log_pairs!(&1, mapping, skip_created, written_at, data_model_digest))
    end

    if kept_filled, do: {:ok, _result} = Connection.query("DROP TABLE #{@filled}")

    :ok
  end

  # The steps of one column write the rows any of them writes. Its old value is known to be nil only
  # when every one of them knows it.
  defp filled_columns(entry, steps, kept_filled) do
    for {name, column_steps} <-
          steps
          |> Enum.group_by(& &1.column)
          |> Enum.sort_by(fn {_column, [first | _rest]} -> first.number end),
        %{} = column <- [Enum.find(entry.columns, &(&1.name == name))],
        Revisions.settable?(column) do
      %{
        column: column,
        old_nil:
          match?(%{source: {:relationship, _name}}, column) and
            Enum.all?(column_steps, & &1.old_nil),
        scope: Enum.map_join(column_steps, " OR ", &scope_sql(&1, column, kept_filled))
      }
    end
  end

  defp fill_update([id | values], entity_type, columns, written_at) do
    written =
      columns
      |> Enum.zip(Enum.chunk_every(values, 2))
      |> Enum.filter(fn {_filled, [_value, in_scope?]} -> in_scope? end)

    new_data =
      Map.new(written, fn {%{column: column}, [value, _in_scope?]} ->
        {LogRows.field_name(column), LogRows.json(value, column)}
      end)

    old_data =
      for {%{column: column, old_nil: true}, _values} <- written, into: %{} do
        {LogRows.field_name(column), nil}
      end

    %{
      op: :update,
      entity_type: entity_type,
      entity_id: Codec.decode(id, :id),
      new_data: new_data,
      old_data: if(old_data == %{}, do: nil, else: old_data),
      server_written_at: written_at,
      written_at: written_at
    }
  end

  defp log_table!(table, steps, mapping, temp_tables, written_at, data_model_digest) do
    {skip_created, kept_filled} = temp_tables

    with {entity_type, entry} <- LogRows.table_entry(mapping, table),
         [_first | _rest] = columns <- filled_columns(entry, steps, kept_filled) do
      selected =
        Enum.map_join(columns, fn %{column: column, scope: scope} ->
          ~s|, "$t".#{Mapper.quote_identifier(column.name)}, (#{scope})|
        end)

      in_any = Enum.map_join(columns, " OR ", &"(#{&1.scope})")

      not_created =
        if skip_created,
          do: ~s| AND NOT EXISTS (SELECT 1 FROM #{@logged} AS "$l" WHERE "$l"."id" = "$t"."id")|,
          else: ""

      sql =
        ~s|SELECT "$t"."id"#{selected} FROM #{LogRows.qualified(table)} AS "$t" | <>
          ~s|WHERE (#{in_any})#{not_created} | <>
          ~s|AND ($1::uuid IS NULL OR "$t"."id" > $1) ORDER BY "$t"."id" LIMIT $2|

      LogRows.append_pages!(
        sql,
        [],
        fn rows -> Enum.map(rows, &fill_update(&1, entity_type, columns, written_at)) end,
        data_model_digest
      )
    end

    :ok
  end

  # A widening puts one pair in its join table for each row whose to-one held a target, and no other
  # step of a file puts pairs in one, so paging by the row reads all of them.
  defp log_pairs!(widened, mapping, skip_created, written_at, data_model_digest) do
    {entity_type, join_table} =
      Enum.find_value(mapping, fn {entity_type, entry} ->
        join_table = Enum.find(entry.join_tables, &(&1.name == widened.join_table))

        join_table && {entity_type, join_table}
      end)

    not_created = if skip_created, do: not_created_pair(widened.link_numbers), else: ""

    sql =
      ~s|SELECT "$j"."source_id", "$j"."target_id" | <>
        ~s|FROM #{LogRows.qualified(join_table.name)} AS "$j" | <>
        ~s|WHERE ($1::uuid IS NULL OR "$j"."source_id" > $1)#{not_created} | <>
        ~s|ORDER BY "$j"."source_id" LIMIT $2|

    LogRows.append_pages!(
      sql,
      [],
      fn rows ->
        Enum.map(rows, &pair_effect(&1, entity_type, join_table.relationship, written_at))
      end,
      data_model_digest
    )
  end

  # The pairs of a row a create made, and the ones a create's widened link moved, which RowCreate
  # logs - see RowCreate.log!/3.
  defp not_created_pair(link_numbers) do
    linked =
      if link_numbers == [],
        do: "",
        else:
          ~s| AND NOT EXISTS (SELECT 1 FROM #{@logged} AS "$l" | <>
            ~s|WHERE "$l"."number" IN (#{Enum.join(link_numbers, ", ")}) | <>
            ~s|AND "$l"."source_id" = "$j"."source_id" AND "$l"."id" = "$j"."target_id")|

    ~s| AND NOT EXISTS (SELECT 1 FROM #{@logged} AS "$l" WHERE "$l"."id" = "$j"."source_id")| <>
      linked
  end

  defp pair_effect([owner_id, target_id], entity_type, relationship, written_at) do
    %{
      op: :add_relationship,
      entity_type: entity_type,
      entity_id: Codec.decode(owner_id, :id),
      new_data: %{relationship: relationship, target_id: Codec.decode(target_id, :id)},
      server_written_at: written_at,
      written_at: written_at
    }
  end

  # Each page asks whether its rows are among the ones the creates made, by id, which RowCreate's
  # table doesn't index: without one, every page of a big table could scan all of it.
  defp index_logged! do
    {:ok, _result} =
      Connection.query(~s|CREATE INDEX IF NOT EXISTS "$logged_id" ON #{@logged} ("id")|)

    {:ok, _result} = Connection.query("ANALYZE #{@logged}")

    :ok
  end

  defp exists?(table) do
    {:ok, %{rows: [[name]]}} = Connection.query("SELECT to_regclass('#{table}')::text")

    name != nil
  end

  defp scope_sql(%{scope: :all}, _column, _kept_filled), do: "true"

  # A fill of the rows holding nil writes none when there are none, and then keeps no ids, so no
  # table of them may stand.
  defp scope_sql(%{scope: :ids}, _column, false), do: "false"

  defp scope_sql(%{number: number, scope: :ids}, _column, true),
    do: ~s|"$t"."id" IN (SELECT "id" FROM #{@filled} WHERE "number" = #{number})|

  defp scope_sql(%{scope: :non_null}, column, _kept_filled),
    do: ~s|"$t".#{Mapper.quote_identifier(column.name)} IS NOT NULL|
end
