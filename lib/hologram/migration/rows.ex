defmodule Hologram.Migration.Rows do
  @moduledoc false

  # What a migration does to rows, worked out in Elixir on rows given as plain maps, for an app's
  # tests of its migrations: no table is read or written.
  #
  # A row is a map of its fields by atom, values native. A to-one is its reference `<name>_id`, or
  # the related row under `<name>` (a map or nil), a to-many a list of rows under its name, and the
  # rows of another type whose to-one points at the row a list under `{Type, ref}`. The given rows
  # become a graph of typed rows, each op of the migration is applied in file order to every row of
  # its type in the graph, and the graph is turned back into plain maps holding the fields given,
  # renamed, plus the ones the migration adds, minus the ones it deletes.

  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Migration.Value
  alias Hologram.Mutation.Translation.Fill

  @type context :: %{model: %{atom => any}, steps: list(History.step())}

  @type row :: %{optional(atom | {module, atom}) => any}

  # The graph holds its rows by a key of its own, and the key the next row takes. A row of it holds
  # its type, the fields it gives back, the ones only the graph reads - an id given to a row that
  # has none, a reference worked out from a nested row - and its nested rows by relationship name
  # or `{Type, ref}`, each `{:one, key}` (the key nil for a nil row) or `{:many, keys}`.

  # The ops that change no stored value.
  @passing_ops [
    :add_enum_value,
    :add_role,
    :add_unique,
    :create_entity_type,
    :create_role,
    :delete_role,
    :delete_role_grants,
    :delete_unique,
    :rename_role,
    :reorder_enum_values,
    :set_user_entity_type,
    :update_role
  ]

  @system_fields Enum.map(Entity.system_attributes(), &elem(&1, 0))

  @doc """
  Returns the context of the migration of the given version among the given migrations, as
  `Hologram.Migration.Loader.list!/0` gives them: the model right before it, folded file by file
  from every earlier migration, and its steps (see `Hologram.Migration.History.chunk_steps/2`).

  Raises `Hologram.MisuseError` when a migration at or before it is a draft, and `ArgumentError`
  when none has the version.
  """
  @spec context(list(%{atom => any}), String.t()) :: context
  def context(migrations, version) do
    through = Enum.filter(migrations, &(&1.version <= version))

    Enum.each(through, &refuse_draft!/1)

    case Enum.split(through, -1) do
      {earlier, [%{version: ^version} = migration]} ->
        model = Enum.reduce(earlier, Model.empty(), &Model.fold(&2, &1.ops))

        # The file's own checks, which folding it op by op leaves out.
        Model.fold(model, migration.ops)

        {steps, _model} =
          [migration]
          |> History.chunks()
          |> Enum.flat_map_reduce(model, &History.chunk_steps/2)

        %{model: model, steps: steps}

      _no_migration ->
        raise ArgumentError, "there is no migration of version #{version}"
    end
  end

  @doc """
  Returns the given row of the given type as the migration of the given context leaves it, or
  `:deleted` when the migration deletes the type. The type and the row are spelled as the model
  right before the migration has them.

  Raises `ArgumentError` for a type that model doesn't have, or a field its type doesn't have
  there.
  """
  @spec migrate(context, module, row) :: row | :deleted
  def migrate(context, entity_type, row) when is_map(row) do
    {top, given} = put_row(%{next: 0, nodes: %{}}, context.model, entity_type, row, %{})

    migrated = Enum.reduce(context.steps, given, &apply_step/2)

    if Map.has_key?(migrated.nodes, top), do: strip(migrated, top), else: :deleted
  end

  def migrate(_context, _entity_type, row) do
    raise ArgumentError, "expected a row as a map, got: #{inspect(row)}"
  end

  defp refuse_draft!(migration) do
    if Enum.any?(migration.ops, &(&1.op == :resolve!)) do
      raise Hologram.MisuseError,
        message:
          "migration #{migration.version} is a draft - resolve its questions before testing " <>
            "the migrations from it on"
    end
  end

  # Adds the given row of the given type to the graph, with the rows nested in it, and returns its
  # key. The implied fields are what the place the row is nested in says of it: the id the
  # reference to it gives, or the reference to the row holding a list of rows pointing at it. A row
  # that doesn't give one holds it for the graph alone, as it does an id when it has none, so
  # references and lists of rows pointing at it work.
  defp put_row(graph, model, entity_type, row, implied) do
    entry = fetch_entity_type!(model, entity_type)
    key = graph.next

    Enum.each(implied, fn {field, value} ->
      case Map.fetch(row, field) do
        {:ok, given} when given != value ->
          raise ArgumentError,
                "#{inspect(field)} of a #{inspect(entity_type)} row is #{inspect(given)}, " <>
                  "but the row it is nested in says #{inspect(value)}"

        _same_or_missing ->
          :ok
      end
    end)

    internal =
      implied
      |> Map.drop(Map.keys(row))
      |> Map.put_new_lazy(:id, &Entity.generate_id/0)
      |> Map.drop(if Map.has_key?(row, :id), do: [:id], else: [])

    # The values first, so a nested to-one row finds the reference given with it.
    {values, nested} =
      row
      |> Enum.map(fn {field, value} ->
        {field_kind(model, entry, entity_type, field), field, value}
      end)
      |> Enum.split_with(fn {kind, _field, _value} -> kind == :value end)

    fields = Map.new(values, fn {:value, field, value} -> {field, value} end)
    valued = %{fields: fields, internal: internal, slots: %{}, type: entity_type}

    {node, filled} =
      Enum.reduce(nested, {valued, %{graph | next: key + 1}}, fn
        {{:one, target, name}, _field, value}, {node, graph} ->
          put_one(node, graph, model, target, name, value)

        {{:many, target}, field, value}, {node, graph} ->
          put_many(node, graph, model, target, field, value)
      end)

    {key, put_in(filled.nodes[key], node)}
  end

  # A nested to-one row is the row its reference points at: the reference given goes with the row,
  # and one not given is worked out from the row, for the graph alone. A row in a `{Type, ref}` list
  # points by `ref` at the row holding the list, so its nested `ref` row is that one.
  defp put_one(node, graph, model, target, name, value) when is_map(value) or is_nil(value) do
    reference_field = reference_field(name)

    case {Map.fetch(node.internal, reference_field), value} do
      {{:ok, _holding_id}, nil} ->
        raise ArgumentError,
              "#{inspect(name)} of a #{inspect(node.type)} row is nil, but the row is in a list " <>
                "of the row it points at by #{inspect(name)}"

      {{:ok, holding_id}, row} ->
        {nested, graph} = put_row(graph, model, target, row, %{id: holding_id})

        {put_in(node.slots[name], {:one, nested}), graph}

      {:error, _row} ->
        put_given_one(node, graph, model, target, name, value)
    end
  end

  defp put_one(node, _graph, _model, _target, name, value) do
    raise ArgumentError,
          "#{inspect(name)} of a #{inspect(node.type)} row is a to-one, given as a row or nil, " <>
            "got: #{inspect(value)}"
  end

  defp put_given_one(node, graph, model, target, name, value) do
    reference_field = reference_field(name)

    case {Map.fetch(node.fields, reference_field), value} do
      {:error, nil} ->
        {put_in(node.slots[name], {:one, nil}), graph}

      {{:ok, nil}, nil} ->
        {put_in(node.slots[name], {:one, nil}), graph}

      {{:ok, reference}, row} when is_nil(reference) or is_nil(row) ->
        raise ArgumentError,
              "#{inspect(reference_field)} of a #{inspect(node.type)} row is " <>
                "#{inspect(reference)}, but the row under #{inspect(name)} is #{inspect(row)}"

      {{:ok, reference}, row} ->
        {nested, graph} = put_row(graph, model, target, row, %{id: reference})

        {put_in(node.slots[name], {:one, nested}), graph}

      {:error, row} ->
        {nested, graph} = put_row(graph, model, target, row, %{})
        node = put_in(node.slots[name], {:one, nested})

        {put_in(node.internal[reference_field], row_id(graph.nodes[nested])), graph}
    end
  end

  # The rows of a list under `{Type, ref}` point at the row holding it by their reference.
  defp put_many(node, graph, model, target, field, rows) when is_list(rows) do
    implied =
      case field do
        {_type, ref} -> %{reference_field(ref) => row_id(node)}
        _to_many -> %{}
      end

    {keys, graph} =
      Enum.map_reduce(rows, graph, fn
        row, graph when is_map(row) ->
          refuse_unnamed_holder!(node, target, field, row)
          put_row(graph, model, target, row, implied)

        row, _graph ->
          raise ArgumentError,
                "#{inspect(field)} of a #{inspect(node.type)} row holds rows as maps, got: " <>
                  inspect(row)
      end)

    {put_in(node.slots[field], {:many, keys}), graph}
  end

  defp put_many(node, _graph, _model, _target, field, value) do
    raise ArgumentError,
          "#{inspect(field)} of a #{inspect(node.type)} row is a list of rows, got: " <>
            inspect(value)
  end

  # A row of a `{Type, ref}` list that names the row it points at needs the row holding the list
  # to give that id, rather than the one the graph gives it.
  defp refuse_unnamed_holder!(%{fields: %{id: _id}}, _target, _field, _row), do: :ok

  defp refuse_unnamed_holder!(node, target, {_type, ref} = field, row) do
    reference_field = reference_field(ref)

    named =
      case row do
        %{^reference_field => id} -> {reference_field, id}
        %{^ref => %{id: id}} -> {ref, id}
        _unnamed -> nil
      end

    case named do
      nil ->
        :ok

      {given, nil} ->
        raise ArgumentError,
              "a #{inspect(target)} row under #{inspect(field)} gives #{inspect(given)} nil, " <>
                "but it points at the #{inspect(node.type)} row holding it"

      {given, id} ->
        raise ArgumentError,
              "a #{inspect(target)} row under #{inspect(field)} gives #{inspect(given)} " <>
                "#{inspect(id)}, but the #{inspect(node.type)} row holding it gives no :id - " <>
                "give it :id #{inspect(id)}"
    end
  end

  defp refuse_unnamed_holder!(_node, _target, _field, _row), do: :ok

  # What a field of a row of the given type is at the model's point: a value, a nested to-one row
  # or a list of rows.
  defp field_kind(model, entry, entity_type, {type, ref} = field) when is_atom(type) do
    with %{relationships: relationships} <- model.entity_types[type],
         {^ref, ^entity_type, _opts} <- List.keyfind(relationships, ref, 0) do
      {:many, type}
    else
      _no_reference -> refuse_field!(entry, entity_type, field)
    end
  end

  defp field_kind(_model, entry, entity_type, field) when is_atom(field) do
    cond do
      field in @system_fields ->
        :value

      List.keymember?(entry.attributes, field, 0) ->
        :value

      true ->
        relationship_kind(entry, entity_type, field)
    end
  end

  defp field_kind(_model, entry, entity_type, field), do: refuse_field!(entry, entity_type, field)

  defp relationship_kind(entry, entity_type, field) do
    case List.keyfind(entry.relationships, field, 0) do
      {_name, [target], _opts} ->
        {:many, target}

      {name, target, _opts} ->
        {:one, target, name}

      nil ->
        if Enum.any?(entry.relationships, &to_one_reference?(&1, field)),
          do: :value,
          else: refuse_field!(entry, entity_type, field)
    end
  end

  defp to_one_reference?({_name, [_target], _opts}, _field), do: false

  defp to_one_reference?({name, _target, _opts}, field), do: reference_field(name) == field

  defp refuse_field!(_entry, entity_type, field) do
    raise ArgumentError,
          "#{inspect(entity_type)} has no field #{inspect(field)} right before the migration - " <>
            "a row is given in the shape the model has there"
  end

  defp fetch_entity_type!(model, entity_type) do
    case model.entity_types do
      %{^entity_type => entry} ->
        entry

      _missing ->
        raise ArgumentError,
              "there is no entity type #{inspect(entity_type)} right before the migration"
    end
  end

  defp row_id(node), do: Map.get(node.fields, :id, node.internal[:id])

  # A name of the model, of which there are few.
  # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
  defp reference_field(name), do: :"#{name}_id"

  defp apply_step({%{op: op}, _pre_model, _post_model, _chunk_model}, graph)
       when op in @passing_ops,
       do: graph

  defp apply_step(
         {%{op: :add_attribute} = op, _pre_model, _post_model, _chunk_model} = step,
         graph
       ) do
    value = filled_value(step)

    update_rows(graph, op.entity_type, &put_in(&1.fields[op.name], value))
  end

  defp apply_step(
         {%{op: :add_relationship} = op, _pre_model, _post_model, _chunk_model} = step,
         graph
       ) do
    case op.type do
      [_target] ->
        update_rows(graph, op.entity_type, &put_in(&1.slots[op.name], {:many, []}))

      _target ->
        value = filled_value(step)

        update_rows(graph, op.entity_type, &put_in(&1.fields[reference_field(op.name)], value))
    end
  end

  defp apply_step({%{op: :delete_attribute} = op, _pre_model, _post_model, _chunk_model}, graph) do
    update_rows(graph, op.entity_type, &drop_field(&1, op.name))
  end

  defp apply_step({%{op: :delete_entity_type} = op, _pre_model, _post_model, _chunk_model}, graph) do
    deleted = op.entity_type

    nodes =
      for {key, node} <- graph.nodes, node.type != op.entity_type, into: %{} do
        {key, drop_slots(node, fn slot -> match?({^deleted, _ref}, slot) end)}
      end

    %{graph | nodes: nodes}
  end

  defp apply_step(
         {%{op: :delete_relationship} = op, _pre_model, _post_model, _chunk_model},
         graph
       ) do
    graph
    |> update_rows(op.entity_type, fn node ->
      node
      |> drop_field(reference_field(op.name))
      |> drop_slots(&(&1 == op.name))
    end)
    |> update_all_rows(&drop_slots(&1, fn slot -> slot == {op.entity_type, op.name} end))
  end

  defp apply_step({%{op: :rename_attribute} = op, _pre_model, _post_model, _chunk_model}, graph) do
    update_rows(graph, op.entity_type, &rename_field(&1, op.from, op.to))
  end

  defp apply_step({%{op: :rename_entity_type} = op, _pre_model, _post_model, _chunk_model}, graph) do
    update_all_rows(graph, fn node ->
      node = if node.type == op.from, do: %{node | type: op.to}, else: node

      rename_slots(node, fn
        {type, ref} when type == op.from -> {op.to, ref}
        slot -> slot
      end)
    end)
  end

  defp apply_step(
         {%{op: :rename_relationship} = op, _pre_model, _post_model, _chunk_model},
         graph
       ) do
    graph
    |> update_rows(op.entity_type, fn node ->
      node
      |> rename_field(reference_field(op.from), reference_field(op.to))
      |> rename_slots(&if(&1 == op.from, do: op.to, else: &1))
    end)
    |> update_all_rows(fn node ->
      rename_slots(
        node,
        &if(&1 == {op.entity_type, op.from}, do: {op.entity_type, op.to}, else: &1)
      )
    end)
  end

  defp apply_step({%{op: kind} = op, pre_model, post_model, _chunk_model}, graph)
       when kind in [:update_attribute, :update_relationship] do
    if changes_values?(op, pre_model, post_model), do: not_handled!(op), else: graph
  end

  defp apply_step({op, _pre_model, _post_model, _chunk_model}, _graph), do: not_handled!(op)

  # What an add gives every row: its constant backfill, or the declared default of a required
  # attribute, otherwise nil.
  defp filled_value({op, _pre_model, _post_model, _chunk_model} = step) do
    case Value.fetch_backfill(op) do
      {:ok, %Value{}} ->
        not_handled!(op)

      _constant_or_none ->
        # A declared default is read off the model as written, and stored as a constant is.
        case Fill.of(step) do
          %{backfill: {:constant, value}, type: type} -> Value.normalize_constant(value, type)
          nil -> nil
        end
    end
  end

  # Whether an update changes a stored value: a backfill, a member turned required, or a new type.
  # A type the op states the member already has changes nothing.
  defp changes_values?(op, pre_model, post_model) do
    {_name, pre_type, pre_opts} = member(pre_model, op)
    {_name, post_type, post_opts} = member(post_model, op)

    Value.fetch_backfill(op) != :error or pre_type != post_type or
      (pre_opts[:optional] == true and post_opts[:optional] != true)
  end

  defp member(model, op) do
    list_key = if op.op == :update_attribute, do: :attributes, else: :relationships

    List.keyfind(model.entity_types[op.entity_type][list_key], op.name, 0)
  end

  defp not_handled!(op) do
    raise ArgumentError,
          "the #{op.op} op at line #{op.line} changes rows in a way not handled yet"
  end

  defp update_rows(graph, entity_type, fun) do
    update_all_rows(graph, fn node ->
      if node.type == entity_type, do: fun.(node), else: node
    end)
  end

  defp update_all_rows(graph, fun) do
    %{graph | nodes: Map.new(graph.nodes, fn {key, node} -> {key, fun.(node)} end)}
  end

  defp drop_field(node, field) do
    %{node | fields: Map.delete(node.fields, field), internal: Map.delete(node.internal, field)}
  end

  defp rename_field(node, from, to) do
    %{
      node
      | fields: rename_key(node.fields, from, to),
        internal: rename_key(node.internal, from, to)
    }
  end

  defp rename_key(map, from, to) do
    case Map.fetch(map, from) do
      {:ok, value} ->
        map
        |> Map.delete(from)
        |> Map.put(to, value)

      :error ->
        map
    end
  end

  defp drop_slots(node, drop?) do
    %{node | slots: Map.reject(node.slots, fn {slot, _rows} -> drop?.(slot) end)}
  end

  defp rename_slots(node, rename) do
    %{node | slots: Map.new(node.slots, fn {slot, rows} -> {rename.(slot), rows} end)}
  end

  # The row of the given key as plain maps, with the rows nested in it that are still in the graph.
  defp strip(graph, key) do
    node = graph.nodes[key]

    Enum.reduce(node.slots, node.fields, fn
      {slot, {:one, nested}}, row ->
        value = if Map.has_key?(graph.nodes, nested), do: strip(graph, nested)

        Map.put(row, slot, value)

      {slot, {:many, keys}}, row ->
        rows = for nested <- keys, Map.has_key?(graph.nodes, nested), do: strip(graph, nested)

        Map.put(row, slot, rows)
    end)
  end
end
