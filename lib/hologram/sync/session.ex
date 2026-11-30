defmodule Hologram.Sync.Session do
  @moduledoc false

  # One per connected client. It keeps what that client holds and turns each batch of changes into
  # the part of it that is this client's news.
  #
  # A client arriving with nothing is filled by entity type: every row of every type sync sends
  # that its user may read, read through the type's read rules (see `Hologram.Sync.Fill`), the
  # types its page reads first, so what the client is looking at is ready first and the rest
  # arrives while it reads. A page it navigates to is then answered from what it already has, with
  # no server in the way. What changes after reaches it by read access: the session joins the
  # node's sessions (see `Hologram.Sync.Sessions`), every batch the dispatcher reads is judged for
  # all of them at once (see `Hologram.Sync.Live`), and the session tells its client what its part
  # of the batch changes of what it holds (see `Hologram.Sync.Pot`). What it keeps of that is ids,
  # never rows: the ids its client holds, and the ones it told it to drop.
  #
  # A client coming back with a place is caught up from the log (see `catch_up/1`): the effects
  # since its place, a chunk at a time, each judged the way a live batch is, once the node's gate
  # lets it in (see `Hologram.Sync.Gate`). Then it is synced by read access like a first arrival.
  #
  # The fill and the catch-up read through sync's own pool (see `Hologram.Sync.Pool`), so a wave of
  # them leaves the app's own requests alone.

  use GenServer, restart: :temporary

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Oplog
  alias Hologram.DB.QueryCache
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Mutation.Record
  alias Hologram.Policy.Edges
  alias Hologram.Sync.Catchup
  alias Hologram.Sync.Cursor
  alias Hologram.Sync.Dispatcher
  alias Hologram.Sync.Fill
  alias Hologram.Sync.FinalSeq
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Gate
  alias Hologram.Sync.Held
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Live
  alias Hologram.Sync.Outbox
  alias Hologram.Sync.PackedIds
  alias Hologram.Sync.PageTypes
  alias Hologram.Sync.Pool
  alias Hologram.Sync.Pot
  alias Hologram.Sync.ReadEdge
  alias Hologram.Sync.Sessions
  alias Hologram.Sync.Verdicts

  # How soon a session waiting for the dispatcher's first edge asks again, doubling up to the last.
  # The first round waits on the saves running as the node starts, so it usually ends in moments,
  # while a server that can't hand out serials, a hot standby, keeps it waiting for good.
  @first_edge_wait_ms 10

  @last_edge_wait_ms 1_000

  @doc """
  Starts a session for a client on the given `:page`, telling `:client` what changes for it.

  `:actor_user_id` is who the client is, or nil for an anonymous one - every row is checked
  against it before being sent, so what the client named as its page decides only the order the
  types fill in, never what it may see of them.

  `:read_edge` reads how far the node's dispatcher has read the log (see `Hologram.Sync.ReadEdge`),
  the place of an entry at the final limit beside the id of the log it is in, or nil before its
  first round. Read once the session has joined the node's sessions and before the fill or the gap,
  its place is the one the first frames claim: every save with an entry at or below it ended before
  the session read anything, so a first arrival's fill holds it, and a returning client's gap
  covers it. Its log id (see `Hologram.DB.Oplog.log_id/0`) is stamped on every frame, and on every
  place one hands over: the dispatcher stops every session when the server may have lost commits,
  and a session that finds another id first stops itself, so a session lives within one id. A
  session waits to join until there is one. It defaults to reading the node's read edge.

  `:read_log_id` reads the id of the log the database holds now, defaulting to
  `Hologram.DB.Oplog.log_id/0`. The edge's is the one the dispatcher last found, which lags a log
  replaced under it, so what the session reads is sent only once the database's id, read after it,
  is still the edge's. Otherwise the session sends none of it and ends with
  `{:shutdown, :log_changed}`. A live batch is read for every session at once, right after the
  dispatcher's own check of the id, so only what the session reads for it beside is checked here.

  `:wake_dispatcher` is called when a session ends so, for the node to find the change before its
  next poll. It defaults to waking the node's dispatcher.

  `:read_final` reads the limit the node's dispatcher last published (see
  `Hologram.Sync.FinalSeq.published/0`), read right after the edge. A round publishes its limit
  before it lists the sessions to tell, so a session joining after the list was taken, which the
  round never tells, reads it here, and claims it as final once what it reads after holds it. It
  defaults to reading the node's published limit.

  `:policy_hash` names the rules this session judges rows by, as a cursor names them (see
  `Hologram.Policy.cursor_hash/0`), taken once where the session is started and stamped on every
  place a frame hands over: a place is a claim about what the client holds, and what it holds is
  what these rules let it see. Taken once rather than read per frame, because the rules can change
  under a running session - a live reload does that - and a place stamped with the new rules would
  vouch for rows the old ones decided.

  `:types_hash` is the hash of the entity types sync sends, whether the browser checks permissions
  and the model the rows are read under (see `Hologram.Sync.Cursor.types_hash/3`), taken where the
  session is started and stamped on every place beside the policy hash, for the same reason: a
  client filled with other types holds none of a type added since, and one filled under another
  model holds rows a migration may have changed since.

  `:rebuild_seq` is the number of the last rebuild of its local database the client has done (see
  `Hologram.Sync.Rebuild.seq/0`), 0 for none, taken where the session is started and stamped on
  every place beside the types hash.

  `:replica_id` is the browser's own copy of the data, when the client presented one this stream
  could vouch for - it is what tells this session's frames which of the effects they carry are
  that browser's own doing. Absent for a client that presented none, and then no frame names a
  number at all.

  `:applied_seq` is how far that replica's batches had been applied when this session began. A
  session cannot work it out from the rounds it sees: the rows a returning client is told about are
  read as they stand, and the batches behind those values were applied before anything here was
  watching. Read where the replica is identified and handed over, rather than looked up here, since
  the process identifying the replica already reads the database for it. A first arrival's fill
  reads the number again with its rows, and never names one below this. `:unread` when that
  process couldn't read it, and the session reads it itself through `:read_applied_seq`, which
  defaults to `Hologram.Mutation.Record.highest_confirmed_seq/1`, once it has joined the node's
  sessions and before it tells anything: every batch confirmed before that read is in the rows read
  after it, and one confirmed after reaches the session as a batch, whose own number raises it.

  A frame carries the place the client may resume from only once it holds a whole pot: mid-fill
  there is nothing coherent to resume from, and a place handed over early is a claim the client
  cannot honour.

  A client arriving with nothing is filled at once, after the session joins the node's sessions:
  every batch read after that reaches the session, and the fill, read after it, holds every
  save that ended before. Each type ends with a marker saying the client holds all of it, and the
  last with one saying it holds everything, at the edge read, its numbers final up to the higher of
  the edge and the limit the node published, read right after it. A batch the session handles
  after the fill claims the place it was read from, and one read from a place below that edge is
  passed over: the fill holds it, and its rows can be older than the fill's.

  `:read_gap` reads what a returning client missed - absent for one arriving with nothing, in which
  case every row it may see is sent. It answers what `Hologram.Sync.Catchup.gap/5` answers: the
  effects since the client's place, or why it has to be sent everything again. Given the effects,
  the client keeps what it already holds and is told what the gap changed of it. Given a reason,
  the client is sent `{:sync_refill, session, reason}`, the session tells nothing more, and it
  stops once the client sends `:sync_stop`, having started a session filling it in this one's
  place. Handed over as a reader rather than as the effects, because the gap is read only once the
  session has joined the node's sessions - a change committed before then is in the gap, and one
  committed after reaches the session as a batch - and the read runs in this process. Whether a
  gap can be had at all is decided before the session starts, since it is a question about the log
  rather than about this client. The session's own read is the one that decides when the log moved
  since, with a gap that outgrew a replay or a deploy landing in between, or when the pool turned
  the stream's check away and nothing decided it before. A batch read from a place below the edge
  read before the gap is passed over whenever it reaches the session, as a first arrival's is: the
  gap holds it, and its rows can be older than the catch-up's. Any other batch reaching the session
  during the catch-up is told after it.

  `:read_fill` reads what a client arriving with nothing is sent of one entity type, answering what
  `Hologram.Sync.Fill.read/4` answers, which it defaults to. Handed over as a reader for the same
  reason `:read_gap` is: the read runs in this process, and what it runs in is the caller's to say.

  `:read_ids` reads, for a returning client, the ids of the rows of one entity type its user may
  read, packed, answering what `Hologram.Sync.Fill.read_ids/2` answers, which it defaults to - a
  reader for the same reason.

  `:read_part` reads, for a returning client, its user's part of one chunk of the gap, answering
  what `Hologram.Sync.Live.part/6` answers, which it defaults to - a reader for the same reason.

  `:outbox` holds the options of the outbox frames go out through, none by default (see
  `Hologram.Sync.Outbox.new/2`).

  `:synced_types` are the entity types the client is sent rows of, the types this build syncs (see
  `Hologram.DB.QueryCache.synced_types/0`) by default - fewer for a client built against an older
  model, whose code reads only some of them. A batch's part names every type this build syncs, and
  the session tells the client only of the ones it is given.

  `:lens` is how a client built against an older model is served, resolved (see
  `Hologram.Sync.Lens.resolve/2`), or nil for a client of the current one. Every message goes out
  translated into the client's names, and a row it has no label for - one holding an enum value
  added since, or a grant of a role or an entity type added since - is kept from it as one its user
  may not read. Once the model the lens was built for no longer runs, the session ends with
  `{:shutdown, :model_held}` rather than send anything more through it.
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts) do
    {server_opts, init_opts} = Keyword.split(opts, [:name])

    GenServer.start_link(__MODULE__, init_opts, server_opts)
  end

  @impl GenServer
  def init(opts) do
    # Read once and asked about once: whether this client is resuming IS whether it arrived with a
    # gap to read, and two reads of the same option are two chances for them to say different
    # things.
    read_gap = Keyword.get(opts, :read_gap)
    resuming = read_gap != nil
    client = Keyword.fetch!(opts, :client)

    state = %{
      actor_user_id: Keyword.get(opts, :actor_user_id),
      announced: MapSet.new(),
      applied_seq: Keyword.get(opts, :applied_seq),
      cut: nil,
      # The salt a returning client's catch-up hashes the rows it may hold and lost by (see
      # `tell_part/3`), one per session, so every frame of the catch-up and the batches after it
      # hash alike, and the client works the hashes of what it holds out once.
      drop_salt: if(resuming, do: Frame.drop_salt()),
      edge_wait_ms: @first_edge_wait_ms,
      # How far the numbers the client's rows carry are final, as the frames told it: the client
      # holds every row its user may read numbered at or below it. Told on the last frame of each
      # batch and on every marker, nil until the fill or the catch-up dates it.
      final_seq: nil,
      gate_ref: nil,
      grants_kept: nil,
      # At or below it, what the fill or the catch-up told holds every effect, so a batch wholly at
      # or below it is passed over (see `tell_part_unless_held/2`). A first arrival's is the edge
      # read before its fill. A returning client's is known once its catch-up is over, and it tells
      # no batch before then.
      held_below: nil,
      lens: Keyword.get(opts, :lens),
      log_id: nil,
      outbox: Outbox.new(client, Keyword.get(opts, :outbox, [])),
      page: Keyword.fetch!(opts, :page),
      page_types: MapSet.new(),
      # A returning client's frames claim no place until a chunk of its gap is told: until then it
      # is where it came back from. A first arrival's is the edge read before its fill.
      place: nil,
      policy_hash: Keyword.fetch!(opts, :policy_hash),
      pot: Pot.new(),
      read_edge: Keyword.get(opts, :read_edge, &read_node_edge/0),
      read_final: Keyword.get(opts, :read_final, &FinalSeq.published/0),
      read_fill: Keyword.get(opts, :read_fill, &Fill.read/4),
      read_gap: read_gap,
      read_ids: Keyword.get(opts, :read_ids, &Fill.read_ids/2),
      read_log_id: Keyword.get(opts, :read_log_id, &Oplog.log_id/0),
      read_applied_seq: Keyword.get(opts, :read_applied_seq, &Record.highest_confirmed_seq/1),
      read_part: Keyword.get(opts, :read_part, &Live.part/6),
      rebuild_seq: Keyword.fetch!(opts, :rebuild_seq),
      replica_id: Keyword.get(opts, :replica_id),
      resuming: resuming,
      synced_types: Keyword.get(opts, :synced_types) || QueryCache.synced_types(),
      told_verdicts: %{},
      trust_edge: nil,
      types_hash: Keyword.fetch!(opts, :types_hash),
      unsent: nil,
      wake_dispatcher: Keyword.get(opts, :wake_dispatcher, &wake_node_dispatcher/0)
    }

    # Watched as well as linked, through the outbox: a link takes this session down only with a
    # client that crashes, and one that ends normally would leave it among the node's sessions,
    # judged for and sent every batch for nobody.
    {:ok, state, {:continue, :subscribe}}
  end

  # A session joins the node's sessions only once the dispatcher has an edge to read: a fill or a
  # gap has to be dated by one, and a batch reaching the session before it is read would have
  # nothing to be judged against. Waiting for it here rather than once joined keeps the session
  # answering its client meanwhile. The dispatcher's first round can wait on a save, so this asks
  # again until it ends.
  @impl GenServer
  def handle_continue(:subscribe, state) do
    if state.read_edge.() do
      subscribe(state)
    else
      Process.send_after(self(), :subscribe, state.edge_wait_ms)

      {:noreply, %{state | edge_wait_ms: min(state.edge_wait_ms * 2, @last_edge_wait_ms)}}
    end
  end

  # A client arriving with nothing joins the sessions every batch is judged for before anything is
  # read, so every batch read after it reaches this session, and the fill - read after the edge,
  # which is read after it - holds everything at or below the edge.
  #
  # The edge stays once there is one, bar a read edge replaced, which stops the sessions in the list
  # replaced with it, and a dispatcher finding the server lost commits it read, which clears the
  # edge and then stops every session joined (see `Hologram.Sync.Dispatcher`). A session joining
  # in between finds no edge, and stops the same way, its client coming back through the doors.
  defp subscribe(%{resuming: false} = state) do
    :ok = Sessions.register(state.actor_user_id)

    case state.read_edge.() do
      nil ->
        {:stop, {:shutdown, :edge_gone}, state}

      {edge, log_id} ->
        joined_final = state.read_final.()
        state = put_log_id(%{state | page_types: page_types(state.page)}, log_id)

        {:noreply, Pool.run(fn -> fill(read_applied_seq(state), edge, joined_final) end)}
    end
  rescue
    # The frames and markers name the model the server runs, which a hold refuses to read. The
    # client comes back through the doors once it is released, as it does from a catch-up.
    Hologram.StaleModelError -> {:stop, {:shutdown, :model_held}, state}
  end

  # A returning client waits its turn at the node's gate. It hasn't joined the node's sessions yet,
  # so no batch reaches it meanwhile, and waiting costs the node nothing but the wait.
  defp subscribe(state) do
    {:noreply, %{state | gate_ref: Gate.ask()}}
  end

  # What the process reports of itself - to `:sys.get_status/1`, and in the report a crash writes -
  # leaves out the values of the batch it was reading, which are every client's. A log is no place
  # for them.
  @impl GenServer
  def format_status(status), do: redact_message(status)

  defp redact_message(%{message: {:live, _part}} = status) do
    %{status | message: {:live, :redacted}}
  end

  defp redact_message(status), do: status

  # A cut is on purpose, so the session stops with a shutdown reason, which logs nothing: only a
  # crash writes a report. The stream still ends - taken down by the link under Cowboy and Bandit
  # over HTTP/2, and halted on the exit message under Bandit over HTTP/1 (see
  # `Hologram.Realtime.SSE`) - and the client comes back through the doors.
  @impl GenServer
  def handle_info({:cut, reason}, state) do
    {:stop, shutdown_reason(reason), state}
  end

  def handle_info(:subscribe, state) do
    handle_continue(:subscribe, state)
  end

  # What this session is linked to went away - the connection, or the session list a restart of the
  # sync unit replaced - and the session goes with it. Only reached by a session trapping exits; one
  # that doesn't is taken down by the link itself.
  def handle_info({:EXIT, _from, reason}, state) do
    {:stop, reason, state}
  end

  def handle_info({kind, _part_or_seq}, %{cut: cut} = state)
      when kind in [:live, :final] and cut != nil do
    {:noreply, state}
  end

  # A data model under a hold (see Hologram.Entity.Model.hold/0) can't be judged against until it
  # is released, and a part can be queued before a hold begins. The session ends rather than
  # telling half of it, and the client comes back through the doors once the model is released.
  def handle_info({:live, part}, state) do
    state
    |> tell_part_unless_held(narrow(part, state))
    |> noreply_sleeping_when_idle()
  rescue
    Hologram.StaleModelError -> {:stop, {:shutdown, :model_held}, state}
  end

  # The final limit moved in a round with nothing to read, so the numbers up to it are final, and
  # the client is told so in a frame of its own (see `Hologram.Sync.Live.route/4`). Telling it reads
  # the model's hash, which a hold refuses, as for a part.
  def handle_info({:final, final_seq}, state) do
    state
    |> tell_final(final_seq)
    |> noreply_sleeping_when_idle()
  rescue
    Hologram.StaleModelError -> {:stop, {:shutdown, :model_held}, state}
  end

  # The client went (see `Hologram.Sync.Outbox`), and there is no one left to tell anything.
  def handle_info({:DOWN, ref, :process, _client, _reason}, state)
      when ref == state.outbox.client_ref do
    {:stop, :normal, state}
  end

  # The gate went while the client waited its turn, which nothing will now give it. It comes back
  # through the doors and waits at the gate that replaced this one.
  def handle_info({:DOWN, ref, :process, _gate, _reason}, state) when ref == state.gate_ref do
    {:stop, {:shutdown, :gate_gone}, state}
  end

  # The client's turn to be caught up. It leaves the gate once caught up, and sleeps after it: what
  # the catch-up read is garbage by then, and a session can sit idle for as long as its client
  # stays, with nothing allocating to collect it.
  def handle_info({:gate, :open}, state) do
    caught_up = Pool.run(fn -> catch_up(state) end)

    Process.demonitor(state.gate_ref, [:flush])
    :ok = Gate.leave()

    {:noreply, %{caught_up | gate_ref: nil}, :hibernate}
  end

  # The stream serving this client replaced it on a change of identity. It asks rather than stops
  # it, since this session may be waiting on that very stream (see `Hologram.Sync.Outbox.put/2`),
  # and a session waiting there takes the ask itself.
  def handle_info(:sync_stop, state) do
    {:stop, :normal, state}
  end

  # The stream wrote a chunk while nothing here was waiting to hear it.
  def handle_info(:sync_written, state) do
    {:noreply, %{state | outbox: Outbox.written(state.outbox)}}
  end

  # A part's packed ids are shared with every session it went to, and a session holds onto them
  # until it next collects its garbage - which an idle one never does. So one with nothing else to
  # read sleeps, collecting as it goes.
  defp noreply_sleeping_when_idle(state) do
    case Process.info(self(), :message_queue_len) do
      {:message_queue_len, 0} -> {:noreply, state, :hibernate}
      _more_to_read -> {:noreply, state}
    end
  end

  # The marker carries the place, and the place is computed from the state that ALREADY records
  # the pot as announced - `cursor/1` answers nil until the client holds a whole pot, and
  # announcing `:all` is precisely what makes that true. Computed from `state` instead, the frame
  # that says "you have everything" would be the one frame unable to say where everything ends.
  defp announce_all(state) do
    if MapSet.member?(state.announced, :all) do
      state
    else
      announced = %{state | announced: MapSet.put(state.announced, :all)}

      tell_client(announced, {:sync_synced, :all, cursor(announced), announced.final_seq})
    end
  end

  # Every synced type the client may see rows of, the page's own first, each sent whole and then
  # declared complete - per type rather than per page, because what a type's marker says is true
  # on every page. The rows travel with no place, since mid-fill the client holds no whole pot, and
  # with the number read beside them (see `Hologram.Sync.Fill.read/4`).
  #
  # The higher of the edge and the limit published as the session joined dates the whole fill:
  # every save with a serial at or below it ended before the first type was read, so every row it
  # wrote is in what the fill reads. The rows travel saying nothing of it, since mid-type the client
  # holds only part of what a number would vouch for, and each type's marker says it of that type.
  #
  # Each type's rows are held as they go out. A set a row goes out with names every row of its
  # type the user may read when the row is read, and a row of a type read later can be gone or
  # hidden by then and never reach the client - so once every type is read, the client is told to
  # drop by id each row the sets named that it never got, taking the pairs naming it out. That tells
  # it nothing it doesn't know: the set it was sent already named the row, and it is told once,
  # whatever is written after. The rows stay among the dropped, so a later removal of a pair naming
  # one is told, and a row readable again is handed over whole by the batch that made it so.
  defp fill(state, {edge_seq, _tx, _at} = edge, joined_final) do
    state = %{state | final_seq: max(edge_seq, joined_final), held_below: edge_seq, place: edge}
    synced_types = state.synced_types

    page_types =
      state.page_types
      |> MapSet.intersection(MapSet.new(synced_types))
      |> Enum.sort()

    fill_order = page_types ++ (synced_types -- page_types)

    # With no type to read, the marker alone claims the edge, and the limit, to be the log's.
    checked = if fill_order == [], do: check_log(state), else: state

    # A session cut while filling reads no further type: nothing it reads would reach the client.
    {filled, named} =
      Enum.reduce_while(fill_order, {checked, %{}}, fn entity_type, {acc, named} ->
        if acc.cut do
          {:halt, {acc, named}}
        else
          {:cont, fill_type(acc, named, entity_type, synced_types)}
        end
      end)

    end_fill(filled, named)
  end

  # What's left tells the client something, which a session cut tells nothing more of.
  defp end_fill(%{cut: cut} = state, _named) when cut != nil, do: state

  defp end_fill(filled, named) do
    unsent =
      named
      |> Enum.sort_by(fn {entity_type, _packed_ids} -> entity_type end)
      |> Enum.map(fn {entity_type, packed_ids} ->
        {_held, not_held} = Held.split(filled.pot.held, entity_type, packed_ids)

        ids =
          not_held
          |> PackedIds.unpack()
          |> Enum.sort()

        {entity_type, ids}
      end)

    pot =
      Enum.reduce(unsent, filled.pot, fn {entity_type, ids}, acc ->
        Pot.drop(acc, entity_type, ids)
      end)

    # The rows read are garbage now, and a session can sit idle for as long as its client stays,
    # with nothing allocating to collect them.
    :erlang.garbage_collect()

    # Read once every type is: what a save with a serial at or below it wrote may be in the rows of
    # some types and not in those read before it committed (see `trusts_held?/2`).
    %{filled | pot: pot, trust_edge: Oplog.last_serial()}
    |> drop_unsent(unsent)
    |> announce_all()
  end

  # Told with no number: one would land the client's pending writes on the dropped rows, taking a
  # pending create of such an id off its screen.
  defp drop_unsent(state, unsent) do
    unsent
    |> Enum.flat_map(fn {entity_type, ids} ->
      Enum.map(ids, &Frame.unsync_entity(&1, entity_type))
    end)
    |> Enum.chunk_every(Catchup.rows_per_frame())
    |> Enum.reduce(state, &tell_client(&2, {:sync_deltas, nil, &1, nil, nil}))
  end

  # TODO: a client cut off mid-fill comes back with no place and is filled from nothing, though it
  # holds every type whose marker it got. Settle against the local store's design whether a place
  # per type is worth giving it.
  defp fill_type(state, named, entity_type, synced_types) do
    {rows, read_seq} = read_rows(state, entity_type, synced_types)

    case tell_rows(state, entity_type, rows, read_seq) do
      %{cut: nil} = told -> {told, name_set_members(rows, named)}
      cut -> {cut, named}
    end
  end

  defp tell_rows(state, entity_type, rows, read_seq) do
    # Never below what the session already knew: every batch that number counts committed before
    # the read, so its writes are in these rows too.
    applied_seq = higher_seq(state.applied_seq, read_seq)

    # Where each frame's verdicts are read as it's built, waiting for the client to take the one
    # before can put them long after the rows, so each frame is checked once built. A type with none
    # reads nothing after its rows, so one check speaks for all of it, its marker included.
    reads_verdicts? = rows != [] and Frame.reads_verdicts?(entity_type)
    checked = if reads_verdicts?, do: state, else: check_log(state)

    told =
      rows
      |> Enum.chunk_every(Catchup.rows_per_frame())
      |> Enum.reduce_while(%{checked | applied_seq: applied_seq}, fn chunk, acc ->
        deltas = Enum.map(chunk, &Frame.put_entity(&1, Frame.row_verdicts(acc.actor_user_id, &1)))

        vouched = if reads_verdicts?, do: check_log(acc), else: acc

        told_chunk =
          vouched
          |> tell_client({:sync_deltas, nil, deltas, applied_seq, nil})
          |> remember_verdicts(deltas)

        if told_chunk.cut, do: {:halt, told_chunk}, else: {:cont, told_chunk}
      end)

    # The marker names the number too, even for a type with no rows to carry it. The client files a
    # row its own batch created once the batch is answered, and no frame is sure to name that row:
    # a batch at or below the number was in this read, so a row of it the fill didn't send is gone
    # or one its user may not read. A batch above it committed after this read, so it reaches the
    # session.
    marked =
      tell_client(told, {:sync_synced, {:types, [entity_type], applied_seq}, nil, told.final_seq})

    pot = Pot.hand_over(marked.pot, entity_type, Enum.map(rows, & &1.id))

    %{marked | pot: pot}
  end

  # The rows the sets of the given rows name, added to the given ones per entity type - kept packed,
  # since they last until the fill ends.
  defp name_set_members(rows, named) do
    rows
    |> Enum.flat_map(&set_members/1)
    |> Enum.group_by(& &1.__struct__, & &1.id)
    |> Enum.reduce(named, fn {entity_type, ids}, acc ->
      Map.update(acc, entity_type, PackedIds.pack(ids), &PackedIds.insert(&1, ids))
    end)
  end

  defp set_members(row) do
    row.__struct__
    |> Entity.includable_names()
    |> Enum.flat_map(fn name ->
      case Map.fetch!(row, name) do
        members when is_list(members) -> members
        _not_a_set -> []
      end
    end)
  end

  # A returning client joins the node's sessions first, so every batch read after it reaches the
  # session, and the gap, read after that, holds every one committed before. Before the gap it reads
  # what its user may read now, which it takes the client to hold: a row the user loses after that
  # read is in the gap or in a batch after it, and either finds it held and takes it away. But what
  # the session takes the client to hold is read, not known - a row the user may read now can be one
  # the client never got - so every row the gap reaches that the user may read is handed over whole.
  # And a row the client holds that its user lost before the read is missing from it, so every row
  # the gap may have moved out of the user's reach that the session doesn't take the client to hold
  # is told by hash (see `Hologram.Sync.Frame.unsync_hashed/3`): the client drops it if it has it,
  # and learns nothing of it if not. Grants are an exception, told by the list of the ones the
  # client may keep (see `tell_part/3`), and so are the rows the client's own batches created, told
  # by id: the client knows their ids already, and only a frame naming them can claim the batch's
  # number, which lands a create still pending (see `Hologram.Sync.Pot.decide/3`).
  #
  # The batches that reach the session meanwhile queue behind this callback. One whose rows were
  # read before a save at or below the edge committed holds rows older than the chunks', which hold
  # that save, so told after the catch-up it would put a row back as it stood before it. Such a
  # batch was read from a limit below the edge, in a round the dispatcher ended before the session
  # read the edge, so every effect it holds, also one above the edge, had committed before the gap
  # was read: the gap holds them, and the batch is passed over (see `tell_part_unless_held/2`). The
  # rest are told after the catch-up (see `trusts_held?/2`).
  defp catch_up(state) do
    :ok = Sessions.register(state.actor_user_id)
    state = read_applied_seq(state)

    case state.read_edge.() do
      nil ->
        cut(state, {:shutdown, :edge_gone})

      {edge, log_id} ->
        state
        |> put_log_id(log_id)
        |> catch_up_to(edge, state.read_final.())
    end
  rescue
    Hologram.StaleModelError -> cut(state, {:shutdown, :model_held})
  end

  # The published limit is read before the held ids and the gap, so both hold every save at or
  # below it - and claimed only once the gap is told, since the client holds none of it before.
  defp catch_up_to(state, edge, joined_final) do
    held = read_held(state)

    case held.read_gap.() do
      # Checked here too, not only with each chunk's read, since a gap with no effects has none, and
      # the marker ending it claims the edge, and the limit, to be the log's.
      {:ok, gap} ->
        held
        |> check_log()
        |> tell_gap(gap, edge)
        |> caught_up(edge, joined_final)

      {:full_resync, reason} ->
        refill(held, reason)
    end
  end

  # A client the gap can't catch up is sent everything again, by a session the stream starts in
  # this one's place, as on a change of identity - so it is told without coming back through the
  # doors. This one tells nothing more from here, and stops once the stream asks it to (see
  # `handle_info(:sync_stop, state)`): ending on its own, it would take down a stream that doesn't
  # trap exits, through the link between them.
  defp refill(state, reason) do
    send(state.outbox.client, {:sync_refill, self(), reason})

    %{state | cut: {:refill, reason}}
  end

  defp read_held(state) do
    held =
      Enum.reduce(state.synced_types, Held.new(), fn entity_type, acc ->
        Held.put(acc, entity_type, read_ids(state, entity_type))
      end)

    %{state | pot: Pot.from_held(held)}
  end

  # The gap is told a chunk at a time, in log order, each chunk judged as a live batch is and claiming
  # the place of its last effect, so a client cut off mid catch-up comes back after the chunks it
  # got. Every chunk's rows are read after the gap was, so they hold every later chunk's effects too:
  # a row an earlier chunk settled - handed over or dropped - is passed over by the later ones, and a
  # row written many times while the client was away goes out once.
  #
  # A type a grant moved whole for the user is read again once, in the chunk that first names it:
  # read after the gap, it holds every later grant change too. When the gap takes a grant of the
  # user's away, the rows it hid can't be listed without reading the whole type, so the client is
  # told which rows of the type it may keep instead, by hash (see `reread_type/5`).
  defp tell_gap(%{cut: cut} = state, _gap, _edge) when cut != nil, do: state

  defp tell_gap(state, gap, edge) do
    {edge_seq, _tx, _at} = edge

    context = %{
      edge: edge_seq,
      edge_place: edge,
      # As the dispatcher reads its batches (see `Hologram.Sync.Live.route/4`): a build where no
      # client checks permissions sends rows without verdicts, so the search follows only the read
      # rules' edges.
      edges: Edges.index(QueryCache.permission_checking?()),
      keep_salt: if(grant_lost?(gap, state.actor_user_id), do: state.drop_salt),
      synced_types: state.synced_types
    }

    {told, _settled, _reread} =
      gap
      |> Enum.chunk_every(Catchup.rows_per_frame())
      |> Enum.reduce_while({state, Held.new(), MapSet.new()}, fn chunk, {acc, settled, reread} ->
        if acc.cut do
          {:halt, {acc, settled, reread}}
        else
          {:cont, tell_chunk(acc, {settled, reread}, chunk, context)}
        end
      end)

    told
  end

  # Whether the gap deletes a grant held by the given user. Grants are only ever created and
  # deleted, never patched, so a deleted one is all that takes one away. Asked of the log about the
  # gap's grant deletes alone, without reading their payloads back, so it costs what those few
  # effects cost whatever the size of the gap. A delete records the row as decoded from its columns,
  # so a grant names its user in the one spelling an id decodes to, which
  # `Hologram.Auth.canonical_id/1` gives too.
  defp grant_lost?(_gap, nil), do: false

  defp grant_lost?(gap, actor_user_id) do
    seqs = for %{op: :del_entity, seq: seq, type: RoleGrant} <- gap, do: seq

    Oplog.any_data_match?(seqs, %{"user_id" => Auth.canonical_id(actor_user_id)})
  end

  # The chunk's rows are read after the gap, so they can hold a batch of this client's in a save
  # with an entry above the edge that was still running when the gap was read - one below the
  # chunk's highest included - and the frames have to claim it (see `tell_part/3`). They can also
  # hold a batch whose effects a later chunk holds, whose entries above the chunk's count too.
  defp tell_chunk(state, {settled, reread}, chunk, context) do
    read = read_chunk(state, chunk, context)

    case check_log(state) do
      %{cut: nil} = checked -> tell_read_chunk(checked, {settled, reread}, read, context)
      cut -> {cut, settled, reread}
    end
  end

  defp read_chunk(state, chunk, context) do
    effects = with_data(chunk)
    place = chunk_place(chunk, context.edge_place)
    %{seq: highest_seq} = List.last(chunk)
    overtaken_above = min(highest_seq, context.edge)

    effects
    |> state.read_part.(
      state.actor_user_id,
      context.edges,
      context.synced_types,
      place,
      overtaken_above
    )
    |> narrow(state)
  end

  defp tell_read_chunk(state, {settled, reread}, read, context) do
    part = %{
      without_settled(read, settled)
      | whole_types: Enum.reject(read.whole_types, &MapSet.member?(reread, &1))
    }

    # A chunk with nothing for the client sends no frame to say how far the numbers are final: the
    # marker ending the catch-up says it (see `caught_up/3`).
    told =
      tell_part(state, part, trust_held?: false, keep_salt: context.keep_salt, tell_final?: false)

    # A type read again is settled whole: every row of it the user may read went out, and the
    # session takes the client to hold exactly those.
    reread_settled =
      Enum.reduce(part.whole_types, settle(settled, part, state.pot), fn entity_type, acc ->
        Held.add(acc, entity_type, Held.ids(told.pot.held, entity_type))
      end)

    {told, reread_settled, MapSet.union(reread, MapSet.new(part.whole_types))}
  end

  # The gap is read without payloads, which keeps its size a count (see `Hologram.Sync.Catchup`),
  # and the backwards search reads them, so they are read for one chunk at a time.
  defp with_data(chunk) do
    data =
      chunk
      |> Enum.filter(&is_nil(&1.data))
      |> Enum.map(& &1.seq)
      |> Oplog.read_data()

    Enum.map(chunk, fn effect -> %{effect | data: Map.get(data, effect.seq, effect.data)} end)
  end

  # The place of a chunk's last effect, or the edge when that is lower: a save with an entry below
  # the effect and above the edge can have been running when the gap was read, and commit after,
  # while every one at or below the edge had ended. Claiming the edge replays the effects above it,
  # which hands their rows over again and loses nothing.
  defp chunk_place(chunk, {edge_seq, _tx, _at} = edge) do
    case List.last(chunk) do
      %{seq: seq} = last when seq <= edge_seq -> Oplog.place(last)
      _above_edge -> edge
    end
  end

  # The rows of a chunk an earlier one already settled, taken out of its part. Its pairs stay: a
  # pair the chunk moved is told under the rows the client holds, whichever chunk handed them over.
  defp without_settled(part, settled) when map_size(settled) == 0, do: part

  defp without_settled(part, settled) do
    unsettled = fn entity_type, rows ->
      Map.reject(rows, fn {id, _value} -> Held.member?(settled, entity_type, id) end)
    end

    unsettled_ids = fn packed_by_type ->
      Map.new(packed_by_type, fn {entity_type, packed_ids} ->
        {_settled, rest} = Held.split(settled, entity_type, packed_ids)

        {entity_type, rest}
      end)
    end

    %{
      part
      | checked: unsettled_ids.(part.checked),
        moved: unsettled_ids.(part.moved),
        readable: Map.new(part.readable, fn {type, rows} -> {type, unsettled.(type, rows)} end),
        verdicts: Map.new(part.verdicts, fn {type, rows} -> {type, unsettled.(type, rows)} end)
    }
  end

  # What a chunk settled, given what the session took the client to hold before it: every row the
  # user may read is handed over whole, every held row it checked that the user may not is
  # dropped, and every other row it may have moved out of the user's reach is told by hash, or by
  # id when the client's own batch created it.
  defp settle(settled, part, pot) do
    Enum.reduce(part.checked, settled, fn {entity_type, packed_ids}, acc ->
      {held, _not_held} = Held.split(pot.held, entity_type, packed_ids)

      readable_ids =
        part.readable
        |> Map.get(entity_type, %{})
        |> Map.keys()

      moved_ids =
        part.moved
        |> Map.get(entity_type, "")
        |> PackedIds.unpack()

      # A row the lens keeps from the client was told to drop by this chunk or an earlier one (see
      # `hold_withheld/3`).
      withheld_ids =
        part
        |> Map.get(:withheld, %{})
        |> Map.get(entity_type, [])

      Held.add(
        acc,
        entity_type,
        readable_ids ++ PackedIds.unpack(held) ++ moved_ids ++ withheld_ids
      )
    end)
  end

  # Once the gap is told, the client holds what every save at or below the edge wrote, and at or
  # below the limit published as the session joined, which was read before the gap. So the marker
  # claims the edge, the numbers are final up to the higher of the two, and a batch read from below
  # the edge is passed over. A batch told after it holding a serial at or below the last one read
  # now - also one starting at or below the gap's edge and ending above it - can be in some of what
  # the catch-up read and not in the rest, so it hands its rows over whole (see `trusts_held?/2`).
  defp caught_up(%{cut: cut} = state, _edge, _joined_final) when cut != nil, do: state

  defp caught_up(state, {edge_seq, _tx, _at} = edge, joined_final) do
    announce_all(%{
      state
      | final_seq: higher_seq(state.final_seq, max(edge_seq, joined_final)),
        held_below: edge_seq,
        place: max_place(state.place, edge),
        read_gap: nil,
        trust_edge: Oplog.last_serial()
    })
  end

  # Whether what the session just read came from the log its frames name. Read after the rows and
  # outside their snapshot: an id never comes back, so one that is still the session's was the log's
  # when the rows were read, and when the edge and the limit published were. A log replaced since is
  # not for the session to tell about: it sends nothing it read, and ends for its client to come
  # back through the doors, where the dispatcher, woken for it, has it wait for the new log's edge.
  # Until the dispatcher finds the change, its client waits between tries as long as after any
  # stream lost.
  defp check_log(%{cut: cut} = state) when cut != nil, do: state

  defp check_log(%{log_id: log_id} = state) do
    if read_log_id(state) == log_id do
      state
    else
      state.wake_dispatcher.()

      cut(state, {:shutdown, :log_changed})
    end
  end

  # A hot standby can't read the unlogged table the id is worked out from, and a restore has the
  # system tables dropped for a while. Neither vouches for what was read.
  defp read_log_id(state) do
    state.read_log_id.()
  rescue
    Postgrex.Error -> nil
  end

  # One that is down runs a round as it starts, so there is nothing to wake.
  defp wake_node_dispatcher do
    case Process.whereis(Dispatcher) do
      nil -> :ok
      pid -> Dispatcher.wake(pid)
    end
  end

  # The session ends once what is already queued ahead of the message has been read, so every
  # caller of this can carry on returning state.
  defp cut(state, reason) do
    send(self(), {:cut, reason})

    %{state | cut: reason}
  end

  defp shutdown_reason(:normal), do: :normal
  defp shutdown_reason({:shutdown, _reason} = reason), do: reason
  defp shutdown_reason(reason), do: {:shutdown, reason}

  # Every frame and marker goes out through the outbox, which encodes it for the client's stream and
  # waits while the client is behind (see `Hologram.Sync.Outbox`).
  #
  # A session cut tells nothing more: it stops once the cut message is read, and the client is told
  # again, filled or caught up, when it comes back through the doors. A client that took nothing
  # for as long as the outbox waits is cut, and a stream asking the session to stop has it end as
  # it would have between messages.
  defp tell_client(%{cut: cut} = state, _message) when cut != nil, do: state

  # A lens is of the model running when the handshake looked it up, and a live reload can change the
  # model while the session sits idle, under no hold by the time its next part is read. Through a
  # lens of the model before, the part's rows would reach the client under the wrong names - so
  # the session ends as under a hold, and the client comes back through the doors to a lens of the
  # model now running.
  defp tell_client(%{lens: %Lens{model_hash: model_hash}} = state, message) do
    if model_hash == Model.hash(),
      do: put_message(state, message),
      else: cut(state, {:shutdown, :model_held})
  end

  defp tell_client(state, message), do: put_message(state, message)

  defp put_message(state, message) do
    case Outbox.put(state.outbox, translate(state.lens, message)) do
      {:ok, outbox} -> %{state | outbox: outbox}
      :stalled -> cut(state, :client_stalled)
      :stopped -> cut(state, :normal)
    end
  end

  # What a frame may claim the client has reached. Synced by read access, it is the place the
  # latest batch the session handled was read from - one place, whatever rows the batch touched -
  # and the fill's place before any. A client cut off mid-batch replays that batch.
  defp cursor(state) do
    case {holds_a_whole_pot?(state), state.place} do
      {true, {_seq, _tx, _at} = place} ->
        Cursor.encode(
          place,
          state.log_id,
          state.policy_hash,
          state.types_hash,
          state.rebuild_seq
        )

      _no_place ->
        nil
    end
  end

  # A cursor is a CLAIM - "everything up to here is applied" - and the server takes it at face
  # value on the way back, replaying only what came after. A client part way through its first fill
  # cannot make that claim: it holds some types and not others, and handing it a place would have
  # it come back asking for the little that changed since, never learning about the types it
  # never received. Silently, and for as long as it keeps that store.
  #
  # So frames carry no place until the client has a whole pot to date it - which is true from the
  # start for one that arrived WITH a gap, since it kept what it already had, and true for a first
  # arrival once its fill has ended.
  defp holds_a_whole_pot?(state) do
    state.resuming or MapSet.member?(state.announced, :all)
  end

  # The number the stream couldn't read (see `:applied_seq` in the moduledoc), read once the
  # session has joined the node's sessions, so a batch confirmed after the read reaches it as a
  # batch. Read before anything compares against it, since `:unread` would outrank every number.
  defp read_applied_seq(%{applied_seq: :unread} = state) do
    %{state | applied_seq: state.replica_id && state.read_applied_seq.(state.replica_id)}
  end

  defp read_applied_seq(state), do: state

  # Nil is "no number", never zero: a replica that has had nothing applied and one this stream
  # cannot name are both spoken of by saying nothing.
  defp higher_seq(nil, seq), do: seq

  defp higher_seq(seq, nil), do: seq

  defp higher_seq(left, right), do: max(left, right)

  # The log a session lives within, named by the places it hands over and by every frame.
  defp put_log_id(state, log_id) do
    %{state | log_id: log_id, outbox: %{state.outbox | log_id: log_id}}
  end

  # What a frame told of the server's verdicts, kept so a later batch tells only what moved.
  defp remember_verdicts(state, frame_deltas) do
    %{state | told_verdicts: Verdicts.remember(state.told_verdicts, frame_deltas)}
  end

  # A batch can hand over many rows at once - a grant or a related row moving brings every row
  # leaning on it - and all of them in one frame is a frame of unbounded size, the memory it costs
  # unbounded in exactly the way a replay's was. Rows that APPEARED are the part that
  # grows, so they are split across frames and everything else rides with the first.
  defp split_news(news) do
    case Enum.chunk_every(news.appeared, Catchup.rows_per_frame()) do
      [] ->
        if news == %{appeared: [], edges: [], patched: [], unsynced: []}, do: [], else: [news]

      [first | rest] ->
        [%{news | appeared: first}] ++
          Enum.map(rest, &%{appeared: &1, edges: [], patched: [], unsynced: []})
    end
  end

  # The part of a batch about the entity types this client is sent rows of. The dispatcher reads a
  # live batch for every type this build syncs, and a client given fewer is told nothing of the
  # rest: no row of them, and no pair with an end among them, since no set it is sent names their
  # rows. A catch-up's chunks are read for the client's own types, which this leaves as they are.
  #
  # Only ever narrower than the part: a live reload can drop a type from what the build syncs while
  # a session given it runs, and a part read without the type has no pairs to state its sets by.
  defp narrow(%{synced_types: synced_types} = part, %{lens: nil, synced_types: synced_types}),
    do: part

  defp narrow(part, state) do
    part
    |> narrow_types(state)
    |> withhold(state.lens)
  end

  defp narrow_types(%{synced_types: synced_types} = part, %{synced_types: synced_types}), do: part

  defp narrow_types(part, state) do
    served = MapSet.new(state.synced_types)
    served? = &MapSet.member?(served, &1)

    pair_served? = fn {{source, _name, target}, _packed} ->
      served?.(source) and served?.(target)
    end

    %{
      part
      | checked: Map.filter(part.checked, fn {entity_type, _ids} -> served?.(entity_type) end),
        moved: Map.filter(part.moved, fn {entity_type, _ids} -> served?.(entity_type) end),
        pair_effects: Map.filter(part.pair_effects, pair_served?),
        pairs: Map.filter(part.pairs, pair_served?),
        readable: Map.filter(part.readable, fn {entity_type, _rows} -> served?.(entity_type) end),
        synced_types: Enum.filter(part.synced_types, served?),
        verdicts: Map.filter(part.verdicts, fn {entity_type, _rows} -> served?.(entity_type) end),
        whole_types: Enum.filter(part.whole_types, served?)
    }
  end

  # A client built against an older model is kept from the rows it has no label for as from rows its
  # user may not read: one it holds is told to drop, and one that turns servable is handed over
  # whole. Their ids go beside the part, since a part judged without trusting what the client holds
  # can't tell whether it holds them (see `tell_part/3`).
  defp withhold(part, nil), do: part

  defp withhold(part, lens) do
    {readable, withheld} =
      Enum.reduce(part.readable, {%{}, %{}}, fn {entity_type, rows}, {readable, withheld} ->
        {servable, unservable} =
          Map.split_with(rows, fn {_id, row} -> Lens.servable?(lens, row) end)

        withheld =
          if unservable == %{},
            do: withheld,
            else: Map.put(withheld, entity_type, Map.keys(unservable))

        {Map.put(readable, entity_type, servable), withheld}
      end)

    verdicts =
      Map.new(part.verdicts, fn {entity_type, rows} ->
        {entity_type, Map.drop(rows, Map.get(withheld, entity_type, []))}
      end)

    Map.merge(part, %{readable: readable, verdicts: verdicts, withheld: withheld})
  end

  # A part judged without trusting what the client holds hands over every readable row whole, and
  # tells only the rows the session holds to drop - while the client may hold a row the lens keeps
  # from it now, one that took a value added since while it was away. Taken as held, each is told to
  # drop by id: its user may read it, so the id tells the client nothing.
  #
  # Only the ones the part still checks: a catch-up's chunk drops the rows an earlier chunk settled
  # from what it checks after they were found withheld, and a row taken as held that nothing judges
  # would stay held.
  defp hold_withheld(pot, %{withheld: withheld} = part, false = _trust_held?) do
    Enum.reduce(withheld, pot, fn {entity_type, ids}, acc ->
      checked = Map.get(part.checked, entity_type, "")
      still_checked = Enum.filter(ids, &PackedIds.member?(checked, &1))

      %{acc | held: Held.add(acc.held, entity_type, still_checked)}
    end)
  end

  defp hold_withheld(pot, _part, _trust_held?), do: pot

  # The ids of the rows of the given type a returning client is taken to hold: those its user may
  # read, bar the ones the lens keeps from it, which only reading the rows tells apart.
  #
  # Read with no sets, which only the rows handed over need.
  defp read_ids(%{lens: lens} = state, entity_type) when lens != nil do
    if Lens.withholds?(lens, entity_type) do
      {rows, _read_seq} =
        state.read_fill.(entity_type, state.actor_user_id, state.replica_id, [])

      ids = for row <- rows, Lens.servable?(lens, row), do: row.id

      PackedIds.pack(ids)
    else
      state.read_ids.(entity_type, state.actor_user_id)
    end
  end

  defp read_ids(state, entity_type), do: state.read_ids.(entity_type, state.actor_user_id)

  # The rows of the given type the client is sent whole: every one its user may read, bar the ones
  # the lens keeps from it, with their sets left without them - and a set new since left empty, so
  # the fill's sets name only rows the client was told of.
  defp read_rows(%{lens: nil} = state, entity_type, synced_types) do
    state.read_fill.(entity_type, state.actor_user_id, state.replica_id, synced_types)
  end

  defp read_rows(state, entity_type, synced_types) do
    {rows, read_seq} =
      state.read_fill.(entity_type, state.actor_user_id, state.replica_id, synced_types)

    servable =
      for row <- rows, Lens.servable?(state.lens, row), do: Lens.servable_members(state.lens, row)

    {servable, read_seq}
  end

  defp translate(nil, message), do: message

  defp translate(lens, message), do: Lens.message(lens, message)

  # A batch read from a place below the edge read before a first arrival's fill is one the fill
  # read, and one below a returning client's is one its catch-up read: the dispatcher ended its
  # round before the session read the edge, since the edge is where a round ends, and a round reads
  # every effect committed by then. Either way its rows can be older than what the client was told,
  # so it is passed over, though it holds effects above the edge. What it would tell went out with
  # the fill or the catch-up: the gap holds every effect committed since the client's place when it
  # was read, and its chunks judge them on rows read after. A batch read from the edge or above was
  # read after every save at or below the edge ended.
  defp tell_part_unless_held(%{held_below: below} = state, %{place: {place_seq, _tx, _at}})
       when is_integer(below) and place_seq < below do
    state
  end

  defp tell_part_unless_held(state, part), do: tell_part(state, part)

  defp read_node_edge, do: ReadEdge.get(ReadEdge)

  # The entity types the page's own code reads, which the fill sends first (see
  # `Hologram.Sync.PageTypes`).
  defp page_types(page) do
    page
    |> PageTypes.lookup()
    |> MapSet.new()
  end

  # A type read again whole for this user, because a grant moved what it may read of every row of
  # it, and what that tells the client - in frames of its own, after the batch's, since a frame's
  # deltas are applied grouped by kind rather than in the order they were worked out.
  #
  # Given a salt, the client is also told every row of the type it may keep, by hash, and drops the
  # rest: for a returning client whose user lost a grant, where a row the grant hid can be held
  # without the session knowing. One list, in a frame of its own claiming no number - a client
  # dropping every row missing from part of a list would drop the rest of it. A row of the type the
  # client's own batch creates after the read, its answer filing it before this frame lands, goes
  # with the rest until that batch is told, once the catch-up is over.
  defp reread_type(_entity_type, %{cut: cut} = state, _types, _trust_held?, _salt, _created)
       when cut != nil,
       do: state

  defp reread_type(entity_type, state, synced_types, trust_held?, keep_salt, created) do
    {rows, read_seq} = read_rows(state, entity_type, synced_types)

    read_pairs = &Live.pairs_touching(&1, synced_types)

    {news, pot} =
      Pot.reread(state.pot, entity_type, rows, read_pairs, trust_held?: trust_held?)

    # The rows handed over carry their verdicts. Worked out here, rather than as their frames are
    # built, for the log to be checked once everything told is read.
    appeared_verdicts =
      Map.new(news.appeared, &{&1.id, Frame.row_verdicts(state.actor_user_id, &1)})

    # The grant can move the verdicts of the rows the client holds too - a rule naming the role, or
    # one a global role satisfies - while their read access stands. Those of the rest are worked out
    # here, and only the ones that moved are told.
    stale =
      rows
      |> Enum.reject(&is_map_key(appeared_verdicts, &1.id))
      |> Verdicts.stale(state.told_verdicts, state.actor_user_id)

    # Read after the batch, so its rows can hold batches of this client's the session hasn't told:
    # their frames claim the number the read found, and the session keeps its own (see
    # `tell_part/3`). A verdict patch names a row the client holds, which it takes as a write to the
    # row, as it takes a pair, so the patches go in frames of their own under the session's number,
    # as the pairs do (see `send_news/4`) - told twice, a verdict changes nothing.
    case check_log(state) do
      %{cut: nil} = checked ->
        %{checked | pot: pot}
        |> send_news(
          news,
          %{entity_type => appeared_verdicts},
          higher_seq(state.applied_seq, read_seq),
          created
        )
        |> send_verdict_patches(stale)
        |> send_keep(entity_type, keep_salt, rows)

      cut ->
        cut
    end
  end

  defp send_verdict_patches(state, []), do: state

  # Split by the frame size, as a fill's rows are: a grant on a whole type can move the verdicts of
  # every row of it the client holds.
  defp send_verdict_patches(state, stale) do
    stale
    |> Enum.sort_by(fn {row, _verdicts} -> row.id end)
    |> Enum.chunk_every(Catchup.rows_per_frame())
    |> Enum.reduce(state, fn chunk, acc ->
      news = %{appeared: [], edges: [], patched: Verdicts.patches([], chunk), unsynced: []}

      send_frames(acc, news, %{}, acc.applied_seq)
    end)
  end

  defp send_keep(state, _entity_type, nil, _rows), do: state

  defp send_keep(state, entity_type, salt, rows) do
    send_keep_ids(state, entity_type, salt, Enum.map(rows, & &1.id))
  end

  defp send_keep_ids(state, entity_type, salt, ids) do
    keep = Frame.keep_hashed(entity_type, salt, ids)

    state
    |> send_unsent(nil, nil)
    |> Map.put(:unsent, {[keep], nil})
  end

  # Frames carrying the given news, the rows handed over split across them by the frame size and
  # everything else riding the first (see `split_news/1`). A row handed over carries the given
  # verdicts for it, which its caller read before it checked the log - any not given would be
  # worked out here, after the check.
  #
  # The frames claim the given number. One above the session's own is a claim about rows read with
  # this client's later batches in them, which holds for the rows handed over whole and not for a
  # pair filed under a row the client already holds: the client takes a pair as a write to that
  # row, which isn't restated. So the pairs go in a frame of their own, under the session's number -
  # a pair applied twice changes nothing.
  #
  # The rows told by hash go in frames of their own, claiming no number at all: the client drops
  # what it holds of them and of the sets naming them under rows these frames don't restate, and a
  # number would have it take its own writes to those rows as being in what it holds.
  #
  # A row handed over that the client's own batches created, among the given ones, goes marked as
  # its own (see `Hologram.Sync.Frame.put_entity/3`).
  defp send_news(state, news, verdicts, claim, created) do
    {hidden, rows_news} = Map.pop(news, :hidden, [])

    state
    |> send_rows(rows_news, verdicts, claim, created)
    |> send_hidden(hidden)
  end

  defp send_rows(state, %{edges: edges} = news, verdicts, claim, created)
       when claim != state.applied_seq and edges != [] do
    state
    |> send_frames(%{news | edges: []}, verdicts, claim, created)
    |> send_frames(
      %{appeared: [], edges: edges, patched: [], unsynced: []},
      verdicts,
      state.applied_seq
    )
  end

  defp send_rows(state, news, verdicts, claim, created),
    do: send_frames(state, news, verdicts, claim, created)

  # Split by the frame size as the rows handed over are, so no frame carries more hashes than it
  # would rows.
  defp send_hidden(state, hidden) do
    hidden
    |> Enum.flat_map(fn {entity_type, salt, ids} ->
      ids
      |> Enum.chunk_every(Catchup.rows_per_frame())
      |> Enum.map(&{entity_type, salt, &1})
    end)
    |> Enum.reduce(state, fn entry, acc ->
      news = %{appeared: [], edges: [], hidden: [entry], patched: [], unsynced: []}

      acc
      |> send_unsent(nil, nil)
      |> Map.put(:unsent, {Frame.deltas(news, acc.actor_user_id), nil})
    end)
  end

  # Only the batch's last frame carries its place. The client keeps each frame's cursor as the frame
  # lands, so an earlier frame carrying it would have a client cut off after that frame come back
  # past the rest of the batch, which it would then never get. The others carry none, which leaves
  # the client where it was: one cut off among them replays the batch. So each frame is held back
  # until the next one is worked out, and the last until the batch is over (see `flush_frames/2`).
  defp send_frames(state, news, verdicts, claim, created \\ %{}) do
    news
    |> split_news()
    |> Enum.reduce(state, fn frame_news, acc ->
      frame_deltas = Frame.deltas(frame_news, acc.actor_user_id, verdicts, created)

      acc
      |> send_unsent(nil, nil)
      |> Map.put(:unsent, {frame_deltas, claim})
      |> remember_verdicts(frame_deltas)
    end)
  end

  # Sends the batch's last frame, with the batch's place and how far the numbers are final. A
  # batch with nothing for the client still moves how far they are, given the one told before it,
  # so it sends a frame with no deltas: a number the client holds becomes final when the limit
  # passes it, whether or not a row of the client's moves with it.
  defp flush_frames(%{final_seq: final_seq, unsent: nil} = state, final_seq), do: state

  defp flush_frames(%{unsent: nil} = state, _told_final_seq) do
    send_unsent(%{state | unsent: {[], nil}}, cursor(state), state.final_seq)
  end

  defp flush_frames(state, _told_final_seq) do
    send_unsent(state, cursor(state), state.final_seq)
  end

  defp send_unsent(%{unsent: nil} = state, _cursor, _final_seq), do: state

  defp send_unsent(%{unsent: {deltas, claim}} = state, cursor, final_seq) do
    tell_client(%{state | unsent: nil}, {:sync_deltas, cursor, deltas, claim, final_seq})
  end

  # How far the numbers are final, told in a frame of its own once it moves. The session joins the
  # node's sessions in the callback that fills it or catches it up and reads the published limit
  # right after, which covers a round whose list it missed - and a round that listed it tells a
  # limit only when it is above the one read.
  defp tell_final(state, final_seq) do
    if above?(final_seq, state.final_seq) do
      state
      |> Map.put(:final_seq, final_seq)
      |> tell_client({:sync_deltas, nil, [], nil, final_seq})
    else
      state
    end
  end

  defp above?(_seq, nil), do: true

  defp above?(seq, other_seq), do: seq > other_seq

  # What one batch tells this client: where it leaves it, how far its own batches are in, what the
  # batch changed of what it holds and may read, which rows its own batches created it may not
  # hold (see `Hologram.Sync.Pot.decide/3`), the verdicts it moved, and then the types a grant moved
  # whole.
  #
  # The rows were read after the batch, so they can hold a later batch of this client's own that the
  # batch doesn't. The client takes a frame's number to cover every write of its own to the rows the
  # frame names, so a frame naming a row with that batch in it has to claim that batch, or the client
  # shows the batch's writes twice - and a patch carries only the attributes the batch wrote, so a
  # patch claiming it would drop what the client shows of the batch's other writes. So a part a
  # later batch of this client's overtook hands its rows over whole, as read with that batch in them,
  # under that batch's number. The session keeps the number of what it was told: the next part is
  # judged against it, so one the same later batch overtook goes out whole too. The fill raises it
  # from its own reads, and the catch-up from the batches its chunks hold, each chunk claiming its
  # own overtaking number in its frames - which is safe because the edge is read after them: a part
  # such a batch can overtake starts below the edge, and goes out whole (see `trusts_held?/2`).
  #
  # Given `trust_held?: false`, every row the user may read is handed over whole whatever the
  # session takes the client to hold - a catch-up's chunk, whose held ids were read rather than told.
  # A returning client's session also tells such a part's rows the user may have lost by hash, as
  # it does one with a transaction below the edge read after the catch-up: a change after the gap
  # was read can take a hidden row out of reach of a chunk's search - a task its project's going
  # private hid moving to another private project before the chunk walks the tables - and the
  # change's own batch then finds the row hidden and not held.
  #
  # Given `tell_final?: false`, a part with nothing for the client sends no frame to say how far
  # the numbers are final (see `final_told_before/3`).
  defp tell_part(state, part, opts \\ []) do
    own_seq = state.replica_id && Map.get(part.own_seqs, state.replica_id)
    overtaking_seq = state.replica_id && Map.get(part.overtaking_seqs, state.replica_id)

    placed = %{
      state
      | applied_seq: higher_seq(state.applied_seq, own_seq),
        final_seq: higher_seq(state.final_seq, part.final_seq),
        place: max_place(state.place, part.place)
    }

    created = own_puts(part, state.replica_id)

    overtaken? = overtaken?(placed.applied_seq, overtaking_seq)
    trust_given? = Keyword.get(opts, :trust_held?, true)
    trust_held? = trust_given? and trusts_held?(placed, part) and not overtaken?
    hidden_salt = unless trust_given? and trusts_held?(placed, part), do: state.drop_salt

    {news, pot} =
      placed.pot
      |> hold_withheld(part, trust_held?)
      |> Pot.decide(part,
        created: created,
        hidden_salt: hidden_salt,
        trust_held?: trust_held?
      )

    stale = stale_verdicts(placed, part, trust_held?)

    decided = %{placed | pot: pot}
    claim = if overtaken?, do: overtaking_seq, else: placed.applied_seq

    # A grant's id is worked out from who holds which role on what (see
    # `Hologram.Auth.RoleGrant`), so a client could hash the grants it guesses and learn which of
    # them exist. Grants are told by a list of the ones the client may keep instead, which names
    # only grants it may read (see `keep_grants/3`).
    {grants_hidden, hidden} = Enum.split_with(news.hidden, &(elem(&1, 0) == RoleGrant))

    news_with_verdicts = %{
      news
      | hidden: hidden,
        patched: Verdicts.patches(news.patched, stale)
    }

    told =
      decided
      |> send_news(news_with_verdicts, part.verdicts, claim, created)
      |> keep_grants(grants_hidden, hidden_salt)

    # A reread is judged by the edge alone: its frames claim its own read's number, so a later
    # batch of this client's that overtook the part leaves its rows as true as they are.
    reread_trust? = trust_given? and trusts_held?(placed, part)

    keep_salt = Keyword.get(opts, :keep_salt)

    part.whole_types
    |> Enum.reduce(
      told,
      &reread_type(&1, &2, part.synced_types, reread_trust?, keep_salt, created)
    )
    |> flush_frames(final_told_before(state, placed, opts))
  end

  # How far the numbers were final as the client was told before the part, which its last frame
  # moves on from - or, given `tell_final?: false`, as the part leaves them, so a part with nothing
  # for the client sends no frame.
  defp final_told_before(state, placed, opts) do
    if Keyword.get(opts, :tell_final?, true), do: state.final_seq, else: placed.final_seq
  end

  # The rows the client's own batches in the part created, which it files once each batch is
  # confirmed (see `Hologram.Sync.Pot.decide/3`). A stream serving no replica has none.
  defp own_puts(_part, nil), do: %{}

  defp own_puts(part, replica_id), do: Map.get(part.own_puts, replica_id, %{})

  # Read as they stand, rather than taken from what the session holds of them: a grant the client's
  # own write made meanwhile - a creator's, which the browser files the moment its write is
  # answered - may be in no part the session has told yet, and a list without it would have the
  # client drop it. One the write makes between this read and the list landing is still dropped,
  # until the write's own batch hands it over, after the catch-up.
  #
  # Once per session. Every grant a list leaves out that the client may hold is one its user could
  # not read when the session read what the client holds, since the session holds every other one
  # and drops it by id when it goes. A grant the list names that the session doesn't hold - one its
  # user could read when the list was read - is kept (`grants_kept`), and dropped by id should a
  # later part hide it: naming a grant its user could read tells the client nothing.
  defp keep_grants(state, [], _salt), do: state

  defp keep_grants(%{grants_kept: nil} = state, _grants_hidden, salt) do
    ids =
      state
      |> read_ids(RoleGrant)
      |> PackedIds.unpack()

    # A list read from another log would have the client drop every grant of this one.
    case check_log(state) do
      %{cut: nil} = checked -> keep_listed_grants(checked, ids, salt)
      cut -> cut
    end
  end

  defp keep_grants(state, grants_hidden, _salt) do
    named =
      grants_hidden
      |> Enum.flat_map(fn {_type, _salt, ids} -> ids end)
      |> MapSet.new()
      |> MapSet.intersection(state.grants_kept)

    if MapSet.size(named) == 0 do
      state
    else
      deltas =
        named
        |> Enum.sort()
        |> Enum.map(&Frame.unsync_entity(&1, RoleGrant))

      state
      |> send_unsent(nil, nil)
      |> Map.put(:unsent, {deltas, nil})
      |> Map.put(:grants_kept, MapSet.difference(state.grants_kept, named))
    end
  end

  defp keep_listed_grants(state, ids, salt) do
    held =
      state.pot.held
      |> Held.ids(RoleGrant)
      |> MapSet.new()

    listed = MapSet.new(ids)

    # A grant the session holds that the list leaves out - one a change not told yet hid - is one
    # the client drops, so the session no longer holds it either, and hands it over whole should it
    # come back.
    pot = Pot.drop(state.pot, RoleGrant, Enum.sort(MapSet.difference(held, listed)))

    %{
      send_keep_ids(state, RoleGrant, salt, ids)
      | grants_kept: MapSet.difference(listed, held),
        pot: pot
    }
  end

  # A row handed over whole travels with its verdicts, and none held is patched when held isn't
  # trusted. The verdicts are the part's, read in the batch's recheck.
  defp stale_verdicts(state, part, true = _trust_held?) do
    state.pot
    |> Pot.verdict_rows(part)
    |> Verdicts.moved(state.told_verdicts)
  end

  defp stale_verdicts(_state, _part, false = _trust_held?), do: []

  defp overtaken?(_told_seq, nil), do: false

  defp overtaken?(nil, _overtaking_seq), do: true

  defp overtaken?(told_seq, overtaking_seq), do: overtaking_seq > told_seq

  # Whether what the session holds can be trusted to say what the client holds of the batch's rows.
  # Not for a batch with a serial at or below the last one handed out once the fill or the catch-up
  # was over. The fill read each type at its own moment, so such a save can be in the rows of some
  # types and not in those read before it committed - a row it made readable was sent with the type
  # read after it, while the rows read before named nothing of it. A catch-up takes its client to
  # hold what the user may read when it reads that, which a transaction committing around it can
  # make true of a row the client never got, and its chunks read the rows after that. Such a batch
  # hands every row it may read over whole, which restates its sets and tells the pairs filed under
  # the rows read before (see `Hologram.Sync.Pot.decide/3`).
  defp trusts_held?(%{trust_edge: nil}, _part), do: true

  defp trusts_held?(%{trust_edge: trust_edge}, %{seq_range: {lowest, _highest}}) do
    lowest > trust_edge
  end

  # The later place by seq. A place's transaction and time only tell one entry at a seq from
  # another, so they never order two places.
  defp max_place(nil, place), do: place

  defp max_place({seq, _tx, _at} = place, {other_seq, _other_tx, _other_at})
       when seq >= other_seq,
       do: place

  defp max_place(_place, other_place), do: other_place
end
