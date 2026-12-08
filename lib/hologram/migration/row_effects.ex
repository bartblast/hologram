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
  #     same op over the same values of its table and the tables its fill reads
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
          refused: list(String.t()),
          required: list(expr),
          row_sets: list(any)
        }

  @type t :: %{String.t() => table_effects}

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

  # The ops writing values this module doesn't model yet: every column of the tables they touch
  # becomes opaque.
  @opaque_ops [
    :create_rows,
    :fill_column,
    :rebuild_enum_type,
    :rename_enum_type,
    :rename_enum_value,
    :widen_to_many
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
  refused the rows holding nil in, and the row-set changes.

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
  effects (see `of/2`).

  A table dev refused a column over held no row when dev ran, so no row of it can differ: it's
  skipped. A value dev required holds a value in every row of dev's database, since dev got past
  the step requiring it, so both sides are compared as if it can't be nil. A table production
  refused a column over, or required a value of that can be nil even so, differs: production would
  refuse rows dev holds.
  """
  @spec same?(t, t) :: boolean
  def same?(dev, production) do
    facts =
      dev
      |> Map.values()
      |> Enum.flat_map(& &1.required)
      |> Enum.flat_map(&non_nil_with_inputs/1)
      |> MapSet.new()

    (Map.keys(dev) ++ Map.keys(production))
    |> Enum.uniq()
    |> Enum.all?(fn table ->
      case {dev[table], production[table]} do
        {%{refused: [_first | _rest]}, _production_table} ->
          true

        {%{} = dev_table, %{} = production_table} ->
          same_table?(dev_table, production_table, facts)

        {dev_table, production_table} ->
          dev_table == production_table
      end
    end)
  end

  defp same_table?(dev, production, facts) do
    production.refused == [] and
      Enum.all?(production.required, &(not nil?(assume(&1, facts), facts))) and
      assume_columns(dev.columns, facts) == assume_columns(production.columns, facts) and
      dev.row_sets == production.row_sets
  end

  defp assume_columns(columns, facts),
    do: Map.new(columns, fn {name, expr} -> {name, assume(expr, facts)} end)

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

        {table, %{columns: columns, refused: [], required: [], row_sets: []}}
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
    for {_entity_type, entry} <- mapping,
        %{} = table_effects <- [state.tables[entry.table]],
        into: %{} do
      members = for column <- entry.columns, member_column?(column), do: column.name

      {entry.table, %{table_effects | columns: Map.take(table_effects.columns, members)}}
    end
  end

  # The to-ones are the only relationships an entity table holds a column of.
  defp member_column?(%{source: {kind, _name}}), do: kind in [:attribute, :relationship]

  defp member_column?(_column), do: false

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
    update_table(state, op.table, fn table_effects ->
      case Map.pop(table_effects.columns, op.from) do
        {nil, _columns} -> table_effects
        {expr, columns} -> %{table_effects | columns: Map.put(columns, op.to, expr)}
      end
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
    tables = opaque_tables(op, state)

    # What the op's tables and the tables its fill reads hold right before it.
    inputs =
      for table <- Enum.uniq(tables ++ Map.get(op, :reads, [])),
          %{columns: columns} <- [state.tables[table]],
          do: {table, Enum.sort(columns)}

    expr = {:opaque, Map.delete(op, :line), inputs}
    state = Enum.reduce(tables, state, &make_opaque(&2, &1, expr))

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

  defp add_value(values, %{position: {:before, next}, value: value}),
    do: List.insert_at(values, Enum.find_index(values, &(&1 == next)) || -1, value)

  defp add_value(values, %{value: value}), do: List.insert_at(values, -1, value)

  # Named by the op, else every table: an enum type's rename names none. Rows made by a create
  # backfill are linked from the source table.
  defp opaque_tables(%{op: :create_rows} = op, _state),
    do: Enum.uniq([op.table | Enum.map(op.columns, & &1.table)])

  defp opaque_tables(%{op: :rebuild_enum_type} = op, _state) do
    op.columns
    |> Enum.map(fn {table, _column} -> table end)
    |> Enum.uniq()
  end

  defp opaque_tables(%{table: table}, _state), do: [table]

  defp opaque_tables(_op, state), do: Map.keys(state.tables)

  defp make_opaque(state, table, expr) do
    update_table(state, table, fn table_effects ->
      %{
        table_effects
        | columns: Map.new(table_effects.columns, fn {name, _expr} -> {name, expr} end)
      }
    end)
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
        state = require_value(state, op.table, expr)

        put_column(state, op.table, op.column, altered(expr, op, state))
    end
  end

  defp altered(expr, op, state) do
    expr
    |> fill(op, state)
    |> retype(op, state)
  end

  defp require_value(state, table, expr) do
    state
    |> Map.update!(:non_nil, &MapSet.union(&1, MapSet.new(non_nil_with_inputs(expr))))
    |> update_table(table, &%{&1 | required: Enum.uniq([expr | &1.required])})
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
