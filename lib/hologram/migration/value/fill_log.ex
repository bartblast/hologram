defmodule Hologram.Migration.Value.FillLog do
  @moduledoc false

  # Writes the log entries of the rows a migration file's fills and type changes wrote, read at the
  # file's end, once every op has run, so each entry holds what the row holds as the file leaves it,
  # named as the model the file leaves names it. The entries take serials of their own: the rows
  # keep their numbers, since a fill isn't a write their revisions record.

  alias Hologram.DB.Clock
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.Revisions
  alias Hologram.Migration.Value.LogRows

  # The rows the file's creates made, which their create entries log - see RowCreate.
  @logged ~s(pg_temp."$logged")

  @doc """
  Writes the log entries of the given fill steps of a rendered file (its `:filled`), given the
  mapping of the model the file leaves and that data model's digest, and returns :ok. Call it in the
  file's transaction once its ops have run and that model is recorded, before RowCreate.log!/3,
  which drops what tells the rows the file's creates made.

  Each row a step wrote gets one `update` holding every field the file wrote on it, with the value
  it holds now. A step writes every row, or for a type change every row holding a value, whether
  the value came out new or not. Its old_data holds nil for each to-one among them that held nil in
  every row before the file, since the file added it, and is nil when there are none: the value
  that a to-one standing before the file held is gone by now. A row a create of the file made gets
  none, its `create` holds the values already. Only the fields the app declared count.
  """
  @spec log!(list(map), %{module => map}, String.t()) :: :ok
  def log!([], _mapping, _data_model_digest), do: :ok

  def log!(filled, mapping, data_model_digest) do
    written_at = DateTime.from_unix!(Clock.stamp(), :microsecond)
    skip_created = logged?()

    if skip_created, do: index_logged!()

    filled
    |> Enum.group_by(& &1.table)
    |> Enum.sort_by(fn {_table, [first | _rest]} -> first.number end)
    |> Enum.each(fn {table, steps} ->
      log_table!(table, steps, mapping, skip_created, written_at, data_model_digest)
    end)
  end

  # The steps of one column write the rows any of them writes. Its old value is known to be nil only
  # when every one of them knows it.
  defp filled_columns(entry, steps) do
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
        scope: Enum.map_join(column_steps, " OR ", &scope_sql(&1, column))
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

  defp log_table!(table, steps, mapping, skip_created, written_at, data_model_digest) do
    with {entity_type, entry} <- LogRows.table_entry(mapping, table),
         [_first | _rest] = columns <- filled_columns(entry, steps) do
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

  # Each page asks whether its rows are among the ones the creates made, by id, which RowCreate's
  # table doesn't index: without one, every page of a big table could scan all of it.
  defp index_logged! do
    {:ok, _result} =
      Connection.query(~s|CREATE INDEX IF NOT EXISTS "$logged_id" ON #{@logged} ("id")|)

    {:ok, _result} = Connection.query("ANALYZE #{@logged}")

    :ok
  end

  defp logged? do
    {:ok, %{rows: [[table]]}} = Connection.query("SELECT to_regclass('#{@logged}')::text")

    table != nil
  end

  defp scope_sql(%{scope: :all}, _column), do: "true"

  defp scope_sql(%{scope: :non_null}, column),
    do: ~s|"$t".#{Mapper.quote_identifier(column.name)} IS NOT NULL|
end
