defmodule Hologram.Migration.Value.RowFill do
  @moduledoc false

  # Runs a backfill written in Elixir, which has no SQL form: reads the rows in pages by id, calls
  # the migration's function on each, and writes each page back in one statement. The rows are
  # locked as they're read, since the function works from a copy of them.

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.Entity
  alias Hologram.Entity.Validator
  alias Hologram.Migration.Value
  alias Hologram.Migration.Value.Check
  alias Hologram.Migration.Value.FillCheck
  alias Hologram.Migration.Value.Resolver
  alias Hologram.Migration.Value.SQL

  @page_size 1000

  # How many of a page's rows a refusal names.
  @named_rows 5

  @doc """
  Fills the given `fill_column` op's column by calling its function on each row, or on each row
  holding NULL when it fills only those, whose ids it keeps for FillCheck. A row the function gives
  nil is left NULL. Either way the column's revision is the newest of the fields the function takes,
  unless it fills only the NULLs, which leaves the revision alone, see FillCheck. Returns how many rows
  it gave a value.

  Raises, naming the row when it can tell which one, on a raise in the function, on a result that
  isn't of the column's type or that its unique index can't carry, and on a key it repeats or an
  id no row of the target holds.
  """
  @spec run!(%{atom => any}, pos_integer) :: non_neg_integer
  def run!(op, page_size \\ @page_size) do
    walk_pages(op, read_statement(op), write_statement(op), page_size, nil, 0)
  end

  # Public so a test can reach a refusal with no key, which takes row security or a translation
  # leaving it out.
  @doc """
  Returns what a refused write says when a filled id names no row of the given target type, from
  the detail PostgreSQL gave and the page of `{id, value, encoded}` rows it was writing. It names
  the row when the detail's key or a one-row page tells which one, and the page when neither does.
  """
  @spec missing_target(String.t() | nil, list({String.t(), any, any}), module) :: String.t()
  def missing_target(detail, filled, target) do
    {_columns, stored_key} = key_parts(detail)
    key = id_key(stored_key)

    where =
      case {key_rows(filled, key), filled} do
        {[row | _rest], _filled} -> "on row #{row}"
        {[], [{row, _value, _encoded}]} -> "on row #{row}"
        {[], _filled} -> "on a row that can't be identified #{where_repeated(filled, [])}"
      end

    "writes #{key || "an id"} #{where}, which no #{inspect(target)} holds - " <>
      "change the fn or add that row"
  end

  # What a fn raises or throws can name any module as its calendar, as a value it returns can, so
  # a calendar that fails while it's printed mustn't hide the refusal.
  defp banner(kind, reason, stacktrace) do
    Exception.format_banner(kind, reason, stacktrace)
  catch
    _kind, _reason -> "** (#{kind}) #{Check.printed(reason)}"
  end

  defp call!(op, id, args) do
    {module, function} = op.function

    apply(module, function, args)
  catch
    kind, reason ->
      refuse!(op, "raised on row #{id}: #{banner(kind, reason, __STACKTRACE__)}")
  end

  defp check_bytes!(value, %{max_bytes: max_bytes, type: :string} = op, id)
       when is_integer(max_bytes) and byte_size(value) > max_bytes do
    refuse!(
      op,
      "returned a value for row #{id} that " <>
        Validator.requirement_description({:max_bytes, max_bytes})
    )
  end

  defp check_bytes!(_value, _op, _id), do: :ok

  defp check_type!(value, op, id) do
    if not fits?(value, op) do
      refuse!(
        op,
        "returned #{Check.printed(value)} for row #{id}, which isn't #{spell_type(op)} - change the fn"
      )
    end
  end

  defp fill_row([stored_id | row_values], op) do
    id = Codec.decode(stored_id, :id)

    args =
      op.arg_columns
      |> Enum.zip(row_values)
      |> Enum.map(fn {{_column, type}, value} -> Codec.decode(value, type) end)

    case call!(op, id, args) do
      nil ->
        {id, nil, nil}

      result ->
        value = Value.normalize_constant(result, op.column_type)

        check_type!(value, op, id)
        check_bytes!(value, op, id)

        {id, value, Codec.encode(value, op.column_type)}
    end
  end

  defp fits?(value, %{column_type: :enum, rules: rules}) do
    is_atom(value) and value in Keyword.fetch!(rules, :values)
  end

  defp fits?(value, %{column_type: type}) do
    Resolver.fits_type?(value, type) and Resolver.storable?(value)
  end

  # The columns and the value of the key PostgreSQL's error detail names, which keeps this part
  # untranslated. Each is nil in the few translations leaving the key out.
  defp key_parts(detail) do
    case Regex.run(~r/\((.*?)\)=\((.*)\)/s, detail || "") do
      [_detail, columns, key] -> {columns, key}
      nil -> {nil, nil}
    end
  end

  # PostgreSQL names a reference's key in the stored spelling, a uuid, which a fn's ids don't take.
  defp id_key(key) do
    if Validator.attribute_value_valid?(key, :uuid), do: Entity.uuid_to_id(key), else: key
  end

  # The rows holding the key when its text is the value's, which a key over several columns or a
  # value the database spells its own way isn't.
  defp key_rows(_filled, nil), do: []

  defp key_rows(filled, key) do
    for {id, value, _encoded} <- filled, key_text(value) == key, do: id
  end

  defp key_text(%Date{} = value), do: Date.to_iso8601(value)

  defp key_text(value) when is_binary(value) or is_atom(value) or is_number(value) do
    to_string(value)
  end

  defp key_text(_value), do: nil

  defp quoted(name), do: Mapper.quote_identifier(name)

  # The id comes back under another name so that ORDER BY reads the uuid column, as in FillCheck,
  # and as its stored bytes, which the next page's cursor binds as they are.
  # sobelow_skip ["SQL.Query"]
  defp read_statement(op) do
    column = Mapper.quote_identifier(op.column)

    selected =
      Enum.map_join(op.arg_columns, ", ", fn {name, _type} -> ~s("$r".#{quoted(name)}) end)

    only_nulls = if op.nulls_only, do: ~s| AND "$r".#{column} IS NULL|, else: ""

    ~s|SELECT "$r"."id" AS "$after_id", #{selected} FROM #{table(op)} AS "$r" | <>
      ~s|WHERE ($1::uuid IS NULL OR "$r"."id" > $1::uuid)#{only_nulls} | <>
      ~s|ORDER BY "$r"."id" LIMIT $2 FOR UPDATE|
  end

  @spec refuse!(%{atom => any}, String.t()) :: no_return
  defp refuse!(op, message) do
    raise ~s|the backfill of column "#{op.column}" on table "#{op.table}" (line #{op.line}) | <>
            message
  end

  defp spell_type(%{column_type: :enum, rules: rules}) do
    "one of #{inspect(Keyword.fetch!(rules, :values))}"
  end

  defp spell_type(%{column_type: type, fill_target: nil}), do: "a value of type #{inspect(type)}"

  defp spell_type(%{fill_target: target}), do: "the id of a #{inspect(target)}"

  # The times the column's revision is made of. The function reads only the row, so they need no joins.
  defp stored_times(%{nulls_only: true}), do: []

  defp stored_times(%{times: {times, ""}}), do: times

  defp table(op), do: ~s("#{Mapper.data_schema()}".#{Mapper.quote_identifier(op.table)})

  defp walk_pages(op, read, write, page_size, after_id, count) do
    {:ok, %{rows: rows}} = Connection.query(read, [after_id, page_size])

    {filled, emptied} =
      rows
      |> Enum.map(&fill_row(&1, op))
      |> Enum.split_with(fn {_id, value, _encoded} -> value != nil end)

    write_page(op, write, filled)

    # The column holds NULL there already, so this stores only when that came to be.
    if stored_times(op) != [], do: write_page(op, write, emptied)

    new_count = count + length(filled)

    if length(rows) == page_size do
      [last_id | _values] = List.last(rows)

      walk_pages(op, read, write, page_size, last_id, new_count)
    else
      new_count
    end
  end

  # A key that can't be tied to one row's value names the page.
  defp where_repeated(filled, rows) do
    case rows do
      [] ->
        {first_id, _value, _encoded} = hd(filled)
        {last_id, _value, _encoded} = List.last(filled)

        "in the page of rows from #{first_id} to #{last_id}"

      ids ->
        named =
          ids
          |> Enum.take(@named_rows)
          |> Enum.join(", ")

        "on rows including #{named}"
    end
  end

  defp write_page(_op, _write, []), do: :ok

  defp write_page(op, write, filled) do
    ids = Enum.map(filled, &elem(&1, 0))
    stored_ids = Enum.map(ids, &Codec.encode(&1, :id))
    values = Enum.map(filled, &elem(&1, 2))

    case Connection.query(write, [stored_ids, values]) do
      {:ok, _result} ->
        if op.nulls_only, do: FillCheck.keep_filled_ids!(ids)

      {:error, %{postgres: %{code: :unique_violation} = error}} ->
        {columns, stored_key} = key_parts(error[:detail])
        key = if op.fill_target, do: id_key(stored_key), else: stored_key
        rows = if columns == op.column, do: key_rows(filled, key), else: []

        refuse!(
          op,
          "repeats the key #{inspect(key)} of a unique index, #{where_repeated(filled, rows)} - " <>
            "change the fn or the rows"
        )

      {:error, %{postgres: %{code: :foreign_key_violation} = error}} ->
        refuse!(op, missing_target(error[:detail], filled, op.fill_target))

      {:error, error} ->
        raise error
    end
  end

  # An enum goes through text, since the driver can't name a type made in this transaction.
  # sobelow_skip ["SQL.Query"]
  defp write_statement(%{column_type: :enum} = op) do
    type = ~s("#{Mapper.data_schema()}".#{quoted(op.column_sql_type)})

    write_statement(op, "text", ~s("$v".value::#{type}))
  end

  defp write_statement(op), do: write_statement(op, op.column_sql_type, ~s("$v".value))

  # sobelow_skip ["SQL.Query"]
  defp write_statement(op, array_type, value) do
    row = ~s("$r0")

    ~s|UPDATE #{table(op)} AS #{row} SET #{quoted(op.column)} = #{value}| <>
      SQL.set_revision_sql(row, op.column, stored_times(op)) <>
      ~s| FROM unnest($1::uuid[], $2::#{array_type}[]) AS "$v"(id, value) | <>
      ~s|WHERE #{row}."id" = "$v".id|
  end
end
