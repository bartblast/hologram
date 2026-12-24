defmodule Hologram.WriteBatch.Translation.Moved do
  @moduledoc false

  # The members deleted since whose values live in another row now, and the row a write's value of one
  # goes to. What old clients get for the member says where: a bare path through to-ones, like `city`
  # given from `address.city`. A path alone proves nothing, as it can lead to a value that only stands
  # in for the deleted one, so the migrations have to show the move too: the field the path ends at was
  # filled from the member, unchanged, by a `create(...)` of the to-one the path goes through or by
  # `most_common` over the rows pointing at it. The move can be older than the tab, as a move can take
  # two deploys, so the whole history up to the delete is asked. A field or a to-one that changed its
  # type between the move and the delete isn't the one filled, and neither is what a job or a script
  # copied. An enum one of the two lost or gained a value of counts as changed, as the other can't hold
  # every value of it.

  alias Hologram.Auth
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Merge
  alias Hologram.Entity
  alias Hologram.Entity.Validator
  alias Hologram.Migration.History
  alias Hologram.Migration.Value
  alias Hologram.Migration.Value.Resolver
  alias Hologram.WriteBatch.Translation.BatchRows
  alias Hologram.WriteBatch.Translation.Fill

  @fill_ops [:add_attribute, :add_relationship, :update_attribute, :update_relationship]

  # A `most_common` that took a value over a to-one: its place among the steps, and the to-one with the type
  # it's on, as the model before that step names them.
  @type fill :: %{place: non_neg_integer, reference: {module, atom}}

  # Where the value of a deleted member lives: the to-ones to go through from its row, each with the type
  # it's on, and the field of the row they lead to, as the model right after the delete names them. The fills
  # go with the to-ones, nil for one a `create(...)` moved the value over, or a step before the given ones.
  @type route :: %{
          field: String.t(),
          fills: list(fill | nil),
          hops: list({module, atom}),
          target: module
        }

  # What the steps moved: by the place of the step deleting the member, where its value lives, and by the
  # place of a step whose `create(...)` moved values, the fields they were moved from. The rows a
  # `create(...)` before the steps made are given with what they're made from, as the model before the
  # first step names it.
  @type t :: %{
          before: list(%{created: Fill.created(), entity: module, sources: list(String.t())}),
          creates: %{non_neg_integer => list(String.t())},
          deletes: %{non_neg_integer => route}
        }

  # Where a write stands when its value is moved: the acting user, the model right after the delete, the
  # steps after it and the running model.
  @type context :: %{
          :actor_id => Entity.id() | nil,
          :current => %{atom => any},
          :later => list(History.step()),
          :model => %{atom => any},
          optional(:client_knew?) => boolean,
          optional(atom) => any
        }

  @typep member :: {module, :attribute | :relationship, atom}

  # A field the deleted member's value was copied to, the member itself first, with the to-ones leading to
  # it. A copy whose first to-one was filled by a `create(...)` has the place of that step and the field
  # it was made from.
  @typep copy :: %{
           create: {non_neg_integer, String.t()} | nil,
           fills: list(fill | nil),
           hops: list({module, atom}),
           member: member
         }

  @doc """
  Returns what moves nothing.
  """
  @spec none() :: t
  def none, do: %{before: [], creates: %{}, deletes: %{}}

  @doc """
  Returns what the given steps moved to other rows. The function gives the steps of the history before
  them, and is called only when a member is given from a path.
  """
  @spec find(list(History.step()), (-> list(History.step()))) :: t
  def find(steps, earlier) do
    deletes =
      for {step, place} <- Enum.with_index(steps),
          {member, path} <- [deleted(step)],
          do: {place, member, path}

    if deletes == [], do: none(), else: find_moved(deletes, steps, earlier.())
  end

  @doc """
  Returns the ids of the rows the given route goes through from the given update's, one for each of its
  to-ones, the last being the one it leads to, as the batch leaves them once the update is made, given the
  batch's writes before it, the last one first. Returns `:none` when a
  to-one on the way is nil, or was changed after the update, and when the acting user may not read a row
  on the way at rest, the update's own and the last one included. A to-one a later update set to the row
  made for its own moved values is followed, as it had no row before.
  """
  @spec target({map, BatchRows.key()}, list({any, BatchRows.key()}), route, context) ::
          {:ok, list(Entity.id())} | :none
  def target({entry, _key} = write, earlier, %{hops: hops, target: target}, context) do
    context =
      Map.merge(context, %{at_rest?: false, stamp: entry["stamp"], writes: [write | earlier]})

    read(context, &follow_hops(entry["entity_id"], hops, target, &1, []))
  end

  @doc """
  Returns whether the to-one of the given reference field of the given update's row is nil at rest and the
  batch doesn't point it at a row, so the row it would lead to can be made. It isn't when the to-one was
  changed after the update, or the acting user may not read the update's row. A row the batch makes itself
  counts only when its client knew of the to-one, as the backfill made that one's row otherwise.
  """
  @spec unset?({map, BatchRows.key()}, Fill.t(), context) :: boolean
  def unset?({entry, key}, reference, context) do
    life =
      BatchRows.of_write(
        context.batch,
        Codec.encode_enum_value(reference.entity),
        entry["entity_id"],
        key
      )

    cond do
      life.gone ->
        false

      life.base == :created ->
        Map.get(context, :client_knew?, false) and
          not Enum.any?(life.changes, &sets_reference?(&1, reference.field))

      true ->
        unset_at_rest?(entry, life.changes, reference, context)
    end
  end

  defp unset_at_rest?(entry, changes, reference, context) do
    context = Map.merge(context, %{at_rest?: true, stamp: entry["stamp"]})

    # One set to nil at the very stamp of the update would beat the row it sets.
    case stored_reference(entry["entity_id"], {reference.entity, reference.member}, context) do
      {:ok, nil, revision, _created_at} ->
        revision < context.stamp and not points?(changes, revision, reference.field)

      _set_or_unreadable ->
        false
    end
  end

  # Whether any of the changes points the reference, nil at rest, at a row. One that loses its merge doesn't.
  defp points?(changes, revision, field) do
    changes
    |> Enum.scan({nil, revision}, &set_reference(&1, &2, field))
    |> Enum.any?(fn {id, _revision} -> id != nil end)
  end

  defp sets_reference?({%{"new_data" => new_data}, _key, _unreadable}, field)
       when is_map(new_data),
       do: new_data[field] != nil

  defp sets_reference?(_change, _field), do: false

  # Read from the batch alone, and when anything at rest has to be read too, all over, from one snapshot.
  defp read(context, fun) do
    case fun.(context) do
      :at_rest ->
        {:ok, read} = Connection.snapshot(fn -> fun.(%{context | at_rest?: true}) end)

        read

      read ->
        read
    end
  end

  defp follow_hops(id, [], target, context, reached) do
    case life(target, id, context) do
      %{gone: true} ->
        :none

      %{base: :created} ->
        {:ok, Enum.reverse(reached)}

      %{base: :rest} ->
        with {:ok, _stored, _type} <- stored(id, target, context),
             do: {:ok, Enum.reverse(reached)}
    end
  end

  defp follow_hops(id, [{type, _name} = hop | hops], target, context, reached) do
    life = life(type, id, context)

    case reference(life, id, hop, context) do
      {:ok, nil} ->
        :none

      {:ok, next_id} ->
        if Validator.attribute_value_valid?(next_id, :id),
          do: follow_hops(next_id, hops, target, context, [next_id | reached]),
          else: :none

      none when none in [:at_rest, :none] ->
        none
    end
  end

  # What the writes so far made of the row.
  defp life(type, id, context) do
    label = Codec.encode_enum_value(type)

    context.writes
    |> Enum.filter(&match?({%{"entity_type" => ^label, "entity_id" => ^id}, _key}, &1))
    |> Enum.reverse()
    |> BatchRows.new(fn _write -> MapSet.new() end)
    |> BatchRows.last(label, id)
  end

  defp reference(%{gone: true}, _id, _hop, _context), do: :none

  # Nothing else wrote a row the batch makes.
  defp reference(%{base: :created} = life, _id, {_type, name}, _context) do
    case BatchRows.fetch_set(life, "#{name}_id") do
      {:ok, id} -> {:ok, id}
      :error -> {:ok, nil}
    end
  end

  defp reference(life, id, {_type, name} = hop, context) do
    # A row a backfill made after the write has the link a later backfill gave it since it was made. The row
    # is the one the write's value went to, as the to-one leading to it passed this check.
    with {:ok, stored_id, revision, created_at} <- stored_reference(id, hop, context),
         true <-
           revision <= context.stamp or revision == created_at or
             made_by_setting?({stored_id, revision}, hop, context) do
      {reference_id, _revision} =
        Enum.reduce(life.changes, {stored_id, revision}, &set_reference(&1, &2, "#{name}_id"))

      {:ok, reference_id}
    else
      false -> :none
      none -> none
    end
  end

  # One changed after the write names another row than the one the value was typed for, unless it was nil
  # until the row it names was made for a moved value. That row has the time of the write that set the
  # reference, and a derived id, which no row the app makes has (see `Translation`).
  defp made_by_setting?({nil, _revision}, _hop, _context), do: false

  defp made_by_setting?({id, revision}, {type, name}, context) do
    {_name, target, _opts} =
      List.keyfind!(context.model.entity_types[type].relationships, name, 0)

    case stored(id, target, context) do
      {:ok, row, _current_type} ->
        derived_id?(id) and
          created_at(row) == revision

      _unreadable ->
        false
    end
  end

  defp created_at(row), do: DateTime.to_unix(row.created_at, :microsecond)

  # Generated ids are UUIDs of version 7, derived ones of version 5.
  defp derived_id?(id), do: match?(<<_time::48, 5::4, _rest::76>>, Codec.encode(id, :id))

  # What the change leaves of a reference at rest, when it wins its merge.
  defp set_reference({entry, _key, _unreadable}, {_id, held} = current, field) do
    case entry do
      %{"new_data" => %{^field => id}, "stamp" => stamp} when is_integer(stamp) ->
        seen =
          if is_map(entry["base_revisions"]),
            do: Map.get(entry["base_revisions"], field, 0),
            else: 0

        case Merge.resolve(%{field => id}, %{field => seen}, stamp, %{field => held}) do
          {_winners, []} -> {id, max(stamp, held + 1)}
          _lost -> current
        end

      _not_set ->
        current
    end
  end

  # The reference the row holds at rest, with its revision and the time the row was made.
  defp stored_reference(id, {type, name}, context) do
    with {:ok, stored, current_type} <- stored(id, type, context),
         {:ok, {^current_type, key}} <- Fill.current_reference(type, name, context) do
      if is_integer(context.stamp),
        do:
          {:ok, Map.fetch!(stored, key), Map.get(stored.__meta__.revisions, key, 0),
           created_at(stored)},
        else: :none
    else
      :at_rest -> :at_rest
      _gone_or_unreadable -> :none
    end
  end

  defp stored(_id, _type, %{at_rest?: false}), do: :at_rest

  defp stored(id, type, context) do
    with true <- Validator.attribute_value_valid?(id, :id),
         {:ok, current_type} <- Fill.current_type(type, context),
         stored when stored != nil <- EntityOperations.get(current_type, id),
         true <- Auth.can?(context.actor_id, :read, stored) do
      {:ok, stored, current_type}
    else
      _unreadable -> :none
    end
  end

  # The places of the steps count from the first of the earlier ones here.
  defp find_moved(deletes, steps, earlier) do
    start = length(earlier)
    history = Enum.with_index(earlier ++ steps)

    moved =
      for {place, member, path} <- deletes,
          steps_before = Enum.take(history, start + place),
          copies = copies_at(member, path, steps_before, model_before(steps, place)),
          copies != [],
          do: {place, copies}

    sources =
      for {_place, copies} <- moved,
          %{create: {create, source}} <- copies,
          reduce: %{} do
        acc -> Map.update(acc, create, [source], &Enum.uniq([source | &1]))
      end

    {before, since} = Enum.split_with(sources, fn {create, _fields} -> create < start end)

    %{
      before:
        before
        |> Enum.sort()
        |> Enum.flat_map(&before_steps(&1, earlier)),
      creates: Map.new(since, fn {create, fields} -> {create - start, fields} end),
      deletes: Map.new(moved, fn {place, [copy | _others]} -> {place, route(copy, start)} end)
    }
  end

  defp route(%{fills: fills, hops: hops, member: {target, _kind, _name} = member}, start) do
    fills =
      Enum.map(fills, fn
        %{place: place} = fill when place >= start -> %{fill | place: place - start}
        _created_or_before -> nil
      end)

    %{field: field(member), fills: fills, hops: hops, target: target}
  end

  # The member the step deletes, with the path its value is given from, or nil when it's given from
  # nothing or from anything but a path through a to-one.
  defp deleted({%{op: kind} = op, pre_model, post_model, _chunk_model})
       when kind in [:delete_attribute, :delete_relationship] do
    with {:ok, %Value{} = value} <- Value.fetch_old_clients_get(op),
         {member_kind, {name, type, _opts} = member} when not is_list(type) <-
           Value.fill_member(op, pre_model),
         target =
           member_kind
           |> Value.fill_target(member, op)
           |> Map.put(:option, :old_clients_get),
         %{term: {:name, [_hop, _next | _rest] = path, _type}} <-
           Value.resolve!(value, post_model, op.entity_type, target) do
      {{op.entity_type, member_kind, name}, path}
    else
      _no_path -> nil
    end
  end

  defp deleted(_step), do: nil

  defp model_before(steps, place) do
    {_op, pre_model, _post_model, _chunk_model} = Enum.at(steps, place)

    pre_model
  end

  # The copies of the member there are at the end of the given steps at the given path, with the model
  # then.
  defp copies_at(member, path, steps, model) do
    {start, since} = trace_back(member, steps)

    copies =
      Enum.reduce(since, [%{create: nil, fills: [], hops: [], member: start}], fn {step, place},
                                                                                  copies ->
        Enum.flat_map(copies, &follow_copy(&1, step)) ++ new_copies(copies, step, place)
      end)

    path = Enum.map(path, &Atom.to_string/1)

    Enum.filter(copies, fn copy ->
      hops = Enum.map(copy.hops, fn {_type, name} -> Atom.to_string(name) end)

      hops != [] and Enum.concat(hops, [field(copy.member)]) == path and
        enum_values(model, copy.member) == enum_values(model, member)
    end)
  end

  # Their order says nothing about what the attribute can hold.
  defp enum_values(model, {entity_type, :attribute, name}) do
    {_name, _type, opts} = List.keyfind!(model.entity_types[entity_type].attributes, name, 0)

    if opts[:values], do: Enum.sort(opts[:values])
  end

  defp enum_values(_model, _to_one), do: nil

  # The member as it was named when it was added or last changed its type, with the steps since.
  defp trace_back(member, steps) do
    steps
    |> Enum.reverse()
    |> Enum.reduce_while({member, []}, fn {{op, pre_model, post_model, _chunk}, _place} = step,
                                          {member, since} ->
      earlier = name_before(member, op)

      if type(pre_model, earlier) == nil or
           (updates?(op, member) and type(pre_model, earlier) != type(post_model, member)),
         do: {:halt, {member, since}},
         else: {:cont, {earlier, [step | since]}}
    end)
  end

  defp name_before({type, kind, name}, %{op: :rename_entity_type, to: type} = op),
    do: {op.from, kind, name}

  defp name_before(
         {type, :attribute, name},
         %{op: :rename_attribute, entity_type: type, to: name} = op
       ),
       do: {type, :attribute, op.from}

  defp name_before(
         {type, :relationship, name},
         %{op: :rename_relationship, entity_type: type, to: name} = op
       ),
       do: {type, :relationship, op.from}

  defp name_before(member, _op), do: member

  defp updates?(
         %{op: :update_attribute, entity_type: type, name: name},
         {type, :attribute, name}
       ),
       do: true

  defp updates?(
         %{op: :update_relationship, entity_type: type, name: name},
         {type, :relationship, name}
       ),
       do: true

  defp updates?(_op, _member), do: false

  # The member as the op leaves it, or nil when it deletes it or changes its type.
  @spec follow(member, History.step()) :: member | nil
  defp follow(
         {type, _kind, _name},
         {%{op: :delete_entity_type, entity_type: type}, _pre, _post, _chunk}
       ),
       do: nil

  defp follow(
         {type, :attribute, name},
         {%{op: :delete_attribute, entity_type: type, name: name}, _pre, _post, _chunk}
       ),
       do: nil

  defp follow(
         {type, :relationship, name},
         {%{op: :delete_relationship, entity_type: type, name: name}, _pre, _post, _chunk}
       ),
       do: nil

  defp follow(
         {type, kind, name},
         {%{op: :rename_entity_type, from: type} = op, _pre, _post, _chunk}
       ),
       do: {op.to, kind, name}

  defp follow(
         {type, :attribute, name},
         {%{op: :rename_attribute, entity_type: type, from: name} = op, _pre, _post, _chunk}
       ),
       do: {type, :attribute, op.to}

  defp follow(
         {type, :relationship, name},
         {%{op: :rename_relationship, entity_type: type, from: name} = op, _pre, _post, _chunk}
       ),
       do: {type, :relationship, op.to}

  defp follow(member, {op, pre_model, post_model, _chunk_model}) do
    if not updates?(op, member) or type(pre_model, member) == type(post_model, member),
      do: member
  end

  @spec follow_copy(copy, History.step()) :: list(copy)
  defp follow_copy(copy, step) do
    member = follow(copy.member, step)

    hops =
      Enum.map(copy.hops, fn {type, name} -> follow({type, :relationship, name}, step) end)

    if member == nil or nil in hops,
      do: [],
      else: [
        %{
          copy
          | hops: Enum.map(hops, fn {type, _kind, name} -> {type, name} end),
            member: member
        }
      ]
  end

  # The fields the step fills from the given copies, unchanged. A `create(...)` on a to-one there was
  # already made no row for the ones that had one, whose fields hold values of their own.
  defp new_copies(copies, {%{op: kind} = op, pre_model, _post_model, _chunk} = step, place)
       when kind in @fill_ops do
    case Fill.created(step) do
      nil ->
        for %{hops: hops} = copy <- copies_of(copies, most_common(step), pre_model),
            do: %{
              copy
              | fills:
                  List.replace_at(copy.fills, -1, %{place: place, reference: List.last(hops)})
            }

      %{columns: columns, reference: reference} when kind == :add_relationship ->
        for %{fill: %{backfill: {:computed, {:name, [read], _type}}} = fill} <- columns,
            copy <-
              copies_of(
                copies,
                {{op.entity_type, read}, {op.entity_type, reference.member}, fill},
                pre_model
              ),
            do: put_create(copy, place, read)

      _made_for_nils ->
        []
    end
  end

  defp new_copies(_copies, _step, _place), do: []

  # The first to-one's row is the one an update can make, from the deleted member's own row.
  defp put_create(%{hops: [_hop]} = copy, place, read),
    do: %{copy | create: {place, Atom.to_string(read)}}

  defp put_create(copy, _place, _read), do: copy

  defp copies_of(_copies, nil, _model), do: []

  defp copies_of(copies, {{type, read}, hop, fill}, model) do
    for %{member: {^type, _kind, _name} = member} = copy <- copies,
        field(member) == Atom.to_string(read),
        not shadowed?(member, model),
        do: %{
          copy
          | fills: Enum.concat(copy.fills, [nil]),
            hops: Enum.concat(copy.hops, [hop]),
            member: {fill.entity, fill.kind, fill.member}
        }
  end

  # The reference of a to-one is read by the name an attribute can have too, while a file turns the one
  # into the other.
  defp shadowed?({_type, :attribute, _name}, _model), do: false

  defp shadowed?({type, :relationship, _name} = member, model) do
    Enum.any?(model.entity_types[type].attributes, fn {name, _type, _opts} ->
      Atom.to_string(name) == field(member)
    end)
  end

  # The field of the rows pointing at the filled one that `most_common` took the value from, the to-one
  # they point by, and the fill.
  defp most_common({op, _pre_model, post_model, _chunk_model} = step) do
    with false <- is_list(type(post_model, filled_member(op))),
         %{backfill: {:computed, term}, nulls_only: false} = fill <- Fill.of(step),
         {:most_common, {:referencing, type, reference}, read, _type, _ranks} <- term do
      {{type, read}, {type, reference}, fill}
    else
      _not_moved -> nil
    end
  end

  defp filled_member(%{op: kind} = op) when kind in [:add_attribute, :update_attribute],
    do: {op.entity_type, :attribute, op.name}

  defp filled_member(op), do: {op.entity_type, :relationship, op.name}

  # The type the model gives the member, or nil when it has none of the name.
  defp type(model, {entity_type, kind, name}) do
    list_key = if kind == :attribute, do: :attributes, else: :relationships

    with {:ok, %{^list_key => members}} <- Map.fetch(model.entity_types, entity_type),
         {_name, type, _opts} <- List.keyfind(members, name, 0) do
      type
    else
      _none -> nil
    end
  end

  # The field a write sets the member by.
  defp field({_type, :attribute, name}), do: Atom.to_string(name)

  defp field({_type, :relationship, name}), do: "#{name}_id"

  # What the `create(...)` at the given place of the earlier steps makes, as the model after them names
  # it. A value worked out from several or changed by then is nil, as one that can't be read is.
  defp before_steps({place, sources}, earlier) do
    [step | since] = Enum.drop(earlier, place)
    {op, _pre_model, _post_model, _chunk_model} = step
    %{reference: reference} = created = Fill.created(step)

    with {entity_type, _kind, name} <-
           follow_all({op.entity_type, :relationship, reference.member}, since),
         {target, _target_kind, _id} <- follow_type(created.target, since) do
      columns = Enum.flat_map(created.columns, &later_column(&1, op.entity_type, since))

      [
        %{
          created: %{
            created
            | columns: columns,
              reference: %{reference | entity: entity_type, field: "#{name}_id", member: name},
              target: target
          },
          entity: entity_type,
          sources: Enum.flat_map(sources, &later_field(&1, op.entity_type, since))
        }
      ]
    else
      nil -> []
    end
  end

  defp follow_all(member, steps) do
    Enum.reduce_while(steps, member, fn step, member ->
      case follow(member, step) do
        nil -> {:halt, nil}
        followed -> {:cont, followed}
      end
    end)
  end

  # No op names the id of a type, so it goes wherever the type does.
  defp follow_type(type, steps), do: follow_all({type, :attribute, :id}, steps)

  defp later_field(field, entity_type, [{_op, model, _post_model, _chunk_model} | _later] = steps) do
    case later_member(field, entity_type, model, steps) do
      nil -> []
      member -> [field(member)]
    end
  end

  defp later_field(field, _entity_type, []), do: [field]

  defp later_member(field, entity_type, model, steps) do
    entry = model.entity_types[entity_type]
    attributes = for {name, _type, _opts} <- entry.attributes, do: {entity_type, :attribute, name}

    references =
      for {name, type, _opts} <- entry.relationships,
          not is_list(type),
          do: {entity_type, :relationship, name}

    with member when member != nil <-
           Enum.find(attributes ++ references, &(field(&1) == field)),
         do: follow_all(member, steps)
  end

  defp later_column(column, _entity_type, []), do: [column]

  defp later_column(%{fill: fill} = column, entity_type, steps) do
    case follow_all({fill.entity, fill.kind, fill.member}, steps) do
      nil ->
        []

      {target, _kind, name} = member ->
        fill = %{
          fill
          | backfill: later_backfill(fill, entity_type, steps),
            entity: target,
            field: field(member),
            member: name
        }

        [%{column | fill: fill, labels: later_labels(column.fill, entity_type, steps)}]
    end
  end

  # What the values of an enum a column is copied from are called in the column after the given steps, by
  # what they're called in the enum then. The two can rename, delete and add values each on its own.
  defp later_labels(
         %{backfill: {:computed, {:name, [read], {:enum, _owner, _name, _values}}}} = fill,
         entity_type,
         [{_op, model, _post_model, _chunk_model} | _later] = steps
       ) do
    source = {entity_type, :attribute, read}
    target = {fill.entity, :attribute, fill.member}

    with {source_values, later_source_values} <- values_around(source, model, steps),
         {_target_values, later_target_values} <- values_around(target, model, steps) do
      copied =
        Map.new(source_values, &{later_label(&1, source, steps), later_label(&1, target, steps)})

      # One added since goes by its own name, on either side, unless that's what another is called now.
      kept = Map.delete(copied, nil)
      added = later_target_values -- Map.values(kept)

      Map.new(later_source_values, fn value ->
        {Codec.encode_enum_value(value), encoded_label(value, copied[value], added)}
      end)
    else
      nil -> %{}
    end
  end

  defp later_labels(_fill, _entity_type, _steps), do: %{}

  # The values the enum has in the given model and after the steps, or nil when it's gone or retyped.
  defp values_around(member, model, steps) do
    {_op, _pre_model, later_model, _chunk_model} = List.last(steps)

    with later when later != nil <- follow_all(member, steps),
         values when values != nil <- enum_values(model, member),
         do: {values, enum_values(later_model, later)}
  end

  # The rows at rest take only what a chunk leaves, so a value it deletes and adds again stayed on them.
  defp later_label(value, member, steps) do
    {value, _member} =
      steps
      |> Enum.chunk_by(fn {_op, _pre_model, _post_model, chunk_model} -> chunk_model end)
      |> Enum.reduce({value, member}, &follow_chunk/2)

    value
  end

  defp later_backfill(
         %{backfill: {:computed, {:name, [read], type}} = backfill},
         entity_type,
         steps
       ) do
    [{_op, model, _post_model, _chunk_model} | _later] = steps

    if List.keymember?(Entity.system_attributes(), read, 0) do
      # No op changes one of these.
      backfill
    else
      case later_member(Atom.to_string(read), entity_type, model, steps) do
        nil -> {:constant, nil}
        {_type, :attribute, name} -> {:computed, {:name, [name], type}}
        {_type, :relationship, name} -> {:computed, {:name, [Resolver.reference_key(name)], type}}
      end
    end
  end

  defp later_backfill(
         %{backfill: {:computed, {:value, value, _type}}} = fill,
         _entity_type,
         steps
       ),
       do: {:constant, later_label(value, {fill.entity, fill.kind, fill.member}, steps)}

  defp later_backfill(_fill, _entity_type, _steps), do: {:constant, nil}

  # A label can be false, so only nil stands for none.
  defp encoded_label(value, nil, added) do
    if value in added, do: Codec.encode_enum_value(value)
  end

  defp encoded_label(_value, label, _added), do: Codec.encode_enum_value(label)

  defp follow_chunk(steps, {value, member}) do
    case Enum.reduce(steps, {value, member}, &follow_value/2) do
      {{:deleted, _value}, later_member} -> {nil, later_member}
      followed -> followed
    end
  end

  defp follow_value({op, _pre_model, _post_model, _chunk_model} = step, {value, member}),
    do: {later_value(value, member, op), follow(member, step)}

  # A value of an enum goes by what the ops made of it. A deleted one is kept for the rest of its chunk,
  # which can add it again.
  defp later_value(
         value,
         {type, :attribute, name},
         %{op: :rename_enum_value, entity_type: type, attribute: name, from: value} = op
       ),
       do: op.to

  defp later_value(
         value,
         {type, :attribute, name},
         %{op: :delete_enum_value, entity_type: type, attribute: name, value: value}
       ),
       do: {:deleted, value}

  defp later_value(
         {:deleted, value},
         {type, :attribute, name},
         %{op: :add_enum_value, entity_type: type, attribute: name, value: value}
       ),
       do: value

  defp later_value(value, _member, _op), do: value
end
