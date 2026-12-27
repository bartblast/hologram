defmodule Hologram.DB.EnumRebuild do
  @moduledoc false

  # PostgreSQL refuses a value ALTER TYPE ... ADD VALUE adds until the transaction commits, but takes
  # any value a type is created with in it. So a run of schema ops that adds a value and then uses it
  # rebuilds the type in between, which creates it anew with the same values.

  alias Hologram.DB.Schema

  @typedoc """
  A value of an enum type, by the type's name.
  """
  @type enum_value :: {String.t(), String.t()}

  @doc """
  Returns the given ops with a :rebuild_enum_type op inserted before each op that uses an enum value
  added earlier in the same transaction, one per type, and the added values that may still be
  unusable after the ops.

  The added values given are the ones the ops run before these in the transaction left, so a run
  split into several lists passes on what each call returns. uses_fun returns the enum values an
  op uses. term_fun returns the schema term the ops leave, which the values and the columns of
  a rebuilt type come from, so an op may use only a type whose values and columns no later op
  changes. It is called only for an op a rebuild goes before.

  A rebuild before an op that writes only the rows holding NULL in a column carries that column as
  :nulls_in, a table and column pair, and is to be skipped when no row holds NULL there. It may not
  run, so the next op using the value gets a rebuild too. Every :alter_column counts as such an op,
  so uses_fun returns for one only the value it fills those rows with.
  """
  @spec insert(
          list(%{atom => any}),
          MapSet.t(enum_value),
          (-> %{atom => any}),
          (%{atom => any} -> list(enum_value))
        ) :: {list(%{atom => any}), MapSet.t(enum_value)}
  def insert(ops, added, term_fun, uses_fun) do
    Enum.flat_map_reduce(ops, added, fn op, added ->
      rebuilds =
        op
        |> uses_fun.()
        |> Enum.filter(&MapSet.member?(added, &1))
        |> rebuild_ops(op, term_fun)

      new_ops = Enum.concat(rebuilds, [op])

      {new_ops, Enum.reduce(new_ops, added, &track/2)}
    end)
  end

  defp put_nulls_in(rebuild, %{op: :alter_column} = op) do
    Map.put(rebuild, :nulls_in, {op.table, op.column})
  end

  defp put_nulls_in(rebuild, %{op: :fill_column, nulls_only: true} = op) do
    Map.put(rebuild, :nulls_in, {op.table, op.column})
  end

  defp put_nulls_in(rebuild, _op), do: rebuild

  defp rebuild_ops([], _op, _term_fun), do: []

  defp rebuild_ops(used, op, term_fun) do
    term = term_fun.()

    used
    |> Enum.map(fn {enum_type, _value} -> enum_type end)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(fn enum_type ->
      put_nulls_in(
        %{
          op: :rebuild_enum_type,
          enum_type: enum_type,
          values: Map.fetch!(term.enum_types, enum_type),
          columns: Schema.enum_type_columns(enum_type, term.tables)
        },
        op
      )
    end)
  end

  defp track(%{op: :add_enum_value} = op, added) do
    MapSet.put(added, {op.enum_type, op.value})
  end

  # It may be skipped, and the values then stay added ones.
  defp track(%{op: :rebuild_enum_type, nulls_in: _column}, added), do: added

  defp track(%{op: kind, enum_type: enum_type}, added)
       when kind in [:drop_enum_type, :rebuild_enum_type] do
    MapSet.reject(added, fn {type, _value} -> type == enum_type end)
  end

  defp track(%{op: :rename_enum_type, from: from, to: to}, added) do
    MapSet.new(added, fn
      {^from, value} -> {to, value}
      pair -> pair
    end)
  end

  defp track(%{op: :rename_enum_value, enum_type: enum_type, from: from, to: to}, added) do
    MapSet.new(added, fn
      {^enum_type, ^from} -> {enum_type, to}
      pair -> pair
    end)
  end

  defp track(_op, added), do: added
end
