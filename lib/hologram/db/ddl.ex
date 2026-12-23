defmodule Hologram.DB.DDL do
  @moduledoc false

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Mapper

  # Types the mapper emits by name - anything else is a derived enum type, which lives
  # in the data schema and must be schema-qualified and quoted.
  @builtin_types [
    "boolean",
    "date",
    "float8",
    "int8",
    "jsonb",
    "text",
    "time",
    "timestamptz",
    "uuid"
  ]

  # Casts that succeed exactly when the existing rows allow them - each has a pre-flight
  # check statement counting the rows that cannot follow.
  @data_dependent_casts [
    {"float8", "int8"},
    {"text", "float8"},
    {"text", "int8"},
    {"timestamptz", "date"}
  ]

  # float8's magnitude bounds. A value between them converts - one outside overflows at the
  # top or underflows to zero at the bottom, and PostgreSQL refuses both.
  @float8_max_magnitude "1.7976931348623157e308"

  @float8_min_magnitude "4.9406564584124654e-324"

  # The longest text the range comparison will parse. It casts through numeric, which
  # refuses past 131072 integer or 16383 fractional digits - while the widest float8
  # written out in full decimal is about 1080 characters, the smallest denormal. Any limit
  # between the two can only refuse values no float8 could hold, and can never let the
  # comparison raise; 2000 is that policy choice.
  @float8_text_length_limit 2000

  # int8's bounds, and the first value above them. int8's max is not representable as a
  # float8 - it rounds UP to 2^63 - so a float8 comparison has to refuse from 2^63
  # inclusive, while a numeric comparison can use the max itself.
  @int8_max "9223372036854775807"

  @int8_min "-9223372036854775808"

  @int8_overflow_bound "9223372036854775808"

  # Casts that always succeed with no data loss (anything to text is handled separately -
  # text is the universal sink, derived enum types included).
  @safe_casts [{"date", "timestamptz"}, {"int8", "float8"}]

  @doc """
  Returns the pre-flight check statement for a data-dependent cast - a query counting
  the rows whose values cannot follow the type change from the given type to the given
  type. Only defined for type pairs classified :data_dependent by cast_class/2.

  Total in one direction, which is the property the applier's promise rests on: every row
  a statement passes converts without error. A statement may still refuse a row the cast
  would have taken - each mirrors PostgreSQL's rules rather than calling them, and every
  approximation errs towards refusing. Rows the cast would ROUND rather than refuse are
  counted too, since a conversion that silently loses data is not one to apply unasked.
  """
  @spec cast_check_statement(String.t(), String.t(), String.t(), String.t()) :: String.t()
  # A fraction is data the cast would round away, and the range is data it refuses
  # outright. NaN and the infinities need no branch of their own: PostgreSQL orders NaN
  # above every number and the infinities beyond both bounds, so the comparisons catch all
  # three - which they must, because NaN equals its own trunc and the fraction test alone
  # would let it through.
  def cast_check_statement(table, column, "float8", "int8") do
    quoted_column = Mapper.quote_identifier(column)

    count_statement(
      table,
      "#{quoted_column} <> trunc(#{quoted_column}) " <>
        "OR #{quoted_column} >= #{@int8_overflow_bound}::float8 " <>
        "OR #{quoted_column} < #{@int8_min}::float8"
    )
  end

  # Mirrors PostgreSQL's float8 input rules: surrounding whitespace, optional exponent,
  # bare-dot forms (5. and .5), and the case-insensitive specials NaN/Infinity/inf. Syntax
  # is half of what the cast enforces - float8 also has a RANGE at both ends, so a value
  # that reads as a number can still overflow it ('1e400') or underflow to zero ('1e-400').
  #
  # The guards ahead of the range comparison keep it from raising on input numeric itself
  # cannot hold: a mantissa longer than the length limit, or an exponent of four digits or
  # more, which reaches numeric's ceiling from a short string. Zero is answered before
  # both, because any exponent is legal on it.
  #
  # Conservative approximation, always towards refusing - hex floats, values within a
  # rounding step of the extremes, and a padded mantissa past the length limit are refused
  # although PostgreSQL would take them. The error's ways out cover them.
  # TODO: replace the syntax and range branches with pg_input_is_valid(<column>, 'float8')
  # once the minimum supported PostgreSQL version is 16 - it decides both in one call. The
  # zero and specials branches stay: validity is not the whole question, range is.
  def cast_check_statement(table, column, "text", "float8") do
    quoted_column = Mapper.quote_identifier(column)

    numeric_regex = "'^\\s*[+-]?([0-9]+(\\.[0-9]*)?|\\.[0-9]+)([eE][+-]?[0-9]+)?\\s*$'"
    special_regex = "'^\\s*[+-]?(inf(inity)?|nan)\\s*$'"
    zero_regex = "'^\\s*[+-]?(0+(\\.0*)?|\\.0+)([eE][+-]?[0-9]+)?\\s*$'"
    long_exponent_regex = "'[eE][+-]?[0-9]{4,}\\s*$'"
    magnitude = "abs(#{quoted_column}::numeric)"

    count_statement(
      table,
      "CASE WHEN #{quoted_column} ~* #{special_regex} THEN false " <>
        "WHEN NOT (#{quoted_column} ~ #{numeric_regex}) THEN true " <>
        "WHEN #{quoted_column} ~ #{zero_regex} THEN false " <>
        "WHEN length(#{quoted_column}) > #{@float8_text_length_limit} THEN true " <>
        "WHEN #{quoted_column} ~ #{long_exponent_regex} THEN true " <>
        "ELSE #{magnitude} > #{@float8_max_magnitude} " <>
        "OR #{magnitude} < #{@float8_min_magnitude} END"
    )
  end

  # Mirrors PostgreSQL's int8 input rules: surrounding whitespace is accepted. int8 also
  # has a RANGE, so reading as an integer is not enough - '99999999999999999999' is all
  # digits and overflows. The digit-count branch is exact rather than approximate: past
  # leading zeros, twenty SIGNIFICANT digits is already one more than int8's nineteen, so
  # it refuses only what the range would, and it keeps the comparison below from meeting a
  # digit string longer than numeric can hold. The leading [1-9] is what makes "significant"
  # true - without it the trailing count can backtrack into the zeros it just skipped, and
  # a zero-padded small number reads as a long one.
  # TODO: replace the syntax and range branches with pg_input_is_valid(<column>, 'int8')
  # once the minimum supported PostgreSQL version is 16 - it decides both in one call.
  def cast_check_statement(table, column, "text", "int8") do
    quoted_column = Mapper.quote_identifier(column)

    syntax_regex = "'^\\s*[+-]?[0-9]+\\s*$'"
    long_regex = "'^\\s*[+-]?0*[1-9][0-9]{19,}\\s*$'"

    count_statement(
      table,
      "CASE WHEN NOT (#{quoted_column} ~ #{syntax_regex}) THEN true " <>
        "WHEN #{quoted_column} ~ #{long_regex} THEN true " <>
        "ELSE #{quoted_column}::numeric NOT BETWEEN #{@int8_min} AND #{@int8_max} END"
    )
  end

  def cast_check_statement(table, column, "timestamptz", "date") do
    quoted_column = Mapper.quote_identifier(column)

    count_statement(table, "#{quoted_column} <> date_trunc('day', #{quoted_column})")
  end

  @doc """
  Returns the cast class for a column type change: :safe (always succeeds, rendered as
  a plain USING cast), :data_dependent (succeeds exactly when the existing rows allow
  it - pre-flight checked via cast_check_statement/4), or :unsupported (no automatic
  conversion exists - the change requires removing and re-adding the attribute).
  Identity and anything-to-text are safe - text is the universal sink, derived enum
  types included.
  """
  @spec cast_class(String.t(), String.t()) :: :safe | :data_dependent | :unsupported
  def cast_class(type, type), do: :safe

  def cast_class(_from_type, "text"), do: :safe

  def cast_class(from_type, to_type) do
    cond do
      {from_type, to_type} in @safe_casts -> :safe
      {from_type, to_type} in @data_dependent_casts -> :data_dependent
      true -> :unsupported
    end
  end

  @doc """
  Returns the check statement counting the key groups of the given table's columns that would
  hold more than one row once the given column, one of them, is converted to the given type -
  the duplicates a type change would make under a unique index, where two values can convert
  to one, as the texts '1' and '01' do to int8.

  Only the rows holding a value in each of the given not-null columns count, as
  not_null_columns/1 gives them for the index, read before the cast. Every row has to convert:
  the statement casts as the type change does, so it follows the checks of
  cast_check_statement/4.
  """
  @spec cast_duplicate_check_statement(
          String.t(),
          list(String.t()),
          String.t(),
          String.t(),
          list(String.t())
        ) :: String.t()
  def cast_duplicate_check_statement(table, columns, cast_column, type, not_null_columns) do
    grouped =
      Enum.map_join(columns, ", ", fn
        ^cast_column -> "#{Mapper.quote_identifier(cast_column)}::#{type_sql(type)}"
        column -> Mapper.quote_identifier(column)
      end)

    "SELECT COUNT(*) FROM (SELECT 1 FROM #{qualified(table)}#{not_null_part(not_null_columns)} " <>
      "GROUP BY #{grouped} HAVING COUNT(*) > 1) AS duplicates"
  end

  @doc """
  Returns the pre-flight check statement counting the rows that hold any of the given
  enum values in the given column - the values a rebuild would leave unrepresentable.
  """
  @spec enum_values_check_statement(String.t(), String.t(), list(String.t())) :: String.t()
  def enum_values_check_statement(table, column, values) do
    literals = Enum.map_join(values, ", ", &literal/1)

    count_statement(table, "#{Mapper.quote_identifier(column)}::text IN (#{literals})")
  end

  @doc """
  Returns the parameterized statement filling the NULLs of the given column with the
  first parameter.
  """
  @spec fill_statement(String.t(), String.t()) :: String.t()
  def fill_statement(table, column) do
    quoted_column = Mapper.quote_identifier(column)

    "UPDATE #{qualified(table)} SET #{quoted_column} = $1 WHERE #{quoted_column} IS NULL"
  end

  @doc """
  Returns the parameterized statement writing new ids into the given role grant table: the
  first parameter holds the ids the rows have, the second the ids they take, both as text and
  in the same order.
  """
  @spec grant_id_update_statement(String.t()) :: String.t()
  def grant_id_update_statement(table) do
    ~s{UPDATE #{qualified(table)} AS "grant" SET "id" = "moved"."new"::uuid } <>
      ~s{FROM unnest($1::text[], $2::text[]) AS "moved" ("old", "new") } <>
      ~s{WHERE "grant"."id" = "moved"."old"::uuid}
  end

  @doc """
  Returns the parameterized statement counting, per entity type, the keys that hold both of two
  roles in the given role grant table - the grants that would repeat once one role takes the
  other's name. The given column holds the role, and a key is the grant's other identity columns.
  The first two parameters are the roles, the third the entity type to look at, or NULL for every
  one. Each row holds an entity type as text and its count, sorted by the entity type.

  NULLs group together, as the store's unique index compares them. Labels are compared as text,
  since PostgreSQL refuses an enum value the same transaction added.
  """
  @spec grant_clash_check_statement(String.t(), String.t(), String.t()) :: String.t()
  def grant_clash_check_statement(table, column, entity_type_column) do
    quoted_column = Mapper.quote_identifier(column)
    quoted_entity_type = Mapper.quote_identifier(entity_type_column)

    key_columns =
      RoleGrant.identity_columns()
      |> List.delete(column)
      |> Enum.map_join(", ", &Mapper.quote_identifier/1)

    ~s{SELECT #{quoted_entity_type}::text, COUNT(*) } <>
      ~s{FROM (SELECT #{quoted_entity_type} FROM #{qualified(table)} } <>
      ~s{WHERE #{quoted_column}::text IN ($1, $2) } <>
      ~s{AND ($3::text IS NULL OR #{quoted_entity_type}::text = $3) } <>
      ~s{GROUP BY #{key_columns} HAVING COUNT(DISTINCT #{quoted_column}) > 1) AS clashes } <>
      "GROUP BY 1 ORDER BY 1"
  end

  @doc """
  Returns the parameterized statement counting the key groups of the four identity columns that
  more than one of the given role grant table's grants holding the first parameter in the given
  column share. NULLs group together, as the store's unique index compares them.
  """
  @spec grant_repeat_check_statement(String.t(), String.t()) :: String.t()
  def grant_repeat_check_statement(table, column) do
    identity_columns =
      Enum.map_join(RoleGrant.identity_columns(), ", ", &Mapper.quote_identifier/1)

    ~s{SELECT COUNT(*) FROM (SELECT 1 FROM #{qualified(table)} } <>
      ~s{WHERE #{Mapper.quote_identifier(column)}::text = $1 } <>
      ~s{GROUP BY #{identity_columns} HAVING COUNT(*) > 1) AS repeats}
  end

  @doc """
  Returns the parameterized statement reading one page of the role grants holding the first
  parameter in the given column, after the id in the second, in id order and at most the third
  parameter of them. Each row holds the id and the four identity columns, all as text - the
  spelling the grant id derives from - in the order of `Hologram.Auth.RoleGrant.identity_columns/0`.
  """
  @spec grant_identity_statement(String.t(), String.t()) :: String.t()
  def grant_identity_statement(table, column) do
    identity_columns = Enum.map_join(RoleGrant.identity_columns(), ", ", &~s{"#{&1}"::text})

    # Ordered by the stored uuid, named through its table: a bare "id" in ORDER BY would name the
    # text id the SELECT returns, which sorts all the matching grants after the cursor on each page
    # instead of reading the primary key index up to the limit.
    ~s{SELECT "id"::text, #{identity_columns} FROM #{qualified(table)} } <>
      ~s{WHERE #{Mapper.quote_identifier(column)}::text = $1 AND "id" > $2::text::uuid } <>
      ~s{ORDER BY #{qualified(table)}."id" LIMIT $3}
  end

  @doc """
  Returns the pre-flight check statement counting the rows with a NULL in the given
  column - the rows that block making the column required without a fill.
  """
  @spec null_check_statement(String.t(), String.t()) :: String.t()
  def null_check_statement(table, column) do
    count_statement(table, "#{Mapper.quote_identifier(column)} IS NULL")
  end

  @doc """
  Returns the statement asking whether any row holds a NULL in the given column. It stops at the
  first one, so a fill that only needs to know whether to run doesn't count a whole table.
  """
  @spec null_exists_statement(String.t(), String.t()) :: String.t()
  def null_exists_statement(table, column) do
    "SELECT EXISTS (SELECT 1 FROM #{qualified(table)} " <>
      "WHERE #{Mapper.quote_identifier(column)} IS NULL)"
  end

  @doc """
  Returns the pre-flight check statement counting the key groups of the given table's
  columns that hold more than one row - the duplicates that block a unique index build.

  Only the rows holding a value in each of the given not-null columns count, as
  not_null_columns/1 gives them for the index being built. Given a written condition, only the
  groups holding a row that meets it count - the rows a change writes.
  """
  @spec duplicate_check_statement(
          String.t(),
          list(String.t()),
          list(String.t()),
          String.t() | nil
        ) :: String.t()
  def duplicate_check_statement(table, columns, not_null_columns, written_condition \\ nil) do
    grouped = Enum.map_join(columns, ", ", &Mapper.quote_identifier/1)

    written_part =
      if written_condition do
        " AND COUNT(*) FILTER (WHERE #{written_condition}) > 0"
      else
        ""
      end

    "SELECT COUNT(*) FROM (SELECT 1 FROM #{qualified(table)}#{not_null_part(not_null_columns)} " <>
      "GROUP BY #{grouped} HAVING COUNT(*) > 1#{written_part}) AS duplicates"
  end

  @doc """
  Returns the check statement counting the key groups of the given table's columns that would
  hold more than one row once the NULLs of the given column, one of them, take the value
  bound as $1 - the duplicates a fill of that column would make under a unique index. A group
  with no NULL in the column is not counted: the fill does not touch its rows.

  Only the rows holding a value in each of the given not-null columns count, as
  not_null_columns/1 gives them for the index. The filled column is left out of them: the fill
  gives it a value.
  """
  @spec filled_duplicate_check_statement(
          String.t(),
          list(String.t()),
          String.t(),
          list(String.t())
        ) :: String.t()
  def filled_duplicate_check_statement(table, columns, filled_column, not_null_columns) do
    grouped =
      Enum.map_join(columns, ", ", fn
        ^filled_column -> "COALESCE(#{Mapper.quote_identifier(filled_column)}, $1)"
        column -> Mapper.quote_identifier(column)
      end)

    not_null_sql = not_null_part(List.delete(not_null_columns, filled_column))

    "SELECT COUNT(*) FROM (SELECT 1 FROM #{qualified(table)}#{not_null_sql} " <>
      "GROUP BY #{grouped} HAVING COUNT(*) > 1 " <>
      "AND COUNT(*) FILTER (WHERE #{Mapper.quote_identifier(filled_column)} IS NULL) > 0) " <>
      "AS duplicates"
  end

  @doc """
  Returns the check statement counting the key groups of the given table's columns that would
  hold more than one row once the rows of the given relation join the table - the duplicates an
  insert would make under a unique index. The relation is a query giving the named columns of the
  rows, which hold NULL in the others. A group with none of them is not counted.

  Only the rows holding a value in each of the given not-null columns count, as
  not_null_columns/1 gives them for the index.
  """
  @spec inserted_duplicate_check_statement(
          String.t(),
          list(String.t()),
          list(String.t()),
          String.t(),
          list(String.t())
        ) :: String.t()
  def inserted_duplicate_check_statement(table, columns, not_null_columns, relation, given) do
    grouped = Enum.map_join(columns, ", ", &Mapper.quote_identifier/1)

    # A bare NULL takes the type the column has in the rows it's put under.
    inserted =
      Enum.map_join(columns, ", ", fn column ->
        if column in given, do: Mapper.quote_identifier(column), else: "NULL"
      end)

    ~s|SELECT COUNT(*) FROM (SELECT 1 FROM (SELECT #{grouped}, FALSE AS "$inserted" | <>
      ~s|FROM #{qualified(table)} UNION ALL SELECT #{inserted}, TRUE FROM (#{relation}) AS "$new") | <>
      ~s|AS "$rows"#{not_null_part(not_null_columns)} GROUP BY #{grouped} | <>
      ~s|HAVING COUNT(*) > 1 AND bool_or("$inserted")) AS duplicates|
  end

  @doc """
  Returns the columns of the given index definition that must hold a value for a row to hold a
  key of the index - the columns whose NULL leaves a row out of the duplicate checks. That's every
  column when the index keeps nulls distinct, and otherwise the columns its condition asks to be
  NOT NULL, none without a condition.
  """
  @spec not_null_columns(%{atom => any}) :: list(String.t())
  def not_null_columns(%{nulls_distinct: true, columns: columns}), do: columns

  def not_null_columns(index), do: Map.get(index, :not_null, [])

  @doc """
  Returns the check statement counting the VALID indexes carrying the given name - the ones
  already built and in use, which a build asked for again has nothing left to do about.
  """
  @spec built_index_check_statement(String.t()) :: String.t()
  def built_index_check_statement(index) do
    """
    SELECT COUNT(*)
    FROM pg_catalog.pg_index i
    JOIN pg_catalog.pg_class c ON c.oid = i.indexrelid
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = '#{Mapper.data_schema()}' AND c.relname = #{literal(index)} AND i.indisvalid = TRUE\
    """
  end

  @doc """
  Returns the check statement counting the invalid indexes carrying the given name - the
  leftovers of a concurrent build that failed partway.

  A concurrent build spans several internal transactions, so PostgreSQL cannot roll one
  back: the failed index stays in the catalog flagged invalid, unused by queries, holding
  its derived name.
  """
  @spec invalid_index_check_statement(String.t()) :: String.t()
  def invalid_index_check_statement(index) do
    """
    SELECT COUNT(*)
    FROM pg_catalog.pg_index i
    JOIN pg_catalog.pg_class c ON c.oid = i.indexrelid
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = '#{Mapper.data_schema()}' AND c.relname = #{literal(index)} AND i.indisvalid = FALSE\
    """
  end

  @doc """
  Returns the statement listing the invalid indexes of the data schema - each one's name,
  whether writes go through it, and whether it is live - all of them, or the unique ones or the
  others as the given filter says.

  A concurrent build that failed partway leaves its index in the catalog flagged
  invalid: it holds the derived name and serves no query. Writes go through it when the
  build failed in its last phase, checking the rows - a unique one then refuses a write
  repeating its key - and not when it failed in its first, building the index. A concurrent
  drop that stopped partway can leave its index dead: writes skip it, and so does a table
  rewrite, unless the rewrite changes the type of a column it covers. The migrator repairs the
  unique ones, which the model derives, and `Hologram.DB.IndexBuilder` the others, which the index
  plan derives - apart, since a build in flight reads as invalid too, and each builds its own under
  the migration lock.
  """
  @spec invalid_indexes_statement(:any | boolean) :: String.t()
  def invalid_indexes_statement(unique \\ :any) do
    unique_sql =
      case unique do
        :any -> ""
        true -> " AND i.indisunique"
        false -> " AND NOT i.indisunique"
      end

    """
    SELECT ic.relname, i.indisready, i.indislive
    FROM pg_catalog.pg_index i
    JOIN pg_catalog.pg_class ic ON ic.oid = i.indexrelid
    JOIN pg_catalog.pg_class c ON c.oid = i.indrelid
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = '#{Mapper.data_schema()}' AND NOT i.indisvalid#{unique_sql}
    ORDER BY ic.relname\
    """
  end

  @doc """
  Returns the pre-flight check statement counting the rows of the given table - the
  rows that block adding a required column without a fill.
  """
  @spec rows_check_statement(String.t()) :: String.t()
  def rows_check_statement(table) do
    "SELECT COUNT(*) FROM #{qualified(table)}"
  end

  @doc """
  Returns the DDL statements that execute the given change op, in execution order.

  :create_table renders one statement with all columns and the named primary key
  constraint - columns are laid out in canonical order (id first, the timestamps and
  sequence numbers - created_at, server_created_at, server_created_seq, server_updated_at,
  server_updated_seq and updated_at - last, everything else alphabetical). :add_column, :drop_column, and
  :drop_table render one statement each. :alter_column renders one ALTER TABLE
  statement combining a type action (with COLLATE and a USING cast) and a nullability
  action, as needed. An :alter_column carrying :values moves the column between two enum types,
  and its USING cast goes through text.

  :add_foreign_key renders a named ADD CONSTRAINT referencing the target table's id
  column with the delete action - :drop_foreign_key and :rename_constraint render
  their ALTER TABLE forms. :create_index renders a named index over its columns, with
  NULLS FIRST after each one the op's optional :nulls_first lists, and a WHERE asking
  IS NOT NULL of each column its optional :not_null lists - :drop_index renders
  the schema-qualified drop (indexes are schema-level objects). Both render their
  CONCURRENTLY form for an op carrying `concurrently: true`. :drop_index and
  :rename_index render their IF EXISTS form for an op carrying `if_exists: true`, which
  skips an index that is not there instead of failing on it. :retire_index renames a unique
  index to its retired name, which a migration's transaction does in place of dropping an index
  the tail replaces (see `Hologram.DB.Mapper.retired_index_name/2`).

  An entity table's :drop_column and :rename_column carry `revisions: true`, and then also move
  the column's key in the row's revisions: a drop removes it first, a rename moves it to the new
  name after. Rows not holding the key are left alone.

  The rename ops - :rename_table, :rename_column, :rename_index, :rename_enum_type -
  render their one-statement forms, and :widen_to_many moves the reference values of a
  relationship that became to-many into its new join table. A migration carries them as
  confirmed intent. Schema reconciliation emits only the renames the schema diff
  recognises by definition, never :rename_column and never :widen_to_many.

  :delete_role_grants empties the role grant store, the second op that touches rows
  rather than the schema. It too comes from the applier only, and for a stronger reason:
  the migration file has to SAY it deletes every grant, so the destruction is reviewed
  rather than inferred from a user entity type change. A third such op, :delete_grants, deletes
  the grants of the roles and the entity types a file deletes. Each of its :grants maps column
  names to labels, and a row goes when it holds every label of one of them, a nil one standing for
  a column holding none. They are compared as text, since PostgreSQL refuses to use an enum value
  added in the same transaction. A fourth such op, :rederive_grant_ids, never reaches this
  function: the ids it writes are SHA-1 digests, which PostgreSQL can't compute, so the migrator
  derives them between grant_identity_statement/2 and grant_id_update_statement/1.

  :create_enum_type, :drop_enum_type, :add_enum_value (with its BEFORE anchor when
  positioned), and :rename_enum_value render one statement each. :rebuild_enum_type
  renders the rebuild sequence: rename the old type aside, create the replacement
  under the canonical name, cast every column using the type (through text, applying
  the optional value remap as a searched CASE expression), then drop the old type. A
  remap entry carries :from, :to, and :scope - nil to remap the value wherever it
  stands, or {column, value} to remap it only in the rows where that other column holds
  that value. The :renamed_role_of and :grants_relabeled a role rename's rebuild can carry are for
  the pre-flight check alone (see `Hologram.DB.Preflight.check!/1`) and render nothing.
  """
  @spec statements(%{atom => any}) :: list(String.t())
  def statements(%{op: :add_column} = op) do
    [
      "ALTER TABLE #{qualified(op.table)} " <>
        "ADD COLUMN #{column_definition(op.column, op.definition)}"
    ]
  end

  def statements(%{op: :add_enum_value} = op) do
    position_part =
      case op.position do
        {:before, anchor} -> " BEFORE #{literal(anchor)}"
        nil -> ""
      end

    [
      "ALTER TYPE #{qualified(op.enum_type)} " <>
        "ADD VALUE #{literal(op.value)}#{position_part}"
    ]
  end

  def statements(%{op: :add_foreign_key} = op) do
    [
      "ALTER TABLE #{qualified(op.table)} " <>
        "ADD CONSTRAINT #{Mapper.quote_identifier(op.constraint)} " <>
        "FOREIGN KEY (#{Mapper.quote_identifier(op.column)}) " <>
        ~s{REFERENCES #{qualified(op.references)} ("id") } <>
        "ON DELETE #{delete_action(op.on_delete)}"
    ]
  end

  def statements(%{op: :alter_column} = op) do
    type_actions =
      if op.before.type != op.after.type or op.before.collation != op.after.collation do
        column = Mapper.quote_identifier(op.column)
        type = column_type(op.after)
        # PostgreSQL has no cast between two enum types, so a move between them goes through text.
        source = if Map.has_key?(op, :values), do: "#{column}::text", else: column

        ["ALTER COLUMN #{column} TYPE #{type} USING #{source}::#{type_sql(op.after.type)}"]
      else
        []
      end

    null_actions =
      case {op.before.null, op.after.null} do
        {same_null, same_null} -> []
        {false, true} -> ["ALTER COLUMN #{Mapper.quote_identifier(op.column)} DROP NOT NULL"]
        {true, false} -> ["ALTER COLUMN #{Mapper.quote_identifier(op.column)} SET NOT NULL"]
      end

    actions = Enum.join(type_actions ++ null_actions, ", ")

    ["ALTER TABLE #{qualified(op.table)} #{actions}"]
  end

  def statements(%{op: :create_enum_type} = op) do
    values = Enum.map_join(op.values, ", ", &literal/1)

    ["CREATE TYPE #{qualified(op.enum_type)} AS ENUM (#{values})"]
  end

  # A `concurrently: true` op must reach the database on a connection with no open
  # transaction - PostgreSQL rejects a concurrent build inside one with 25001, and a
  # concurrent drop the same way. That is why the renderer splits such builds into the
  # applier's tail, run after their file commits, and the migrator's index repair runs its
  # own on the migration lock's session, rather than this being a property of the statement.
  def statements(%{op: :create_index} = op) do
    nulls_first = op[:nulls_first] || []

    columns =
      Enum.map_join(op.columns, ", ", fn column ->
        nulls_first_sql = if column in nulls_first, do: " NULLS FIRST", else: ""
        Mapper.quote_identifier(column) <> nulls_first_sql
      end)

    unique_sql = if op.unique, do: "UNIQUE ", else: ""
    nulls_sql = if op.nulls_distinct, do: "", else: " NULLS NOT DISTINCT"
    concurrently_sql = if op[:concurrently], do: "CONCURRENTLY ", else: ""

    [
      "CREATE #{unique_sql}INDEX #{concurrently_sql}#{Mapper.quote_identifier(op.index)} " <>
        "ON #{qualified(op.table)} (#{columns})#{nulls_sql}#{not_null_part(op[:not_null] || [])}"
    ]
  end

  def statements(%{op: :create_table} = op) do
    column_lines =
      op.columns
      |> Map.keys()
      |> Enum.sort_by(&column_order_key/1)
      |> Enum.map(&"  #{column_definition(&1, op.columns[&1])}")

    pk_columns = Enum.map_join(op.primary_key.columns, ", ", &Mapper.quote_identifier/1)

    pk_line =
      "  CONSTRAINT #{Mapper.quote_identifier(op.primary_key.constraint)} " <>
        "PRIMARY KEY (#{pk_columns})"

    lines = Enum.join(column_lines, ",\n") <> ",\n" <> pk_line

    ["CREATE TABLE #{qualified(op.table)} (\n#{lines}\n)"]
  end

  def statements(%{op: :delete_grants} = op) do
    condition =
      Enum.map_join(op.grants, " OR ", fn labels ->
        label_checks =
          labels
          |> Enum.sort()
          |> Enum.map_join(" AND ", fn
            {column, nil} -> "#{Mapper.quote_identifier(column)} IS NULL"
            {column, label} -> "#{Mapper.quote_identifier(column)}::text = #{literal(label)}"
          end)

        "(#{label_checks})"
      end)

    ["DELETE FROM #{qualified(op.table)} WHERE #{condition}"]
  end

  def statements(%{op: :delete_role_grants} = op) do
    ["DELETE FROM #{qualified(op.table)}"]
  end

  def statements(%{op: :drop_column} = op) do
    drop_statement =
      "ALTER TABLE #{qualified(op.table)} DROP COLUMN #{Mapper.quote_identifier(op.column)}"

    if op[:revisions] do
      key = literal(op.column)

      [
        ~s|UPDATE #{qualified(op.table)} SET "$revisions" = "$revisions" - #{key} | <>
          ~s|WHERE "$revisions" ? #{key}|,
        drop_statement
      ]
    else
      [drop_statement]
    end
  end

  def statements(%{op: :drop_enum_type} = op) do
    ["DROP TYPE #{qualified(op.enum_type)}"]
  end

  def statements(%{op: :drop_foreign_key} = op) do
    [
      "ALTER TABLE #{qualified(op.table)} " <>
        "DROP CONSTRAINT #{Mapper.quote_identifier(op.constraint)}"
    ]
  end

  # Concurrent only from the migrator's index repair and tail, outside any transaction - see
  # the :create_index clause. IF EXISTS, here and on the rename, only for an op of a migration
  # file: the boot may have dropped the index the op names before the op applies.
  def statements(%{op: :drop_index} = op) do
    concurrently_sql = if op[:concurrently], do: "CONCURRENTLY ", else: ""

    ["DROP INDEX #{concurrently_sql}#{if_exists_sql(op)}#{qualified(op.index)}"]
  end

  # The index keeps enforcing its key under the retired name until the tail drops it, once the
  # index replacing it is built - see the :drop_index clause above for that drop.
  def statements(%{op: :retire_index} = op) do
    ["ALTER INDEX #{qualified(op.index)} RENAME TO #{Mapper.quote_identifier(op.retired)}"]
  end

  def statements(%{op: :drop_table} = op) do
    ["DROP TABLE #{qualified(op.table)}"]
  end

  def statements(%{op: :rebuild_enum_type} = op) do
    old_type = Mapper.fit_identifier([op.enum_type], [], "$old")
    remap = Map.get(op, :remap, [])

    rename_statement =
      "ALTER TYPE #{qualified(op.enum_type)} RENAME TO #{Mapper.quote_identifier(old_type)}"

    create_statement =
      "CREATE TYPE #{qualified(op.enum_type)} AS ENUM " <>
        "(#{Enum.map_join(op.values, ", ", &literal/1)})"

    cast_statements =
      Enum.map(op.columns, fn {table, column} ->
        quoted_column = Mapper.quote_identifier(column)
        type = qualified(op.enum_type)

        "ALTER TABLE #{qualified(table)} " <>
          "ALTER COLUMN #{quoted_column} TYPE #{type} " <>
          "USING #{rebuild_cast(quoted_column, remap)}::#{type}"
      end)

    drop_statement = "DROP TYPE #{qualified(old_type)}"

    Enum.concat([[rename_statement, create_statement], cast_statements, [drop_statement]])
  end

  def statements(%{op: :rename_constraint} = op) do
    [
      "ALTER TABLE #{qualified(op.table)} " <>
        "RENAME CONSTRAINT #{Mapper.quote_identifier(op.from)} " <>
        "TO #{Mapper.quote_identifier(op.to)}"
    ]
  end

  def statements(%{op: :rename_column} = op) do
    rename_statement =
      "ALTER TABLE #{qualified(op.table)} " <>
        "RENAME COLUMN #{Mapper.quote_identifier(op.from)} " <>
        "TO #{Mapper.quote_identifier(op.to)}"

    if op[:revisions] do
      from = literal(op.from)

      [
        rename_statement,
        ~s|UPDATE #{qualified(op.table)} SET "$revisions" = ("$revisions" - #{from}) | <>
          ~s/|| jsonb_build_object(#{literal(op.to)}, "$revisions" -> #{from}) / <>
          ~s|WHERE "$revisions" ? #{from}|
      ]
    else
      [rename_statement]
    end
  end

  def statements(%{op: :rename_enum_type} = op) do
    ["ALTER TYPE #{qualified(op.from)} RENAME TO #{Mapper.quote_identifier(op.to)}"]
  end

  def statements(%{op: :rename_enum_value} = op) do
    [
      "ALTER TYPE #{qualified(op.enum_type)} " <>
        "RENAME VALUE #{literal(op.from)} TO #{literal(op.to)}"
    ]
  end

  def statements(%{op: :rename_index} = op) do
    [
      "ALTER INDEX #{if_exists_sql(op)}#{qualified(op.from)} " <>
        "RENAME TO #{Mapper.quote_identifier(op.to)}"
    ]
  end

  def statements(%{op: :rename_table} = op) do
    ["ALTER TABLE #{qualified(op.from)} RENAME TO #{Mapper.quote_identifier(op.to)}"]
  end

  def statements(%{op: :widen_to_many} = op) do
    [
      "INSERT INTO #{qualified(op.join_table)} " <>
        ~s{("source_id", "target_id") } <>
        "SELECT #{Mapper.quote_identifier("id")}, #{Mapper.quote_identifier(op.column)} " <>
        "FROM #{qualified(op.table)} " <>
        "WHERE #{Mapper.quote_identifier(op.column)} IS NOT NULL"
    ]
  end

  defp column_definition(name, definition) do
    null_part = if definition.null, do: "", else: " NOT NULL"

    "#{Mapper.quote_identifier(name)} #{column_type(definition)}#{null_part}"
  end

  defp column_order_key("id"), do: {0, "id"}

  defp column_order_key("created_at"), do: {2, "created_at"}

  defp column_order_key("server_created_at"), do: {2, "server_created_at"}

  defp column_order_key("server_created_seq"), do: {2, "server_created_seq"}

  defp column_order_key("server_updated_at"), do: {2, "server_updated_at"}

  defp column_order_key("server_updated_seq"), do: {2, "server_updated_seq"}

  defp column_order_key("updated_at"), do: {2, "updated_at"}

  # After the timestamps rather than second, which is where a leading $ would otherwise sort it.
  defp column_order_key("$revisions"), do: {3, "$revisions"}

  defp column_order_key(name), do: {1, name}

  defp column_type(definition) do
    collate_part =
      if definition.collation do
        " COLLATE #{Mapper.quote_identifier(definition.collation)}"
      else
        ""
      end

    "#{type_sql(definition.type)}#{collate_part}"
  end

  defp count_statement(table, predicate) do
    "SELECT COUNT(*) FROM #{qualified(table)} WHERE #{predicate}"
  end

  defp delete_action(:no_action), do: "NO ACTION"

  defp delete_action(:restrict), do: "RESTRICT"

  defp if_exists_sql(op) do
    if op[:if_exists], do: "IF EXISTS ", else: ""
  end

  defp literal(value) do
    "'#{String.replace(value, "'", "''")}'"
  end

  defp not_null_part([]), do: ""

  defp not_null_part(columns) do
    " WHERE " <> Enum.map_join(columns, " AND ", &"#{Mapper.quote_identifier(&1)} IS NOT NULL")
  end

  defp qualified(name) do
    "#{Mapper.quote_identifier(Mapper.data_schema())}.#{Mapper.quote_identifier(name)}"
  end

  defp rebuild_cast(quoted_column, []) do
    "#{quoted_column}::text"
  end

  # The searched form rather than the simple one, because a scoped entry conditions on a
  # SECOND column and CASE <expr> WHEN <value> can only compare the one. First match wins,
  # so the sort puts scoped branches before the unscoped branch for the same value - the
  # unscoped one would otherwise swallow every row the scoped one meant to single out.
  defp rebuild_cast(quoted_column, remap) do
    branches =
      remap
      |> Enum.sort_by(&{&1.from, &1.scope == nil, &1.to})
      |> Enum.map_join(" ", &remap_branch(&1, quoted_column))

    "(CASE #{branches} ELSE #{quoted_column}::text END)"
  end

  defp remap_branch(%{scope: nil} = entry, quoted_column) do
    "WHEN #{quoted_column}::text = #{literal(entry.from)} THEN #{literal(entry.to)}"
  end

  # The scope column is compared as text, because PostgreSQL would read the literal as a value
  # of the column's enum type, and refuses one the same transaction added.
  defp remap_branch(%{scope: {column, value}} = entry, quoted_column) do
    "WHEN #{quoted_column}::text = #{literal(entry.from)} " <>
      "AND #{Mapper.quote_identifier(column)}::text = #{literal(value)} " <>
      "THEN #{literal(entry.to)}"
  end

  defp type_sql(type) when type in @builtin_types, do: type

  defp type_sql(enum_type), do: qualified(enum_type)
end
