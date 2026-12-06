defmodule Hologram.Migration.Value.RemovalLog do
  @moduledoc false

  # Writes the log entries of what a migration file removes, read at the file's start, before its
  # ops run, so every removed value is still there and named as the model before the file names it.
  # The entries are what app code would log for the same loss, and take serials of their own: the
  # rows keep their numbers, as they do for a fill.

  alias Hologram.DB.Clock
  alias Hologram.DB.Codec
  alias Hologram.DB.Mapper
  alias Hologram.DB.Revisions
  alias Hologram.Migration.Value.LogRows

  @doc """
  Writes the log entries of the given removals of a rendered file (its `:removals`), given the
  mapping of the model before the file and that data model's digest, and returns :ok. Call it in the
  file's transaction before its ops run.

  A row holding a value in a field the file drops gets one `update` for all its dropped fields, with
  an empty new_data and the values the fields held in old_data, each field that held nil left out.
  A row holding nil in every dropped field gets none. Only the fields the app declared count, so a
  dropped companion of one, like a sort key, logs nothing.
  """
  @spec log!(list(map), %{module => map}, String.t()) :: :ok
  def log!(removals, mapping, data_model_digest) do
    written_at = DateTime.from_unix!(Clock.stamp(), :microsecond)

    removals
    |> dropped_columns()
    |> Enum.each(fn {table, columns} ->
      log_dropped_columns!(table, columns, mapping, written_at, data_model_digest)
    end)
  end

  # The column names each table drops, in the order its first removal comes, so all of a row's
  # dropped fields go in one entry, also across several drops on its table.
  defp dropped_columns(removals) do
    dropped = Enum.filter(removals, &(&1.op == :drop_column))
    columns = Enum.group_by(dropped, & &1.table, & &1.column)

    dropped
    |> Enum.map(& &1.table)
    |> Enum.uniq()
    |> Enum.map(&{&1, Map.fetch!(columns, &1)})
  end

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
end
