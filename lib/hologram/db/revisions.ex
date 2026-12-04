defmodule Hologram.DB.Revisions do
  @moduledoc false

  # A row's $revisions column is keyed by column name. A settable column it doesn't list has the
  # row's created_at, in microseconds, as its revision: created_at is the stamp of the create, and no
  # update touches it.
  #
  # The rule has an Elixir form, effective/3, and an SQL one, stored_sql/2, which have to agree.

  @doc """
  Returns the SQL of a row's created_at as a revision, given what qualifies the row's columns.
  """
  @spec created_sql(String.t()) :: String.t()
  def created_sql(qualifier \\ "") do
    # EXTRACT returns numeric, so the microseconds are exact.
    ~s|(EXTRACT(EPOCH FROM #{qualifier}"created_at") * 1000000)::int8|
  end

  @doc """
  Returns the revision of each settable column among the given ones, as `{column, revision}` pairs,
  given the row's stored revisions and its created_at.

  A listed revision is taken as it is, even one below created_at. A stored key naming none of the
  given columns is ignored.
  """
  @spec effective(list(%{atom => any}), %{String.t() => pos_integer}, DateTime.t()) ::
          list({%{atom => any}, pos_integer})
  def effective(columns, stored, created_at) do
    created_revision = DateTime.to_unix(created_at, :microsecond)

    columns
    |> Enum.filter(&settable?/1)
    |> Enum.map(&{&1, Map.get(stored, &1.name, created_revision)})
  end

  @doc """
  Returns whether a write can set the given column, which is what a revision is kept for: an
  attribute or a to-one reference, not a system column or a derived companion.
  """
  @spec settable?(%{atom => any}) :: boolean
  def settable?(%{source: {kind, _name}}) when kind in [:attribute, :relationship], do: true

  def settable?(_column), do: false

  @doc """
  Returns the SQL of one settable column's revision in a row, given the SQL of the column's name as
  text and what qualifies the row's columns, like `"$t".`.
  """
  @spec stored_sql(String.t(), String.t()) :: String.t()
  def stored_sql(key_sql, qualifier \\ "") do
    ~s|COALESCE((#{qualifier}"$revisions"->>#{key_sql})::int8, #{created_sql(qualifier)})|
  end
end
