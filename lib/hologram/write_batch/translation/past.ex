defmodule Hologram.WriteBatch.Translation.Past do
  @moduledoc false

  # What the oplog says of the fields of a row since a batch's point of the migration history: when a
  # field was last edited, what a deleted one held, and whether a filled one still holds what the
  # migration gave it. The row itself can't say it any more once a file deleted or filled the field.
  #
  # An entry names types and fields as the model it was written under does, so a field is followed
  # through the steps to what it was called at each point, and an entry is read by the points its data
  # model digest is at. An entry of a point before the batch's can't be read, nor can one whose digest no
  # point has, or whose points call the field differently.
  #
  # An old batch that landed since left no entry of the deleted fields it sent, but its record says which of
  # them it made a field of a row from: its late edits (see `Hologram.WriteBatch.Translation`). They're found
  # by the entries of that row, so only a fill of the same field of the same row knows of them.
  #
  # Every answer needs evidence. Where the log could be missing an entry, or holds one that can't be
  # read, the answer is that nothing is known, and the caller does what it does without a log.

  alias Hologram.DB.Codec
  alias Hologram.DB.Oplog
  alias Hologram.Entity
  alias Hologram.Job
  alias Hologram.Migration.History
  alias Hologram.Migration.History.Names
  alias Hologram.Reflection
  alias Hologram.Sync.Cursor
  alias Hologram.WriteBatch
  alias Hologram.WriteBatch.Translation.Moved

  @update_ops [:update_attribute, :update_relationship]

  # How much further back than the clock allowance the log has to reach, for entries whose server's time
  # and seq are in another order: servers' clocks differ a little, and a write can wait for a row's lock
  # after it read the clock.
  @reach_margin_ms 60_000

  # What is read once for a batch: the points since its own with the digests of the ones before, the
  # steps between them, the batch, whose own entries say nothing of what came before it, with the cursor
  # its writer's copy stood at when it's needed, and the time of the log's first entry.
  @type log :: %{
          batch: batch,
          earlier: list(String.t()),
          oldest: DateTime.t() | nil,
          points: list(History.point()),
          steps: list(History.step())
        }

  # A deleted field a landed batch sent, as `late_edit/3` spells it.
  @type late_edit :: %{String.t() => any}

  @type batch :: %{
          optional(:copy) => any,
          required(:replica_id) => String.t(),
          required(:seq) => non_neg_integer
        }

  # The entries of one row, whose type and fields are named as the model after the given number of
  # steps names them. Each is an `t:Hologram.DB.Oplog.row_entry/0` with `:certain`, which is false when
  # it can be of another type's row with the same id, as its type's name was given to another type. The late
  # edits are the ones the questions about the row's fields count, of any row.
  @type t :: %{
          entity_type: module,
          entries: list(%{atom => any}),
          id: Entity.id(),
          late_edits: list(late_edit),
          log: log,
          step: non_neg_integer
        }

  # What a field is called at each point, in the points' order, nil where it isn't there.
  @typep names :: list({module, String.t()} | nil)

  @doc """
  Returns what the answers about any row need, given what `Hologram.Migration.History.points_since/1`
  answers for the batch's digest, the steps `Hologram.Migration.History.steps_since/1` does, and the
  batch the questions are asked for.
  """
  @spec log(
          %{earlier: list(String.t()), points: list(History.point())},
          list(History.step()),
          batch
        ) :: log
  def log(%{earlier: earlier, points: points}, steps, batch) do
    %{
      batch: batch,
      earlier: earlier,
      oldest: Oplog.oldest_entry_time(),
      points: points,
      steps: steps
    }
  end

  @doc """
  Returns whether one of the given steps deletes the given field, or its type. The type and the field are
  named as the model before the first step names them.
  """
  @spec deleted?(list(History.step()), module, String.t()) :: boolean
  def deleted?(steps, entity_type, field) do
    log = %{steps: steps}

    case member(%{entity_type: entity_type, log: log, step: 0}, field) do
      nil -> false
      member -> deleted_at(track(member, 0, log), 0) != :error
    end
  end

  @doc """
  Returns the log's entries of the row with the given id, for the questions below. The entity type,
  and every field asked about, is named as the model after the given number of steps names it. The late
  edits are those of the field being filled (see `late_edits/2`).
  """
  @spec read(log, module, non_neg_integer, Entity.id(), list(late_edit)) :: t
  def read(log, entity_type, step, id, late_edits \\ []) do
    types =
      {:entity, entity_type}
      |> track(step, log)
      |> at_points(log)
      |> Enum.map(&(&1 && elem(&1, 1)))

    labels = for type when type != nil <- types, uniq: true, do: Codec.encode_enum_value(type)
    reused = reused_types(types, log)

    {own, others} =
      labels
      |> Oplog.row_entries(id)
      |> Enum.split_with(
        &(&1.replica_id == log.batch.replica_id and &1.write_batch_seq == log.batch.seq)
      )

    entries =
      for entry <- others,
          certain = own_row?(entry, types, reused, log),
          certain != false,
          do: Map.merge(entry, %{certain: certain == true, late_edits: earlier_edits(entry, own)})

    %{
      entity_type: entity_type,
      entries: entries,
      id: id,
      late_edits: late_edits,
      log: log,
      step: step
    }
  end

  # A resend is rewritten without what landed after the batch did.
  defp earlier_edits(entry, [%{seq: landed} | _later]) when entry.seq > landed, do: []

  defp earlier_edits(entry, _own), do: entry.late_edits

  @doc """
  Returns the edits of deleted fields that landed old batches made the given field of the row from, in the
  order they landed.
  """
  @spec late_edits(t, String.t()) :: list(late_edit)
  def late_edits(past, field) do
    case member(past, field) do
      nil ->
        []

      member ->
        names =
          member
          |> track(past.step, past.log)
          |> names(past.log)

        for entry <- past.entries,
            landed <- landings(entry, names, past),
            source <- landed["sources"],
            do: source
    end
  end

  # What the record of the given entry's batch says it made the field from. A record names the field as the
  # entry does.
  defp landings(%{late_edits: []}, _names, _past), do: []

  defp landings(entry, names, past) do
    case name_in(entry, names, past.log) do
      {entity_type, field} ->
        label = Codec.encode_enum_value(entity_type)

        for %{"entity_type" => ^label, "field" => ^field, "id" => id} = landed <- entry.late_edits,
            id == past.id,
            do: landed

      _none_or_unknown ->
        []
    end
  end

  @doc """
  Returns whether one of the row's late edits is of the given field.
  """
  @spec late_edited?(t, String.t()) :: boolean
  def late_edited?(past, field) do
    case member(past, field) do
      nil -> false
      member -> edits_of(past.late_edits, track(member, past.step, past.log), past) != []
    end
  end

  @doc """
  Returns the version of the migration file the given step is in, by how many steps lead to it.
  """
  @spec file_version(log, non_neg_integer) :: String.t()
  def file_version(log, step), do: Enum.at(log.points, file_of(step, log)).version

  @doc """
  Returns what a batch's record keeps of the value it sent of a field a later step deletes: the field and its
  type as the file deleting it finds them, that file's version, the row's id, the write's stamp and the value
  as the wire carries it. The type and the field are given as the model after the given number of steps names
  them. The value is left out when it's `:unknown`, or isn't one that file would find in the field.

  Returns `:error` when the field isn't there yet where that file starts.
  """
  @spec late_edit(log, non_neg_integer, %{
          entity_type: module,
          field: String.t(),
          id: Entity.id(),
          stamp: pos_integer,
          value: {:ok, any} | :unknown
        }) :: {:ok, late_edit} | :error
  def late_edit(log, step, %{entity_type: entity_type, id: id, stamp: stamp, value: value} = edit) do
    past = %{entity_type: entity_type, log: log, step: step}

    tracked =
      past
      |> member(edit.field)
      |> track(step, log)

    with {:ok, named} <- name_at_delete(tracked, past) do
      kept = Map.merge(named, %{"id" => id, "stamp" => stamp})
      {:ok, deleted_at} = deleted_at(tracked, step)

      with {:ok, sent} <- value,
           {:ok, _type} <- kept_type(tracked, {file_start(deleted_at, log), deleted_at}, past) do
        {:ok, Map.put(kept, "value", sent)}
      else
        :unknown -> {:ok, kept}
      end
    end
  end

  # The field as the file deleting it finds it, which tells it from any other field, the version being that
  # file's.
  defp name_at_delete(tracked, %{log: log, step: step}) do
    with {:ok, deleted_at} <- deleted_at(tracked, step),
         names = names(tracked, log),
         {entity_type, field} <- Enum.at(names, file_of(deleted_at, log) - 1) do
      {:ok,
       %{
         "entity_type" => Codec.encode_enum_value(entity_type),
         "field" => field,
         "version" => file_version(log, deleted_at)
       }}
    else
      _stands_or_not_there -> :error
    end
  end

  # Those of the given late edits that are of the given field of the row.
  defp edits_of(late_edits, tracked, past) do
    with [_edit | _others] <- late_edits,
         {:ok, named} <- name_at_delete(tracked, past) do
      Enum.filter(late_edits, &(&1["id"] == past.id and Map.take(&1, Map.keys(named)) == named))
    else
      _none -> []
    end
  end

  @doc """
  Returns when the given field was last edited, as the writer's time in Unix microseconds, or nil when
  it wasn't since the log began. A delete of the row counts, as a row brought back was changed by it,
  and a migration's own writes don't. So does a late edit.

  Returns `:unknown` when the log doesn't reach back far enough to judge an edit of the given stamp, or
  holds an entry at least as new as it that can't be read.
  """
  @spec newest_edit(t, String.t(), pos_integer) :: {:ok, pos_integer | nil} | :unknown
  def newest_edit(past, field, stamp) do
    with {:ok, tracked} <- judge(past, field, stamp),
         edits = edits(past, names(tracked, past.log)),
         false <- Enum.any?(edits, fn {edited, time} -> edited == :unknown and time >= stamp end) do
      times = for {true, time} <- edits, do: time
      late = for edit <- edits_of(past.late_edits, tracked, past), do: edit["stamp"]

      {:ok, Enum.max(times ++ late, fn -> nil end)}
    else
      _unknown -> :unknown
    end
  end

  @doc """
  Returns what the given field held when the file deleting it ran, or what the newest late edit of it set it
  to since. Returns `:unknown` when no later step deletes it, when it had another type or other enum values
  then, when the row can't be told to have been there, when the late edit has no value, and when the log
  doesn't reach back far enough (see `newest_edit/3`).

  A file logs no value that was nil, so a row it logged nothing of has to have an entry from before the
  file's first one.
  """
  @spec value_at_delete(t, String.t(), pos_integer) :: {:ok, any} | :unknown
  def value_at_delete(past, field, stamp) do
    with {:ok, tracked} <- judge(past, field, stamp),
         {:ok, deleted_at} <- deleted_at(tracked, past.step),
         {:ok, type} <- kept_type(tracked, {file_start(deleted_at, past.log), deleted_at}, past),
         {:ok, decoded} <- last_value(past, tracked, file_of(deleted_at, past.log), type) do
      {:ok, decoded}
    else
      _unknown -> :unknown
    end
  end

  # Of two late edits of one time, the one that landed first won.
  defp last_value(past, tracked, file, type) do
    newest =
      past.late_edits
      |> edits_of(tracked, past)
      |> Enum.max_by(& &1["stamp"], fn -> nil end)

    case newest do
      nil ->
        with {:ok, value} <- logged_value(past, names(tracked, past.log), file),
             do: Codec.decode_json(value, type)

      %{"value" => value} ->
        Codec.decode_wire(value, type)

      _no_value ->
        :unknown
    end
  end

  @doc """
  Returns whether the given field is known to hold what a migration file filled it with, the one with the
  last of the steps the row's names are after: the log has the entry of that file's fill, and none after it
  by anyone else that wrote the field, or can't be read. An old batch that made the field from late edits
  by the same file's fill leaves it as filled. One that made another field of the row from this one, deleted since, doesn't, as
  nothing says what else it made this one from. A later file's fill says nothing of it, as it can
  fill a nil somebody left. A type change is logged as a fill is, but the value it converts can be an app's,
  so it's none. When the file fills the field more than once, its entry doesn't say which fill gave the row its
  value, so the field isn't known to hold that of either. Nor is it when another file leaves the same model
  and fills the field too, as the entry can be of either file.
  """
  @spec as_filled?(t, String.t(), pos_integer) :: boolean
  def as_filled?(past, field, stamp) do
    file = file_of(past.step - 1, past.log)

    with {:ok, tracked} <- judge(past, field, stamp),
         names = names(tracked, past.log),
         %{seq: seq} <-
           Enum.find(past.entries, fn entry ->
             fills?(entry, names, tracked, past.log) and
               written_by?(entry, file, tracked, past.log)
           end),
         true <- fill_count(tracked, file, past.log) <= 1 do
      version = file_version(past.log, past.step - 1)

      recorded =
        for entry <- past.entries, landed <- entry.late_edits, edit <- landed["sources"], do: edit

      edits_of(recorded, tracked, past) == [] and
        Enum.all?(past.entries, fn entry ->
          entry.authority == :migration or entry.op == :delete or entry.seq < seq or
            edited?(entry, names, past.log) == false or
            Enum.any?(landings(entry, names, past), &(&1["filled_by"] == version))
        end)
    else
      _not_known -> false
    end
  end

  @doc """
  Returns whether a file since the batch's point filled a field of the row, and the log has no create, update
  or delete of the row by anyone but migrations and the batch itself at the given stamp or later. The row's
  names are those of the running model.

  An entry that can't be read counts, as does one that may be of another type's row with the same id. An
  update of nothing but a job's framework fields doesn't, as in the merge. A type change is no fill (see
  `as_filled?/3`). It's false too when the log doesn't reach back far enough (see `newest_edit/3`), and when a
  relationship of the type was made a to-many since, as an old update of a to-one then lands as links alone,
  or was pointed at another type as one.
  """
  @spec only_filled_since?(t, pos_integer) :: boolean
  def only_filled_since?(past, stamp) do
    reaches?(past.log, stamp) and not widened?(past) and
      Enum.any?(past.entries, &(&1.certain and fills_any?(&1, past.log))) and
      not Enum.any?(past.entries, fn entry ->
        entry.authority != :migration and
          DateTime.to_unix(entry.written_at, :microsecond) >= stamp and
          not framework_update?(entry, past.entity_type)
      end)
  end

  @doc """
  Returns whether a row stopped pointing at the one with the given id by the to-one of the given fill (see
  `t:Hologram.WriteBatch.Translation.Moved.fill/0`) at the given stamp or later, and before the file with
  the fill: it was deleted, or its to-one was cleared or set to another row.

  It's false when the log doesn't reach back far enough (see `newest_edit/3`), and when the batch's copy names no
  place in it, as only the log above that place is searched. An entry the to-one's name can't be told for
  doesn't count.
  """
  @spec left_since?(log, Moved.fill(), Entity.id(), any) :: boolean
  def left_since?(log, %{place: place, reference: reference}, id, stamp) do
    with true <- is_integer(stamp) and reaches?(log, stamp),
         {:ok, written_at} <- DateTime.from_unix(stamp, :microsecond),
         {copy_seq, _transaction_id, _copy_at} <- Cursor.held_place(log.batch[:copy]) do
      file = file_of(place, log)
      previous = Enum.at(log.points, file - 1)

      reference
      |> references_before(place, file, log)
      |> Oplog.left_after?(id, written_at, copy_seq, %{
        digests_after: Enum.at(log.points, file).digests,
        digests_before: previous.digests,
        previous_applied_at: previous.applied_at
      })
    else
      _not_known -> false
    end
  end

  # What the to-one is called under each digest of the points before the given file. A digest a later point has
  # too can be of an entry written after the file, and one whose points call the to-one differently says
  # nothing.
  defp references_before({entity_type, name}, place, file, log) do
    to_one = {:relationship, entity_type, name}
    {_name, target, _opts} = definition(to_one, model_at(place, log))

    to_ones = track(to_one, place, log)
    targets = track({:entity, target}, place, log)
    {before, later} = Enum.split(log.points, file)

    named =
      for %{digests: digests, steps: step} <- before,
          digest <- digests,
          not Enum.any?(later, &(digest in &1.digests)),
          do:
            {digest, reference_at(elem(to_ones, step), elem(targets, step), model_at(step, log))}

    for {digest, references} <- Enum.group_by(named, &elem(&1, 0), &elem(&1, 1)),
        [{pointing_type, field}] <- [Enum.uniq(references)],
        do: %{digest: digest, entity_type: pointing_type, field: field}
  end

  # A to-one pointed at another type since names rows of that one.
  defp reference_at({:relationship, entity_type, name} = to_one, {:entity, target}, model) do
    case definition(to_one, model) do
      {_name, ^target, _opts} -> {entity_type, "#{name}_id"}
      _other_target -> nil
    end
  end

  defp reference_at(_to_one, _target, _model), do: nil

  defp widened?(%{log: log} = past) do
    types = track({:entity, past.entity_type}, past.step, log)

    log.steps
    |> Enum.with_index()
    |> Enum.any?(fn
      {{%{op: :update_relationship} = op, _pre_model, _post_model, _chunk_model}, place} ->
        elem(types, place) == {:entity, op.entity_type} and is_list(op.changes[:type])

      _other_op ->
        false
    end)
  end

  defp framework_update?(%{fields: [_field | _others] = fields, op: :update}, entity_type) do
    Reflection.job?(entity_type) and
      fields -- Enum.map(Job.framework_field_names(), &Atom.to_string/1) == []
  end

  defp framework_update?(_entry, _entity_type), do: false

  # The names of the row's type that are another type's at some point.
  defp reused_types(_types, %{steps: []}), do: []

  defp reused_types(types, log) do
    for {point, own} <- Enum.zip(log.points, types),
        entity_types = model_at(point.steps, log).entity_types,
        type <- types,
        type != nil and type != own and is_map_key(entity_types, type),
        uniq: true,
        do: type
  end

  # Whether the entry is of the row, and not of another type's with the same id: its type is what the
  # row's type is called at the entry's points. `:unknown` when it's so at some of them only, or it has
  # none and the name is another type's somewhere.
  defp own_row?(entry, types, reused, log) do
    owned =
      entry
      |> places(log)
      |> Enum.map(&(Enum.at(types, &1) == entry.entity_type))
      |> Enum.uniq()

    case owned do
      [own?] -> own?
      [] -> if entry.entity_type in reused, do: :unknown, else: true
      _own_at_some -> :unknown
    end
  end

  # The field as each number of steps leaves it, when the log can speak for an edit of the stamp. A
  # to-one that is a to-many at any time is written through links, which are no entries of its field.
  defp judge(past, field, stamp) do
    with true <- reaches?(past.log, stamp),
         member when member != nil <- member(past, field),
         tracked = track(member, past.step, past.log),
         false <- to_many?(tracked, past.log) do
      {:ok, tracked}
    else
      _not_judged -> :unknown
    end
  end

  # Whether everything newer than an edit of the stamp, and everything the files since the batch's point
  # wrote, is still in the log. An edit's time can run ahead of the server's by the clock allowance, so
  # one newer than the stamp can be that much older in the log, and a little more (see
  # @reach_margin_ms). Files without an op changed no field, and
  # leave no model to read one by.
  defp reaches?(
         %{
           oldest: %DateTime{} = oldest,
           points: [_own, %{applied_at: applied_at} | _later],
           steps: [_first | _rest]
         },
         stamp
       )
       when applied_at != nil do
    margin_ms = WriteBatch.clock_allowance_ms() + @reach_margin_ms
    reached = DateTime.add(oldest, margin_ms, :millisecond)

    DateTime.to_unix(reached, :microsecond) < stamp and
      DateTime.compare(oldest, applied_at) == :lt
  end

  defp reaches?(_log, _stamp), do: false

  # The attribute or the to-one the field sets, as `Hologram.Migration.History.Names` spells it.
  defp member(%{entity_type: entity_type, log: log, step: step}, field) do
    case model_at(step, log).entity_types do
      %{^entity_type => entry} ->
        to_ones =
          for {name, type, _opts} <- entry.relationships,
              not is_list(type) and "#{name}_id" == field,
              do: {:relationship, entity_type, name}

        attributes =
          for {name, _type, _opts} <- entry.attributes,
              Atom.to_string(name) == field,
              do: {:attribute, entity_type, name}

        List.first(to_ones ++ attributes)

      _no_type ->
        nil
    end
  end

  # The model the given number of steps leaves.
  defp model_at(step, %{steps: steps}) do
    case Enum.at(steps, step) do
      {_op, pre_model, _post_model, _chunk_model} -> pre_model
      nil -> elem(List.last(steps), 2)
    end
  end

  # What the given name is after each number of steps, from none to all of them, nil where what it
  # stands for isn't there yet or any more.
  defp track(name, step, %{steps: steps}) do
    {before, later} =
      steps
      |> Enum.map(&elem(&1, 0))
      |> Enum.split(step)

    back =
      before
      |> Enum.reverse()
      |> Enum.scan(name, &(&2 && Names.trace_back(&2, [&1])))
      |> Enum.reverse()

    forward = Enum.scan(later, name, &(&2 && Names.follow(&2, [&1])))

    back
    |> Enum.concat([name | forward])
    |> List.to_tuple()
  end

  defp at_points(tracked, %{points: points}), do: Enum.map(points, &elem(tracked, &1.steps))

  @spec names(tuple, log) :: names
  defp names(tracked, log) do
    for name <- at_points(tracked, log) do
      case name do
        nil -> nil
        {:attribute, entity_type, name} -> {entity_type, Atom.to_string(name)}
        {:relationship, entity_type, name} -> {entity_type, "#{name}_id"}
      end
    end
  end

  defp to_many?(tracked, log) do
    Enum.any?(0..(tuple_size(tracked) - 1)//1, fn step ->
      with {:relationship, _entity_type, _name} = member <- elem(tracked, step),
           {_name, type, _opts} <- definition(member, model_at(step, log)) do
        is_list(type)
      else
        _attribute_or_gone -> false
      end
    end)
  end

  defp definition({kind, entity_type, name}, model) do
    list_key = if kind == :attribute, do: :attributes, else: :relationships

    model.entity_types
    |> Map.fetch!(entity_type)
    |> Map.fetch!(list_key)
    |> List.keyfind!(name, 0)
  end

  # The place of the step deleting the field.
  defp deleted_at(tracked, step) do
    steps = tuple_size(tracked) - 1

    case Enum.find(step..(steps - 1)//1, &(elem(tracked, &1 + 1) == nil)) do
      nil -> :error
      place -> {:ok, place}
    end
  end

  # The place among the points of the one the file of the given step leaves.
  defp file_of(place, log), do: Enum.find_index(log.points, &(&1.steps > place))

  # How many steps lead to where the file of the given step starts.
  defp file_start(place, log), do: Enum.at(log.points, file_of(place, log) - 1).steps

  # The type the field had at the start of the file deleting it, when a value of then is one the asked
  # model would hold: the file changed nothing but names on the way to the delete, and between the two
  # no enum value was added, deleted or renamed and no to-one was pointed at another type.
  defp kept_type(tracked, {start, deleted_at}, past) do
    with member when member != nil <- elem(tracked, start),
         false <- changed?(tracked, start..(deleted_at - 1)//1, past.log, &(&1.op in @update_ops)),
         between = min(start, past.step)..(max(start, past.step) - 1)//1,
         false <- changed?(tracked, between, past.log, &changes_values?/1),
         type = value_type(member, model_at(start, past.log)),
         ^type <- value_type(elem(tracked, past.step), model_at(past.step, past.log)) do
      {:ok, elem(type, 0)}
    else
      _other_type -> :unknown
    end
  end

  defp changed?(tracked, places, log, change?) do
    log.steps
    |> Enum.slice(places)
    |> Enum.zip(places)
    |> Enum.any?(fn {{op, _pre_model, _post_model, _chunk_model}, place} ->
      changes_member?(op, elem(tracked, place)) and change?.(op)
    end)
  end

  defp changes_member?(%{entity_type: type, attribute: name}, {:attribute, type, name}), do: true

  defp changes_member?(%{op: :update_attribute, entity_type: type, name: name}, member),
    do: member == {:attribute, type, name}

  defp changes_member?(%{op: :update_relationship, entity_type: type, name: name}, member),
    do: member == {:relationship, type, name}

  defp changes_member?(_op, _member), do: false

  # Two enum values can swap names, and one deleted can be added again to mean something else, which
  # leaves the same ones.
  defp changes_values?(%{op: op_name}) when op_name in [:delete_enum_value, :rename_enum_value],
    do: true

  defp changes_values?(%{op: :update_relationship} = op), do: retypes?(op)

  defp changes_values?(_op), do: false

  defp retypes?(%{op: op_name, changes: changes}) when op_name in @update_ops,
    do: Keyword.has_key?(changes, :type)

  defp retypes?(_op), do: false

  # The order of enum values says nothing about what the attribute can hold.
  defp value_type({:relationship, _entity_type, _name}, _model), do: {:id, []}

  defp value_type(member, model) do
    {_name, type, opts} = definition(member, model)

    values = Keyword.get(opts, :values, [])

    {type, Enum.sort(values)}
  end

  # What the entry of the given file, by its place among the points, says the field held. An entry of
  # the file that lacks the field says it held nil, and so does having no entry for a row that was there.
  defp logged_value(past, names, file) do
    {entity_type, field} = Enum.at(names, file - 1)

    removals = removals(past, names)

    held =
      Enum.find_value(removals, fn {entry, name} ->
        if name == {entity_type, field} and is_map_key(entry.old_data, field), do: entry
      end)

    cond do
      held != nil -> {:ok, held.old_data[field]}
      Enum.any?(removals, fn {_entry, name} -> name == :unknown end) -> :unknown
      there_before?(past, removals, file) -> {:ok, nil}
      true -> :unknown
    end
  end

  # The entries of what the files since the batch's point removed, each with what it calls the field.
  # They name the model before the file. A digest two of these models have, with the field called the same
  # in both, still leaves no doubt when the entry has the field, as only one file deletes it.
  defp removals(past, names) do
    for entry <- past.entries,
        removal?(entry),
        places(entry, past.log) != [] or not earlier?(entry, past.log),
        do: {entry, name_in(entry, names, past.log)}
  end

  defp there_before?(past, removals, file) do
    removed? = Enum.any?(removals, fn {entry, _name} -> removed_by?(entry, file, past.log) end)

    first =
      Enum.find(past.entries, fn entry ->
        entry.authority == :migration and not removal?(entry) and
          filled_by?(entry, file, past.log)
      end)

    removed? or
      (match?(%{op: :update}, first) and
         Enum.any?(past.entries, &(&1.certain and &1.seq < first.seq)))
  end

  # A file's removals are logged as deletes, or as updates that wrote nothing.
  defp removal?(%{authority: :migration, op: :delete}), do: true

  defp removal?(%{authority: :migration, op: :update, fields: []}), do: true

  defp removal?(_entry), do: false

  # Whether the entry of a file's removals can only be of the given file. It names the model before the
  # file, which a file that takes back what another one added can leave a second time. Only the files after
  # the entry's points that remove a field it holds can have logged it.
  defp removed_by?(entry, file, log) do
    only_at?(entry, file - 1, log) or
      (entry.op == :update and
         Enum.any?(entry.old_data, fn {field, _value} ->
           only_file?(entry, file - 1, field, log, &removes?/3)
         end))
  end

  # Whether the entry of what a file wrote can only be of the given file, as `removed_by?/3` tells it. A
  # create's entry doesn't say which file's backfill made the row.
  defp filled_by?(entry, file, log) do
    only_at?(entry, file, log) or
      (entry.op == :update and
         Enum.any?(entry.fields, fn field ->
           only_file?(entry, file, field, log, &writes?/3)
         end))
  end

  # As `only_touched_at?/5`, of the field the entry's model calls by the given name.
  defp only_file?(entry, place, field, log, touches?) do
    with %{steps: step} <- Enum.at(log.points, place),
         member when member != nil <-
           member(%{entity_type: entry.entity_type, log: log, step: step}, field) do
      only_touched_at?(entry, place, track(member, step, log), log, touches?)
    else
      _not_there -> false
    end
  end

  # Whether the fill entry of the field can only be of the given file.
  defp written_by?(entry, file, tracked, log),
    do: only_touched_at?(entry, file, tracked, log, &writes?/3)

  # Whether the entry's model is at the given place, and at each other place it's at, the field is called the
  # same and the given function says that place's file didn't touch it.
  defp only_touched_at?(entry, place, tracked, log, touches?) do
    places = places(entry, log)
    called = &elem(tracked, Enum.at(log.points, &1).steps)

    place in places and not earlier?(entry, log) and
      Enum.all?(places, fn other ->
        other == place or
          (called.(other) == called.(place) and not touches?.(tracked, other, log))
      end)
  end

  # Whether the file after the given place removed what the field held. Changing its type keeps the column, so
  # it logs no removal.
  defp removes?(tracked, place, log) do
    case Enum.at(log.points, place + 1) do
      %{steps: finish} -> elem(tracked, finish) == nil
      nil -> false
    end
  end

  # Whether the file leaving the point at the given place can have written the field. What the one leaving the
  # batch's own point did isn't among the steps.
  defp writes?(_tracked, 0, _log), do: true

  defp writes?(tracked, place, log),
    do: fill_count(tracked, place, log) > 0 or converted?(tracked, place, log)

  # How many steps of the file at the given place can have filled the field.
  defp fill_count(tracked, file, log) do
    [%{steps: start}, %{steps: finish}] = Enum.slice(log.points, (file - 1)..file)

    Enum.count(start..(finish - 1)//1, fn place ->
      {op, _pre_model, _post_model, _chunk_model} = Enum.at(log.steps, place)

      gives_value?(op, elem(tracked, place + 1))
    end)
  end

  defp gives_value?(%{op: :add_attribute, entity_type: type, name: name}, member),
    do: member == {:attribute, type, name}

  defp gives_value?(%{op: :add_relationship, entity_type: type, name: name}, member),
    do: member == {:relationship, type, name}

  defp gives_value?(%{op: op_name, changes: changes} = op, member) when op_name in @update_ops do
    changes_member?(op, member) and
      (Keyword.has_key?(changes, :backfill) or Keyword.get(changes, :optional, true) != true)
  end

  defp gives_value?(_op, _member), do: false

  # Whether the entry is a file's fill of the field.
  defp fills?(entry, names, tracked, log) do
    writes_since?(entry, log) and edited?(entry, names, log) == true and
      not converted_at_any?(tracked, entry, log)
  end

  # Whether the entry is a file's fill of any field. The field is followed from each point its model is at,
  # as it can be another one of the same name at each.
  defp fills_any?(entry, log) do
    writes_since?(entry, log) and
      Enum.any?(entry.fields, fn field ->
        entry
        |> places(log)
        |> Enum.all?(fn place ->
          step = Enum.at(log.points, place).steps
          member = member(%{entity_type: entry.entity_type, log: log, step: step}, field)

          member != nil and not converted?(track(member, step, log), place, log)
        end)
      end)
  end

  # Whether the entry is of what a file since the batch's point wrote. A digest the batch's point or an
  # earlier one has too can be of a fill the tab was built after.
  defp writes_since?(%{authority: :migration, op: :update} = entry, log) do
    places = places(entry, log)

    not earlier?(entry, log) and places != [] and 0 not in places
  end

  defp writes_since?(_entry, _log), do: false

  defp converted_at_any?(tracked, entry, log) do
    entry
    |> places(log)
    |> Enum.any?(&converted?(tracked, &1, log))
  end

  # Whether the file leaving the point at the given place changed the type of the field it found.
  defp converted?(tracked, place, log) do
    [%{steps: start}, %{steps: finish}] = Enum.slice(log.points, (place - 1)..place)

    elem(tracked, start) != nil and changed?(tracked, start..(finish - 1)//1, log, &retypes?/1)
  end

  # The entries by others than migrations that wrote the field, or may have, with their times.
  defp edits(past, names) do
    for %{authority: authority} = entry when authority != :migration <- past.entries,
        edited = edited?(entry, names, past.log),
        do: {edited, DateTime.to_unix(entry.written_at, :microsecond)}
  end

  # Whether the entry wrote the field, or `:unknown`. A delete needs no name to be one, only to be of the
  # row.
  defp edited?(entry, names, log) do
    case {name_in(entry, names, log), entry} do
      {_name, %{op: :delete}} -> if entry.certain, do: true, else: :unknown
      {:unknown, _entry} -> :unknown
      {{_entity_type, field}, _entry} -> field in entry.fields
      {nil, _entry} -> false
    end
  end

  # What the entry calls the field, nil when its model doesn't have it.
  defp name_in(entry, names, log) do
    called =
      entry
      |> places(log)
      |> Enum.map(&Enum.at(names, &1))
      |> Enum.uniq()

    case called do
      [name] -> name
      _none_or_called_differently -> :unknown
    end
  end

  defp only_at?(entry, place, log), do: places(entry, log) == [place] and not earlier?(entry, log)

  defp earlier?(entry, log), do: entry.data_model_digest in log.earlier

  # The places of the points the entry's model is at.
  defp places(entry, log) do
    for {point, place} <- Enum.with_index(log.points),
        entry.data_model_digest in point.digests,
        do: place
  end
end
