defmodule Hologram.Mutation.Translation do
  @moduledoc false

  # A batch built against an older data model, rewritten into the batch a client of the running
  # model would have sent for the same writes. It works on the batch as it arrived, before anything
  # is parsed, so everything after it - the parse, the clocks, the permission checks, the
  # constraints, the merge - judges the rewritten batch as it judges any other: no check is skipped
  # or loosened for a write that is older than the model.
  #
  # The steps are the ops of every migration file since the batch's point of the history, each with
  # the model before and after it and the one its chunk of the file leaves (see
  # `Hologram.Migration.History.steps_since/1`), walked in order, so a chain of several deploys
  # reads as one. An op changes each write that names what it changes, in the names the walk has
  # reached by then.
  #
  # Alongside the rewritten batch comes what it takes to answer in the write's own terms: where
  # each rewritten write came from, and what each write's fields are called now and were called
  # then.

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Codec
  alias Hologram.Entity
  alias Hologram.Entity.Validator
  alias Hologram.Job
  alias Hologram.Migration.History
  alias Hologram.Mutation.Translation.BatchRows
  alias Hologram.Mutation.Translation.Cast
  alias Hologram.Mutation.Translation.Fill

  # The ops of a write that is dropped when what it acts on is gone.
  @dropped_ops ["cancel", "delete"]

  @edge_ops ["add_relationship", "delete_relationship"]

  # The ops besides modify_attribute and modify_relationship whose backfill or declared default can
  # fill a member.
  @fill_ops [:add_attribute, :add_relationship]

  @framework_attributes Enum.map(Job.framework_attribute_names(), &Atom.to_string/1)

  @framework_owned Enum.map(Job.framework_field_names(), &Atom.to_string/1)

  @grant_label Codec.encode_enum_value(RoleGrant)

  # Keyed by the index of the write as the batch spelled it, written as a string, the way every
  # answer keys its writes.
  @type info :: %{
          leads: %{non_neg_integer => non_neg_integer},
          filled: %{String.t() => list(String.t())},
          holds: %{String.t() => %{String.t() => list(String.t())}},
          left_out: %{String.t() => %{String.t() => any}},
          names: %{String.t() => %{String.t() => String.t()}},
          positions: list(non_neg_integer)
        }

  @doc """
  Returns the given batch, as the request decoded it, rewritten along the given steps, with what
  the answer needs to speak of it in the batch's own terms:

  - `positions` - the index each rewritten write had in the batch as it arrived, in order
  - `leads` - for a call whose leading write no current write can be, the index its first
    rewritten write has, mapped to the index the call started at in the batch as it arrived, which
    a refusal of the call is answered under
  - `names` - per write as it arrived, each of its type's fields renamed since, under its current
    name, mapped to the name the write spelled it by, and each relationship widened since, mapped to
    the reference field it had
  - `filled` - per write as it arrived, the fields a fill gave it that it didn't send, under their
    current names
  - `holds` - per write a fill gave a field, each of its fields under its current name, mapped to the
    fields the write sent that it holds or was made from, spelled as it spelled them, without those a
    link of the write holds, as a link is never kept out by a newer edit
  - `left_out` - per write as it arrived, the fields and values it carried that no current write
    can, spelled as it spelled them, its amounts under `"$deltas"`, and for a link added to a
    relationship deleted since, the target under the relationship, or what the write set the
    reference to under its field when the relationship was widened before. A nil a create sent is
    not one

  A write left with nothing to write is dropped, and so is a delete or a cancel of a type deleted
  since, or a revocation of a role deleted since. Any other write of a deleted type, or grant of a
  deleted role, answers `{:rejected, index, reason}`, the index the write's call started at in the
  batch as it arrived, and so does a write whose value of an attribute retyped since can't be cast
  to the type, or that moves a counter no longer an integer, with its violations as the reason,
  under the field's name as the write spelled it.

  A to-one widened to a to-many since is set through a link: a create or an update setting it
  becomes the write and the link, at the same index, or the link alone when an update carried
  nothing else. An update that says which target the reference had before also becomes the removal
  of the link to that target, unless it's the one it sets, and setting the reference to nil becomes
  the removal alone, or nothing when it was nil before. A nil of an update that doesn't say what the
  reference was is left out, as a to-many holds no nil.

  A member added since, or made required since, is filled the way the rows at rest were (see
  `Hologram.Mutation.Translation.Fill`): a create not carrying it, and a create or an update setting
  one made required to nil, take its backfill or declared default, and so does an update carrying a
  field the backfill reads that no current write can carry, as a split or a merge reads one. A field
  a fill read is not left out when it goes, unless every field filled from it goes too. A filled
  field no write may set any more is still read by the later fills, and leaves the write after the
  walk, with no report of its own.

  A fill reads a row the batch makes or changes, the write's own included, as the whole batch leaves
  it, and one the batch deletes as gone. Any other row is read as it is at rest. A row at rest other
  than the write's own, one the batch changes included, is read only when the given acting user, nil
  for a visitor, may read it as it stands there. One they may not read counts as missing: like a row
  that is nowhere, it's left out of a set, and a fill reading through a reference to it can't read its
  source. A field that is server-only in the current model is read from no row but the write's own,
  unless the batch's sender set it there: a fill reading it can't read its source, nor can one reading
  what a fill made from it in another row.

  A to-one of the write is read through by the reference the write carries, in the type the to-one
  pointed at then, whatever became of the relationship since. A write whose fill can't read its
  source, like a field of another row gone since, or whose fill raises, lands without the value,
  except a create of a member that was required when it was added or made required and still is,
  that a write may still set and that no later fill gives a value, which answers
  `{:rejected, index, :unfillable}`.

  A field a fill was tried for and couldn't give the write, or that holds a value no cast took, is
  one the later fills of the write can't read either, whatever an update's row holds of it at rest,
  until a later step gives the field a value or deletes it.

  The rewritten batch keeps the batch's own data model digest. Anything malformed left in it is
  passed through as it is, for the parse to refuse. What the rewriting takes out or drops is not
  parsed, and a `same_call` marker is judged by the rewritten batch: one after a dropped write is
  taken off, and one on an edge after a create can join the create's link.
  """
  @spec translate(map, list(History.step()), Entity.id() | nil) ::
          {:ok, map, info}
          | {:rejected, non_neg_integer,
             :deleted_role | :deleted_type | :unfillable | %{atom => list}}
  def translate(raw, steps, actor_id) do
    case Map.get(raw, "writes") do
      entries when is_list(entries) ->
        call_starts = call_starts(entries)

        walked = %{
          actor_id: actor_id,
          chunk: nil,
          chunk_typed: MapSet.new(),
          current: current_model(steps),
          filled: %{},
          hidden: %{},
          holds: %{},
          later: steps,
          left_out: %{},
          originals: List.to_tuple(entries),
          read: %{},
          refused: nil,
          renamed: %{},
          taken_read: %{},
          uncast: %{},
          unfillable: %{},
          unfilled: %{},
          widened: MapSet.new(),
          writes: Enum.with_index(entries)
        }

        walked =
          steps
          |> Enum.reduce(walked, fn step, acc ->
            step(step, enter_chunk(%{acc | later: tl(acc.later)}, step))
          end)
          |> take_withheld_fills()
          |> leave_out_withheld(steps)
          |> leave_out_unheld()

        case refused(walked) do
          {index, reason} ->
            {:rejected, elem(call_starts, index), reason}

          nil ->
            walked = drop_emptied(walked)

            {writes, leads} = open_calls(walked, call_starts)

            {:ok, Map.put(raw, "writes", Enum.map(writes, &elem(&1, 0))),
             info(%{walked | writes: writes}, leads)}
        end

      _not_a_list ->
        {:ok, raw,
         %{filled: %{}, holds: %{}, leads: %{}, left_out: %{}, names: %{}, positions: []}}
    end
  end

  defp current_model([]), do: nil

  defp current_model(steps) do
    {_op, _pre_model, post_model, _chunk_model} = List.last(steps)

    post_model
  end

  # A field filled with the default its chunk leaves, or cast in it, is in the type the chunk leaves
  # until it ends.
  defp enter_chunk(%{chunk: chunk} = walked, {_op, _pre_model, _post_model, chunk}), do: walked

  defp enter_chunk(walked, {_op, _pre_model, _post_model, chunk_model}) do
    %{walked | chunk: chunk_model, chunk_typed: MapSet.new()}
  end

  # The index each write's call starts at in the batch as it arrived, the way the envelope reads a
  # call: a write marked same_call joins the call of the write before it.
  defp call_starts(entries) do
    entries
    |> Enum.with_index()
    |> Enum.map_reduce(nil, fn {entry, index}, start ->
      start = if same_call?(entry) and start != nil, do: start, else: index

      {start, start}
    end)
    |> elem(0)
    |> List.to_tuple()
  end

  defp info(walked, leads) do
    names =
      for {entry, index} <- walked.writes,
          renamed = Map.get(walked.renamed, type_label(entry), %{}),
          renamed != %{},
          into: %{},
          do: {Integer.to_string(index), renamed}

    %{
      filled: filled_fields(walked),
      holds: held_fields(walked),
      leads: leads,
      left_out: walked.left_out,
      names: names,
      positions: Enum.map(walked.writes, &elem(&1, 1))
    }
  end

  defp filled_fields(walked) do
    for {%{"data" => %{} = data}, index} <- walked.writes,
        fields = filled_names(walked, index, data),
        fields != [],
        into: %{},
        do: {Integer.to_string(index), fields}
  end

  defp filled_names(walked, index, data) do
    data
    |> Map.keys()
    |> Enum.filter(&filled?(walked, index, &1))
  end

  # Only a write a fill gave a field to needs them.
  defp held_fields(walked) do
    links = linked_holds(walked)

    for {%{"data" => %{} = data} = entry, index} <- walked.writes,
        is_map_key(walked.holds, index),
        into: %{} do
      linked = Map.get(links, index, MapSet.new())

      held =
        Map.new(data, fn {field, _value} ->
          names =
            walked
            |> holds_of(index, type_label(entry), field)
            |> MapSet.difference(linked)
            |> Enum.sort()

          {field, names}
        end)

      {Integer.to_string(index), held}
    end
  end

  # What the links of each write hold, gathered in one pass, as a write can have many.
  defp linked_holds(walked) do
    for {%{"op" => op, "relationship" => name} = edge, index} when op in @edge_ops <-
          walked.writes,
        reduce: %{} do
      acc ->
        held = holds_of(walked, index, type_label(edge), {:links, name})

        Map.update(acc, index, held, &MapSet.union(&1, held))
    end
  end

  # What the write sent that the field holds: its own value, when it sent one, and what a fill made it
  # from.
  defp holds_of(walked, index, label, field) do
    made_from =
      walked.holds
      |> Map.get(index, %{})
      |> Map.get(field, MapSet.new())

    if filled?(walked, index, field),
      do: made_from,
      else: MapSet.put(made_from, spelled(walked, label, field_name(field)))
  end

  defp field_name({:links, name}), do: name

  defp field_name(field), do: field

  defp step({%{op: :rename_attribute} = op, _pre_model, _post_model, _chunk_model}, walked) do
    label = Codec.encode_enum_value(op.entity)
    from = Atom.to_string(op.from)
    to = Atom.to_string(op.to)

    walked
    |> move_field(label, from, to)
    |> update_writes(label, &rename_field(&1, from, to))
    |> put_renamed(label, from, to)
  end

  # A to-one is set through its reference field, a to-many through edge entries naming it.
  defp step({%{op: :rename_relationship} = op, pre_model, _post_model, _chunk_model}, walked) do
    label = Codec.encode_enum_value(op.entity)
    from = Atom.to_string(op.from)
    to = Atom.to_string(op.to)

    if to_many?(pre_model, op.entity, op.from) do
      walked
      |> move_field(label, {:links, from}, {:links, to})
      |> update_writes(label, &rename_edge(&1, from, to))
      |> put_renamed(label, from, to)
    else
      walked
      |> move_field(label, "#{from}_id", "#{to}_id")
      |> update_writes(label, &rename_field(&1, "#{from}_id", "#{to}_id"))
      |> put_renamed(label, from, to)
      |> put_renamed(label, "#{from}_id", "#{to}_id")
    end
  end

  # A type is named by its label, in a write's own type and, on a grant, in the type the grant is
  # scoped to - the only place a type is a value, as the grant store's entity_type column is the
  # only one a type rename relabels at rest. What a write's fields were called goes with the type.
  defp step({%{op: :rename_entity} = op, _pre_model, _post_model, _chunk_model}, walked) do
    from = Codec.encode_enum_value(op.from)
    to = Codec.encode_enum_value(op.to)

    walked
    |> update_writes(from, &Map.put(&1, "type", to))
    |> move_renamed(from, to)
    |> update_writes(
      @grant_label,
      &relabel_grant(&1, "entity_type", from, to, fn _data -> true end)
    )
  end

  # A value is spelled by its label, which only a write's values carry.
  defp step({%{op: :rename_enum_value} = op, _pre_model, _post_model, _chunk_model}, walked) do
    attribute = Atom.to_string(op.attribute)
    from = Codec.encode_enum_value(op.from)
    to = Codec.encode_enum_value(op.to)

    update_writes(walked, Codec.encode_enum_value(op.entity), fn
      %{"data" => %{^attribute => ^from} = data} = entry ->
        Map.put(entry, "data", Map.put(data, attribute, to))

      entry ->
        entry
    end)
  end

  # A role of one type shares its label with the same name on any other, so only the grants scoped
  # to that type are its own. A global role's label is its module, which nothing else holds.
  defp step(
         {%{op: :rename_role, entity: entity_type} = op, _pre_model, _post_model, _chunk_model},
         walked
       ) do
    scope = Codec.encode_enum_value(entity_type)
    from = Codec.encode_enum_value(op.from)
    to = Codec.encode_enum_value(op.to)

    update_writes(
      walked,
      @grant_label,
      &relabel_grant(&1, "role", from, to, fn data -> data["entity_type"] == scope end)
    )
  end

  defp step({%{op: :rename_role} = op, _pre_model, _post_model, _chunk_model}, walked) do
    from = Codec.encode_enum_value(op.from)
    to = Codec.encode_enum_value(op.to)

    update_writes(
      walked,
      @grant_label,
      &relabel_grant(&1, "role", from, to, fn _data -> true end)
    )
  end

  # A field gone leaves every write of its type, and what a write set it to goes with the answer.
  # So does what the write called it: a field of the same name added later is another field.
  defp step({%{op: :delete_attribute} = op, _pre_model, _post_model, _chunk_model}, walked) do
    label = Codec.encode_enum_value(op.entity)
    field = Atom.to_string(op.name)

    walked
    |> update_walked(label, &take_field(&1, &2, label, field))
    |> forget_renamed(label, [field])
  end

  defp step({%{op: :delete_relationship} = op, pre_model, _post_model, _chunk_model}, walked) do
    label = Codec.encode_enum_value(op.entity)
    name = Atom.to_string(op.name)

    if to_many?(pre_model, op.entity, op.name) do
      walked
      |> take_edges(label, name)
      |> forget_renamed(label, [name])
    else
      field = "#{name}_id"

      walked
      |> update_walked(label, &take_reference(&1, &2, label, field))
      |> forget_renamed(label, [name, field])
    end
  end

  # A row of a type gone is gone with it, and so are the grants scoped to the type, whose roles went
  # with it. A type of the same name created later is another type.
  defp step({%{op: :delete_entity} = op, _pre_model, _post_model, _chunk_model}, walked) do
    label = Codec.encode_enum_value(op.entity)

    walked
    |> Map.update!(:renamed, &Map.delete(&1, label))
    |> remove_writes(fn entry ->
      cond do
        type_label(entry) == label -> :deleted_type
        grant_data(entry)["entity_type"] == label -> :deleted_role
        true -> nil
      end
    end)
  end

  defp step(
         {%{op: :delete_role, entity: entity_type} = op, _pre_model, _post_model, _chunk_model},
         walked
       ) do
    scope = Codec.encode_enum_value(entity_type)
    role = Codec.encode_enum_value(op.name)

    remove_writes(walked, fn entry ->
      data = grant_data(entry)

      if data["entity_type"] == scope and data["role"] == role, do: :deleted_role
    end)
  end

  defp step({%{op: :delete_role} = op, _pre_model, _post_model, _chunk_model}, walked) do
    role = Codec.encode_enum_value(op.role)

    remove_writes(walked, fn entry ->
      if grant_data(entry)["role"] == role, do: :deleted_role
    end)
  end

  # The grant store is emptied: no grant made before it is one the store holds after it.
  defp step({%{op: :delete_role_grants}, _pre_model, _post_model, _chunk_model}, walked) do
    remove_writes(walked, fn entry ->
      if grant_data(entry) != %{}, do: :deleted_role
    end)
  end

  # A value of an attribute retyped is cast as the column holding it was, at the op's place in the
  # walk, so the ops after it read the value it was cast to. The column is cast once per chunk, to
  # the type the chunk leaves, so a value is too, whatever types the chunk's ops go through. A value
  # the cast refuses refuses the write, and so does an amount moving a counter no longer an integer,
  # the only type one moves - unless a later op takes the field from the write, which then has
  # nothing wrong to write. A nil the op makes required is filled after the cast, as the column was
  # cast before its nulls were filled.
  defp step({%{op: :modify_attribute} = op, pre_model, post_model, chunk_model} = step, walked) do
    {from_type, from_opts} = attribute_member(pre_model, op.entity, op.name)
    {op_type, _op_opts} = attribute_member(post_model, op.entity, op.name)

    cast =
      if from_type == op_type,
        do: walked,
        else:
          cast_writes(walked, op, {from_type, from_opts}, chunk_type(chunk_model, op, op_type))

    fill_writes(cast, step, walked)
  end

  defp step({%{op: kind}, _pre_model, _post_model, _chunk_model} = step, walked)
       when kind in @fill_ops do
    fill_writes(walked, step)
  end

  # A to-one turned to-many is named by its edges from here on, which the write spelled by the
  # reference field the relationship had.
  defp step(
         {%{op: :modify_relationship} = op, pre_model, post_model, _chunk_model} = step,
         walked
       ) do
    if to_many?(post_model, op.entity, op.name) and not to_many?(pre_model, op.entity, op.name) do
      label = Codec.encode_enum_value(op.entity)
      name = Atom.to_string(op.name)

      walked
      |> widen_writes(label, name)
      |> put_widened_name(label, name)
    else
      fill_writes(walked, step)
    end
  end

  # Every other op leaves a write as it is: its additions, constraints and the like are judged by
  # the current rules when the rewritten batch is parsed and applied.
  defp step(_step, walked), do: walked

  # A field a fill gave a write that no write may set any more leaves it: the later fills had it to
  # read, and nothing the write sent goes with it.
  defp take_withheld_fills(%{current: nil} = walked), do: walked

  defp take_withheld_fills(walked) do
    types = types_by_label(walked.current)

    {writes, walked} =
      Enum.map_reduce(walked.writes, walked, &take_withheld_fills(&1, &2, types))

    %{walked | writes: writes}
  end

  defp take_withheld_fills({entry, index} = write, walked, types) do
    with {:ok, fields} <- Map.fetch(walked.filled, index),
         %{"data" => %{} = data} <- entry,
         {:ok, entity_type} <- Map.fetch(types, type_label(entry)) do
      withheld =
        Enum.filter(fields, fn field ->
          Map.has_key?(data, field) and Fill.withheld?(walked.current, entity_type, field)
        end)

      walked =
        Enum.reduce(withheld, walked, fn field, acc ->
          forget_field(acc, index, field)
        end)

      {{Map.put(entry, "data", Map.drop(data, withheld)), index}, walked}
    else
      _not_filled -> {write, walked}
    end
  end

  # What went as a fill had read it is left out after all when no field filled from it is left.
  defp leave_out_unheld(walked) do
    Enum.reduce(walked.taken_read, walked, fn {index, values}, acc ->
      held =
        acc.holds
        |> Map.get(index, %{})
        |> Map.values()
        |> Enum.reduce(MapSet.new(), &MapSet.union/2)

      put_left_out(acc, index, Map.reject(values, fn {name, _value} -> name in held end))
    end)
  end

  # A write may not set a field server-only or the framework's to write - a client is never told
  # the one exists - and a field made either since the batch's point is one no current write can
  # carry, so it is left out like a field deleted since. Asked of the running model, at the end of
  # the walk, since a field turns server-only through a change rather than an op of its own. A field
  # that was already either at the batch's point is no field its client could write, and is left
  # for the parse to refuse. The model doesn't say which types are jobs, so a type that carried
  # every attribute the framework writes was one.
  defp leave_out_withheld(walked, []), do: walked

  defp leave_out_withheld(walked, [{_op, point_model, _post_model, _chunk_model} | _later]) do
    models = %{
      current: walked.current,
      current_types: types_by_label(walked.current),
      point: point_model,
      point_types: types_by_label(point_model)
    }

    {writes, walked} = Enum.map_reduce(walked.writes, walked, &leave_out_withheld(&1, &2, models))

    %{walked | writes: writes}
  end

  defp leave_out_withheld({entry, index} = write, walked, models) do
    label = type_label(entry)

    with true <- is_map(entry),
         {:ok, entity_type} <- Map.fetch(models.current_types, label),
         {:ok, point_type} <-
           Map.fetch(models.point_types, type_label(elem(walked.originals, index))) do
      renamed = Map.get(walked.renamed, label, %{})

      entry
      |> carried_fields()
      |> Enum.filter(fn field ->
        Fill.withheld?(models.current, entity_type, field) and
          settable?(models.point, point_type, Map.get(renamed, field, field)) and
          not (field in @framework_owned and job_shaped?(models.point, point_type))
      end)
      |> Enum.reduce({write, walked}, fn field, {write, acc} ->
        take_reference(write, acc, label, field)
      end)
    else
      _not_an_entity_write -> {write, walked}
    end
  end

  defp carried_fields(entry) do
    ["based_on", "data", "deltas"]
    |> Enum.flat_map(fn part ->
      case Map.get(entry, part) do
        fields when is_map(fields) -> Map.keys(fields)
        _absent -> []
      end
    end)
    |> Enum.uniq()
  end

  defp settable?(model, entity_type, field) do
    case attribute_opts(model, entity_type, field) do
      {:ok, opts} -> opts[:server_only] != true
      :error -> reference_field?(model, entity_type, field)
    end
  end

  defp reference_field?(model, entity_type, field) do
    model.entities
    |> Map.fetch!(entity_type)
    |> Map.fetch!(:relationships)
    |> Enum.any?(fn {name, type, _opts} -> not is_list(type) and "#{name}_id" == field end)
  end

  defp job_shaped?(model, entity_type) do
    Enum.all?(
      @framework_attributes,
      &match?({:ok, _opts}, attribute_opts(model, entity_type, &1))
    )
  end

  defp attribute_opts(model, entity_type, field) do
    model.entities
    |> Map.fetch!(entity_type)
    |> Map.fetch!(:attributes)
    |> Enum.find_value(:error, fn {name, _type, opts} ->
      if Atom.to_string(name) == field, do: {:ok, opts}
    end)
  end

  defp types_by_label(model) do
    Map.new(model.entities, fn {entity_type, _entry} ->
      {Codec.encode_enum_value(entity_type), entity_type}
    end)
  end

  # An update the walk took every value and amount from writes nothing, and is dropped - what it
  # carried goes with the answer, or is written by the edges that came of it. One whose previous
  # targets aren't all those of references it set is left for the parse to refuse.
  defp drop_emptied(walked) do
    writes =
      Enum.reject(walked.writes, fn {entry, index} ->
        is_map(entry) and entry["op"] == "update" and
          (Map.has_key?(walked.left_out, Integer.to_string(index)) or index in walked.widened) and
          Enum.all?(["data", "deltas", "was"], &empty_part?(entry[&1]))
      end)

    %{walked | writes: writes}
  end

  defp empty_part?(nil), do: true

  defp empty_part?(fields) when is_map(fields), do: map_size(fields) == 0

  defp empty_part?(_malformed), do: false

  # A call whose leading write was dropped is led by the first of its writes left, which the
  # envelope admits only unmarked. A refusal of the call is still answered under the place the
  # call started at.
  defp open_calls(walked, call_starts) do
    {writes, {leads, _previous_call}} =
      walked.writes
      |> Enum.with_index()
      |> Enum.map_reduce({%{}, nil}, fn {{entry, index}, place}, {leads, previous_call} ->
        call = elem(call_starts, index)

        cond do
          not same_call?(entry) or call == previous_call ->
            {{entry, index}, {leads, call}}

          call != index ->
            {{Map.delete(entry, "same_call"), index}, {Map.put(leads, place, call), call}}

          # An edge of an update dropped since, which led the call itself.
          index in walked.widened ->
            {{Map.delete(entry, "same_call"), index}, {leads, call}}

          true ->
            {{entry, index}, {leads, call}}
        end
      end)

    {writes, leads}
  end

  defp same_call?(%{"same_call" => true}), do: true

  defp same_call?(_entry), do: false

  # The writes the given function names a reason for are taken out of the batch: a delete, a
  # revocation or a cancel of what is gone has nothing left to act on, and is dropped, and any other
  # refuses the batch. The walk goes on, so the refusal named is that of the first write the batch
  # sent, as the parse names the first write it refuses, whichever step it is refused at.
  defp remove_writes(walked, reason_of) do
    reason_of = fn entry -> if is_map(entry), do: reason_of.(entry) end

    refused =
      Enum.find_value(walked.writes, fn {entry, index} ->
        reason = reason_of.(entry)

        if reason != nil and entry["op"] not in @dropped_ops, do: {index, reason}
      end)

    %{
      walked
      | refused: first_refused(walked.refused, refused),
        writes: Enum.reject(walked.writes, fn {entry, _index} -> reason_of.(entry) end)
    }
  end

  # The first write the batch is refused for. One a fill couldn't give a required field is judged
  # when the walk ends, as a later fill can give it the field, and so is one holding a value no cast
  # took.
  defp refused(walked) do
    walked
    |> first_unfillable()
    |> first_refused(walked.refused)
    |> first_refused(first_uncast(walked))
  end

  defp first_unfillable(walked) do
    Enum.find_value(walked.writes, fn {_entry, index} ->
      unfillable = Map.get(walked.unfillable, index, MapSet.new())

      if MapSet.size(unfillable) > 0, do: {index, :unfillable}
    end)
  end

  defp first_refused({index, _reason} = earlier, {later_index, _later_reason})
       when index < later_index,
       do: earlier

  defp first_refused(earlier, nil), do: earlier

  defp first_refused(_earlier, refused), do: refused

  # The type the chunk leaves the attribute, the op's own when the chunk deletes it.
  defp chunk_type(chunk_model, op, op_type) do
    with {:ok, %{attributes: attributes}} <- Map.fetch(chunk_model.entities, op.entity),
         {_name, type, _opts} <- List.keyfind(attributes, op.name, 0) do
      type
    else
      _deleted -> op_type
    end
  end

  defp cast_writes(walked, op, from, to_type) do
    label = Codec.encode_enum_value(op.entity)
    field = Atom.to_string(op.name)
    spelled = spelled(walked, label, field)

    {writes, walked} =
      Enum.map_reduce(walked.writes, walked, fn {entry, index} = write, acc ->
        if is_map(entry) and type_label(entry) == label and not uncast?(acc, index, field) and
             {index, field} not in walked.chunk_typed,
           do: cast_write(write, acc, {field, spelled}, from, to_type),
           else: {write, acc}
      end)

    %{walked | writes: writes}
  end

  # A value the cast refuses stays as the write sent it, so a later op can still take it, and the
  # write's violations wait for the end of the walk.
  defp cast_write({entry, index}, walked, {field, spelled}, from, to_type) do
    {cast, cast_violations} = cast_value(entry, field, from, to_type)

    counter_violations =
      if to_type != :integer and match?(%{^field => _amount}, Map.get(entry, "deltas")),
        do: [{:counter, to_type}],
        else: []

    case cast_violations ++ counter_violations do
      [] ->
        {{cast, index}, put_chunk_typed(walked, index, cast, field)}

      violations ->
        uncast = Map.get(walked.uncast, index, %{})
        uncast = Map.put(uncast, field, {spelled, violations})

        {{entry, index}, %{walked | uncast: Map.put(walked.uncast, index, uncast)}}
    end
  end

  # A nil a later op of the chunk fills is filled in the type of that op, so it isn't cast yet.
  defp put_chunk_typed(walked, index, entry, field) do
    case entry do
      %{"data" => %{^field => value}} when value != nil ->
        %{walked | chunk_typed: MapSet.put(walked.chunk_typed, {index, field})}

      _no_value ->
        walked
    end
  end

  defp cast_value(entry, _field, {type, _opts}, type), do: {entry, []}

  defp cast_value(entry, field, {from_type, from_opts}, to_type) do
    with %{^field => value} = data <- Map.get(entry, "data"),
         {:ok, cast} <- Cast.value(value, from_type, to_type, from_opts) do
      {Map.put(entry, "data", Map.put(data, field, cast)), []}
    else
      :error -> {entry, [{:cast, to_type}]}
      _absent -> {entry, []}
    end
  end

  defp uncast?(walked, index, field) do
    walked.uncast
    |> Map.get(index, %{})
    |> Map.has_key?(field)
  end

  # The first write left in the batch holding a value no cast took, with its violations under the
  # names the write spelled them by - each an op's own, so its atom exists.
  defp first_uncast(walked) do
    Enum.find_value(walked.writes, fn {_entry, index} ->
      case Map.fetch(walked.uncast, index) do
        {:ok, fields} when fields != %{} ->
          {index,
           Map.new(fields, fn {_field, {spelled, violations}} ->
             {String.to_existing_atom(spelled), violations}
           end)}

        _none ->
          nil
      end
    end)
  end

  defp fill_writes(walked, step), do: fill_writes(walked, step, walked)

  # What the fill reads of the batch is spelled as it was before the op.
  defp fill_writes(walked, {op, pre_model, _post_model, _chunk_model} = step, before) do
    case Fill.of(step) do
      nil ->
        walked

      fill ->
        context = %{
          actor_id: walked.actor_id,
          batch: batch_rows(before, fill),
          current: walked.current,
          entity: op.entity,
          hidden: before.hidden,
          index: nil,
          later: walked.later,
          model: pre_model,
          unreadable: MapSet.new()
        }

        update_walked(
          walked,
          Codec.encode_enum_value(op.entity),
          &fill_write(&1, &2, fill, context)
        )
    end
  end

  # Only a computed fill reads the batch.
  defp batch_rows(_walked, %{backfill: {:constant, _value}}), do: BatchRows.new([], & &1)

  defp batch_rows(walked, _fill) do
    BatchRows.new(walked.writes, &unreadable(walked, &1))
  end

  defp fill_write({entry, index} = write, walked, fill, context) do
    context = %{context | index: index, unreadable: unreadable(walked, write)}

    case fill_data(entry, fill, context) do
      %{} = data ->
        case Fill.value(fill, entry, context) do
          {:ok, value, read, hidden?} ->
            walked = put_hidden(walked, index, fill.field, hidden?)

            put_fill({entry, index}, walked, {fill, data, value, read}, context)

          failed ->
            {write, put_failed_fill(walked, index, failed, fill, context)}
        end

      _not_to_fill ->
        {write, walked}
    end
  end

  defp put_fill({entry, index}, walked, {fill, data, value, read}, context) do
    label = type_label(entry)

    filled = Map.put(entry, "data", Map.put(data, fill.field, value))

    walked =
      walked
      |> put_hold(index, label, fill.field, read)
      |> put_chunk_default(index, fill)
      |> forget_unfilled(index, fill.field)

    # What a fill of a field no write may set any more read isn't in what lands.
    read = if withheld_fill?(fill, context), do: [], else: read

    # A field the write didn't send under its name has nothing of the write's to answer with if
    # it goes later. One it sent still is based on the revision the write knew.
    if sent?(walked, index, data, fill.field) do
      {{filled, index}, put_read(walked, index, label, read)}
    else
      {{drop_revision(filled, fill.field), index},
       walked
       |> put_filled(index, fill.field)
       |> put_read(index, label, [fill.field | read])}
    end
  end

  # A field no write may set any more is filled for the later fills alone, so it refuses no write.
  defp put_failed_fill(walked, index, failed, fill, context) do
    walked = put_unfilled(walked, index, fill.field)

    if failed == :unfillable and not withheld_fill?(fill, context),
      do: put_member(walked, :unfillable, index, fill.field),
      else: walked
  end

  # The fields of the write no fill can read: those a fill couldn't give it, and those it carries a
  # value of, or an amount moving one, no cast took.
  defp unreadable(walked, {entry, index}) do
    unfilled = Map.get(walked.unfilled, index, MapSet.new())

    if is_map(entry) do
      ["data", "deltas"]
      |> Enum.flat_map(&part_fields(entry[&1]))
      |> Enum.filter(&uncast?(walked, index, &1))
      |> MapSet.new()
      |> MapSet.union(unfilled)
    else
      unfilled
    end
  end

  defp part_fields(%{} = part), do: Map.keys(part)

  defp part_fields(_absent), do: []

  defp withheld_fill?(fill, context) do
    case Fill.forward(fill, context) do
      {:ok, {entity_type, name}} ->
        field = if fill.kind == :relationship, do: "#{name}_id", else: Atom.to_string(name)

        Fill.withheld?(context.current, entity_type, field)

      :error ->
        false
    end
  end

  # The values of a write the fill gives the field to: a create not carrying it, or carrying nil
  # when only nils are filled, an update setting it to nil then, and an update carrying a field the
  # fill reads that no current write can.
  defp fill_data(%{"op" => "create"} = entry, fill, _context) do
    case Map.get(entry, "data", %{}) do
      %{} = data ->
        if (fill.nulls_only and Map.get(data, fill.field) == nil) or
             not Map.has_key?(data, fill.field),
           do: data

      _malformed ->
        nil
    end
  end

  defp fill_data(%{"op" => "update", "data" => %{} = data} = entry, fill, context) do
    cond do
      fill.nulls_only and Map.has_key?(data, fill.field) and data[fill.field] == nil -> data
      fill.nulls_only or Map.has_key?(data, fill.field) -> nil
      Fill.reads_gone_field?(fill, entry, context) -> data
      true -> nil
    end
  end

  defp fill_data(_entry, _fill, _context), do: nil

  # A field of a name the write sent another field under, renamed or deleted since, is none it sent.
  defp sent?(walked, index, data, field),
    do: Map.has_key?(data, field) and not filled?(walked, index, field)

  # A filled field was written by no one the write knew of, so it is based on no revision.
  defp drop_revision(%{"based_on" => %{} = revisions} = entry, field) do
    Map.put(entry, "based_on", Map.delete(revisions, field))
  end

  defp drop_revision(entry, _field), do: entry

  # The fields a write holds that a fill gave it, under their current names.
  defp put_filled(walked, index, field) do
    update_in(walked.filled[index], &MapSet.put(&1 || MapSet.new(), field))
  end

  defp filled?(walked, index, field) do
    walked.filled
    |> Map.get(index, MapSet.new())
    |> MapSet.member?(field)
  end

  defp forget_filled(%{filled: filled} = walked, index, field) when is_map_key(filled, index) do
    update_in(walked.filled[index], &MapSet.delete(&1, field))
  end

  defp forget_filled(walked, _index, _field), do: walked

  # What each filled field of a write holds of what the write sent, by the names it sent it under:
  # the fields its fill read that the write sent, and what a field filled before held itself.
  defp put_hold(walked, _index, _label, _field, []), do: walked

  defp put_hold(walked, index, label, field, read) do
    held =
      Enum.reduce(read, MapSet.new(), fn name, acc ->
        MapSet.union(acc, holds_of(walked, index, label, name))
      end)

    put_in(walked.holds[index], Map.put(walked.holds[index] || %{}, field, held))
  end

  defp release(%{holds: holds} = walked, index, field) when is_map_key(holds, index) do
    update_in(walked.holds[index], &Map.delete(&1, field))
  end

  defp release(walked, _index, _field), do: walked

  # The fields of a write no other row's fill may read, under their current names.
  defp put_hidden(walked, index, field, true) do
    update_in(walked.hidden[index], &MapSet.put(&1 || MapSet.new(), field))
  end

  defp put_hidden(walked, index, field, false), do: forget_hidden(walked, index, field)

  defp forget_hidden(%{hidden: hidden} = walked, index, field) when is_map_key(hidden, index) do
    update_in(walked.hidden[index], &MapSet.delete(&1, field))
  end

  defp forget_hidden(walked, _index, _field), do: walked

  defp put_unfilled(walked, index, field), do: put_member(walked, :unfilled, index, field)

  defp put_member(walked, key, index, field) do
    update_in(walked[key][index], &MapSet.put(&1 || MapSet.new(), field))
  end

  # A field a step gives a value to, or deletes, is no reason to refuse the write either.
  defp forget_unfilled(walked, index, field) do
    walked
    |> delete_member(:unfilled, index, field)
    |> delete_member(:unfillable, index, field)
  end

  defp delete_member(walked, key, index, field) do
    case walked[key] do
      %{^index => fields} -> put_in(walked, [key, index], MapSet.delete(fields, field))
      _none -> walked
    end
  end

  defp forget_uncast(%{uncast: uncast} = walked, index, field) when is_map_key(uncast, index) do
    update_in(walked.uncast[index], &Map.delete(&1, field))
  end

  defp forget_uncast(walked, _index, _field), do: walked

  # What the walk knows of a write's field goes with the field.
  defp forget_field(walked, index, field) do
    walked
    |> forget_filled(index, field)
    |> forget_hidden(index, field)
    |> forget_chunk_typed(index, field)
    |> forget_uncast(index, field)
    |> forget_unfilled(index, field)
    |> release(index, field)
  end

  defp forget_chunk_typed(walked, index, field) do
    %{walked | chunk_typed: MapSet.delete(walked.chunk_typed, {index, field})}
  end

  defp put_chunk_default(walked, index, %{chunk_default: true} = fill) do
    %{walked | chunk_typed: MapSet.put(walked.chunk_typed, {index, fill.field})}
  end

  defp put_chunk_default(walked, _index, _fill), do: walked

  # Follows `rename_key/3`, which moves no value onto one the write carries already. A link a widened
  # reference became shares its write's index and holds no fields.
  defp move_field(walked, label, from, to) do
    update_walked(walked, label, fn {entry, index} = write, acc ->
      case entry do
        %{"data" => data} when is_map_key(data, to) -> {write, acc}
        %{"op" => op} when op in @edge_ops -> {write, acc}
        _movable -> {write, move_field_at(acc, index, from, to)}
      end
    end)
  end

  defp move_field_at(walked, index, from, to) do
    walked
    |> move_member(:filled, index, from, to)
    |> move_member(:hidden, index, from, to)
    |> move_member(:unfilled, index, from, to)
    |> move_member(:unfillable, index, from, to)
    |> move_key(:holds, index, from, to)
    |> move_key(:uncast, index, from, to)
  end

  defp move_member(walked, key, index, from, to) do
    fields = walked[key][index]

    if fields != nil and from in fields do
      moved =
        fields
        |> MapSet.delete(from)
        |> MapSet.put(to)

      put_in(walked, [key, index], moved)
    else
      walked
    end
  end

  defp move_key(walked, key, index, from, to) do
    case walked[key][index] do
      %{^from => value} = values ->
        moved =
          values
          |> Map.delete(from)
          |> Map.put(to, value)

        put_in(walked, [key, index], moved)

      _absent ->
        walked
    end
  end

  defp put_read(walked, _index, _label, []), do: walked

  defp put_read(walked, index, label, fields) do
    spelled = MapSet.new(fields, &spelled(walked, label, &1))

    %{walked | read: Map.update(walked.read, index, spelled, &MapSet.union(&1, spelled))}
  end

  defp attribute_member(model, entity_type, name) do
    {_name, type, opts} =
      model.entities
      |> Map.fetch!(entity_type)
      |> Map.fetch!(:attributes)
      |> List.keyfind!(name, 0)

    {type, opts}
  end

  defp grant_data(%{"type" => @grant_label, "data" => %{} = data}), do: data

  defp grant_data(_entry), do: %{}

  # A reference leaves with the target it was before the write.
  defp take_reference({entry, index}, walked, label, field),
    do: take_field({drop_was(entry, field), index}, walked, label, field)

  # Only an update names a previous target, of a reference it sets, and any that isn't text or nil
  # is left, with one named by any other write, for the parse to refuse.
  defp drop_was(%{"op" => "update", "data" => data, "was" => targets} = entry, field)
       when is_map_key(data, field) and is_map_key(targets, field) do
    case targets do
      %{^field => target_id} when target_id == nil or is_binary(target_id) ->
        Map.put(entry, "was", Map.delete(targets, field))

      _malformed ->
        entry
    end
  end

  defp drop_was(entry, _field), do: entry

  # The field leaves the write's values, amounts and revisions, and what the write carried of it
  # goes with the answer, as the write sent it.
  defp take_field({entry, index}, walked, label, field) do
    spelled = spelled(walked, label, field)
    original = elem(walked.originals, index)

    left_out =
      Enum.reduce(["data", "deltas"], %{}, fn part, acc ->
        case Map.get(entry, part) do
          %{^field => value} -> put_sent(acc, part, spelled, sent(original, part, spelled, value))
          _absent -> acc
        end
      end)

    taken =
      Enum.reduce(["data", "deltas", "based_on"], entry, fn part, acc ->
        case Map.get(acc, part) do
          fields when is_map(fields) -> Map.put(acc, part, Map.delete(fields, field))
          _absent -> acc
        end
      end)

    # What a fill read went into the field it filled, and a field a fill gave a write that didn't
    # carry it holds nothing the write sent.
    read = Map.get(walked.read, index, MapSet.new())

    {taken_read, reported} = Map.split_with(left_out, fn {name, _value} -> name in read end)
    filled? = filled?(walked, index, field)

    walked =
      walked
      |> put_taken_read(index, if(filled?, do: %{}, else: taken_read))
      |> put_left_out(index, reported)
      |> forget_field(index, field)

    {{taken, index}, walked}
  end

  # A value that went as a fill had read it, for `leave_out_unheld/1` to judge at the end of the walk.
  defp put_taken_read(walked, _index, values) when values == %{}, do: walked

  defp put_taken_read(walked, index, values) do
    %{walked | taken_read: Map.update(walked.taken_read, index, values, &Map.merge(&1, values))}
  end

  # What the write sent under its own name, or, when it carried both names, the value the rename
  # left alone.
  defp sent(original, part, spelled, value) do
    case Map.get(original, part) do
      %{^spelled => sent} -> sent
      _renamed_onto -> value
    end
  end

  defp put_sent(left_out, "data", spelled, sent), do: Map.put(left_out, spelled, sent)

  defp put_sent(left_out, "deltas", spelled, sent),
    do: Map.put(left_out, "$deltas", %{spelled => sent})

  defp spelled(walked, label, name) do
    walked.renamed
    |> Map.get(label, %{})
    |> Map.get(name, name)
  end

  # An edge of a relationship gone is dropped. The target a link would have added goes with the
  # answer, under the relationship as the write spelled it, and so does the nil a removal came of.
  defp take_edges(walked, label, name) do
    spelled = spelled(walked, label, name)
    indexes = for {entry, index} <- walked.writes, type_label(entry) == label, do: index

    {writes, walked} =
      Enum.flat_map_reduce(walked.writes, walked, &take_edge(&1, &2, label, name, spelled))

    Enum.reduce(indexes, %{walked | writes: writes}, &forget_field(&2, &1, {:links, name}))
  end

  defp take_edge(
         {%{"op" => op, "relationship" => name} = entry, index} = write,
         walked,
         label,
         name,
         spelled
       )
       when op in @edge_ops do
    if type_label(entry) == label,
      do: {[], put_taken_edge(walked, entry, index, spelled)},
      else: {[write], walked}
  end

  defp take_edge(write, walked, _label, _name, _spelled), do: {[write], walked}

  # An edge the write itself is sends its own target, left out whether a fill read it or not. A
  # reference a fill read goes as `take_field/4` takes one.
  defp put_taken_edge(walked, %{"relationship" => name} = entry, index, spelled) do
    original = elem(walked.originals, index)
    target = sent_target(entry, original, spelled)
    read = Map.get(walked.read, index, MapSet.new())

    cond do
      original["op"] in @edge_ops or spelled not in read -> put_left_out(walked, index, target)
      filled?(walked, index, {:links, name}) -> walked
      true -> put_taken_read(walked, index, target)
    end
  end

  # The target as the write sent it: an edge's own, or the reference a to-one widened since was set
  # to. The removal of a target the write moved the reference off sent none, and neither did a write
  # sending the removal itself.
  defp sent_target(%{"op" => "add_relationship"}, %{"op" => op} = original, spelled)
       when op in @edge_ops,
       do: %{spelled => original["target_id"]}

  defp sent_target(%{"op" => "add_relationship"} = entry, original, spelled),
    do: %{spelled => sent(original, "data", spelled, entry["target_id"])}

  defp sent_target(_removal, %{"op" => "update", "data" => %{} = data}, spelled)
       when :erlang.map_get(spelled, data) == nil,
       do: %{spelled => nil}

  defp sent_target(_removal, _no_nil_sent, _spelled), do: %{}

  # A create or an update setting the reference sets it through an edge of its own right after it,
  # joined to an update's call. The rows at rest moved their reference into the set, so a link is
  # added beside it, and only the target an update says the reference was is removed from it. With
  # neither a target nor a previous one named, a reference set to nil has no edge to become, and is
  # left out.
  defp widen_writes(walked, label, name) do
    widen = %{field: "#{name}_id", label: label, name: name}

    {writes, walked} =
      Enum.flat_map_reduce(walked.writes, walked, fn {entry, _index} = write, acc ->
        if is_map(entry) and type_label(entry) == label,
          do: widen_write(write, acc, widen),
          else: {[write], acc}
      end)

    %{walked | writes: writes}
  end

  # What the walk knows of the reference is known of the links from here on.
  defp widen_write({entry, index} = write, walked, %{field: field, label: label} = widen) do
    links = {:links, widen.name}

    case reference_edges(entry, widen) do
      nil ->
        unfilled? = field in Map.get(walked.unfilled, index, MapSet.new())
        {taken, walked} = take_reference(write, walked, label, field)

        {[taken], if(unfilled?, do: put_unfilled(walked, index, links), else: walked)}

      edges ->
        taken =
          entry
          |> drop_was(field)
          |> Map.update!("data", &Map.delete(&1, field))
          |> drop_revision(field)

        walked =
          walked
          |> move_field_at(index, field, links)
          |> put_widened(entry, index)

        {[{taken, index} | Enum.map(edges, &{&1, index})], walked}
    end
  end

  # The edges the write's reference becomes, or nil when nothing it carries is one's to write.
  # Neither target is read here, so one that's no id reaches the parse as an edge's.
  defp reference_edges(%{"op" => "create", "data" => %{} = data} = entry, %{field: field} = widen) do
    case data do
      %{^field => target_id} when target_id != nil ->
        [edge("add_relationship", entry, target_id, widen)]

      _not_setting_it ->
        nil
    end
  end

  defp reference_edges(%{"op" => "update", "data" => %{} = data} = entry, %{field: field} = widen) do
    case {data, Map.get(entry, "was")} do
      {%{^field => target_id}, %{^field => previous_id}} ->
        added = if target_id != nil, do: [{"add_relationship", target_id}], else: []

        removed =
          if previous_id in [nil, target_id],
            do: [],
            else: [{"delete_relationship", previous_id}]

        for {op, id} <- Enum.concat(added, removed) do
          op
          |> edge(entry, id, widen)
          |> Map.put("same_call", true)
        end

      {%{^field => target_id}, _not_named} when target_id != nil ->
        link = edge("add_relationship", entry, target_id, widen)

        [Map.put(link, "same_call", true)]

      _not_setting_it ->
        nil
    end
  end

  defp reference_edges(_entry, _widen), do: nil

  # Made at the moment of the write it comes from, so it carries that write's stamp.
  defp edge(op, entry, target_id, %{label: label, name: name}) do
    %{
      "op" => op,
      "type" => label,
      "id" => entry["id"],
      "relationship" => name,
      "stamp" => entry["stamp"],
      "target_id" => target_id
    }
  end

  # An update marked same_call is no write a client sends, and isn't dropped for its edges.
  defp put_widened(walked, entry, index) do
    if same_call?(entry),
      do: walked,
      else: %{walked | widened: MapSet.put(walked.widened, index)}
  end

  defp put_widened_name(walked, label, name) do
    field = "#{name}_id"

    renamed =
      walked.renamed
      |> Map.get(label, %{})
      |> Map.delete(field)
      |> Map.put(name, spelled(walked, label, field))

    %{walked | renamed: Map.put(walked.renamed, label, renamed)}
  end

  # A nil a create sent is no value lost, as the row held none: a browser sends one for every field
  # it was given no value of.
  defp put_left_out(walked, index, values) do
    case elem(walked.originals, index) do
      %{"op" => "create"} ->
        put_values(walked, index, Map.reject(values, fn {_name, value} -> value == nil end))

      _other ->
        put_values(walked, index, values)
    end
  end

  defp put_values(walked, _index, values) when values == %{}, do: walked

  defp put_values(walked, index, values) do
    left_out =
      Map.update(walked.left_out, Integer.to_string(index), values, fn current ->
        Map.merge(current, values, fn
          "$deltas", current_amounts, amounts -> Map.merge(current_amounts, amounts)
          _field, _current_value, value -> value
        end)
      end)

    %{walked | left_out: left_out}
  end

  defp forget_renamed(walked, label, names) do
    case Map.fetch(walked.renamed, label) do
      {:ok, renamed} ->
        %{walked | renamed: Map.put(walked.renamed, label, Map.drop(renamed, names))}

      :error ->
        walked
    end
  end

  defp move_renamed(walked, from, to) do
    case Map.pop(walked.renamed, from) do
      {nil, _renamed} -> walked
      {names, rest} -> %{walked | renamed: Map.put(rest, to, names)}
    end
  end

  # Each current name a rename reached, mapped to the name the batch spelled it by. A name renamed
  # back to itself is the batch's own again.
  defp put_renamed(walked, label, from, to) do
    renamed = Map.get(walked.renamed, label, %{})
    spelled = Map.get(renamed, from, from)

    rest = Map.delete(renamed, from)
    names = if spelled == to, do: rest, else: Map.put(rest, to, spelled)

    %{walked | renamed: Map.put(walked.renamed, label, names)}
  end

  # A grant's id is derived from its labels, so a grant relabeled takes the id its new labels derive,
  # as the grants at rest do. Only an id its old labels derived moves: any other is no id an older
  # client minted, and is left for the parse to refuse, rather than made right by the rewriting.
  defp relabel_grant(%{"data" => %{} = data} = entry, column, from, to, scoped?) do
    if data[column] == from and scoped?.(data) do
      relabeled = Map.put(data, column, to)

      old_id = grant_id(data)

      case entry do
        %{"id" => ^old_id} when old_id != nil ->
          %{entry | "data" => relabeled, "id" => grant_id(relabeled)}

        _not_derived ->
          %{entry | "data" => relabeled}
      end
    else
      entry
    end
  end

  defp relabel_grant(entry, _column, _from, _to, _scoped?), do: entry

  # The derivation reads the number an id spells, and raises on text that spells none.
  defp grant_id(%{"user_id" => user_id, "role" => role} = data)
       when is_binary(user_id) and is_binary(role) do
    entity_type = data["entity_type"]
    entity_id = data["entity_id"]

    if Validator.attribute_value_valid?(user_id, :id) and
         (entity_id == nil or Validator.attribute_value_valid?(entity_id, :id)) and
         (entity_type == nil or is_binary(entity_type)) do
      RoleGrant.derive_id_from_labels(user_id, entity_type, entity_id, role)
    end
  end

  defp grant_id(_data), do: nil

  defp rename_edge(%{"op" => op, "relationship" => from} = entry, from, to)
       when op in @edge_ops do
    Map.put(entry, "relationship", to)
  end

  defp rename_edge(entry, _from, _to), do: entry

  defp rename_field(entry, from, to) do
    Enum.reduce(["data", "deltas", "based_on", "was"], entry, fn part, acc ->
      case Map.get(acc, part) do
        fields when is_map(fields) -> Map.put(acc, part, rename_key(fields, from, to))
        _absent -> acc
      end
    end)
  end

  # A write carrying both names already is no write the older model allowed, so it is left as it
  # came, for the parse to refuse the name the model no longer has, rather than losing one value.
  defp rename_key(fields, from, to) do
    if Map.has_key?(fields, from) and not Map.has_key?(fields, to) do
      {value, rest} = Map.pop(fields, from)

      Map.put(rest, to, value)
    else
      fields
    end
  end

  defp to_many?(model, entity_type, name) do
    model.entities
    |> Map.fetch!(entity_type)
    |> Map.fetch!(:relationships)
    |> Enum.any?(fn {relationship, type, _opts} -> relationship == name and is_list(type) end)
  end

  defp type_label(%{"type" => label}) when is_binary(label), do: label

  defp type_label(_entry), do: nil

  defp update_writes(walked, label, fun) do
    writes =
      Enum.map(walked.writes, fn {entry, index} ->
        if is_map(entry) and type_label(entry) == label,
          do: {fun.(entry), index},
          else: {entry, index}
      end)

    %{walked | writes: writes}
  end

  defp update_walked(walked, label, fun) do
    {writes, walked} =
      Enum.map_reduce(walked.writes, walked, fn {entry, _index} = write, acc ->
        if is_map(entry) and type_label(entry) == label,
          do: fun.(write, acc),
          else: {write, acc}
      end)

    %{walked | writes: writes}
  end
end
