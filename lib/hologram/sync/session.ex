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
  # never rows: the ids its client holds, and the ones it told it to drop. Of a lazy query's answer
  # it keeps what it last told: the ids answering it and the values of derived fields told with them.
  #
  # A client coming back with a place is caught up from the log (see `catch_up/1`): the effects
  # since its place, a chunk at a time, each judged the way a live batch is, once the node's gate
  # lets it in (see `Hologram.Sync.Gate`). Then it is synced by read access like a first arrival.
  #
  # The rows of a lazy type (`sync_mode: :lazy`) reach the client only through the queries reading
  # it, which the client subscribes to once it knows the session by its token, told in the session's
  # first frame (see `run_op/3`). The session reads each, hands over the rows the client lacks and
  # says the query is ready, and reads it again for every batch touching a type it reads (see
  # `rerun_queries/2`). Two kinds of rows of a lazy type are sent without a query: the user's own row
  # (see `admit_user_row/1`) and the rows the client's own batches created (see
  # `Hologram.Sync.Pot.decide/3`). A client coming back kept the rows of lazy types its queries
  # brought it. It presents them to the new session, which tells it what changed of them, and holds
  # the ones its user may read (see `present_rows/2`).
  #
  # The fill, the catch-up and what a client asks go through sync's own pool (see
  # `Hologram.Sync.Pool`), so a wave of them leaves the app's own requests alone.

  use GenServer, restart: :temporary

  require Logger

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Codec
  alias Hologram.DB.Instance
  alias Hologram.DB.Oplog
  alias Hologram.DB.QueryCache
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Policy.Edges
  alias Hologram.Query.Window
  alias Hologram.Reflection
  alias Hologram.Sync.BoundedRead
  alias Hologram.Sync.Carry
  alias Hologram.Sync.Catchup
  alias Hologram.Sync.Cursor
  alias Hologram.Sync.Dispatcher
  alias Hologram.Sync.Fill
  alias Hologram.Sync.FinalSeq
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Gate
  alias Hologram.Sync.Held
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Lens.Related
  alias Hologram.Sync.Live
  alias Hologram.Sync.Outbox
  alias Hologram.Sync.PackedIds
  alias Hologram.Sync.PageTypes
  alias Hologram.Sync.Pool
  alias Hologram.Sync.Pot
  alias Hologram.Sync.ReadEdge
  alias Hologram.Sync.Request
  alias Hologram.Sync.Sessions
  alias Hologram.Sync.Subscription
  alias Hologram.Sync.Verdicts
  alias Hologram.WriteBatch.Record

  # How soon a session waiting for the dispatcher's first edge asks again, doubling up to the last.
  # The dispatcher starts below the saves running as the node starts rather than waiting for them,
  # so the edge usually comes with its first round, while a server that can't hand out serials, a
  # hot standby, keeps it waiting for good.
  @first_edge_wait_ms 10

  @last_edge_wait_ms 1_000

  # How many rows of a batch a query is asked about by their ids before it is read again in full,
  # which then costs about as much.
  @max_asked_ids 500

  # How many lazy queries a session keeps open. A page shows a handful, and each is state the session
  # holds for as long as its client stays.
  @max_queries 256

  # How many of the client's requests that others replaced a session remembers. A browser names at
  # most 100 in a request (see `Hologram.Sync.Request`), and one replaced long ago has no way to come
  # any more.
  @max_replaced_requests 256

  @token_bytes 16

  @doc """
  Starts a session for a client on the given `:page`, telling `:client` what changes for it. It runs
  under the instance of the process that starts it (see `Hologram.DB.Instance`), so what is said
  here of the node is said of that instance.

  `:actor_user_id` is who the client is, or nil for an anonymous one - every row is checked
  against it before being sent, so what the client named as its page decides only the order the
  types fill in, never what it may see of them.

  `:read_edge` reads how far the node's dispatcher has read the log (see `Hologram.Sync.ReadEdge`),
  the place of an entry at the final limit beside the digest of the sync tokens it was taken under,
  or nil before its first round. Read once the session has joined the node's sessions and before the
  fill or the gap, its place is the one the first frames claim: every save with an entry at or below
  it ended before the session read anything, so a first arrival's fill holds it, and a returning
  client's gap covers it. Its digest (see `Hologram.DB.Oplog.sync_tokens_digest/0`) is stamped on
  every frame, and on every place one hands over: the dispatcher stops every session when the server
  may have lost commits, and a session that finds another digest first stops itself, so a session
  lives within one digest. A session waits to join until there is one. It defaults to reading the
  node's read edge.

  `:read_log_head` reads the digest of the sync tokens the database holds now with the seq of the
  log's last entry, defaulting to `Hologram.DB.Oplog.head/0`. The edge's digest is the one the
  dispatcher last found, which lags a log replaced under it, so what the session reads is sent only
  once the database's digest, read after it, is still the edge's. Otherwise the session sends none
  of it and ends with `{:shutdown, :log_changed}`. A live batch is read for every session at once, right after the
  dispatcher's own check of the digest, so only what the session reads for it beside is checked
  here. The seq says how far the log went when what the session read was read, which the frames
  telling it carry (see `Hologram.Sync.Outbox.note_log_seq/2`). A live batch brings its own.

  `:wake_dispatcher` is called when a session ends so, for the node to find the change before its
  next poll. It defaults to waking the node's dispatcher.

  `:read_final` reads the limit the node's dispatcher last published (see
  `Hologram.Sync.FinalSeq.published/0`), read right after the edge. A round publishes its limit
  before it lists the sessions to tell, so a session joining after the list was taken, which the
  round never tells, reads it here, and claims it as final once what it reads after holds it. It
  defaults to reading the node's published limit.

  `:final_checked` answers whether the limit the node's dispatcher last published was checked in
  the server's run (see `Hologram.Sync.FinalSeq.checked?/0`), asked after each check of the digest.
  The limit a session claims, and every one the dispatcher tells it after, is the published one as
  it is, so a session that finds it unchecked - the server may have restarted, failed over or been
  restored since it was worked out, losing writes at or below it - sends none of what it read, and
  ends with `{:shutdown, :log_changed}` as for a log replaced, waking the dispatcher to check it.
  It defaults to the node's check.

  `:policy_digest` names the rules this session judges rows by, as a cursor names them (see
  `Hologram.Policy.cursor_digest/0`), taken once where the session is started and stamped on every
  place a frame hands over: a place is a claim about what the client holds, and what it holds is
  what these rules let it see. Taken once rather than read per frame, because the rules can change
  under a running session - a live reload does that - and a place stamped with the new rules would
  vouch for rows the old ones decided.

  `:types_digest` is the digest of the entity types sync sends, those of them it sends lazily,
  whether the browser checks permissions and the model the rows are read under (see
  `Hologram.Sync.Cursor.types_digest/4`), taken where the session is started and stamped on every
  place beside the policy digest, for the same reason: a client filled with other types holds none
  of a type added since, and one filled under another model holds rows a migration may have changed
  since.

  `:rebuild_seq` is the number of the last rebuild of its local database the client has done (see
  `Hologram.Sync.Rebuild.seq/0`), 0 for none, taken where the session is started and stamped on
  every place beside the types digest.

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
  defaults to `Hologram.WriteBatch.Record.highest_confirmed_seq/1`, once it has joined the node's
  sessions and before it tells anything: every batch confirmed before that read is in the rows read
  after it, and one confirmed after reaches the session as a batch, whose own number raises it. It
  says nothing of the rows the client held before them: a returning client's rows stand as of the
  place it came back from until a chunk of its catch-up restates them. So the pairs of a part judged
  without trusting what the client holds claim no number (see `tell_part/3`).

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

  `:read_held_rows` reads the rows of the given ids of one entity type, answering what
  `Hologram.Sync.Fill.read_held_rows/5` answers, which it defaults to - a reader for the same
  reason. The rows a client presents are read with it too.

  `:read_query` reads a lazy query the client subscribes to, answering what
  `Hologram.Sync.Subscription.read/4` answers for the client's lens, which it defaults to - a reader
  for the same reason. It runs in a process of its own (see `read_bounded/3`), within the limits given
  as `:read_limits`, the options of `Hologram.Sync.BoundedRead.run/2`, none by default.

  `:read_part` reads, for a returning client, its user's part of one chunk of the gap, answering
  what `Hologram.Sync.Live.part/6` answers, which it defaults to - a reader for the same reason.

  `:outbox` holds the options of the outbox frames go out through, none by default (see
  `Hologram.Sync.Outbox.new/2`). It's given the `:lens` beside them.

  `:synced_types` are the entity types the client is sent rows of, the types this build syncs (see
  `Hologram.DB.QueryCache.synced_types/0`) by default - fewer for a client built against an older
  model, whose code reads only some of them. A batch's part names every type this build syncs, and
  the session tells the client only of the ones it is given.

  `:lens` is how a client built against an older model is served, resolved (see
  `Hologram.Sync.Lens.resolve/2`), or nil for a client of the current one. Every message goes out
  translated into the client's names, and a row it has no label for - one holding an enum value
  added since, or a grant of a role or an entity type added since - is kept from it as one its user
  may not read. Once the model the lens was built for no longer runs, the session ends with
  `{:shutdown, :model_held}` rather than send anything more through it. A lazy query it subscribes to
  is answered under the key it spelled in the older model's names, and read without the rows the
  client is kept from, so a page is filled and a count is taken past them (see
  `Hologram.Sync.Lens.Term.withhold/2` and `Hologram.Sync.Lens.Reader`). One this build doesn't answer with that key is refused as
  stale (see `Hologram.Sync.Subscription.rebuild/5`). Of the entity types the lens names as deleted,
  a fill tells it first that it has no rows.
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts) do
    {server_opts, init_opts} = Keyword.split(opts, [:name])

    GenServer.start_link(__MODULE__, {Instance.current!(), init_opts}, server_opts)
  end

  @impl GenServer
  def init({instance, opts}) do
    Instance.put_current(instance)

    # Read once and asked about once: whether this client is resuming IS whether it arrived with a
    # gap to read, and two reads of the same option are two chances for them to say different
    # things.
    read_gap = Keyword.get(opts, :read_gap)
    resuming = read_gap != nil
    client = Keyword.fetch!(opts, :client)
    lens = Keyword.get(opts, :lens)
    synced_types = Keyword.get(opts, :synced_types) || QueryCache.synced_types()

    outbox_opts =
      opts
      |> Keyword.get(:outbox, [])
      |> Keyword.put(:lens, lens)

    state = %{
      actor_user_id: Keyword.get(opts, :actor_user_id),
      announced: MapSet.new(),
      applied_seq: Keyword.get(opts, :applied_seq),
      # What the client asked before the fill or the catch-up ended, as encoded requests, the latest
      # first (see `run_client_ops/1`).
      client_ops: [],
      cut: nil,
      # The salt a returning client's catch-up hashes the rows it may hold and lost by (see
      # `tell_part/3`), one per session, so every frame of the catch-up and the batches after it
      # hash alike, and the client works the digests of what it holds out once.
      drop_salt: if(resuming, do: Frame.drop_salt()),
      edge_wait_ms: @first_edge_wait_ms,
      final_checked: Keyword.get(opts, :final_checked, &FinalSeq.checked?/0),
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
      # The user entity type, when the client is sent it lazily (see `admit_user_row/1`).
      lazy_user_type: lazy_user_type(synced_types),
      lens: lens,
      outbox: Outbox.new(client, outbox_opts),
      page: Keyword.fetch!(opts, :page),
      page_types: MapSet.new(),
      # A returning client's frames claim no place until a chunk of its gap is told: until then it
      # is where it came back from. A first arrival's is the edge read before its fill.
      place: nil,
      policy_digest: Keyword.fetch!(opts, :policy_digest),
      pot: Pot.new(),
      # The lazy queries the client is subscribed to, by key.
      queries: %{},
      read_edge: Keyword.get(opts, :read_edge, &read_node_edge/0),
      read_final: Keyword.get(opts, :read_final, &FinalSeq.published/0),
      read_fill: Keyword.get(opts, :read_fill, &Fill.read/4),
      read_gap: read_gap,
      read_held_rows: Keyword.get(opts, :read_held_rows, &Fill.read_held_rows/5),
      read_ids: Keyword.get(opts, :read_ids, &Fill.read_ids/2),
      read_limits: Keyword.get(opts, :read_limits, []),
      read_applied_seq: Keyword.get(opts, :read_applied_seq, &Record.highest_confirmed_seq/1),
      read_log_head: Keyword.get(opts, :read_log_head, &Oplog.head/0),
      read_part: Keyword.get(opts, :read_part, &Live.part/6),
      read_query: Keyword.get(opts, :read_query, &Subscription.read(&1, &2, &3, lens)),
      rebuild_seq: Keyword.fetch!(opts, :rebuild_seq),
      replica_id: Keyword.get(opts, :replica_id),
      # The numbers of the client's requests that others it made were taken in place of, the highest
      # ones first, up to a limit (see `Hologram.Sync.Request.replaced/1`).
      replaced_requests: [],
      resuming: resuming,
      sync_tokens_digest: nil,
      synced_types: synced_types,
      # What the client's requests to this session carry, so one made to the session before it, which
      # knew other things of the client, is dropped.
      token: token(),
      told_verdicts: %{},
      trust_edge: nil,
      types_digest: Keyword.fetch!(opts, :types_digest),
      unsent: nil,
      wake_dispatcher: Keyword.get(opts, :wake_dispatcher, &wake_node_dispatcher/0)
    }

    # Watched as well as linked, through the outbox: a link takes this session down only with a
    # client that crashes, and one that ends normally would leave it among the node's sessions,
    # judged for and sent every batch for nobody.
    {:ok, state, {:continue, :greet}}
  end

  # The token names nothing of the model, so it goes out under a hold too.
  @impl GenServer
  def handle_continue(:greet, state) do
    {:noreply, put_message(state, {:sync_session, state.token}), {:continue, :subscribe}}
  end

  # A session joins the node's sessions only once the dispatcher has an edge to read: a fill or a
  # gap has to be dated by one, and a batch reaching the session before it is read would have
  # nothing to be judged against. Waiting for it here rather than once joined keeps the session
  # answering its client meanwhile. The dispatcher's first round can find no place yet - a server it
  # can't read the run on, or a save that hasn't told its lowest serial - so this asks again until
  # one does.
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
    ensure_lens_running!(state)
    :ok = Sessions.register(state.actor_user_id, related_reads(state.lens))

    case state.read_edge.() do
      nil ->
        {:stop, {:shutdown, :edge_gone}, state}

      {edge, sync_tokens_digest} ->
        joined_final = state.read_final.()

        state =
          put_sync_tokens_digest(
            %{state | page_types: page_types(state.page)},
            sync_tokens_digest
          )

        filled = Pool.run(fn -> fill(read_applied_seq(state), edge, joined_final) end)

        {:noreply, run_client_ops(filled)}
    end
  rescue
    # The frames and markers name the model the server runs, which a hold refuses to read. The
    # client comes back through the doors once it is released, as it does from a catch-up.
    Hologram.StaleDataModelError -> {:stop, {:shutdown, :model_held}, state}
  end

  # A returning client waits its turn at the node's gate. It hasn't joined the node's sessions yet,
  # so no batch reaches it meanwhile, and waiting costs the node nothing but the wait.
  defp subscribe(state) do
    {:noreply, %{state | gate_ref: Gate.ask()}}
  end

  # What the process reports of itself - to `:sys.get_status/1`, and in the report a crash writes -
  # leaves out the values of the batch it was reading, which are every client's, and what a client
  # asked, which holds values its user entered. A log is no place for them.
  @impl GenServer
  def format_status(status) do
    status
    |> redact_message()
    |> redact_queries()
  end

  defp redact_message(%{message: {:live, _part}} = status) do
    %{status | message: {:live, :redacted}}
  end

  defp redact_message(%{message: {:sync_request, _token, _request}} = status) do
    %{status | message: {:sync_request, :redacted}}
  end

  defp redact_message(status), do: status

  defp redact_queries(%{state: %{client_ops: _client_ops, queries: _queries} = state} = status) do
    %{status | state: %{state | client_ops: :redacted, queries: :redacted}}
  end

  defp redact_queries(status), do: status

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
    |> tell_part_unless_held(part)
    |> noreply_sleeping_when_idle()
  rescue
    Hologram.StaleDataModelError -> {:stop, {:shutdown, :model_held}, state}
  end

  # The final limit moved in a round with nothing to read, so the numbers up to it are final, and
  # the client is told so in a frame of its own (see `Hologram.Sync.Live.route/4`). Telling it reads
  # the data model's digest, which a hold refuses, as for a part.
  def handle_info({:final, final_seq}, state) do
    state
    |> tell_final(final_seq)
    |> noreply_sleeping_when_idle()
  rescue
    Hologram.StaleDataModelError -> {:stop, {:shutdown, :model_held}, state}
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

    asked = run_client_ops(%{caught_up | gate_ref: nil})

    {:noreply, asked, :hibernate}
  end

  # What the client asks of the session (see `run_op/3`). One made to another session, by the token
  # it carries, is dropped: the client asks again of the session whose token it hears.
  def handle_info({:sync_request, token, request}, state)
      when token != state.token or state.cut != nil do
    tell_requests_run(state, [request])

    {:noreply, state}
  end

  # A request the client gave up on can come after the one made in its place, which asks for what the
  # client wants by then: run late, it would open a query closed since, or close one opened since. So
  # one that another taken replaced is dropped, also when it waits here to be run (see
  # `run_client_ops/1`). Any other is run however late it comes: the client got it answered, and
  # doesn't make it again. It closes nothing a later one opened (see `run_op/3`).
  def handle_info({:sync_request, _token, request}, state) do
    if Request.number(request) in state.replaced_requests do
      tell_requests_run(state, [request])

      {:noreply, state}
    else
      %{state | client_ops: [request | state.client_ops]}
      |> note_replaced_requests(Request.replaced(request))
      |> run_client_ops()
      |> noreply_sleeping_when_idle()
    end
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

  # The session is to drop the requests with the given numbers from here on. A client numbers its
  # requests upwards, so the highest are the ones most likely to come yet.
  defp note_replaced_requests(state, numbers) do
    replaced_requests =
      (numbers ++ state.replaced_requests)
      |> Enum.uniq()
      |> Enum.sort(:desc)
      |> Enum.take(@max_replaced_requests)

    %{state | replaced_requests: replaced_requests}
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
  #
  # A lazy type (`sync_mode: :lazy`) is never filled, nor declared complete: only the queries
  # reading it send its rows, bar the user's own row (see `admit_user_row/1`).
  #
  # A client of an older model is told first of the types deleted since (see `tell_deleted_types/1`).
  defp fill(state, {edge_seq, _transaction_id, _at} = edge, joined_final) do
    state = %{state | final_seq: max(edge_seq, joined_final), held_below: edge_seq, place: edge}
    synced_types = state.synced_types
    filled_types = Enum.reject(synced_types, &Reflection.lazy_entity?/1)

    page_types =
      state.page_types
      |> MapSet.intersection(MapSet.new(filled_types))
      |> Enum.sort()

    fill_order = page_types ++ (filled_types -- page_types)

    # With no type to read, the marker alone claims the edge, and the limit, to be the log's.
    checked = if fill_order == [], do: check_log(state), else: state
    told = tell_deleted_types(checked)

    # A session cut while filling reads no further type: nothing it reads would reach the client.
    {filled, named} =
      Enum.reduce_while(fill_order, {told, %{}}, fn entity_type, {acc, named} ->
        if acc.cut do
          {:halt, {acc, named}}
        else
          {:cont, fill_type(acc, named, entity_type, synced_types)}
        end
      end)

    end_fill(filled, named)
  end

  # The client may hold rows of a type deleted since, and a page of it may wait for the type, so it's
  # told to keep none and that it has them all. The messages are in the client's names already, and the
  # current model can use one again for another type, so they go out untranslated. The marker claims
  # the limit, so the log is checked.
  defp tell_deleted_types(%{lens: %Lens{deleted_types: [_type | _types] = types}} = state) do
    salt = Frame.drop_salt()
    deltas = Enum.map(types, &Frame.keep_hashed(&1, salt, []))

    state
    |> check_log()
    |> tell_untranslated({:sync_deltas, nil, deltas, nil, nil})
    |> tell_untranslated({:sync_synced, {:types, types, state.applied_seq}, nil, state.final_seq})
  end

  defp tell_deleted_types(state), do: state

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

    told = admit_user_row(%{filled | pot: pot})

    # The rows read are garbage now, and a session can sit idle for as long as its client stays,
    # with nothing allocating to collect them.
    :erlang.garbage_collect()

    # Read once every type is: what a save with a serial at or below it wrote may be in the rows of
    # some types and not in those read before it committed (see `trusts_held?/2`).
    %{told | trust_edge: Oplog.last_serial()}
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
    {rows, given, read_seq} = read_rows(state, entity_type, synced_types)

    case tell_rows(state, entity_type, rows, given, read_seq) do
      %{cut: nil} = told -> {told, name_set_members(rows, named)}
      cut -> {cut, named}
    end
  end

  defp tell_rows(state, entity_type, rows, given, read_seq) do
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
          |> tell_client(
            {:sync_deltas, nil, put_given(deltas, chunk, given, acc), applied_seq, nil}
          )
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
    ensure_lens_running!(state)
    :ok = Sessions.register(state.actor_user_id, related_reads(state.lens))
    state = read_applied_seq(state)

    case state.read_edge.() do
      nil ->
        cut(state, {:shutdown, :edge_gone})

      {edge, sync_tokens_digest} ->
        state
        |> put_sync_tokens_digest(sync_tokens_digest)
        |> catch_up_to(edge, state.read_final.())
    end
  rescue
    Hologram.StaleDataModelError -> cut(state, {:shutdown, :model_held})
  end

  # What the lens gives the client can be read from entity types that went with the model it leads
  # to, so nothing is worked out through one of a model no longer running. The session ends as it
  # does when it finds out while telling (see `tell_client/3`).
  defp ensure_lens_running!(%{lens: nil}), do: :ok

  defp ensure_lens_running!(%{lens: lens}) do
    if lens.data_model_digest != Model.digest(), do: raise(Hologram.StaleDataModelError)

    :ok
  end

  # What the client's tab is given values read from, for the dispatcher to find the rows a batch
  # moves them of (see `Hologram.Sync.Sessions.list/0`).
  defp related_reads(nil), do: nil

  defp related_reads(lens) do
    paths = Lens.related_paths(lens)

    if paths != %{}, do: {lens.data_model_digest, paths}
  end

  defp related_paths(nil), do: %{}

  defp related_paths(lens), do: Lens.related_paths(lens)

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

  # A lazy type isn't read: a client holds only the rows of it its queries brought, never every row
  # its user may read, so what it holds of one is what it says it holds.
  defp read_held(state) do
    held =
      state.synced_types
      |> Enum.reject(&Reflection.lazy_entity?/1)
      |> Enum.reduce(Held.new(), fn entity_type, acc ->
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
  # A type moved whole for the user, as a grant can move it, is read again once, in the chunk that
  # first names it: read after the gap, it holds every later grant change too. When the gap takes a
  # grant of the user's away, the rows it hid can't be listed without reading the whole type, so the
  # client is told which rows of the type it may keep instead, by hash (see `reread_type/6`).
  defp tell_gap(%{cut: cut} = state, _gap, _edge) when cut != nil, do: state

  defp tell_gap(state, gap, edge) do
    {edge_seq, _transaction_id, _at} = edge

    context = %{
      edge: edge_seq,
      edge_place: edge,
      # As the dispatcher reads its batches (see `Hologram.Sync.Live.route/4`): a build where no
      # client checks permissions sends rows without verdicts, so the search follows no verdicts'
      # edges.
      edges: Edges.index(QueryCache.permission_checking?(), related_paths(state.lens)),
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
  # deleted, never updated, so a deleted one is all that takes one away. Asked of the log about the
  # gap's grant deletes alone, without reading their payloads back, so it costs what those few
  # effects cost whatever the size of the gap. A delete records the row as decoded from its columns,
  # so a grant names its user in the one spelling an id decodes to, which
  # `Hologram.Auth.canonical_id/1` gives too.
  defp grant_lost?(_gap, nil), do: false

  defp grant_lost?(gap, actor_user_id) do
    seqs = for %{entity_type: RoleGrant, op: :delete, seq: seq} <- gap, do: seq

    Oplog.any_old_data_match?(seqs, %{"user_id" => Auth.canonical_id(actor_user_id)})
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

    chunk_settled = settle(settled, part, state.pot, told.pot)

    # A type read again is settled whole: every row of it the user may read went out, and the
    # session takes the client to hold exactly those.
    reread_settled =
      Enum.reduce(part.whole_types, chunk_settled, fn entity_type, acc ->
        Held.add(acc, entity_type, Held.ids(told.pot.held, entity_type))
      end)

    {told, reread_settled, MapSet.union(reread, MapSet.new(part.whole_types))}
  end

  # The gap is read without payloads, which keeps its size a count (see `Hologram.Sync.Catchup`),
  # and the backwards search reads them, so they are read for one chunk at a time. A pair's came with
  # the gap.
  defp with_data(chunk) do
    data =
      chunk
      |> Enum.reject(&(&1.op in [:add_relationship, :delete_relationship]))
      |> Enum.map(& &1.seq)
      |> Oplog.read_data()

    Enum.map(chunk, fn effect -> Map.merge(effect, Map.get(data, effect.seq, %{})) end)
  end

  # The place of a chunk's last effect, or the edge when that is lower: a save with an entry below
  # the effect and above the edge can have been running when the gap was read, and commit after,
  # while every one at or below the edge had ended. Claiming the edge replays the effects above it,
  # which hands their rows over again and loses nothing.
  defp chunk_place(chunk, {edge_seq, _transaction_id, _at} = edge) do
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

  # What a chunk settled, given what the session took the client to hold before it and once it is
  # told: every row the user may read is handed over whole, bar one of a lazy type the client doesn't
  # hold, which is left to the chunk holding its creation by the client's own batch. Every held row
  # the chunk checked that the user may not read is dropped, and every other row it may have moved
  # out of the user's reach is told by hash, or by id when the client's own batch created it.
  defp settle(settled, part, pot, told_pot) do
    Enum.reduce(part.checked, settled, fn {entity_type, packed_ids}, acc ->
      {held, _not_held} = Held.split(pot.held, entity_type, packed_ids)

      {sent_ids, unsent_ids} =
        part.readable
        |> Map.get(entity_type, %{})
        |> Map.keys()
        |> Enum.split_with(&Held.member?(told_pot.held, entity_type, &1))

      unsent = MapSet.new(unsent_ids)

      moved_ids =
        part.moved
        |> Map.get(entity_type, "")
        |> PackedIds.unpack()
        |> Enum.reject(&MapSet.member?(unsent, &1))

      # A row the lens keeps from the client was told to drop by this chunk or an earlier one (see
      # `hold_withheld/3`).
      withheld_ids =
        part
        |> Map.get(:withheld, %{})
        |> Map.get(entity_type, [])

      Held.add(
        acc,
        entity_type,
        sent_ids ++ PackedIds.unpack(held) ++ moved_ids ++ withheld_ids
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

  defp caught_up(state, {edge_seq, _transaction_id, _at} = edge, joined_final) do
    told = admit_user_row(state)

    announce_all(%{
      told
      | final_seq: higher_seq(told.final_seq, max(edge_seq, joined_final)),
        held_below: edge_seq,
        place: max_place(told.place, edge),
        read_gap: nil,
        trust_edge: Oplog.last_serial()
    })
  end

  # What the client asked runs only once the fill or the catch-up ended: before that the client holds
  # no whole pot for a query to be answered over, and a catch-up starts by replacing what the session
  # knows of what it holds. Until then it waits here.
  #
  # The rows it presents run first: a query then hands over only the rows the client lacks.
  defp run_client_ops(%{client_ops: []} = state), do: state

  defp run_client_ops(%{cut: cut} = state) when cut != nil, do: state

  defp run_client_ops(state) do
    if MapSet.member?(state.announced, :all) do
      ensure_lens_running!(state)

      # One replaced while it waited is dropped, like one that comes after (see `handle_info/2`).
      requests =
        state.client_ops
        |> Enum.reject(&(Request.number(&1) in state.replaced_requests))
        |> Enum.reverse()

      ran = Pool.run(fn -> run_requests(requests, %{state | client_ops: []}) end)

      tell_requests_run(state, state.client_ops)

      ran
    else
      state
    end
  rescue
    Hologram.StaleDataModelError -> cut(state, {:shutdown, :model_held})
  end

  # One of the things a client asks, in the request with the given number:
  #
  #   * `{:hold, rows_by_label}` - to be told of the given rows of lazy types, and have the ones its
  #     user may read held: per entity type label as the client spells it, each row's id with the
  #     number the client holds of it, or nil (see `present_rows/2`).
  #
  #   * `{:subscribe, key, module, field, encoded_args}` - to be answered the lazy query with the
  #     given key, which the given derived field of the given component or page module runs given
  #     the values of its arguments (see `Hologram.Sync.Subscription.rebuild/5`). The module and the
  #     field are strings. One already open is read and answered again.
  #
  #   * `{:release, key}` - to have the query with the given key closed. The rows it brought stay
  #     held.
  #
  # A client numbers its requests upwards, and two can come in the other order, each through a node
  # of its own. So an open query keeps the number of the request that last opened it, and what a
  # lower numbered one asks of it is passed over: a release was made before the query was opened
  # again, and a subscribe was answered by the later one.
  defp run_op(_op, _number, %{cut: cut} = state) when cut != nil, do: state

  defp run_op({:hold, rows_by_label}, _number, state), do: present_rows(state, rows_by_label)

  defp run_op({:release, key}, number, state) do
    if opened_later?(state, key, number),
      do: state,
      else: %{state | queries: Map.delete(state.queries, key)}
  end

  defp run_op({:subscribe, key, _module, _field, _encoded_args} = op, number, state) do
    if opened_later?(state, key, number), do: state, else: open_query(state, op, number)
  end

  defp opened_later?(%{queries: queries}, key, number) do
    case queries do
      %{^key => %{number: opened_number}} -> opened_number > number
      _not_open -> false
    end
  end

  defp open_query(state, {:subscribe, key, module, field, _encoded_args} = op, number) do
    with :ok <- check_subscribable(state, key),
         {:ok, found_field} <- Subscription.find_field(module, field),
         {:ok, term, read_term, result, read_seq} <-
           read_new_query(state, op, found_field) do
      query = %{
        applied_seq: nil,
        count: nil,
        field: found_field,
        number: number,
        own_columns?: Subscription.own_columns?(read_term),
        read_term: read_term,
        root_ids: nil,
        term: term,
        types: Window.entity_types(read_term),
        values: %{}
      }

      tell_query(state, key, query, result, read_seq)
    else
      {:refused, reason} -> refuse_query(state, key, reason)
    end
  end

  # The arguments come from the client, so all that is done with them is done within the limits of a
  # read. What the reader's process is given is copied to it, so the state isn't.
  defp read_new_query(state, {:subscribe, key, module, field, encoded_args}, found_field) do
    %{actor_user_id: actor_user_id, lens: lens, read_query: read_query, replica_id: replica_id} =
      state

    opts = [actor_user_id: actor_user_id, lens: lens, synced_types: state.synced_types]

    read = fn read_term, on_connection ->
      on_connection.(fn -> read_query.(read_term, actor_user_id, replica_id) end)
    end

    read_bounded(state, found_field, fn on_connection ->
      args = Request.decode_args(encoded_args)

      with {:ok, term} <- Subscription.rebuild(key, module, field, args, opts),
           read_term = servable_term(Subscription.read_term(term), lens),
           {:ok, result, read_seq} <- read.(read_term, on_connection) do
        {:ok, term, read_term, result, read_seq}
      end
    end)
  end

  # Reads a query that is open already, as the given read term reads it.
  defp read_open_query(state, query, read_term) do
    %{actor_user_id: actor_user_id, read_query: read_query, replica_id: replica_id} = state

    read_bounded(state, query.field, fn on_connection ->
      on_connection.(fn -> read_query.(read_term, actor_user_id, replica_id) end)
    end)
  end

  # A client picks the arguments of a lazy query, so it can ask for more rows than the node has memory
  # for, or have the field's function run for good. A read stopped at a limit is refused as one whose
  # function raises, and told of in the log by the field alone: the arguments hold values the user
  # entered. What it raises is raised here, as if it ran in the session.
  defp read_bounded(state, {module, name}, read) do
    case BoundedRead.run(read, state.read_limits) do
      {:ok, result} ->
        result

      {:error, reason} ->
        Logger.error(
          "refused a lazy query of the derived field #{inspect(name)} of #{inspect(module)}: " <>
            stopped_reason(reason)
        )

        {:refused, :raised}
    end
  end

  defp stopped_reason(:exit),
    do: "the process reading it was ended by another one it was linked to"

  defp stopped_reason(:memory) do
    "reading it took too much memory, bound what its arguments can ask for"
  end

  defp stopped_reason(:time) do
    "reading it took too long, bound what its arguments can ask for"
  end

  # Decoded only now, since a request takes more memory decoded (see `Hologram.Sync.Request`).
  defp run_requests(requests, state) do
    ran = run_requests(requests, state, &match?({:hold, _rows_by_label}, &1))

    run_requests(requests, ran, &(not match?({:hold, _rows_by_label}, &1)))
  end

  defp run_requests(requests, state, runs?) do
    Enum.reduce(requests, state, fn request, acc ->
      number = Request.number(request)

      request
      |> Request.decode()
      |> Enum.filter(runs?)
      |> drop_repeated_subscribes()
      |> Enum.reduce(acc, &run_op(&1, number, &2))
    end)
  end

  # A query a request asks for several times is read and answered once, for the last of them, so a
  # release between two of them leaves it open.
  defp drop_repeated_subscribes(ops) do
    ops
    |> Enum.reverse()
    |> Enum.uniq_by(fn
      {:subscribe, key, _module, _field, _encoded_args} -> {:subscribe, key}
      # Unlike any other, so it stays.
      _op -> make_ref()
    end)
    |> Enum.reverse()
  end

  # What the client is told of the rows it presents (see `Hologram.Sync.Pot.verify/5`). It is told
  # first which of them it holds from here on, and always, however few: it can wait for that before
  # it presents more (see `Hologram.Sync.Frame.encode_query_envelope/4`). The links that stand at
  # them go with that, and are told again after it, since that names no number and so claims none of
  # the client's own batches. A label of no lazy type the client is sent rows of is passed over. The
  # held ones are added to what the session knows, which a catch-up's read of what the client holds
  # replaced before this runs.
  #
  # A read can hold batches of this client's the session hasn't told, so the rows handed over claim
  # the number it found, and the session keeps its own (see `reread_type/6`). Each type is read on
  # its own, and the number one read found says nothing about another's rows, so each type's rows go
  # under their own. They are verified together all the same: a set stated before the rows of another
  # type count as held would lack them. The patches of the rows the client holds as they are name
  # sets and verdicts only, which the client takes as a write to the row, so they go under the
  # session's number, as the pairs do (see `send_news/5`).
  #
  # What was read, the verdicts of the rows told included, is told only once the log is found to be
  # the one it was read from (see `check_log/1`).
  defp present_rows(state, rows_by_label) do
    lazy_types = lazy_types(state, Enum.map(rows_by_label, &elem(&1, 0)))

    labeled =
      for {label, rows} <- rows_by_label,
          entity_type = lazy_types[label],
          do: {label, entity_type, Map.new(rows)}

    presented =
      Enum.reduce(labeled, %{}, fn {_label, entity_type, seqs_by_id}, acc ->
        Map.update(acc, entity_type, seqs_by_id, &Map.merge(&1, seqs_by_id))
      end)

    reads = Enum.map(presented, &read_presented(state, &1))
    rows = Enum.flat_map(reads, fn {_presented, rows, _given, _read_seq} -> rows end)

    # Each type is read once.
    given =
      Enum.reduce(reads, %{}, fn {_presented, _rows, given, _read_seq}, acc ->
        Map.merge(acc, given)
      end)

    read_pairs = &Live.pairs_touching(&1, state.synced_types)

    {news, links, pot} = Pot.verify(state.pot, rows, presented, read_pairs, state.synced_types)

    link_deltas =
      Frame.deltas(
        %{appeared: [], edges: links, patched: [], unsynced: []},
        state.actor_user_id
      )

    verdicts = row_verdicts_by_type(news.appeared, state.actor_user_id)
    patched = presented_patches(state, news.patched)

    told =
      %{state | pot: pot}
      |> check_log()
      |> tell_client({:sync_query, {:held, held_ids(labeled, rows), link_deltas}})

    # A cut client hears nothing more.
    if told.cut do
      told
    else
      presented_news = Map.merge(news, %{given: given, patched: patched})

      send_presented(told, reads, presented_news, verdicts)
    end
  end

  # The lazy types the client is sent rows of, by the label it names each by, among the given ones.
  # Without a lens the labels are this build's.
  defp lazy_types(%{lens: nil} = state, _labels) do
    for entity_type <- state.synced_types,
        Reflection.lazy_entity?(entity_type),
        into: %{},
        do: {Codec.encode_enum_value(entity_type), entity_type}
  end

  defp lazy_types(state, labels) do
    for label <- labels,
        entity_type = Lens.current_type(state.lens, label),
        entity_type in state.synced_types and Reflection.lazy_entity?(entity_type),
        into: %{},
        do: {label, entity_type}
  end

  defp read_presented(state, {entity_type, seqs_by_id} = presented) do
    {rows, given, read_seq} =
      entity_type
      |> state.read_held_rows.(
        Map.keys(seqs_by_id),
        state.actor_user_id,
        state.replica_id,
        []
      )
      |> servable_rows(state)

    {presented, rows, given, read_seq}
  end

  defp send_presented(state, reads, news, verdicts) do
    edges_news = %{appeared: [], edges: news.edges, patched: [], unsynced: []}

    reads
    |> Enum.reduce(state, &send_read_rows(&1, news, verdicts, &2))
    |> send_frames(edges_news, %{}, state.applied_seq)
    |> send_patches(news.patched, news.given)
    |> send_unsent(nil, nil)
  end

  defp send_read_rows(
         {{entity_type, _seqs_by_id}, _rows, _given, read_seq},
         news,
         verdicts,
         state
       ) do
    type_news = %{
      appeared: Enum.filter(news.appeared, &(&1.__struct__ == entity_type)),
      edges: [],
      given: news.given,
      patched: [],
      unsynced: Enum.filter(news.unsynced, fn {_id, type} -> type == entity_type end)
    }

    send_frames(state, type_news, verdicts, higher_seq(state.applied_seq, read_seq))
  end

  # The ids the client presented of the rows its user may read, by the label it spelled.
  defp held_ids(labeled, rows) do
    readable = MapSet.new(rows, &{&1.__struct__, &1.id})

    Map.new(labeled, fn {label, entity_type, seqs_by_id} ->
      ids =
        seqs_by_id
        |> Map.keys()
        |> Enum.filter(&MapSet.member?(readable, {entity_type, &1}))
        |> Enum.sort()

      {label, ids}
    end)
  end

  # The verdicts of a row can move while the client isn't told, with the row's number unchanged, so
  # they go out whatever the client holds. So can the values the lens gives the client for it from
  # related rows.
  defp presented_patches(state, patched) do
    patched
    |> Enum.map(fn {row, changes} ->
      {row, changes, presented_verdicts(row, state.actor_user_id)}
    end)
    |> Enum.reject(fn {row, changes, verdicts} ->
      changes == %{} and verdicts == nil and not given_related?(state.lens, row.__struct__)
    end)
  end

  # Split by the frame size, as the rows handed over are: one related row can have the given values
  # of every row reading it move.
  defp send_patches(state, patched, given) do
    patched
    |> Enum.chunk_every(Catchup.rows_per_frame())
    |> Enum.reduce(state, fn chunk, acc ->
      news = %{appeared: [], edges: [], given: given, patched: chunk, unsynced: []}

      send_frames(acc, news, %{}, acc.applied_seq)
    end)
  end

  defp presented_verdicts(row, actor_user_id) do
    verdicts = Frame.row_verdicts(actor_user_id, row)

    if verdicts != %{}, do: verdicts
  end

  defp check_subscribable(%{queries: queries}, key) do
    if map_size(queries) < @max_queries or is_map_key(queries, key),
      do: :ok,
      else: {:refused, :limit}
  end

  # One open until then is closed: the client holds it as refused.
  defp refuse_query(state, key, reason) do
    tell_client(
      %{state | queries: Map.delete(state.queries, key)},
      {:sync_query, {:refused, key, reason}}
    )
  end

  # The rows of the query the client lacks, then that it holds all of it, with the ids answering it
  # and the values of derived fields stated for its rows (see `Hologram.Sync.Carry.stated_values/1`).
  # The read can hold batches of this client's the session hasn't told, so both claim the number the
  # read found, and the session keeps its own (see `reread_type/6`).
  defp tell_query(state, key, query, result, read_seq) do
    claim = query_claim(state, query, read_seq)

    if query.term.cardinality == :count do
      tell_count(state, key, query, result, claim)
    else
      state
      |> admit_rows(result_rows(result, state), claim)
      |> tell_ready(key, query, answer(result), claim)
    end
  end

  # Never below what the query's last answer claimed: the client goes by the latest one.
  defp query_claim(state, query, read_seq) do
    state.applied_seq
    |> higher_seq(read_seq)
    |> higher_seq(query.applied_seq)
  end

  defp tell_count(state, key, query, count, claim) do
    state
    |> check_log()
    |> put_query(key, %{query | applied_seq: claim, count: count})
    |> tell_client({:sync_query, {:count, key, count, claim}})
  end

  defp tell_ready(state, key, query, {root_ids, values}, claim) do
    state
    |> check_log()
    |> put_query(key, %{query | applied_seq: claim, root_ids: root_ids, values: values})
    |> tell_client({:sync_query, {:ready, key, root_ids, values, claim}})
  end

  # What a query's result tells beside its rows.
  defp answer(result), do: {Carry.root_ids(result), Carry.stated_values(result)}

  defp put_query(state, key, query), do: %{state | queries: Map.put(state.queries, key, query)}

  # Hands over the given rows the client doesn't hold. Only rows of the types the client is sent rows
  # of, as a batch's are (see `narrow/2`), once the log is found to be the one they and their verdicts
  # were read from (see `check_log/1`).
  defp admit_rows(state, {rows, given}, claim) do
    synced_rows = Enum.filter(rows, &(&1.__struct__ in state.synced_types))
    read_pairs = &Live.pairs_touching(&1, state.synced_types)
    {news, pot} = Pot.admit(state.pot, synced_rows, read_pairs, state.synced_types)

    admit_news(%{state | pot: pot}, Map.put(news, :given, given), claim)
  end

  # With no row to hand over there is nothing to tell, so nothing to check either.
  defp admit_news(state, %{appeared: []}, _claim), do: state

  defp admit_news(state, news, claim) do
    verdicts = row_verdicts_by_type(news.appeared, state.actor_user_id)

    state
    |> check_log()
    |> send_news(news, verdicts, {claim, state.applied_seq}, %{})
    |> send_unsent(nil, nil)
  end

  # The user's own row of a lazy user type, which no query has to read for the client to answer the
  # session's user.
  defp admit_user_row(%{cut: cut} = state) when cut != nil, do: state

  defp admit_user_row(state) do
    if lacks_user_row?(state) do
      {rows, given, read_seq} =
        state.lazy_user_type
        |> state.read_held_rows.(
          [Auth.canonical_id(state.actor_user_id)],
          state.actor_user_id,
          state.replica_id,
          []
        )
        |> servable_rows(state)

      admit_rows(state, {rows, given}, higher_seq(state.applied_seq, read_seq))
    else
      state
    end
  end

  # An id of no user entity names no row.
  defp lacks_user_row?(%{lazy_user_type: nil}), do: false

  defp lacks_user_row?(%{lazy_user_type: user_type} = state) do
    case Auth.canonical_id(state.actor_user_id) do
      nil -> false
      user_id -> not Held.member?(state.pot.held, user_type, user_id)
    end
  end

  # One a batch makes readable, for a user whose row was created or opened since the fill.
  defp admit_user_row_in(state, part) do
    if state.lazy_user_type != nil and user_row_in?(state, part),
      do: admit_user_row(state),
      else: state
  end

  defp user_row_in?(%{lazy_user_type: user_type} = state, part) do
    readable_ids = Map.get(part.readable, user_type, %{})

    user_type in part.whole_types or
      is_map_key(readable_ids, Auth.canonical_id(state.actor_user_id))
  end

  defp lazy_user_type(synced_types) do
    Enum.find(synced_types, &(Reflection.user_entity?(&1) and Reflection.lazy_entity?(&1)))
  end

  # Every open query reading a type the batch touches is read again once the batch is told: a row it
  # answers now is handed over, which nothing else sends, and the client is told when the ids
  # answering it, the values stated for its rows, or its count, changed. Also when the batch holds
  # the client's own writes, even with the same ids: the client places the writes the ids don't
  # include, and learns that they do from the number. The frames come after the one carrying the
  # batch's place, and carry none: a client cut off between them asks for its queries again when it
  # comes back.
  #
  # Read through the app's pool, as what keeps a connected client current is (see
  # `Hologram.Sync.Pool`). A read the database fails ends the session, as one for a whole type does,
  # and the client comes back through a catch-up. No query is open during a catch-up (see
  # `run_client_ops/1`), so its chunks have none to read again.
  defp rerun_queries(%{queries: queries} = state, _part) when map_size(queries) == 0, do: state

  defp rerun_queries(state, part) do
    touched = MapSet.new(Map.keys(part.checked) ++ part.whole_types)
    own? = is_map_key(part.own_seqs, state.replica_id)

    state.queries
    |> Enum.filter(fn {_key, query} -> Enum.any?(query.types, &MapSet.member?(touched, &1)) end)
    |> Enum.sort_by(fn {key, _query} -> key end)
    |> Enum.reduce_while(state, fn {key, query}, acc ->
      if acc.cut, do: {:halt, acc}, else: {:cont, rerun_query(acc, key, query, part, own?)}
    end)
  end

  defp rerun_query(state, key, query, part, own?) do
    with ids when ids != :unknown <- asked_ids(query, part),
         {:ok, root_ids} <- ask_about(state, query, ids, part) do
      # What the read found of the client's batches says nothing of the rows it didn't ask about. A
      # query asked about some of its rows reads no others, so no value is stated for its rows.
      retell_ready(state, key, query, {root_ids, %{}}, query_claim(state, query, nil), own?)
    else
      :unknown -> rerun_in_full(state, key, query, own?)
      {:refused, reason} -> refuse_query(state, key, reason)
    end
  end

  defp rerun_in_full(state, key, query, own?) do
    case read_open_query(state, query, query.read_term) do
      {:ok, count, _read_seq} when query.term.cardinality == :count and count == query.count ->
        state

      {:ok, count, read_seq} when query.term.cardinality == :count ->
        tell_count(state, key, query, count, query_claim(state, query, read_seq))

      {:ok, result, read_seq} ->
        claim = query_claim(state, query, read_seq)

        state
        |> admit_rows(result_rows(result, state), claim)
        |> retell_ready(key, query, answer(result), claim, own?)

      {:refused, reason} ->
        refuse_query(state, key, reason)
    end
  end

  defp retell_ready(
         state,
         _key,
         %{root_ids: root_ids, values: values},
         {root_ids, values},
         _claim,
         false = _own?
       ),
       do: state

  defp retell_ready(state, key, query, answer, claim, _own?),
    do: tell_ready(state, key, query, answer, claim)

  # The rows of the batch the query can be asked about on their own: for a query judging each row by
  # its own columns, only they can have started or stopped answering it. A batch that moved the whole
  # type, as a grant on it does, can have moved any row.
  defp asked_ids(%{own_columns?: false}, _part), do: :unknown

  defp asked_ids(%{read_term: %{entity: entity_type}}, part) do
    packed_ids = Map.get(part.checked, entity_type, "")

    if entity_type in part.whole_types or byte_size(packed_ids) > @max_asked_ids * 16,
      do: :unknown,
      else: PackedIds.unpack(packed_ids)
  end

  # The ids answering the query once the given rows of the batch are asked about: the ones that no
  # longer answer it leave. Unknown when one answers that didn't, or whose place among the rest may
  # have moved - the whole query is read to place it.
  defp ask_about(state, query, ids, part) do
    read_term = Subscription.restrict(query.read_term, ids)

    case read_open_query(state, query, read_term) do
      {:ok, rows, _read_seq} ->
        known_ids = MapSet.new(query.root_ids)
        in_place? = &in_place?(&1, state, query, known_ids, part)

        if Enum.all?(rows, in_place?) do
          answering_ids = MapSet.new(rows, & &1.id)

          gone =
            ids
            |> MapSet.new()
            |> MapSet.difference(answering_ids)

          {:ok, Enum.reject(query.root_ids, &MapSet.member?(gone, &1))}
        else
          :unknown
        end

      {:refused, _reason} = refused ->
        refused
    end
  end

  # A row the part's own read of it doesn't hold changed after, so what moved it isn't known.
  defp in_place?(%entity_type{id: id}, state, query, known_ids, part) do
    readable = Map.get(part.readable, entity_type, %{})
    written = Map.get(part.written, id, MapSet.new())

    MapSet.member?(known_ids, id) and is_map_key(readable, id) and
      Held.member?(state.pot.held, entity_type, id) and
      not Enum.any?(query.read_term.sort, fn {name, _direction} ->
        MapSet.member?(written, Atom.to_string(name))
      end)
  end

  # The stream lets only so much wait for the session to run (see `forward_sync_request/4` in
  # `Hologram.Realtime.SSE`). A request dropped for its token is told too, since the stream counted
  # it.
  defp tell_requests_run(state, requests) do
    size =
      requests
      |> Enum.map(&Request.size/1)
      |> Enum.sum()

    send(state.outbox.client, {:sync_requests_run, self(), size})
  end

  # Whether what the session just read was read under the digest of the sync tokens its frames name.
  # Read after the rows and outside their snapshot: a digest never comes back, so one that is still
  # the session's was the database's when the rows were read, and when the edge and the limit
  # published were. A log replaced since is not for the session to tell about: it sends nothing it
  # read, and ends for its client to come back through the doors, where the dispatcher, woken for
  # it, has it wait for the new log's edge. Until the dispatcher finds the change, its client waits
  # between tries as long as after any stream lost.
  #
  # The final limit the session claims is checked the same way, asked after the digest: that read
  # ran on a connection that, opened in a server run other than the one the limit was checked in,
  # had the limit doubted before it read (see `Hologram.DB.apply_session_settings/2`). So a limit
  # still checked then was checked in the run the rows were read in, and one that isn't may count
  # writes the server lost.
  #
  # The log's last entry is read with the digest, so after the rows too, and the frames sent from here
  # on name its seq: every change in the rows is at or below it.
  defp check_log(%{cut: cut} = state) when cut != nil, do: state

  defp check_log(%{sync_tokens_digest: sync_tokens_digest} = state) do
    {read_digest, log_seq} = read_log_head(state)

    if read_digest == sync_tokens_digest and state.final_checked.() do
      note_log_seq(state, log_seq)
    else
      state.wake_dispatcher.()

      cut(state, {:shutdown, :log_changed})
    end
  end

  # A hot standby can't read the unlogged table one of the sync tokens is in, and a restore has the
  # system tables dropped for a while. Neither vouches for what was read.
  defp read_log_head(state) do
    state.read_log_head.()
  rescue
    Postgrex.Error -> {nil, nil}
  end

  defp note_log_seq(state, log_seq) do
    %{state | outbox: Outbox.note_log_seq(state.outbox, log_seq)}
  end

  # One that is down runs a round as it starts, so there is nothing to wake.
  defp wake_node_dispatcher do
    case GenServer.whereis(Instance.current!().dispatcher) do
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
  defp tell_client(state, message, translate \\ &translate/2)

  defp tell_client(%{cut: cut} = state, _message, _translate) when cut != nil, do: state

  # A lens is of the model running when the handshake looked it up, and a live reload can change the
  # model while the session sits idle, under no hold by the time its next part is read. Through a
  # lens of the model before, the part's rows would reach the client under the wrong names - so
  # the session ends as under a hold, and the client comes back through the doors to a lens of the
  # model now running.
  defp tell_client(
         %{lens: %Lens{data_model_digest: data_model_digest}} = state,
         message,
         translate
       ) do
    if data_model_digest == Model.digest(),
      do: put_message(state, message, translate),
      else: cut(state, {:shutdown, :model_held})
  end

  defp tell_client(state, message, translate), do: put_message(state, message, translate)

  # A message already in the client's names.
  defp tell_untranslated(state, message) do
    tell_client(state, message, fn _lens, message -> message end)
  end

  defp put_message(state, message, translate \\ &translate/2) do
    case Outbox.put(state.outbox, translate.(state.lens, message)) do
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
      {true, {_seq, _transaction_id, _at} = place} ->
        Cursor.encode(
          place,
          state.sync_tokens_digest,
          state.policy_digest,
          state.types_digest,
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

  # The digest of the sync tokens a session lives within, named by the places it hands over and by
  # every frame.
  defp put_sync_tokens_digest(state, sync_tokens_digest) do
    %{
      state
      | outbox: %{state.outbox | sync_tokens_digest: sync_tokens_digest},
        sync_tokens_digest: sync_tokens_digest
    }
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
    |> withhold(state)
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
  # can't tell whether it holds them (see `tell_part/3`). So does what the lens gives the client for
  # the rest, by type and id, for the frames telling them to carry (see `put_given/4`).
  defp withhold(part, %{lens: nil}), do: part

  defp withhold(part, state) do
    {readable, given, withheld} =
      Enum.reduce(part.readable, {%{}, %{}, %{}}, fn {entity_type, rows},
                                                     {readable, given, withheld} ->
        {servable_rows, type_given} =
          rows
          |> Map.values()
          |> servable(state)

        {servable, unservable} = Map.split(rows, Enum.map(servable_rows, & &1.id))

        withheld =
          if unservable == %{},
            do: withheld,
            else: Map.put(withheld, entity_type, Map.keys(unservable))

        {Map.put(readable, entity_type, servable), Map.merge(given, type_given), withheld}
      end)

    verdicts =
      Map.new(part.verdicts, fn {entity_type, rows} ->
        {entity_type, Map.drop(rows, Map.get(withheld, entity_type, []))}
      end)

    Map.merge(part, %{given: given, readable: readable, verdicts: verdicts, withheld: withheld})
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

  # A read made after the rows committed and before their batch is told - of a lazy query, or of a
  # whole type - hands them over with no mark, as the session doesn't know yet whose they are. Taken
  # as not held, they are handed over again by their batch, marked as the client's own. Only the rows
  # the part checks: one an earlier chunk of a catch-up settled is not handed over again (see
  # `without_settled/2`), and stays held.
  defp hand_over_again(pot, part, created) do
    held =
      Enum.reduce(created, pot.held, fn {entity_type, packed_ids}, acc ->
        {checked_ids, _unchecked_ids} =
          part.checked
          |> Map.get(entity_type, "")
          |> PackedIds.split(packed_ids)

        Held.remove(acc, entity_type, PackedIds.unpack(checked_ids))
      end)

    %{pot | held: held}
  end

  # The ids of the rows of the given type a returning client is taken to hold: those its user may
  # read, bar the ones the lens keeps from it, which only reading the rows tells apart.
  #
  # Read with no sets, which only the rows handed over need.
  defp read_ids(%{lens: lens} = state, entity_type) when lens != nil do
    if Lens.withholds?(lens, entity_type) do
      {rows, _read_seq} =
        state.read_fill.(entity_type, state.actor_user_id, state.replica_id, [])

      {servable_rows, _given} = servable(rows, state)

      servable_rows
      |> Enum.map(& &1.id)
      |> PackedIds.pack()
    else
      state.read_ids.(entity_type, state.actor_user_id)
    end
  end

  defp read_ids(state, entity_type), do: state.read_ids.(entity_type, state.actor_user_id)

  # The rows of the given type the client is sent whole: every one its user may read, bar the ones
  # the lens keeps from it, with their sets left without them - and a set new since left empty, so
  # the fill's sets name only rows the client was told of.
  defp read_rows(state, entity_type, synced_types) do
    entity_type
    |> state.read_fill.(state.actor_user_id, state.replica_id, synced_types)
    |> servable_rows(state)
  end

  # The rows of the given type the client holds, as `read_rows/3` reads them: those of them its
  # user may still read, bar the ones the lens keeps from it.
  defp read_held_rows(state, entity_type, synced_types) do
    ids = Held.ids(state.pot.held, entity_type)

    entity_type
    |> state.read_held_rows.(ids, state.actor_user_id, state.replica_id, synced_types)
    |> servable_rows(state)
  end

  # The rows of a read the client can be told about, with what the lens gives it for them (see
  # `servable/2`), and the number the read found.
  defp servable_rows({rows, read_seq}, %{lens: nil}), do: {rows, %{}, read_seq}

  defp servable_rows({rows, read_seq}, state) do
    {servable, given} = servable(rows, state)

    {Related.servable_members(state.lens, servable, state.actor_user_id), given, read_seq}
  end

  # The given rows the lens doesn't keep from the client, with the values it gives for them and
  # their revisions by type and id. Both come from one computation, so no row is sent that had a
  # value only when it was judged.
  #
  # The related rows some of the values are read from are read now, after the given rows (see
  # `Hologram.Sync.Lens.Related.servable/3`). A change of one committed before that and not told yet
  # is in a batch after this, which tells the values again.
  defp servable(rows, %{actor_user_id: actor_user_id, lens: lens}) do
    judged = Related.servable(lens, rows, actor_user_id)

    given =
      for {%entity_type{id: id}, {values, _revisions} = row_given} <- judged,
          values != %{},
          reduce: %{} do
        acc -> Map.update(acc, entity_type, %{id => row_given}, &Map.put(&1, id, row_given))
      end

    {Enum.map(judged, fn {row, _given} -> row end), given}
  end

  # The rows a lazy query's result holds, bar the ones the lens keeps from the client. The read left
  # out the ones of its sets (see `Hologram.Sync.Lens.Reader.read/4`), which a to-one's target and a
  # derived field's rows aren't among. One taken as held here would never be handed over once it turns
  # servable. What the lens gives the client for them comes beside them (see `servable/2`).
  #
  # The rows the client holds are handed over to it no more, so the ones that take a read of related
  # rows to judge are left out: a query open over many rows is read again at every batch touching
  # them.
  defp result_rows(result, %{lens: nil}), do: {Carry.entities(result), %{}}

  defp result_rows(result, state) do
    result
    |> Carry.entities()
    |> Enum.reject(fn %entity_type{id: id} ->
      given_related?(state.lens, entity_type) and Held.member?(state.pot.held, entity_type, id)
    end)
    |> servable(state)
  end

  # Whether the lens gives the client values read from related rows for rows of the given type.
  defp given_related?(nil, _entity_type), do: false

  defp given_related?(lens, entity_type), do: Lens.reads_related?(lens, entity_type)

  defp servable_term(read_term, nil), do: read_term

  # The tab computes its derived fields by its own definitions, which can differ from the current
  # ones, so it's told no values of them.
  defp servable_term(read_term, lens) do
    Lens.Term.withhold(lens, Window.without_stated_values(read_term))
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
  defp tell_part_unless_held(%{held_below: below} = state, %{
         place: {place_seq, _transaction_id, _at}
       })
       when is_integer(below) and place_seq < below do
    state
  end

  defp tell_part_unless_held(state, part) do
    ensure_lens_running!(state)
    narrowed = narrow(part, state)

    # The dispatcher vouches for the part's own rows, but the given values read from related rows
    # were read here.
    checked = if related_given?(narrowed, state), do: check_log(state), else: state

    checked
    |> tell_part(narrowed)
    |> admit_user_row_in(narrowed)
    |> rerun_queries(narrowed)
  end

  defp related_given?(part, state) do
    Enum.any?(part.readable, fn {entity_type, _rows} ->
      given_related?(state.lens, entity_type)
    end)
  end

  defp token do
    @token_bytes
    |> :crypto.strong_rand_bytes()
    |> Base.url_encode64(padding: false)
  end

  defp read_node_edge, do: ReadEdge.get(Instance.current!().read_edge)

  # The entity types the page's own code reads, which the fill sends first (see
  # `Hologram.Sync.PageTypes`).
  defp page_types(page) do
    page
    |> PageTypes.lookup()
    |> MapSet.new()
  end

  # A type read again whole for this user, because a grant moved what it may read of every row of
  # it, or a change moved too many rows of a lazy type to list (see `Hologram.Sync.Search`), and what
  # that tells the client - in frames of its own, after the batch's, since a frame's deltas are
  # applied grouped by kind rather than in the order they were worked out.
  #
  # Given a salt, the client is also told every row of the type it may keep, by hash, and drops the
  # rest: for a returning client whose user lost a grant, where a row the grant hid can be held
  # without the session knowing. One list, in a frame of its own claiming no number - a client
  # dropping every row missing from part of a list would drop the rest of it. A row of the type the
  # client's own batch creates after the read, its answer filing it before this frame lands, goes
  # with the rest until that batch is told, once the catch-up is over.
  #
  # A lazy type (`sync_mode: :lazy`) is read only for the rows of it the client holds: the reread
  # hands over none it doesn't, since only the queries reading the type send its rows, and drops
  # the held ones its user may no longer read by id. Nor is a keep list told: the client drops
  # every row a list leaves out, and it holds only some of the rows its user may read.
  defp reread_type(_entity_type, %{cut: cut} = state, _types, _trust_held?, _salt, _created)
       when cut != nil,
       do: state

  defp reread_type(entity_type, state, synced_types, trust_held?, keep_salt, created) do
    lazy? = Reflection.lazy_entity?(entity_type)

    {rows, given, read_seq} =
      if lazy?,
        do: read_held_rows(state, entity_type, synced_types),
        else: read_rows(state, entity_type, synced_types)

    read_pairs = &Live.pairs_touching(&1, synced_types)

    {news, pot} =
      Pot.reread(state.pot, entity_type, rows, read_pairs,
        synced_types: synced_types,
        trust_held?: trust_held? and not given_moves?(state.lens, entity_type)
      )

    # The rows handed over carry their verdicts. Worked out here, rather than as their frames are
    # built, for the log to be checked once everything told is read.
    appeared_verdicts = row_verdicts(news.appeared, state.actor_user_id)

    # The verdicts of the rows the client holds can move too - of a rule naming a grant's role, or one
    # a global role satisfies - while their read access stands. Those of the rest are worked out
    # here, and only the ones that moved are told.
    kept = Enum.reject(rows, &is_map_key(appeared_verdicts, &1.id))

    stale =
      if lazy?,
        do: Verdicts.recheck_stale(entity_type, kept, state.told_verdicts, state.actor_user_id),
        else: Verdicts.stale(kept, state.told_verdicts, state.actor_user_id)

    # Read after the batch, so its rows can hold batches of this client's the session hasn't told:
    # their frames claim the number the read found, and the session keeps its own (see
    # `tell_part/3`). A verdict patch names a row the client holds, which it takes as a write to the
    # row, as it takes a pair, so the patches go in frames of their own under the session's number,
    # as the pairs do (see `send_news/5`) - told twice, a verdict changes nothing.
    case check_log(state) do
      %{cut: nil} = checked ->
        %{checked | pot: pot}
        |> send_news(
          Map.put(news, :given, given),
          %{entity_type => appeared_verdicts},
          {higher_seq(state.applied_seq, read_seq), pairs_claim(state, trust_held?)},
          created
        )
        |> send_verdict_patches(stale)
        |> send_keep(entity_type, if(not lazy?, do: keep_salt), rows)

      cut ->
        cut
    end
  end

  # Whether a type read again whole can have the given values of the rows the client holds move,
  # which nothing says row by row. A grant moves what its holder may read, which is what a set they
  # are read from holds. And a change that moved too many rows of a lazy type to list can be one of
  # the related row they are all read from.
  defp given_moves?(nil, _entity_type), do: false

  defp given_moves?(lens, entity_type) do
    Lens.reads_related_set?(lens, entity_type) or
      (Reflection.lazy_entity?(entity_type) and Lens.reads_related?(lens, entity_type))
  end

  defp row_verdicts(rows, actor_user_id) do
    Map.new(rows, &{&1.id, Frame.row_verdicts(actor_user_id, &1)})
  end

  # The verdicts of the rows of each type, as a frame's deltas are given them.
  defp row_verdicts_by_type(rows, actor_user_id) do
    rows
    |> Enum.group_by(& &1.__struct__)
    |> Map.new(fn {entity_type, type_rows} ->
      {entity_type, row_verdicts(type_rows, actor_user_id)}
    end)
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
  # row, which isn't restated. So the pairs go in a frame of their own, under the given number for
  # them - a pair applied twice changes nothing. That is the session's number, or none for a part
  # judged without trusting what the client holds (see `tell_part/3`).
  #
  # The rows told by hash go in frames of their own, claiming no number at all: the client drops
  # what it holds of them and of the sets naming them under rows these frames don't restate, and a
  # number would have it take its own writes to those rows as being in what it holds.
  #
  # A row handed over that the client's own batches created, among the given ones, goes marked as
  # its own (see `Hologram.Sync.Frame.put_entity/3`).
  #
  # The news can hold what the lens gives the client for its rows, under `given` (see
  # `put_given/4`).
  defp send_news(state, news, verdicts, {claim, pairs_claim}, created) do
    {hidden, rows_news} = Map.pop(news, :hidden, [])

    state
    |> send_rows(rows_news, verdicts, {claim, pairs_claim}, created)
    |> send_hidden(hidden)
  end

  defp send_rows(state, %{edges: edges} = news, verdicts, {claim, pairs_claim}, created)
       when pairs_claim != claim and edges != [] do
    state
    |> send_frames(%{news | edges: []}, verdicts, claim, created)
    |> send_frames(
      %{appeared: [], edges: edges, patched: [], unsynced: []},
      verdicts,
      pairs_claim
    )
  end

  defp send_rows(state, news, verdicts, {claim, _pairs_claim}, created),
    do: send_frames(state, news, verdicts, claim, created)

  # Split by the frame size as the rows handed over are, so no frame carries more digests than it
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
    {given, rows_news} = Map.pop(news, :given, %{})

    rows_news
    |> split_news()
    |> Enum.reduce(state, fn frame_news, acc ->
      patched_rows = Enum.map(frame_news.patched, fn {row, _changes, _verdicts} -> row end)

      frame_deltas =
        frame_news
        |> Frame.deltas(acc.actor_user_id, verdicts, created)
        |> put_given(frame_news.appeared ++ patched_rows, given, acc)

      acc
      |> send_unsent(nil, nil)
      |> Map.put(:unsent, {frame_deltas, claim})
      |> remember_verdicts(frame_deltas)
    end)
  end

  # The given deltas with what the lens gives the client for the given rows, which they put or patch
  # (see `Hologram.Sync.Lens.put_given/4`). The given values are by type and id.
  #
  # Nothing is put through a lens of a model no longer running, whose values this one may not be
  # able to encode: the session ends once it tells the deltas (see `tell_client/2`).
  defp put_given(deltas, _rows, given, _state) when given == %{}, do: deltas

  defp put_given(deltas, rows, given, %{lens: lens}) do
    if lens.data_model_digest == Model.digest() do
      given_rows =
        for %entity_type{id: id} <- rows,
            row_given = given[entity_type][id],
            into: %{},
            do: {{Codec.encode_enum_value(entity_type), id}, {entity_type, row_given}}

      Enum.map(deltas, &put_row_given(&1, given_rows, lens))
    else
      deltas
    end
  end

  defp put_row_given(%{op: op} = delta, given_rows, lens)
       when op in [:patch_entity, :put_entity] do
    case Map.fetch(given_rows, {delta.type, delta.id}) do
      {:ok, {entity_type, row_given}} -> Lens.put_given(lens, delta, entity_type, row_given)
      :error -> delta
    end
  end

  defp put_row_given(delta, _given_rows, _lens), do: delta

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
  # hold (see `Hologram.Sync.Pot.decide/3`), the verdicts it moved, and then the types moved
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
  # The session's number is read from the batches confirmed, so it can count batches whose rows the
  # client holds as they stood before them: a returning client's rows stand as of the place it came
  # back from until a chunk restates them. Such a batch reaches the session in a chunk of the
  # catch-up, or in a part with a serial at or below the edge read after it: a dispatcher round
  # sends every effect committed and not sent yet, so no part above the edge comes before it. Either
  # is judged without trusting what the client holds, so the pairs it tells again under the rows it
  # didn't read - which the client takes as writes to those rows - claim no number (see
  # `send_news/5`), and the client's writes to the rows land with a later frame. So do those of a
  # part read around a first arrival's fill, which only keeps them shown a moment longer.
  #
  # Given `tell_final?: false`, a part with nothing for the client sends no frame to say how far
  # the numbers are final (see `final_told_before/3`).
  defp tell_part(state, part, opts \\ []) do
    own_seq = state.replica_id && Map.get(part.own_seqs, state.replica_id)
    overtaking_seq = state.replica_id && Map.get(part.overtaking_seqs, state.replica_id)

    created = own_creates(part, state.replica_id)

    placed = %{
      note_log_seq(state, part.log_seq)
      | applied_seq: higher_seq(state.applied_seq, own_seq),
        final_seq: higher_seq(state.final_seq, part.final_seq),
        place: max_place(state.place, part.place),
        pot: hand_over_again(state.pot, part, created)
    }

    overtaken? = overtaken?(placed.applied_seq, overtaking_seq)
    trusted? = Keyword.get(opts, :trust_held?, true) and trusts_held?(placed, part)
    trust_held? = trusted? and not overtaken?
    hidden_salt = unless trusted?, do: state.drop_salt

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

    told_news =
      Map.merge(news, %{
        given: Map.get(part, :given, %{}),
        hidden: hidden,
        patched: Verdicts.patches(news.patched, stale)
      })

    told =
      decided
      |> send_news(told_news, part.verdicts, {claim, pairs_claim(decided, trusted?)}, created)
      |> send_patches(given_patches(decided, part, told_news), told_news.given)
      |> keep_grants(grants_hidden, hidden_salt)

    keep_salt = Keyword.get(opts, :keep_salt)

    # A reread is judged by the edge alone: its frames claim its own read's number, so a later
    # batch of this client's that overtook the part leaves its rows as true as they are.
    part.whole_types
    |> Enum.reduce(
      told,
      &reread_type(&1, &2, part.synced_types, trusted?, keep_salt, created)
    )
    |> flush_frames(final_told_before(state, placed, opts))
  end

  # The rows of the part the client holds whose given values are read from related rows, bar the
  # ones the given news tells already, each as a patch naming no value of its own: the values can
  # have moved with no change of the row. Sent again when they haven't, they change nothing.
  #
  # A part judged without trusting what the client holds hands them all over, so none is left then.
  defp given_patches(%{lens: nil}, _part, _news), do: []

  defp given_patches(state, part, news) do
    told_rows = news.appeared ++ Enum.map(news.patched, fn {row, _changes, _verdicts} -> row end)
    told = MapSet.new(told_rows, &{&1.__struct__, &1.id})

    for {entity_type, rows} <- part.readable,
        Lens.reads_related?(state.lens, entity_type),
        {id, row} <- Enum.sort_by(rows, fn {id, _row} -> id end),
        Held.member?(state.pot.held, entity_type, id),
        not MapSet.member?(told, {entity_type, id}),
        do: {row, %{}, nil}
  end

  # How far the numbers were final as the client was told before the part, which its last frame
  # moves on from - or, given `tell_final?: false`, as the part leaves them, so a part with nothing
  # for the client sends no frame.
  defp final_told_before(state, placed, opts) do
    if Keyword.get(opts, :tell_final?, true), do: state.final_seq, else: placed.final_seq
  end

  # The number a frame of a part's pairs alone claims, given whether the part was judged trusting
  # what the client holds (see `tell_part/3`).
  defp pairs_claim(state, true = _trusted?), do: state.applied_seq

  defp pairs_claim(_state, false = _trusted?), do: nil

  # The rows the client's own batches in the part created, which it files once each batch is
  # confirmed (see `Hologram.Sync.Pot.decide/3`). A stream serving no replica has none.
  defp own_creates(_part, nil), do: %{}

  defp own_creates(part, replica_id), do: Map.get(part.own_creates, replica_id, %{})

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

    # A list read under another digest of the sync tokens would have the client drop every grant it
    # holds under this one.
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

  defp max_place(
         {seq, _transaction_id, _at} = place,
         {other_seq, _other_transaction_id, _other_at}
       )
       when seq >= other_seq,
       do: place

  defp max_place(_place, other_place), do: other_place
end
