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
  #   * {:refused, table, column} - a required add nothing fills, or a tightening nothing fills
  #     over a column nil in every row, which the migrator refuses over any row; it stays refused
  #     whatever follows
  #   * {:opaque, op, inputs} - written by an op whose values aren't modelled, equal only to the
  #     same op over the same values of its table and the tables its fill reads. The op leaves out
  #     what differs between renders of the same fill: its line, the byte limits, the numbering, the
  #     companions, rules and revision times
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
  alias Hologram.DB.Mapper
  alias Hologram.DB.Schema
  alias Hologram.Migration.Renderer
  alias Hologram.WriteBatch.Translation.Cast

  @type expr :: tuple

  @type table_effects :: %{
          columns: %{String.t() => expr},
          entity_type: module | nil,
          members: %{String.t() => atom},
          refused: list(String.t()),
          required: list({String.t(), expr}),
          row_sets: list(any)
        }

  @type t :: %{String.t() => table_effects}

  @type difference :: %{
          column: String.t(),
          dev: expr | nil,
          entity_type: module | nil,
          member: atom | nil,
          production: expr | nil,
          table: String.t()
        }

  # The ops that change no member value. The grant store's rows, which delete_role_grants deletes and
  # rederive_grant_ids rewrites, hold no member column, and every render of a draft runs them alike.
  @passing_ops [
    :add_foreign_key,
    :create_index,
    :create_table,
    :delete_role_grants,
    :drop_foreign_key,
    :drop_index,
    :fill_companions,
    :rederive_grant_ids,
    :rename_constraint,
    :rename_index,
    :retire_index
  ]

  # The ops writing values this module doesn't model yet: every column they write becomes opaque
  # (see opaque_columns/2).
  @opaque_ops [
    :create_rows,
    :fill_column,
    :rebuild_enum_type,
    :rename_enum_type,
    :rename_enum_value,
    :widen_to_many
  ]

  # The keys of a physical op, at any depth, that differ between renders of the same fill: where the
  # line is, what the column's byte limit and rules are where the chunk ends, how the render numbers
  # its fills and created rows, the companions and the revision times, none of which is a member
  # value of a row that predates the draft.
  @unstable_keys [
    :companions,
    :created_max_bytes,
    :fill_number,
    :line,
    :max_bytes,
    :number,
    :rules,
    :skipped_times,
    :times
  ]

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
  refused the rows holding nil in, by the column they were in, and the row-set changes. Each table
  also names its entity type and the member each column holds.

  Each render is a list of logical ops, rendered one after another as `Hologram.Migrator`
  applies a draft's runs (`validate_filled_adds: true` only for the first), each from the model
  the one before leaves, starting at the given model. The tables are those of the given model's
  mapping, keyed by their names in the model the renders leave, and the columns are the attribute
  and to-one reference columns of that model's mapping.
  """
  @spec of(list(list(%{atom => any})), %{atom => any}) :: t
  def of(renders, model) do
    term =
      model
      |> Mapper.derive_from_model!()
      |> Schema.from_mapping()

    {state, post_model} =
      renders
      |> Enum.with_index()
      |> Enum.reduce({initial_state(term), model}, fn {ops, index}, {state, current} ->
        render = Renderer.render(ops, current, validate_filled_adds: index == 0)
        state = Enum.reduce(render.transactional ++ render.tail, state, &interpret/2)

        {state, render.post_model}
      end)

    effects(state, Mapper.derive_from_model!(post_model))
  end

  @doc """
  Returns whether the rows dev's renders leave equal the ones production's leave, given their
  effects (see `of/2`): no `differences/2` and the same row-set changes.
  """
  @spec same?(t, t) :: boolean
  def same?(dev, production) do
    differences(dev, production) == [] and
      Enum.all?(production, fn {table, production_table} ->
        case dev[table] do
          %{refused: [], row_sets: row_sets} -> row_sets == production_table.row_sets
          _skipped_or_missing -> true
        end
      end)
  end

  @doc """
  Returns every column whose value in the rows dev's renders leave differs from production's,
  given their effects (see `of/2`), with its table, entity type and member. A column whose
  difference is only in what an op read comes after the others, so the columns that cause a
  difference come first. Otherwise they're ordered by table and column.

  A table dev refused a column over held no row when dev ran, so no row of it can differ: it's
  skipped. A value dev required holds a value in every row of dev's database, since dev got past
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

    {own, inherited} =
      (Map.keys(dev) ++ Map.keys(production))
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.flat_map(&table_differences(&1, dev[&1], production[&1], facts))
      |> Enum.split_with(&own_difference?({&1.table, &1.column}, &1.dev, &1.production))

    own ++ inherited
  end

  defp table_differences(_table, %{refused: [_first | _rest]}, _production_table, _facts), do: []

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

    differing
    |> Map.merge(refused)
    |> Enum.sort()
    |> Enum.map(fn {column, production_value} ->
      %{
        column: column,
        dev: dev_columns[column],
        entity_type: table_info(dev_table, production_table, & &1.entity_type),
        member: table_info(dev_table, production_table, & &1.members[column]),
        production: production_value,
        table: table
      }
    end)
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
  # is looked up by that name, which a later rename doesn't change.
  defp own_difference?(column, {:opaque, op, dev_inputs}, {:opaque, op, production_inputs}) do
    written = written_column(op, column)

    input_names(dev_inputs) != input_names(production_inputs) or
      input_value(dev_inputs, written) != input_value(production_inputs, written)
  end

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

  defp assume({:opaque, op, inputs}, facts) do
    inputs =
      Enum.map(inputs, fn {table, columns} ->
        {table, Enum.map(columns, fn {name, expr} -> {name, assume(expr, facts)} end)}
      end)

    {:opaque, op, inputs}
  end

  defp assume(expr, _facts), do: expr

  defp initial_state(term) do
    tables =
      Map.new(term.tables, fn {table, definition} ->
        columns =
          Map.new(definition.columns, fn {column, %{type: type}} ->
            {column, {:orig, table, column, type}}
          end)

        {table,
         %{
           columns: columns,
           entity_type: nil,
           members: %{},
           refused: [],
           required: [],
           row_sets: []
         }}
      end)

    # The columns NOT NULL at the start can't be nil, nor can a value a tightening required.
    non_nil =
      for {table, definition} <- term.tables,
          {column, %{null: false, type: type}} <- definition.columns,
          into: MapSet.new(),
          do: {:orig, table, column, type}

    %{enum_types: term.enum_types, non_nil: non_nil, tables: tables}
  end

  defp effects(state, mapping) do
    for {entity_type, entry} <- mapping,
        %{} = table_effects <- [state.tables[entry.table]],
        into: %{} do
      members = for column <- entry.columns, member <- member(column), into: %{}, do: member

      {entry.table,
       %{
         table_effects
         | columns: Map.take(table_effects.columns, Map.keys(members)),
           entity_type: entity_type,
           members: members
       }}
    end
  end

  # The to-ones are the only relationships an entity table holds a column of.
  defp member(%{name: column, source: {kind, name}}) when kind in [:attribute, :relationship],
    do: [{column, name}]

  defp member(_column), do: []

  # Column definitions hold no default, so a column added without a backfill holds nil in every row
  # that predates it - a declared default the renderer stamps arrives as the backfill.
  defp interpret(%{op: :add_column} = op, state) do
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
      nil -> state
      expr -> alter(op, expr, state)
    end
  end

  defp interpret(%{op: :drop_column} = op, state) do
    update_table(state, op.table, &%{&1 | columns: Map.delete(&1.columns, op.column)})
  end

  defp interpret(%{op: :drop_table} = op, state) do
    %{state | tables: Map.delete(state.tables, op.table)}
  end

  defp interpret(%{op: :rename_column} = op, state) do
    rename = fn column -> if column == op.from, do: op.to, else: column end

    update_table(state, op.table, fn table_effects ->
      columns =
        case Map.pop(table_effects.columns, op.from) do
          {nil, columns} -> columns
          {expr, columns} -> Map.put(columns, op.to, expr)
        end

      %{
        table_effects
        | columns: columns,
          refused: Enum.map(table_effects.refused, rename),
          required:
            Enum.map(table_effects.required, fn {column, expr} -> {rename.(column), expr} end)
      }
    end)
  end

  defp interpret(%{op: :rename_table} = op, state) do
    case Map.pop(state.tables, op.from) do
      {nil, _tables} -> state
      {table_effects, tables} -> %{state | tables: Map.put(tables, op.to, table_effects)}
    end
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

  defp interpret(%{op: kind}, state) when kind in @passing_ops, do: state

  defp interpret(%{op: kind} = op, state) when kind in @opaque_ops do
    written = opaque_columns(op, state)
    tables = Enum.map(written, fn {table, _columns} -> table end)

    # What the op's tables and the tables its fill reads hold right before it.
    inputs =
      for table <- Enum.uniq(tables ++ Map.get(op, :reads, [])),
          %{columns: columns} <- [state.tables[table]],
          do: {table, Enum.sort(columns)}

    expr = {:opaque, stable(op), inputs}

    state =
      Enum.reduce(written, state, fn {table, columns}, state ->
        make_opaque(state, table, columns, expr)
      end)

    case op do
      %{op: :rebuild_enum_type} ->
        %{state | enum_types: Map.put(state.enum_types, op.enum_type, op.values)}

      %{op: :rename_enum_type} ->
        {values, enum_types} = Map.pop(state.enum_types, op.from)
        %{state | enum_types: Map.put(enum_types, op.to, values)}

      _other ->
        state
    end
  end

  defp interpret(op, _state) do
    raise ArgumentError, "row effects don't know the physical op kind #{inspect(op.op)}"
  end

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

  defp add_value(values, %{position: {:before, next}, value: value}),
    do: List.insert_at(values, Enum.find_index(values, &(&1 == next)) || -1, value)

  defp add_value(values, %{value: value}), do: List.insert_at(values, -1, value)

  # The columns the op writes, by table, or :all of a table's. A fill writes its column, a create
  # backfill links the rows it makes from the source table's column, and a rebuild converts the
  # columns it names. Another op writes every column of the table it names, else of every table:
  # an enum type's rename names none. The table a create backfill makes rows in counts whole.
  defp opaque_columns(%{op: :fill_column} = op, _state), do: [{op.table, [op.column]}]

  defp opaque_columns(%{op: :create_rows} = op, _state) do
    targets =
      op.columns
      |> Enum.map(& &1.table)
      |> Enum.uniq()
      |> Enum.map(&{&1, :all})

    [{op.table, [op.column]} | targets]
  end

  defp opaque_columns(%{op: :rebuild_enum_type} = op, _state) do
    op.columns
    |> Enum.group_by(fn {table, _column} -> table end, fn {_table, column} -> column end)
    |> Enum.sort()
  end

  defp opaque_columns(%{table: table}, _state), do: [{table, :all}]

  defp opaque_columns(_op, state) do
    state.tables
    |> Map.keys()
    |> Enum.map(&{&1, :all})
  end

  defp make_opaque(state, table, columns, expr) do
    update_table(state, table, fn table_effects ->
      %{
        table_effects
        | columns: Map.new(table_effects.columns, &opaque_column(&1, columns, expr))
      }
    end)
  end

  # A refused column stays refused whatever follows.
  defp opaque_column({_name, {:refused, _table, _column}} = column, _columns, _expr), do: column

  defp opaque_column({name, value}, columns, expr) do
    if columns == :all or name in columns, do: {name, expr}, else: {name, value}
  end

  defp alter(op, expr, state) do
    cond do
      refused?(expr) ->
        state

      not refused_tightening?(op, expr, state) ->
        put_column(state, op.table, op.column, altered(expr, op, state))

      match?({:const, nil, _type}, expr) ->
        refuse(state, op.table, op.column)

      true ->
        state = require_value(state, op.table, op.column, expr)

        put_column(state, op.table, op.column, altered(expr, op, state))
    end
  end

  defp altered(expr, op, state) do
    expr
    |> fill(op, state)
    |> retype(op, state)
  end

  defp require_value(state, table, column, expr) do
    state
    |> Map.update!(:non_nil, &MapSet.union(&1, MapSet.new(non_nil_with_inputs(expr))))
    |> update_table(table, &%{&1 | required: Enum.uniq([{column, expr} | &1.required])})
  end

  # A value that can't be nil, and the values it can't be nil without: a cast of nil is nil.
  defp non_nil_with_inputs({:cast, _type, input} = expr), do: [expr | non_nil_with_inputs(input)]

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

  # Only the tables tracked from the start: another table holds no row that predates the renders.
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

  defp structurally_nil?({:cast, _type, expr}, non_nil), do: nil?(expr, non_nil)

  defp structurally_nil?(_expr, _non_nil), do: true

  defp type_of({:orig, _table, _column, type}), do: type

  defp type_of({:const, _value, type}), do: type

  defp type_of({:fill_nil, expr, _value}), do: type_of(expr)

  defp type_of({:cast, type, _expr}), do: type

  defp type_of(_expr), do: nil

  defp cast(to_type, expr, state) do
    case {type_of(expr), expr} do
      {^to_type, _expr} ->
        expr

      {_from_type, {:const, nil, _type}} ->
        {:const, nil, to_type}

      {from_type, {:const, value, _type}} ->
        case cast_value(value, from_type, to_type, state.enum_types) do
          {:ok, cast} -> {:const, cast, to_type}
          :error -> {:cast, to_type, expr}
        end

      _not_folded ->
        {:cast, to_type, expr}
    end
  end

  # Encoded, cast and decoded, the way `Hologram.Migration.Rows` casts a row's value, and refused
  # where the migrator's pre-flight check refuses it.
  defp cast_value(value, from_sql_type, to_sql_type, enum_types) do
    with {:ok, from_type, from_opts} <- logical_type(from_sql_type, enum_types),
         {:ok, to_type, _to_opts} <- logical_type(to_sql_type, enum_types),
         native = Codec.decode(value, from_type),
         false <- preflight_refuses?(native, from_type, to_type),
         wire = Codec.encode_wire(native, from_type),
         {:ok, cast} <- Cast.value(wire, from_type, to_type, from_opts),
         {:ok, decoded} <- Codec.decode_wire(cast, to_type) do
      {:ok, Codec.encode(decoded, to_type)}
    else
      _refused -> :error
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
