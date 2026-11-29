defmodule Hologram.Mutation.Translation do
  @moduledoc false

  # A batch built against an older data model, rewritten into the batch a client of the running
  # model would have sent for the same writes. It works on the batch as it arrived, before anything
  # is parsed, so everything after it - the parse, the clocks, the permission checks, the
  # constraints, the merge - judges the rewritten batch as it judges any other: no check is skipped
  # or loosened for a write that is older than the model.
  #
  # The steps are the ops of every migration file since the batch's point of the history, each
  # with the model before and after it (see `Hologram.Migration.History.steps_since/1`), walked in
  # order, so a chain of several deploys reads as one. An op changes each write that names what it
  # changes, in the names the walk has reached by then.
  #
  # Alongside the rewritten batch comes what it takes to answer in the write's own terms: where
  # each rewritten write came from, and what each write's fields are called now and were called
  # then.

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Codec
  alias Hologram.Entity.Validator
  alias Hologram.Job
  alias Hologram.Migration.History
  alias Hologram.Mutation.Translation.Cast
  alias Hologram.Mutation.Translation.Fill
  alias Hologram.Reflection

  @edge_ops ["add_relationship", "delete_relationship"]

  # The ops besides change_attribute whose backfill or declared default can fill a member.
  @fill_ops [:add_attribute, :add_relationship, :change_relationship]

  @framework_owned Enum.map(Job.framework_attribute_names(), &Atom.to_string/1)

  @grant_label Codec.encode_enum_value(RoleGrant)

  # Keyed by the index of the write as the batch spelled it, written as a string, the way every
  # answer keys its writes.
  @type info :: %{
          leads: %{non_neg_integer => non_neg_integer},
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
    name, mapped to the name the write spelled it by
  - `left_out` - per write as it arrived, the fields and values it carried that no current write
    can, spelled as it spelled them, its amounts under `"$deltas"`, and for a link added to a
    relationship deleted since, the target under the relationship

  A write left with nothing to write is dropped, and so is a delete of a type deleted since, or a
  revocation of a role deleted since. Any other write of a deleted type, or grant of a deleted
  role, answers `{:rejected, index, reason}`, the index the write's call started at in the batch
  as it arrived, and so does a write whose value of an attribute retyped since can't be cast to the
  type, or that moves a counter no longer an integer, with its violations as the reason, under the
  field's name as the write spelled it.

  A member added since, or made required since, is filled the way the rows at rest were (see
  `Hologram.Mutation.Translation.Fill`): a create not carrying it, and a create or an update setting
  one made required to nil, take its backfill or declared default, and so does an update carrying a
  field the backfill reads that no current write can carry, as a split or a merge reads one. A
  field a fill read is not left out when it goes. A create whose fill reads a field of another row
  gone since, or whose fill raises, answers `{:rejected, index, :unfillable}`.

  The rewritten batch keeps the batch's own model hash. Anything malformed is passed through as it
  is, for the parse to refuse.
  """
  @spec translate(map, list(History.step())) ::
          {:ok, map, info}
          | {:rejected, non_neg_integer,
             :deleted_role | :deleted_type | :unfillable | %{atom => list}}
  def translate(raw, steps) do
    case Map.get(raw, "writes") do
      entries when is_list(entries) ->
        call_starts = call_starts(entries)

        walked = %{
          current: current_model(steps),
          later: steps,
          left_out: %{},
          originals: List.to_tuple(entries),
          read: %{},
          refused: nil,
          renamed: %{},
          uncast: %{},
          writes: Enum.with_index(entries)
        }

        walked =
          steps
          |> Enum.reduce(walked, fn step, acc -> step(step, %{acc | later: tl(acc.later)}) end)
          |> leave_out_withheld(steps)

        case first_refused(walked.refused, first_uncast(walked)) do
          {index, reason} ->
            {:rejected, elem(call_starts, index), reason}

          nil ->
            walked = drop_emptied(walked)

            {writes, leads} = open_calls(walked.writes, call_starts)

            {:ok, Map.put(raw, "writes", Enum.map(writes, &elem(&1, 0))),
             info(%{walked | writes: writes}, leads)}
        end

      _not_a_list ->
        {:ok, raw, %{leads: %{}, left_out: %{}, names: %{}, positions: []}}
    end
  end

  defp current_model([]), do: nil

  defp current_model(steps) do
    {_op, _pre_model, post_model} = List.last(steps)

    post_model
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
      leads: leads,
      left_out: walked.left_out,
      names: names,
      positions: Enum.map(walked.writes, &elem(&1, 1))
    }
  end

  defp step({%{op: :rename_attribute} = op, _pre_model, _post_model}, walked) do
    label = Codec.encode_enum_value(op.entity)
    from = Atom.to_string(op.from)
    to = Atom.to_string(op.to)

    walked
    |> update_writes(label, &rename_field(&1, from, to))
    |> put_renamed(label, from, to)
  end

  # A to-one is set through its reference field, a to-many through edge entries naming it.
  defp step({%{op: :rename_relationship} = op, pre_model, _post_model}, walked) do
    label = Codec.encode_enum_value(op.entity)
    from = Atom.to_string(op.from)
    to = Atom.to_string(op.to)

    if to_many?(pre_model, op.entity, op.from) do
      walked
      |> update_writes(label, &rename_edge(&1, from, to))
      |> put_renamed(label, from, to)
    else
      walked
      |> update_writes(label, &rename_field(&1, "#{from}_id", "#{to}_id"))
      |> put_renamed(label, from, to)
      |> put_renamed(label, "#{from}_id", "#{to}_id")
    end
  end

  # A type is named by its label, in a write's own type and, on a grant, in the type the grant is
  # scoped to - the only place a type is a value, as the grant store's entity_type column is the
  # only one a type rename relabels at rest. What a write's fields were called goes with the type.
  defp step({%{op: :rename_entity} = op, _pre_model, _post_model}, walked) do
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
  defp step({%{op: :rename_enum_value} = op, _pre_model, _post_model}, walked) do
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
  defp step({%{op: :rename_role, entity: entity_type} = op, _pre_model, _post_model}, walked) do
    scope = Codec.encode_enum_value(entity_type)
    from = Codec.encode_enum_value(op.from)
    to = Codec.encode_enum_value(op.to)

    update_writes(
      walked,
      @grant_label,
      &relabel_grant(&1, "role", from, to, fn data -> data["entity_type"] == scope end)
    )
  end

  defp step({%{op: :rename_role} = op, _pre_model, _post_model}, walked) do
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
  defp step({%{op: :delete_attribute} = op, _pre_model, _post_model}, walked) do
    label = Codec.encode_enum_value(op.entity)
    field = Atom.to_string(op.name)

    walked
    |> update_walked(label, &take_field(&1, &2, label, field))
    |> forget_renamed(label, [field])
  end

  defp step({%{op: :delete_relationship} = op, pre_model, _post_model}, walked) do
    label = Codec.encode_enum_value(op.entity)
    name = Atom.to_string(op.name)

    if to_many?(pre_model, op.entity, op.name) do
      walked
      |> take_edges(label, name)
      |> forget_renamed(label, [name])
    else
      field = "#{name}_id"

      walked
      |> update_walked(label, &take_field(&1, &2, label, field))
      |> forget_renamed(label, [name, field])
    end
  end

  # A row of a type gone is gone with it, and so are the grants scoped to the type, whose roles went
  # with it. A type of the same name created later is another type.
  defp step({%{op: :delete_entity} = op, _pre_model, _post_model}, walked) do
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

  defp step({%{op: :delete_role, entity: entity_type} = op, _pre_model, _post_model}, walked) do
    scope = Codec.encode_enum_value(entity_type)
    role = Codec.encode_enum_value(op.name)

    remove_writes(walked, fn entry ->
      data = grant_data(entry)

      if data["entity_type"] == scope and data["role"] == role, do: :deleted_role
    end)
  end

  defp step({%{op: :delete_role} = op, _pre_model, _post_model}, walked) do
    role = Codec.encode_enum_value(op.role)

    remove_writes(walked, fn entry ->
      if grant_data(entry)["role"] == role, do: :deleted_role
    end)
  end

  # The grant store is emptied: no grant made before it is one the store holds after it.
  defp step({%{op: :delete_role_grants}, _pre_model, _post_model}, walked) do
    remove_writes(walked, fn entry ->
      if grant_data(entry) != %{}, do: :deleted_role
    end)
  end

  # A value of an attribute retyped is cast as the column holding it was, at the op's place in the
  # walk, so the ops after it read the value it was cast to. A value the cast refuses refuses the
  # write, and so does an amount moving a counter no longer an integer, the only type one moves -
  # unless a later op takes the field from the write, which then has nothing wrong to write.
  # A nil the op makes required is filled after the cast, as the column was cast before its nulls
  # were filled.
  defp step({%{op: :change_attribute} = op, pre_model, post_model} = step, walked) do
    {from_type, from_opts} = attribute_member(pre_model, op.entity, op.name)
    {to_type, _to_opts} = attribute_member(post_model, op.entity, op.name)

    walked =
      if from_type == to_type,
        do: walked,
        else: cast_writes(walked, op, {from_type, from_opts}, to_type)

    fill_writes(walked, step)
  end

  defp step({%{op: kind}, _pre_model, _post_model} = step, walked) when kind in @fill_ops do
    fill_writes(walked, step)
  end

  # Every other op leaves a write as it is: its additions, constraints and the like are judged by
  # the current rules when the rewritten batch is parsed and applied.
  defp step(_step, walked), do: walked

  # A write may not set a field server-only or the framework's to write - a client is never told
  # the one exists - and a field made either since the batch's point is one no current write can
  # carry, so it is left out like a field deleted since. Asked of the running model, at the end of
  # the walk, since a field turns server-only through a change rather than an op of its own. A field
  # that was already either at the batch's point is no field its client could write, and is left
  # for the parse to refuse. The model doesn't say which types are jobs, so a type that carried
  # every field the framework writes was one.
  defp leave_out_withheld(walked, []), do: walked

  defp leave_out_withheld(walked, [{_op, point_model, _post_model} | _later] = steps) do
    {_op, _pre_model, current_model} = List.last(steps)

    models = %{
      current: current_model,
      current_types: types_by_label(current_model),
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
        withheld?(models.current, entity_type, field) and
          settable?(models.point, point_type, Map.get(renamed, field, field)) and
          not (field in @framework_owned and job_shaped?(models.point, point_type))
      end)
      |> Enum.reduce({write, walked}, fn field, {write, acc} ->
        take_field(write, acc, label, field)
      end)
    else
      _not_an_entity_write -> {write, walked}
    end
  end

  defp carried_fields(entry) do
    ["data", "deltas"]
    |> Enum.flat_map(fn part ->
      case Map.get(entry, part) do
        fields when is_map(fields) -> Map.keys(fields)
        _absent -> []
      end
    end)
    |> Enum.uniq()
  end

  defp withheld?(model, entity_type, field) do
    case attribute_opts(model, entity_type, field) do
      {:ok, opts} ->
        opts[:server_only] == true or
          (field in @framework_owned and Reflection.job?(entity_type))

      :error ->
        false
    end
  end

  defp settable?(model, entity_type, field) do
    case attribute_opts(model, entity_type, field) do
      {:ok, opts} -> opts[:server_only] != true
      :error -> false
    end
  end

  defp job_shaped?(model, entity_type) do
    Enum.all?(@framework_owned, &match?({:ok, _opts}, attribute_opts(model, entity_type, &1)))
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
  # carried goes with the answer.
  defp drop_emptied(walked) do
    writes =
      Enum.reject(walked.writes, fn {entry, index} ->
        is_map(entry) and entry["op"] == "update" and
          Map.has_key?(walked.left_out, Integer.to_string(index)) and
          empty_part?(entry["data"]) and empty_part?(entry["deltas"])
      end)

    %{walked | writes: writes}
  end

  defp empty_part?(nil), do: true

  defp empty_part?(fields) when is_map(fields), do: map_size(fields) == 0

  defp empty_part?(_malformed), do: false

  # A call whose leading write was dropped is led by the first of its writes left, which the
  # envelope admits only unmarked. A refusal of the call is still answered under the place the
  # call started at.
  defp open_calls(writes, call_starts) do
    {writes, {leads, _previous_call}} =
      writes
      |> Enum.with_index()
      |> Enum.map_reduce({%{}, nil}, fn {{entry, index}, place}, {leads, previous_call} ->
        call = elem(call_starts, index)

        if same_call?(entry) and call != index and call != previous_call do
          {{Map.delete(entry, "same_call"), index}, {Map.put(leads, place, call), call}}
        else
          {{entry, index}, {leads, call}}
        end
      end)

    {writes, leads}
  end

  defp same_call?(%{"same_call" => true}), do: true

  defp same_call?(_entry), do: false

  # The writes the given function names a reason for are taken out of the batch: a delete or a
  # revocation of what is gone has nothing left to take, and is dropped, and any other refuses the
  # batch. The walk goes on, so the refusal named is that of the first write the batch sent, as
  # the parse names the first write it refuses, whichever step it is refused at.
  defp remove_writes(walked, reason_of) do
    reason_of = fn entry -> if is_map(entry), do: reason_of.(entry) end

    refused =
      Enum.find_value(walked.writes, fn {entry, index} ->
        reason = reason_of.(entry)

        if reason != nil and entry["op"] != "delete", do: {index, reason}
      end)

    %{
      walked
      | refused: first_refused(walked.refused, refused),
        writes: Enum.reject(walked.writes, fn {entry, _index} -> reason_of.(entry) end)
    }
  end

  defp first_refused({index, _reason} = earlier, {later_index, _later_reason})
       when index < later_index,
       do: earlier

  defp first_refused(earlier, nil), do: earlier

  defp first_refused(_earlier, refused), do: refused

  defp cast_writes(walked, op, from, to_type) do
    label = Codec.encode_enum_value(op.entity)
    field = Atom.to_string(op.name)
    spelled = spelled(walked, label, field)

    {writes, walked} =
      Enum.map_reduce(walked.writes, walked, fn {entry, index} = write, acc ->
        if is_map(entry) and type_label(entry) == label and not uncast?(acc, index, spelled),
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
        {{cast, index}, walked}

      violations ->
        uncast =
          Map.update(
            walked.uncast,
            index,
            %{spelled => violations},
            &Map.put(&1, spelled, violations)
          )

        {{entry, index}, %{walked | uncast: uncast}}
    end
  end

  defp cast_value(entry, field, {from_type, from_opts}, to_type) do
    with %{^field => value} = data <- Map.get(entry, "data"),
         {:ok, cast} <- Cast.value(value, from_type, to_type, from_opts) do
      {Map.put(entry, "data", Map.put(data, field, cast)), []}
    else
      :error -> {entry, [{:cast, to_type}]}
      _absent -> {entry, []}
    end
  end

  defp uncast?(walked, index, spelled) do
    walked.uncast
    |> Map.get(index, %{})
    |> Map.has_key?(spelled)
  end

  # The first write left in the batch holding a value no cast took, with its violations under the
  # names the write spelled them by - each an op's own, so its atom exists.
  defp first_uncast(walked) do
    Enum.find_value(walked.writes, fn {_entry, index} ->
      case Map.fetch(walked.uncast, index) do
        {:ok, fields} ->
          {index,
           Map.new(fields, fn {name, violations} ->
             {String.to_existing_atom(name), violations}
           end)}

        :error ->
          nil
      end
    end)
  end

  defp fill_writes(walked, {op, pre_model, _post_model} = step) do
    case Fill.of(op, pre_model, elem(step, 2)) do
      nil ->
        walked

      fill ->
        context = %{
          current: walked.current,
          edges: %{},
          entity: op.entity,
          later: walked.later,
          model: pre_model
        }

        update_walked(
          walked,
          Codec.encode_enum_value(op.entity),
          &fill_write(&1, &2, fill, context)
        )
    end
  end

  defp fill_write({entry, index} = write, walked, fill, context) do
    with %{} = data <- fill_data(entry, fill, context),
         {:ok, value, read} <- Fill.value(fill, entry, %{context | edges: edges(walked, entry)}) do
      filled =
        entry
        |> Map.put("data", Map.put(data, fill.field, value))
        |> drop_revision(fill.field)

      # A field the write didn't send under its name has nothing of the write's to answer with if
      # it goes later.
      read = if sent?(walked, index, entry, fill.field), do: read, else: [fill.field | read]

      {{filled, index}, put_read(walked, index, type_label(entry), read)}
    else
      :unfillable ->
        {write, %{walked | refused: first_refused(walked.refused, {index, :unfillable})}}

      _not_filled ->
        {write, walked}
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

  defp sent?(walked, index, entry, field) do
    original = elem(walked.originals, index)

    case Map.get(original, "data") do
      %{} = data -> Map.has_key?(data, spelled(walked, type_label(entry), field))
      _absent -> false
    end
  end

  # A filled field was written by no one the write knew of, so it is based on no revision.
  defp drop_revision(%{"based_on" => %{} = revisions} = entry, field) do
    Map.put(entry, "based_on", Map.delete(revisions, field))
  end

  defp drop_revision(entry, _field), do: entry

  # The targets the batch's edges leave the given write's row linked to at this point of the walk,
  # by relationship, in the order it links them.
  defp edges(walked, entry) do
    label = type_label(entry)
    id = entry["id"]

    for {%{"op" => op, "type" => ^label, "id" => ^id} = edge, _index} <- walked.writes,
        op in @edge_ops,
        reduce: %{} do
      acc ->
        target_ids = Map.get(acc, edge["relationship"], []) -- [edge["target_id"]]

        target_ids =
          if op == "add_relationship", do: [edge["target_id"] | target_ids], else: target_ids

        Map.put(acc, edge["relationship"], target_ids)
    end
    |> Map.new(fn {relationship, target_ids} -> {relationship, Enum.reverse(target_ids)} end)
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

    walked =
      walked
      |> put_left_out(index, Map.reject(left_out, fn {name, _value} -> name in read end))
      |> forget_uncast(index, spelled, left_out)

    {{taken, index}, walked}
  end

  # Only a write that carried the field forgets it, as a field of the same name added since is
  # another field, and a write's value of it no cast took may be spelled by the same name.
  defp forget_uncast(walked, _index, _spelled, left_out) when left_out == %{}, do: walked

  defp forget_uncast(walked, index, spelled, _left_out) do
    case Map.fetch(walked.uncast, index) do
      {:ok, fields} ->
        fields = Map.delete(fields, spelled)

        uncast =
          if fields == %{},
            do: Map.delete(walked.uncast, index),
            else: Map.put(walked.uncast, index, fields)

        %{walked | uncast: uncast}

      :error ->
        walked
    end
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
  # answer, under the relationship as the write spelled it.
  defp take_edges(walked, label, name) do
    spelled = spelled(walked, label, name)

    {writes, walked} =
      Enum.flat_map_reduce(walked.writes, walked, &take_edge(&1, &2, label, name, spelled))

    %{walked | writes: writes}
  end

  defp take_edge(
         {%{"op" => op, "relationship" => name} = entry, index} = write,
         walked,
         label,
         name,
         spelled
       )
       when op in @edge_ops do
    if type_label(entry) == label do
      target =
        walked.originals
        |> elem(index)
        |> Map.get("target_id")

      left_out = if op == "add_relationship", do: %{spelled => target}, else: %{}

      {[], put_left_out(walked, index, left_out)}
    else
      {[write], walked}
    end
  end

  defp take_edge(write, walked, _label, _name, _spelled), do: {[write], walked}

  defp put_left_out(walked, _index, values) when values == %{}, do: walked

  defp put_left_out(walked, index, values) do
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
    Enum.reduce(["data", "deltas", "based_on"], entry, fn part, acc ->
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
