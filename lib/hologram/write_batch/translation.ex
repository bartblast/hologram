defmodule Hologram.WriteBatch.Translation do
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
  alias Hologram.DB.Connection
  alias Hologram.Entity
  alias Hologram.Entity.Validator
  alias Hologram.Job
  alias Hologram.Migration.History
  alias Hologram.Reflection
  alias Hologram.WriteBatch.Translation.BatchRows
  alias Hologram.WriteBatch.Translation.Cast
  alias Hologram.WriteBatch.Translation.Fill
  alias Hologram.WriteBatch.Translation.Moved
  alias Hologram.WriteBatch.Translation.Past
  alias Hologram.WriteBatch.Translation.Unchanged

  # The ops of a write that is dropped when what it acts on is gone.
  @dropped_ops ["cancel", "delete"]

  @edge_ops ["add_relationship", "delete_relationship"]

  # The ops besides update_attribute and update_relationship whose backfill or declared default can
  # fill a member.
  @fill_ops [:add_attribute, :add_relationship]

  @framework_attributes Enum.map(Job.framework_attribute_names(), &Atom.to_string/1)

  @framework_owned Enum.map(Job.framework_field_names(), &Atom.to_string/1)

  @grant_label Codec.encode_enum_value(RoleGrant)

  # Sets the ids of the rows a create backfill makes for old writes apart from every other derived id.
  # Fixed for good, as a translation run again has to make the same ones.
  @made_namespace <<0x42, 0xD1, 0xE8, 0xF0, 0xE9, 0xB2, 0x44, 0x76, 0x8D, 0xB9, 0x10, 0xB7, 0x37,
                    0x48, 0x4F, 0x79>>

  # What a write rewritten the way of each name goes without. The way that goes without nothing has no name.
  @ways_go_without %{
    "copies" => [:copies],
    "log" => [:log, :other_rows, :settling],
    "other_rows" => [:other_rows],
    "other_rows_and_settling" => [:other_rows, :settling],
    "settling" => [:settling]
  }

  # Keyed by the index of the write as the batch spelled it, written as a string, the way every
  # answer keys its writes, but for what is keyed by a rewritten write's own index.
  @type info :: %{
          leads: %{non_neg_integer => non_neg_integer},
          filled: %{String.t() => list(String.t())},
          holds: %{String.t() => %{String.t() => list(String.t())}},
          late_edits: list(%{String.t() => any}),
          logged: %{String.t() => list(String.t())},
          logs_elsewhere?: boolean,
          made: %{non_neg_integer => %{String.t() => String.t()}},
          made_for: %{
            non_neg_integer => %{
              field: String.t(),
              place: non_neg_integer,
              sent: %{String.t() => non_neg_integer}
            }
          },
          moved: %{String.t() => %{String.t() => list(String.t())}},
          names: %{String.t() => %{String.t() => String.t()}},
          next_ways: %{String.t() => String.t()},
          positions: list(non_neg_integer),
          settled: %{String.t() => %{String.t() => pos_integer}},
          superseded: %{String.t() => list(String.t())},
          unchanged: %{String.t() => list(String.t())},
          untranslated_values: %{String.t() => %{String.t() => any}},
          unwritten: %{String.t() => %{String.t() => any}},
          ways: %{String.t() => String.t()} | nil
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
  - `late_edits` - the settled fields, each by its row's type and id and its name, with the edits of deleted
    fields the batch made it from as `sources` (see `Hologram.WriteBatch.Translation.Past.late_edit/3`)
    and the version of the file filling it as `filled_by`. They're recorded for an old batch that lands
    later and fills the same field, to weigh its own values against and to fill the others from
  - `logged` - per rewritten write, by its own index as a string, each of its fields, or the relationship it
    links, a fill gave a value from the oplog, read there or copied from another field that got one, and each
    settled one, even with the value it would have without the oplog
  - `logs_elsewhere?` - whether a fill of any write that doesn't settle its field could read a deleted field
    of another row from the oplog in the rewriting that stood
  - `made` - per rewritten write making a row a create backfill made, or updating the row a value moved
    to, by its own index, each of its fields made from a single field of the write it came of, mapped to
    the name that write spelled it by
  - `made_for` - per rewritten write making a row for an update of a row at rest, by its own index, the
    update's index as `place`, the reference `field` it sets, which was nil when the batch was rewritten,
    and as `sent` the fields of the row made from something the batch sent, or naming another row made,
    each mapped to the index the last write that sent it had in the batch as it arrived. Of a row made for
    another made one, the update the other was made for
  - `moved` - per rewritten write updating the row a value moved to, or a link of that row, by its own
    index as a string, each of its fields, or the relationship, mapped to the fields the write it came of
    sent that it holds, spelled as it spelled them
  - `next_ways` - per write as it arrived, the name of the way it can be rewritten next when it's refused as
    the batch is applied, when there is one. Rewriting it without copies is one only when the write, or a row
    made or moved to for it, has a value from the oplog. Of a batch rewritten as a whole with the oplog, `"log"`
    for every write when an update of the batch sets a field deleted since, and empty otherwise
  - `settled` - per rewritten update, by its own index as a string, each field a fill gave it that wins over
    the revision the row holds of it, mapped to that revision, as the row held what the migration gave it
    and what the value was made from has already been weighed against newer edits
  - `superseded` - per update as it arrived, the fields it sent that a newer edit had replaced before
    they were deleted, and those it sent as nil to be filled from one, when nothing is known to fill them
    with, spelled as it spelled them
  - `untranslated_values` - per write as it arrived, the fields and values it carried that no current
    write can, spelled as it spelled them, its operations on attributes under `"$attribute_ops"`, and
    for a link added to a relationship deleted since, the target under the relationship, or what the
    write set the reference to under its field when the relationship was widened before. A nil a create
    sent is not one
  - `unchanged` - per update as it arrived, the fields it sent back as the tab was given them, spelled
    as it spelled them
  - `unwritten` - per write as it arrived, what it sent that loses no value but writes nothing either,
    spelled as `untranslated_values` spells it: a nil set over nil in a reference widened since, one in a
    reference a row was made for, by the update or one before it, and the target of a link removed from a
    relationship deleted since
  - `ways` - per write as it arrived that was rewritten taking less from the oplog than the batch could, the
    name of the way it was rewritten (see the `ways` option below), or nil when the batch was rewritten as a
    whole

  A value an update sends back unchanged is taken out before anything else, so it's neither cast nor
  checked, and nothing is filled for it (see `Hologram.WriteBatch.Translation.Unchanged`). A fill some
  other field of the row calls for still reads it where the row at rest doesn't have the field any
  more, as a merge of two fields reads the one left as it was. The `unchanged` of an earlier
  translation of the batch can be given, and is taken out as it is then, since the rows may have
  changed.

  An update's value of a field deleted since fills nothing in its row when the oplog has a newer edit of
  the field and the acting user may read the row (see `Hologram.WriteBatch.Translation.Fill`). One that
  goes to the row it lives in now still goes there, as its merge there decides. A nil to be filled from
  such a value is filled from what the field held when it was deleted, and is left out when that isn't
  known. A write that takes nothing else from the oplog is still weighed against the newer edits: the other
  fills of the batch read what is made from an outdated value then, but it doesn't land. A row made for the
  update has nil in its place.

  A field an update is filled for that still holds what the migration gave it, by the oplog, is filled from
  what the deleted fields the batch doesn't give held when they were deleted, so an update of one field of a
  merge keeps the others. One that only nils are filled of is filled then too when the update sends
  another value the fill reads. That takes the oplog to say of each value the batch has for the fill that no
  newer edit replaced it. The settled fields of an earlier translation of the batch, by the
  index of the update as it arrived, can be given as the `as_filled` option, and count as such whatever
  changed since. With nil in their place, no field settles, and an update is filled as if it held no such
  value.

  With the `logs_elsewhere?` option set to false, no fill reads a deleted field of another row from the
  oplog, unless it settles the field it fills.

  With the `isolates?` option set to false, all the writes take the same from the oplog. Otherwise a write
  that can't do with what it says takes less alone, and the whole batch does only when that isn't enough.

  The `ways` option has such writes take less from the start, by the index of the write as it arrived, each
  given the name of a way, which says what the write goes without:

  - `"settling"` - settling its fields
  - `"other_rows"` - what the oplog says of deleted fields of other rows, unless it settles the field filled
  - `"other_rows_and_settling"` - both
  - `"log"` - all the oplog says
  - `"copies"` - what the other writes of the batch have from the oplog, and all it says itself, but for what it
    says of the write's own row when an update of the batch sets a field deleted since

  A write given a way the batch doesn't have starts at the first one that goes without as much. A name that
  is none of these is ignored, and so is an index no write has. With `isolates?` set to false, all are, and
  so they are when the batch has to be rewritten as a whole after all.

  A write left with nothing to write is dropped, and so is a delete or a cancel of a type deleted
  since, or a revocation of a role deleted since. Any other write of a deleted type, or grant of a
  deleted role, answers `{:rejected, index, reason}`, the index the write's call started at in the
  batch as it arrived, and so does a write whose value of an attribute retyped since can't be cast
  to the type, or that moves a counter no longer an integer, with its violations as the reason,
  under the field's name as the write spelled it.

  A to-one widened to a to-many since is set through a link: a create or an update setting it
  becomes the write and the link, at the same index, or the link alone when an update carried
  nothing else. The link is part of the write's call, so a create's is judged by its create rule, as
  the reference was, but one a fill gave the create is a call of its own. An update that says which
  target the reference had before also becomes the removal of the link to that target, unless it's the
  one it sets, and setting the reference to nil becomes the removal alone, or nothing when it was nil
  before. A nil of an update that doesn't say what the reference was is left out, as a to-many holds no
  nil.

  A member added since, or made required since, is filled the way the rows at rest were (see
  `Hologram.WriteBatch.Translation.Fill`): a create not carrying it, and a create or an update setting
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

  An update's value of a member deleted since goes to the row it lives in now, when what old clients get
  for the member is a path through to-ones and the steps, or the ones before them, moved the value there
  unchanged (see `Hologram.WriteBatch.Translation.Moved`). It becomes an update of that row, right before
  the write and at its index, with the write's stamp and the revision the value is based on, and is
  checked and merged like any other write of the row. Its row is the one the reference names once the
  batch's writes so far are made. The value is left out when there is none, the acting user may not read
  it, or the reference was changed after the write. So it is when `most_common` moved the values there and
  the oplog has a row that stopped pointing at that one after the write and before the move, as the value
  there is newer than the write then.

  With such a reference nil at rest, and set by no write of the batch, an update carrying a value of
  it that isn't nil makes the row instead, as a create would, and sets the reference to it. Any other value
  of the row that can't be read is nil.

  A target missing a member the running model requires isn't made, and neither is one of a row the batch
  itself deletes: the write lands without the reference, and what would have gone to the target is left
  out, unless the reference is required. A create whose target can't be whole answers
  `{:rejected, index, :backfill_failed}` then, and one the batch deletes has its target made.

  The links of a create's call come right after it, before the rows made for it, but one to a row made
  after the create is a call of its own, once that row is there.

  The row naming the other comes after it. When each names the other, one whose reference is optional
  is created without it, which an update right after the creates sets.

  When a fill has a write name a row the batch creates only later, that create moves ahead of it, with
  those of the rows it names itself, and theirs, and the role grants sent before it that name no row
  still to be created. Its links go along, with the creates of the rows they name, but a link to a row that
  needs the created one first, or that an earlier write deletes, stays behind as a call of its own. Every
  other write keeps its place. When creates await each other, none of them only for links, one whose
  reference is optional is made without it, which a later write of the batch sets, or else an update
  added once both rows are there. When every such reference is required, the batch answers
  `{:rejected, index, :backfill_failed}`.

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

  A field of another row deleted since is read as the oplog says the row held it when it was deleted, unless
  it was server-only then. So is one the batch sets to a value a newer edit had replaced. When the oplog
  can't tell what the row held, or the batch gave the field a value that can't be known before, a create, or
  a nil to be filled, is filled from the replaced value, and any other fill from what the batch sent back
  unchanged, or it can't read its source. A value no cast took is such a value only when no newer edit is
  known to have replaced it, and is passed over otherwise. When a write would refuse the batch, a nil
  in it that had to be filled would stay one, or a value of it would break a rule its field checks on the value
  alone, even with no field of it settled, none of its fills reads such a field from the oplog, unless it
  settles the field it fills, even where the oplog can tell. The other writes still read theirs, and only when
  the batch would be refused so, or too many of its writes wait on each other, does none of its fills. A value
  refused only when the batch is applied, like one another row has of a unique field, isn't known here:
  `Hologram.WriteBatch` has the batch rewritten again then.

  A to-one of the write is read through by the reference the write carries, in the type the to-one
  pointed at then, whatever became of the relationship since. A write whose fill can't read its source,
  like a row gone since, or whose fill raises, lands without the value, except a create of a member that
  was required when it was added or made required and still is, that a write may still set and that no
  later fill gives a value, which answers `{:rejected, index, :backfill_failed}`.

  A field a fill was tried for and couldn't give the write, or that holds a value no cast took, is
  one the later fills of the write can't read either, whatever an update's row holds of it at rest,
  until a later step gives the field a value or deletes it.

  The rewritten batch keeps the batch's own data model digest. Anything malformed left in it is
  passed through as it is, for the parse to refuse. What the rewriting takes out or drops is not
  parsed, and a `same_call` marker is judged by the rewritten batch: one after a dropped write is
  taken off, and so is one on a link of a create that can't follow it.

  The steps of the history before the batch's point are asked for only when they can matter, and so is
  what `Hologram.Migration.History.points_since/1` answers for the point.
  """
  @spec translate(
          map,
          list(History.step()),
          Entity.id() | nil,
          %{String.t() => list(String.t())} | nil,
          (-> list(History.step())),
          (-> :current
              | :unknown
              | {:ok, %{earlier: list(String.t()), points: list(History.point())}}),
          as_filled: %{String.t() => list(String.t())} | nil,
          isolates?: boolean,
          logs_elsewhere?: boolean,
          ways: %{String.t() => String.t()}
        ) ::
          {:ok, map, info}
          | {:rejected, non_neg_integer,
             :backfill_failed | :deleted_entity_type | :deleted_role | %{atom => list}}
  def translate(
        raw,
        steps,
        actor_id,
        unchanged \\ nil,
        earlier_steps \\ fn -> [] end,
        points \\ fn -> :unknown end,
        opts \\ []
      ) do
    valid_opts =
      Keyword.validate!(opts, as_filled: %{}, isolates?: true, logs_elsewhere?: true, ways: %{})

    case Map.get(raw, "writes") do
      sent when is_list(sent) ->
        unchanged = unchanged || Unchanged.find(raw, actor_id)
        entries = take_unchanged(sent, unchanged)
        call_starts = call_starts(entries)

        logs_elsewhere? =
          valid_opts[:logs_elsewhere?] and fills_from_deleted?(entries, steps)

        sets_deleted? = sets_deleted?(entries, steps)

        log = if(sets_deleted? or logs_elsewhere?, do: past_log(raw, steps, points))

        walked = %{
          actor_id: actor_id,
          as_filled: valid_opts[:as_filled],
          batch_id: raw["batch_id"],
          broken: MapSet.new(),
          chunk: nil,
          chunk_start: nil,
          chunk_typed: MapSet.new(),
          copies?: true,
          current: current_model(steps),
          edits_log: edits_log(log, sets_deleted?),
          filled: %{},
          given_places: %{},
          gone?: false,
          held_back: %{},
          hidden: %{},
          holds: %{},
          later: steps,
          left_out: %{},
          log: log,
          logged: %{},
          logs_elsewhere?: logs_elsewhere?,
          made: MapSet.new(),
          moves: moves(entries, steps, earlier_steps),
          originals: List.to_tuple(entries),
          outdated: %{},
          placed: nil,
          read: %{},
          refused: nil,
          relocated: MapSet.new(),
          renamed: %{},
          sets_deleted?: sets_deleted?,
          settled: %{},
          step: -1,
          superseded: %{},
          taken_read: %{},
          uncast: %{},
          unchanged: unchanged,
          unfillable: %{},
          unfilled: %{},
          unsure: MapSet.new(),
          untranslated_values: %{},
          unsettled: %{},
          unwritten: %{},
          ways: %{},
          widened: MapSet.new(),
          writes: Enum.with_index(entries)
        }

        walked = walk(walked, steps, call_starts, valid_opts)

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
           late_edits: [],
           leads: %{},
           logged: %{},
           logs_elsewhere?: false,
           made: %{},
           made_for: %{},
           moved: %{},
           names: %{},
           next_ways: %{},
           positions: [],
           settled: %{},
           superseded: %{},
           unchanged: %{},
           untranslated_values: %{},
           unwritten: %{},
           ways: nil
         }}
    end
  end

  # Only an update's value is moved.
  defp moves(entries, steps, earlier_steps) do
    if Enum.any?(entries, &match?(%{"op" => "update"}, &1)),
      do: Moved.find(steps, earlier_steps),
      else: Moved.none()
  end

  # What the oplog says can leave a write without a value the batch is refused without, or a nil in place of
  # one, and so can a value that settles a field. A value made from another row's field in it can also break a
  # rule its field checks on the value alone, as no deploy checked it there. The write is rewritten the next way
  # in each case, and the others as they were. When the batch is refused all the same, or too many of its writes
  # wait on each other, it's rewritten the next way as a whole, and the last one's answer stands. The first way
  # was tried by then, or a write was given a further one, which it only is once the first was tried.
  defp walk(start, steps, call_starts, opts) do
    ways = ways_to_walk(start)
    whole_ways = Enum.filter(ways, & &1.copies?)

    if opts[:isolates?] and length(ways) > 1 do
      places = places(start, ways, opts[:ways])

      walk_isolated(
        %{start | given_places: places},
        {ways, places},
        steps,
        call_starts,
        2 * length(ways)
      ) || walk_whole(tl(whole_ways), steps, call_starts)
    else
      walk_whole(whole_ways, steps, call_starts)
    end
  end

  defp walk_whole(ways, steps, call_starts) do
    Enum.reduce_while(ways, nil, fn way, _unsure ->
      walked = walk_steps(way, steps, call_starts)

      if MapSet.size(walked.unsure) > 0 or walked.refused != nil,
        do: {:cont, walked},
        else: {:halt, walked}
    end)
  end

  # Nil when the batch can't be rewritten so. A write can have to go down only once another one did, so the
  # walks are bounded by the ways, or a batch could ask for as many as it has writes.
  defp walk_isolated(_start, _placed, _steps, _call_starts, 0), do: nil

  defp walk_isolated(start, {ways, places} = placed, steps, call_starts, left) do
    taken = Map.new(places, fn {index, place} -> {index, Enum.at(ways, place)} end)
    walked = walk_steps(%{start | placed: placed, ways: taken}, steps, call_starts)
    {moving, lacking} = to_move(walked)

    moved =
      moving
      |> Enum.reject(&stays_without_copies?(walked, &1, lacking))
      |> then(&next_places(walked, &1, lacking))

    cond do
      # A write of a deleted type or role refuses the batch whatever is taken from the oplog.
      walked.gone? ->
        nil

      moved != %{} ->
        walk_isolated(start, {ways, Map.merge(places, moved)}, steps, call_starts, left - 1)

      walked.refused == nil ->
        walked

      true ->
        nil
    end
  end

  # How far down the ways each write given one starts, by its index in the batch as it arrived, but for those
  # that start with the first one anyway.
  defp places(start, ways, given_ways) do
    for index <- arrived_indexes(start),
        {:ok, name} <- [Map.fetch(given_ways, Integer.to_string(index))],
        {:ok, without} <- [Map.fetch(@ways_go_without, name)],
        place = Enum.find_index(ways, &(without -- goes_without(&1) == [])),
        place > 0,
        into: %{},
        do: {index, place}
  end

  # The next place of each of the given writes that has one. The way without copies is passed over by a write
  # that sets nothing from the oplog, as it would be rewritten the same, and by a lacking one (see `to_move/1`),
  # as it can only lack more there. One that passed over it isn't taken back to it, as writes only go down.
  defp next_places(%{placed: {ways, places}} = walked, indexes, lacking \\ []) do
    logged =
      walked.writes
      |> Enum.filter(&sets_logged?(walked, &1))
      |> MapSet.new(fn {_entry, key} -> arrival(key) end)

    for index <- indexes,
        place = Map.get(places, index, 0),
        next = place_after(ways, place, index in logged and index not in lacking),
        next < length(ways),
        into: %{},
        do: {index, next}
  end

  defp place_after(ways, place, copies?) do
    case Enum.at(ways, place + 1) do
      %{copies?: false} when not copies? -> place + 2
      _way -> place + 1
    end
  end

  # What comes after that way is only for a write that can't be rewritten with what the oplog says. One given it
  # was refused as the batch was applied, or landed so before, and a lacking one can be. One refused on it as the
  # batch is applied goes further all the same (see `next_ways/1`).
  defp stays_without_copies?(%{placed: {ways, places}} = walked, index, lacking) do
    place = Map.get(places, index, 0)

    not Enum.at(ways, place).copies? and
      (walked.given_places[index] == place or index in lacking)
  end

  # The writes, by their index in the batch as it arrived, that what the oplog says can be wrong for: all those
  # a fill couldn't give a required field and not only the one the batch is refused for, so that they're
  # rewritten the next way together. Comes with the lacking ones: those of them that can be saved as they are,
  # with a value left out or filled by a later step.
  defp to_move(%{refused: refused} = walked) do
    unfillable = for {_entry, key} <- walked.writes, unfillable?(walked, key), do: arrival(key)
    refused = if refused, do: [elem(refused, 0)], else: []
    stopped = MapSet.union(walked.broken, MapSet.new(unfillable ++ refused))

    lacking = MapSet.difference(walked.unsure, stopped)

    {MapSet.union(walked.unsure, stopped), MapSet.to_list(lacking)}
  end

  # What the write with the given key takes from the oplog, one made or moved for another the same as that one.
  # The batch's own way is that of every write that wasn't moved to another.
  defp way(walked, key), do: Map.get(walked.ways, arrival(key), walked)

  defp logs_elsewhere?(%{log: log, logs_elsewhere?: logs_elsewhere?}),
    do: log != nil and logs_elsewhere?

  # Settling fields, then without settling any, then both again with the fills that don't settle not reading
  # what other rows' deleted fields held, when an update sets a deleted field to ask the oplog about, and then
  # without the oplog. Each write goes down them on its own first (see `walk_isolated/5`), and the whole batch
  # does only when that gives no batch or it's to be rewritten as a whole. A way is told by what it goes without
  # and not by its place (see `way_name/1`), as a batch doesn't have them all.
  #
  # What another write of the batch has from the oplog is read from the batch, so a write gets it on each of
  # these. The way without such copies comes last, or before the one without the oplog when an update sets a
  # deleted field, as only the oplog tells what a nil can be filled from once a newer edit replaced that. A batch
  # rewritten as a whole doesn't go it. The way without the oplog still leaves out what such an edit replaced (see
  # `put_held_back/5`).
  defp ways_to_walk(%{log: nil} = start), do: [start]

  defp ways_to_walk(start) do
    ways =
      for logs_elsewhere? <- Enum.uniq([start.logs_elsewhere?, false]),
          logs_elsewhere? or start.sets_deleted?,
          as_filled <- Enum.uniq([start.as_filled, nil]),
          do: %{start | as_filled: as_filled, logs_elsewhere?: logs_elsewhere?}

    without_log = %{start | as_filled: nil, log: nil, logs_elsewhere?: false}

    last =
      if start.sets_deleted?,
        do: [%{List.last(ways) | copies?: false}, without_log],
        else: [without_log, %{without_log | copies?: false}]

    Enum.concat(ways, last)
  end

  # Nil for the way that goes without nothing.
  defp way_name(%{copies?: false}), do: "copies"

  defp way_name(%{log: nil}), do: "log"

  defp way_name(%{as_filled: nil, logs_elsewhere?: false}), do: "other_rows_and_settling"

  defp way_name(%{logs_elsewhere?: false}), do: "other_rows"

  defp way_name(%{as_filled: nil}), do: "settling"

  defp way_name(_way), do: nil

  defp goes_without(way), do: Map.get(@ways_go_without, way_name(way), [])

  defp walk_steps(start, steps, call_starts) do
    steps
    |> Enum.reduce(make_rows_before(start, steps), fn step, acc ->
      step(step, enter_chunk(%{acc | later: tl(acc.later), step: acc.step + 1}, step))
    end)
    |> take_withheld_fills()
    |> leave_out_withheld(steps)
    |> take_held_back()
    |> drop_partial_rows()
    |> leave_out_unheld()
    |> judge_values()
    |> judge_nils()
    |> put_refused()
    |> order_writes(call_starts)
  end

  # What tells the way without the oplog of the newer edits (see `put_held_back/5`).
  defp edits_log(log, true), do: log

  defp edits_log(_log, false), do: nil

  defp past_log(raw, steps, points) do
    case points.() do
      {:ok, found} ->
        Past.log(found, steps, %{
          copy: raw["copy"],
          replica_id: raw["replica_id"],
          seq: raw["seq"]
        })

      _unknown ->
        nil
    end
  end

  # The types are renamed on the way, so the steps alone say whether a create or an update can be filled from
  # a field of another row a step deletes, not the types the batch writes.
  defp fills_from_deleted?(entries, steps) do
    Enum.any?(entries, &match?(%{"op" => op} when op in ["create", "update"], &1)) and
      steps
      |> Stream.iterate(&tl/1)
      |> Stream.take_while(&(&1 != []))
      |> Enum.any?(&Fill.reads_deleted_elsewhere?/1)
  end

  # Whether an update sets a field a later step deletes. The oplog is asked for these, and for the ones of
  # other rows `fills_from_deleted?/2` tells of. The two are told apart so that a batch rewritten without the
  # latter is rewritten the same whether that's the first way tried or not, as it is for a resend.
  defp sets_deleted?(_entries, []), do: false

  defp sets_deleted?(entries, [{_op, point_model, _post, _chunk} | _later] = steps) do
    types = types_by_label(point_model)

    set =
      for %{"op" => "update", "new_data" => %{} = new_data} = entry <- entries,
          {:ok, entity_type} <- [Map.fetch(types, type_label(entry))],
          {field, _value} <- new_data,
          uniq: true,
          do: {entity_type, field}

    Enum.any?(set, fn {type, field} -> Past.deleted?(steps, type, field) end)
  end

  # The update without its value of the given field.
  defp take_value(entry, field) do
    entry
    |> drop_old_data(field)
    |> drop_revision(field)
    |> Map.update!("new_data", &Map.delete(&1, field))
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
        %{"op" => "update", "new_data" => %{} = new_data} ->
          take_unchanged(entry, new_data, names)

        _not_an_update ->
          entry
      end
    end)
  end

  defp take_unchanged(entry, new_data, names) do
    values = Map.take(new_data, names)

    if values == %{} do
      entry
    else
      values
      |> Map.keys()
      |> Enum.reduce(entry, &take_value(&2, &1))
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

  defp enter_chunk(walked, {_op, pre_model, _post_model, chunk_model}) do
    %{walked | chunk: chunk_model, chunk_start: pre_model, chunk_typed: MapSet.new()}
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

  # The index in the batch as it arrived of the write with the given key, for one that came of another
  # that of the other.
  defp arrival({kind, source, _name, _which}) when kind in [:made, :moved], do: arrival(source)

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
      late_edits: late_edits(walked),
      leads: leads,
      logged: logged_fields(walked),
      logs_elsewhere?: any_logs_elsewhere?(walked),
      made: made_names(walked),
      made_for: made_for(walked),
      moved: moved_names(walked),
      names: names,
      next_ways: next_ways(walked),
      positions: Enum.map(walked.writes, fn {_entry, index} -> arrival(index) end),
      settled: settled_fields(walked),
      superseded: walked.superseded,
      unchanged: walked.unchanged,
      untranslated_values: walked.untranslated_values,
      unwritten: walked.unwritten,
      ways: taken_ways(walked)
    }
  end

  defp any_logs_elsewhere?(walked) do
    walked
    |> arrived_indexes()
    |> Enum.any?(&logs_elsewhere?(way(walked, &1)))
  end

  defp arrived_indexes(walked), do: 0..(tuple_size(walked.originals) - 1)//1

  defp taken_ways(%{placed: nil}), do: nil

  defp taken_ways(%{placed: {ways, places}}) do
    Map.new(places, fn {index, place} ->
      {Integer.to_string(index), way_name(Enum.at(ways, place))}
    end)
  end

  # A batch rewritten as a whole that sets no deleted field goes without the oplog once no other row's deleted
  # field is read, so only one that sets some has a way left then.
  defp next_ways(%{log: log, placed: nil, sets_deleted?: true} = walked) when log != nil do
    walked
    |> arrived_indexes()
    |> Map.new(&{Integer.to_string(&1), "log"})
  end

  defp next_ways(%{placed: nil}), do: %{}

  defp next_ways(%{placed: {ways, _places}} = walked) do
    for {index, place} <- next_places(walked, arrived_indexes(walked)),
        next = Enum.at(ways, place),
        into: %{},
        do: {Integer.to_string(index), way_name(next)}
  end

  defp settled_fields(walked) do
    for {{%{"op" => "update", "new_data" => %{} = new_data}, key}, place} <-
          Enum.with_index(walked.writes),
        fields =
          for(
            {field, revision, _landing} <- settled(walked, key, new_data),
            do: {field, revision}
          ),
        fields != [],
        into: %{},
        do: {Integer.to_string(place), Map.new(fields)}
  end

  defp logged_fields(walked) do
    for {write, place} <- Enum.with_index(walked.writes),
        fields = logged_fields(walked, write),
        fields != [],
        into: %{},
        do: {Integer.to_string(place), fields}
  end

  # A write split in two has what's known of its fields under one key.
  defp logged_fields(walked, {entry, key}) do
    logged = Map.get(walked.logged, key, [])
    settled = Map.get(walked.settled, key, %{})

    for {member, name} <- set_members(entry),
        member in logged or is_map_key(settled, member),
        do: name
  end

  # A settled field counts as one from the oplog, even with the value it would have without it, as the batch can be
  # refused for settling it, and the write then has to go the way that doesn't.
  defp logged_or_settled(%{logged: logged, settled: settled}) do
    Enum.reduce(settled, logged, fn {key, fields}, acc ->
      fields = MapSet.new(fields, &elem(&1, 0))

      Map.update(acc, key, fields, &MapSet.union(&1, fields))
    end)
  end

  # The given fields of the rows of a batch, each with the label of its type. They're collected once a step, as
  # going through the rows for each fill would take the square of the batch's size.
  defp logged_types(_batch_rows, logged) when logged == %{}, do: MapSet.new()

  defp logged_types(batch_rows, logged) do
    for {{label, _id}, lives} <- batch_rows,
        %{changes: changes} <- lives,
        {_entry, key, _unreadable} <- changes,
        field <- Map.get(logged, key, []),
        into: MapSet.new(),
        do: {label, field}
  end

  defp sets_logged?(walked, write), do: logged_fields(walked, write) != []

  # What the write sets, as the walk keeps what it knows of each and by its name. The removal of a link sets
  # nothing.
  defp set_members(%{"op" => "add_relationship", "relationship" => name}),
    do: [{{:links, name}, name}]

  defp set_members(%{"new_data" => %{} = new_data}),
    do: for({field, _value} <- new_data, do: {field, field})

  defp set_members(_entry), do: []

  defp late_edits(walked) do
    for {%{"op" => "update", "new_data" => %{} = new_data} = entry, key} <- walked.writes,
        {field, _revision, landing} <- settled(walked, key, new_data),
        do:
          Map.merge(landing, %{
            "entity_type" => type_label(entry),
            "field" => field,
            "id" => entry["entity_id"]
          })
  end

  # The settled fields the write with the given key and data still sets.
  defp settled(walked, key, new_data) do
    for {field, {revision, landing}} <- Map.get(walked.settled, key, %{}),
        is_integer(revision) and is_map_key(new_data, field),
        do: {field, revision, landing}
  end

  defp made_names(walked) do
    for {{entry, key}, place} when is_tuple(key) <- Enum.with_index(walked.writes),
        into: %{},
        do: {place, made_names(walked, entry, key)}
  end

  # Only an update whose reference was nil at rest makes a row (see `make_updated_rows/4`). One of a row the
  # batch makes has none at rest.
  defp made_for(walked) do
    writes = Enum.with_index(walked.writes)

    made =
      for {{%{"op" => "create"}, {:made, _source, _name, _nth}}, _place} = write <- writes,
          do: write

    if made == [], do: %{}, else: made_for(walked, writes, made)
  end

  defp made_for(walked, writes, made) do
    made_ids = for {{%{"entity_id" => id}, _key}, _place} <- made, into: MapSet.new(), do: id

    created =
      for {{%{"op" => "create"} = entry, _key}, _place} <- writes,
          into: MapSet.new(),
          do: row(entry)

    updates =
      writes
      |> Enum.filter(fn {{entry, _key}, _place} ->
        match?(%{"op" => "update"}, entry) and row(entry) not in created
      end)
      |> Enum.group_by(fn {{_entry, key}, _place} -> key end)

    ids = for {{%{"entity_id" => id}, key}, _place} <- made, into: %{}, do: {key, id}

    for {{entry, key}, place} <- made,
        {update_place, field} <- [setting_update(updates, ids, key, entry["entity_id"])],
        into: %{},
        do:
          {place,
           %{field: field, place: update_place, sent: sent_fields(walked, {entry, key}, made_ids)}}
  end

  # The row can hold what other writes of the batch sent too (see `put_shared/4`).
  defp sent_fields(walked, {%{"new_data" => new_data}, key}, made_ids) do
    held =
      for {field, names} <- Map.get(walked.holds, key, %{}),
          is_map_key(new_data, field),
          Enum.any?(names),
          into: %{},
          do: {field, last_sent(names, key)}

    for {field, value} <- new_data, value in made_ids, into: held, do: {field, arrival(key)}
  end

  defp last_sent(names, key) do
    names
    |> Enum.map(fn
      {index, _name} -> index
      _name -> arrival(key)
    end)
    |> Enum.max()
  end

  # The place of the update the row with the given key and id was made for, with the field it names the row
  # by, or nil when there is none. The updates are given by their keys, and so are the ids of the rows made.
  defp setting_update(updates, ids, {:made, source, _name, _nth}, id) do
    named =
      for {{%{"new_data" => %{} = new_data}, _key}, place} <- Map.get(updates, source, []),
          {field, ^id} <- new_data,
          do: {place, field}

    case {named, ids} do
      {[found | _others], _ids} -> found
      {[], %{^source => source_id}} -> setting_update(updates, ids, source, source_id)
      _none -> nil
    end
  end

  # A link of a row a value moved to is named by the reference field the value was sent under.
  defp made_names(walked, %{"op" => op, "relationship" => name}, key) when op in @edge_ops do
    for [sent] <- [made_from(walked, key, {:links, name})], into: %{}, do: {name, sent}
  end

  # A reference is refused under its relationship's name, and a write spells both alike. A field of that
  # name comes first.
  defp made_names(walked, entry, key) do
    fields =
      for {field, _value} <- entry["new_data"],
          [sent] <- [made_from(walked, key, field)],
          into: %{},
          do: {field, sent}

    for {field, sent} <- fields,
        name = relationship_name(field),
        name != field and not is_map_key(entry["new_data"], name),
        into: fields,
        do: {name, relationship_name(sent)}
  end

  defp moved_names(walked) do
    for {{entry, {:moved, _source, _label, _id} = key}, place} <- Enum.with_index(walked.writes),
        into: %{} do
      names =
        for {name, field} <- moved_fields(entry), into: %{} do
          sources = made_from(walked, key, field)

          {name, Enum.sort(sources)}
        end

      {Integer.to_string(place), names}
    end
  end

  defp moved_fields(%{"op" => op, "relationship" => name}) when op in @edge_ops,
    do: [{name, {:links, name}}]

  defp moved_fields(%{"new_data" => new_data}),
    do: Enum.map(new_data, fn {field, _value} -> {field, field} end)

  defp relationship_name(field), do: String.replace_suffix(field, "_id", "")

  # The names of the write's fields the given field of a row made for it, or of the row a value of it
  # moved to, was made from.
  defp made_from(walked, key, field) do
    walked.holds
    |> Map.get(key, %{})
    |> Map.get(field, [])
    |> Enum.filter(&is_binary/1)
  end

  # A create whose reference is set by an update has its fields in both, at one index.
  defp filled_fields(walked) do
    for {%{"new_data" => %{} = new_data}, index} when is_integer(index) <- walked.writes,
        fields = filled_names(walked, index, new_data),
        fields != [],
        reduce: %{} do
      acc -> Map.update(acc, Integer.to_string(index), fields, &Enum.sort(fields ++ &1))
    end
  end

  defp filled_names(walked, index, new_data) do
    new_data
    |> Map.keys()
    |> Enum.filter(&filled?(walked, index, &1))
  end

  # Only a write a fill gave a field to needs them.
  defp held_fields(walked) do
    links = linked_holds(walked)

    for {%{"new_data" => %{} = new_data} = entry, index} when is_integer(index) <- walked.writes,
        is_map_key(walked.holds, index),
        reduce: %{} do
      acc ->
        linked = Map.get(links, index, MapSet.new())

        held =
          Map.new(new_data, fn {field, _value} ->
            names =
              walked
              |> holds_of(index, type_label(entry), field)
              |> MapSet.difference(linked)
              |> Enum.filter(&is_binary/1)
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
  # from. A write that came of another sent nothing of its own.
  defp holds_of(walked, index, label, field) do
    made_from =
      walked.holds
      |> Map.get(index, %{})
      |> Map.get(field, MapSet.new())

    if is_tuple(index) or filled?(walked, index, field),
      do: made_from,
      else: MapSet.put(made_from, spelled(walked, label, field_name(field)))
  end

  defp field_name({:links, name}), do: name

  defp field_name(field), do: field

  defp step({%{op: :rename_attribute} = op, _pre_model, _post_model, _chunk_model}, walked) do
    label = Codec.encode_enum_value(op.entity_type)
    from = Atom.to_string(op.from)
    to = Atom.to_string(op.to)

    walked
    |> move_field(label, from, to)
    |> update_writes(label, &rename_field(&1, from, to))
    |> put_renamed(label, from, to)
  end

  # A to-one is set through its reference field, a to-many through edge entries naming it.
  defp step({%{op: :rename_relationship} = op, pre_model, _post_model, _chunk_model}, walked) do
    label = Codec.encode_enum_value(op.entity_type)
    from = Atom.to_string(op.from)
    to = Atom.to_string(op.to)

    if to_many?(pre_model, op.entity_type, op.from) do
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
  defp step({%{op: :rename_entity_type} = op, _pre_model, _post_model, _chunk_model}, walked) do
    from = Codec.encode_enum_value(op.from)
    to = Codec.encode_enum_value(op.to)

    walked
    |> update_writes(from, &Map.put(&1, "entity_type", to))
    |> move_renamed(from, to)
    |> update_writes(
      @grant_label,
      &relabel_grant(&1, "entity_type", from, to, fn _grant -> true end)
    )
  end

  # A value is spelled by its label, which only a write's values carry. One spelled as the new label
  # before the rename is a deleted value, which the write can't save as the renamed one.
  defp step({%{op: :rename_enum_value} = op, pre_model, _post_model, _chunk_model}, walked) do
    attribute = Atom.to_string(op.attribute)
    from = Codec.encode_enum_value(op.from)
    to = Codec.encode_enum_value(op.to)
    label = Codec.encode_enum_value(op.entity_type)

    {_name, :enum, opts} =
      List.keyfind!(pre_model.entity_types[op.entity_type].attributes, op.attribute, 0)

    walked
    |> refuse_deleted_value(label, attribute, to, opts[:values])
    |> update_writes(label, fn entry ->
      Enum.reduce(["new_data", :unchanged], entry, &relabel_value(&2, &1, attribute, {from, to}))
    end)
  end

  # A role of one type shares its label with the same name on any other, so only the grants scoped
  # to that type are its own. A global role's label is its module, which nothing else holds.
  defp step(
         {%{op: :rename_role, entity_type: entity_type} = op, _pre_model, _post_model,
          _chunk_model},
         walked
       ) do
    scope = Codec.encode_enum_value(entity_type)
    from = Codec.encode_enum_value(op.from)
    to = Codec.encode_enum_value(op.to)

    update_writes(
      walked,
      @grant_label,
      &relabel_grant(&1, "role", from, to, fn grant -> grant["entity_type"] == scope end)
    )
  end

  defp step({%{op: :rename_role} = op, _pre_model, _post_model, _chunk_model}, walked) do
    from = Codec.encode_enum_value(op.from)
    to = Codec.encode_enum_value(op.to)

    update_writes(
      walked,
      @grant_label,
      &relabel_grant(&1, "role", from, to, fn _grant -> true end)
    )
  end

  # A field gone leaves every write of its type, and what a write set it to goes with the answer.
  # So does what the write called it: a field of the same name added later is another field.
  defp step({%{op: :delete_attribute} = op, _pre_model, post_model, _chunk_model}, walked) do
    label = Codec.encode_enum_value(op.entity_type)
    field = Atom.to_string(op.name)

    walked
    |> move_values(label, field, post_model)
    |> update_walked(label, &take_field(&1, &2, label, field))
    |> forget_renamed(label, [field])
  end

  defp step({%{op: :delete_relationship} = op, pre_model, post_model, _chunk_model}, walked) do
    label = Codec.encode_enum_value(op.entity_type)
    name = Atom.to_string(op.name)

    if to_many?(pre_model, op.entity_type, op.name) do
      walked
      |> take_edges(label, name)
      |> forget_renamed(label, [name])
    else
      field = "#{name}_id"

      walked
      |> move_values(label, field, post_model)
      |> update_walked(label, &take_reference(&1, &2, label, field))
      |> forget_renamed(label, [name, field])
    end
  end

  # A row of a type gone is gone with it, and so are the grants scoped to the type, whose roles went
  # with it. A type of the same name created later is another type.
  defp step({%{op: :delete_entity_type} = op, _pre_model, _post_model, _chunk_model}, walked) do
    label = Codec.encode_enum_value(op.entity_type)

    walked
    |> Map.update!(:renamed, &Map.delete(&1, label))
    |> remove_writes(fn entry ->
      cond do
        type_label(entry) == label -> :deleted_entity_type
        grant_data(entry)["entity_type"] == label -> :deleted_role
        true -> nil
      end
    end)
  end

  defp step(
         {%{op: :delete_role, entity_type: entity_type} = op, _pre_model, _post_model,
          _chunk_model},
         walked
       ) do
    scope = Codec.encode_enum_value(entity_type)
    role = Codec.encode_enum_value(op.name)

    remove_writes(walked, fn entry ->
      grant = grant_data(entry)

      if grant["entity_type"] == scope and grant["role"] == role, do: :deleted_role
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
  defp step({%{op: :update_attribute} = op, pre_model, post_model, chunk_model} = step, walked) do
    {from_type, from_opts} = attribute_member(pre_model, op.entity_type, op.name)
    {op_type, _op_opts} = attribute_member(post_model, op.entity_type, op.name)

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
         {%{op: :update_relationship} = op, pre_model, post_model, _chunk_model} = step,
         walked
       ) do
    if to_many?(post_model, op.entity_type, op.name) and
         not to_many?(pre_model, op.entity_type, op.name) do
      label = Codec.encode_enum_value(op.entity_type)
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
         %{"new_data" => %{} = new_data} <- entry,
         {:ok, entity_type} <- Map.fetch(types, type_label(entry)) do
      withheld =
        Enum.filter(fields, fn field ->
          Map.has_key?(new_data, field) and Fill.withheld?(walked.current, entity_type, field)
        end)

      walked =
        Enum.reduce(withheld, walked, fn field, acc ->
          forget_field(acc, index, field)
        end)

      {{Map.put(entry, "new_data", Map.drop(new_data, withheld)), index}, walked}
    else
      _not_filled -> {write, walked}
    end
  end

  # What went as a fill had read it is left out after all when no field filled from it is left, in the
  # write or in one that came of it.
  defp leave_out_unheld(walked) do
    keys = for {_entry, key} when is_tuple(key) <- walked.writes, do: key
    keys_by_index = Enum.group_by(keys, &arrival/1)

    # What a row made for an earlier write holds of a later one (see `put_shared/4`).
    shared =
      for {_entry, key} <- walked.writes,
          {_field, names} <- Map.get(walked.holds, key, %{}),
          {_index, _name} = name <- names,
          into: MapSet.new(),
          do: name

    Enum.reduce(walked.taken_read, walked, fn {index, values}, acc ->
      held =
        [index | Map.get(keys_by_index, index, [])]
        |> Enum.flat_map(&Map.values(Map.get(acc.holds, &1, %{})))
        |> Enum.reduce(MapSet.new(), &MapSet.union/2)

      put_untranslated_values(
        acc,
        index,
        Map.reject(values, fn {name, _value} -> name in held or {index, name} in shared end)
      )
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

  # The field a value moved to is one its client never knew of.
  defp leave_out_withheld(
         {%{"new_data" => %{} = new_data} = entry, {:moved, _source, _label, _id}} = write,
         walked,
         models
       ) do
    label = type_label(entry)

    case Map.fetch(models.current_types, label) do
      {:ok, entity_type} ->
        new_data
        |> Map.keys()
        |> Enum.filter(&Fill.withheld?(models.current, entity_type, &1))
        |> Enum.reduce({write, walked}, fn field, {write, acc} ->
          take_reference(write, acc, label, field)
        end)

      :error ->
        {write, walked}
    end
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
    ["attribute_ops", "base_revisions", "new_data"]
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
    model.entity_types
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
    model.entity_types
    |> Map.fetch!(entity_type)
    |> Map.fetch!(:attributes)
    |> Enum.find_value(:error, fn {name, _type, opts} ->
      if Atom.to_string(name) == field, do: {:ok, opts}
    end)
  end

  defp types_by_label(model) do
    Map.new(model.entity_types, fn {entity_type, _entry} ->
      {Codec.encode_enum_value(entity_type), entity_type}
    end)
  end

  # An update every value and amount was taken from writes nothing, and is dropped - what it carried
  # goes with the answer, or is written by the edges that came of it. One whose previous targets
  # aren't all those of references it set is left for the parse to refuse, and so is one with a call
  # marker.
  defp drop_emptied(walked) do
    writes =
      Enum.reject(walked.writes, fn {entry, index} ->
        is_map(entry) and entry["op"] == "update" and not call_marker?(entry) and
          (is_tuple(index) or taken_from?(walked, index)) and
          Enum.all?(["attribute_ops", "new_data", "old_data"], &empty_part?(entry[&1]))
      end)

    %{walked | writes: writes}
  end

  defp taken_from?(walked, index) do
    position = Integer.to_string(index)

    Enum.any?(
      [walked.superseded, walked.unchanged, walked.untranslated_values, walked.unwritten],
      &is_map_key(&1, position)
    ) or index in walked.widened or
      index in walked.relocated
  end

  defp empty_part?(nil), do: true

  defp empty_part?(fields) when is_map(fields), do: map_size(fields) == 0

  defp empty_part?(_malformed), do: false

  # A call whose leading write was dropped is led by the first of its writes left, which the
  # envelope admits only unmarked. Only an edge joins a call, so any other write keeps its marker, for
  # the parse to refuse. A refusal of the call is still answered under the place the call started at, and
  # so is one of a link taken out of its create's call, whose marker is off already.
  # The update a value moved to is a call of its own, with its links.
  defp open_calls(walked, call_starts) do
    {writes, {leads, _previous_call}} =
      walked.writes
      |> Enum.with_index()
      |> Enum.map_reduce({%{}, nil}, fn {{entry, index}, place}, {leads, previous_call} ->
        call =
          if match?({:moved, _source, _label, _id}, index),
            do: index,
            else: elem(call_starts, arrival(index))

        {opened, led?} = open_write({entry, index}, call, previous_call, walked)

        # A row made for a write is no part of its call, so the first of the write's edges left after it
        # still leads it.
        next_call = if match?({:made, _source, _name, _nth}, index), do: previous_call, else: call

        {{opened, index}, {if(led?, do: Map.put(leads, place, call), else: leads), next_call}}
      end)

    {writes, leads}
  end

  # The given write as its call has it, and whether it leads the call in place of the one that did.
  defp open_write({entry, index}, call, previous_call, walked) do
    joined? = same_call?(entry)

    cond do
      joined? and call == previous_call ->
        {entry, false}

      not joined? and is_tuple(index) ->
        {entry, false}

      call != index ->
        {lead_call(entry), true}

      # An edge of an update dropped since, which led the call itself.
      joined? and index in walked.widened ->
        {Map.delete(entry, "same_call"), false}

      true ->
        {entry, false}
    end
  end

  defp lead_call(%{"op" => op} = entry) when op in @edge_ops, do: Map.delete(entry, "same_call")

  defp lead_call(entry), do: entry

  # An update with a marker, true or malformed, is no write a client sends, so it's left for the parse to
  # refuse.
  defp call_marker?(entry), do: entry["same_call"] != nil

  defp same_call?(%{"same_call" => true}), do: true

  defp same_call?(_entry), do: false

  # The writes the given function names a reason for are taken out of the batch: a delete, a
  # revocation or a cancel of what is gone has nothing left to act on, and is dropped, and any other
  # refuses the batch. The walk goes on, so the refusal named is that of the first write the batch
  # sent, as the parse names the first write it refuses, whichever step it is refused at. A row made for
  # a write, or that a value of one moved to, is gone with its type like the rows at rest, and refuses
  # nothing.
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
      | gone?: walked.gone? or refused != nil,
        refused: first_refused(walked.refused, refused),
        writes: Enum.reject(walked.writes, fn {entry, _index} -> reason_of.(entry) end)
    }
  end

  # A value the oplog has of another row's field can go through fills that read nothing deleted, so every value
  # of a write reading such fields is judged, once every step has renamed and cast it. A broken one no such
  # field was behind refuses the batch any way, unless its write is dropped when the batch is applied, as its
  # row was deleted. The write goes without what the oplog says then. What only shows when the batch is applied,
  # like a unique clash, isn't known here, and one that settles its field isn't judged: a batch refused for
  # either is translated again without it (see `WriteBatch`).
  #
  # Where each write goes its own way, one that reads no such field but has a value from the oplog is judged too,
  # as it can be copied from another write. Not on the way without copies: what it has there is of its own row,
  # whose values stand as the oplog has them.
  defp judge_values(%{log: nil} = walked), do: walked

  defp judge_values(%{logs_elsewhere?: false, placed: nil} = walked), do: walked

  defp judge_values(walked) do
    types = types_by_label(walked.current)

    Enum.reduce(walked.writes, walked, fn {_entry, key} = write, acc ->
      put_broken(acc, key, judged?(acc, write) and breaks_rules?(acc, types, write))
    end)
  end

  # A field the write needs that is nil, or that a create goes without, is judged once every step had its turn to
  # fill it, and once the fields and made rows that don't stay are out. Nothing after it takes a nil out. It
  # doesn't matter what left it so, as the write can't be saved either way. A create a fill couldn't give the field
  # is unfillable already when the op was one that makes the field required, but not when a later one does and
  # fills nothing.
  defp judge_nils(%{current: nil} = walked), do: walked

  defp judge_nils(walked) do
    types = types_by_label(walked.current)

    Enum.reduce(walked.writes, walked, fn {_entry, key} = write, acc ->
      put_broken(acc, key, lacks_required?(acc, types, write))
    end)
  end

  defp lacks_required?(walked, types, {%{"new_data" => %{} = new_data} = entry, _key}) do
    entity_type = types[type_label(entry)]

    walked.current
    |> required_fields(entity_type)
    |> Enum.any?(fn {field, default} ->
      case new_data do
        %{^field => value} ->
          value == nil

        _not_given ->
          entry["op"] == "create" and default == nil and
            not Fill.withheld?(walked.current, entity_type, field)
      end
    end)
  end

  defp lacks_required?(_walked, _types, _write), do: false

  defp judged?(walked, {_entry, key} = write) do
    way = way(walked, key)

    logs_elsewhere?(way) or (walked.placed != nil and way.copies? and sets_logged?(walked, write))
  end

  defp breaks_rules?(walked, types, {entry, key}) do
    with %{"new_data" => %{} = new_data} <- entry,
         {:ok, entity_type} <- Map.fetch(types, type_label(entry)) do
      settled = Map.get(walked.settled, key, %{})

      Fill.breaks_rules?(walked.current, entity_type, Map.drop(new_data, Map.keys(settled)))
    else
      _none_or_gone -> false
    end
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
      if unfillable?(walked, index), do: {arrival(index), :backfill_failed}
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
    with {:ok, %{attributes: attributes}} <- Map.fetch(chunk_model.entity_types, op.entity_type),
         {_name, type, _opts} <- List.keyfind(attributes, op.name, 0) do
      type
    else
      _deleted -> op_type
    end
  end

  defp cast_writes(walked, op, from, to_type) do
    label = Codec.encode_enum_value(op.entity_type)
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
      if to_type != :integer and match?(%{^field => _op}, Map.get(entry, "attribute_ops")),
        do: [{:not_incrementable, to_type}],
        else: []

    case cast_violations ++ counter_violations do
      [] ->
        {{cast, index}, put_chunk_typed(walked, index, cast, field)}

      violations ->
        {{entry, index}, put_uncast(walked, index, field, {spelled, violations})}
    end
  end

  # A nil a later op of the chunk fills is filled in the type of that op, so it isn't cast yet.
  defp put_chunk_typed(walked, index, entry, field) do
    case entry do
      %{"new_data" => %{^field => value}} when value != nil ->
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
    with %{^field => value} = new_data <- Map.get(entry, "new_data"),
         {:ok, cast} <- Cast.value(value, from_type, to_type, from_opts) do
      {Map.put(entry, "new_data", Map.put(new_data, field, cast)), []}
    else
      :error -> {entry, [{:cast, to_type}]}
      _absent -> {entry, []}
    end
  end

  defp refuse_deleted_value(walked, label, field, value, values) do
    spelled = spelled(walked, label, field)

    {writes, walked} =
      Enum.map_reduce(walked.writes, walked, fn {entry, index} = write, acc ->
        cond do
          not is_map(entry) or type_label(entry) != label or uncast?(acc, index, field) ->
            {write, acc}

          match?(%{"new_data" => %{^field => ^value}}, entry) ->
            {write, put_uncast(acc, index, field, {spelled, [{:values, values}]})}

          match?(%{unchanged: %{^field => ^value}}, entry) ->
            {{%{entry | unchanged: Map.delete(entry.unchanged, field)}, index}, acc}

          true ->
            {write, acc}
        end
      end)

    %{walked | writes: writes}
  end

  defp put_uncast(walked, index, field, refused) do
    fields = Map.get(walked.uncast, index, %{})

    %{walked | uncast: Map.put(walked.uncast, index, Map.put(fields, field, refused))}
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

  defp uncast_name(walked, key, field, _spelled) when is_tuple(key) do
    case made_from(walked, key, field) do
      [sent] -> sent
      _none_or_several -> field
    end
  end

  defp uncast_name(_walked, _index, _field, spelled), do: spelled

  defp fill_writes(walked, step), do: fill_writes(walked, step, walked)

  # What the fill reads of the batch is spelled as it was before the op.
  # A declared default the migrator attaches to no column, as its chunk changes the column's type,
  # fills nothing.
  defp fill_writes(walked, {op, _pre_model, _post_model, chunk_model} = step, before) do
    label = Codec.encode_enum_value(op.entity_type)

    fill =
      if Fill.retyped_default?(walked.chunk_start, chunk_model, op),
        do: nil,
        else: Fill.of(step, walked.chunk_start)

    case fill || Fill.created(step) do
      nil ->
        walked

      %{columns: _columns} = created ->
        context = fill_context(walked, step, before, batch_rows(before))
        sources = Map.get(walked.moves.creates, walked.step, [])

        walked
        |> make_rows(label, created, context)
        |> make_updated_rows(label, {created, sources}, context)

      fill ->
        context = fill_context(walked, step, before, batch_rows(before, fill))

        update_walked(walked, label, &fill_in_one_snapshot(&1, &2, fill, context))
    end
  end

  defp fill_in_one_snapshot(write, walked, fill, context) do
    in_one_snapshot(walked, write, [fill], context, fn ->
      fill_write(write, walked, fill, context)
    end)
  end

  # What a fill gives and the values that tell whether it's held back (see `holds_back/4`) are read from one
  # snapshot, as a commit between the reads could let a value made from a replaced one land, or hold back another.
  # A constant fill reads nothing.
  defp in_one_snapshot(walked, {_entry, key}, fills, context, fun) do
    weighed? =
      context.held_back != %{} or (walked.edits_log != nil and way(walked, key).log == nil)

    if weighed? and Enum.any?(fills, &match?(%{backfill: {:computed, _term}}, &1)) do
      {:ok, result} = Connection.snapshot(fun)

      result
    else
      fun.()
    end
  end

  defp fill_context(walked, {op, pre_model, _post_model, _chunk_model}, before, batch_rows) do
    logged_or_settled = logged_or_settled(before)

    %{
      actor_id: walked.actor_id,
      as_filled: [],
      batch: batch_rows,
      current: walked.current,
      entity: op.entity_type,
      held_back: before.held_back,
      hidden: before.hidden,
      index: nil,
      kept_out: %{},
      landing_batch: BatchRows.without(batch_rows, before.held_back),
      later: walked.later,
      log: walked.log,
      logged: before.logged,
      logged_or_settled: logged_or_settled,
      logged_types: logged_types(batch_rows, logged_or_settled),
      logs_elsewhere?: walked.logs_elsewhere?,
      mark?: true,
      model: pre_model,
      settled: before.settled,
      settles?: false,
      step: max(walked.step, 0),
      superseded: MapSet.new(),
      unreadable: MapSet.new(),
      unsettled: before.unsettled
    }
  end

  # The context for filling the given write or the row made for it, which takes from the oplog what the write's
  # own way does.
  defp write_context(context, walked, {_entry, key} = write) do
    %{copies?: copies?, log: log, logs_elsewhere?: logs_elsewhere?} = way(walked, key)

    %{
      context
      | index: key,
        kept_out: if(copies?, do: %{}, else: by_others(context.logged_or_settled, key)),
        log: log,
        logs_elsewhere?: logs_elsewhere?,
        unreadable: unreadable(walked, write)
    }
  end

  defp by_others(fields, key),
    do: Map.reject(fields, fn {other, _fields} -> arrival(other) == arrival(key) end)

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

  # An update makes one too, when it carries a value of one of the given fields, whose values moved to the
  # row, and its own row has none. Several updates of a row make one, which the others then update.
  defp make_updated_rows(walked, _label, {_created, []}, _context), do: walked

  defp make_updated_rows(walked, label, {created, sources}, context) do
    {writes, {walked, _rows}} =
      Enum.flat_map_reduce(walked.writes, {walked, MapSet.new()}, fn {entry, _key} = write,
                                                                     {acc, rows} ->
        if is_map(entry) and type_label(entry) == label and row(entry) not in rows and
             makes_row?(write, created, sources, context) do
          context =
            context
            |> drop_older_values(write, sources, created.reference)
            |> write_context(acc, write)

          {made, acc} = make_row(write, acc, created, entry["new_data"], context)

          {made, put_made_row({acc, rows}, made, write, created.reference)}
        else
          {write, acc} = take_nil_reference(write, {acc, rows}, label, created.reference)

          {[write], {acc, rows}}
        end
      end)

    %{walked | writes: writes}
  end

  # The row is made without the values typed before the reference was last cleared, which went with the
  # clearing, as if their updates had come in a batch of their own.
  defp drop_older_values(context, {entry, key}, sources, reference) do
    life = BatchRows.of_write(context.batch, type_label(entry), entry["entity_id"], key)

    older =
      for {%{"op" => "update", "new_data" => %{} = new_data} = other, other_key, _unreadable} <-
            Enum.take_while(life.changes, &(elem(&1, 1) != key)),
          Enum.any?(sources, &is_map_key(new_data, &1)),
          not Moved.unset?({other, other_key}, reference, context),
          do: other_key

    # The links of a widened reference share the key of the update they came of.
    older? = fn {other, other_key, _unreadable} ->
      other["op"] == "update" and other_key in older
    end

    changes = [row(entry), Access.all(), :changes, Access.filter(older?)]

    drop = fn {other, other_key, unreadable} ->
      {Map.update!(other, "new_data", &Map.drop(&1, sources)), other_key, unreadable}
    end

    %{
      context
      | batch: update_in(context.batch, changes, drop),
        landing_batch: update_in(context.landing_batch, changes, drop)
    }
  end

  defp put_made_row({walked, rows}, [_made, _filled], {entry, _key} = write, reference),
    do: {put_unwritten_nil(walked, write, reference), MapSet.put(rows, row(entry))}

  defp put_made_row(acc, _none_made, _write, _reference), do: acc

  defp makes_row?(
         {%{"op" => "update", "new_data" => %{} = new_data} = entry, _key} = write,
         created,
         sources,
         context
       ) do
    not call_marker?(entry) and Enum.any?(sources, &(new_data[&1] != nil)) and
      Moved.unset?(write, created.reference, context)
  end

  defp makes_row?(_write, _created, _sources, _context), do: false

  # A nil the update sent in the reference gives way to the row made, and filed by the browser it would
  # stand against it, having the same stamp.
  defp put_unwritten_nil(walked, {entry, index}, reference) when is_integer(index) do
    if match?({:ok, nil}, Map.fetch(entry["new_data"], reference.field)),
      do:
        put_unwritten_clear(
          walked,
          index,
          spelled(walked, type_label(entry), reference.field),
          [],
          nil
        ),
      else: walked
  end

  defp put_unwritten_nil(walked, _write, _reference), do: walked

  # A form sends every field each time it's saved, so the updates after the one a row was made for have the
  # nil too, which would take the row away again. No write of the batch pointed theirs at a row, or none
  # would be made, so none of the nils is a change.
  defp take_nil_reference(
         {%{"op" => "update", "new_data" => %{} = new_data} = entry, key} = write,
         {walked, rows},
         label,
         %{field: field} = reference
       )
       when is_map_key(new_data, field) and :erlang.map_get(field, new_data) == nil do
    if type_label(entry) == label and row(entry) in rows do
      {{take_value(entry, field), key},
       walked
       |> put_unwritten_nil(write, reference)
       |> forget_field(key, field)}
    else
      {write, walked}
    end
  end

  defp take_nil_reference(write, {walked, _rows}, _label, _reference), do: {write, walked}

  # The rows of a create backfill the batch's client knew of already. It made its own, so only an update
  # makes one.
  defp make_rows_before(walked, []), do: walked

  defp make_rows_before(walked, [step | _later]) do
    Enum.reduce(walked.moves.before, walked, fn made, acc ->
      context =
        acc
        |> fill_context(step, acc, batch_rows(acc))
        |> Map.merge(%{client_knew?: true, entity: made.entity})

      label = Codec.encode_enum_value(made.entity)

      make_updated_rows(acc, label, {made.created, made.sources}, context)
    end)
  end

  defp make_row({entry, key} = write, walked, %{reference: reference} = created, context) do
    context = write_context(context, walked, write)
    new_data = fill_data(entry, reference, context)

    if new_data == nil or unneeded_row?(entry, reference, context) do
      {[write], walked}
    else
      case later_reference(entry, created, context) do
        :none ->
          make_row(write, walked, created, new_data, context)

        :unset ->
          {[write], walked}

        {:set, id, logged?} ->
          {filled, walked} = put_reference(write, walked, reference.field, new_data, id)

          {[filled], put_logged(walked, key, reference.field, logged?)}
      end
    end
  end

  defp make_row(
         {entry, key} = write,
         walked,
         %{reference: reference} = created,
         new_data,
         context
       ) do
    made_key = made_key(walked, key, reference.member)
    fills = Enum.map(created.columns, & &1.fill)

    made_values =
      in_one_snapshot(walked, write, fills, context, fn ->
        made_values(write, walked, made_key, created, context)
      end)

    case made_values do
      {:none, outdated} ->
        {[write], %{walked | outdated: outdated}}

      {:unreadable, outdated} ->
        {[write], put_unfilled(%{walked | outdated: outdated}, key, reference.field)}

      {values, read, walked} ->
        id = made_id(walked.batch_id, made_key)

        made =
          entry
          |> Map.take(["stamp"])
          |> Map.merge(%{
            "entity_id" => id,
            "entity_type" => Codec.encode_enum_value(created.target),
            "new_data" => values,
            "op" => "create"
          })

        {filled, walked} =
          walked
          |> Map.update!(:made, &MapSet.put(&1, made_key))
          |> put_read_names(arrival(key), read)
          |> then(&put_reference(write, &1, reference.field, new_data, id))

        {[{made, made_key}, filled], walked}
    end
  end

  defp put_reference({_entry, key} = write, walked, field, new_data, id) do
    walked =
      walked
      |> forget_hidden(key, field)
      |> delete_member(:logged, key, field)
      |> forget_unfilled(key, field)
      |> release(key, field)

    put_value(write, walked, field, new_data, id)
  end

  # What becomes of the reference of a created row a later write of the batch points at another, which
  # needs no other made then. It can name that row from the start unless the batch makes it only after,
  # and is left to the later write then, when it's optional. A unique reference has its row made, as the
  # batch may have to take the other one from a third first. An id the write may not copy, as the later one has
  # it from the oplog, is as one of a row made only after.
  defp later_reference(entry, %{reference: reference, target: target}, context) do
    life = BatchRows.of_write(context.batch, type_label(entry), entry["entity_id"], context.index)

    with false <- Fill.unique?(reference, context),
         {:ok, id} when is_binary(id) <- BatchRows.fetch_set(life, reference.field) do
      pointed = BatchRows.last(context.batch, Codec.encode_enum_value(target), id)

      cond do
        not last_set_in?(life, reference.field, context.kept_out) and
            (pointed.base == :rest or made_before?(pointed, context.index)) ->
          {:set, id, last_set_in?(life, reference.field, context.logged)}

        Fill.required?(reference, context) ->
          :none

        true ->
          :unset
      end
    else
      _none -> :none
    end
  end

  # Whether the last write of the life setting the field has it among the given fields, by the keys of writes.
  defp last_set_in?(life, field, fields) do
    Enum.reduce(life.changes, false, fn
      {%{"new_data" => %{^field => _value}}, key, _unreadable}, _earlier ->
        field in Map.get(fields, key, [])

      _change, earlier ->
        earlier
    end)
  end

  defp made_before?(%{changes: [{_create, key, _unreadable} | _later]}, other),
    do: arrival(key) < arrival(other)

  # A row the batch itself deletes leaves nothing to point at the target, which would stand alone, or
  # stand in the delete's way when it's the one pointing.
  defp unneeded_row?(entry, reference, context) do
    life = BatchRows.of_write(context.batch, type_label(entry), entry["entity_id"], context.index)

    life.gone and not Fill.required?(reference, context)
  end

  # A relationship added, deleted and added again has made a row under the name before.
  defp made_key(walked, source, member) do
    name = Atom.to_string(member)

    0
    |> Stream.iterate(&(&1 + 1))
    |> Stream.map(&{:made, source, name, &1})
    |> Enum.find(&(&1 not in walked.made))
  end

  # The values the create backfill gives the row, with the names of the write's fields they were made
  # from. With an optional reference, no row is made when every value given is nil, and whether one
  # would be can't be known when no value is, but one couldn't be read. An update makes one for the values
  # it carries, whatever else can't be read. What a newer edit had replaced is known without a row too.
  defp made_values({%{"op" => op} = entry, _key} = write, walked, made_key, created, context) do
    start = %{given: MapSet.new(), read: MapSet.new(), values: %{}, walked: walked}

    made =
      Enum.reduce(created.columns, start, fn %{fill: fill, given: given?} = column, acc ->
        {result, superseded} = column_value(column, entry, context)
        acc = Map.update!(acc, :walked, &put_outdated(&1, write, superseded))

        case result do
          {:ok, value, fields, hidden?, logged?} ->
            acc =
              Map.update!(
                acc,
                :walked,
                &put_unsure(&1, made_key, logged_nil?(value, logged?, fill, context))
              )

            held = held_by(walked, write, fill, fields, context)
            acc = Map.update!(acc, :walked, &put_held_back(&1, write, made_key, fill, context))

            made = %{
              held_back?: held_back?(acc.walked, made_key, fill.field),
              hidden?: hidden?,
              logged?: logged?,
              value: value,
              withheld?: withheld_fill?(fill, context)
            }

            acc
            |> put_made_value({made_key, fill.field, given?}, made, held)
            |> Map.update!(:walked, &put_shared_reads(&1, write, {made_key, fill}, context))

          _unreadable when op == "update" ->
            put_unread_value(acc, made_key, {fill, entry}, context)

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
      :unreadable in made.given -> {:unreadable, made.walked.outdated}
      true -> {:none, made.walked.outdated}
    end
  end

  # An enum value the column has no label for is as good as unread, so the write's field isn't held by the row.
  defp column_value(%{fill: fill, labels: labels}, entry, context) do
    case Fill.value(fill, entry, context) do
      {{:ok, value, fields, hidden?, logged?}, superseded, _settled}
      when is_map_key(labels, value) ->
        if label = labels[value],
          do: {{:ok, label, fields, hidden?, logged?}, superseded},
          else: {:unreadable, superseded}

      {result, superseded, _settled} ->
        {result, superseded}
    end
  end

  # A nil would keep the row from being made where its type requires a value, which the declared default
  # gives when there is one.
  defp put_unread_value(acc, made_key, {fill, entry}, context) do
    if Fill.defaulted?(fill, context) do
      %{acc | walked: put_unfilled(acc.walked, made_key, fill.field)}
    else
      %{
        acc
        | values: Map.put(acc.values, fill.field, nil),
          walked:
            acc.walked
            |> put_filled(made_key, fill.field)
            |> put_unsure(
              made_key,
              Fill.required?(fill, context) and Fill.filled_without_log?(fill, entry, context)
            )
      }
    end
  end

  # A value held back is no reason to make the row, as it doesn't land.
  defp put_made_value(acc, {made_key, field, given?}, %{value: value} = made, held) do
    gives? = value != nil and not made.held_back?

    %{
      given: if(given?, do: MapSet.put(acc.given, gives?), else: acc.given),
      read: if(made.withheld?, do: acc.read, else: MapSet.union(acc.read, held)),
      values: Map.put(acc.values, field, value),
      walked:
        acc.walked
        |> put_filled(made_key, field)
        |> put_hidden(made_key, field, made.hidden?)
        |> put_logged(made_key, field, made.logged?)
        |> put_held(made_key, field, held)
    }
  end

  # A fill reads the last values the batch gives the row, so the field made holds what the row's other
  # writes sent of them too, and what's filled from it before their values move has that from it.
  defp put_shared_reads(walked, {entry, key}, {made_key, fill}, context) do
    label = type_label(entry)
    life = BatchRows.of_write(context.batch, label, entry["entity_id"], key)

    for field <- Fill.read_fields(fill, context),
        {%{"new_data" => %{^field => _value}}, other, _unreadable} <- life.changes,
        other != key,
        reduce: walked do
      acc ->
        names =
          acc
          |> holds_of(other, label, field)
          |> Enum.filter(&is_binary/1)

        put_shared(acc, made_key, fill.field, {arrival(other), names})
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

  defp made_path({:moved, source, label, id}), do: "#{made_path(source)}\nmoved\n#{label}\n#{id}"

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

      ids =
        for {%{"op" => "create", "entity_id" => id}, _key} <- dropped, into: MapSet.new(), do: id

      {writes, walked} =
        kept
        |> Enum.reject(fn {entry, key} ->
          is_map(entry) and
            (entry["target_id"] in ids or (is_tuple(key) and entry["entity_id"] in ids))
        end)
        |> Enum.map_reduce(walked, &take_references(&1, &2, ids, types))

      drop_partial_rows(%{walked | writes: writes})
    end
  end

  # Whether the key is of one of the given rows, or of a write that came of one.
  defp made_of?({_kind, source, _name, _which} = key, keys),
    do: key in keys or made_of?(source, keys)

  defp made_of?(_index, _keys), do: false

  defp partial_row?(walked, entry, key, types) do
    entity_type = Map.fetch!(types, type_label(entry))

    unfillable?(walked, key) or
      walked.current
      |> required_fields(entity_type)
      |> Enum.any?(fn {field, default} ->
        case entry["new_data"] do
          %{^field => value} -> value == nil
          _not_given -> default == nil
        end
      end)
  end

  # The fields a create of the type has to give a value, each with its declared default, without those
  # the framework writes.
  defp required_fields(_model, nil), do: []

  defp required_fields(model, entity_type) do
    entry = Map.fetch!(model.entity_types, entity_type)

    attributes = for {name, _type, opts} <- entry.attributes, do: {Atom.to_string(name), opts}

    references =
      for {name, type, opts} <- entry.relationships, not is_list(type), do: {"#{name}_id", opts}

    for {field, opts} <- attributes ++ references,
        opts[:optional] != true,
        not (field in @framework_owned and Reflection.job?(entity_type)),
        do: {field, opts[:default]}
  end

  defp take_references({%{} = entry, _key} = write, walked, ids, types) do
    part = values_part(entry)

    case entry do
      %{^part => %{} = values} -> take_references(write, walked, {part, values}, ids, types)
      _no_values -> {write, walked}
    end
  end

  defp take_references(write, walked, _ids, _types), do: {write, walked}

  defp take_references({entry, key}, walked, {part, values}, ids, types) do
    gone = for {field, value} <- values, value in ids, do: field

    walked =
      Enum.reduce(gone, walked, fn field, acc ->
        taken = forget_field(acc, key, field)

        if {field, nil} in required_fields(acc.current, types[type_label(entry)]),
          do: put_member(taken, :unfillable, key, field),
          else: taken
      end)

    taken = Enum.reduce(gone, entry, &drop_old_data(&2, &1))

    {{Map.put(taken, part, Map.drop(values, gone)), key}, walked}
  end

  defp order_writes(%{current: nil} = walked, _call_starts), do: walked

  defp order_writes(walked, call_starts) do
    types = types_by_label(walked.current)

    walked
    |> order_made_rows(types)
    |> order_create_links(call_starts, types)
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
        {creates, added, walked} = break_cycle(creates, walked, types)

        order_creates(creates, {ordered, added ++ updates}, walked, types)

      write ->
        order_creates(List.delete(creates, write), {[write | ordered], updates}, walked, types)
    end
  end

  # The references of the given create to the others of the given ones.
  defp references_among({%{"entity_id" => id}, _key} = write, creates, walked, types) do
    ids = for {%{"entity_id" => other_id}, _key} <- creates, other_id != id, do: other_id

    write
    |> references(walked, types)
    |> Enum.filter(fn %{row: {_label, named}} -> named in ids end)
  end

  defp references_among(_malformed, _creates, _walked, _types), do: []

  # Each create left names another one left, so one is made without its reference, set by an update once
  # the row it names is there, or by a later write of the batch the update would beat. With every reference
  # required, no client could make the rows either.
  defp break_cycle(creates, walked, types) do
    optional =
      for write <- Enum.reverse(creates),
          %{required: false} = reference <- references_among(write, creates, walked, types),
          do: {write, reference.field}

    case optional do
      [{write, field} | _others] ->
        {created, update} = split_create(write, [field], [field])
        updates = if left_to_later?(walked, write, field), do: [], else: [update]

        {replace(creates, write, created), updates, walked}

      [] ->
        [{_entry, key} | others] = creates

        {others, [], refuse_unfillable(walked, key)}
    end
  end

  # Whether a later write of the created row sets the given field too, and would lose to an update setting
  # it right after the create.
  defp left_to_later?(walked, {entry, key}, field) do
    update_stamp = next_stamp(entry["stamp"])

    life =
      walked
      |> batch_rows()
      |> BatchRows.of_write(type_label(entry), entry["entity_id"], key)

    Enum.any?(life.changes, fn
      {%{"new_data" => %{^field => _value}} = change, change_key, _unreadable} ->
        change_key != key and change["stamp"] <= update_stamp

      _other_fields ->
        false
    end)
  end

  # The given create without the given fields, and an update setting those of them to set. The update is
  # stamped right above its create, or it would lose to it.
  defp split_create({entry, key}, fields, to_set) do
    update = %{
      "entity_id" => entry["entity_id"],
      "entity_type" => entry["entity_type"],
      "new_data" => Map.take(entry["new_data"], to_set),
      "op" => "update",
      "stamp" => next_stamp(entry["stamp"])
    }

    {{Map.update!(entry, "new_data", &Map.drop(&1, fields)), key}, {update, key}}
  end

  defp next_stamp(stamp) when is_integer(stamp), do: stamp + 1

  defp next_stamp(malformed), do: malformed

  defp replace(writes, write, replacement),
    do: Enum.map(writes, &if(&1 == write, do: replacement, else: &1))

  defp refuse_unfillable(walked, key),
    do: %{walked | refused: first_refused({arrival(key), :backfill_failed}, walked.refused)}

  # The links of a create's call come right after it, whether a reference widened since became them or the
  # batch sent them: before the rows made for the create, the updates setting what they name, and the links
  # a fill gave it, none of which they can join.
  defp order_create_links(walked, call_starts, types) do
    writes =
      walked.writes
      |> Enum.chunk_by(fn {_entry, key} -> elem(call_starts, arrival(key)) end)
      |> Enum.flat_map(fn [{_entry, key} | _others] = call ->
        start = elem(call_starts, arrival(key))

        case Enum.split_while(call, &(not match?({%{"op" => "create"}, ^start}, &1))) do
          {_call, []} ->
            call

          {before, [create | others]} ->
            Enum.concat(before, [create | put_links_first(others, create, walked, types)])
        end
      end)

    %{walked | writes: writes}
  end

  # A link to a row made after the create stays behind that row, as a call of its own.
  defp put_links_first(others, {created, _key}, walked, types) do
    made = for {%{"op" => "create"} = entry, key} <- others, is_tuple(key), do: row(entry)

    {joined, left} =
      others
      |> Enum.map(fn {entry, key} = write ->
        if joined_edge?(entry, created) and names_any?(write, made, walked, types),
          do: {lead_call(entry), key},
          else: write
      end)
      |> Enum.split_with(fn {entry, _key} -> joined_edge?(entry, created) end)

    joined ++ left
  end

  defp names_any?(write, rows, walked, types) do
    write
    |> references(walked, types)
    |> Enum.any?(&(&1.row in rows))
  end

  defp joined_edge?(%{"op" => op} = entry, created) when op in @edge_ops,
    do: same_call?(entry) and row(entry) == row(created)

  defp joined_edge?(_entry, _created), do: false

  # A fill can have a write name a row the batch creates only later. That create moves ahead of the write,
  # with the creates of the rows it names itself, and theirs. Every other write stays in the order it was
  # sent, as one moved along could change what a create it passes is checked against.
  #
  # The links of a moved create go with it, and the creates of the rows they name ahead of it, like those of
  # its references. A link stays behind when such a row needs the created one first, or a write before the
  # create's place deletes it.
  #
  # Known gap: an earlier write that updates a row the moved create names, or changes its links, stays
  # behind too, so the create rule sees that row as it was before the write.
  defp move_awaited_creates(walked, call_starts, types) do
    calls =
      walked.writes
      |> join_calls(call_starts)
      |> Enum.map(&{&1, call_references(&1, walked, types)})
      |> Enum.with_index()

    indexed = for {call, index} <- calls, write <- call_writes(call), do: {write, index}

    order = %{
      calls: Map.new(calls, fn {call, index} -> {index, call} end),
      grants:
        for({{%{"op" => "create", "entity_type" => @grant_label}, _key}, i} <- indexed, do: i),
      left: %{},
      links: links(calls),
      lives: lives(indexed),
      ordered: [],
      placed: %{},
      sets: sets(indexed),
      updates: %{}
    }

    placed =
      Enum.reduce_while(calls, {:ok, order}, fn {_call, index}, {:ok, acc} ->
        index
        |> place([], acc)
        |> put_left(index)
        |> continue_placed()
      end)

    case placed do
      {:ok, order} -> %{walked | writes: Enum.reverse(order.ordered)}
      {:unfillable, key} -> refuse_unfillable(walked, key)
    end
  end

  defp call_writes({writes, _references}), do: writes

  # A create's links are part of its call, and each can be left behind, so none is required. An edge of
  # another row is none of them, and is left for the parse to refuse.
  defp call_references(
         [{%{"op" => "create"} = created, _key} = create | followers],
         walked,
         types
       ) do
    links =
      for {entry, _key} = link <- followers,
          joined_edge?(entry, created),
          reference <- references(link, walked, types),
          do: Map.merge(reference, %{link: link, required: false})

    references(create, walked, types) ++ links
  end

  defp call_references(call, walked, types),
    do: Enum.flat_map(call, &references(&1, walked, types))

  # For each call, the links of its create, each with the row it names.
  defp links(calls) do
    Map.new(calls, fn {{_writes, references}, index} ->
      {index, for(%{link: link, row: row} <- references, do: {link, row})}
    end)
  end

  defp row(entry), do: {type_label(entry), entry["entity_id"]}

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

  # For each field of a row, the calls with the updates setting it, each with the update's stamp.
  defp sets(indexed) do
    sets =
      for {{%{"new_data" => %{} = new_data, "op" => "update"} = entry, _key}, index} <- indexed,
          {field, _value} <- new_data,
          do: {{row(entry), field}, {index, entry["stamp"]}}

    Enum.group_by(sets, &elem(&1, 0), &elem(&1, 1))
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
  # before. A link to a row a write before the create's place deletes stays behind, so it needs no row moved.
  defp awaited_create(%{link: _link, row: row} = reference, index, order) do
    if deleted_before?(row, index, order),
      do: nil,
      else: awaited_create(Map.delete(reference, :link), index, order)
  end

  defp awaited_create(reference, index, order) do
    case not_created_yet(reference.row, order) do
      ^index -> nil
      create when reference.filled or create < index -> create
      _none -> nil
    end
  end

  defp deleted_before?(row, index, order) do
    {_created?, changes} = Map.get(order.lives, row, {false, []})

    Enum.any?(changes, fn {op, change} -> op == "delete" and change < index end)
  end

  # The create a row waits for, unless the batch deletes the row first.
  defp not_created_yet(row, order) do
    case order.lives do
      %{^row => {false, [{"create", index} | _later]}} -> index
      _there -> nil
    end
  end

  # When creates await each other, one is made without its reference, which an update sets once both rows are
  # there, or leaves its links behind. One that awaits another only for what a fill gave is taken first, as
  # the sender made it without that, so the calls can stay as they were sent. Then comes one that awaits
  # another only for links, then any other a fill gave a reference, then one the sender gave it. Of those
  # alike, the create sent first is taken, which keeps the order where it can be kept.
  defp place_awaited(awaited, callers, order) do
    case Enum.split_while(callers, fn {index, _awaited, _named} -> index != awaited end) do
      {_callers, []} ->
        place(awaited, callers, order)

      {nearer, [first | _farther]} ->
        cycle = [first | Enum.reverse(nearer)]

        optional =
          Enum.reject(cycle, fn {_index, _awaited, named} -> Enum.any?(named, & &1.required) end)

        only_filled = find_awaiting(optional, &Enum.all?(&1, fn named -> named.filled end))
        linked = find_awaiting(optional, &Enum.all?(&1, fn named -> is_map_key(named, :link) end))
        filled = find_awaiting(optional, &Enum.any?(&1, fn named -> named.filled end))

        case only_filled || linked || filled || List.first(optional) do
          nil ->
            {index, _awaited, _named} = Enum.min_by(cycle, &elem(&1, 0))
            {[{_entry, key} | _followers], _references} = order.calls[index]

            {:unfillable, key}

          {index, awaited, named} ->
            {:cut, index, cut(order, index, awaited, named)}
        end
    end
  end

  defp find_awaiting(callers, matches?),
    do: Enum.find(callers, fn {_index, _awaited, named} -> matches?.(named) end)

  # A field a later write of the batch sets is left to it when the update would beat it, unless the row is
  # deleted before and made again. Any other one is set, as the writes in between can need it. A link is no
  # field, and stays behind once the create no longer awaits its row.
  defp cut(order, index, awaited, named) do
    {[{entry, _key} = write | followers], references} = order.calls[index]

    fields = for reference <- named, not is_map_key(reference, :link), do: reference.field
    to_set = Enum.reject(fields, &beats_later?(order, entry, &1, index))

    # A create cut only from links stays as it is, and can be a malformed one, left for the parse to refuse.
    {created, update} =
      if fields == [], do: {write, nil}, else: split_create(write, fields, to_set)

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

  defp beats_later?(order, entry, field, index) do
    row = row(entry)
    update_stamp = next_stamp(entry["stamp"])
    {_created?, changes} = order.lives[row]

    deleted =
      Enum.find_value(changes, fn {op, change} -> op == "delete" and change > index and change end)

    order.sets
    |> Map.get({row, field}, [])
    |> Enum.any?(fn {set, stamp} ->
      set > index and (deleted == nil or set < deleted) and stamp <= update_stamp
    end)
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
    {call, _references} = order.calls[index]
    left = left_links(order, index)
    writes = call -- left

    # An update goes after the last of the two creates it waits for.
    updates =
      for {other, update} <- Map.get(order.updates, index, []),
          is_map_key(order.placed, other),
          do: update

    %{
      order
      | grants: :ordsets.del_element(index, order.grants),
        left: Map.put(order.left, index, left),
        lives: Enum.reduce(writes, order.lives, &put_life/2),
        ordered: updates ++ Enum.reverse(writes, order.ordered),
        placed: Map.put(order.placed, index, true)
    }
  end

  # The links of a create put ahead of its place that can't go along, as a write before that place, not put
  # yet, creates or deletes the row they name.
  defp left_links(order, index) do
    for {link, row} <- Map.get(order.links, index, []),
        {_created?, changes} <- [Map.get(order.lives, row, {false, []})],
        Enum.any?(changes, fn {_op, change} -> change < index end),
        do: link
  end

  # What the call of the given index left goes where the call was, each link as a call of its own.
  defp put_left({:ok, order}, index) do
    left = for {entry, key} <- order.left[index], do: {lead_call(entry), key}

    {:ok, %{order | ordered: Enum.reverse(left, order.ordered)}}
  end

  defp put_left(stopped, _index), do: stopped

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
  defp references({%{"entity_type" => @grant_label} = entry, _key}, _walked, types) do
    grant = grant_data(entry)

    users =
      for {label, entity_type} <- types,
          Reflection.user_entity?(entity_type),
          do: {label, "user_id"}

    for {label, field} <- [{grant["entity_type"], "entity_id"} | users],
        id = grant[field],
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

  defp references({%{"new_data" => %{} = new_data} = entry, key}, walked, types) do
    for {name, type, opts} <- current_relationships(walked, types, entry),
        not is_list(type),
        field = "#{name}_id",
        id = new_data[field] do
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
      {:ok, entity_type} -> walked.current.entity_types[entity_type].relationships
      :error -> []
    end
  end

  # An edge the batch sent is one of its own writes, and one a reference widened since became holds what
  # that was set to. The removal of a link names a target that is there already.
  defp sent_reference?(
         walked,
         {:moved, _source, _label, _row_id} = key,
         %{"op" => op},
         field,
         _id
       ) do
    held = if op in @edge_ops, do: {:links, field}, else: field

    # A reference moved from another row is the sender's, unless a fill took its place.
    not filled?(walked, key, held)
  end

  defp sent_reference?(walked, key, entry, field, id) do
    spelled = spelled(walked, type_label(entry), field)

    case original(walked, key) do
      %{"op" => op} when op in @edge_ops -> true
      %{"new_data" => %{^spelled => ^id}} -> true
      _given -> false
    end
  end

  # Only a computed fill reads the batch.
  defp batch_rows(_walked, %{backfill: {:constant, _value}}), do: BatchRows.new([], & &1)

  defp batch_rows(walked, _fill), do: batch_rows(walked)

  defp batch_rows(walked), do: BatchRows.new(walked.writes, &unreadable(walked, &1))

  defp fill_write({_entry, index} = write, walked, fill, step_context) do
    {{entry, _index} = write, read_context} = refillable(write, walked, fill, step_context)

    context =
      write_context(
        %{read_context | superseded: left_out(walked, write, read_context)},
        walked,
        write
      )

    as_filled = way(walked, index).as_filled

    settling = %{
      context
      | as_filled: Map.get(as_filled || %{}, "#{arrival(index)}", []),
        settles?:
          as_filled != nil and is_integer(index) and is_map(entry) and
            entry["op"] == "update"
    }

    with %{} = new_data <- fill_data(entry, fill, context),
         {result, superseded, settled} when result != :not_filled <-
           Fill.value(fill, entry, settling) do
      {filled, given} =
        put_result(
          write,
          put_outdated(walked, write, superseded),
          {fill, new_data, result},
          context
        )

      {filled,
       given
       |> put_settled(index, fill.field, {result, settled})
       |> put_held_back(write, index, fill, context)}
    else
      _not_to_fill ->
        fill_unchanged(write, put_left_out(walked, write, fill, context), fill, context)
    end
  end

  # A row made for an update has nil in place of a value held back, which a later fill of nils fills. The fill reads
  # the batch without the values held back, that nil included, so what it gives isn't made from one.
  defp refillable(
         {%{"op" => "create"} = entry, key} = write,
         walked,
         %{nulls_only: true} = fill,
         context
       ) do
    if held_back?(walked, key, fill.field),
      do:
        {{put_in(entry, ["new_data", fill.field], nil), key},
         %{context | batch: context.landing_batch, held_back: %{}}},
      else: {write, context}
  end

  defp refillable(write, _walked, _fill, context), do: {write, context}

  # A value that didn't settle its field can't settle one made from it either.
  defp put_settled(walked, index, field, {result, nil}),
    do: if(is_tuple(result), do: put_member(walked, :unsettled, index, field), else: walked)

  defp put_settled(walked, index, field, {_result, settled}),
    do: update_in(walked.settled[index], &Map.put(&1 || %{}, field, settled))

  # On the way without the oplog, a value made from one a newer edit had replaced is there for the other fills to
  # read, as the batch may not land without them, but doesn't land itself (see `take_held_back/1`). Neither does
  # one made from such a value, on any way. A create the client sent, and a row made for one, keep such values.
  defp put_held_back(walked, {%{"op" => op} = entry, key} = write, held_key, fill, context) do
    if op == "update" or (is_tuple(key) and original(walked, arrival(key))["op"] == "update") do
      {holds_back?, replaced} = holds_back(walked, entry, fill, context)
      weighed = put_outdated(walked, write, replaced)

      if holds_back?, do: put_member(weighed, :held_back, held_key, fill.field), else: weighed
    else
      walked
    end
  end

  # Whether the value the fill gives the update is held back, with the fields of its row a newer edit had replaced.
  defp holds_back(walked, entry, fill, context) do
    {outdated?, replaced} = outdated(walked, entry, fill, context)

    {outdated? or Fill.reads_held_back?(fill, entry, context), replaced}
  end

  defp outdated(%{edits_log: log}, entry, fill, %{log: nil} = context) when log != nil,
    do: Fill.outdated(fill, entry, %{context | log: log})

  defp outdated(_walked, _entry, _fill, _context), do: {false, []}

  defp held_back?(walked, key, field),
    do: field in Map.get(walked.held_back, key, MapSet.new())

  # A row made for an update is made without the value, with the declared default when it needs one, and an update
  # lands without the field, or the links a widened reference became.
  defp take_held_back(%{held_back: held_back} = walked) when held_back == %{}, do: walked

  # An update can be two edges, so what's held back is the same for both.
  defp take_held_back(%{held_back: held_back} = walked) do
    types = types_by_label(walked.current)
    answered = Enum.reduce(walked.writes, walked, &put_held_back_nils/2)

    {writes, walked} =
      Enum.flat_map_reduce(walked.writes, answered, fn {_entry, key} = write, acc ->
        held_back
        |> Map.get(key, MapSet.new())
        |> take_held_back_of(write, acc, types)
      end)

    %{walked | writes: writes}
  end

  defp put_held_back_nils({%{"op" => op} = entry, key} = write, walked) when op != "create" do
    walked.held_back
    |> Map.get(key, [])
    |> Enum.filter(&carries?(entry, &1))
    |> Enum.reduce(walked, &put_held_back_nil(&2, write, &1))
  end

  defp put_held_back_nils(_write, walked), do: walked

  # A field no fill gave the write is a nil the client sent, which has to be answered as superseded here. What a
  # fill read is answered with the fields that are gone. As outdated, the nil isn't answered as a value no current
  # write can carry either.
  defp put_held_back_nil(walked, {_entry, key} = write, field) do
    names = if filled?(walked, key, field), do: [], else: held_back_names(walked, write, field)

    walked
    |> put_superseded(arrival(key), names)
    |> put_outdated_names(key, names)
  end

  defp carries?(entry, {:links, name}),
    do: entry["op"] in @edge_ops and entry["relationship"] == name

  defp carries?(entry, field), do: is_map_key(entry["new_data"] || %{}, field)

  # One moved to another row was sent under the name of the field it was in. The field holds what its fill read too.
  defp held_back_names(walked, {_entry, key} = write, field) when is_tuple(key) do
    sent = original(walked, arrival(key))["new_data"] || %{}

    for name <- sent_names(walked, write, field), Map.fetch(sent, name) == {:ok, nil}, do: name
  end

  defp held_back_names(walked, {entry, _key}, field),
    do: [spelled(walked, type_label(entry), field_name(field))]

  defp take_held_back_of(
         fields,
         {%{"op" => op, "relationship" => name}, key} = write,
         walked,
         _types
       )
       when op in @edge_ops do
    if {:links, name} in fields,
      do: {[], forget_field(walked, key, {:links, name})},
      else: {[write], walked}
  end

  defp take_held_back_of(fields, {%{"new_data" => %{} = new_data}, _key} = write, walked, types) do
    {taken, walked} =
      fields
      |> Enum.filter(&is_map_key(new_data, &1))
      |> Enum.reduce({write, walked}, &take_held_back(&1, &2, types))

    {[taken], walked}
  end

  defp take_held_back_of(_fields, write, walked, _types), do: {[write], walked}

  defp take_held_back(field, {{%{"op" => "create"} = entry, key}, walked}, types) do
    defaulted? =
      walked.current
      |> required_fields(types[type_label(entry)])
      |> Enum.any?(fn {name, default} -> name == field and default != nil end)

    new_data =
      if defaulted?,
        do: Map.delete(entry["new_data"], field),
        else: Map.put(entry["new_data"], field, nil)

    {{%{entry | "new_data" => new_data}, key}, forget_field(walked, key, field)}
  end

  defp take_held_back(field, {{entry, key}, walked}, _types),
    do: {{take_value(entry, field), key}, forget_field(walked, key, field)}

  # The fields no write of the row was given, as what they'd be filled from was replaced by a newer edit.
  defp left_out(%{left_out: left_out}, _write, _context) when left_out == %{}, do: MapSet.new()

  defp left_out(walked, {entry, index}, context) do
    life = BatchRows.of_write(context.batch, type_label(entry), entry["entity_id"], index)

    for {_entry, key, _unreadable} <- life.changes,
        field <- Map.get(walked.left_out, key, []),
        into: MapSet.new(),
        do: field
  end

  # A field filled from one left out is as left out, for a nil filled from it later.
  defp put_left_out(walked, {entry, index}, %{field: field} = fill, context) do
    with %{"op" => "update", "new_data" => %{} = new_data} when not is_map_key(new_data, field) <-
           entry,
         true <- Fill.reads_superseded?(fill, context) do
      put_member(walked, :left_out, index, field)
    else
      _given_or_not_left_out -> walked
    end
  end

  defp put_result({_entry, index} = write, walked, {fill, _new_data, :superseded}, _context),
    do: {write, put_member(walked, :left_out, index, fill.field)}

  # The nil would refuse the batch, or wipe what's stored. Without one of a field gone since, what other
  # fills read of it is unknown.
  defp put_result(
         {entry, index} = write,
         walked,
         {%{field: field} = fill, _new_data, :unsourced},
         context
       ) do
    walked =
      walked
      |> put_superseded(arrival(index), sent_names(walked, write, field))
      |> forget_field(index, field)
      |> put_member(:left_out, index, field)
      |> put_unsure(index, Fill.forward(fill, context) == :error)

    {{take_value(entry, field), index}, walked}
  end

  defp put_result({entry, index} = write, walked, {fill, new_data, result}, context) do
    case result do
      {:ok, value, read, hidden?, logged?} ->
        walked =
          walked
          |> put_hidden(index, fill.field, hidden?)
          |> put_logged(index, fill.field, logged?)
          |> put_unsure(index, logged_nil?(value, logged?, fill, context))

        put_fill(write, walked, {fill, new_data, value, read}, context)

      failed ->
        walked =
          put_unsure(
            walked,
            index,
            fill.nulls_only and Fill.filled_without_log?(fill, entry, context)
          )

        {write, put_failed_fill(walked, index, failed, fill, context)}
    end
  end

  # Whether the fill gives a required field a nil the oplog is behind. A later step can fill any other nil, and
  # `judge_nils/1` judges one that stays. One that stays in a made row only has the row dropped (see
  # `drop_partial_rows/1`), as its write can land without the row and keep what it has from the oplog.
  defp logged_nil?(value, logged?, fill, context),
    do: value == nil and logged? and Fill.required?(fill, context)

  # What the oplog says may be wrong for the write with the given key, or for the one it came of.
  defp put_unsure(walked, _key, false), do: walked

  defp put_unsure(walked, key, true),
    do: %{walked | unsure: MapSet.put(walked.unsure, arrival(key))}

  # Such a write can't be saved as it is: a value of it breaks a rule, or a field it needs has none.
  defp put_broken(walked, _key, false), do: walked

  defp put_broken(walked, key, true) do
    walked = put_unsure(walked, key, true)

    %{walked | broken: MapSet.put(walked.broken, arrival(key))}
  end

  # A field made from one the write sent back unchanged is as unchanged. It's kept with those, for the
  # fills after it to read once it's gone, and lands nowhere. A nil that should have been filled and
  # couldn't be is forgotten, or the fills after it would take it for the field's value. One held back is
  # known as such, as what a later fill makes from it doesn't land either (see `put_held_back/5`).
  defp fill_unchanged({entry, index} = write, walked, fill, context) do
    with %{unchanged: %{} = values} <- entry,
         true <- fills_unchanged?(entry, fill, context) do
      case Fill.value(fill, entry, context) do
        {{:ok, value, _read, hidden?, logged?}, _superseded, _settled} ->
          filled = %{entry | unchanged: Map.put(values, fill.field, value)}
          {holds_back?, _replaced} = holds_back(walked, entry, fill, context)

          {{filled, index},
           walked
           |> put_hidden(index, {:unchanged, fill.field}, hidden?)
           |> put_logged(index, {:unchanged, fill.field}, logged?)
           |> put_unchanged_held_back(index, {:unchanged, fill.field}, holds_back?)}

        _failed ->
          {{%{entry | unchanged: Map.delete(values, fill.field)}, index}, walked}
      end
    else
      _not_to_fill -> {write, walked}
    end
  end

  defp put_unchanged_held_back(walked, index, field, true),
    do: put_member(walked, :held_back, index, field)

  defp put_unchanged_held_back(walked, index, field, false),
    do: delete_member(walked, :held_back, index, field)

  defp fills_unchanged?(%{unchanged: values} = entry, fill, context) do
    cond do
      Map.has_key?(entry["new_data"] || %{}, fill.field) -> false
      fill.nulls_only -> Map.fetch(values, fill.field) == {:ok, nil}
      true -> Fill.reads_gone_field?(fill, %{entry | "new_data" => values}, context)
    end
  end

  defp put_fill({entry, index}, walked, {fill, new_data, value, read}, context) do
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

    put_value({entry, index}, landed, fill.field, new_data, value)
  end

  # A field the write didn't send under its name has nothing of the write's to answer with if it goes
  # later. One it sent still is based on the revision the write knew.
  defp put_value({entry, index}, walked, field, new_data, value) do
    filled = Map.put(entry, "new_data", Map.put(new_data, field, value))

    if sent?(walked, index, new_data, field) do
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
  # value of, or an amount moving one, no cast took. One that only holds such a value is there as uncast too,
  # for a fill to tell that the value may have lost to a newer edit. What's recorded of a field doesn't say
  # which of a value and an amount it's for, so one with both isn't.
  defp unreadable(walked, {entry, index}) do
    unfilled = Map.get(walked.unfilled, index, MapSet.new())

    if is_map(entry) do
      [moved, set] =
        for part <- ["attribute_ops", "new_data"] do
          entry[part]
          |> part_fields()
          |> Enum.filter(&uncast?(walked, index, &1))
        end

      only_set = for field <- set -- moved, field not in unfilled, do: {:uncast, field}

      [moved, set, only_set]
      |> Enum.concat()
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
  # fill reads that no current write can. When only nils are filled, that's only when it settles the field,
  # which `Hologram.WriteBatch.Translation.Fill.value/3` tells from the oplog.
  defp fill_data(%{"op" => "create"} = entry, fill, _context) do
    case Map.get(entry, "new_data", %{}) do
      %{} = new_data ->
        if (fill.nulls_only and Map.get(new_data, fill.field) == nil) or
             not Map.has_key?(new_data, fill.field),
           do: new_data

      _malformed ->
        nil
    end
  end

  defp fill_data(%{"op" => "update", "new_data" => %{} = new_data} = entry, fill, context) do
    cond do
      fill.nulls_only and Map.has_key?(new_data, fill.field) and new_data[fill.field] == nil ->
        new_data

      Map.has_key?(new_data, fill.field) or (fill.nulls_only and context.log == nil) ->
        nil

      Fill.reads_gone_field?(fill, entry, context) ->
        new_data

      true ->
        nil
    end
  end

  defp fill_data(_entry, _fill, _context), do: nil

  # A field of a name the write sent another field under, renamed or deleted since, is none it sent.
  defp sent?(walked, index, new_data, field),
    do: Map.has_key?(new_data, field) and not filled?(walked, index, field)

  # A filled field was written by no one the write knew of, so it is based on no revision.
  defp drop_revision(%{"base_revisions" => %{} = revisions} = entry, field) do
    Map.put(entry, "base_revisions", Map.delete(revisions, field))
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
  # the fields its fill read that the write sent, and what a field filled before held itself. A nil moved from
  # another row still holds what it was sent as.
  defp put_hold(walked, _index, _label, _field, []), do: walked

  defp put_hold(walked, index, label, field, read) do
    moved =
      if filled?(walked, index, field), do: MapSet.new(), else: moved_holds(walked, index, field)

    held =
      Enum.reduce(read, moved, fn name, acc ->
        MapSet.union(acc, holds_of(walked, index, label, name))
      end)

    put_in(walked.holds[index], Map.put(walked.holds[index] || %{}, field, held))
  end

  defp moved_holds(walked, {:moved, _source, _label, _id} = key, field) do
    walked.holds
    |> Map.get(key, %{})
    |> Map.get(field, MapSet.new())
  end

  defp moved_holds(_walked, _key, _field), do: MapSet.new()

  # What a fill of the given write holds of what the write sent.
  defp held_by(walked, {entry, key} = write, fill, read, context) do
    Enum.reduce(read, made_holds(walked, write, fill, context), fn name, acc ->
      MapSet.union(acc, holds_of(walked, key, type_label(entry), name))
    end)
  end

  # What a fill reading another row holds of what its write sent: a write and the rows made for it are of
  # one write, so what one of them has of it, a fill of another can read there.
  defp made_holds(walked, {entry, key}, fill, context) do
    related =
      if MapSet.size(walked.made) == 0,
        do: [],
        else: Fill.related_reads(fill, entry["entity_id"], context)

    if related == [] do
      MapSet.new()
    else
      for {%{"op" => "create", "entity_id" => id} = other_entry, other} <- walked.writes,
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

  # The fields of a write holding a value a fill made from what the oplog says, under their current names.
  defp put_logged(walked, index, field, true), do: put_member(walked, :logged, index, field)

  defp put_logged(walked, index, field, false), do: delete_member(walked, :logged, index, field)

  defp put_unfilled(walked, index, field), do: put_member(walked, :unfilled, index, field)

  defp put_member(walked, key, index, field) do
    update_in(walked[key][index], &MapSet.put(&1 || MapSet.new(), field))
  end

  # A field a step gives a value to, or deletes, is no reason to refuse the write either.
  defp forget_unfilled(walked, index, field) do
    walked
    |> delete_member(:unfilled, index, field)
    |> delete_member(:unfillable, index, field)
    |> delete_member(:held_back, index, field)
    |> delete_member(:left_out, index, field)
    |> delete_member(:unsettled, index, field)
    |> forget_settled(index, field)
  end

  # A value given later is none its row's revision was weighed for.
  defp forget_settled(%{settled: settled} = walked, index, field)
       when is_map_key(settled, index),
       do: update_in(walked.settled[index], &Map.delete(&1, field))

  defp forget_settled(walked, _index, _field), do: walked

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
    |> delete_member(:logged, index, field)
    |> delete_member(:logged, index, {:unchanged, field})
    |> delete_member(:held_back, index, {:unchanged, field})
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
        %{"new_data" => new_data} when is_map_key(new_data, to) -> {write, acc}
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
    |> move_member(:logged, index, from, to)
    |> move_member(:logged, index, {:unchanged, from}, {:unchanged, to})
    |> move_member(:unfilled, index, from, to)
    |> move_member(:unfillable, index, from, to)
    |> move_member(:held_back, index, from, to)
    |> move_member(:held_back, index, {:unchanged, from}, {:unchanged, to})
    |> move_member(:left_out, index, from, to)
    |> move_member(:unsettled, index, from, to)
    |> move_key(:holds, index, from, to)
    |> move_key(:settled, index, from, to)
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
      model.entity_types
      |> Map.fetch!(entity_type)
      |> Map.fetch!(:attributes)
      |> List.keyfind!(name, 0)

    {type, opts}
  end

  defp grant_data(%{"entity_type" => @grant_label} = entry) do
    case Map.get(entry, values_part(entry)) do
      %{} = grant -> grant
      _absent -> %{}
    end
  end

  defp grant_data(_entry), do: %{}

  # The part of the write holding the values it states: a revocation states the grant it takes,
  # every other write what it sets.
  defp values_part(%{"op" => "delete", "entity_type" => @grant_label}), do: "old_data"

  defp values_part(_entry), do: "new_data"

  # The updates' values of a field the step deletes go to the rows they live in now (see `Moved`), before
  # the field leaves the writes.
  defp move_values(walked, label, field, post_model) do
    case Map.fetch(walked.moves.deletes, walked.step) do
      {:ok, route} ->
        context = %{
          actor_id: walked.actor_id,
          current: walked.current,
          later: walked.later,
          model: post_model
        }

        last_values = last_values(walked, {label, field}, route, post_model)

        {writes, moved} =
          Enum.reduce(
            walked.writes,
            {[], walked},
            &move_write_value(&1, &2, {label, field, route, last_values}, context)
          )

        %{moved | writes: Enum.reverse(writes)}

      :error ->
        walked
    end
  end

  # The last value of the field the batch gives the row of each write of the type, by the write's key, as
  # a fill spells it. The field it moved to has the same type.
  defp last_values(walked, {label, field}, route, model) do
    type = field_type(model, route.target, route.field)

    for {{^label, _id}, lives} <- batch_rows(walked),
        life <- lives,
        {:ok, last_value} <- [BatchRows.fetch_set(life, field)],
        {_entry, key, _unreadable} <- life.changes,
        into: %{},
        do: {key, {:ok, filled_spelling(last_value, type)}}
  end

  # A reference is no attribute.
  defp field_type(model, entity_type, field) do
    Enum.find_value(model.entity_types[entity_type].attributes, :id, fn {name, type, _opts} ->
      if Atom.to_string(name) == field, do: type
    end)
  end

  # A browser sends the float 2.0 as 2, which a fill gives as 2.0.
  defp filled_spelling(value, type) do
    case Codec.decode_wire(value, type) do
      {:ok, decoded} -> Codec.encode_wire(decoded, type)
      :error -> value
    end
  end

  defp move_write_value(
         {entry, key} = write,
         {done, walked},
         {label, field, route, last_values},
         context
       ) do
    with true <- is_map(entry) and type_label(entry) == label,
         true <- movable?(write, walked, field),
         {:ok, ids} <- Moved.target(write, done, route, context),
         false <-
           left_since?(way(walked, key).log || walked.edits_log, entry["stamp"], route.fills, ids) do
      move_value(write, {done, walked}, {field, route, last_values}, List.last(ids))
    else
      _not_moved -> {[write | done], walked}
    end
  end

  # The value `most_common` gave a row counts as newer than the edit when a row stopped pointing at that one
  # in between.
  defp left_since?(nil, _stamp, _fills, _ids), do: false

  defp left_since?(log, stamp, fills, ids) do
    fills
    |> Enum.zip(ids)
    |> Enum.any?(fn {fill, id} -> fill != nil and Past.left_since?(log, fill, id, stamp) end)
  end

  # A value a fill gave is one to move when it holds something the write sent, and no other row may tell of
  # a hidden one, or get one held back.
  defp movable?({%{"op" => "update", "new_data" => %{} = new_data} = entry, key}, walked, field)
       when is_map_key(new_data, field) do
    not call_marker?(entry) and field not in Map.get(walked.hidden, key, MapSet.new()) and
      not held_back?(walked, key, field) and
      walked
      |> holds_of(key, type_label(entry), field)
      |> Enum.any?()
  end

  defp movable?(_write, _walked, _field), do: false

  # The writes done are the last one first. A row the write made itself takes the value, unless it was made
  # from it. One made for an earlier write was made from the last value of the batch, so it needs none of
  # those before that one either, which could only be refused. No row the batch made takes a value a newer
  # edit had replaced, which it was made without.
  defp move_value({entry, key} = write, {done, walked}, {field, route, last_values}, id) do
    label = Codec.encode_enum_value(route.target)
    held = holds_of(walked, key, type_label(entry), field)
    made = Enum.find(done, &made_for?(&1, {label, id}, arrival(key)))
    made_before = made_with(done, walked, {label, id, route.field}, last_values[key])

    {put_done, put_walked} =
      cond do
        made != nil and holds?(walked, made, route.field, held) ->
          {done, walked}

        outdated?(walked, key, held) and Enum.any?(done, &made?(&1, {label, id})) ->
          {done, walked}

        made_before != nil ->
          {done, put_shared(walked, made_before, route.field, {arrival(key), held})}

        true ->
          target =
            made || moved_before(done, key, label, id) || moved_update(entry, key, label, id)

          put_moved(target, write, {done, walked}, {field, route.field}, held)
      end

    moved =
      put_walked
      |> put_read_names(arrival(key), held)
      |> Map.update!(:relocated, &MapSet.put(&1, key))

    {[write | put_done], moved}
  end

  defp made_for?({_entry, key} = write, row, index),
    do: made?(write, row) and arrival(key) == index

  defp made?(
         {%{"op" => "create", "entity_type" => label, "entity_id" => id}, key},
         {label, id}
       ),
       do: is_tuple(key)

  defp made?(_write, _row), do: false

  # The key of the row the batch makes with the last value it has for the field, when no other write sets
  # the field so far. One held back isn't in the row once it's made.
  defp made_with(done, walked, {label, id, field}, last_value) do
    setting =
      for {%{"entity_id" => ^id, "entity_type" => ^label, "new_data" => %{^field => value}} =
             entry, key} <- done,
          do: {entry["op"], key, {:ok, value}}

    case setting do
      [{"create", key, ^last_value}] when is_tuple(key) ->
        if not held_back?(walked, key, field), do: key

      _set_otherwise ->
        nil
    end
  end

  # The row made for an earlier write holds what the given one sent too, as long as it's made and has the
  # field, so the names are kept with the field, beside those of the write it was made for.
  defp put_shared(walked, made_key, field, {index, names}),
    do: put_held(walked, made_key, field, MapSet.new(names, &{index, &1}))

  # The links of a widened reference share the key of the update they came of.
  defp moved_before(done, key, label, id) do
    Enum.find(done, &match?({%{"op" => "update"}, {:moved, ^key, ^label, ^id}}, &1))
  end

  defp holds?(walked, {_entry, key}, field, names) do
    MapSet.subset?(names, MapSet.new(made_from(walked, key, field)))
  end

  defp outdated?(walked, key, names) do
    MapSet.subset?(names, Map.get(walked.outdated, arrival(key), MapSet.new()))
  end

  defp moved_update(entry, key, label, id) do
    update =
      entry
      |> Map.take(["op", "stamp"])
      |> Map.merge(%{"entity_id" => id, "entity_type" => label, "new_data" => %{}})

    {update, {:moved, key, label, id}}
  end

  # Puts the value the write has under the one field under the other in the target, which is put last among
  # the writes done when it isn't one of them.
  defp put_moved({target, target_key} = write, {entry, key}, {done, walked}, {from, to}, held) do
    put = {put_moved_value(target, entry, from, to), target_key}

    done =
      case Enum.find_index(done, &(&1 == write)) do
        nil -> [put | done]
        place -> List.replace_at(done, place, put)
      end

    walked =
      walked
      |> forget_unfilled(target_key, to)
      |> put_held(target_key, to, held)
      |> then(&if target["op"] == "create", do: put_filled(&1, target_key, to), else: &1)
      |> copy_uncast(key, from, target_key, to)
      |> copy_unsettled(key, from, target_key, to)
      |> put_logged(target_key, to, from in Map.get(walked.logged, key, []))

    {done, walked}
  end

  # A row made for the write has no value the moved one is based on.
  defp put_moved_value(%{"op" => "create"} = target, entry, from, to),
    do: put_in(target["new_data"][to], entry["new_data"][from])

  defp put_moved_value(target, entry, from, to) do
    target
    |> put_part("new_data", to, entry["new_data"][from])
    |> put_moved_revision(entry, from, to)
    |> put_moved_old_data(entry, from, to)
  end

  defp put_moved_revision(target, entry, from, to) do
    case entry do
      %{"base_revisions" => %{^from => revision}} ->
        put_part(target, "base_revisions", to, revision)

      _no_base_revision ->
        target
    end
  end

  defp put_moved_old_data(target, entry, from, to) do
    case entry do
      %{"old_data" => %{^from => target_id}} when target_id == nil or is_binary(target_id) ->
        put_part(target, "old_data", to, target_id)

      _not_named ->
        target
    end
  end

  defp put_part(entry, part, field, value),
    do: Map.update(entry, part, %{field => value}, &Map.put(&1, field, value))

  # A value that didn't settle its field can't settle one of the other row either.
  defp copy_unsettled(walked, key, from, target_key, to) do
    if from in Map.get(walked.unsettled, key, []),
      do: put_member(walked, :unsettled, target_key, to),
      else: walked
  end

  # A value no cast took is as wrong in the other row.
  defp copy_uncast(walked, key, from, target_key, to) do
    case walked.uncast do
      %{^key => %{^from => violations}} ->
        uncast =
          walked.uncast
          |> Map.get(target_key, %{})
          |> Map.put(to, violations)

        put_in(walked.uncast[target_key], uncast)

      _cast ->
        walked
    end
  end

  # A reference leaves with the target it was before the write.
  defp take_reference({entry, index}, walked, label, field),
    do: take_field({drop_old_data(entry, field), index}, walked, label, field)

  # Only an update names a previous target, of a reference it sets, and any that isn't text or nil
  # is left, with one named by any other write, for the parse to refuse.
  defp drop_old_data(
         %{"op" => "update", "new_data" => new_data, "old_data" => targets} = entry,
         field
       )
       when is_map_key(new_data, field) and is_map_key(targets, field) do
    case targets do
      %{^field => target_id} when target_id == nil or is_binary(target_id) ->
        Map.put(entry, "old_data", Map.delete(targets, field))

      _malformed ->
        entry
    end
  end

  defp drop_old_data(entry, _field), do: entry

  # The field leaves the write's values, amounts and revisions, and what the write carried of it
  # goes with the answer, as the write sent it.
  defp take_field({entry, index}, walked, label, field) do
    spelled = spelled(walked, label, field)
    original = original(walked, index)

    untranslated_values =
      Enum.reduce(["attribute_ops", "new_data"], %{}, fn part, acc ->
        case Map.get(entry, part) do
          %{^field => value} -> put_sent(acc, part, spelled, sent(original, part, spelled, value))
          _absent -> acc
        end
      end)

    taken =
      Enum.reduce(
        ["attribute_ops", "base_revisions", "new_data", :unchanged],
        entry,
        fn part, acc ->
          case Map.get(acc, part) do
            fields when is_map(fields) -> Map.put(acc, part, Map.delete(fields, field))
            _absent -> acc
          end
        end
      )

    # What a fill read went into the field it filled, and a field a fill gave a write that didn't
    # carry it holds nothing the write sent.
    read = Map.get(walked.read, index, MapSet.new())

    {taken_read, reported} =
      Map.split_with(untranslated_values, fn {name, _value} -> name in read end)

    filled? = filled?(walked, index, field)

    walked =
      walked
      |> put_taken_read(index, if(filled?, do: %{}, else: taken_read))
      |> put_untranslated_values(index, reported)
      |> forget_field(index, field)

    {{taken, index}, walked}
  end

  # The write as the batch sent it, which one that came of another has none of.
  defp original(_walked, key) when is_tuple(key), do: %{}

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

  defp put_sent(untranslated_values, "attribute_ops", spelled, sent),
    do: Map.put(untranslated_values, "$attribute_ops", %{spelled => sent})

  defp put_sent(untranslated_values, "new_data", spelled, sent),
    do: Map.put(untranslated_values, spelled, sent)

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
        put_untranslated_values(walked, index, target)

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
    do: %{spelled => sent(original, "new_data", spelled, entry["target_id"])}

  defp sent_target(_removal, %{"op" => "update", "new_data" => %{} = new_data}, spelled)
       when :erlang.map_get(spelled, new_data) == nil,
       do: %{spelled => nil}

  defp sent_target(_removal, _no_nil_sent, _spelled), do: %{}

  # A create or an update setting the reference sets it through an edge of its own right after it,
  # joined to its call, unless a fill gave it to a create. The rows at rest moved their reference into
  # the set, so a link is added beside it, and only the target an update says the reference was is
  # removed from it. With neither a target nor a previous one named, a reference set to nil has no edge
  # to become, and is left out.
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

  # A nil held back that becomes no edge leaves nothing for `take_held_back/1` to find, so it's taken out here.
  defp widen_write({entry, key} = write, walked, %{field: field} = widen) do
    edges = reference_edges(write, walked, widen)

    if edges in [nil, []] and held_back?(walked, key, field) and
         match?(%{"op" => "update", "new_data" => %{^field => nil}}, entry) do
      {taken, walked} =
        take_held_back(field, {write, put_held_back_nil(walked, write, field)}, %{})

      {[taken], walked}
    else
      widen_write(write, walked, edges, widen)
    end
  end

  # What the walk knows of the reference is known of the links from here on.
  defp widen_write({entry, index} = write, walked, edges, %{field: field, label: label} = widen) do
    links = {:links, widen.name}

    case edges do
      nil ->
        unfilled? = field in Map.get(walked.unfilled, index, MapSet.new())
        {taken, walked} = take_reference(write, walked, label, field)

        {[taken], if(unfilled?, do: put_unfilled(walked, index, links), else: walked)}

      edges ->
        taken =
          entry
          |> drop_old_data(field)
          |> Map.update!("new_data", &Map.delete(&1, field))
          |> drop_revision(field)

        walked =
          walked
          |> move_field_at(index, field, links)
          |> put_widened(entry, index)
          |> put_unwritten_clear(index, spelled(walked, label, field), edges, links)

        {[{taken, index} | Enum.map(edges, &{&1, index})], walked}
    end
  end

  # The edges the write's reference becomes, or nil when nothing it carries is one's to write.
  # Neither target is read here, so one that's no id reaches the parse as an edge's. The link of a
  # reference a fill gave a create isn't joined to it, as its create rule covered no such reference.
  defp reference_edges(
         {%{"op" => "create", "new_data" => %{} = new_data} = entry, key},
         walked,
         %{field: field} = widen
       ) do
    case new_data do
      %{^field => target_id} when target_id != nil ->
        link = edge("add_relationship", entry, target_id, widen)

        if sent_reference?(walked, key, entry, field, target_id),
          do: [Map.put(link, "same_call", true)],
          else: [link]

      _not_setting_it ->
        nil
    end
  end

  defp reference_edges(
         {%{"op" => "update", "new_data" => %{} = new_data} = entry, _key},
         _walked,
         %{field: field} = widen
       ) do
    case {new_data, Map.get(entry, "old_data")} do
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

  defp reference_edges(_write, _walked, _widen), do: nil

  # Made at the moment of the write it comes from, so it carries that write's stamp.
  defp edge(op, entry, target_id, %{label: label, name: name}) do
    %{
      "op" => op,
      "entity_type" => label,
      "entity_id" => entry["entity_id"],
      "relationship" => name,
      "stamp" => entry["stamp"],
      "target_id" => target_id
    }
  end

  # An update isn't dropped for its edges when the parse has its marker to refuse.
  defp put_widened(walked, entry, index) do
    if call_marker?(entry),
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
  # it was given no value of. A write that came of another sent nothing.
  defp put_untranslated_values(walked, key, _values) when is_tuple(key), do: walked

  defp put_untranslated_values(walked, index, values) do
    outdated = Map.get(walked.outdated, index, MapSet.new())
    {superseded, values} = Map.split_with(values, fn {name, _value} -> name in outdated end)
    walked = put_superseded(walked, index, Map.keys(superseded))

    case elem(walked.originals, index) do
      %{"op" => "create"} ->
        put_values(walked, index, Map.reject(values, fn {_name, value} -> value == nil end))

      _other ->
        put_values(walked, index, values)
    end
  end

  # The fields of the given write's row a fill found replaced by a newer edit, by the names the write setting
  # each sent it, or what it was made from, under. Each goes with the answer unless something holding it lands.
  defp put_outdated(walked, _write, []), do: walked

  defp put_outdated(walked, {entry, _key}, fields) do
    Enum.reduce(fields, walked, fn {field, key}, acc ->
      put_outdated_names(acc, key, sent_names(acc, {entry, key}, field))
    end)
  end

  defp put_outdated_names(walked, key, names),
    do:
      update_in(
        walked.outdated[arrival(key)],
        &MapSet.union(&1 || MapSet.new(), MapSet.new(names))
      )

  defp put_superseded(walked, _index, []), do: walked

  defp put_superseded(walked, index, names) do
    position = Integer.to_string(index)

    %{
      walked
      | superseded: Map.update(walked.superseded, position, names, &Enum.uniq(&1 ++ names))
    }
  end

  defp sent_names(walked, {entry, key}, field) do
    walked
    |> holds_of(key, type_label(entry), field)
    |> Enum.filter(&is_binary/1)
  end

  defp put_unwritten(walked, index, values) do
    position = Integer.to_string(index)

    %{
      walked
      | unwritten: Map.update(walked.unwritten, position, values, &Map.merge(&1, values))
    }
  end

  # An update setting a reference becomes no edge only when it sets nil over nil.
  defp put_unwritten_clear(walked, {:moved, _source, _label, _id} = key, _spelled, [], links) do
    index = arrival(key)

    case original(walked, index) do
      %{"new_data" => %{} = new_data} ->
        put_unwritten(walked, index, Map.take(new_data, made_from(walked, key, links)))

      _not_sent ->
        walked
    end
  end

  defp put_unwritten_clear(walked, index, spelled, [], _links) do
    case original(walked, index) do
      %{"new_data" => %{^spelled => sent}} -> put_unwritten(walked, index, %{spelled => sent})
      _not_sent -> walked
    end
  end

  defp put_unwritten_clear(walked, _index, _spelled, _edges, _links), do: walked

  defp put_values(walked, _index, values) when values == %{}, do: walked

  defp put_values(walked, index, values) do
    untranslated_values =
      Map.update(walked.untranslated_values, Integer.to_string(index), values, fn current ->
        Map.merge(current, values, fn
          "$attribute_ops", current_ops, ops -> Map.merge(current_ops, ops)
          _field, _current_value, value -> value
        end)
      end)

    %{walked | untranslated_values: untranslated_values}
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
  defp relabel_grant(entry, column, from, to, scoped?) do
    grant = grant_data(entry)

    if grant[column] == from and scoped?.(grant) do
      relabeled = Map.put(grant, column, to)
      relabeled_entry = Map.put(entry, values_part(entry), relabeled)

      old_id = grant_id(grant)

      case entry do
        %{"entity_id" => ^old_id} when old_id != nil ->
          %{relabeled_entry | "entity_id" => grant_id(relabeled)}

        _not_derived ->
          relabeled_entry
      end
    else
      entry
    end
  end

  # The derivation reads the number an id spells, and raises on text that spells none.
  defp grant_id(%{"user_id" => user_id, "role" => role} = grant)
       when is_binary(user_id) and is_binary(role) do
    entity_type = grant["entity_type"]
    entity_id = grant["entity_id"]

    if Validator.attribute_value_valid?(user_id, :id) and
         (entity_id == nil or Validator.attribute_value_valid?(entity_id, :id)) and
         (entity_type == nil or is_binary(entity_type)) do
      RoleGrant.derive_id_from_labels(user_id, entity_type, entity_id, role)
    end
  end

  defp grant_id(_grant), do: nil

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
    Enum.reduce(
      ["attribute_ops", "base_revisions", "new_data", "old_data", :unchanged],
      entry,
      fn part, acc ->
        case Map.get(acc, part) do
          fields when is_map(fields) -> Map.put(acc, part, rename_key(fields, from, to))
          _absent -> acc
        end
      end
    )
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
    model.entity_types
    |> Map.fetch!(entity_type)
    |> Map.fetch!(:relationships)
    |> Enum.any?(fn {relationship, type, _opts} -> relationship == name and is_list(type) end)
  end

  defp type_label(%{"entity_type" => label}) when is_binary(label), do: label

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
