defmodule Hologram.Sync.Live do
  @moduledoc false

  # What the dispatcher hands each batch of changes it reads: which rows the batch may have changed
  # for anyone - the rows it wrote, both ends of every pair it added or removed, and the rows whose
  # read access or verdicts it moved without writing them (see `Hologram.Sync.Search`) - who of the
  # users with a sync session on this node may read each of them now (see
  # `Hologram.Sync.Recheck`), and the pairs those rows are at an end of, which state their sets.
  # Asked once per batch for every user at once, whatever the number of sessions, and handed to
  # each session as the part that is its user's.
  #
  # What a session makes of its part - which rows its client is sent, changed or told to drop - is
  # the session's, since only it knows what its client holds.

  alias Hologram.Auth
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Oplog
  alias Hologram.DB.QueryCache
  alias Hologram.Entity.Model
  alias Hologram.Policy
  alias Hologram.Policy.Edges
  alias Hologram.Reflection
  alias Hologram.Sync.PackedIds
  alias Hologram.Sync.Pot
  alias Hologram.Sync.Recheck
  alias Hologram.Sync.Search
  alias Hologram.Sync.Sessions

  @entity_ops [:create, :delete, :update]

  @pair_ops [:add_relationship, :delete_relationship]

  @written_ops [:create, :update]

  # The most rows of one type one recheck statement asks about. A batch has no bound of its own - a
  # bulk write, or one change reaching many rows - and the statement can test every id it is given
  # against every user, so past this the type is asked about in several. Policy, not a derived
  # figure: it trades statements per batch against the time one statement takes before the driver
  # gives up on it.
  @recheck_chunk_size 5_000

  @type part :: %{
          checked: %{module => binary},
          final_seq: non_neg_integer,
          log_seq: non_neg_integer,
          moved: %{module => binary},
          overtaking_seqs: %{String.t() => non_neg_integer},
          own_creates: %{String.t() => %{module => binary}},
          own_seqs: %{String.t() => non_neg_integer},
          pair_effects: %{{module, atom, module} => binary},
          pairs: %{{module, atom, module} => binary},
          place: Oplog.place(),
          readable: %{module => %{String.t() => struct}},
          seq_range: {non_neg_integer, non_neg_integer},
          synced_types: list(module),
          verdicts: %{module => %{String.t() => %{String.t() => boolean}}},
          whole_types: list(module),
          written: %{String.t() => MapSet.t(String.t())}
        }

  # The highest seq sent and the ranges below it not sent: every other seq at or below it has gone
  # out, or never will.
  @type sent :: {non_neg_integer, list({pos_integer, pos_integer})}

  @doc """
  Returns, for each user of the given sessions, what the given effects of one batch, read from the
  given place, mean for that user: keyed by the user as `Hologram.Sync.Sessions.list/0` names them,
  nil for an anonymous one. A batch holds at least one effect.

  Every part shares what the batch is about, whoever reads it:

  - `place` - where the batch was read from, which is what a frame built from it may claim a client
    has reached
  - `seq_range` - the lowest and the highest of the batch's seqs
  - `final_seq` - the seq of the final limit the batch was read under, the given one or else the
    place's: every effect at or below it is in this batch or went out before it, so a client told
    the batch holds every row numbered at or below it, and a number above it in the rows may still
    be passed by a save that hasn't ended (see `Hologram.Sync.Dispatcher`)
  - `log_seq` - the highest seq in the log as the part was read (see
    `Hologram.DB.Oplog.last_seq/0`): every logged change in its rows, pairs and verdicts is at or
    below it
  - `checked` - every row the batch may have changed for anyone, per entity type: its own ids, both
    ends of each pair, and the rows the backwards search reaches along the given edges - the read
    rules', and the verdicts' in a build checking permissions on the client - packed (see
    `Hologram.Sync.PackedIds.pack/1`). A checked row missing from `readable` is one the user may
    not read now, or one that is gone. Packed because it goes to every session: a binary that size
    is shared between the processes it is sent to, where a set of ids is copied into each of them.
  - `moved` - the checked rows whose read access the batch may have moved, per entity type, packed:
    the rows the backwards search reached, and the batch's own rows it created, deleted, or updated
    on an attribute their type's read rule reads. The only rows a client can have lost without its
    session knowing it held them (see `Hologram.Sync.Session`): a row the batch only renamed
    reads as it did, and a pair moves only the rows whose rules read its set, which the search
    reaches
  - `pair_effects` - the pairs the batch added or removed, once however many times it moved each,
    keyed by `{source type, relationship name, target type}`, the name an atom, each pair packed as
    its source id and its target id (see `Hologram.Sync.PackedIds.pack_pairs/1`)
  - `pairs` - every pair as it stands now that has a checked row at either end, keyed and packed
    the same way (see `pairs_touching/2`): what a row's sets are, whether a pair the batch moved is
    there now, and the pairs filed under other rows that a row arriving or leaving changes
  - `own_creates` - per replica, the rows its batches among the effects created, per entity type,
    packed: its client files them on its own once their batch is confirmed, so a session tells its
    client to drop the ones its user may not read, though it never told the client of them (see
    `Hologram.Sync.Pot.decide/3`)
  - `own_seqs` - per replica, the highest sequence number among the batches of it the effects came
    from
  - `overtaking_seqs` - per replica, the highest sequence number among its batches with an entry
    the effects' read may not have seen: above the given seq or in the given ranges below it, or
    above the place without them, read in the same snapshot as the rows (see
    `Hologram.DB.Oplog.replica_seqs_after/2`). The rows are read after the effects, so they can
    hold a replica's batch the effects don't, also one with entries below the effects' highest: a
    batch holds the effects above the final limit that had committed, and a save running then can
    commit into the seqs between them before the rows are read. The dispatcher gives the highest seq
    it sent and the ranges below it it didn't (see `Hologram.Sync.Dispatcher`), so the read costs
    what came after and a probe per range, not all that was written above a limit a long save holds
    back.
    What the rows have applied of a replica's writes is the higher of this and `own_seqs` (see
    `Hologram.Sync.Session`)
  - `synced_types` - the given synced types, which decided what was asked about, so whoever reads
    the part judges it by the same ones

  And what is the user's own:

  - `readable` - the checked rows the user may read, as they stand now, keyed by id per entity type,
    with an empty map for a checked type the user may read none of
  - `verdicts` - the server's verdicts for the user on the readable rows of each type the server
    sends verdicts on (see `Hologram.Policy.verdict_operations/1`), keyed by id per entity type -
    what `Hologram.Sync.Frame.row_verdicts/2` answers for the user and the row, read in the batch's
    recheck (see `Hologram.Sync.Recheck`), so no session works one out for a batch's rows - with an
    empty map for such a type the user may read none of. In a build checking permissions on the
    client, every readable checked row of such a type has them: given the verdicts' edges, the
    backwards search finds the rows whose verdicts the batch may have moved together with those
    whose read access it may have
  - `written` - per readable row, the names of the attributes the batch's creates and updates
    wrote, as the log spells them - all a patch needs, and only for a row a patch can go out for.
    The rows are read after the effects, so one can already carry the number of a later batch. For
    such a row of a lazy type (`sync_mode: :lazy`) it names every attribute: a client coming back
    presents the number it holds of the row (see `Hologram.Sync.Pot.verify/5`), and is taken to hold
    the values that go with it
  - `whole_types` - the entity types the batch may have moved every row of for the user, which no
    row by row list can name: a grant change does it for its holder, and one that reaches too many
    rows of a lazy type does it for every user (see `Hologram.Sync.Search.candidates/2`)

  Only the given synced types are asked about: a row of another type is never sent, and the
  backwards search follows only the edges of synced types. An effect of an entity type this node
  does not know is passed over, as the search passes it over - bar the batch it came from, which
  still counts towards its replica's number. The search, the recheck, the pairs, the batches
  that overtook the effects and the log's last seq are read in one snapshot, so they agree on what
  the tables hold.
  """
  @spec parts(
          list(map),
          list({pid, String.t() | nil}),
          Edges.t(),
          list(module),
          Oplog.place(),
          sent | nil,
          non_neg_integer | nil
        ) :: %{(String.t() | nil) => part}
  def parts(effects, sessions, edges, synced_types, place, sent \\ nil, final_seq \\ nil) do
    {:ok, parts} =
      Connection.snapshot(fn ->
        parts_now(effects, sessions, edges, synced_types, place, sent, final_seq)
      end)

    parts
  end

  @doc """
  Returns the part of the given effects that is the given user's, as `parts/7` works it out for a
  session of that user - what a returning client's catch-up decides each chunk of its gap with. The
  user is put into the spelling the node's sessions are listed by (see
  `Hologram.Auth.canonical_id/1`).

  Its `overtaking_seqs` are of the batches with an entry above the given seq rather than above the
  place. The gap holds every effect committed when it was read, so a save with entries below the
  chunk's highest can have been running then, and commit before the chunk's rows are read - and the
  rows hold it. And a chunk can end inside a save, whose batches with effects only in a later chunk
  the rows hold too.

  Its `final_seq` is the place's: a gap's chunks are told in order, and every effect at or below a
  place at or below the edge the gap was read after had committed when the gap was read.
  """
  @spec part(
          list(map),
          String.t() | nil,
          %{{module, atom} => list(tuple)},
          list(module),
          Oplog.place(),
          non_neg_integer
        ) :: part
  def part(effects, user_id, edges, synced_types, place, overtaken_above) do
    {:ok, part} =
      Connection.snapshot(fn ->
        part_now(effects, user_id, edges, synced_types, place, overtaken_above)
      end)

    part
  end

  @doc """
  Reads what `part/6` reads in whatever transaction the caller is in, which agrees with itself only
  when that transaction reads every statement from one snapshot - what `part/6` opens.
  """
  @spec part_now(
          list(map),
          String.t() | nil,
          %{{module, atom} => list(tuple)},
          list(module),
          Oplog.place(),
          non_neg_integer
        ) :: part
  def part_now(effects, user_id, edges, synced_types, place, overtaken_above) do
    canonical_user_id = Auth.canonical_id(user_id)
    sessions = [{self(), canonical_user_id}]

    effects
    |> parts_now(sessions, edges, synced_types, place, {overtaken_above, []})
    |> Map.fetch!(canonical_user_id)
  end

  @doc """
  Reads what `parts/7` reads in whatever transaction the caller is in, which agrees with itself only
  when that transaction reads every statement from one snapshot - what `parts/7` opens. Given what
  was sent, the overtaking batches are the ones with an entry above its seq or in its ranges (see
  `part/6`) rather than above the place.
  """
  @spec parts_now(
          list(map),
          list({pid, String.t() | nil}),
          %{{module, atom} => list(tuple)},
          list(module),
          Oplog.place(),
          sent | nil,
          non_neg_integer | nil
        ) :: %{(String.t() | nil) => part}
  def parts_now(effects, sessions, edges, synced_types, place, sent \\ nil, final_seq \\ nil) do
    synced = MapSet.new(synced_types)
    pair_effects = pair_effects(effects, synced)

    # The rows a search finds are of the type whose edges it follows, so the edges of a type sync
    # never sends would only cost queries for rows thrown away after.
    synced_edges =
      Map.filter(edges, fn {{entity_type, _kind}, _edges} ->
        MapSet.member?(synced, entity_type)
      end)

    user_ids =
      sessions
      |> Enum.map(fn {_pid, user_id} -> user_id end)
      |> Enum.uniq()

    seq_range = seq_range(effects)

    searched = Search.candidates(effects, synced_edges)

    checked =
      effects
      |> own_rows(pair_effects)
      |> merge_rows(searched.rows)
      |> Map.filter(fn {entity_type, _ids} -> MapSet.member?(synced, entity_type) end)

    moved =
      effects
      |> moved_rows(synced_edges)
      |> merge_rows(searched.rows)
      |> Map.filter(fn {entity_type, _ids} -> MapSet.member?(synced, entity_type) end)

    rechecked = recheck(checked, user_ids)

    pairs = pairs_touching(checked, synced_types)

    {place_seq, _transaction_id, _at} = place
    {sent_through, unsent} = sent || {place_seq, []}
    overtaking_seqs = Oplog.replica_seqs_after(sent_through, unsent)

    shared = %{
      checked: Map.new(checked, fn {entity_type, ids} -> {entity_type, PackedIds.pack(ids)} end),
      final_seq: final_seq || place_seq,
      # Read last, so it covers everything read above also in a transaction that isn't one snapshot.
      log_seq: Oplog.last_seq(),
      moved: Map.new(moved, fn {entity_type, ids} -> {entity_type, PackedIds.pack(ids)} end),
      overtaking_seqs: overtaking_seqs,
      own_creates: own_creates(effects, synced),
      own_seqs: own_seqs(effects),
      pair_effects: pack_pair_effects(pair_effects),
      pairs: pairs,
      place: place,
      seq_range: seq_range,
      synced_types: synced_types
    }

    written = written(effects)

    Map.new(user_ids, fn user_id ->
      # Read once for the user rather than once for each row the batch checked.
      canonical_user_id = Auth.canonical_id(user_id)
      readable = readable_for(rechecked, canonical_user_id)

      part =
        Map.merge(shared, %{
          readable: readable,
          verdicts: verdicts_for(rechecked, readable, canonical_user_id),
          whole_types: whole_types_for(searched.whole_types, user_id),
          written: written_for(written, readable)
        })

      {user_id, part}
    end)
  end

  @doc """
  Returns the pairs, as they stand now, of every to-many whose source type and target type are both
  among the given synced types, that have one of the given rows at either end - per entity type, the
  ids of the rows. Keyed by `{source type, relationship name, target type}`, each relationship's
  pairs packed as their source id and their target id (see
  `Hologram.Sync.PackedIds.pack_pairs/1`). A relationship with no such pair is left out.

  Every pair a set of a synced type states is among them: a to-many is stated on its source, and
  the inverse of a to-many on its target, only when the other end's type is synced too (see
  `Hologram.Sync.Fill.term/2`). Read in whatever transaction the caller is in, one statement per
  relationship that a given row can be at an end of, whoever may read those rows.
  """
  @spec pairs_touching(%{module => Enumerable.t()}, list(module)) ::
          %{{module, atom, module} => binary}
  def pairs_touching(ids_by_type, synced_types) do
    synced = MapSet.new(synced_types)
    mapping = DB.mapping()

    relationships =
      for source_type <- synced_types,
          {name, [target_type], _opts} <- source_type.__relationships__(),
          MapSet.member?(synced, target_type),
          do: {source_type, name, target_type}

    # Encoded once per type rather than once per relationship it is an end of, and only for a type
    # at an end of one.
    encoded =
      ids_by_type
      |> Map.take(
        Enum.flat_map(relationships, fn {source, _name, target} -> [source, target] end)
      )
      |> Map.new(fn {entity_type, ids} ->
        {entity_type, Enum.map(ids, &Codec.encode(&1, :id))}
      end)

    for {source_type, name, target_type} <- relationships,
        source_ids = Map.get(encoded, source_type, []),
        target_ids = Map.get(encoded, target_type, []),
        source_ids != [] or target_ids != [],
        packed = read_pairs(mapping, source_type, name, source_ids, target_ids),
        packed != "",
        into: %{},
        do: {{source_type, name, target_type}, packed}
  end

  @doc """
  Hands the given effects, read from the given place under the given final limit, to every sync
  session on this node, each sent `{:live, part}` with its user's part of the batch (see
  `parts/7`). Given what was sent, the overtaking batches are the ones with an entry above its seq
  or in its ranges rather than above the place.

  Given no effects, each session is sent `{:final, final_seq}` instead: the limit moved in a round
  that read nothing, and every row numbered at or below it reached the sessions in batches before,
  so their clients can be told the numbers up to it are final.

  With no session on the node, nothing is read for them. In a build where no client checks
  permissions, the rows carry no verdicts, so the search follows only the read rules' edges.

  The batch is worked out once for all the sessions, and once more for the tabs of each older model
  that are given values read from related rows: a change of such a row concerns more rows for them
  (see `Hologram.Sync.Sessions.list/0`).
  """
  @spec route(list(map), Oplog.place(), sent | nil, non_neg_integer | nil) :: :ok
  def route(effects, place, sent \\ nil, final_seq \\ nil)

  def route([], {place_seq, _transaction_id, _at}, _sent, final_seq) do
    Enum.each(Sessions.list(), fn {pid, _user_id, _reads} ->
      send(pid, {:final, final_seq || place_seq})
    end)
  end

  def route(effects, place, sent, final_seq) do
    Sessions.list()
    |> Enum.group_by(
      fn {_pid, _user_id, reads} -> related_paths(reads) end,
      fn {pid, user_id, _reads} -> {pid, user_id} end
    )
    # The sessions with no such values first, which are nearly all of them, so that no older tab
    # makes them wait.
    |> Enum.sort_by(fn {paths, _sessions} -> paths != %{} end)
    |> Enum.each(fn {paths, sessions} ->
      # Read from the runtime's caches rather than derived per batch. A build where no client checks
      # permissions sends its rows without verdicts, so the search follows no verdicts' edges.
      edges = Edges.index(QueryCache.permission_checking?(), paths)
      parts = parts(effects, sessions, edges, QueryCache.synced_types(), place, sent, final_seq)

      Enum.each(sessions, fn {pid, user_id} ->
        send(pid, {:live, Map.fetch!(parts, user_id)})
      end)
    end)
  end

  # An id the log holds in a payload is stored as the write was given it, so it is put into the form
  # every id the log decodes has before it can be compared with one.
  defp canonical_id(id) do
    id
    |> Codec.encode(:id)
    |> Codec.decode(:id)
  end

  defp merge_rows(rows, more_rows) do
    Map.merge(rows, more_rows, fn _entity_type, ids, more_ids -> MapSet.union(ids, more_ids) end)
  end

  # The batch's own rows whose read access it may have moved: one it created or deleted, and one it
  # updated on an attribute its type's read rule reads - as the log spells the attribute, so nothing
  # read from it becomes an atom.
  defp moved_rows(effects, edges) do
    read_names =
      effects
      |> Enum.map(& &1.entity_type)
      |> Enum.uniq()
      |> Map.new(&{&1, own_read_names(edges, &1)})

    effects
    |> Enum.filter(&own_row_moved?(&1, read_names))
    |> Enum.group_by(& &1.entity_type, & &1.entity_id)
    |> Map.new(fn {entity_type, ids} -> {entity_type, MapSet.new(ids)} end)
  end

  # The rows each replica's batches created: the client's own creates, and the
  # grants a create hands its creator, whose ids the client works out the same way. Only of the
  # synced types, as every row a part names is.
  defp own_creates(effects, synced) do
    effects
    |> Enum.flat_map(fn
      %{entity_type: entity_type, op: :create, replica_id: replica_id} = effect
      when replica_id != nil ->
        if MapSet.member?(synced, entity_type),
          do: [{replica_id, entity_type, effect.entity_id}],
          else: []

      _effect ->
        []
    end)
    |> Enum.group_by(&elem(&1, 0), &{elem(&1, 1), elem(&1, 2)})
    |> Map.new(fn {replica_id, rows} ->
      by_type =
        rows
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
        |> Map.new(fn {entity_type, ids} -> {entity_type, PackedIds.pack(ids)} end)

      {replica_id, by_type}
    end)
  end

  defp own_read_names(edges, entity_type) do
    for {:attributes, names} <- Map.get(edges, {entity_type, :read}, []),
        name <- names,
        into: MapSet.new(),
        do: Atom.to_string(name)
  end

  defp own_row_moved?(%{op: op}, _read_names) when op in [:create, :delete], do: true

  defp own_row_moved?(
         %{entity_type: entity_type, new_data: new_data, old_data: old_data, op: :update},
         read_names
       )
       when is_map(new_data) do
    names = Map.get(read_names, entity_type, MapSet.new())

    :update
    |> written_names(new_data, old_data)
    |> Enum.any?(&MapSet.member?(names, &1))
  end

  defp own_row_moved?(_effect, _read_names), do: false

  defp own_rows(effects, pair_effects) do
    entity_rows =
      for %{entity_id: id, entity_type: entity_type, op: op} <- effects, op in @entity_ops do
        {entity_type, id}
      end

    pair_ends =
      Enum.flat_map(pair_effects, fn {source_type, source_id, _name, target_type, target_id} ->
        [{source_type, source_id}, {target_type, target_id}]
      end)

    entity_rows
    |> Enum.concat(pair_ends)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {entity_type, ids} -> {entity_type, MapSet.new(ids)} end)
  end

  # The batches an effect came from name their replica and number. An effect with none - a
  # command's write, a seed's, the framework's own - is nobody's.
  defp own_seqs(effects) do
    Enum.reduce(effects, %{}, fn
      %{replica_id: replica_id, write_batch_seq: seq}, seqs when replica_id != nil ->
        Map.update(seqs, replica_id, seq, &max(&1, seq))

      _effect, seqs ->
        seqs
    end)
  end

  # A pair is written under the to-many its source type declares, so the target is of the type that
  # to-many points at. One this build has no such to-many for - a peer running a newer model can
  # write one - moves nothing it can name. Neither does a pair with an end of a type sync never
  # sends: a set is only stated for targets of synced types, by either end (see
  # `Hologram.Sync.Fill.term/2`).
  defp pair_effects(effects, synced) do
    effects
    |> Enum.filter(fn effect ->
      effect.op in @pair_ops and is_map(Oplog.data(effect)) and
        MapSet.member?(synced, effect.entity_type)
    end)
    |> Enum.flat_map(fn %{entity_id: source_id, entity_type: source_type} = effect ->
      %{"relationship" => label, "target_id" => target_id} = Oplog.data(effect)

      with {name, target_type} <- to_many(source_type, label),
           true <- MapSet.member?(synced, target_type) do
        [{source_type, source_id, name, target_type, canonical_id(target_id)}]
      else
        _not_named -> []
      end
    end)
    |> Enum.uniq()
  end

  # What the values of a session's tab are read from. The lens of a tab from before a live reload
  # leads to a model that is no longer the current one, so it can name what is gone. Its session
  # stops at its next message (see `Hologram.Sync.Session`), whatever is in it.
  defp related_paths(nil), do: %{}

  defp related_paths({data_model_digest, paths}),
    do: if(data_model_digest == Model.digest(), do: paths, else: %{})

  defp recheck(checked, user_ids) do
    checked
    |> Enum.flat_map(fn {entity_type, ids} ->
      ids
      |> Enum.chunk_every(@recheck_chunk_size)
      |> Enum.map(&%{entity_type => &1})
    end)
    |> Enum.reduce(%{}, fn chunk, rechecked ->
      Map.merge(rechecked, Recheck.run(chunk, user_ids), fn _entity_type, rows, more_rows ->
        Map.merge(rows, more_rows)
      end)
    end)
  end

  defp pack_pair_effects(pair_effects) do
    pair_effects
    |> Enum.group_by(
      fn {source_type, _source_id, name, target_type, _target_id} ->
        {source_type, name, target_type}
      end,
      fn {_source_type, source_id, _name, _target_type, target_id} -> {source_id, target_id} end
    )
    |> Map.new(fn {key, pairs} -> {key, PackedIds.pack_pairs(pairs)} end)
  end

  # The store is read raw: which of these pairs a user may be told about is what the rows at their
  # ends decide. The given ids come encoded.
  # sobelow_skip ["SQL.Query"]
  defp read_pairs(mapping, source_type, name, source_ids, target_ids) do
    table =
      mapping
      |> Search.join_table(source_type, name)
      |> Search.qualified_table()

    statement =
      ~s|SELECT #{PackedIds.pairs_sql(~s|"source_id"|, ~s|"target_id"|)} FROM #{table} | <>
        ~s|WHERE "source_id" = ANY($1::uuid[]) OR "target_id" = ANY($2::uuid[])|

    {:ok, %Postgrex.Result{rows: [[packed]]}} =
      Connection.query(statement, [source_ids, target_ids])

    packed
  end

  defp readable_for(rechecked, canonical_user_id) do
    Map.new(rechecked, fn {entity_type, rows} ->
      readable =
        for {id, {row, readers, _verdicts}} <- rows,
            Recheck.reads_as_canonical?(readers, canonical_user_id),
            into: %{} do
          {id, row}
        end

      {entity_type, readable}
    end)
  end

  # The fields Hologram itself writes with each op. The new data of a create or an update holds only
  # fields the app declared, so the others are named here. A migration's update keeps the row's
  # updated_at, and naming it all the same only sends and rechecks more.
  defp system_names(:create) do
    [
      "created_at",
      "id",
      "server_created_at",
      "server_created_seq",
      "server_updated_at",
      "server_updated_seq",
      "updated_at"
    ]
  end

  defp system_names(:update), do: ["server_updated_at", "server_updated_seq", "updated_at"]

  # The to-many of the given type the log names by the given label, with its target type - matched
  # as the log spells it, so nothing read from it becomes an atom.
  defp to_many(entity_type, label) do
    Enum.find_value(entity_type.__relationships__(), fn
      {name, [target_type], _opts} ->
        if Atom.to_string(name) == label, do: {name, target_type}

      _to_one ->
        nil
    end)
  end

  # The names of every attribute of the given type and of its reference fields, bar the id, as the
  # log spells them.
  defp attribute_names(entity_type) do
    attributes = entity_type.__attributes__() ++ entity_type.__system_attributes__()

    names =
      for {name, _type, _opts} <- attributes,
          name != :id,
          do: Atom.to_string(name)

    reference_names =
      for {name, type, _opts} <- entity_type.__relationships__(),
          not is_list(type),
          do: "#{name}_id"

    MapSet.new(names ++ reference_names)
  end

  # The dispatcher hands over only batches holding an effect, so there is always a range.
  defp seq_range(effects) do
    seqs = Enum.map(effects, & &1.seq)

    {Enum.min(seqs), Enum.max(seqs)}
  end

  # Only types with a verdict operation send verdicts with their rows - every other row's are
  # none, which nothing has to read. Asked of the rows the user may read alone.
  defp verdicts_for(rechecked, readable, canonical_user_id) do
    for {entity_type, rows} <- rechecked,
        Policy.verdict_operations(entity_type) != [],
        into: %{} do
      verdicts =
        readable
        |> Map.fetch!(entity_type)
        |> Map.new(fn {id, _row} ->
          {_row, _readers, row_verdicts} = Map.fetch!(rows, id)

          {id, Recheck.verdicts_as_canonical(row_verdicts, canonical_user_id)}
        end)

      {entity_type, verdicts}
    end
  end

  # A grant's holder is stored as the canonical id every write is validated to, the spelling the
  # sessions are listed by. An anonymous user holds no grant, and so is no member. The types are
  # synced ones already, since only the edges of those were followed.
  defp whole_types_for(whole_types, user_id) do
    for {entity_type, user_ids} <- whole_types,
        user_ids == :all or MapSet.member?(user_ids, user_id),
        do: entity_type
  end

  # The names the effects wrote of each row, with the highest number they gave it.
  defp written(effects) do
    Enum.reduce(effects, %{}, fn
      %{entity_id: id, new_data: new_data, old_data: old_data, op: op, seq: seq}, written
      when op in @written_ops and is_map(new_data) ->
        names = MapSet.new(written_names(op, new_data, old_data))

        Map.update(written, id, {names, seq}, fn {more_names, other_seq} ->
          {MapSet.union(more_names, names), max(other_seq, seq)}
        end)

      _effect, written ->
        written
    end)
  end

  defp written_for(written, readable) do
    for {entity_type, rows} <- readable,
        {id, row} <- rows,
        is_map_key(written, id),
        into: %{} do
      {names, seq} = Map.fetch!(written, id)

      if Pot.row_seq(row) != seq and Reflection.lazy_entity?(entity_type),
        do: {id, attribute_names(entity_type)},
        else: {id, names}
    end
  end

  # The name of every field an effect of the given op and new data wrote, as the log spells it.
  # An update a migration logged by dropping fields names them in its old data alone, and a deploy
  # whose files declare them again reads it under the same model, so they count as written. An app
  # update's old data holds only references its new data names too.
  defp written_names(op, new_data, old_data) when is_map(old_data) do
    Map.keys(new_data) ++ Map.keys(old_data) ++ system_names(op)
  end

  defp written_names(op, new_data, _old_data), do: Map.keys(new_data) ++ system_names(op)
end
