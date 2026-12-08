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

  alias Hologram.DB.Codec
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Entity.Validator
  alias Hologram.Migration.History
  alias Hologram.Migration.Renderer
  alias Hologram.Migration.Value
  alias Hologram.Migration.Value.Check
  alias Hologram.Migration.Value.Evaluator
  alias Hologram.Migration.Value.Resolver
  alias Hologram.WriteBatch.Translation.Cast
  alias Hologram.WriteBatch.Translation.Fill

  @type context :: %{
          model: %{atom => any},
          post_model: %{atom => any},
          chunks: list(list(History.step()))
        }

  @type row :: %{optional(atom | {module, atom}) => any}

  # The graph holds its rows by a key of its own, the key the next row takes, the ids it gave rows
  # that have none, which no fill may read as the row's own, and the fields of rows holding a value
  # already in the type the current chunk leaves them, which no op of the chunk casts again. It also
  # holds the types the migration creates, which hold no rows but the ones it makes, the ids of the
  # rows its create backfills make, and the rows they link, each with the key of the row made under
  # it and the time it was made, and, while rows are put, the rows nested under the `ref` of a row
  # in a `{Type, ref}` list, to merge into the row holding the list. A row of it holds its type,
  # the fields it gives back, the ones only the graph reads - an id given to a row that has none, a
  # reference worked out from a nested row - and its nested rows by relationship name or
  # `{Type, ref}`, each `{:one, key}` (the key nil for a nil row) or `{:many, keys}`.

  # The ops that change no stored value.
  @passing_ops [
    :add_enum_value,
    :add_role,
    :add_unique,
    :create_role,
    :delete_role,
    :delete_role_grants,
    :delete_unique,
    :rename_role,
    :reorder_enum_values,
    :set_user_entity_type,
    :update_role
  ]

  # The rules a filled value is checked against.
  @rule_keys [:format, :in, :length, :max, :max_length, :min, :min_length]

  @system_fields Enum.map(Entity.system_attributes(), &elem(&1, 0))

  @doc """
  Returns the context of the migration of the given version among the given migrations, as
  `Hologram.Migration.Loader.list!/0` gives them: the model right before it, folded file by file
  from every earlier migration, the model right after it, and its steps by chunk (see
  `Hologram.Migration.History.chunk_steps/2`).

  Raises `Hologram.MisuseError` when a migration at or before it is a draft, `ArgumentError`
  when none has the version, and `Hologram.CompileError` where the migrator refuses the file
  whatever its rows hold, such as a constant backfill breaking its attribute's rules (see
  `Hologram.Migration.Renderer.render/2`).
  """
  @spec context(list(%{atom => any}), String.t()) :: context
  def context(migrations, version) do
    through = Enum.filter(migrations, &(&1.version <= version))

    Enum.each(through, &refuse_draft!/1)

    case Enum.split(through, -1) do
      {earlier, [%{version: ^version} = migration]} ->
        model = Enum.reduce(earlier, Model.empty(), &Model.fold(&2, &1.ops))

        # Rendered as the migrator renders it, so a file it refuses is refused here whatever the
        # rows hold. The render folds the file whole, for the file's own checks.
        %{post_model: post_model} = Renderer.render(migration.ops, model)

        # Each computed fill's byte bound, as the migrator renders it.
        bounded = %{migration | ops: Check.put_byte_bounds(migration.ops, model)}

        {chunks, _model} =
          [bounded]
          |> History.chunks()
          |> Enum.map_reduce(model, fn chunk, model ->
            chunk
            |> mark_dropped()
            |> History.chunk_steps(model)
          end)

        %{model: model, post_model: post_model, chunks: chunks}

      _no_migration ->
        raise ArgumentError, "there is no migration of version #{version}"
    end
  end

  # An attribute added or updated, a relationship updated, a to-one added, or an enum value deleted,
  # that a later op of its chunk deletes keeps no column to change, as the migrator drops the column
  # whole and adds any new one the chunk gives the name.
  defp mark_dropped(ops) do
    {marked, _dropped} =
      ops
      |> Enum.reverse()
      |> Enum.map_reduce(MapSet.new(), fn
        %{op: :delete_attribute} = op, dropped ->
          {op, MapSet.put(dropped, {op.entity_type, op.name})}

        %{op: :delete_entity_type} = op, dropped ->
          {op, MapSet.put(dropped, op.entity_type)}

        %{op: :delete_relationship} = op, dropped ->
          {op, MapSet.put(dropped, {op.entity_type, op.name})}

        %{op: :add_relationship, type: type} = op, dropped when not is_list(type) ->
          gone =
            MapSet.member?(dropped, op.entity_type) or
              MapSet.member?(dropped, {op.entity_type, op.name})

          {if(gone, do: Map.put(op, :column_dropped, true), else: op), dropped}

        %{op: op_name} = op, dropped
        when op_name in [
               :add_attribute,
               :update_attribute,
               :update_relationship,
               :delete_enum_value
             ] ->
          name = if op_name == :delete_enum_value, do: op.attribute, else: op.name

          gone =
            MapSet.member?(dropped, op.entity_type) or
              MapSet.member?(dropped, {op.entity_type, name})

          {if(gone, do: Map.put(op, :column_dropped, true), else: op), dropped}

        op, dropped ->
          {op, dropped}
      end)

    Enum.reverse(marked)
  end

  @doc """
  Returns the given row of the given type as the migration of the given context leaves it, or
  `:deleted` when the migration deletes the type. The type and the row are spelled as the model
  right before the migration has them. A row a create backfill makes comes out under the to-one
  that made it, and in the list of rows pointing at each row of the graph its to-ones point at,
  without the id and times it's given. A row nested under `ref` in a `{Type, ref}` list is the row
  holding the list, so its fields merge into that row and come out there.

  Raises `Hologram.MisuseError` for a row the test gets wrong: one that isn't a map, a type that
  model doesn't have, a field its type doesn't have there, a value of the wrong kind for a to-one
  or a to-many, a field a fill reads that the row doesn't give, a row nested under `ref` in a
  `{Type, ref}` list that disagrees with the row holding the list or gives rows of its own, a row
  under a retargeted link that gives no id, or a row a create backfill links given with
  `:server_updated_seq`. Raises `ArgumentError` for a migration whose rows it can't work out: an
  op it doesn't handle yet, one reading a field only the migrator gives a row a create backfill
  makes or links, one pointing a link at a row a create backfill made, or one nesting a row in a
  list the migration fills under it. Raises `RuntimeError` where the migrator would refuse the
  migration over the row: a required member left nil, an Elixir fn backfill returning a value of
  the wrong type, a filled value breaking the attribute's rules or its unique indexes' byte bound,
  a value the column's cast refuses, an enum value deleted while the row holds it, or a to-many
  turned to-one. Neither unique keys across rows nor a reference to a row no table holds, filled
  or retargeted, are checked. What an Elixir fn backfill raises goes through.
  """
  @spec migrate(context, module, row) :: row | :deleted
  def migrate(context, entity_type, row) when is_map(row) and not is_struct(row) do
    {top, given} =
      put_row(
        %{
          chunk_start: nil,
          chunk_typed: MapSet.new(),
          created_types: MapSet.new(),
          generated: MapSet.new(),
          linked: [],
          made_ids: MapSet.new(),
          merges: %{},
          next: 0,
          nodes: %{}
        },
        context.model,
        entity_type,
        row,
        %{}
      )

    migrated =
      context.chunks
      |> Enum.reduce(given, &apply_chunk/2)
      |> stamp_linked()

    if Map.has_key?(migrated.nodes, top), do: strip(migrated, top), else: :deleted
  end

  def migrate(_context, _entity_type, row) do
    raise Hologram.MisuseError, "expected a row as a map, got: #{inspect(row)}"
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
  # references and lists of rows pointing at it work. A row in a `{Type, ref}` list is given the
  # `ref` and the key of the row holding the list, which the row nested under its `ref` is.
  defp put_row(graph, model, entity_type, row, implied, holder \\ nil) do
    entry = fetch_entity_type!(model, entity_type)
    key = graph.next

    Enum.each(implied, fn {field, value} ->
      case Map.fetch(row, field) do
        {:ok, given} when given != value ->
          raise Hologram.MisuseError,
                "#{inspect(field)} of a #{inspect(entity_type)} row is #{inspect(given)}, " <>
                  "but the row it is nested in says #{inspect(value)}"

        _same_or_missing ->
          :ok
      end
    end)

    generated_id =
      if not Map.has_key?(row, :id) and not Map.has_key?(implied, :id),
        do: Entity.generate_id()

    internal =
      implied
      |> Map.drop(Map.keys(row))
      |> then(&if(generated_id, do: Map.put(&1, :id, generated_id), else: &1))

    graph =
      if generated_id,
        do: %{graph | generated: MapSet.put(graph.generated, generated_id)},
        else: graph

    # The values first, so a nested to-one row finds the reference given with it.
    {values, nested} =
      row
      |> Enum.map(fn {field, value} ->
        {field_kind(model, entry, entity_type, field), field, value}
      end)
      |> Enum.split_with(fn {kind, _field, _value} -> kind == :value end)

    fields = Map.new(values, fn {:value, field, value} -> {field, value} end)
    valued = %{fields: fields, internal: internal, slots: %{}, type: entity_type}

    {node, nested_graph} =
      nested
      |> Enum.reduce({valued, %{graph | next: key + 1}}, fn
        {{:one, _target, name}, _field, value}, {node, graph}
        when is_tuple(holder) and elem(holder, 0) == name ->
          {node, put_merge(graph, node, name, elem(holder, 1), value)}

        {{:one, target, name}, _field, value}, {node, graph} ->
          put_one(node, graph, model, target, name, value)

        {{:many, target}, field, value}, {node, graph} ->
          put_many(node, graph, model, target, field, value, key)
      end)
      |> then(fn {node, graph} -> apply_merges(node, graph, model, key) end)

    {key, put_in(nested_graph.nodes[key], node)}
  end

  # A row in a `{Type, ref}` list points by `ref` at the row holding the list, so the row nested
  # under its `ref` is that one: it's merged into it once the holding row is put, rather than made
  # a second row of the same id.
  defp put_merge(graph, node, name, holder_key, row) when is_map(row) and not is_struct(row) do
    %{
      graph
      | merges:
          Map.update(
            graph.merges,
            holder_key,
            [{node.type, name, row}],
            &[{node.type, name, row} | &1]
          )
    }
  end

  defp put_merge(_graph, node, name, _holder_key, nil) do
    raise Hologram.MisuseError,
          "#{inspect(name)} of a #{inspect(node.type)} row is nil, but the row is in a list " <>
            "of the row it points at by #{inspect(name)}"
  end

  defp put_merge(_graph, node, name, _holder_key, value), do: refuse_one!(node, name, value)

  defp apply_merges(node, graph, model, key) do
    case Map.pop(graph.merges, key) do
      {nil, _merges} ->
        {node, graph}

      {merges, rest} ->
        node =
          merges
          |> Enum.reverse()
          |> Enum.reduce(node, &merge_row(&2, graph, model, &1))

        {node, %{graph | merges: rest}}
    end
  end

  # Merges the fields a row nested under `ref` gives into the row holding the list it's in, raising
  # for one that disagrees with what the holding row says.
  defp merge_row(node, graph, model, {pointing_type, ref, row}) do
    entry = fetch_entity_type!(model, node.type)
    known = own_fields(%{graph | generated: MapSet.new()}, node)

    Enum.reduce(row, node, fn {field, value}, node ->
      if field_kind(model, entry, node.type, field) != :value do
        raise Hologram.MisuseError,
              "the #{inspect(node.type)} row under #{inspect(ref)} of a " <>
                "#{inspect(pointing_type)} row gives #{inspect(field)}, but it is the row " <>
                "holding the list, so its nested rows are given there"
      end

      case Map.fetch(known, field) do
        {:ok, ^value} ->
          %{
            node
            | fields: Map.put(node.fields, field, value),
              internal: Map.delete(node.internal, field)
          }

        {:ok, holding} ->
          refuse_merge!(graph, node, {pointing_type, ref}, field, value, holding)

        :error ->
          put_in(node.fields[field], value)
      end
    end)
  end

  defp refuse_merge!(graph, node, {pointing_type, ref}, field, value, holding) do
    # An id the graph gave a row that has none is no value the test knows.
    says =
      if holding in graph.generated,
        do: "points at a row given without an :id",
        else: "says #{inspect(holding)}"

    raise Hologram.MisuseError,
          "#{inspect(field)} of the #{inspect(node.type)} row under #{inspect(ref)} of a " <>
            "#{inspect(pointing_type)} row is #{inspect(value)}, but the row holding the list, " <>
            "which it is, #{says}"
  end

  # A nested to-one row is the row its reference points at: the reference given goes with the row,
  # and one not given is worked out from the row, for the graph alone.
  defp put_one(node, graph, model, target, name, value)
       when (is_map(value) and not is_struct(value)) or is_nil(value) do
    reference_field = reference_field(name)

    case {Map.fetch(node.fields, reference_field), value} do
      {:error, nil} ->
        {put_in(node.slots[name], {:one, nil}), graph}

      {{:ok, nil}, nil} ->
        {put_in(node.slots[name], {:one, nil}), graph}

      {{:ok, reference}, row} when is_nil(reference) or is_nil(row) ->
        raise Hologram.MisuseError,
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

  defp put_one(node, _graph, _model, _target, name, value), do: refuse_one!(node, name, value)

  defp refuse_one!(node, name, value) do
    raise Hologram.MisuseError,
          "#{inspect(name)} of a #{inspect(node.type)} row is a to-one, given as a row or nil, " <>
            "got: #{inspect(value)}"
  end

  # The rows of a list under `{Type, ref}` point at the row holding it by their reference.
  defp put_many(node, graph, model, target, field, rows, key) when is_list(rows) do
    {implied, holder} =
      case field do
        {_type, ref} -> {%{reference_field(ref) => row_id(node)}, {ref, key}}
        _to_many -> {%{}, nil}
      end

    {keys, graph} =
      Enum.map_reduce(rows, graph, fn
        row, graph when is_map(row) and not is_struct(row) ->
          refuse_unnamed_holder!(graph, node, target, field, row)
          put_row(graph, model, target, row, implied, holder)

        row, _graph ->
          raise Hologram.MisuseError,
                "#{inspect(field)} of a #{inspect(node.type)} row holds rows as maps, got: " <>
                  inspect(row)
      end)

    {put_in(node.slots[field], {:many, keys}), graph}
  end

  defp put_many(node, _graph, _model, _target, field, value, _key) do
    raise Hologram.MisuseError,
          "#{inspect(field)} of a #{inspect(node.type)} row is a list of rows, got: " <>
            inspect(value)
  end

  # A row of a `{Type, ref}` list that names the row it points at needs the row holding the list
  # to give that id, itself or through the reference to it, rather than the one the graph gives it.
  defp refuse_unnamed_holder!(_graph, %{fields: %{id: _id}}, _target, _field, _row), do: :ok

  defp refuse_unnamed_holder!(graph, node, target, {_type, ref} = field, row) do
    id = node.internal[:id]

    if id == nil or MapSet.member?(graph.generated, id),
      do: refuse_unnamed_row!(node, target, field, row, reference_field(ref))
  end

  defp refuse_unnamed_holder!(_graph, _node, _target, _field, _row), do: :ok

  defp refuse_unnamed_row!(node, target, {_type, ref} = field, row, reference_field) do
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
        raise Hologram.MisuseError,
              "a #{inspect(target)} row under #{inspect(field)} gives #{inspect(given)} nil, " <>
                "but it points at the #{inspect(node.type)} row holding it"

      {given, id} ->
        raise Hologram.MisuseError,
              "a #{inspect(target)} row under #{inspect(field)} gives #{inspect(given)} " <>
                "#{inspect(id)}, but the #{inspect(node.type)} row holding it gives no :id - " <>
                "give it :id #{inspect(id)}"
    end
  end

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
    raise Hologram.MisuseError,
          "#{inspect(entity_type)} has no field #{inspect(field)} right before the migration - " <>
            "a row is given in the shape the model has there"
  end

  defp fetch_entity_type!(model, entity_type) do
    case model.entity_types do
      %{^entity_type => entry} ->
        entry

      _missing ->
        raise Hologram.MisuseError,
              "there is no entity type #{inspect(entity_type)} right before the migration"
    end
  end

  defp row_id(node), do: Map.get(node.fields, :id, node.internal[:id])

  # A name of the model, of which there are few.
  # sobelow_skip ["DOS.BinToAtom"]
  # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
  defp reference_field(name), do: :"#{name}_id"

  # A chunk that deletes the attribute later drops its column whole, with nothing cast, filled or
  # refused.
  defp apply_step(
         {%{op: op_name, column_dropped: true}, _pre_model, _post_model, _chunk_model},
         graph
       )
       when op_name in [
              :add_attribute,
              :update_attribute,
              :add_relationship,
              :update_relationship,
              :delete_enum_value
            ],
       do: graph

  defp apply_step({%{op: op}, _pre_model, _post_model, _chunk_model}, graph)
       when op in @passing_ops,
       do: graph

  defp apply_step(
         {%{op: :create_entity_type} = op, _pre_model, _post_model, _chunk_model},
         graph
       ) do
    %{graph | created_types: MapSet.put(graph.created_types, op.entity_type)}
  end

  defp apply_step(
         {%{op: :add_attribute} = op, _pre_model, _post_model, _chunk_model} = step,
         graph
       ) do
    fill(graph, step, op.name, false)
  end

  defp apply_step(
         {%{op: :add_relationship} = op, _pre_model, _post_model, _chunk_model} = step,
         graph
       ) do
    case op.type do
      # A row holding only its id that stands in for one the graph holds elsewhere takes the list
      # through that row, so it stays a stand-in.
      [_target] ->
        update_rows(graph, op.entity_type, &put_empty_list(graph, &1, op.name))

      _target ->
        fill(graph, step, reference_field(op.name), false)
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

    # A type renamed to its name later holds rows the table had before the migration.
    %{graph | nodes: nodes, created_types: MapSet.delete(graph.created_types, deleted)}
  end

  defp apply_step(
         {%{op: :delete_relationship} = op, pre_model, _post_model, _chunk_model},
         graph
       ) do
    to_one? = to_one?(pre_model, op)

    graph
    |> update_rows(op.entity_type, fn node ->
      node
      |> then(&if(to_one?, do: drop_field(&1, reference_field(op.name)), else: &1))
      |> drop_slots(&(&1 == op.name))
    end)
    |> update_all_rows(&drop_slots(&1, fn slot -> slot == {op.entity_type, op.name} end))
  end

  defp apply_step({%{op: :rename_attribute} = op, _pre_model, _post_model, _chunk_model}, graph) do
    update_rows(graph, op.entity_type, &rename_field(&1, op.from, op.to))
  end

  defp apply_step({%{op: :rename_entity_type} = op, _pre_model, _post_model, _chunk_model}, graph) do
    graph = %{
      graph
      | created_types: MapSet.new(graph.created_types, &if(&1 == op.from, do: op.to, else: &1))
    }

    update_all_rows(graph, fn node ->
      node = if node.type == op.from, do: %{node | type: op.to}, else: node

      rename_slots(node, fn
        {type, ref} when type == op.from -> {op.to, ref}
        slot -> slot
      end)
    end)
  end

  defp apply_step(
         {%{op: :rename_relationship} = op, pre_model, _post_model, _chunk_model},
         graph
       ) do
    to_one? = to_one?(pre_model, Map.put(op, :name, op.from))

    graph
    |> update_rows(op.entity_type, fn node ->
      node
      |> rename_reference(to_one?, op.from, op.to)
      |> rename_slots(&if(&1 == op.from, do: op.to, else: &1))
    end)
    |> update_all_rows(fn node ->
      rename_slots(
        node,
        &if(&1 == {op.entity_type, op.from}, do: {op.entity_type, op.to}, else: &1)
      )
    end)
  end

  defp apply_step({%{op: :rename_enum_value} = op, _pre_model, _post_model, _chunk_model}, graph) do
    update_rows(graph, op.entity_type, fn node ->
      if Map.get(node.fields, op.attribute) == op.from,
        do: put_in(node.fields[op.attribute], op.to),
        else: node
    end)
  end

  # The migrator refuses a row holding the value only when the chunk removes it from the enum, not
  # when the chunk adds it back, turns the enum into another type or drops the column.
  defp apply_step({%{op: :delete_enum_value} = op, _pre_model, _post_model, chunk_model}, graph) do
    holding =
      graph.nodes
      |> Map.values()
      |> Enum.find(&(&1.type == op.entity_type and Map.get(&1.fields, op.attribute) == op.value))

    if holding && removes_value?(chunk_model, op) do
      raise "the delete_enum_value op at line #{op.line} deletes #{inspect(op.value)} of " <>
              "#{inspect(op.attribute)}, which a #{inspect(holding.type)} row holds"
    end

    graph
  end

  # A value of an attribute retyped is cast as its column was, once per chunk, to the type the
  # chunk leaves. A nil the op makes required is filled after the cast, in the op's type.
  defp apply_step(
         {%{op: :update_attribute} = op, pre_model, post_model, chunk_model} = step,
         graph
       ) do
    {_name, pre_type, pre_opts} = member(pre_model, op)
    {_name, post_type, post_opts} = member(post_model, op)

    graph
    |> then(fn graph ->
      # A type the op states the member already has changes nothing.
      case member(chunk_model, op) do
        {_name, chunk_type, _opts} when pre_type != post_type ->
          cast_rows(graph, op, {pre_type, cast_opts(graph.chunk_start, op, pre_opts)}, chunk_type)

        _same_type ->
          graph
      end
    end)
    |> fill_update(step, op.name, pre_opts, post_opts)
  end

  # A retargeted link keeps the ids it holds, now of rows of the new target, and a widened to-one's
  # reference becomes its one link.
  defp apply_step(
         {%{op: :update_relationship} = op, pre_model, post_model, _chunk_model} = step,
         graph
       ) do
    {_name, pre_type, pre_opts} = member(pre_model, op)
    {_name, post_type, post_opts} = member(post_model, op)

    graph
    |> then(fn graph ->
      if target(pre_type) != target(post_type),
        do: retarget_rows(graph, op, target(pre_type), post_type),
        else: graph
    end)
    |> then(fn graph ->
      if is_list(post_type) and not is_list(pre_type),
        do: widen_rows(graph, op, target(post_type)),
        else: graph
    end)
    |> fill_update(step, reference_field(op.name), pre_opts, post_opts)
  end

  defp apply_step({op, _pre_model, _post_model, _chunk_model}, _graph), do: not_handled!(op)

  # A backfill on an update, or the declared default of a to-one or attribute turned required,
  # fills only the rows holding nil.
  defp fill_update(
         graph,
         {op, _pre_model, post_model, _chunk_model} = step,
         field,
         pre_opts,
         post_opts
       ) do
    to_many? = match?({_name, [_target], _opts}, member(post_model, op))

    # A column the chunk started required holds no nil to fill, whatever an op of it loosens on
    # the way, as the migrator renders the chunk as one change.
    if not to_many? and not required?(graph.chunk_start, op) and
         (Value.fetch_backfill(op) != :error or
            (pre_opts[:optional] == true and post_opts[:optional] != true)),
       do: fill(graph, step, field, true),
       else: graph
  end

  # The fields cast earlier in the chunk are cast in no other op of it. Each chunk the renderer
  # makes starts afresh, even one that ends in the model the chunk before it ends in.
  defp apply_chunk([], graph), do: graph

  defp apply_chunk([{_op, pre_model, _post_model, _chunk_model} | _rest] = steps, graph) do
    started = %{graph | chunk_start: pre_model, chunk_typed: MapSet.new()}

    Enum.reduce(steps, started, &apply_step/2)
  end

  defp cast_rows(graph, op, from, to_type) do
    Enum.reduce(graph.nodes, graph, fn {key, node}, graph ->
      with true <- node.type == op.entity_type,
           false <- MapSet.member?(graph.chunk_typed, {key, op.name}),
           {:ok, value} <- Map.fetch(node.fields, op.name) do
        cast_row(graph, key, value, op, from, to_type)
      else
        _not_cast -> graph
      end
    end)
  end

  # A chunk that leaves the type it found, as a pair of ops changing it and back does, runs no
  # cast.
  defp cast_row(graph, key, _value, op, {type, _opts}, type),
    do: %{graph | chunk_typed: MapSet.put(graph.chunk_typed, {key, op.name})}

  defp cast_row(graph, key, value, op, {from_type, from_opts}, to_type) do
    wire = Codec.encode_wire(value, from_type)

    with false <- preflight_refuses?(value, from_type, to_type),
         {:ok, cast} <- Cast.value(wire, from_type, to_type, from_opts),
         {:ok, decoded} <- decode_cast(cast, to_type) do
      graph = put_in(graph.nodes[key].fields[op.name], decoded)

      if is_nil(decoded),
        do: graph,
        else: %{graph | chunk_typed: MapSet.put(graph.chunk_typed, {key, op.name})}
    else
      _refused ->
        raise "the update_attribute op at line #{op.line} casts #{inspect(op.name)} of a " <>
                "#{inspect(graph.nodes[key].type)} row to #{inspect(to_type)}, but the " <>
                "column's cast refuses its value #{inspect(value)}"
    end
  end

  # The migrator's pre-flight check refuses what the column's cast would take but change (see
  # `Hologram.DB.DDL.cast_check_statement/4`): an instant past midnight, where the write's cast
  # keeps its day, and a float with a fraction, which the write's cast rounds. Midnight is in UTC,
  # the time zone the migrator's session runs in.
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

  defp decode_cast(nil, _type), do: {:ok, nil}

  defp decode_cast(value, type), do: Codec.decode_wire(value, type)

  defp target([target]), do: target

  defp target(target), do: target

  # The rows a retargeted link held are left where they are, and the link holds rows of the new
  # target by their ids, as its column keeps them: the ones the graph holds, else rows of only the
  # id. A row of the old target no longer holds the rows pointing at it by the link, and a row of a
  # to-one's new target holds them where its list is complete, see put_pointing/4.
  defp retarget_rows(graph, op, old_target, post_type) do
    target = target(post_type)

    graph.nodes
    |> Enum.reduce(graph, fn
      {key, %{type: type} = node}, graph when type == op.entity_type ->
        retarget_row(graph, key, node, op, target)

      {_key, _node}, graph ->
        graph
    end)
    |> update_rows(old_target, &drop_slots(&1, fn slot -> slot == {op.entity_type, op.name} end))
    |> then(&if(is_list(post_type), do: &1, else: file_retargeted(&1, op, target)))
  end

  # Only a row a create backfill made can be in a complete list, and it holds the link by its
  # reference alone.
  defp file_retargeted(graph, op, target) do
    field = reference_field(op.name)

    for {key, %{type: type} = node} <- Enum.sort(graph.nodes),
        type == op.entity_type,
        reduce: graph do
      graph -> repoint(graph, key, op, target, Map.get(node.fields, field, node.internal[field]))
    end
  end

  defp retarget_row(graph, key, node, op, target) do
    case node.slots[op.name] do
      {:one, nested} when is_map_key(graph.nodes, nested) ->
        {stub, graph} = put_stub!(graph, {key, node}, op, graph.nodes[nested], target)

        put_in(graph.nodes[key].slots[op.name], {:one, stub})

      {:many, keys} ->
        {stubs, graph} =
          keys
          |> Enum.filter(&Map.has_key?(graph.nodes, &1))
          |> Enum.map_reduce(graph, &put_stub!(&2, {key, node}, op, &2.nodes[&1], target))

        put_in(graph.nodes[key].slots[op.name], {:many, stubs})

      _no_rows ->
        graph
    end
  end

  # A row of the target with the id of the given row, see reuse_or_stub/4.
  defp put_stub!(graph, {key, node}, op, row, target) do
    id = row_id(row)

    if id in graph.made_ids do
      raise ArgumentError,
            "the update_relationship op at line #{op.line} points #{inspect(op.name)} of a " <>
              "#{inspect(node.type)} row at a #{inspect(target)} by the id of the " <>
              "#{inspect(row.type)} row a create backfill made under it, which no " <>
              "#{inspect(target)} row holds"
    end

    if id in graph.generated do
      raise Hologram.MisuseError,
            "the update_relationship op at line #{op.line} points #{inspect(op.name)} of a " <>
              "#{inspect(node.type)} row at a #{inspect(target)} by the id of the row under it, " <>
              "which gives no :id - give it one"
    end

    reuse_or_stub(graph, key, target, id)
  end

  # A row of the target the graph holds with the id, unless it nests the row linking to it, which
  # would then nest itself.
  defp reuse_or_stub(graph, key, target, id) do
    case find_key(graph, target, id) do
      nil ->
        put_id_row(graph, target, %{id: id}, %{})

      found ->
        if nests?(graph, found, key, %{}),
          do: put_id_row(graph, target, %{id: id}, %{}),
          else: {found, graph}
    end
  end

  defp put_id_row(graph, target, fields, internal) do
    key = graph.next
    node = %{fields: fields, internal: internal, slots: %{}, type: target}

    {key, %{graph | next: key + 1, nodes: Map.put(graph.nodes, key, node)}}
  end

  # A widened to-one's row becomes its one link, a reference given alone the row of the target the
  # graph holds with its id, else a row holding only the id, and nil no link. Nothing holds the rows
  # pointing at a row by it any more.
  defp widen_rows(graph, op, target) do
    graph
    |> widen_from(0, op, target)
    |> update_all_rows(&drop_slots(&1, fn slot -> slot == {op.entity_type, op.name} end))
  end

  # A copy widening a row makes to show an id is widened in turn, unless it copies a row widened
  # already, as it can copy a row not widened yet.
  defp widen_from(graph, first, op, target) do
    next = graph.next

    widened =
      graph.nodes
      |> Enum.filter(fn {key, node} ->
        key >= first and node.type == op.entity_type and
          not match?({:many, _keys}, node.slots[op.name])
      end)
      |> Enum.sort()
      |> Enum.reduce(graph, fn {key, _node}, graph ->
        widen_row(graph, {key, graph.nodes[key]}, op, target)
      end)

    if widened.next == next, do: widened, else: widen_from(widened, next, op, target)
  end

  # A row holding only its id that stands in for one the graph holds elsewhere is widened through
  # that row, so it stays a stand-in.
  defp widen_row(graph, {key, node}, op, target) do
    if stand_in?(graph, node) do
      graph
    else
      {keys, graph} = widened_keys(graph, {key, node}, op, target)

      update_in(graph.nodes[key], fn node ->
        node
        |> drop_field(reference_field(op.name))
        |> Map.update!(:slots, &Map.put(&1, op.name, {:many, keys}))
      end)
    end
  end

  defp widened_keys(graph, {key, node}, op, target) do
    reference_field = reference_field(op.name)

    case {node.slots[op.name], node.fields, node.internal} do
      {{:one, nil}, _fields, _internal} -> {[], graph}
      {{:one, nested}, _fields, _internal} -> expose_given_id(graph, {key, op.name}, nested)
      {nil, %{^reference_field => nil}, _internal} -> {[], graph}
      {nil, %{^reference_field => id}, _internal} -> stub_keys(graph, key, target, id)
      {nil, _fields, %{^reference_field => id}} -> stub_keys(graph, key, target, id)
      {nil, _fields, _internal} -> refuse_missing!(node, op, reference_field)
    end
  end

  # A row under a to-one takes the reference given beside it as its id, kept internal while the
  # reference shows it. Once the reference is gone the row shows the id, unless the graph gave it.
  # A row another row also holds, as one a retarget reused, keeps its id hidden there, so the list
  # takes a copy of it showing the id.
  defp expose_given_id(graph, holder, key) do
    node = graph.nodes[key]

    case node.internal do
      %{id: id} when not is_map_key(node.fields, :id) ->
        cond do
          id in graph.generated ->
            {[key], graph}

          held_elsewhere?(graph, holder, key) ->
            {copy, graph} = shown_id_copy({key, graph})
            {[copy], graph}

          true ->
            exposed = %{
              node
              | fields: Map.put(node.fields, :id, id),
                internal: Map.delete(node.internal, :id)
            }

            {[key], put_in(graph.nodes[key], exposed)}
        end

      _shown_or_none ->
        {[key], graph}
    end
  end

  defp held_elsewhere?(graph, holder, key) do
    Enum.any?(graph.nodes, fn {other, node} ->
      Enum.any?(node.slots, fn
        {name, _slot} when {other, name} == holder -> false
        {_name, {:one, ^key}} -> true
        {_name, {:many, keys}} -> key in keys
        _other -> false
      end)
    end)
  end

  # An id the graph gave the row pointed at isn't the stub's to give back.
  defp stub_keys(graph, key, target, id) do
    {stub, graph} =
      if id in graph.generated,
        do: put_id_row(graph, target, %{}, %{id: id}),
        else: shown_id_copy(reuse_or_stub(graph, key, target, id))

    {[stub], graph}
  end

  # A reused row whose id only the reference beside it shows keeps it hidden there, so the list,
  # which no reference stands beside, takes a copy of it showing the id.
  defp shown_id_copy({key, graph}) do
    case graph.nodes[key] do
      %{internal: %{id: id}, fields: fields} = node when not is_map_key(fields, :id) ->
        shown = Map.put(fields, :id, id)
        {copy, graph} = put_id_row(graph, node.type, shown, Map.delete(node.internal, :id))

        graph =
          put_in(
            graph.nodes[copy],
            Map.merge(graph.nodes[copy], Map.take(node, [:slots, :linked]))
          )

        # The copy holds the links to the rows a create made the original holds, so the migrator
        # stamps it with them.
        copied_links =
          for {^key, made_key, written_at} <- graph.linked, do: {copy, made_key, written_at}

        {copy, %{graph | linked: copied_links ++ graph.linked}}

      _shown_or_stub ->
        {key, graph}
    end
  end

  # Fills the given field of every row of the op's type with what the op fills (see
  # `Hologram.WriteBatch.Translation.Fill.of/1`), nil where it fills nothing, or with nulls_only
  # only the rows holding nil. Every value is worked out on the graph as the ops before left it,
  # as one statement of the migrator fills every row, then written.
  #
  # Whether the member is required, and unique, is what the op's chunk leaves, as the migrator
  # renders a chunk as one change: a later op of it can make the member optional again, or drop it.
  # A computed fill is a chunk of its own.
  defp fill(graph, {op, _pre_model, _post_model, _chunk_model} = step, field, nulls_only) do
    case Value.fetch_backfill(op) do
      {:ok, %Value{term: {:create, _pairs}}} ->
        create_rows(graph, step, field, nulls_only)

      _other ->
        fill_or_leave(graph, step, field, nulls_only)
    end
  end

  defp fill_or_leave(graph, {op, pre_model, post_model, chunk_model} = step, field, nulls_only) do
    required = required?(chunk_model, op)

    # The migrator renders the chunk as one change, so a declared default fills nothing the chunk
    # leaves optional, whatever an op of it requires on the way.
    fill =
      if Fill.retyped_default?(graph.chunk_start, chunk_model, op) or
           (Value.fetch_backfill(op) == :error and not required),
         do: nil,
         else: Fill.of(step, graph.chunk_start)

    # A tightening the chunk takes back, nothing filling it, leaves every row as it is, unread.
    if nulls_only and is_nil(fill) and not required,
      do: graph,
      else:
        fill_rows(
          graph,
          op,
          {pre_model, post_model, chunk_model},
          field,
          nulls_only,
          fill,
          required
        )
  end

  defp fill_rows(
         graph,
         op,
         {pre_model, post_model, chunk_model},
         field,
         nulls_only,
         fill,
         required
       ) do
    filled =
      for {key, node} <- graph.nodes,
          node.type == op.entity_type,
          not stand_in?(graph, node),
          not nulls_only or current_value!(node, op, field) == nil,
          into: %{} do
        value = filled_value(graph, node, fill, pre_model, op)

        if required and is_nil(value),
          do: refuse_nil!(node, op, fill, {graph.chunk_start, chunk_model})

        check_filled!(value, fill, node, op, post_model)

        {key, value}
      end

    target = filled_target(post_model, op)

    filled
    |> Enum.sort()
    |> Enum.reduce(graph, fn {key, value}, graph ->
      graph
      |> update_in([:nodes, key], &put_filled(&1, op, field, value))
      |> put_chunk_typed(key, field, fill)
      |> repoint(key, op, target, value)
    end)
  end

  defp put_empty_list(graph, node, name) do
    if stand_in?(graph, node), do: node, else: put_in(node.slots[name], {:many, []})
  end

  # A row holding only its id that stands in for a row the graph holds elsewhere takes its fill
  # through that row, as the migrator holds one row for both.
  defp stand_in?(graph, node), do: behind_stub(graph, node) != node

  # The type a filled to-one points at, or nil for a filled attribute.
  defp filled_target(post_model, %{op: op} = member_op)
       when op in [:add_relationship, :update_relationship] do
    {_name, target, _opts} = member(post_model, member_op)
    target
  end

  defp filled_target(_post_model, _op), do: nil

  # A row whose to-one a fill writes joins the list of rows pointing at each copy of the row it
  # points at now, where that list is complete and doesn't hold it already, given in another place
  # of the row. A row of only the id standing in for one the graph holds elsewhere gets no list, as
  # the row it stands in for holds it. The row pointed at no row before, as a fill of a to-one
  # writes only a nil or new reference.
  defp repoint(graph, _key, _slot, nil, _value), do: graph

  defp repoint(graph, key, op, target, value) do
    slot = {op.entity_type, op.name}

    for {holder, node} <- Enum.sort(graph.nodes),
        value != nil,
        node.type == target and row_id(node) == value,
        not stand_in?(graph, node),
        complete_list?(graph, node, slot),
        not listed?(graph, holder, slot, key),
        reduce: graph do
      graph ->
        case unnesting_copy(graph, key, holder) do
          nil -> refuse_nesting!(op, target, slot, Map.has_key?(node.slots, slot))
          copy -> put_pointing(graph, holder, slot, copy)
        end
    end
  end

  # A copy of the row, given in another place, that doesn't hold the given row nested under it,
  # as the output nests each row of a list under the row holding it.
  defp unnesting_copy(graph, key, holder) do
    id = row_id(graph.nodes[key])
    type = graph.nodes[key].type

    copies =
      for {copy, node} <- Enum.sort(graph.nodes),
          copy == key or (id != nil and node.type == type and row_id(node) == id),
          do: copy

    Enum.find(copies, &(not nests?(graph, &1, holder, %{})))
  end

  # A list the migration fills for a type it creates the row can't give in another place.
  defp refuse_nesting!(op, target, slot, given?) do
    {list, fix} =
      if given?,
        do: {"which gives #{inspect(slot)}", " - give the list in another place of the row"},
        else: {"whose #{inspect(slot)} list the migration fills", ""}

    # A list the test gives is a mistake in the test, one the migration fills a case not handled.
    exception = if given?, do: Hologram.MisuseError, else: ArgumentError

    raise exception,
          "the #{op.op} op at line #{op.line} points #{inspect(op.name)} of a " <>
            "#{inspect(op.entity_type)} row at the #{inspect(target)} row nested under it, " <>
            "#{list}, so the list would hold the row it's nested under" <> fix
  end

  defp nests?(_graph, key, key, _seen), do: true

  defp nests?(graph, key, nested, seen) do
    if Map.has_key?(seen, key) or not Map.has_key?(graph.nodes, key) do
      false
    else
      seen = Map.put(seen, key, true)

      Enum.any?(graph.nodes[key].slots, fn
        {_slot, {:one, nil}} -> false
        {_slot, {:one, one}} -> nests?(graph, one, nested, seen)
        {_slot, {:many, keys}} -> Enum.any?(keys, &nests?(graph, &1, nested, seen))
      end)
    end
  end

  # As put_pointing/4 has it.
  defp complete_list?(graph, node, {type, _ref} = slot),
    do: Map.has_key?(node.slots, slot) or type in graph.created_types

  defp listed?(graph, holder, slot, key) do
    id = row_id(graph.nodes[key])

    case graph.nodes[holder].slots[slot] do
      {:many, keys} -> Enum.any?(keys, &(&1 == key or same_row?(graph.nodes[&1], id)))
      _unknown -> false
    end
  end

  defp same_row?(nil, _id), do: false
  defp same_row?(_node, nil), do: false
  defp same_row?(node, id), do: row_id(node) == id

  # A create backfill makes a row of the to-one's target for each row of the op's type whose
  # reference it fills, as `Hologram.Migration.Value.RowCreate` does: on an update only where the
  # reference is nil, and for an optional to-one none where every given column comes out nil. Every
  # row made is worked out on the graph as the ops before left it, then written, as one statement
  # of the migrator makes them all. The row it fills points at the row made, which counts as its
  # reference.
  defp create_rows(graph, {op, pre_model, post_model, _chunk_model} = step, field, nulls_only) do
    created = Fill.created(step)
    target_entry = post_model.entity_types[created.target]

    # A row holding only its id that stands in for a row the graph holds elsewhere takes the row
    # made through that row, as the migrator holds one row for both.
    rows =
      for {key, node} <- Enum.sort(graph.nodes),
          node.type == op.entity_type,
          not stand_in?(graph, node),
          do: key

    # A to-one the op adds is nil in a row no row is made for.
    graph =
      if nulls_only,
        do: graph,
        else:
          Enum.reduce(rows, graph, fn key, graph ->
            put_in(graph.nodes[key].fields[field], nil)
          end)

    given = for %{given: true, fill: fill} <- created.columns, do: column_field(fill)

    made =
      for key <- rows,
          node = graph.nodes[key],
          not nulls_only or current_value!(node, op, field) == nil,
          values = created_values(graph, node, created, pre_model, op),
          not created.optional or given == [] or Enum.any?(given, &(values[&1] != nil)) do
        Enum.each(created.columns, &check_created!(values, &1, created.target, op, target_entry))

        {key, values}
      end

    # The migrator stamps every row it makes in one op with the time of its write.
    written_at = DateTime.utc_now()

    put_all_made(graph, made, {op, field, created.target, target_entry}, written_at)
  end

  # A row given in several places makes one row, which each copy points at.
  defp put_all_made(graph, made, {op, field, _target, _target_entry} = making, written_at) do
    {put, _made_by_id} =
      Enum.reduce(made, {graph, %{}}, fn {key, values}, {acc, made_by_id} ->
        source_id = row_id(acc.nodes[key])

        case source_id && made_by_id[source_id] do
          nil ->
            made_key = acc.next
            put = put_made(acc, key, values, making, written_at)
            {put, Map.put(made_by_id, source_id, made_key)}

          made_key ->
            {link_made(acc, key, made_key, {op, field}, written_at), made_by_id}
        end
      end)

    put
  end

  # The value of each column of the row made, by field, read on the given row.
  defp created_values(graph, node, created, pre_model, op) do
    Map.new(created.columns, fn %{fill: %{backfill: {:computed, term}} = fill} ->
      value =
        graph
        |> read_row!(node, pre_model, Fill.read_paths(term), op)
        |> then(&Evaluator.evaluate(term, &1))
        |> Value.normalize_constant(fill.type)

      {column_field(fill), value}
    end)
  end

  defp column_field(%{kind: :attribute, member: name}), do: name

  defp column_field(%{kind: :relationship, member: name}), do: reference_field(name)

  # A required column left nil, or a value breaking its attribute's rules or the bound its unique
  # indexes put on its bytes, refuses the migration.
  defp check_created!(values, %{fill: fill}, target, op, target_entry) do
    field = column_field(fill)
    value = values[field]

    if fill.required and is_nil(value) do
      raise "the create of #{inspect(op.name)} at line #{op.line} gives #{inspect(field)} " <>
              "of a #{inspect(target)} row nil, but it's required"
    end

    with :attribute <- fill.kind,
         false <- is_nil(value),
         {_name, type, opts} <- List.keyfind(target_entry.attributes, fill.member, 0),
         max_bytes = Map.get(op, :created_max_bytes, %{})[fill.member],
         {:broken, broken} <- check_value(value, type, opts, max_bytes) do
      raise "the create of #{inspect(op.name)} at line #{op.line} gives #{inspect(field)} " <>
              "of a #{inspect(target)} row #{Check.printed(value)}, which #{broken}"
    end

    :ok
  end

  # The row made holds every field of its type, nil where the create gives none, and no row under a
  # to-many. Its id and times are the graph's alone, as they are new on every run. It's under the
  # to-one that made it, and in the list of rows pointing at each row of the graph its to-ones point
  # at, so it can still be read once a later op drops the to-one.
  defp put_made(graph, key, values, {op, field, target, target_entry}, written_at) do
    id = Entity.generate_id()
    made_key = graph.next

    graph
    |> Map.merge(%{
      generated: MapSet.put(graph.generated, id),
      made_ids: MapSet.put(graph.made_ids, id),
      next: made_key + 1,
      nodes: Map.put(graph.nodes, made_key, made_row(target, target_entry, values, written_at))
    })
    |> put_in([:nodes, made_key, :internal, :id], id)
    |> link_made(key, made_key, {op, field}, written_at)
    |> file_made(made_key, target, target_entry)
  end

  # Points the given row at the row made, stamped with the time of the write.
  defp link_made(graph, key, made_key, {op, field}, written_at) do
    id = graph.nodes[made_key].internal.id
    graph = %{graph | linked: [{key, made_key, written_at} | graph.linked]}

    update_in(graph.nodes[key], fn source ->
      source
      |> Map.update!(:fields, &Map.delete(&1, field))
      |> Map.update!(:internal, &Map.put(&1, field, id))
      |> Map.update!(:slots, &Map.put(&1, op.name, {:one, made_key}))
      |> Map.put(:linked, true)
    end)
  end

  defp made_row(target, target_entry, values, written_at) do
    to_ones = for {name, type, _opts} <- target_entry.relationships, not is_list(type), do: name

    nils =
      Enum.map(target_entry.attributes, &elem(&1, 0)) ++ Enum.map(to_ones, &reference_field/1)

    slots =
      for {name, [_type], _opts} <- target_entry.relationships,
          into: %{},
          do: {name, {:many, []}}

    internal =
      Map.new(
        [:created_at, :server_created_at, :server_updated_at, :updated_at],
        &{&1, written_at}
      )

    fields =
      nils
      |> Map.new(&{&1, nil})
      |> Map.merge(values)

    %{
      fields: fields,
      internal: internal,
      slots: slots,
      type: target
    }
  end

  # Puts the row made in the list of rows pointing at each row of the graph its to-ones point at.
  defp file_made(graph, made_key, target, target_entry) do
    made = graph.nodes[made_key]

    for {name, type, _opts} <- target_entry.relationships,
        not is_list(type),
        id = made.fields[reference_field(name)],
        id != nil,
        {holder, node} <- Enum.sort(graph.nodes),
        node.type == type and row_id(node) == id,
        not stand_in?(graph, node),
        reduce: graph do
      graph -> put_pointing(graph, holder, {target, name}, made_key)
    end
  end

  # A list of rows pointing at a row is complete when the row gives it, or when the migration
  # creates their type. Otherwise the table can hold rows pointing at it the row doesn't give, so
  # the list is left for a read of it to ask for.
  defp put_pointing(graph, holder, {target, _ref} = slot, key) do
    case graph.nodes[holder].slots do
      %{^slot => {:many, keys}} ->
        put_in(graph.nodes[holder].slots[slot], {:many, List.insert_at(keys, -1, key)})

      _missing ->
        if target in graph.created_types,
          do: put_in(graph.nodes[holder].slots[slot], {:many, [key]}),
          else: graph
    end
  end

  # A row pointed at a row made takes the time it was made as its server_updated_at, as the
  # migrator writes it, unless a later op drops or widens the link. Only a row giving the field
  # has it changed, as the output holds no field the row doesn't give. The links are stamped in file
  # order, so the last create linking a row gives it its time, as the migrator runs them in turn.
  # The sequence the migrator stamps comes off a database sequence, so a row given with one can't
  # come out right.
  defp stamp_linked(graph) do
    graph.linked
    |> Enum.reverse()
    |> Enum.reduce(graph, fn {key, made_key, written_at}, graph ->
      node = graph.nodes[key]

      if node && Enum.any?(node.slots, &match?({_name, {:one, ^made_key}}, &1)),
        do: stamp(graph, key, node, written_at),
        else: graph
    end)
  end

  defp stamp(_graph, _key, %{fields: %{server_updated_seq: _given}} = node, _written_at),
    do: raise_new_sequence!(node)

  defp stamp(graph, key, %{fields: %{server_updated_at: _given}}, written_at),
    do: put_in(graph.nodes[key].fields.server_updated_at, written_at)

  defp stamp(graph, _key, _node, _written_at), do: graph

  @spec raise_new_sequence!(map) :: no_return
  defp raise_new_sequence!(node) do
    raise Hologram.MisuseError,
          "a create backfill links a #{inspect(node.type)} row given with :server_updated_seq, " <>
            "which the migrator gives a new one as it writes the link - leave it out of the row"
  end

  # A declared default read off the chunk is in the type the chunk leaves already.
  defp put_chunk_typed(graph, key, field, %{chunk_default: true}),
    do: %{graph | chunk_typed: MapSet.put(graph.chunk_typed, {key, field})}

  defp put_chunk_typed(graph, key, field, _fill),
    do: %{graph | chunk_typed: MapSet.delete(graph.chunk_typed, {key, field})}

  # A value a computed fill gives an attribute is checked against the attribute's rules and the
  # bound its unique indexes put on its bytes, as the migrator reads it back. Its type is the
  # column's, which an Elixir fn's value is checked for as it returns. An attribute with no rule,
  # an enum's values included, has nothing checked.
  defp check_filled!(nil, _fill, _node, _op, _model), do: :ok

  defp check_filled!(value, %{backfill: {:computed, _term}, kind: :attribute}, node, op, model) do
    {_name, type, opts} = member(model, op)

    with {:broken, broken} <- check_value(value, type, opts, op[:max_bytes]) do
      raise "the backfill of #{inspect(op.name)} at line #{op.line} gives a " <>
              "#{inspect(node.type)} row #{Check.printed(value)}, which #{broken}"
    end
  end

  defp check_filled!(_value, _fill, _node, _op, _model), do: :ok

  # What the given value of an attribute breaks, of its rules and the bound its unique indexes put
  # on its bytes. An attribute with no rule, an enum's values included, has nothing checked.
  defp check_value(value, type, opts, max_bytes) do
    rules = Validator.effective_opts(type, Keyword.take(opts, @rule_keys))

    rule_reasons =
      if rules == [] do
        []
      else
        for {_name, reason} <-
              Validator.value_errors(:value, value, type, Check.runnable_opts(rules)),
            not match?({:type, _type}, reason),
            do: reason
      end

    byte_reasons =
      if is_integer(max_bytes) and is_binary(value) and byte_size(value) > max_bytes,
        do: [{:max_bytes, max_bytes}],
        else: []

    case rule_reasons ++ byte_reasons do
      [] ->
        :ok

      reasons ->
        {:broken,
         Enum.map_join(reasons, ", ", fn reason ->
           Check.requirement_description(reason) <>
             Validator.default_min_length_hint(reason, opts)
         end)}
    end
  end

  defp filled_value(_graph, _node, nil, _pre_model, _op), do: nil

  # A declared default is read off the model as written, and stored as a constant is.
  defp filled_value(_graph, _node, %{backfill: {:constant, value}, type: type}, _pre_model, _op),
    do: Value.normalize_constant(value, type)

  # Stored as the column holds it, as a constant is: an integer a float column holds as a float.
  defp filled_value(graph, node, %{backfill: {:computed, term}, type: type}, pre_model, op) do
    row = read_row!(graph, node, pre_model, Fill.read_paths(term), op)

    term
    |> Evaluator.evaluate(row)
    |> check_returned!(term, node, op)
    |> Value.normalize_constant(type)
  end

  # What an Elixir fn returns, which nothing checked beforehand, the migrator refuses unless it's
  # of the member's type.
  defp check_returned!(nil, _term, _node, _op), do: nil

  defp check_returned!(value, {:function, _module, _function, _args, type}, node, op) do
    if returned_type?(value, type) do
      value
    else
      raise "the backfill of #{inspect(op.name)} at line #{op.line} returned " <>
              "#{inspect(value)} for a #{inspect(node.type)} row, which isn't #{spell_type(type)}"
    end
  end

  defp check_returned!(value, _term, _node, _op), do: value

  defp returned_type?(value, {:enum, _owner, _name, values}),
    do: is_atom(value) and value in values

  defp returned_type?(value, {:reference, _target}),
    do: Resolver.fits_type?(value, :id) and Resolver.storable?(value)

  defp returned_type?(value, type),
    do: Resolver.fits_type?(value, type) and Resolver.storable?(value)

  defp spell_type({:enum, _owner, _name, values}), do: "one of #{inspect(values)}"

  defp spell_type({:reference, target}), do: "the id of a #{inspect(target)}"

  defp spell_type(type), do: "a value of type #{inspect(type)}"

  @spec refuse_nil!(map, %{atom => any}, Fill.t() | nil, %{atom => any}) :: no_return
  defp refuse_nil!(node, op, fill, {chunk_start, chunk_model}) do
    reason =
      case fill do
        %{backfill: {:computed, {:function, _module, _function, _args, _type}}} ->
          "the fn returned nil for it"

        %{backfill: _backfill} ->
          "the backfill gives nil for it"

        nil ->
          cond do
            unique_default?(chunk_model, op) ->
              "nothing fills it, as a unique attribute takes no declared default"

            Fill.retyped_default?(chunk_start, chunk_model, op) ->
              "nothing fills it, as the declared default fills no attribute whose type " <>
                "the same change changes"

            true ->
              "nothing fills it"
          end
      end

    raise "the #{op.op} op at line #{op.line} leaves #{inspect(op.name)} of a " <>
            "#{inspect(node.type)} row nil, but it's required - #{reason}"
  end

  # The column still holds the labels the chunk found, those an earlier op of it deleted included.
  defp cast_opts(chunk_start, op, opts) do
    case member(chunk_start, op) do
      {_name, :enum, start_opts} ->
        Keyword.update(opts, :values, start_opts[:values], &Enum.uniq(start_opts[:values] ++ &1))

      _other ->
        opts
    end
  end

  # A chunk that turns the enum into another type casts its labels, removing none.
  defp removes_value?(chunk_model, op) do
    with %{attributes: attributes} <- chunk_model.entity_types[op.entity_type],
         {_name, :enum, opts} <- List.keyfind(attributes, op.attribute, 0) do
      op.value not in opts[:values]
    else
      _gone -> false
    end
  end

  defp unique_default?(model, op) do
    {_name, _type, opts} = member(model, op)

    opts[:unique] == true and opts[:default] != nil
  end

  # The value the row holds in the field a fill of rows holding nil reads. A to-one given only as
  # its row, nil or not, holds its reference that way.
  defp current_value!(node, op, field) do
    case {node.fields, node.internal, node.slots[op.name]} do
      {%{^field => value}, _internal, _slot} -> value
      {_fields, %{^field => value}, _slot} -> value
      {_fields, _internal, {:one, nil}} -> nil
      _missing -> refuse_missing!(node, op, field)
    end
  end

  # A to-one's reference written over a nil row leaves only the reference.
  defp put_filled(node, %{op: :update_relationship} = op, field, value) when value != nil do
    node
    |> drop_slots(&(&1 == op.name))
    |> Map.update!(:internal, &Map.delete(&1, field))
    |> put_in([:fields, field], value)
  end

  defp put_filled(node, _op, field, value), do: put_in(node.fields[field], value)

  # The row the evaluator reads for the given row of the graph: its own fields, and along each of
  # the given paths the rows read through, each in the same shape. A path to a field, a to-one or a
  # list of rows the row doesn't give raises.
  defp read_row!(graph, node, model, paths, op) do
    own = own_fields(graph, node)
    entry = model.entity_types[node.type]

    paths
    |> Enum.group_by(&hd/1, &tl/1)
    |> Enum.reduce(own, fn {head, rests}, row ->
      subpaths = Enum.reject(rests, &(&1 == []))

      Map.put(row, head, read_head!(graph, node, model, entry, head, subpaths, op))
    end)
  end

  defp read_head!(graph, node, model, _entry, {_type, _ref} = head, subpaths, op),
    do: read_rows!(graph, node, model, head, subpaths, op)

  defp read_head!(graph, node, model, entry, head, subpaths, op) do
    case List.keyfind(entry.relationships, head, 0) do
      {_name, [_target], _opts} ->
        read_rows!(graph, node, model, head, subpaths, op)

      {_name, target, _opts} ->
        read_one!(graph, node, model, target, head, subpaths, op)

      nil ->
        refuse_stamped!(graph, node, op, head)

        case own_fields(graph, node) do
          %{^head => value} -> value
          _missing -> refuse_unreadable!(graph, node, op, head)
        end
    end
  end

  # The fields a fill reads as the row's own: the ones given, the ones the place the row is nested
  # in says of it, and the nil reference of a to-one given as a nil row. An id the graph gave a row
  # that has none, or a reference to such a row, is no value of the row.
  defp own_fields(graph, node) do
    nil_references =
      for {name, {:one, nil}} <- node.slots, into: %{}, do: {reference_field(name), nil}

    internal = Map.reject(node.internal, fn {_field, value} -> value in graph.generated end)

    nil_references
    |> Map.merge(internal)
    |> Map.merge(node.fields)
  end

  defp read_rows!(graph, node, model, slot, subpaths, op) do
    case node.slots[slot] do
      {:many, keys} ->
        for key <- keys, Map.has_key?(graph.nodes, key) do
          read_row!(graph, behind_stub(graph, graph.nodes[key]), model, subpaths, op)
        end

      _missing ->
        if created_list?(graph, slot), do: [], else: refuse_missing!(node, op, slot)
    end
  end

  # The rows of a type the migration creates are the ones it made, none of them pointing at a row
  # the list is missing from.
  defp created_list?(graph, {type, _ref}), do: type in graph.created_types

  defp created_list?(_graph, _slot), do: false

  # A to-one is read through the row given under it, or the row of the graph its reference points
  # at, like the row holding a list the row is in.
  defp read_one!(graph, node, model, target, name, subpaths, op) do
    case pointed_row(graph, node, target, name) do
      :missing -> refuse_missing!(node, op, name)
      nil -> nil
      related -> read_row!(graph, related, model, subpaths, op)
    end
  end

  defp pointed_row(graph, node, target, name) do
    reference_field = reference_field(name)

    case {node.slots[name], Map.merge(node.internal, node.fields)} do
      {{:one, key}, _own} -> key && behind_stub(graph, graph.nodes[key])
      {nil, %{^reference_field => nil}} -> nil
      {nil, %{^reference_field => id}} -> found_row(graph, find_row(graph, target, id))
      {nil, _own} -> :missing
    end
  end

  defp found_row(_graph, nil), do: :missing
  defp found_row(graph, node), do: behind_stub(graph, node)

  # A row holding only its id stands in for the row of its type and id the graph holds elsewhere
  # with more than the id, as one the row it points from nests, whether a to-one points at it or a
  # list holds it. The id is the one the row shows, or the one the graph gave the row it stands in
  # for.
  defp behind_stub(graph, stub) do
    case stub_id(stub) do
      nil -> stub
      id -> find_other_row(graph, stub, id) || stub
    end
  end

  defp find_other_row(graph, stub, id) do
    graph.nodes
    |> Enum.sort()
    |> Enum.find_value(fn {_key, node} ->
      if node.type == stub.type and stub_id(node) == nil and row_id(node) == id, do: node
    end)
  end

  defp stub_id(%{fields: %{id: id} = fields, slots: slots})
       when map_size(fields) == 1 and map_size(slots) == 0,
       do: id

  defp stub_id(%{fields: fields, internal: %{id: id} = internal, slots: slots})
       when map_size(fields) == 0 and map_size(internal) == 1 and map_size(slots) == 0,
       do: id

  defp stub_id(_node), do: nil

  # The row of the given type and id the graph holds first.
  defp find_row(graph, entity_type, id) do
    case find_key(graph, entity_type, id) do
      nil -> nil
      key -> graph.nodes[key]
    end
  end

  defp find_key(graph, entity_type, id) do
    graph.nodes
    |> Enum.sort()
    |> Enum.find_value(fn {key, node} ->
      if node.type == entity_type and row_id(node) == id, do: key
    end)
  end

  # The migrator stamps a row a create links with the time and a sequence of its write, unless a
  # later op of the file drops or widens the link, so what a later op reads of them isn't known
  # until the file ends. Once an op has dropped or widened every such link, the row keeps the ones
  # it had.
  defp refuse_stamped!(graph, %{linked: true} = node, op, field)
       when field in [:server_updated_at, :server_updated_seq] do
    made_keys = MapSet.new(graph.linked, fn {_key, made_key, _written_at} -> made_key end)

    if Enum.any?(node.slots, fn {_name, slot} -> linked_slot?(slot, made_keys) end),
      do: raise_stamped!(node, op, field)
  end

  defp refuse_stamped!(_graph, _node, _op, _field), do: :ok

  defp linked_slot?({:one, key}, made_keys), do: MapSet.member?(made_keys, key)
  defp linked_slot?(_slot, _made_keys), do: false

  @spec raise_stamped!(map, map, atom) :: no_return
  defp raise_stamped!(node, op, field) do
    raise ArgumentError,
          "the #{op.op} op at line #{op.line} reads #{inspect(field)} of a " <>
            "#{inspect(node.type)} row a create backfill linked earlier in the file, which the " <>
            "migrator gives it as it writes the link"
  end

  # A field the migrator gives a row a create backfill makes, its id and serials, or the reference to
  # such a row, holds what no test can give.
  @spec refuse_unreadable!(map, map, %{atom => any}, atom) :: no_return
  defp refuse_unreadable!(graph, node, op, field) do
    made_row? = Map.get(node.internal, :id) in graph.made_ids and field in @system_fields

    if made_row? or Map.get(node.internal, field) in graph.made_ids do
      raise ArgumentError,
            "the #{op.op} op at line #{op.line} reads #{inspect(field)} of a " <>
              "#{inspect(node.type)} row, which holds what only the migrator gives a row a " <>
              "create backfill makes"
    end

    refuse_missing!(node, op, field)
  end

  @spec refuse_missing!(map, %{atom => any}, atom | {module, atom}) :: no_return
  defp refuse_missing!(node, op, field) do
    raise Hologram.MisuseError,
          "the #{op.op} op at line #{op.line} reads #{inspect(field)} of a " <>
            "#{inspect(node.type)} row, which the row doesn't give - give it in the row"
  end

  # A member the chunk drops again is required of no row.
  defp required?(model, op) do
    case member(model, op) do
      {_name, [_target], _opts} -> false
      {_name, _type, opts} -> opts[:optional] != true
      nil -> false
    end
  end

  # Nil for a member the model doesn't have, its type included: a later op of the chunk can drop
  # either.
  defp member(model, op) do
    list_key =
      if op.op in [:add_attribute, :update_attribute], do: :attributes, else: :relationships

    case model.entity_types[op.entity_type] do
      nil -> nil
      entry -> List.keyfind(entry[list_key], op.name, 0)
    end
  end

  defp rename_reference(node, true, from, to),
    do: rename_field(node, reference_field(from), reference_field(to))

  defp rename_reference(node, false, _from, _to), do: node

  # Only a to-one has a reference field: an attribute can be named like a to-many's would be.
  defp to_one?(model, op) do
    case member(model, op) do
      {_name, [_target], _opts} -> false
      _to_one -> true
    end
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
