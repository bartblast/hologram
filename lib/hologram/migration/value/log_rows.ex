defmodule Hologram.Migration.Value.LogRows do
  @moduledoc false

  # What the loggers of a migration file share: the names and JSON values its log entries hold, as
  # EntityOperations would log them, and the paged read that appends them.

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog

  @page_size 1000

  @doc """
  Reads the rows of the given query a page at a time and appends the log entries the given function
  makes of each page under the given data model's digest, and returns :ok. The query takes the
  given parameters, then the id the page starts after, nil for the first one, then the page's size,
  and pages by its first column, the id each page's last row gives the next.
  """
  @spec append_pages!(String.t(), list, ([list] -> [map]), String.t()) :: :ok
  def append_pages!(sql, params, to_effects, data_model_digest) do
    append_pages!(sql, params, to_effects, data_model_digest, nil)
  end

  @doc """
  Returns the field name a log entry gives the value of the given column.
  """
  @spec field_name(map) :: String.t()
  def field_name(%{source: {:attribute, name}}), do: Atom.to_string(name)

  def field_name(%{source: {:relationship, name}}), do: "#{name}_id"

  @doc """
  Returns the given stored value of the given column as a log entry holds it.
  """
  @spec json(any, map) :: any
  def json(nil, _column), do: nil

  # Stored and logged as the same label, which the running code may hold no atom for.
  def json(label, %{type: :enum}), do: label

  def json(value, %{type: type}) do
    value
    |> Codec.decode(type)
    |> Codec.encode_json(type)
  end

  @doc """
  Returns the given table's name qualified by the data schema, quoted for SQL.
  """
  @spec qualified(String.t()) :: String.t()
  def qualified(table), do: ~s("#{Mapper.data_schema()}".#{Mapper.quote_identifier(table)})

  @doc """
  Returns the entity type and the entry of the given mapping whose table is the given one.
  """
  @spec table_entry(%{module => map}, String.t()) :: {module, map} | nil
  def table_entry(mapping, table) do
    Enum.find(mapping, fn {_entity_type, entry} -> entry.table == table end)
  end

  # sobelow_skip ["SQL.Query"]
  defp append_pages!(sql, params, to_effects, data_model_digest, after_id) do
    {:ok, %{rows: rows}} = Connection.query(sql, params ++ [after_id, @page_size])

    rows
    |> to_effects.()
    |> Oplog.append_encoded(data_model_digest)

    if length(rows) == @page_size do
      [last_id | _rest] = List.last(rows)

      append_pages!(sql, params, to_effects, data_model_digest, last_id)
    end

    :ok
  end
end
