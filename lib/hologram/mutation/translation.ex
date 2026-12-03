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
  alias Hologram.Mutation.Translation.Unchanged
  alias Hologram.Reflection

  # The ops of a write that is dropped when what it acts on is gone.
  @dropped_ops ["cancel", "delete"]

  @edge_ops ["add_relationship", "delete_relationship"]

  # The ops besides modify_attribute and modify_relationship whose backfill or declared default can
  # fill a member.
  @fill_ops [:add_attribute, :add_relationship]

  @framework_attributes Enum.map(Job.framework_attribute_names(), &Atom.to_string/1)

  @framework_owned Enum.map(Job.framework_field_names(), &Atom.to_string/1)

  @grant_label Codec.encode_enum_value(RoleGrant)

  # Sets the ids of the rows a create backfill makes for old writes apart from every other derived id.
  # Fixed for good, as a translation run again has to make the same ones.
  @made_namespace <<0x42, 0xD1, 0xE8, 0xF0, 0xE9, 0xB2, 0x44, 0x76, 0x8D, 0xB9, 0x10, 0xB7, 0x37,
                    0x48, 0x4F, 0x79>>

  # Keyed by the index of the write as the batch spelled it, written as a string, the way every
  # answer keys its writes, but for what is keyed by a rewritten write's own index.
  @type info :: %{
          leads: %{non_neg_integer => non_neg_integer},
          filled: %{String.t() => list(String.t())},
          holds: %{String.t() => %{String.t() => list(String.t())}},
          left_out: %{String.t() => %{String.t() => any}},
          made: %{non_neg_integer => %{String.t() => String.t()}},
          names: %{String.t() => %{String.t() => String.t()}},
          positions: list(non_neg_integer),
          unchanged: %{String.t() => list(String.t())},
          unwritten: %{String.t() => %{String.t() => any}}
        }

  @doc """
  Returns the given batch, as the request decoded it, rewritten along the given steps, with what
  the answer needs to speak of it in the batch's own terms:

  - `positions` - the index each rewritten write had in the batch as it arrived, in the order of the
    rewritten writes, which isn't always the order they arrived in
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
  - `made` - per rewritten write making a row a create backfill made, by its own index, each of its
    fields made from a single field of the write it was made for, mapped to the name that write
    spelled it by
  - `left_out` - per write as it arrived, the fields and values it carried that no current write
    can, spelled as it spelled them, its amounts under `"$deltas"`, and for a link added to a
    relationship deleted since, the target under the relationship, or what the write set the
    reference to under its field when the relationship was widened before. A nil a create sent is
    not one
  - `unchanged` - per update as it arrived, the fields it sent back as the tab was given them, spelled
    as it spelled them
  - `unwritten` - per write as it arrived, what it sent that loses no value but writes nothing either,
    spelled as `left_out` spells it: a nil set over nil in a reference widened since, and the target
    of a link removed from a relationship deleted since

  A value an update sends back unchanged is taken out before anything else, so it's neither cast nor
  checked, and nothing is filled for it (see `Hologram.Mutation.Translation.Unchanged`). A fill some
  other field of the row calls for still reads it where the row at rest doesn't have the field any
  more, as a merge of two fields reads the one left as it was. The `unchanged` of an earlier
  translation of the batch can be given, and is taken out as it is then, since the rows may have
  changed.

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

  A create backfill of a relationship added since, or made required since, makes the row of the target
  it made for each row at rest: a create not carrying the reference, or carrying nil when only nils are
  filled, becomes the create of the target, made from its values, and the write with the reference set
  to it, both at the same index, and the target is checked by its own create rule for the acting user.
  An optional reference makes none when every value it would be given is nil. The walk goes on over the
  target like over any other create. The id of the target is derived from the batch's, the write's
  index and the relationship, so a batch rewritten again makes the same one.

  A target missing a member the running model requires isn't made, and neither is one of a row the batch
  itself deletes: the write lands without the reference, and what would have gone to the target is left
  out, unless the reference is required. A create whose target can't be whole answers
  `{:rejected, index, :unfillable}` then, and one the batch deletes has its target made.

  The row naming the other comes after it. When each names the other, one whose reference is optional
  is created without it, which an update right after the creates sets.

  When a fill has a write name a row the batch creates only later, that create moves ahead of it, with
  those of the rows it names itself, and theirs, and the role grants sent before it that name no row
  still to be created. Every other write keeps its place. When creates await each other, one whose
  reference is optional is made without it, which a later write of the batch sets, or else an update
  added once both rows are there. When every such reference is required, the batch answers
  `{:rejected, index, :unfillable}`.

  A create a later write of the batch points at another row makes no target. It's created pointing at
  that row when the row is there by then, and without the reference otherwise. One whose reference is
  unique still makes its target, as the batch may first have to take the row from another one, and so
  does one requiring a reference to a row the batch creates only later.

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

  The rewritten batch keeps the batch's own model hash. Anything malformed left in it is passed
  through as it is, for the parse to refuse. What the rewriting takes out or drops is not parsed, and
  a `same_call` marker is judged by the rewritten batch: one after a dropped write is taken off, and
  one on an edge after a create can join the create's link.
  """
  @spec translate(
          map,
          list(History.step()),
          Entity.id() | nil,
          %{String.t() => list(String.t())} | nil
        ) ::
          {:ok, map, info}
          | {:rejected, non_neg_integer,
             :deleted_role | :deleted_type | :unfillable | %{atom => list}}
  def translate(raw, steps, actor_id, unchanged \\ nil) do
    case Map.get(raw, "writes") do
      sent when is_list(sent) ->
        unchanged = unchanged || Unchanged.find(raw, actor_id)
        entries = take_unchanged(sent, unchanged)
        call_starts = call_starts(entries)

        walked = %{
          actor_id: actor_id,
          batch_id: raw["batch_id"],
          chunk: nil,
          chunk_typed: MapSet.new(),
          current: current_model(steps),
          filled: %{},
          hidden: %{},
          holds: %{},
          later: steps,
          left_out: %{},
          made: MapSet.new(),
          originals: List.to_tuple(entries),
          read: %{},
          refused: nil,
          renamed: %{},
          taken_read: %{},
          uncast: %{},
          unchanged: unchanged,
          unfillable: %{},
          unfilled: %{},
          unwritten: %{},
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
          |> drop_partial_rows()
          |> leave_out_unheld()
          |> put_refused()
          |> order_writes(call_starts)

        case walked.refused do
          {index, reason} ->
            {:rejected, elem(call_starts, index), reason}

          nil ->
            walked = drop_emptied(walked)

            {writes, leads} = open_calls(walked, call_starts)

            {:ok, Map.put(raw, "writes", Enum.map(writes, &written/1)),
             info(%{walked | writes: writes}, leads)}
        end

      _not_a_list ->
        {:ok, raw,
         %{
           filled: %{},
           holds: %{},
           leads: %{},
           left_out: %{},
           made: %{},
           names: %{},
           positions: [],
           unchanged: %{},
           unwritten: %{}
         }}
    end
  end

  # What is taken out stays beside the write through the walk, for the fills to read, under a key no
  # decoded request has.
  defp take_unchanged(entries, unchanged) when unchanged == %{}, do: entries

  defp take_unchanged(entries, unchanged) do
    entries
    |> Enum.with_index()
    |> Enum.map(fn {entry, index} ->
      names = Map.get(unchanged, Integer.to_string(index), [])

      case entry do
        %{"op" => "update", "data" => %{} = data} -> take_unchanged(entry, data, names)
        _not_an_update -> entry
      end
    end)
  end

  defp take_unchanged(entry, data, names) do
    values = Map.take(data, names)

    if values == %{} do
      entry
    else
      values
      |> Map.keys()
      |> Enum.reduce(entry, fn name, acc ->
        acc
        |> drop_was(name)
        |> drop_revision(name)
      end)
      |> Map.put("data", Map.drop(data, names))
      |> Map.put(:unchanged, values)
    end
  end

  defp written({%{} = entry, _index}), do: Map.delete(entry, :unchanged)

  defp written({malformed, _index}), do: malformed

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

  # The index in the batch as it arrived of the write with the given key, for a row a create backfill
  # made that of the write it was made for.
  defp arrival({:made, source, _name, _nth}), do: arrival(source)

  defp arrival(index), do: index

  defp info(walked, leads) do
    names =
      for {entry, index} when is_integer(index) <- walked.writes,
          renamed = Map.get(walked.renamed, type_label(entry), %{}),
          renamed != %{},
          into: %{},
          do: {Integer.to_string(index), renamed}

    %{
      filled: filled_fields(walked),
      holds: held_fields(walked),
      leads: leads,
      left_out: walked.left_out,
      made: made_names(walked),
      names: names,
      positions: Enum.map(walked.writes, fn {_entry, index} -> arrival(index) end),
      unchanged: walked.unchanged,
      unwritten: walked.unwritten
    }
  end

  defp made_names(walked) do
    for {{%{"data" => %{}} = entry, {:made, _source, _name, _nth} = key}, place} <-
          Enum.with_index(walked.writes),
        into: %{},
        do: {place, made_names(walked, entry, key)}
  end

  # A reference is refused under its relationship's name, and a write spells both alike. A field of that
  # name comes first.
  defp made_names(walked, entry, key) do
    fields =
      for {field, _value} <- entry["data"],
          [sent] <- [made_from(walked, key, field)],
          into: %{},
          do: {field, sent}

    for {field, sent} <- fields,
        name = relationship_name(field),
        name != field and not is_map_key(entry["data"], name),
        into: fields,
        do: {name, relationship_name(sent)}
  end

  defp relationship_name(field), do: String.replace_suffix(field, "_id", "")

  # The names of the write's fields the given field of a row made for it was made from.
  defp made_from(walked, key, field) do
    walked.holds
    |> Map.get(key, %{})
    |> Map.get(field, [])
    |> Enum.to_list()
  end

  # A create whose reference is set by an update has its fields in both, at one index.
  defp filled_fields(walked) do
    for {%{"data" => %{} = data}, index} when is_integer(index) <- walked.writes,
        fields = filled_names(walked, index, data),
        fields != [],
        reduce: %{} do
      acc -> Map.update(acc, Integer.to_string(index), fields, &Enum.sort(fields ++ &1))
    end
  end

  defp filled_names(walked, index, data) do
    data
    |> Map.keys()
    |> Enum.filter(&filled?(walked, index, &1))
  end

  # Only a write a fill gave a field to needs them.
  defp held_fields(walked) do
    links = linked_holds(walked)

    for {%{"data" => %{} = data} = entry, index} when is_integer(index) <- walked.writes,
        is_map_key(walked.holds, index),
        reduce: %{} do
      acc ->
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

        Map.update(acc, Integer.to_string(index), held, &Map.merge(&1, held))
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
  # from. A row a create backfill made sent nothing of its own.
  defp holds_of(walked, index, label, field) do
    made_from =
      walked.holds
      |> Map.get(index, %{})
      |> Map.get(field, MapSet.new())

    if match?({:made, _source, _name, _nth}, index) or filled?(walked, index, field),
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

    update_writes(walked, Codec.encode_enum_value(op.entity), fn entry ->
      Enum.reduce(["data", :unchanged], entry, &relabel_value(&2, &1, attribute, {from, to}))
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

  # What went as a fill had read it is left out after all when no field filled from it is left, in the
  # write or in a row made for it.
  defp leave_out_unheld(walked) do
    made = for {_entry, {:made, _source, _name, _nth} = key} <- walked.writes, do: key
    made_by_index = Enum.group_by(made, &arrival/1)

    Enum.reduce(walked.taken_read, walked, fn {index, values}, acc ->
      held =
        [index | Map.get(made_by_index, index, [])]
        |> Enum.flat_map(&Map.values(Map.get(acc.holds, &1, %{})))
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

    # What a row made for a write holds, the write never sent.
    with true <- is_map(entry) and is_integer(index),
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

  # An update every value and amount was taken from writes nothing, and is dropped - what it carried
  # goes with the answer, or is written by the edges that came of it. One whose previous targets
  # aren't all those of references it set is left for the parse to refuse.
  defp drop_emptied(walked) do
    writes =
      Enum.reject(walked.writes, fn {entry, index} ->
        is_map(entry) and entry["op"] == "update" and is_integer(index) and
          taken_from?(walked, index) and
          Enum.all?(["data", "deltas", "was"], &empty_part?(entry[&1]))
      end)

    %{walked | writes: writes}
  end

  defp taken_from?(walked, index) do
    position = Integer.to_string(index)

    Map.has_key?(walked.left_out, position) or Map.has_key?(walked.unchanged, position) or
      index in walked.widened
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
        call = elem(call_starts, arrival(index))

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
  # sent, as the parse names the first write it refuses, whichever step it is refused at. A row made for
  # a write is gone with its type like the rows at rest, and refuses nothing.
  defp remove_writes(walked, reason_of) do
    reason_of = fn entry -> if is_map(entry), do: reason_of.(entry) end

    refused =
      Enum.find_value(walked.writes, fn {entry, index} ->
        reason = reason_of.(entry)

        if reason != nil and is_integer(index) and entry["op"] not in @dropped_ops,
          do: {index, reason}
      end)

    %{
      walked
      | refused: first_refused(walked.refused, refused),
        writes: Enum.reject(walked.writes, fn {entry, _index} -> reason_of.(entry) end)
    }
  end

  # The first write the batch is refused for. One a fill couldn't give a required field is judged
  # when the walk ends, as a later fill can give it the field, and so is one holding a value no cast
  # took. The writes are still in the order they arrived in.
  defp put_refused(walked) do
    refused =
      walked
      |> first_unfillable()
      |> first_refused(walked.refused)
      |> first_refused(first_uncast(walked))

    %{walked | refused: refused}
  end

  defp first_unfillable(walked) do
    Enum.find_value(walked.writes, fn {_entry, index} ->
      if unfillable?(walked, index), do: {arrival(index), :unfillable}
    end)
  end

  defp unfillable?(walked, index) do
    walked.unfillable
    |> Map.get(index, MapSet.new())
    |> Enum.any?()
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
    entry = cast_unchanged(entry, field, from, to_type)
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

      %{unchanged: %{^field => value}} when value != nil ->
        %{walked | chunk_typed: MapSet.put(walked.chunk_typed, {index, field})}

      _no_value ->
        walked
    end
  end

  # One the cast refuses is written by no one, so it only can't be read any more.
  defp cast_unchanged(%{unchanged: values} = entry, field, {from_type, from_opts}, to_type)
       when is_map_key(values, field) and from_type != to_type do
    case Cast.value(values[field], from_type, to_type, from_opts) do
      {:ok, cast} -> %{entry | unchanged: Map.put(values, field, cast)}
      :error -> %{entry | unchanged: Map.delete(values, field)}
    end
  end

  defp cast_unchanged(entry, _field, _from, _to_type), do: entry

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
  # names the write spelled them by - each an op's own, so its atom exists. A field of a row made for
  # the write is named by the one it was made from, and by itself when that's none or several.
  defp first_uncast(walked) do
    Enum.find_value(walked.writes, fn {_entry, index} ->
      case Map.fetch(walked.uncast, index) do
        {:ok, fields} when fields != %{} ->
          {arrival(index),
           Map.new(fields, fn {field, {spelled, violations}} ->
             {String.to_existing_atom(uncast_name(walked, index, field, spelled)), violations}
           end)}

        _none ->
          nil
      end
    end)
  end

  defp uncast_name(walked, {:made, _source, _name, _nth} = key, field, _spelled) do
    case made_from(walked, key, field) do
      [sent] -> sent
      _none_or_several -> field
    end
  end

  defp uncast_name(_walked, _index, _field, spelled), do: spelled

  defp fill_writes(walked, step), do: fill_writes(walked, step, walked)

  # What the fill reads of the batch is spelled as it was before the op.
  defp fill_writes(walked, {op, _pre_model, _post_model, _chunk_model} = step, before) do
    label = Codec.encode_enum_value(op.entity)

    case Fill.of(step) || Fill.created(step) do
      nil ->
        walked

      %{columns: _columns} = created ->
        make_rows(walked, label, created, fill_context(walked, step, before, batch_rows(before)))

      fill ->
        context = fill_context(walked, step, before, batch_rows(before, fill))

        update_walked(walked, label, &fill_write(&1, &2, fill, context))
    end
  end

  defp fill_context(walked, {op, pre_model, _post_model, _chunk_model}, before, batch_rows) do
    %{
      actor_id: walked.actor_id,
      batch: batch_rows,
      current: walked.current,
      entity: op.entity,
      hidden: before.hidden,
      index: nil,
      later: walked.later,
      model: pre_model,
      unreadable: MapSet.new()
    }
  end

  # The creates of the given type are made the rows the create backfill makes, each right before the one
  # it's made for, where a later step finds it like any other write (see `order_writes/2`).
  defp make_rows(walked, label, created, context) do
    {writes, walked} =
      Enum.flat_map_reduce(walked.writes, walked, fn {entry, _key} = write, acc ->
        if is_map(entry) and entry["op"] == "create" and type_label(entry) == label,
          do: make_row(write, acc, created, context),
          else: {[write], acc}
      end)

    %{walked | writes: writes}
  end

  defp make_row({entry, key} = write, walked, %{reference: reference} = created, context) do
    context = %{context | index: key, unreadable: unreadable(walked, write)}
    data = fill_data(entry, reference, context)

    if data == nil or unneeded_row?(entry, reference, context) do
      {[write], walked}
    else
      case later_reference(entry, created, context) do
        :none ->
          make_row(write, walked, created, data, context)

        :unset ->
          {[write], walked}

        {:set, id} ->
          {filled, walked} = put_reference(write, walked, reference.field, data, id)

          {[filled], walked}
      end
    end
  end

  defp make_row({entry, key} = write, walked, %{reference: reference} = created, data, context) do
    made_key = made_key(walked, key, reference.member)

    case made_values(write, walked, made_key, created, context) do
      :none ->
        {[write], walked}

      :unreadable ->
        {[write], put_unfilled(walked, key, reference.field)}

      {values, read, walked} ->
        id = made_id(walked.batch_id, made_key)

        made =
          entry
          |> Map.take(["op", "stamp"])
          |> Map.merge(%{
            "data" => values,
            "id" => id,
            "type" => Codec.encode_enum_value(created.target)
          })

        {filled, walked} =
          walked
          |> Map.update!(:made, &MapSet.put(&1, made_key))
          |> put_read_names(arrival(key), read)
          |> then(&put_reference(write, &1, reference.field, data, id))

        {[{made, made_key}, filled], walked}
    end
  end

  defp put_reference({_entry, key} = write, walked, field, data, id) do
    walked =
      walked
      |> forget_hidden(key, field)
      |> forget_unfilled(key, field)
      |> release(key, field)

    put_value(write, walked, field, data, id)
  end

  # What becomes of the reference of a created row a later write of the batch points at another, which
  # needs no other made then. It can name that row from the start unless the batch makes it only after,
  # and is left to the later write then, when it's optional. A unique reference has its row made, as the
  # batch may have to take the other one from a third first.
  defp later_reference(entry, %{reference: reference, target: target}, context) do
    life = BatchRows.of_write(context.batch, type_label(entry), entry["id"], context.index)

    with false <- Fill.unique?(reference, context),
         {:ok, id} when is_binary(id) <- BatchRows.fetch_set(life, reference.field) do
      pointed = BatchRows.last(context.batch, Codec.encode_enum_value(target), id)

      cond do
        pointed.base == :rest or made_before?(pointed, context.index) -> {:set, id}
        Fill.required?(reference, context) -> :none
        true -> :unset
      end
    else
      _none -> :none
    end
  end

  defp made_before?(%{changes: [{_create, key, _unreadable} | _later]}, other),
    do: arrival(key) < arrival(other)

  # A row the batch itself deletes leaves nothing to point at the target, which would stand alone, or
  # stand in the delete's way when it's the one pointing.
  defp unneeded_row?(entry, reference, context) do
    life = BatchRows.of_write(context.batch, type_label(entry), entry["id"], context.index)

    life.gone and not Fill.required?(reference, context)
  end

  # A relationship added, deleted and added again has made a row under the name before.
  defp made_key(walked, source, member) do
    name = Atom.to_string(member)
    nth = Enum.count(walked.made, &match?({:made, ^source, ^name, _nth}, &1))

    {:made, source, name, nth}
  end

  # The values the create backfill gives the row, with the names of the write's fields they were made
  # from. With an optional reference, no row is made when every value given is nil, and whether one
  # would be can't be known when no value is, but one couldn't be read.
  defp made_values({entry, _key} = write, walked, made_key, created, context) do
    start = %{given: MapSet.new(), read: MapSet.new(), values: %{}, walked: walked}

    made =
      Enum.reduce(created.columns, start, fn %{fill: fill, given: given?}, acc ->
        case Fill.value(fill, entry, context) do
          {:ok, value, fields, hidden?} ->
            held = held_by(walked, write, fill, fields, context)

            %{
              given: if(given?, do: MapSet.put(acc.given, value != nil), else: acc.given),
              read:
                if(withheld_fill?(fill, context),
                  do: acc.read,
                  else: MapSet.union(acc.read, held)
                ),
              values: Map.put(acc.values, fill.field, value),
              walked:
                acc.walked
                |> put_filled(made_key, fill.field)
                |> put_hidden(made_key, fill.field, hidden?)
                |> put_held(made_key, fill.field, held)
            }

          failed ->
            %{
              acc
              | given: MapSet.put(acc.given, :unreadable),
                walked: put_failed_fill(acc.walked, made_key, failed, fill, context)
            }
        end
      end)

    cond do
      not created.optional or true in made.given -> {made.values, made.read, made.walked}
      :unreadable in made.given -> :unreadable
      true -> :none
    end
  end

  # The batch's own id is an entity id, or the parse refuses the batch.
  # sobelow_skip ["Crypto.WeakHash"]
  defp made_id(batch_id, key) do
    <<time_low_and_mid::48, _version::4, time_high::12, _variant::2, rest::62, _tail::binary>> =
      :crypto.hash(:sha, @made_namespace <> inspect(batch_id) <> made_path(key))

    Codec.decode(<<time_low_and_mid::48, 5::4, time_high::12, 2::2, rest::62>>, :id)
  end

  defp made_path({:made, source, name, nth}), do: "#{made_path(source)}\n#{name}\n#{nth}"

  defp made_path(index), do: "\n#{index}"

  # A row made for a write that a member the running model requires has no value of, or the fill of one
  # couldn't give it, isn't made after all. What names it goes with it, so a write whose required
  # reference it was is refused, and a row made whose required reference it was isn't made either.
  defp drop_partial_rows(walked) do
    types = if MapSet.size(walked.made) > 0, do: types_by_label(walked.current), else: %{}

    partial =
      for {%{"op" => "create"} = entry, {:made, _source, _name, _nth} = key} <- walked.writes,
          partial_row?(walked, entry, key, types),
          into: MapSet.new(),
          do: key

    if MapSet.size(partial) == 0 do
      walked
    else
      {dropped, kept} =
        Enum.split_with(walked.writes, fn {_entry, key} -> made_of?(key, partial) end)

      ids = for {%{"op" => "create", "id" => id}, _key} <- dropped, into: MapSet.new(), do: id

      {writes, walked} =
        kept
        |> Enum.reject(fn {entry, _key} -> is_map(entry) and entry["target_id"] in ids end)
        |> Enum.map_reduce(walked, &take_references(&1, &2, ids, types))

      drop_partial_rows(%{walked | writes: writes})
    end
  end

  # Whether the key is of one of the given rows, or of a row made for one.
  defp made_of?({:made, source, _name, _nth} = key, keys),
    do: key in keys or made_of?(source, keys)

  defp made_of?(_index, _keys), do: false

  defp partial_row?(walked, entry, key, types) do
    entity_type = Map.fetch!(types, type_label(entry))

    unfillable?(walked, key) or
      walked.current
      |> required_fields(entity_type)
      |> Enum.any?(fn {field, default} ->
        case entry["data"] do
          %{^field => value} -> value == nil
          _not_given -> default == nil
        end
      end)
  end

  # The fields a create of the type has to give a value, each with its declared default, without those
  # the framework writes.
  defp required_fields(_model, nil), do: []

  defp required_fields(model, entity_type) do
    entry = Map.fetch!(model.entities, entity_type)

    attributes = for {name, _type, opts} <- entry.attributes, do: {Atom.to_string(name), opts}

    references =
      for {name, type, opts} <- entry.relationships, not is_list(type), do: {"#{name}_id", opts}

    for {field, opts} <- attributes ++ references,
        opts[:optional] != true,
        not (field in @framework_owned and Reflection.job?(entity_type)),
        do: {field, opts[:default]}
  end

  defp take_references({%{"data" => %{} = data} = entry, key}, walked, ids, types) do
    gone = for {field, value} <- data, value in ids, do: field

    walked =
      Enum.reduce(gone, walked, fn field, acc ->
        taken = forget_field(acc, key, field)

        if {field, nil} in required_fields(acc.current, types[type_label(entry)]),
          do: put_member(taken, :unfillable, key, field),
          else: taken
      end)

    {{Map.put(entry, "data", Map.drop(data, gone)), key}, walked}
  end

  defp take_references(write, walked, _ids, _types), do: {write, walked}

  defp order_writes(%{current: nil} = walked, _call_starts), do: walked

  defp order_writes(walked, call_starts) do
    types = types_by_label(walked.current)

    walked
    |> order_made_rows(types)
    |> move_awaited_creates(call_starts, types)
  end

  # A create names only rows that are there, so of a write and the rows made for it, each comes after the
  # ones it names, and the write's links after all of them.
  defp order_made_rows(walked, types) do
    if MapSet.size(walked.made) == 0 do
      walked
    else
      {writes, walked} =
        walked.writes
        |> Enum.chunk_by(fn {_entry, key} -> arrival(key) end)
        |> Enum.flat_map_reduce(walked, &order_made_rows(&1, &2, types))

      %{walked | writes: writes}
    end
  end

  defp order_made_rows([write], walked, _types), do: {[write], walked}

  defp order_made_rows(writes, walked, types) do
    if Enum.any?(writes, &match?({_entry, {:made, _source, _name, _nth}}, &1)) do
      {creates, others} = Enum.split_with(writes, fn {entry, _key} -> entry["op"] == "create" end)
      {ordered, updates, walked} = order_creates(creates, {[], []}, walked, types)

      {ordered ++ updates ++ others, walked}
    else
      {writes, walked}
    end
  end

  defp order_creates([], {ordered, updates}, walked, _types),
    do: {Enum.reverse(ordered), Enum.reverse(updates), walked}

  defp order_creates(creates, {ordered, updates}, walked, types) do
    case Enum.find(creates, &(references_among(&1, creates, walked, types) == [])) do
      nil ->
        {creates, update, walked} = break_cycle(creates, walked, types)

        order_creates(creates, {ordered, update ++ updates}, walked, types)

      write ->
        order_creates(List.delete(creates, write), {[write | ordered], updates}, walked, types)
    end
  end

  # The references of the given create to the others of the given ones.
  defp references_among({%{"id" => id}, _key} = write, creates, walked, types) do
    ids = for {%{"id" => other_id}, _key} <- creates, other_id != id, do: other_id

    write
    |> references(walked, types)
    |> Enum.filter(fn %{row: {_label, named}} -> named in ids end)
  end

  defp references_among(_malformed, _creates, _walked, _types), do: []

  # Each create left names another one left, so one is made without its reference, set by an update once
  # the row it names is there. With every reference required, no client could make the rows either.
  defp break_cycle(creates, walked, types) do
    optional =
      for write <- Enum.reverse(creates),
          %{required: false} = reference <- references_among(write, creates, walked, types),
          do: {write, reference.field}

    case optional do
      [{write, field} | _others] ->
        {created, update} = split_create(write, [field], [field])

        {replace(creates, write, created), [update], walked}

      [] ->
        [{_entry, key} | others] = creates

        {others, [], refuse_unfillable(walked, key)}
    end
  end

  # The given create without the given fields, and an update setting those of them to set. The update is
  # stamped right above its create, or it would lose to it.
  defp split_create({entry, key}, fields, to_set) do
    update = %{
      "data" => Map.take(entry["data"], to_set),
      "id" => entry["id"],
      "op" => "update",
      "stamp" => next_stamp(entry["stamp"]),
      "type" => entry["type"]
    }

    {{Map.update!(entry, "data", &Map.drop(&1, fields)), key}, {update, key}}
  end

  defp next_stamp(stamp) when is_integer(stamp), do: stamp + 1

  defp next_stamp(malformed), do: malformed

  defp replace(writes, write, replacement),
    do: Enum.map(writes, &if(&1 == write, do: replacement, else: &1))

  defp refuse_unfillable(walked, key),
    do: %{walked | refused: first_refused({arrival(key), :unfillable}, walked.refused)}

  # A fill can have a write name a row the batch creates only later. That create moves ahead of the write,
  # with the creates of the rows it names itself, and theirs. Every other write stays in the order it was
  # sent, as one moved along could change what a create it passes is checked against.
  defp move_awaited_creates(walked, call_starts, types) do
    calls =
      walked.writes
      |> join_calls(call_starts)
      |> Enum.map(fn call -> {call, Enum.flat_map(call, &references(&1, walked, types))} end)
      |> Enum.with_index()

    indexed = for {call, index} <- calls, write <- call_writes(call), do: {write, index}

    order = %{
      calls: Map.new(calls, fn {call, index} -> {index, call} end),
      grants: for({{%{"op" => "create", "type" => @grant_label}, _key}, i} <- indexed, do: i),
      lives: lives(indexed),
      ordered: [],
      placed: %{},
      set_last:
        for(
          {{%{"data" => %{} = data, "op" => "update"} = entry, _key}, index} <- indexed,
          {field, _value} <- data,
          into: %{},
          do: {{row(entry), field}, index}
        ),
      updates: %{}
    }

    placed =
      Enum.reduce_while(calls, {:ok, order}, fn {_call, index}, {:ok, acc} ->
        continue_placed(place(index, [], acc))
      end)

    case placed do
      {:ok, order} -> %{walked | writes: Enum.reverse(order.ordered)}
      {:unfillable, key} -> refuse_unfillable(walked, key)
    end
  end

  defp call_writes({writes, _references}), do: writes

  defp row(entry), do: {type_label(entry), entry["id"]}

  # For each row, whether the calls placed so far leave it created, with its creates and deletes not placed
  # yet, in order.
  defp lives(indexed) do
    indexed
    |> Enum.filter(&match?({{%{"op" => op}, _key}, _index} when op in ["create", "delete"], &1))
    |> Enum.group_by(
      fn {{entry, _key}, _index} -> row(entry) end,
      fn {{entry, _key}, index} -> {entry["op"], index} end
    )
    |> Map.new(fn {row, changes} -> {row, {false, changes}} end)
  end

  defp continue_placed({:ok, _order} = placed), do: {:cont, placed}

  defp continue_placed(stopped), do: {:halt, stopped}

  # Puts the call of the given index next, after the creates it awaits. The callers are the calls awaiting
  # it, the nearest first, each with the create it awaits and its references to that one's row. A call cut
  # from what it awaits starts over, as what was put for it since may not have to move.
  defp place(index, _callers, order) when is_map_key(order.placed, index), do: {:ok, order}

  defp place(index, callers, order) do
    {_writes, references} = order.calls[index]

    placed =
      references
      |> Enum.group_by(&awaited_create(&1, index, order))
      |> Map.delete(nil)
      |> Enum.sort()
      |> Enum.reduce_while({:ok, order}, fn {awaited, named}, {:ok, acc} ->
        continue_placed(place_awaited(awaited, [{index, awaited, named} | callers], acc))
      end)

    case placed do
      {:ok, order} ->
        order =
          order
          |> put_grants(index)
          |> put_call(index)

        {:ok, order}

      {:cut, ^index, %{calls: calls, updates: updates}} ->
        place(index, callers, %{order | calls: calls, updates: updates})

      stopped ->
        stopped
    end
  end

  # A sender's own reference moves no create, but one that moves itself has the rows it names created
  # before.
  defp awaited_create(reference, index, order) do
    case not_created_yet(reference.row, order) do
      ^index -> nil
      create when reference.filled or create < index -> create
      _none -> nil
    end
  end

  # The create a row waits for, unless the batch deletes the row first.
  defp not_created_yet(row, order) do
    case order.lives do
      %{^row => {false, [{"create", index} | _later]}} -> index
      _there -> nil
    end
  end

  # When creates await each other, one is made without its reference, which an update sets once both rows
  # are there. One a fill gave is taken before one the sender gave, and that of the create sent first
  # before the others, which keeps the order where it can be kept.
  defp place_awaited(awaited, callers, order) do
    case Enum.split_while(callers, fn {index, _awaited, _named} -> index != awaited end) do
      {_callers, []} ->
        place(awaited, callers, order)

      {nearer, [first | _farther]} ->
        cycle = [first | Enum.reverse(nearer)]

        optional =
          Enum.reject(cycle, fn {_index, _awaited, named} -> Enum.any?(named, & &1.required) end)

        filled =
          Enum.find(optional, fn {_index, _awaited, named} -> Enum.any?(named, & &1.filled) end)

        case filled || List.first(optional) do
          nil ->
            {index, _awaited, _named} = Enum.min_by(cycle, &elem(&1, 0))
            {[{_entry, key} | _followers], _references} = order.calls[index]

            {:unfillable, key}

          {index, awaited, named} ->
            {:cut, index, cut(order, index, awaited, named)}
        end
    end
  end

  # A field a later write of the batch sets is left to it, as the update could beat it.
  defp cut(order, index, awaited, named) do
    {[{entry, _key} = write | followers], references} = order.calls[index]

    fields = Enum.map(named, & &1.field)
    to_set = Enum.reject(fields, &(Map.get(order.set_last, {row(entry), &1}, index) > index))

    {created, update} = split_create(write, fields, to_set)

    updates =
      for {create, other} <- [{index, awaited}, {awaited, index}],
          to_set != [],
          reduce: order.updates do
        acc -> Map.update(acc, create, [{other, update}], &[{other, update} | &1])
      end

    %{
      order
      | calls: Map.put(order.calls, index, {[created | followers], references -- named}),
        updates: updates
    }
  end

  # The role grants sent before a create that moves go along, as it may need the role, unless the grant
  # names a row not created yet or is deleted before the create.
  defp put_grants(order, index) do
    order.grants
    |> Enum.take_while(&(&1 < index))
    |> Enum.filter(fn grant ->
      {[{entry, _key} | _followers], references} = order.calls[grant]
      {_created?, changes} = order.lives[row(entry)]

      Enum.all?(references, &(not_created_yet(&1.row, order) == nil)) and
        match?([{"create", ^grant} | _later], changes) and
        not match?([_create, {_op, next} | _later] when next < index, changes)
    end)
    |> Enum.reduce(order, &put_call(&2, &1))
  end

  defp put_call(order, index) do
    {writes, _references} = order.calls[index]

    # An update goes after the last of the two creates it waits for.
    updates =
      for {other, update} <- Map.get(order.updates, index, []),
          is_map_key(order.placed, other),
          do: update

    %{
      order
      | grants: List.delete(order.grants, index),
        lives: Enum.reduce(writes, order.lives, &put_life/2),
        ordered: updates ++ Enum.reverse(writes, order.ordered),
        placed: Map.put(order.placed, index, true)
    }
  end

  defp put_life({%{"op" => op} = entry, _key}, lives) when op in ["create", "delete"] do
    Map.update!(lives, row(entry), fn {_created?, [_change | later]} ->
      {op == "create", later}
    end)
  end

  defp put_life(_write, lives), do: lives

  # Creates lead calls of their own, as only a broken client has one follow another write.
  defp join_calls(writes, call_starts) do
    writes
    |> Enum.reduce([], fn {entry, key} = write, calls ->
      start = elem(call_starts, arrival(key))
      joins? = same_call?(entry) and entry["op"] != "create"

      case calls do
        [{^start, call} | earlier] when joins? ->
          [{start, [write | call]} | earlier]

        _another_call ->
          [{start, [write]} | calls]
      end
    end)
    |> Enum.reverse()
    |> Enum.map(fn {_start, call} -> Enum.reverse(call) end)
  end

  # The references of a write to rows, each with the field holding it, whether the running model requires
  # it and whether a fill gave it.
  defp references({%{"type" => @grant_label, "data" => %{} = data}, _key}, _walked, types) do
    users =
      for {label, entity_type} <- types,
          Reflection.user_entity?(entity_type),
          do: {label, "user_id"}

    for {label, field} <- [{data["entity_type"], "entity_id"} | users],
        id = data[field],
        do: %{field: field, filled: false, required: true, row: {label, id}}
  end

  defp references({%{"op" => op, "relationship" => name} = edge, key}, walked, types)
       when op in @edge_ops do
    for {relationship, [target], _opts} <- current_relationships(walked, types, edge),
        Atom.to_string(relationship) == name do
      %{
        field: name,
        filled:
          op == "add_relationship" and
            not sent_reference?(walked, key, edge, name, edge["target_id"]),
        required: true,
        row: {Codec.encode_enum_value(target), edge["target_id"]}
      }
    end
  end

  defp references({%{"data" => %{} = data} = entry, key}, walked, types) do
    for {name, type, opts} <- current_relationships(walked, types, entry),
        not is_list(type),
        field = "#{name}_id",
        id = data[field] do
      %{
        field: field,
        filled: not sent_reference?(walked, key, entry, field, id),
        required: opts[:optional] != true,
        row: {Codec.encode_enum_value(type), id}
      }
    end
  end

  defp references(_naming_none, _walked, _types), do: []

  defp current_relationships(walked, types, entry) do
    case Map.fetch(types, type_label(entry)) do
      {:ok, entity_type} -> walked.current.entities[entity_type].relationships
      :error -> []
    end
  end

  # An edge the batch sent is one of its own writes, and one a reference widened since became holds what
  # that was set to. The removal of a link names a target that is there already.
  defp sent_reference?(walked, key, entry, field, id) do
    spelled = spelled(walked, type_label(entry), field)

    case original(walked, key) do
      %{"op" => op} when op in @edge_ops -> true
      %{"data" => %{^spelled => ^id}} -> true
      _given -> false
    end
  end

  # Only a computed fill reads the batch.
  defp batch_rows(_walked, %{backfill: {:constant, _value}}), do: BatchRows.new([], & &1)

  defp batch_rows(walked, _fill), do: batch_rows(walked)

  defp batch_rows(walked), do: BatchRows.new(walked.writes, &unreadable(walked, &1))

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
        fill_unchanged(write, walked, fill, context)
    end
  end

  # A field made from one the write sent back unchanged is as unchanged. It's kept with those, for the
  # fills after it to read once it's gone, and lands nowhere. A nil that should have been filled and
  # couldn't be is forgotten, or the fills after it would take it for the field's value.
  defp fill_unchanged({entry, index} = write, walked, fill, context) do
    with %{unchanged: %{} = values} <- entry,
         true <- fills_unchanged?(entry, fill, context) do
      case Fill.value(fill, entry, context) do
        {:ok, value, _read, hidden?} ->
          filled = %{entry | unchanged: Map.put(values, fill.field, value)}

          {{filled, index}, put_hidden(walked, index, {:unchanged, fill.field}, hidden?)}

        _failed ->
          {{%{entry | unchanged: Map.delete(values, fill.field)}, index}, walked}
      end
    else
      _not_to_fill -> {write, walked}
    end
  end

  defp fills_unchanged?(%{unchanged: values} = entry, fill, context) do
    cond do
      Map.has_key?(entry["data"] || %{}, fill.field) -> false
      fill.nulls_only -> Map.fetch(values, fill.field) == {:ok, nil}
      true -> Fill.reads_gone_field?(fill, %{entry | "data" => values}, context)
    end
  end

  defp put_fill({entry, index}, walked, {fill, data, value, read}, context) do
    label = type_label(entry)
    made = made_holds(walked, {entry, index}, fill, context)

    held =
      walked
      |> put_hold(index, label, fill.field, read)
      |> put_held(index, fill.field, made)
      |> put_chunk_default(index, fill)
      |> forget_unfilled(index, fill.field)

    # What a fill of a field no write may set any more read isn't in what lands.
    landed =
      if withheld_fill?(fill, context) do
        held
      else
        held
        |> put_read(index, label, read)
        |> put_read_names(arrival(index), made)
      end

    put_value({entry, index}, landed, fill.field, data, value)
  end

  # A field the write didn't send under its name has nothing of the write's to answer with if it goes
  # later. One it sent still is based on the revision the write knew.
  defp put_value({entry, index}, walked, field, data, value) do
    filled = Map.put(entry, "data", Map.put(data, field, value))

    if sent?(walked, index, data, field) do
      {{filled, index}, walked}
    else
      {{drop_revision(filled, field), index},
       walked
       |> put_filled(index, field)
       |> put_read(index, type_label(entry), [field])}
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

  # What a fill of the given write holds of what the write sent.
  defp held_by(walked, {entry, key} = write, fill, read, context) do
    Enum.reduce(read, made_holds(walked, write, fill, context), fn name, acc ->
      MapSet.union(acc, holds_of(walked, key, type_label(entry), name))
    end)
  end

  # What a fill reading another row holds of what its write sent: a write and the rows made for it are of
  # one write, so what one of them has of it, a fill of another can read there.
  defp made_holds(walked, {entry, key}, fill, context) do
    if MapSet.size(walked.made) == 0 do
      MapSet.new()
    else
      related = Fill.related_reads(fill, entry["id"], context)

      for {%{"op" => "create", "id" => id} = other_entry, other} <- walked.writes,
          other != key and arrival(other) == arrival(key),
          {label, ^id, field} <- related,
          label == type_label(other_entry),
          name <- holds_of(walked, other, label, field),
          into: MapSet.new(),
          do: name
    end
  end

  defp put_held(walked, key, field, held) do
    if MapSet.size(held) == 0 do
      walked
    else
      holds = Map.get(walked.holds, key, %{})

      put_in(walked.holds[key], Map.update(holds, field, held, &MapSet.union(&1, held)))
    end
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
    |> forget_hidden(index, {:unchanged, field})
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
    |> move_member(:hidden, index, {:unchanged, from}, {:unchanged, to})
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
    put_read_names(walked, index, MapSet.new(fields, &spelled(walked, label, &1)))
  end

  # The fields of a write a fill read, by the names the write sent them under.
  defp put_read_names(walked, index, names) do
    %{walked | read: Map.update(walked.read, index, names, &MapSet.union(&1, names))}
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
    original = original(walked, index)

    left_out =
      Enum.reduce(["data", "deltas"], %{}, fn part, acc ->
        case Map.get(entry, part) do
          %{^field => value} -> put_sent(acc, part, spelled, sent(original, part, spelled, value))
          _absent -> acc
        end
      end)

    taken =
      Enum.reduce(["data", "deltas", "based_on", :unchanged], entry, fn part, acc ->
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

  # The write as the batch sent it, which a row made for one has none of.
  defp original(_walked, {:made, _source, _name, _nth}), do: %{}

  defp original(walked, index), do: elem(walked.originals, index)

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
    original = original(walked, index)
    target = sent_target(entry, original, spelled)
    read = Map.get(walked.read, index, MapSet.new())

    cond do
      original["op"] == "delete_relationship" ->
        put_unwritten(walked, index, %{spelled => original["target_id"]})

      original["op"] in @edge_ops or spelled not in read ->
        put_left_out(walked, index, target)

      filled?(walked, index, {:links, name}) ->
        walked

      true ->
        put_taken_read(walked, index, target)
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
          |> put_unwritten_clear(index, spelled(walked, label, field), edges)

        {[{taken, index} | Enum.map(edges, &{&1, index})], walked}
    end
  end

  # The edges the write's reference becomes, or nil when nothing it carries is one's to write.
  # Neither target is read here, so one that's no id reaches the parse as an edge's.
  defp reference_edges(%{"op" => "create", "data" => %{} = data} = entry, %{field: field} = widen) do
    case data do
      %{^field => target_id} when target_id != nil ->
        [edge("add_relationship", entry["id"], target_id, widen)]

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
          |> edge(entry["id"], id, widen)
          |> Map.put("same_call", true)
        end

      {%{^field => target_id}, _not_named} when target_id != nil ->
        link = edge("add_relationship", entry["id"], target_id, widen)

        [Map.put(link, "same_call", true)]

      _not_setting_it ->
        nil
    end
  end

  defp reference_edges(_entry, _widen), do: nil

  defp edge(op, id, target_id, %{label: label, name: name}) do
    %{
      "op" => op,
      "type" => label,
      "id" => id,
      "relationship" => name,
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
  # it was given no value of. A row made for a write sent nothing.
  defp put_left_out(walked, {:made, _source, _name, _nth}, _values), do: walked

  defp put_left_out(walked, index, values) do
    case elem(walked.originals, index) do
      %{"op" => "create"} ->
        put_values(walked, index, Map.reject(values, fn {_name, value} -> value == nil end))

      _other ->
        put_values(walked, index, values)
    end
  end

  defp put_unwritten(walked, index, values) do
    position = Integer.to_string(index)

    %{
      walked
      | unwritten: Map.update(walked.unwritten, position, values, &Map.merge(&1, values))
    }
  end

  # An update setting a reference becomes no edge only when it sets nil over nil.
  defp put_unwritten_clear(walked, index, spelled, []) do
    case original(walked, index) do
      %{"data" => %{^spelled => sent}} -> put_unwritten(walked, index, %{spelled => sent})
      _not_sent -> walked
    end
  end

  defp put_unwritten_clear(walked, _index, _spelled, _edges), do: walked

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

  defp relabel_value(entry, part, attribute, {from, to}) do
    case entry do
      %{^part => %{^attribute => ^from} = values} ->
        Map.put(entry, part, Map.put(values, attribute, to))

      _another_value ->
        entry
    end
  end

  defp rename_field(entry, from, to) do
    Enum.reduce(["data", "deltas", "based_on", "was", :unchanged], entry, fn part, acc ->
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
