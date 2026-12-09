defmodule Hologram.Migration.Value.FillCheck do
  @moduledoc false

  # Checks the values a computed fill wrote against its member's rules, those it declares and the
  # 1 character a string needs by default. Done in Elixir, over the rows, because a format is a
  # Regex and a length counts code points as the validator does, and a value the validator refuses
  # in a write mustn't arrive through a migration.

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.Entity
  alias Hologram.Entity.Validator
  alias Hologram.Migration.Value.Check
  alias Hologram.Migration.Value.SQL

  @page_size 1000

  @rule_keys [:format, :in, :length, :max, :max_length, :min, :min_length]

  # The rows a fill of NULLs writes or a create backfill makes, kept apart since once it has run
  # nothing else tells them from the rows that already held a value. Named in pg_temp, since a
  # search path listing pg_temp after another schema would let a table of that name there take the
  # writes, the read and the drop.
  @filled_ids ~s(pg_temp."$fill_ids")

  @doc """
  Validates that no row holding NULL in the given `fill_column` op's column would take a value over
  the byte bound of its unique indexes, and returns :ok. Asked before the fill, since the index
  would fail in PostgreSQL before any value could be read back.

  Raises naming the bound and how many rows break it.
  """
  @spec check_bytes!(%{atom => any}) :: :ok
  def check_bytes!(%{max_bytes: max_bytes, type: :string} = op) when is_integer(max_bytes) do
    {fragment, joins, params} = op.sql
    column = Mapper.quote_identifier(op.column)

    statement =
      ~s|SELECT COUNT(*) FROM #{table(op)} AS "$r0" #{joins} WHERE "$r0".#{column} IS NULL | <>
        ~s|AND octet_length(#{fragment}) > $#{length(params) + 1}|

    {:ok, %{rows: [[count]]}} = Connection.query(statement, Enum.concat(params, [max_bytes]))

    if count > 0, do: raise_broken!(op, %{{:max_bytes, max_bytes} => count})

    :ok
  end

  def check_bytes!(_op), do: :ok

  @doc """
  Validates the values the given `fill_column` op, or column of a `create_rows` op, left in its
  column, in pages of the given size, and returns :ok. One with `nulls_only: true` has only the
  rows whose ids are kept read. The options are `:page_size` and `:on_page`, a function each page's
  rows go to as [id, value] lists. With no function, a member with no rule and no byte bound isn't
  read back. A string member always has one, since it needs at least 1 character by default.

  Raises naming each broken rule and how many rows break it.
  """
  @spec check!(%{atom => any}, keyword) :: :ok
  def check!(op, opts \\ []) do
    page_size = Keyword.get(opts, :page_size, @page_size)
    on_page = Keyword.get(opts, :on_page)
    rules = Validator.effective_opts(op.type, Keyword.take(op.rules, @rule_keys))
    bounded_op = %{op | max_bytes: string_bound(op)}

    if rules != [] or not is_nil(bounded_op.max_bytes) or not is_nil(on_page) do
      runnable = Check.runnable_opts(rules)
      broken = walk_pages(bounded_op, runnable, statement(op), page_size, nil, %{}, on_page)

      if broken != %{}, do: raise_broken!(op, broken)
    end

    :ok
  end

  @doc """
  Creates the temporary table the ids of the rows check!/2 reads back with `nulls_only` are kept
  in, for the current transaction at most, and returns :ok.

  Raises naming the grant when the role may not create temporary tables.
  """
  @spec create_filled_ids!() :: :ok
  def create_filled_ids! do
    create_temp_table!(
      ~s|CREATE TEMP TABLE #{@filled_ids} (id uuid PRIMARY KEY) ON COMMIT DROP|,
      "a backfill filling the rows holding nil"
    )
  end

  @doc """
  Creates a temporary table with the given statement, and returns :ok.

  Raises naming the grant when the role may not create temporary tables, after the given words for
  what needs one.
  """
  @spec create_temp_table!(String.t(), String.t()) :: :ok
  def create_temp_table!(statement, needed_by) do
    case Connection.query(statement) do
      {:ok, _result} ->
        :ok

      {:error, %{postgres: %{code: :insufficient_privilege}}} ->
        raise "#{needed_by} needs a temporary table, which this database " <>
                "role may not create - run GRANT TEMPORARY ON DATABASE <database> TO <role>"

      {:error, error} ->
        raise error
    end
  end

  @doc """
  Drops the ids kept, so another op of the same file can keep its own.
  """
  @spec drop_filled_ids!() :: :ok
  def drop_filled_ids! do
    {:ok, _result} = Connection.query(~s|DROP TABLE #{@filled_ids}|)

    :ok
  end

  @doc """
  Fills every row of the given `fill_column` op's column with its expression, storing the newest of the
  op's times as the column's revision, and returns :ok.
  """
  @spec fill!(%{atom => any}) :: :ok
  def fill!(op) do
    {_fragment, _joins, params} = op.sql

    query_fill!(op, SQL.fill_statement(op.table, op.column, op.sql, times: op.times), params)
  end

  @doc """
  Fills the rows holding NULL in the given `fill_column` op's column with its expression, keeping
  their ids until drop_filled_ids!/0, for the current transaction at most. One statement does both,
  since nothing tells a filled row from the others afterwards. It isn't paged, since a term reading
  the filled column through a self-reference would see earlier pages.

  Raises naming the grant when the role may not create temporary tables.
  """
  @spec fill_nulls!(%{atom => any}) :: :ok
  # sobelow_skip ["SQL.Query"]
  def fill_nulls!(op) do
    {_fragment, _joins, params} = op.sql

    create_filled_ids!()

    # The column keeps its revision. With that of what the nil is filled from, an older edit of the
    # column's own field would lose to it, though nobody changed that field since.
    update = SQL.fill_statement(op.table, op.column, op.sql, nulls_only: true, returning: true)

    statement =
      ~s|WITH "$filled" AS (#{update}) INSERT INTO #{@filled_ids} SELECT "id" FROM "$filled"|

    query_fill!(op, statement, params)
  end

  @doc """
  Keeps the given ids among the rows check!/2 reads back, and returns :ok.
  """
  @spec keep_filled_ids!(list(String.t())) :: :ok
  def keep_filled_ids!(ids) do
    {:ok, _result} =
      Connection.query(
        ~s|INSERT INTO #{@filled_ids} SELECT unnest($1::uuid[])|,
        [Enum.map(ids, &Codec.encode(&1, :id))]
      )

    :ok
  end

  @doc """
  Keeps the ids the given query gives among the rows check!/2 reads back, and returns :ok.
  """
  @spec keep_filled_ids_of!(String.t()) :: :ok
  # sobelow_skip ["SQL.Query"]
  def keep_filled_ids_of!(query) do
    {:ok, _result} = Connection.query("INSERT INTO #{@filled_ids} #{query}")

    :ok
  end

  @doc """
  Runs the given statement writing or validating the given op's filled column, and returns :ok.

  Raises naming the id and the type when a filled to-one holds an id no row of its target has.
  """
  @spec query_fill!(%{atom => any}, String.t(), list) :: :ok
  def query_fill!(op, statement, params \\ []) do
    case Connection.query(statement, params) do
      {:ok, _result} -> :ok
      {:error, %{postgres: %{code: :foreign_key_violation} = error}} -> raise_missing!(op, error)
      {:error, error} -> raise error
    end
  end

  @doc """
  Raises naming each of the given rules the given op's fill breaks and how many rows break it.
  """
  @spec raise_broken!(%{atom => any}, %{any => pos_integer}) :: no_return
  def raise_broken!(op, broken) do
    rules =
      broken
      |> Enum.map(fn {reason, count} ->
        "#{Check.requirement_description(reason)} (#{pluralize_rows(count)})"
      end)
      |> Enum.sort()
      |> Enum.join(", ")

    hint =
      Enum.map_join(broken, fn {reason, _count} ->
        Validator.default_min_length_hint(reason, op.rules)
      end)

    raise ~s(the backfill of column "#{op.column}" on table "#{op.table}" writes values ) <>
            "breaking the attribute's rules: #{rules}#{hint} - change the expression or the rule"
  end

  defp byte_reasons(value, max_bytes)
       when is_binary(value) and is_integer(max_bytes) and byte_size(value) > max_bytes do
    [{:max_bytes, max_bytes}]
  end

  defp byte_reasons(_value, _max_bytes), do: []

  defp count_row(_row_value, %{max_bytes: nil}, [], broken), do: broken

  defp count_row(row_value, op, opts, broken) do
    value = Codec.decode(row_value, op.type)

    rule_reasons =
      for {_name, reason} <- Validator.value_errors(op.member, value, op.type, opts),
          do: reason

    Enum.reduce(rule_reasons ++ byte_reasons(value, op.max_bytes), broken, fn reason, counts ->
      Map.update(counts, reason, 1, &(&1 + 1))
    end)
  end

  defp pluralize_rows(1), do: "1 row"

  defp pluralize_rows(count), do: "#{count} rows"

  @spec raise_missing!(%{atom => any}, %{atom => any}) :: no_return
  defp raise_missing!(op, error) do
    id =
      case Regex.run(~r/\)=\(([^)]+)\)/, error[:detail] || "") do
        [_detail, id] ->
          if Validator.attribute_value_valid?(id, :uuid), do: Entity.uuid_to_id(id), else: id

        nil ->
          "an id"
      end

    raise ~s(the backfill of column "#{op.column}" on table "#{op.table}" writes #{id}, which ) <>
            "no #{inspect(op.fill_target)} holds - change the backfill or add that row"
  end

  # The id comes back under another name so that ORDER BY reads the uuid column, through its
  # index and in the order the cursor compares, rather than sorting the text.
  # sobelow_skip ["SQL.Query"]
  defp statement(%{nulls_only: true} = op) do
    column = Mapper.quote_identifier(op.column)

    ~s|SELECT "$f"."id"::text AS "$after_id", "$t".#{column} | <>
      ~s|FROM #{@filled_ids} AS "$f" JOIN #{table(op)} AS "$t" ON "$t"."id" = "$f"."id" | <>
      ~s|WHERE "$t".#{column} IS NOT NULL AND ($1::text IS NULL OR "$f"."id" > $1::text::uuid) | <>
      ~s|ORDER BY "$f"."id" LIMIT $2|
  end

  # sobelow_skip ["SQL.Query"]
  defp statement(op) do
    column = Mapper.quote_identifier(op.column)

    ~s|SELECT "id"::text AS "$after_id", #{column} FROM #{table(op)} | <>
      ~s|WHERE #{column} IS NOT NULL AND ($1::text IS NULL OR "id" > $1::text::uuid) | <>
      ~s|ORDER BY "id" LIMIT $2|
  end

  # A later op can turn the member into a unique string, which bounds it at the file's end. Until
  # then it holds another type, whose text always fits the index.
  defp string_bound(%{max_bytes: max_bytes, type: :string}), do: max_bytes

  defp string_bound(_op), do: nil

  defp table(op), do: ~s("#{Mapper.data_schema()}".#{Mapper.quote_identifier(op.table)})

  defp walk_pages(op, opts, statement, page_size, after_id, broken, on_page) do
    {:ok, %{rows: rows}} = Connection.query(statement, [after_id, page_size])

    if on_page, do: on_page.(rows)

    counted =
      Enum.reduce(rows, broken, fn [_id, value], counts ->
        count_row(value, op, opts, counts)
      end)

    if length(rows) == page_size do
      [last_id, _value] = List.last(rows)

      walk_pages(op, opts, statement, page_size, last_id, counted, on_page)
    else
      counted
    end
  end
end
