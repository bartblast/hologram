defmodule Hologram.DB.Preflight do
  @moduledoc false

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.DDL
  alias Hologram.DB.Introspection
  alias Hologram.DB.Mapper
  alias Hologram.Entity.Validator
  alias Hologram.Migration.Value.SQL

  @typedoc "A write to a table's rows, as the checks of the indexes it goes through take it."
  @type change ::
          {:rewrite, [String.t()]}
          | :update
          | {:fill, String.t()}
          | {:link, String.t(), {String.t(), list}}
          | {:insert, %{atom => any}, {String.t(), list}}

  @doc """
  Validates that the existing rows can follow the given op, against the database as it
  stands now, the way run!/3 does for a list of ops.

  A migration file checks each op right before applying it, so the check sees the names
  and the schema the file's earlier ops left - a rename included. A refusal still comes
  before the refused op's own DDL, and the file's transaction takes back the ops before
  it. The trade is that the check runs under the file's locks, after the earlier ops' work -
  which a file that applies pays anyway.

  A column counts as filled only when the op carries its fill - the renderer stamps a
  declared default where the op sits, as :backfill on an add and :fill on a tightening. A
  required add nothing fills carries :unfilled instead. It and a tightening's :tightening say
  what the member can take, which decides the ways out the refusal offers. A lookup in the
  mapping the file leaves would find the column under the name of whatever holds it at the
  end of the file: nothing, after a rename, or another column that took the name over, and
  the check would pass a fill the migrator never runs. Whether a tightening's fill makes rows
  repeat a unique key is asked when the fill runs (see check_fill!/1).

  The schema is read only for an op the checks can refuse, so checking a rename, a plain
  index or a safe cast costs no catalog reads.

  An op the renderer marks with :retarget is where a relationship's change of target first
  makes the new target's foreign key guard the ids the rows hold: the re-added key, or a
  widening's move of the ids into its join table. A relationship keeps its ids when it changes
  its target, so each one has to be an id of the new target, and the op is refused naming how
  many aren't. Counted against the tables as they stand right before the op, so the renames,
  creates and deletes the file made above it are seen. The mark carries the file's path, which
  the migrator puts in, and the op's line.

  An enum rebuild the renderer marks with :renamed_role_of renames an entity type's role to a label
  the role grant store can already hold. An older `delete_role` left the role's grants behind,
  so a user can hold both labels on one entity, and the rename is refused naming the leftover
  grants. They are named by the labels they hold right before the op, which are the ones the
  database holds once the refusal takes the file back, unless a rename above it in the file moved
  grants to other labels. The renderer marks an op below any such rename with :grants_relabeled
  too, and the refusal then says the rows may go by earlier names, since deleting by the ones it
  gives could take live grants.
  """
  @spec check!(%{atom => any}) :: :ok
  def check!(%{retarget: retarget} = op) do
    count = count_result(missing_id_count_statement(op.table, op.column, retarget.references))

    if count > 0 do
      raise retarget_message(retarget, op.op, count)
    end

    :ok
  end

  def check!(op) do
    if refusable?(op) do
      check_op!(op, Introspection.schema(), %{})
    end

    :ok
  end

  @doc """
  Validates that the given alter_column op's type change makes no rows repeat a key of a
  unique index standing over its column at this moment.

  Returns :ok, or raises naming the column, the key and how many keys would repeat. Two values
  can convert to one, as the texts '1' and '01' do to int8, and under a unique index the
  change itself would then fail. Asked right before the change applies, against the indexes
  standing then: the mapping a run converges to names them as it ends, and a migration file
  can rename or drop them on the way. An index the run builds later is not standing yet, and
  is asked about when it is built. The query converts the rows as the change does, so a row
  the change cannot take fails it as it would fail the change - the rows check of check!/1
  and run!/3 counts those rows first.

  An index introspection marks as not plain is hand-made, and is skipped: its key may be an
  expression or cover part of the table, which this count cannot follow. The drift and alien
  checks report it, but only on a run that gets past this change: until then the change
  itself fails on the index, in PostgreSQL's words.
  """
  @spec check_cast!(%{atom => any}) :: :ok
  def check_cast!(%{before: %{type: type}, after: %{type: type}}), do: :ok

  def check_cast!(op) do
    op.table
    |> standing_unique_indexes_over(op.column)
    |> Enum.each(fn index ->
      statement =
        DDL.cast_duplicate_check_statement(
          op.table,
          index.columns,
          op.column,
          duplicate_check_type(op),
          DDL.not_null_columns(index)
        )

      raise_cast_duplicate_keys!(op, index.columns, count_result(statement))
    end)
  end

  # A move between two enum types converts label to label, so it makes no key repeat, but the
  # rewrite rebuilds an invalid unique index over rows that already repeat its key. PostgreSQL has
  # no cast between two enum types, so the rows are grouped by their labels as text.
  defp duplicate_check_type(%{values: _values}), do: "text"

  defp duplicate_check_type(op), do: op.after.type

  @doc """
  Validates that filling the NULLs of the given table's column with the given encoded value
  makes no rows repeat a key of a unique index the mapping gives the table.

  Returns :ok, or raises naming the column, the key and how many keys would repeat. A column
  made required takes its default in the rows that hold NULL, and the default can repeat a key
  the NULL didn't - under an index that already stands the fill itself would fail, so this asks
  before it. Only the keys the fill would make repeat are counted: rows that repeat
  a key without it are the index build's to refuse.
  """
  @spec check_fill!(%{module => %{atom => any}}, String.t(), String.t(), any) :: :ok
  def check_fill!(mapping, table, column_name, encoded_value) do
    mapping
    |> unique_indexes(table)
    |> Enum.filter(&(column_name in &1.columns))
    |> check_filled_keys!(table, column_name, encoded_value, :default)
  end

  @doc """
  Validates that the rows the given create_rows op makes repeat no key of a unique index standing
  over its target's table at this moment, neither among themselves nor with the rows there. The
  rows come as a query giving them and the parameters it binds. The indexes are read from the
  catalog and skipped as check_fill!/1 does.

  Returns :ok, or raises naming both tables, the key and how many keys would repeat.
  """
  @spec check_created_keys!(%{atom => any}, {String.t(), list}) :: :ok
  def check_created_keys!(%{entry: %{table: table}} = op, rows) do
    table
    |> standing_unique_indexes(not_ready_invalid_indexes())
    |> Enum.filter(&created_key?(op, &1))
    |> Enum.each(fn index ->
      raise_created_duplicate_keys!(op, index.columns, count_created_repeats(op, rows, index))
    end)
  end

  @doc """
  Validates that the role grants a :rederive_grant_ids op gives new ids - the ones holding its
  new label - repeat no grant's four identity columns.

  Returns :ok, or raises naming the store, the label this rename moves the grants from and to,
  and how many keys repeat. The label it moves them from is the one the database holds once the
  refusal takes the file back, unless an earlier rename in the same file moved them to it. Two
  grants repeating one key derive one id, and the primary key refuses the second whatever state
  the store's unique index is in, so the rows are counted rather than the index asked about.
  They can repeat only where that index was missing or unbuilt while they were written.
  """
  @spec check_grant_repeats!(%{atom => any}) :: :ok
  def check_grant_repeats!(op) do
    statement = DDL.grant_repeat_check_statement(op.table, op.column)

    {:ok, %{rows: [[count]]}} = Connection.query(statement, [op.value])

    if count > 0 do
      columns = Enum.map_join(RoleGrant.identity_columns(), ", ", &~s("#{&1}"))

      raise ~s{found #{count} duplicate #{pluralize_keys(count)} in "#{op.table}" over } <>
              ~s{(#{columns}) among the grants a rename moves from "#{op.from}" to } <>
              ~s{"#{op.value}" in "#{op.column}" - a renamed grant takes the id these columns } <>
              "derive, so the repeats would share one - delete all but one grant of each " <>
              "repeated key"
    end

    :ok
  end

  @doc """
  Validates the same for a migration's tightening that carries its fill, against the unique
  indexes standing over its column at this moment.

  The mapping the file leaves names the indexes as the file ends, and a rename later in the
  file has not happened yet where the fill runs, so the catalog is read instead - as
  check_cast!/1 does, and skipping the hand-made indexes it skips. An invalid index that
  takes no writes is skipped too: the fill doesn't go through it, and whoever builds it
  later counts the keys then.

  A tightening's default is refused here rather than when the file renders, since it's only written
  when a row holds NULL: one its enum doesn't hold yet, and one longer than a key holding it can
  carry. A key the file drops further down bounds no declared default, yet stands where the fill
  writes it.
  """
  @spec check_fill!(%{atom => any}) :: :ok
  def check_fill!(%{default_held: false} = op) do
    raise unheld_default_message(op.table, op.column, op.fill, :tighten)
  end

  def check_fill!(op) do
    fill = if op[:fill_source] == :backfill, do: {:backfill, filled_member(op)}, else: :default

    indexes = standing_unique_indexes_over(op.table, op.column, not_ready_invalid_indexes())

    if fill == :default, do: check_default_bytes!(op, indexes)

    check_filled_keys!(indexes, op.table, op.column, op.fill, fill)
  end

  @doc """
  Validates that filling the NULLs of the given fill_column op's column with its expression makes
  no rows repeat a key of a unique index standing over the column at this moment, as check_fill!/1
  does for one value. Each filled row can take its own value, so the keys are counted with the
  column read as the expression wherever it holds NULL.

  Returns :ok, or raises naming the column, the key and how many keys would repeat.
  """
  @spec check_computed_fill!(%{atom => any}) :: :ok
  def check_computed_fill!(op) do
    {fragment, joins, params} = op.sql

    op.table
    |> standing_unique_indexes_over(op.column, not_ready_invalid_indexes())
    |> Enum.each(fn index ->
      statement =
        SQL.filled_repeat_statement(
          op.table,
          index.columns,
          op.column,
          DDL.not_null_columns(index),
          fragment,
          joins
        )

      {:ok, %{rows: [[count]]}} = Connection.query(statement, params)

      raise_filled_duplicate_keys!(
        op.table,
        op.column,
        index.columns,
        count,
        {:backfill, filled_member(op)}
      )
    end)
  end

  @doc """
  Validates that no invalid unique index on the given table that the given change goes
  through meets rows repeating its key, except the ones the given function lets go.

  Returns the names of the indexes it let go, for the caller to drop before the change, or
  raises naming the table, the index's columns and how many keys repeat. The boot leaves
  such an index when its build before the pending files fails on those rows, which a running
  node can write while the index is missing, and so does a node writing them while a file's
  index builds after its commit. A valid unique index holds no repeated key, so only the
  invalid ones are counted, and the schema is read only when there are any.

  The function is asked about each index whose key repeats, with its name and whether the
  index covers a column the change converts, fills or writes in a new row - a column whose
  values the change itself could make repeat a key. The migrator lets go an index that a
  later pending op removes, unless the pending files also give the table a unique index and
  change keys the index would have been asked about.

  A `{:rewrite, columns}` - a type change of those columns - rebuilds every index on its
  table, invalid ones included, and rebuilding a unique one fails on rows that repeat its key.
  The one it passes over is a dead index, which a concurrent drop that stopped partway
  leaves, unless the index covers a converted column: the type change then builds it again
  from its definition. An :update - a fill of every row - puts the rows it writes back into
  every index that takes writes, which an invalid one does when its build failed in its last
  phase, over a repeat written while it ran: putting back a row with the repeated key fails.
  One that takes no writes, as a build failing in its first phase leaves, is passed over. A
  `{:fill, column}` writes only the rows where the column is NULL, so only a repeated key one
  of those rows holds counts. In an index over the column that keeps nulls distinct those
  rows hold no key yet, and the one they take is check_fill!/1's to ask about. A
  `{:link, column, source_ids}` - a create_rows op writing the link of the rows whose ids the
  query gives, with the parameters it binds - writes those rows alone, so only a repeated key one
  of them holds counts. An `{:insert, op, rows}` - the rows of a create_rows op, as
  check_created_keys!/2 takes them - writes no row that stands, so only a repeated key a new row
  holds counts, and the refusal is that check's.

  An index introspection marks as not plain is hand-made, and is skipped, as check_cast!/1
  skips it.
  """
  @spec check_invalid_unique_indexes!(String.t(), change, (String.t(), boolean -> boolean)) ::
          [String.t()]
  def check_invalid_unique_indexes!(table, change, removable?) do
    invalid = invalid_indexes()

    if map_size(invalid) > 0 do
      Introspection.schema().tables[table].indexes
      |> Enum.sort_by(fn {name, _index} -> name end)
      |> Enum.filter(fn {name, index} ->
        Map.has_key?(invalid, name) and index.unique and not Map.has_key?(index, :non_plain) and
          goes_through?(change, invalid[name], index.columns)
      end)
      |> Enum.flat_map(&let_go_or_raise!(&1, table, change, removable?))
    else
      []
    end
  end

  @doc """
  Returns whether the given change writes the key of a unique index over the given columns: fills
  or converts one of them, or creates rows. Only such a change can make the index's keys repeat.
  """
  @spec writes_key?(change, [String.t()]) :: boolean
  def writes_key?(change, index_columns), do: covers?(change, index_columns)

  @doc """
  Validates that the rows the given unique index op's table holds at this moment repeat no key
  of the index.

  Returns :ok, or raises naming the table, its columns and how many keys repeat. The check run!/3
  makes before any DDL sees the rows as they stood then, so a run that adds a column filled
  with its default asks again here, with every column of the index in place. The boot's index
  repair asks too, before it builds an index and after a build fails, since running nodes can
  write rows that repeat a key while the index is missing.
  """
  @spec check_unique_index!(%{atom => any}) :: :ok
  def check_unique_index!(op) do
    raise_duplicate_keys!(op, duplicate_key_count(op))
  end

  @doc """
  Returns how many keys of the given unique index op the rows its table holds at this moment
  repeat - the count check_unique_index!/1 refuses on, for a caller that decides for itself.
  """
  @spec duplicate_key_count(%{atom => any}) :: non_neg_integer
  def duplicate_key_count(op) do
    op.table
    |> DDL.duplicate_check_statement(op.columns, DDL.not_null_columns(op))
    |> count_result()
  end

  @doc """
  Returns the encoded fill value for the given table's column, or :none when the column
  declares no default.

  A required column arriving on a populated table takes its declared default: the value
  fills the existing rows before the column tightens, so the DDL never carries values.
  """
  @spec fill_value(%{module => %{atom => any}}, String.t(), String.t()) ::
          {:ok, any} | :none
  def fill_value(mapping, table, column_name) do
    entity_mapping = entity_mapping(mapping, table)

    column = entity_mapping && Enum.find(entity_mapping.columns, &(&1.name == column_name))

    case column do
      %{default: nil} -> :none
      %{default: default, type: type} -> {:ok, Codec.encode(default, type)}
      nil -> :none
    end
  end

  @doc """
  Validates that the existing rows can follow the given change ops, against the given
  introspected schema and mapping.

  Returns :ok, or raises naming the obstacle and the ways out - the transformations rows
  cannot follow fail before the DDL that would apply them runs, so PostgreSQL never
  arbitrates: an error surfacing from an apply is by definition a Hologram bug.

  A check against a table the ops create, or a unique index over a column they add, answers
  zero without a query: the table holds no rows yet, and the column is not there to ask
  about. A reconciliation that fills columns asks about its unique indexes again: before it
  fills the NULLs of a column that stands (see check_fill!/4), and right before it builds an
  index (see check_unique_index!/1). A migration asks before its fill (see check_fill!/1),
  and checks its tail's index builds with this function after the file's ops, the added
  columns filled.

  A type change asks once more right before it applies, about the unique indexes standing
  over its column then (see check_cast!/1), and before that about the invalid unique indexes
  on its table, which the change rebuilds (see check_invalid_unique_indexes!/3). A fill and
  a create backfill ask the same about the invalid unique indexes that still take writes.

  An enum rebuild's removed values exclude the ones an unscoped remap carries: those rows
  follow the value to its new label rather than losing it. A column moving between two enum
  types is refused when its rows hold a value the op's :values lack.
  """
  @spec run!(list(%{atom => any}), %{atom => any}, %{module => %{atom => any}}) :: :ok
  def run!(ops, actual, mapping) do
    Enum.each(ops, &check_op!(&1, actual, mapping))
  end

  @doc """
  Returns the refusal of a default its enum doesn't hold yet where the given column fills, by the
  op filling it: a tightening, or an add. An added column's type is new, so the value comes from
  an addition or a rename further down the same file, and moving the add to the next file would
  leave that op naming an attribute not there yet.
  """
  @spec unheld_default_message(String.t(), String.t(), any, :add | :tighten) :: String.t()
  def unheld_default_message(table, column, value, filled_by) do
    ~s(the default #{inspect(value)} of column "#{column}" on table "#{table}" is an enum value ) <>
      "its type doesn't hold yet when the column fills - #{unheld_default_remedy(filled_by)}"
  end

  # A migration's add nothing fills is one its chunk makes required, so it takes a backfill on the
  # op doing that, though not beside a type change. The renderer stamps what its member can take,
  # since a migration checks without a mapping. Schema reconciliation reads the member from the
  # mapping it converges to, and has no op to add a backfill to.
  defp add_ways_out(%{unfilled: %{type_stated: true} = unfilled}, _mapping) do
    "change the type in an op of its own, then add backfill: " <>
      "#{backfill_spelling(unfilled)} to the op making it required, " <>
      cleared_ways_out(unfilled, "keep")
  end

  defp add_ways_out(%{unfilled: unfilled}, _mapping) do
    "add backfill: #{backfill_spelling(unfilled)} to the op making it required, " <>
      cleared_ways_out(unfilled, "keep")
  end

  defp add_ways_out(op, mapping) do
    mapping
    |> mapped_member(op.table, op.column)
    |> cleared_ways_out("make")
  end

  defp backfill_spelling(%{kind: :attribute}), do: "<value or expression>"

  defp backfill_spelling(%{kind: :relationship}), do: "<entity or id>"

  defp check_op!(%{op: :add_column} = op, actual, mapping) do
    # An op carrying its own backfill needs no declared default - a migration states what
    # the rows that predate the column receive.
    filled? =
      Map.has_key?(op, :backfill) or
        match?({:ok, _value}, fill_value(mapping, op.table, op.column))

    checked? = not op.definition.null and not filled?

    count =
      if checked?,
        do: count_existing(actual, op.table, DDL.rows_check_statement(op.table)),
        else: 0

    if count > 0 do
      raise ~s(cannot add required column "#{op.column}" to table "#{op.table}" - ) <>
              "#{count} existing #{pluralize_rows(count)} would have no value - " <>
              add_ways_out(op, mapping)
    end
  end

  defp check_op!(%{op: :alter_column} = op, actual, mapping) do
    check_type_change!(op, actual)
    check_null_tightening!(op, actual, mapping)
  end

  # An index over a column the run adds is not asked about here: the column is not there to
  # query. A unique attribute declares no default, so its column arrives NULL in every row, and
  # NULL is never a duplicate key on its index, which keeps nulls distinct. A key declared with
  # unique compares nulls as values, though, and may name a column that arrives NULL or filled
  # with its default, so its rows can repeat it - a run asks again right before it builds the
  # index, with the added columns there and filled (see check_unique_index!/1). A run filling
  # the NULLs of a column that stands asks before that fill (see check_fill!/4).
  defp check_op!(%{op: :create_index, unique: true} = op, actual, _mapping) do
    statement = DDL.duplicate_check_statement(op.table, op.columns, DDL.not_null_columns(op))

    raise_duplicate_keys!(op, count_existing(actual, op.table, op.columns, statement))
  end

  # An enum type absent from the schema has no values to lose. A migration file checks
  # against the schema its earlier ops left, so a type an earlier chunk of the file created
  # is there with the values it was created with, and only its rows are counted. Schema
  # reconciliation checks a whole diff against one read, where a type the diff creates is
  # absent.
  defp check_op!(%{op: :rebuild_enum_type} = op, actual, _mapping) do
    existing_values = Map.get(actual.enum_types, op.enum_type, [])
    removed_values = (existing_values -- op.values) -- carried_values(op)

    if removed_values != [] do
      Enum.each(op.columns, fn {table, column} ->
        check_removed_enum_values!(actual, table, column, removed_values)
      end)
    end

    if Map.has_key?(op, :renamed_role_of), do: check_grant_clashes!(op)
  end

  defp check_op!(_op, _actual, _mapping), do: :ok

  # The ops a check_op!/3 clause above can refuse - kept next to those clauses so the two
  # cannot drift. An add carrying its backfill, a tightening carrying its fill, a plain
  # index and a safe cast never are; the keys a fill or a cast could make repeat are asked
  # about as it applies (check_fill!/1, check_cast!/1), and the rows a create backfill makes
  # are too (check_created_keys!/2). A migration's in-transaction unique index mostly sits on a
  # table the file creates and no op above has made rows in, where its clause counts no row, but
  # one replacing a key whose columns the file writes builds on a standing table at the end of the
  # transaction, and its clause counts the rows those writes left.
  defp refusable?(%{op: :add_column} = op) do
    not op.definition.null and not Map.has_key?(op, :backfill)
  end

  defp refusable?(%{op: :alter_column} = op) do
    DDL.cast_class(op.before.type, op.after.type) != :safe or
      (op.before.null and not op.after.null and not Map.has_key?(op, :fill) and
         not Map.has_key?(op, :filled))
  end

  defp refusable?(%{op: :create_index, unique: true}), do: true

  defp refusable?(%{op: :rebuild_enum_type}), do: true

  defp refusable?(_op), do: false

  defp check_filled_keys!(indexes, table, column_name, encoded_value, fill) do
    Enum.each(indexes, fn index ->
      statement =
        DDL.filled_duplicate_check_statement(
          table,
          index.columns,
          column_name,
          DDL.not_null_columns(index)
        )

      {:ok, %{rows: [[count]]}} = Connection.query(statement, [encoded_value])

      raise_filled_duplicate_keys!(table, column_name, index.columns, count, fill)
    end)
  end

  defp check_cast_rows!(op, actual) do
    statement = DDL.cast_check_statement(op.table, op.column, op.before.type, op.after.type)
    count = count_existing(actual, op.table, statement)

    if count > 0 do
      raise ~s(#{count} #{pluralize_rows(count)} in "#{op.table}"."#{op.column}" ) <>
              "cannot convert from #{op.before.type} to #{op.after.type} - " <>
              "fix the data or remove the attribute and re-add it with the new type"
    end
  end

  # A value the rebuild carries to a new label is not a value it removes: the rows holding it
  # follow it through the remap, so counting them would refuse the very rename doing the
  # carrying. Only an UNSCOPED entry says that of every row - a scoped one carries the rows of
  # one entity type and leaves the rest, which is a removal for those.
  defp carried_values(op) do
    op
    |> Map.get(:remap, [])
    |> Enum.filter(&(&1.scope == nil))
    |> Enum.map(& &1.from)
  end

  # A key's types are read from the catalog like the key, all but text and uuid taking 8 bytes.
  defp check_default_bytes!(%{fill: value} = op, indexes) when is_binary(value) do
    columns = Introspection.schema().tables[op.table].columns

    if columns[op.column].type == "text" do
      Enum.each(indexes, &check_key_bytes!(op, &1.columns, columns))
    end
  end

  defp check_default_bytes!(_op, _indexes), do: :ok

  defp check_grant_clashes!(op) do
    %{
      columns: [{table, column}],
      remap: [%{from: from, to: to, scope: scope}],
      renamed_role_of: {entity_type_column, entity_type}
    } = op

    statement = DDL.grant_clash_check_statement(table, column, entity_type_column)

    scoped_entity_type =
      case scope do
        {^entity_type_column, scoped_entity_type} -> scoped_entity_type
        nil -> nil
      end

    {:ok, %{rows: clashes}} = Connection.query(statement, [from, to, scoped_entity_type])

    if clashes != [] do
      leftovers = Enum.map_join(clashes, ", ", &leftover_grants(&1, op))

      raise ~s(cannot rename role "#{from}" of #{entity_type} to "#{to}" - it would give a user ) <>
              "the same role twice on one entity - grants left over from deleted roles are in " <>
              ~s(the way in "#{table}": #{leftovers} - #{grant_clash_way_out(op)})
    end
  end

  defp check_key_bytes!(op, key_columns, columns) do
    max_bytes =
      key_columns
      |> Enum.map(&key_type(columns[&1].type))
      |> Validator.key_string_max_bytes()

    if byte_size(op.fill) > max_bytes, do: raise_long_default!(op, key_columns, max_bytes)
  end

  defp check_null_tightening!(op, actual, mapping) do
    # A migration's tightening carries its fill, stamped by the renderer, or is marked filled when
    # a computed fill counted its NULLs already or a create backfill gave every row a value under
    # the file's lock; schema reconciliation's is looked up in the mapping.
    fillable? =
      op.before.type == op.after.type and
        (Map.has_key?(op, :fill) or Map.has_key?(op, :filled) or
           match?({:ok, _value}, fill_value(mapping, op.table, op.column)))

    checked? = op.before.null and not op.after.null and not fillable?
    statement = DDL.null_check_statement(op.table, op.column)
    count = if checked?, do: count_existing(actual, op.table, statement), else: 0

    if count > 0 do
      raise ~s(cannot make column "#{op.column}" on table "#{op.table}" required - ) <>
              "found #{count} #{pluralize_rows(count)} with NULL - #{null_ways_out(op, mapping)}"
    end
  end

  defp check_removed_enum_values!(actual, table, column, removed_values) do
    statement = DDL.enum_values_check_statement(table, column, removed_values)
    count = count_existing(actual, table, statement)

    if count > 0 do
      values = Enum.map_join(removed_values, ", ", &"'#{&1}'")

      raise ~s(found #{count} #{pluralize_rows(count)} in "#{table}"."#{column}" ) <>
              "holding removed enum #{pluralize_values(removed_values)} #{values} - " <>
              "update the rows or re-add the #{pluralize_values(removed_values)}"
    end
  end

  # A move between two enum types takes the rows whose labels the target type holds. The target
  # values come from the op, since schema reconciliation checks against a read where a type the
  # diff creates is absent.
  defp check_enum_move!(op, actual) do
    missing_values = Map.get(actual.enum_types, op.before.type, []) -- op.values

    if missing_values != [] do
      check_removed_enum_values!(actual, op.table, op.column, missing_values)
    end
  end

  defp check_type_change!(%{values: _values} = op, actual), do: check_enum_move!(op, actual)

  defp check_type_change!(op, actual) do
    if op.before.type != op.after.type do
      case DDL.cast_class(op.before.type, op.after.type) do
        :safe ->
          :ok

        :data_dependent ->
          check_cast_rows!(op, actual)

        :unsupported ->
          raise ~s(changing column "#{op.column}" on table "#{op.table}" ) <>
                  "from #{op.before.type} to #{op.after.type} is not supported - " <>
                  "remove the attribute and re-add it with the new type"
      end
    end
  end

  defp cleared_ways_out(%{kind: :attribute, takes_default: true}, verb) do
    "declare default: <value>, #{verb} the attribute optional: true, or clear the rows"
  end

  defp cleared_ways_out(%{kind: kind}, verb),
    do: "#{verb} the #{kind} optional: true, or clear the rows"

  # A column no member declares, like the id, takes neither a default nor optional: true.
  defp cleared_ways_out(nil, _verb), do: "clear the rows"

  defp count_created_repeats(op, {rows_sql, params}, index) do
    statement =
      DDL.inserted_duplicate_check_statement(
        op.entry.table,
        index.columns,
        DDL.not_null_columns(index),
        rows_sql,
        given_columns(op)
      )

    {:ok, %{rows: [[count]]}} = Connection.query(statement, params)

    count
  end

  # Every check here counts the rows that cannot follow a change, and a table the ops
  # create has none to count - absent from the schema this runs against, the query would
  # raise undefined_table instead of answering zero. Schema reconciliation reaches it: it
  # checks a whole diff against one read, a create_table and the index on it included. A
  # migration file checks each op against the schema its earlier ops left, where the table
  # already stands.
  defp count_existing(actual, table, statement) do
    if Map.has_key?(actual.tables, table), do: count_result(statement), else: 0
  end

  # The same for a column the run adds to a table that stands: the query would raise
  # undefined_column, and the column has no rows' values to count yet.
  defp count_existing(actual, table, columns, statement) do
    case Map.fetch(actual.tables, table) do
      {:ok, %{columns: existing_columns}} ->
        if Enum.all?(columns, &Map.has_key?(existing_columns, &1)),
          do: count_result(statement),
          else: 0

      :error ->
        0
    end
  end

  # The key groups the change meets repeated in an invalid unique index.
  defp count_met_repeats({:insert, op, rows}, _table, index) do
    if created_key?(op, index), do: count_created_repeats(op, rows, index), else: 0
  end

  defp count_met_repeats(change, table, index) do
    table
    |> DDL.duplicate_check_statement(
      index.columns,
      DDL.not_null_columns(index),
      written_condition(change)
    )
    |> count_result(written_params(change))
  end

  defp count_result(statement, params \\ []) do
    {:ok, %{rows: [[count]]}} = Connection.query(statement, params)

    count
  end

  # An add fills a column that arrives with it, which no index standing before it covers.
  defp covers?({:rewrite, columns}, index_columns), do: Enum.any?(index_columns, &(&1 in columns))

  defp covers?({:fill, column}, index_columns), do: column in index_columns

  defp covers?({:link, column, _source_ids}, index_columns), do: column in index_columns

  # Only an index whose key a new row repeats is asked about, and the new rows write all of it.
  defp covers?({:insert, _op, _rows}, _index_columns), do: true

  defp covers?(:update, _index_columns), do: false

  # A column the framework fills has a value only the insert knows, so a key over one can't be asked
  # about. A member the backfill doesn't give is NULL, so a new row holds no key when the member's
  # column must hold a value for the row to hold one (see DDL.not_null_columns/1), but does when its
  # nulls compare as values, as they do in a key's index.
  defp created_key?(op, index) do
    filled_by_framework =
      for %{name: name, source: source} <- op.entry.columns,
          source in [:revisions, :system],
          do: name

    not Enum.any?(index.columns, &(&1 in filled_by_framework)) and
      DDL.not_null_columns(index) -- given_columns(op) == []
  end

  defp entity_mapping(mapping, table) do
    mapping
    |> Map.values()
    |> Enum.find(&(&1.table == table))
  end

  defp fill_name(:default), do: "the default"

  defp fill_name({:backfill, _member}), do: "the backfill"

  # A fill's op names a target only when it fills a relationship.
  defp filled_member(op), do: if(op[:fill_target], do: "relationship", else: "attribute")

  defp given_columns(op), do: Enum.map(op.columns, & &1.column)

  defp goes_through?({:rewrite, columns}, %{live?: live?}, index_columns) do
    live? or Enum.any?(index_columns, &(&1 in columns))
  end

  defp goes_through?(_written_rows, %{ready?: ready?}, _index_columns), do: ready?

  defp grant_clash_way_out(%{grants_relabeled: true}) do
    "these are the names after the renames above it in this file - the renames this run made " <>
      "are now undone, so find the rows by the names they had before, if one of those changed " <>
      "them, and delete them before this migration runs"
  end

  defp grant_clash_way_out(_op), do: "delete those rows before this migration runs"

  # The invalid indexes of the data schema, by name, with whether they take writes and are
  # live.
  defp invalid_indexes do
    {:ok, %{rows: rows}} = Connection.query(DDL.invalid_indexes_statement())

    Map.new(rows, fn [index, ready?, live?] -> {index, %{ready?: ready?, live?: live?}} end)
  end

  # Which of the two clashing grants is the leftover one. The entity type whose role is renamed
  # still declares the old name, so it deleted the new one. An unscoped rename moves the old name's
  # grants of every entity type, since none declares that name after it, so any other type deleted
  # the old name, and its grants of the new one can be live.
  defp leftover_grants([entity_type, count], op) do
    %{remap: [%{from: from, to: to}], renamed_role_of: {column, renamed_entity_type}} = op

    role = if entity_type == renamed_entity_type, do: to, else: from
    held_on = if entity_type, do: ~s(#{column} "#{entity_type}"), else: "no #{column}"

    ~s(#{count} with role "#{role}" and #{held_on})
  end

  # The index's name when its key repeats and the caller lets it go, nothing when no key
  # repeats.
  defp let_go_or_raise!({name, index}, table, change, removable?) do
    count = count_met_repeats(change, table, index)

    cond do
      count == 0 -> []
      removable?.(name, covers?(change, index.columns)) -> [name]
      true -> raise_invalid_duplicate_keys!(table, index.columns, change, count)
    end
  end

  defp key_type("text"), do: :string

  defp key_type("uuid"), do: :uuid

  defp key_type(_fixed_width), do: :integer

  # What the member a mapped column stores can take, as the renderer stamps it on a migration's
  # add: a unique attribute declares no default. Nil for a column no member declares, or one the
  # mapping doesn't hold, like a join table's.
  defp mapped_member(mapping, table, column_name) do
    entry = entity_mapping(mapping, table)
    column = entry && Enum.find(entry.columns, &(&1.name == column_name))

    case column && column.source do
      {:relationship, _name} ->
        %{kind: :relationship, takes_default: false}

      {:attribute, _name} ->
        unique? =
          mapping
          |> unique_indexes(table)
          |> Enum.any?(&(&1.columns == [column_name]))

        %{kind: :attribute, takes_default: not unique?}

      _system_or_unmapped ->
        nil
    end
  end

  defp not_ready_invalid_indexes do
    for {index, %{ready?: false}} <- invalid_indexes(), into: MapSet.new(), do: index
  end

  # A migration's op can take a backfill, but not beside a type change, and only an attribute that
  # isn't unique can declare a default. Schema reconciliation has no op to add a backfill to,
  # and reads the member from the mapping it converges to.
  defp null_ways_out(%{tightening: %{type_stated: true} = tightening}, _mapping) do
    "change the type in an op of its own, then add backfill: " <>
      "#{backfill_spelling(tightening)} to the op making it required, " <>
      optional_ways_out(tightening)
  end

  defp null_ways_out(%{tightening: tightening}, _mapping) do
    "add backfill: #{backfill_spelling(tightening)} to the op, #{optional_ways_out(tightening)}"
  end

  # A declared default fills a tightening only when the column keeps its type.
  defp null_ways_out(op, mapping) do
    case mapped_member(mapping, op.table, op.column) do
      nil ->
        "fix the data"

      member ->
        takes_default = member.takes_default and op.before.type == op.after.type
        optional_ways_out(%{member | takes_default: takes_default})
    end
  end

  defp optional_ways_out(%{kind: :attribute, takes_default: true}) do
    "declare default: <value>, keep the attribute optional: true, or fix the data"
  end

  defp optional_ways_out(%{kind: :attribute}) do
    "keep the attribute optional: true, or fix the data"
  end

  defp optional_ways_out(%{kind: :relationship}) do
    "keep the relationship optional: true, or fix the data"
  end

  defp raise_cast_duplicate_keys!(_op, _columns, 0), do: :ok

  defp raise_cast_duplicate_keys!(op, columns, count) do
    key = Enum.map_join(columns, ", ", &~s("#{&1}"))

    raise ~s(cannot change column "#{op.column}" on table "#{op.table}" ) <>
            "from #{op.before.type} to #{op.after.type} - " <>
            "#{count} #{pluralize_keys(count)} over (#{key}) would repeat once converted - " <>
            "fix the data, or drop the unique declaration before changing the type"
  end

  defp raise_created_duplicate_keys!(_op, _columns, 0), do: :ok

  defp raise_created_duplicate_keys!(op, columns, count) do
    key = Enum.map_join(columns, ", ", &~s("#{&1}"))

    raise ~s(the backfill of column "#{op.column}" on table "#{op.table}" creates rows in ) <>
            ~s{"#{op.entry.table}" that would make #{count} #{pluralize_keys(count)} repeat over } <>
            "(#{key}) - fix the data or the backfill, or drop the unique declaration before the op"
  end

  defp raise_duplicate_keys!(_op, 0), do: :ok

  defp raise_duplicate_keys!(op, count) do
    columns = Enum.map_join(op.columns, ", ", &~s("#{&1}"))

    raise ~s{found #{count} duplicate #{pluralize_keys(count)} in "#{op.table}" } <>
            "over (#{columns}) - a unique index cannot be built while rows repeat a " <>
            "key - update the rows or drop the unique declaration"
  end

  defp raise_invalid_duplicate_keys!(_table, columns, {:insert, op, _rows}, count) do
    raise_created_duplicate_keys!(op, columns, count)
  end

  defp raise_invalid_duplicate_keys!(table, columns, change, count) do
    key = Enum.map_join(columns, ", ", &~s("#{&1}"))

    reason =
      if match?({:rewrite, _columns}, change),
        do: "and a type change on the table rebuilds it",
        else: "but it already checks the rows this file writes"

    raise ~s{found #{count} duplicate #{pluralize_keys(count)} in "#{table}" over (#{key}) - } <>
            "the unique index over it is not built yet, #{reason} - update the rows"
  end

  defp raise_filled_duplicate_keys!(_table, _column, _columns, 0, _fill), do: :ok

  defp raise_filled_duplicate_keys!(table, column, columns, count, fill) do
    key = Enum.map_join(columns, ", ", &~s("#{&1}"))

    raise ~s(cannot make column "#{column}" on table "#{table}" required - ) <>
            "filling its NULLs with #{fill_name(fill)} would make #{count} " <>
            "#{pluralize_keys(count)} repeat over (#{key}) - #{repeat_ways_out(fill)}"
  end

  defp raise_long_default!(%{fill_member: {entity_type, name}} = op, columns, max_bytes) do
    key = Enum.map_join(columns, ", ", &~s("#{&1}"))

    raise "the default of #{inspect(name)} on #{inspect(entity_type)} holds " <>
            "#{byte_size(op.fill)} bytes, and the rows holding nil can't take it as the " <>
            "attribute turns required - the unique key over (#{key}) carries at most " <>
            "#{max_bytes} bytes of it - shorten the default, keep the attribute " <>
            "optional: true, or drop the unique declaration before making it required"
  end

  defp missing_id_count_statement(table, column, references) do
    schema = Mapper.data_schema()
    column = Mapper.quote_identifier(column)

    """
    SELECT count(*) FROM "#{schema}".#{Mapper.quote_identifier(table)} AS "$t"
    WHERE "$t".#{column} IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM "#{schema}".#{Mapper.quote_identifier(references)} AS "$r"
        WHERE "$r"."id" = "$t".#{column}
      )
    """
  end

  defp pluralize_keys(1), do: "key"

  defp pluralize_keys(_count), do: "keys"

  defp pluralize_rows(1), do: "row"

  defp pluralize_rows(_count), do: "rows"

  defp pluralize_values([_value]), do: "value"

  defp pluralize_values(_values), do: "values"

  defp retarget_message(retarget, physical_op, count) do
    target = inspect(retarget.target)

    head =
      "#{retarget_place(retarget)}update_relationship points #{inspect(retarget.name)} of " <>
        "#{inspect(retarget.entity_type)} at #{target}, but "

    # A job's actor follows the user entity type, so it changes its target when that changes, and
    # a job acting as a user of the old type can't be pointed at one of the new.
    if retarget.job_actor do
      {jobs, act} = if count == 1, do: {"job", "acts"}, else: {"jobs", "act"}

      head <>
        "#{count} #{jobs} #{act} as a #{inspect(retarget.old_target)} - delete those jobs " <>
        "before this migration runs"
    else
      # A widening counts the rows whose ids it moves into the join table, a to-many the links.
      links? = physical_op == :add_foreign_key and retarget.cardinality == :many

      {held, holds} =
        case {links?, count} do
          {true, 1} -> {"link", "holds"}
          {true, _count} -> {"links", "hold"}
          {false, 1} -> {"row", "holds"}
          {false, _count} -> {"rows", "hold"}
        end

      head <>
        "#{count} #{held} #{holds} an id no #{target} has - a relationship keeps the ids it " <>
        "holds when it changes its target - " <> retarget_ways_out(retarget, links?)
    end
  end

  defp retarget_place(%{path: path, line: line}) when is_binary(path) and is_integer(line),
    do: "#{path}:#{line} - "

  defp retarget_place(%{path: path}) when is_binary(path), do: "#{path} - "

  defp retarget_place(%{line: line}) when is_integer(line), do: "line #{line} - "

  defp retarget_place(_retarget), do: ""

  defp retarget_ways_out(%{cardinality: :many} = retarget, links?) do
    name = inspect(retarget.name)
    dropped = if links?, do: "links", else: "values"

    "to drop the #{dropped}, write delete_relationship #{name} and add_relationship #{name}, " <>
      "[#{inspect(retarget.target)}] in its place"
  end

  defp retarget_ways_out(%{optional: true} = retarget, _links?) do
    name = inspect(retarget.name)
    target = inspect(retarget.target)

    "to drop the values, write delete_relationship #{name} and add_relationship #{name}, " <>
      "#{target}, optional: true in its place - to make #{target} rows from them, add " <>
      "the relationship under another name with backfill: create(...), then delete #{name} " <>
      "and rename the new one to #{name}"
  end

  defp retarget_ways_out(retarget, _links?) do
    name = inspect(retarget.name)
    target = inspect(retarget.target)

    "to give each row a #{target} instead, write delete_relationship #{name} and " <>
      "add_relationship #{name}, #{target}, backfill: <entity or id> in its place"
  end

  defp repeat_ways_out(:default) do
    "fix the data, keep the attribute optional: true, or drop the unique declaration before " <>
      "making it required"
  end

  # A member staying optional takes the whole tightening out of the op, backfill included, as the
  # NULL refusal of a backfill says.
  defp repeat_ways_out({:backfill, member}) do
    "fix the data or the backfill, drop the unique declaration before the op, or keep " <>
      "optional: true on the #{member} in the entity type and remove optional: false and " <>
      "backfill: from the op, or the whole op when it changes nothing else"
  end

  defp standing_unique_indexes(table, skipped_names) do
    Introspection.schema().tables[table].indexes
    |> Enum.sort_by(fn {name, _index} -> name end)
    |> Enum.reject(fn {name, _index} -> MapSet.member?(skipped_names, name) end)
    |> Enum.map(fn {_name, index} -> index end)
    |> Enum.filter(&(&1.unique and not Map.has_key?(&1, :non_plain)))
  end

  defp standing_unique_indexes_over(table, column, skipped_names \\ MapSet.new()) do
    table
    |> standing_unique_indexes(skipped_names)
    |> Enum.filter(&(column in &1.columns))
  end

  # The mapping derives unique indexes alone - the others are the index plan's - so the entity's
  # own index entries hold every unique index of its table.
  defp unheld_default_remedy(:add) do
    "list the value in the values: of the op adding the attribute, and drop the op adding it " <>
      "to the type further down - or, when a rename further down gives the value its label, " <>
      "list the label in place of the value renamed and drop the rename"
  end

  defp unheld_default_remedy(:tighten) do
    "move the change filling the column to the next migration file, under the names things " <>
      "have there"
  end

  defp unique_indexes(mapping, table) do
    indexes =
      case entity_mapping(mapping, table) do
        nil -> %{}
        %{indexes: indexes} -> indexes
      end

    indexes
    |> Enum.sort_by(fn {name, _index} -> name end)
    |> Enum.map(fn {_name, index} -> index end)
    |> Enum.filter(& &1.unique)
  end

  defp written_condition({:fill, column}), do: "#{Mapper.quote_identifier(column)} IS NULL"

  defp written_condition({:link, _column, {source_ids, _params}}), do: ~s|"id" IN (#{source_ids})|

  defp written_condition(_all_rows), do: nil

  defp written_params({:link, _column, {_source_ids, params}}), do: params

  defp written_params(_change), do: []
end
