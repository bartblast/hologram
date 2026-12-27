defmodule Hologram.Migration.RowEffects do
  @moduledoc false

  # What a series of migration renders leaves in the rows that existed before them, worked out
  # symbolically for every such row at once: no table is read. Dev applies a draft run by run and
  # production the finalized file whole, and the renderer groups ops into chunks it renders as one
  # diff each, so the two can fill or cast those rows otherwise. Comparing the effects of the two
  # tells whether they do.
  #
  # Each render's physical ops are interpreted in the order the migrator runs them, the
  # transactional ones then the tail. A column's value is an expression over what the row held
  # before:
  #
  #   * {:orig, table, column, type} - what the row held, table and column as named at the start
  #   * {:const, value, type} - a constant, nil included, encoded as the column stores it
  #   * {:fill_nil, expr, value} - expr, with its nils replaced by value
  #   * {:cast, type, expr} - expr cast to the type
  #   * {:remap, %{from => to}, expr} - expr with enum values renamed, holding only the values expr
  #     can hold
  #   * {:computed, term, inputs} - what a computed or Elixir fn fill, or a create backfill, gives
  #     the row, equal only to the same term over the same inputs: the values the fill reads, by
  #     table, as they were right before it. The term is the physical op without what differs
  #     between renders of the same fill: its line, the byte limits, the numbering, the companions,
  #     rules, revision times and the mapping it carries
  #   * {:refused, table, column} - a required add nothing fills, or a tightening nothing fills
  #     over a column nil in every row, which the migrator refuses over any row; it stays refused
  #     whatever follows
  #   * {:opaque, op, inputs} - written by an op whose values aren't modelled, equal only to the
  #     same op over the same values of the tables it writes: a rebuild remapping an enum's values
  #     only in the rows another column singles out, which only the grant store's role takes
  #
  # The rows a create backfill makes in a table the draft creates are that table's rows, so their
  # columns are tracked from then on like any other's. Rows it makes in a table holding rows already,
  # and the rows a later create backfill makes there, are a group of their own, kept as a table of
  # its own under {table, n}, n counting the table's groups in the order they're made: every op on
  # the table applies to each group too. Which rows a create makes is a change of the row set of the
  # table it made them in, or of their group's: the op over the values it read. The rows a to-one
  # widened to a to-many moves into its join table are tracked by the reference value they take, as
  # a group of the join table for the rows a group holds.
  #
  # A tightening nothing fills over a column that can hold nil is refused only over the rows holding
  # it, so the rows that get past it hold a value there: the column keeps its value, which is noted
  # as one that can't be nil from then on, and among the table's required values. So is the value a
  # cast that can't be nil casts from: a cast of nil is nil.
  #
  # The rows meant are the ones that predate the draft, as the draft's ops leave them. Values the app
  # writes into them between dev's runs aren't modelled: the comparison is about what the draft does
  # to those rows, so what a tightening dev got past proves is taken to hold of the rows as they
  # were before the draft.
  #
  # Types are the SQL types the physical ops carry. The expressions are simplified as they're built,
  # so equal effects reached by different op shapes compare equal.

  alias Hologram.DB.Codec
  alias Hologram.DB.DDL
  alias Hologram.DB.Mapper
  alias Hologram.DB.Schema
  alias Hologram.Migration.Renderer
  alias Hologram.WriteBatch.Translation.Cast

  @type expr :: tuple

  @type table_effects :: %{
          optional(:refused_keys) => list(table_key),
          columns: %{String.t() => expr},
          entity_type: module | nil,
          members: %{String.t() => atom},
          refused: list(String.t()),
          required: list({String.t(), expr}),
          row_sets: list(tuple)
        }

  @type table_key :: String.t() | {String.t(), non_neg_integer} | {String.t(), :dropped}

  @type t :: %{table_key => table_effects}

  @type difference :: %{
          column: String.t() | nil,
          dev: expr | list(any) | nil,
          entity_type: module | nil,
          member: atom | nil,
          production: expr | list(any) | nil,
          table: table_key
        }

  # The ops that change no member value. The grant store's rows, which delete_grants and
  # delete_role_grants delete and rederive_grant_ids rewrites, hold no member column, and every
  # render of a draft deletes and rewrites the same ones.
  @passing_ops [
    :add_foreign_key,
    :create_index,
    :delete_grants,
    :delete_role_grants,
    :drop_foreign_key,
    :drop_index,
    :fill_companions,
    :rederive_grant_ids,
    :rename_constraint,
    :rename_index,
    :retire_index
  ]

  # The keys of a physical op, at any depth, that differ between renders of the same fill: where the
  # line is, what the column's byte limit and rules are where the chunk ends, how the render numbers
  # its fills and created rows, the companions, the revision times and whether a link keeps one, the
  # mapping and entry the chunk ends with, whether a fill is checked to leave no nil, and whose role
  # a rebuild renames and whether a rename above it moved grants, for its preflight, none of which
  # is a member value of a row that predates the draft. A required fill that left a nil would have
  # stopped the render that ran it.
  @unstable_keys [
    :companions,
    :created_max_bytes,
    :entry,
    :fill_number,
    :grants_relabeled,
    :line,
    :link_kept,
    :mapping,
    :max_bytes,
    :number,
    :renamed_role_of,
    :required,
    :rules,
    :skipped_times,
    :times
  ]

  # The ops on a table that apply to the groups of rows created in it as well.
  @group_ops [
    :add_column,
    :alter_column,
    :create_rows,
    :drop_column,
    :fill_column,
    :rename_column,
    :widen_to_many
  ]

  # A $n parameter of a create backfill's SQL.
  @param_regex ~r/\$(\d+)/

  @logical_types %{
    "boolean" => :boolean,
    "date" => :date,
    "float8" => :float,
    "int8" => :integer,
    "jsonb" => :map,
    "text" => :string,
    "time" => :time,
    "timestamptz" => :datetime,
    "uuid" => :uuid
  }

  @doc """
  Returns what the given renders leave in the rows that existed before them, by table: the final
  value of every member column, the columns a render refused over any row, the values a render
  refused the rows holding nil in, by the column they were in, and the row-set changes: which rows
  a create backfill made. Each table also names its entity type and the member each column holds.
  The rows a create backfill made in a table holding rows already are a group, keyed by the table
  and the group's number, with the table's entity type and members.

  Each render is a list of logical ops, rendered one after another as `Hologram.Migrator`
  applies a draft's runs (`validate_filled_adds: true` only for the first), each from the model
  the one before leaves, starting at the given model. The tables are those of the given model's
  mapping, the tables the renders create that a create backfill makes rows in and the join tables
  a widened to-one moves rows into, keyed by their names in the model the renders leave. The columns
  are the attribute and to-one reference columns of that model's mapping, and a join table's
  target_id. A table the renders drop, which the migrator checks the ops before the drop over, is
  kept as `{table, :dropped}`, by its name when dropped, with no columns, when a render refused a
  column over it or required a value in it, with its entity type and, as `:refused_keys`, the
  table and groups a render refused a column over, by the names they had when dropped.
  """
  @spec of(list(list(%{atom => any})), %{atom => any}) :: t
  def of(renders, model) do
    mapping = Mapper.derive_from_model!(model)
    term = Schema.from_mapping(mapping)

    {state, post_model} =
      renders
      |> Enum.with_index()
      |> Enum.reduce({initial_state(term, mapping), model}, fn {ops, index}, {state, current} ->
        render = Renderer.render(ops, current, validate_filled_adds: index == 0)
        state = Enum.reduce(render.transactional ++ render.tail, state, &interpret_with_groups/2)

        {state, render.post_model}
      end)

    effects(state, Mapper.derive_from_model!(post_model))
  end

  @doc """
  Returns whether the given ops leave the rows that existed before them as the other given ops do,
  each rendered whole from the given model (see `of/2`), the first taken for dev's (see `same?/2`).
  Elixir fn fills are compared by the function's name only, so whether their code is the same is
  the caller's to check.
  """
  @spec same_rows?(list(%{atom => any}), list(%{atom => any}), %{atom => any}) :: boolean
  def same_rows?(ops, other_ops, model), do: same?(of([ops], model), of([other_ops], model))

  @doc """
  Returns whether the given ops leave the rows that existed before them as the other given ops do,
  as `same_rows?/3` compares them, but with the Elixir fn fills of each compared by the code their
  functions run, given by function name for each side (see
  `Hologram.Migration.HistoryCheck.fn_codes/3`). A function's name follows the fn's place in its
  module, so ops moved or dropped above an fn rename it while its code stays. A fill whose code is
  `:unknown` equals no fill of the other side.
  """
  @spec same_rows?(
          list(%{atom => any}),
          list(%{atom => any}),
          %{atom => any},
          {%{atom => any}, %{atom => any}}
        ) :: boolean
  def same_rows?(ops, other_ops, model, {fn_codes, other_fn_codes}) do
    effects =
      [ops]
      |> of(model)
      |> code_functions(fn_codes, :ops)

    other_effects =
      [other_ops]
      |> of(model)
      |> code_functions(other_fn_codes, :other_ops)

    same?(effects, other_effects)
  end

  @doc """
  Returns whether the rows dev's renders leave equal the ones production's leave, given their
  effects (see `of/2`): no `differences/2`.
  """
  @spec same?(t, t) :: boolean
  def same?(dev, production), do: differences(dev, production) == []

  @doc """
  Returns every column whose value in the rows dev's renders leave differs from production's,
  given their effects (see `of/2`), with its table, entity type and member. A table whose row-set
  changes differ is in it too, with nil for the column and the member and the two lists of changes
  as the values. A difference only in what an op read comes after the others, so the columns that
  cause a difference come first. Otherwise they're ordered by table and column, a table's row set
  after its columns and its groups after it.

  A table or group dev refused a column over held no row when dev ran, so no row of it can differ:
  it's skipped, and so is one whose rows were made from it. A value dev required holds a value in every row of dev's database, since dev got past
  the step requiring it, so both sides are compared as if it can't be nil. A column production
  refused, or required a value in that can be nil even so, differs with `{:refused, table, column}`
  as production's value: production would refuse rows dev holds.
  """
  @spec differences(t, t) :: list(difference)
  def differences(dev, production) do
    facts =
      dev
      |> Map.values()
      |> Enum.flat_map(& &1.required)
      |> Enum.flat_map(fn {_column, expr} -> non_nil_with_inputs(expr) end)
      |> MapSet.new()

    empty = empty_keys(dev)

    {own, inherited} =
      (Map.keys(dev) ++ Map.keys(production))
      |> Enum.uniq()
      |> Enum.reject(&MapSet.member?(empty, &1))
      |> Enum.sort_by(&key_order/1)
      |> Enum.flat_map(&table_differences(&1, dev[&1], production[&1], facts))
      |> Enum.split_with(&own_difference?({&1.table, &1.column}, &1.dev, &1.production))

    own ++ inherited
  end

  # The tables and groups dev held no row of: the ones it refused a column over, and the ones whose
  # rows were made from one of those, a dropped one by the name it had when they were made. That
  # name isn't skipped itself: a table the draft makes under it later holds rows of its own.
  defp empty_keys(dev) do
    refused = for {key, %{refused: [_first | _rest]}} <- dev, into: MapSet.new(), do: key

    dropped =
      for {_key, %{refused_keys: keys}} <- dev,
          key <- keys,
          not MapSet.member?(refused, key),
          into: MapSet.new(),
          do: key

    sources =
      for {key, %{row_sets: [row_set | _rest]}} <- dev, into: %{}, do: {key, source(row_set)}

    refused
    |> MapSet.union(dropped)
    |> add_made_from_empty(sources)
    |> MapSet.difference(dropped)
  end

  defp add_made_from_empty(empty, sources) do
    made_from_empty =
      for {key, source} <- sources,
          MapSet.member?(empty, source),
          not MapSet.member?(empty, key),
          do: key

    case made_from_empty do
      [] -> empty
      keys -> add_made_from_empty(MapSet.union(empty, MapSet.new(keys)), sources)
    end
  end

  # The table or group the rows of a row set were made from: a create's own inputs come first.
  defp source({:create_rows, _term, [{key, _columns} | _rest]}), do: key

  defp source({:widen_to_many, %{table: key}, []}), do: key

  defp key_order({table, number}), do: {table, number}

  defp key_order(table), do: {table, -1}

  defp table_differences(table, dev_table, production_table, facts) do
    dev_columns = assume_columns(dev_table, facts)
    production_columns = assume_columns(production_table, facts)

    differing =
      (Map.keys(dev_columns) ++ Map.keys(production_columns))
      |> Enum.uniq()
      |> Enum.reject(&(dev_columns[&1] == production_columns[&1]))
      |> Map.new(&{&1, production_columns[&1]})

    refused =
      case production_table do
        %{refused: refused, required: required} ->
          refused_required =
            for {column, expr} <- required, nil?(assume(expr, facts), facts), do: column

          Map.new(refused ++ refused_required, &{&1, {:refused, table, &1}})

        nil ->
          %{}
      end

    entity_type = table_info(dev_table, production_table, & &1.entity_type)

    column_differences =
      differing
      |> Map.merge(refused)
      |> Enum.sort()
      |> Enum.map(fn {column, production_value} ->
        %{
          column: column,
          dev: dev_columns[column],
          entity_type: entity_type,
          member: table_info(dev_table, production_table, & &1.members[column]),
          production: production_value,
          table: table
        }
      end)

    dev_row_sets = assume_row_sets(dev_table, facts)
    production_row_sets = assume_row_sets(production_table, facts)

    row_set_differences =
      if dev_row_sets == production_row_sets do
        []
      else
        [
          %{
            column: nil,
            dev: dev_row_sets,
            entity_type: entity_type,
            member: nil,
            production: production_row_sets,
            table: table
          }
        ]
      end

    Enum.concat(column_differences, row_set_differences)
  end

  defp table_info(dev_table, production_table, fun) do
    Enum.find_value([production_table, dev_table], fn
      nil -> nil
      table_effects -> fun.(table_effects)
    end)
  end

  # Whether the two values of the given column differ other than only in what the same op read
  # from other columns: a difference in what the column itself held before the op is its own. The
  # inputs name the columns as they were when the op ran, so an op naming the one column it writes
  # is looked up by that name, which a later rename doesn't change. Row sets differ on their own
  # unless they're the same changes, each over other values.
  defp own_difference?(column, {kind, term, dev_inputs}, {kind, term, production_inputs})
       when kind in [:computed, :opaque] do
    written = written_column(term, column)

    input_names(dev_inputs) != input_names(production_inputs) or
      input_value(dev_inputs, written) != input_value(production_inputs, written)
  end

  defp own_difference?({_table, nil}, dev_row_sets, production_row_sets)
       when is_list(dev_row_sets) and is_list(production_row_sets) do
    length(dev_row_sets) != length(production_row_sets) or
      dev_row_sets
      |> Enum.zip(production_row_sets)
      |> Enum.any?(fn
        {{kind, term, _dev_inputs}, {kind, term, _production_inputs}} -> false
        _other -> true
      end)
  end

  defp own_difference?(column, {:remap, mapping, dev_expr}, {:remap, mapping, production_expr}),
    do: own_part?(column, dev_expr, production_expr)

  defp own_difference?(
         column,
         {:fill_nil, dev_expr, dev_value},
         {:fill_nil, production_expr, production_value}
       ) do
    own_part?(column, dev_expr, production_expr) or
      own_part?(column, dev_value, production_value)
  end

  defp own_difference?(column, {:cast, type, dev_expr}, {:cast, type, production_expr}),
    do: own_part?(column, dev_expr, production_expr)

  defp own_difference?(_column, _dev, _production), do: true

  defp own_part?(_column, same, same), do: false

  defp own_part?(column, dev, production), do: own_difference?(column, dev, production)

  defp written_column(%{table: table, column: column}, _column), do: {table, column}

  defp written_column(_op, column), do: column

  defp input_value(inputs, {table, column}) do
    Enum.find_value(inputs, fn
      {^table, columns} -> List.keyfind(columns, column, 0)
      _other -> nil
    end)
  end

  defp input_names(inputs) do
    Enum.map(inputs, fn {table, columns} -> {table, Enum.map(columns, &elem(&1, 0))} end)
  end

  defp assume_columns(nil, _facts), do: %{}

  defp assume_columns(table_effects, facts),
    do: Map.new(table_effects.columns, fn {name, expr} -> {name, assume(expr, facts)} end)

  # The expression simplified again, now that the given values can't be nil.
  defp assume({:fill_nil, expr, value}, facts) do
    simplify_fill_nil(assume(expr, facts), assume(value, facts), facts)
  end

  defp assume({:cast, type, expr}, facts), do: {:cast, type, assume(expr, facts)}

  defp assume({:remap, mapping, expr}, facts), do: {:remap, mapping, assume(expr, facts)}

  defp assume({kind, term, inputs}, facts) when kind in [:computed, :opaque],
    do: {kind, term, assume_inputs(inputs, facts)}

  defp assume(expr, _facts), do: expr

  defp assume_inputs(inputs, facts) do
    Enum.map(inputs, fn {table, columns} ->
      {table, Enum.map(columns, fn {name, expr} -> {name, assume(expr, facts)} end)}
    end)
  end

  defp assume_row_sets(nil, _facts), do: []

  defp assume_row_sets(table_effects, facts) do
    Enum.map(table_effects.row_sets, fn {kind, term, inputs} ->
      {kind, term, assume_inputs(inputs, facts)}
    end)
  end

  # A table names its entity type from the start, for the refusals kept when it's dropped.
  defp initial_state(term, mapping) do
    entity_types =
      for {entity_type, entry} <- mapping,
          {table, _members} <- [{entry.table, nil} | join_members(entry)],
          into: %{},
          do: {table, entity_type}

    tables =
      Map.new(term.tables, fn {table, definition} ->
        columns =
          Map.new(definition.columns, fn {column, %{type: type}} ->
            {column, {:orig, table, column, type}}
          end)

        {table, %{new_table(columns, definition.columns) | entity_type: entity_types[table]}}
      end)

    # The columns NOT NULL at the start can't be nil, nor can a value a tightening required.
    non_nil =
      for {table, definition} <- term.tables,
          {column, %{null: false, type: type}} <- definition.columns,
          into: MapSet.new(),
          do: {:orig, table, column, type}

    # The values of each enum type at the start are the ones a row can hold there. The tables the
    # renders create are kept, by their column definitions, until rows are made in them.
    %{
      created: MapSet.new(),
      dropped: %{},
      enum_types: term.enum_types,
      non_nil: non_nil,
      start_enum_types: term.enum_types,
      tables: tables
    }
  end

  defp new_table(columns, definitions) do
    %{
      columns: columns,
      entity_type: nil,
      members: %{},
      refused: [],
      required: [],
      row_sets: [],
      types: Map.new(definitions, fn {column, %{type: type}} -> {column, type} end)
    }
  end

  # An entity's table and the join tables of its to-manys, whose target_id column holds the
  # relationship, each with its groups, and the refusals of the tables dropped.
  defp effects(state, mapping) do
    kept =
      for {entity_type, entry} <- mapping,
          {table, members} <- [{entry.table, entity_members(entry)} | join_members(entry)],
          key <- [table | group_keys(state, table)],
          %{} = table_effects <- [state.tables[key]],
          into: %{} do
        {key,
         table_effects
         |> Map.delete(:types)
         |> Map.merge(%{
           columns: Map.take(table_effects.columns, Map.keys(members)),
           entity_type: entity_type,
           members: members
         })}
      end

    Map.merge(kept, state.dropped)
  end

  defp entity_members(entry),
    do: for(column <- entry.columns, member <- member(column), into: %{}, do: member)

  defp join_members(entry) do
    for join_table <- Map.get(entry, :join_tables, []),
        do: {join_table.name, %{"target_id" => join_table.relationship}}
  end

  # The to-ones are the only relationships an entity table holds a column of.
  defp member(%{name: column, source: {kind, name}}) when kind in [:attribute, :relationship],
    do: [{column, name}]

  defp member(_column), do: []

  # Column definitions hold no default, so a column added without a backfill holds nil in every row
  # that predates it - a declared default the renderer stamps arrives as the backfill.
  defp interpret(%{op: :add_column} = op, state) do
    state = put_type(state, op.table, op.column, op.definition.type)

    cond do
      Map.has_key?(op, :backfill) ->
        put_column(state, op.table, op.column, {:const, op.backfill, op.definition.type})

      Map.has_key?(op, :unfilled) ->
        refuse(state, op.table, op.column)

      true ->
        put_column(state, op.table, op.column, {:const, nil, op.definition.type})
    end
  end

  # The migrator checks a tightening right before the op, over what the column holds then: a fill
  # the op carries, or the computed fill before it, spares it only while the column keeps its type
  # (see `Hologram.DB.Preflight`). The fill comes next, while the column still has its type, then the
  # cast. A change of nullability or default alone changes no value.
  defp interpret(%{op: :alter_column} = op, state) do
    case get_in(state, [:tables, op.table, :columns, op.column]) do
      nil ->
        state

      expr ->
        op
        |> alter(expr, state)
        |> put_type(op.table, op.column, op.after.type)
    end
  end

  defp interpret(%{op: :drop_column} = op, state) do
    update_table(state, op.table, fn table_effects ->
      %{
        table_effects
        | columns: Map.delete(table_effects.columns, op.column),
          types: Map.delete(table_effects.types, op.column)
      }
    end)
  end

  defp interpret(%{op: :create_table} = op, state) do
    %{state | created: MapSet.put(state.created, op.table)}
  end

  # The migrator checks the ops before a table's drop over the rows it holds then, so the refusals
  # of a dropped table and its groups are kept, under the table's name and :dropped.
  defp interpret(%{op: :drop_table} = op, state) do
    keys = [op.table | group_keys(state, op.table)]

    %{
      state
      | created: MapSet.delete(state.created, op.table),
        dropped: keep_refusals(state, op.table, keys),
        tables: Map.drop(state.tables, keys)
    }
  end

  defp interpret(%{op: :rename_column} = op, state) do
    rename = fn column -> if column == op.from, do: op.to, else: column end

    update_table(state, op.table, fn table_effects ->
      %{
        table_effects
        | columns: rename_key(table_effects.columns, op.from, op.to),
          refused: Enum.map(table_effects.refused, rename),
          required:
            Enum.map(table_effects.required, fn {column, expr} -> {rename.(column), expr} end),
          types: rename_key(table_effects.types, op.from, op.to)
      }
    end)
  end

  defp interpret(%{op: :rename_table} = op, state) do
    created =
      if MapSet.member?(state.created, op.from) do
        state.created
        |> MapSet.delete(op.from)
        |> MapSet.put(op.to)
      else
        state.created
      end

    tables =
      state
      |> group_keys(op.from)
      |> Enum.reduce(rename_key(state.tables, op.from, op.to), fn {_from, number} = key, tables ->
        rename_key(tables, key, {op.to, number})
      end)

    %{state | created: created, tables: tables}
  end

  defp interpret(%{op: :add_enum_value} = op, state) do
    %{
      state
      | enum_types: Map.update(state.enum_types, op.enum_type, [op.value], &add_value(&1, op))
    }
  end

  defp interpret(%{op: :create_enum_type} = op, state) do
    %{state | enum_types: Map.put(state.enum_types, op.enum_type, op.values)}
  end

  defp interpret(%{op: :drop_enum_type} = op, state) do
    %{state | enum_types: Map.delete(state.enum_types, op.enum_type)}
  end

  # Only the type's name changes, in every value of the type too.
  defp interpret(%{op: :rename_enum_type, from: from, to: to}, state) do
    rename = &rename_type(&1, from, to)

    tables =
      Map.new(state.tables, fn {table, table_effects} ->
        {table,
         %{
           table_effects
           | columns:
               Map.new(table_effects.columns, fn {name, expr} -> {name, rename.(expr)} end),
             required:
               Enum.map(table_effects.required, fn {name, expr} -> {name, rename.(expr)} end),
             row_sets:
               Enum.map(table_effects.row_sets, fn {kind, term, inputs} ->
                 {kind, term, rename_inputs(inputs, from, to)}
               end),
             types:
               Map.new(table_effects.types, fn {name, type} ->
                 {name, rename_name(type, from, to)}
               end)
         }}
      end)

    %{
      state
      | enum_types: rename_key(state.enum_types, from, to),
        non_nil: MapSet.new(state.non_nil, rename),
        start_enum_types: rename_key(state.start_enum_types, from, to),
        tables: tables
    }
  end

  # It names no table: every column of its type follows the label.
  defp interpret(%{op: :rename_enum_value} = op, state) do
    columns =
      for {table, table_effects} <- state.tables,
          {column, type} <- table_effects.types,
          type == op.enum_type,
          do: {table, column}

    rename = fn values -> Enum.map(values, &if(&1 == op.from, do: op.to, else: &1)) end

    state
    |> remap_columns(columns, %{op.from => op.to})
    |> Map.update!(:enum_types, &Map.replace_lazy(&1, op.enum_type, rename))
  end

  # A rebuild without a remap carries each label over as it is. One remapping only the rows another
  # column singles out leaves the columns it converts opaque.
  defp interpret(%{op: :rebuild_enum_type} = op, state) do
    remap = Map.get(op, :remap, [])

    columns =
      Enum.flat_map(op.columns, fn {table, column} ->
        [{table, column} | Enum.map(group_keys(state, table), &{&1, column})]
      end)

    state =
      if Enum.any?(remap, & &1.scope) do
        opaque(state, op, columns)
      else
        remap_columns(state, columns, Map.new(remap, &{&1.from, &1.to}))
      end

    %{state | enum_types: Map.put(state.enum_types, op.enum_type, op.values)}
  end

  # An Elixir fn reads only its arguments, an SQL expression any column of its table and of the
  # tables it reads. One filling only the nils leaves the other values, which fill_nil/3 says, so
  # the value it computes for a row is the one a fill of every row computes.
  defp interpret(%{op: :fill_column} = op, state) do
    case get_in(state, [:tables, op.table, :columns, op.column]) do
      nil ->
        state

      expr ->
        term =
          op
          |> Map.delete(:nulls_only)
          |> stable()

        computed = {:computed, term, fill_inputs(op, state)}
        value = if op.nulls_only, do: fill_nil(expr, computed, state), else: computed

        put_column(state, op.table, op.column, if(refused?(expr), do: expr, else: value))
    end
  end

  # A create backfill makes rows only for the source rows whose link is nil, which it then points at
  # them. A link holds the new row's id, so only which rows get one tells two links apart. A source
  # table not tracked holds no row to make one for.
  defp interpret(%{op: :create_rows} = op, state) do
    case get_in(state, [:tables, op.table, :columns, op.column]) do
      nil ->
        state

      link ->
        inputs = table_inputs(state, op.table, op.reads)
        which = {:computed, which_rows(op), inputs}

        state
        |> put_column(op.table, op.column, fill_nil(link, which, state))
        |> put_created_rows(op, inputs)
    end
  end

  # The join table the draft creates takes a row for each row whose reference isn't nil, holding the
  # reference's value. For a group's rows, it takes a group of its own.
  defp interpret(%{op: :widen_to_many} = op, state) do
    with %{columns: columns, types: types} = owner <- state.tables[op.table],
         {:ok, reference} <- Map.fetch(columns, op.column),
         {:ok, key} <- join_key(state, op) do
      join_table = %{
        new_table(%{"target_id" => reference}, %{"target_id" => %{type: types[op.column]}})
        | entity_type: owner.entity_type
      }

      join_table =
        if refused?(reference), do: %{join_table | refused: ["target_id"]}, else: join_table

      join_table = %{
        join_table
        | row_sets: [{:widen_to_many, Map.take(op, [:column, :join_table, :table]), []}]
      }

      %{
        state
        | created: MapSet.delete(state.created, op.join_table),
          tables: Map.put(state.tables, key, join_table)
      }
    else
      _untracked -> state
    end
  end

  defp interpret(%{op: kind}, state) when kind in @passing_ops, do: state

  defp interpret(op, _state) do
    raise ArgumentError, "row effects don't know the physical op kind #{inspect(op.op)}"
  end

  # An op on a table, then the same op on each group of rows created in it before.
  defp interpret_with_groups(%{op: kind, table: table} = op, state) when kind in @group_ops do
    keys = group_keys(state, table)

    Enum.reduce(keys, interpret(op, state), &interpret(%{op | table: &1}, &2))
  end

  defp interpret_with_groups(op, state), do: interpret(op, state)

  defp keep_refusals(state, table, keys) do
    dropped = Enum.flat_map(keys, &List.wrap(state.tables[&1]))
    refused = Enum.flat_map(dropped, & &1.refused)
    required = Enum.flat_map(dropped, & &1.required)

    refused_keys =
      for key <- keys, match?(%{refused: [_first | _rest]}, state.tables[key]), do: key

    if refused == [] and required == [] do
      state.dropped
    else
      entity_type = Enum.find_value(dropped, & &1.entity_type)

      Map.update(
        state.dropped,
        {table, :dropped},
        %{
          columns: %{},
          entity_type: entity_type,
          members: %{},
          refused: Enum.sort(Enum.uniq(refused)),
          refused_keys: refused_keys,
          required: Enum.uniq(required),
          row_sets: []
        },
        &%{
          &1
          | refused: Enum.sort(Enum.uniq(&1.refused ++ refused)),
            refused_keys: Enum.uniq(&1.refused_keys ++ refused_keys),
            required: Enum.uniq(&1.required ++ required)
        }
      )
    end
  end

  # The rows made in a table the draft creates are its rows, and in a table tracked already a group.
  defp put_created_rows(state, op, inputs) do
    target = op.entry.table

    cond do
      Map.has_key?(state.tables, target) ->
        key = {target, length(group_keys(state, target))}
        %{state | tables: Map.put(state.tables, key, created_rows(op, inputs))}

      MapSet.member?(state.created, target) ->
        %{
          state
          | created: MapSet.delete(state.created, target),
            tables: Map.put(state.tables, target, created_rows(op, inputs))
        }

      true ->
        state
    end
  end

  # Each column given to the rows made holds what the op computes for it, and every other column
  # nil. Which source rows get one is the row set.
  defp created_rows(op, inputs) do
    nils = Map.new(op.entry.columns, &{&1.name, {:const, nil, &1.sql_type}})
    given = Map.new(op.columns, &{&1.column, {:computed, created_term(op, &1), inputs}})
    definitions = Map.new(op.entry.columns, &{&1.name, %{type: &1.sql_type}})

    %{
      new_table(Map.merge(nils, given), definitions)
      | entity_type: op.fill_target,
        row_sets: [{:create_rows, which_rows(op), inputs}]
    }
  end

  defp join_key(state, op) do
    cond do
      MapSet.member?(state.created, op.join_table) ->
        {:ok, op.join_table}

      is_tuple(op.table) and Map.has_key?(state.tables, op.join_table) ->
        {:ok, {op.join_table, length(group_keys(state, op.join_table))}}

      true ->
        :error
    end
  end

  # The keys the groups of rows created in a table are kept under, in the order they were made.
  defp group_keys(state, table) do
    state.tables
    |> Map.keys()
    |> Enum.filter(&match?({^table, _number}, &1))
    |> Enum.sort()
  end

  # The SQL of one column of the rows made, with the parameters it binds, numbered in the order it
  # binds them: the op binds one list across all its columns.
  defp created_term(op, column) do
    {values, joins, params} = op.sql
    {_name, sql} = List.keyfind(values, column.column, 0)

    numbers =
      @param_regex
      |> Regex.scan(sql, capture: :all_but_first)
      |> Enum.map(fn [number] -> number end)
      |> Enum.uniq()

    renumbered =
      Regex.replace(@param_regex, sql, fn _param, number ->
        "$#{Enum.find_index(numbers, &(&1 == number)) + 1}"
      end)

    used = Enum.map(numbers, &Enum.at(params, String.to_integer(&1) - 1))

    column
    |> stable()
    |> Map.merge(%{joins: joins, params: used, sql: renumbered})
  end

  # What decides which source rows get a row: the given values' SQL with skip_nil, and the link.
  defp which_rows(op) do
    op
    |> stable()
    |> Map.drop([:columns, :enum_uses, :sort_keys, :sql])
  end

  defp fill_inputs(%{arg_columns: arg_columns} = op, state) do
    columns = state.tables[op.table].columns

    [{op.table, Enum.map(arg_columns, fn {name, _type} -> {name, columns[name]} end)}]
  end

  defp fill_inputs(op, state), do: table_inputs(state, op.table, op.reads)

  # What an op's own rows, and the tables it reads with the groups of rows created in them, hold
  # right before it: a row's values are computed from its own and those of the tables read.
  defp table_inputs(state, own, reads) do
    read_keys =
      reads
      |> Enum.map(&table_name/1)
      |> Enum.uniq()
      |> Enum.flat_map(&[&1 | group_keys(state, &1)])

    for key <- Enum.uniq([own | read_keys]),
        %{columns: columns} <- [state.tables[key]],
        do: {key, Enum.sort(columns)}
  end

  defp table_name({table, _number}), do: table

  defp table_name(table), do: table

  # An Elixir fn fill names the migration's own module, which a draft and its finalized file name
  # otherwise, so only the function's name, unique within the module, is kept. The name stands for
  # the fn's place in the module, not its code: whether two modules' fns are the same code is for
  # the caller to check (see `Hologram.Migration.HistoryCheck.same_fn_code?/4`).
  defp stable(%{function: {_module, function}} = map) when is_atom(function) do
    map
    |> Map.put(:function, function)
    |> stable()
  end

  defp stable(map) when is_map(map) and not is_struct(map) do
    map
    |> Map.drop(@unstable_keys)
    |> Map.new(fn {key, value} -> {key, stable(value)} end)
  end

  defp stable(list) when is_list(list), do: Enum.map(list, &stable/1)

  defp stable(term), do: term

  # The effects with each Elixir fn fill's function, which stable/1 left as its name, the code it
  # runs, given by name. An unknown code is tagged with its side, so it equals none of the other's.
  defp code_functions(map, codes, side) when is_map(map) and not is_struct(map) do
    Map.new(map, fn
      {:function, name} when is_atom(name) and is_map_key(codes, name) ->
        {:function, function_code(Map.fetch!(codes, name), side)}

      {key, value} ->
        {key, code_functions(value, codes, side)}
    end)
  end

  defp code_functions(list, codes, side) when is_list(list),
    do: Enum.map(list, &code_functions(&1, codes, side))

  defp code_functions(tuple, codes, side) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> code_functions(codes, side)
    |> List.to_tuple()
  end

  defp code_functions(term, _codes, _side), do: term

  defp function_code(:unknown, side), do: {:unknown, side}

  defp function_code(code, _side), do: {:code, code}

  defp add_value(values, %{position: {:before, next}, value: value}),
    do: List.insert_at(values, Enum.find_index(values, &(&1 == next)) || -1, value)

  defp add_value(values, %{value: value}), do: List.insert_at(values, -1, value)

  defp rename_key(map, from, to) do
    case Map.pop(map, from) do
      {nil, map} -> map
      {value, map} -> Map.put(map, to, value)
    end
  end

  defp rename_name(from, from, to), do: to

  defp rename_name(name, _from, _to), do: name

  defp rename_type({:orig, table, column, type}, from, to),
    do: {:orig, table, column, rename_name(type, from, to)}

  defp rename_type({:const, value, type}, from, to),
    do: {:const, value, rename_name(type, from, to)}

  defp rename_type({:cast, type, expr}, from, to),
    do: {:cast, rename_name(type, from, to), rename_type(expr, from, to)}

  defp rename_type({:fill_nil, expr, value}, from, to),
    do: {:fill_nil, rename_type(expr, from, to), rename_type(value, from, to)}

  defp rename_type({:remap, mapping, expr}, from, to),
    do: {:remap, mapping, rename_type(expr, from, to)}

  defp rename_type({kind, term, inputs}, from, to) when kind in [:computed, :opaque],
    do: {kind, term, rename_inputs(inputs, from, to)}

  defp rename_type(expr, _from, _to), do: expr

  defp rename_inputs(inputs, from, to) do
    Enum.map(inputs, fn {table, columns} ->
      {table, Enum.map(columns, fn {name, expr} -> {name, rename_type(expr, from, to)} end)}
    end)
  end

  defp remap_columns(state, columns, mapping) do
    Enum.reduce(columns, state, fn {table, column}, state ->
      case get_in(state, [:tables, table, :columns, column]) do
        nil -> state
        expr -> put_column(state, table, column, remap(mapping, expr, state))
      end
    end)
  end

  # The columns become the op over what their tables hold right before it. A refused column stays
  # refused.
  defp opaque(state, op, columns) do
    tables =
      columns
      |> Enum.map(fn {table, _column} -> table end)
      |> Enum.uniq()
      |> Enum.sort()

    expr = {:opaque, stable(op), Enum.flat_map(tables, &table_inputs(state, &1, []))}

    Enum.reduce(columns, state, fn {table, column}, state ->
      case get_in(state, [:tables, table, :columns, column]) do
        nil -> state
        {:refused, _table, _column} -> state
        _expr -> put_column(state, table, column, expr)
      end
    end)
  end

  defp alter(op, expr, state) do
    cond do
      refused?(expr) ->
        state

      not refused_tightening?(op, expr, state) ->
        put_altered(state, op, expr)

      match?({:const, nil, _type}, expr) ->
        refuse(state, op.table, op.column)

      true ->
        state
        |> require_value(op.table, op.column, expr)
        |> put_altered(op, expr)
    end
  end

  # A constant every row holds that the cast's pre-flight check refuses is refused over any row.
  defp put_altered(state, op, expr) do
    altered =
      expr
      |> fill(op, state)
      |> retype(op, state)

    case altered do
      :refused -> refuse(state, op.table, op.column)
      altered -> put_column(state, op.table, op.column, altered)
    end
  end

  defp require_value(state, table, column, expr) do
    state
    |> Map.update!(:non_nil, &MapSet.union(&1, MapSet.new(non_nil_with_inputs(expr))))
    |> update_table(table, &%{&1 | required: Enum.uniq([{column, expr} | &1.required])})
  end

  # A value that can't be nil, and the values it can't be nil without: a cast or a remap of nil is
  # nil.
  defp non_nil_with_inputs({kind, _type_or_mapping, input} = expr) when kind in [:cast, :remap],
    do: [expr | non_nil_with_inputs(input)]

  defp non_nil_with_inputs(expr), do: [expr]

  defp fill(expr, %{fill: value} = op, state),
    do: fill_nil(expr, {:const, value, fill_type(op)}, state)

  defp fill(expr, _op, _state), do: expr

  defp retype(expr, %{before: %{type: type}, after: %{type: type}}, _state), do: expr

  defp retype(expr, op, state), do: cast(op.after.type, expr, state)

  defp refused_tightening?(op, expr, state) do
    spared? =
      op.before.type == op.after.type and (Map.has_key?(op, :fill) or Map.has_key?(op, :filled))

    op.before.null and not op.after.null and not spared? and nil?(expr, state.non_nil)
  end

  # The fill the op carries holds a value of the column's new type. It only fills a column that
  # keeps its type: over one that changes it, the tightening is refused unless no row holds nil.
  defp fill_type(op), do: op.after.type

  defp put_column(state, table, column, expr) do
    update_table(state, table, &%{&1 | columns: Map.put(&1.columns, column, expr)})
  end

  defp put_type(state, table, column, type) do
    update_table(state, table, &%{&1 | types: Map.put(&1.types, column, type)})
  end

  defp refuse(state, table, column) do
    update_table(state, table, fn table_effects ->
      refused =
        [column | table_effects.refused]
        |> Enum.uniq()
        |> Enum.sort()

      %{
        table_effects
        | columns: Map.put(table_effects.columns, column, {:refused, table, column}),
          refused: refused
      }
    end)
  end

  # Only the tables tracked: another table holds no row that predates the renders, or that a render
  # made from one.
  defp update_table(state, table, fun) do
    case Map.fetch(state.tables, table) do
      {:ok, table_effects} -> %{state | tables: Map.put(state.tables, table, fun.(table_effects))}
      :error -> state
    end
  end

  defp refused?(expr), do: match?({:refused, _table, _column}, expr)

  defp fill_nil(expr, value, state) do
    if refused?(expr), do: expr, else: simplify_fill_nil(expr, value, state.non_nil)
  end

  defp simplify_fill_nil(expr, value, non_nil) do
    cond do
      not nil?(expr, non_nil) -> expr
      match?({:const, nil, _type}, expr) -> value
      true -> {:fill_nil, expr, value}
    end
  end

  # Whether the expression can be nil in some row, given the values that can't.
  defp nil?(expr, non_nil) do
    not MapSet.member?(non_nil, expr) and structurally_nil?(expr, non_nil)
  end

  defp structurally_nil?({:const, value, _type}, _non_nil), do: is_nil(value)

  defp structurally_nil?({:fill_nil, _expr, value}, non_nil), do: nil?(value, non_nil)

  defp structurally_nil?({kind, _type_or_mapping, expr}, non_nil) when kind in [:cast, :remap],
    do: nil?(expr, non_nil)

  defp structurally_nil?(_expr, _non_nil), do: true

  defp type_of({:orig, _table, _column, type}), do: type

  defp type_of({:const, _value, type}), do: type

  defp type_of({:fill_nil, expr, _value}), do: type_of(expr)

  defp type_of({:cast, type, _expr}), do: type

  defp type_of({:remap, _mapping, expr}), do: type_of(expr)

  defp type_of(_expr), do: nil

  # A remap of a remap is the two composed, and of a constant the constant remapped. It keeps only
  # the values the expression can hold that it renames to another one, so renames that meet the
  # same values compare equal: a label renamed twice is the label renamed once.
  defp remap(_mapping, {:refused, _table, _column} = expr, _state), do: expr

  defp remap(_mapping, {:const, nil, _type} = expr, _state), do: expr

  defp remap(mapping, {:const, value, type}, _state),
    do: {:const, Map.get(mapping, value, value), type}

  defp remap(mapping, {:remap, inner_mapping, expr}, state),
    do: remap(compose(inner_mapping, mapping), expr, state)

  defp remap(mapping, expr, state) do
    held =
      case values(expr, state) do
        :any -> mapping
        values -> Map.take(mapping, values)
      end

    case Map.reject(held, fn {from, to} -> from == to end) do
      empty when empty == %{} -> expr
      renames -> {:remap, renames, expr}
    end
  end

  # The first mapping, then the second: a value the first renames goes on through the second, and
  # one it leaves takes the second's rename.
  defp compose(first, second) do
    second
    |> Map.drop(Map.keys(first))
    |> Map.merge(Map.new(first, fn {from, to} -> {from, Map.get(second, to, to)} end))
  end

  # The non-nil values the expression can hold, or :any. A row holds a value of its column's enum
  # type at the start.
  defp values({:orig, _table, _column, type}, state),
    do: Map.get(state.start_enum_types, type, :any)

  defp values({:const, nil, _type}, _state), do: []

  defp values({:const, value, _type}, _state), do: [value]

  defp values({:fill_nil, expr, value}, state) do
    case {values(expr, state), values(value, state)} do
      {:any, _value_values} -> :any
      {_expr_values, :any} -> :any
      {expr_values, value_values} -> Enum.uniq(expr_values ++ value_values)
    end
  end

  defp values({:remap, mapping, expr}, state) do
    case values(expr, state) do
      :any ->
        :any

      expr_values ->
        expr_values
        |> Enum.map(&Map.get(mapping, &1, &1))
        |> Enum.uniq()
    end
  end

  defp values(_expr, _state), do: :any

  defp cast(to_type, expr, state) do
    case {type_of(expr), expr} do
      {^to_type, _expr} ->
        expr

      {_from_type, {:const, nil, _type}} ->
        {:const, nil, to_type}

      {from_type, {:const, value, _type}} ->
        case cast_value(value, from_type, to_type, state.enum_types) do
          {:ok, cast} -> {:const, cast, to_type}
          :refused -> :refused
          :error -> {:cast, to_type, expr}
        end

      _not_folded ->
        {:cast, to_type, expr}
    end
  end

  # Encoded, cast and decoded, the way `Hologram.Migration.Rows` casts a row's value, and :refused
  # where the migrator's pre-flight check refuses it: a value a data-dependent cast takes but
  # changes, or one it can't take at all, which the check counts too. A value that can't be cast
  # so otherwise is :error.
  defp cast_value(value, from_sql_type, to_sql_type, enum_types) do
    with {:ok, from_type, from_opts} <- logical_type(from_sql_type, enum_types),
         {:ok, to_type, _to_opts} <- logical_type(to_sql_type, enum_types) do
      native = Codec.decode(value, from_type)
      data_dependent? = DDL.cast_class(from_sql_type, to_sql_type) == :data_dependent

      if preflight_refuses?(native, from_type, to_type),
        do: :refused,
        else: cast_native(native, from_type, to_type, from_opts, data_dependent?)
    end
  end

  defp cast_native(native, from_type, to_type, from_opts, data_dependent?) do
    wire = Codec.encode_wire(native, from_type)

    case Cast.value(wire, from_type, to_type, from_opts) do
      {:ok, cast} -> decode_cast(cast, to_type)
      _not_cast when data_dependent? -> :refused
      _not_cast -> :error
    end
  end

  defp decode_cast(cast, to_type) do
    case Codec.decode_wire(cast, to_type) do
      {:ok, decoded} -> {:ok, Codec.encode(decoded, to_type)}
      _not_decoded -> :error
    end
  end

  defp logical_type(sql_type, enum_types) do
    case {@logical_types[sql_type], enum_types[sql_type]} do
      {nil, nil} -> :error
      {nil, labels} -> {:ok, :enum, values: Enum.map(labels, &Codec.decode(&1, :enum))}
      {type, _labels} -> {:ok, type, []}
    end
  end

  # See `Hologram.Migration.Rows`: an instant past midnight cast to a date, and a float with a
  # fraction cast to an integer.
  defp preflight_refuses?(%DateTime{} = datetime, :datetime, :date) do
    time =
      datetime
      |> DateTime.shift_zone!("Etc/UTC")
      |> DateTime.to_time()

    Time.compare(time, ~T[00:00:00]) != :eq
  end

  defp preflight_refuses?(float, :float, :integer) when is_float(float),
    do: Float.floor(float) != float

  defp preflight_refuses?(_value, _from_type, _to_type), do: false
end
