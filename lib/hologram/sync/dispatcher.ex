defmodule Hologram.Sync.Dispatcher do
  @moduledoc false

  # Reads the oplog forward and hands each round's effects to whoever routes them. One of these
  # runs per node: the log is shared, the reading is not, and two nodes reading it need no agreement
  # because each keeps its own place.
  #
  # The place is the final limit (see `Hologram.Sync.FinalLimit`), the serial every save at or below
  # has ended at, so no effect can still appear at or below it once it's read. Until the first limit
  # comes it is the start place, which is final the same way. The limit waits only for the saves
  # that hold the serial lock, so a long write outside Hologram delays nothing. A save running holds
  # the limit back, but not the saves committing around it: each round sends every committed effect
  # not yet sent, above the limit too, and keeps the seqs it skipped below the highest it sent,
  # which a save still running fills once it commits.

  use GenServer

  require Logger

  alias Hologram.DB.Instance
  alias Hologram.DB.Oplog
  alias Hologram.Sync.FinalLimit
  alias Hologram.Sync.ReadEdge

  # How long a prepared transaction holding the serial lock can hold the limit back before the
  # dispatcher says so. A two-phase commit is prepared for moments, while one its coordinator
  # abandoned holds the lock until someone commits or rolls it back by hand.
  @prepared_warning_ms :timer.minutes(1)

  # How long sync on this node can go without a place before the dispatcher says so. A start place
  # comes in the first round unless a save holds the serial lock without its lowest-serial lock (see
  # `Hologram.Sync.FinalLimit`): an old definition of the serial function, or a lock taken by hand.
  # Then sessions wait for the first limit, which waits for that save to end.
  @unstarted_warning_ms :timer.minutes(1)

  # How long the log can go unread when the announcements stop arriving - a listener whose
  # connection died, or a pooler that drops them. It bounds nothing while they do arrive, since
  # each one is read immediately, and a round over an unchanged log is two cheap reads. Policy,
  # not a derived figure: it trades those reads against how stale a client can get while the
  # announcements are missing.
  @default_poll_interval_ms :timer.seconds(5)

  # How soon a round waiting for a save looks again. A save that rolls back or loses its connection
  # announces nothing, so without a look the limit would wait for the poll. Beside 50 busy
  # writers, whose saves wake the dispatcher too, a node ran about 125 rounds a second at about 1 ms
  # of Postgres CPU time each, some 12% of a core. That's part of why saves cost more than the 5%
  # #1784 allows for the numbers (see benchmarks/sync/README.md). #3144 covers a cheaper and less
  # frequent check, which by a rough calculation still leaves creates over the 5%.
  @default_recheck_interval_ms 10

  # How soon a round looks again while the published limit is unchecked, as right after the server
  # restarted: no number reads as final until a round vouches for it, so a round that couldn't work
  # out the limit or wasn't counted can't leave every number hidden until the poll.
  @default_unchecked_retry_ms 100

  @doc """
  Starts the dispatcher.

  `:handler` is called with the effects of each round, in seq order, the place the round read FROM,
  what has been sent - the highest seq, and the ranges below it not sent - and the seq of the final
  limit the round read under. The place is the final limit before the round, or the start place
  until there is one (see `Hologram.DB.Oplog.place/1`), which is what a frame built from these
  effects may claim a client has reached: a client replaying from there gets this whole batch
  again, and never less, and with it every effect sent above the limit before. An effect above the
  seq or in a range can have committed after the round read, so rows read for the batch can hold
  it; every other one at or below the seq has gone out, or never will. Every effect at or below the
  limit's seq has gone out once the handler has taken the round's, so a client told them holds
  every row numbered at or below it. A round reading none is handed on only when it moved the
  limit, with no effects, so a number above the limit before becomes final even when no row follows
  it. The handler is required, since a dispatcher with nowhere to send what it reads would advance
  its place past effects nobody saw.

  `:cursor` is the place reading starts from, and defaults to a place worked out in a round run as
  this dispatcher STARTS: a node begins with what happens from then on, because what came before is
  what a client's first sync reads from the rows themselves. That place is the start place (see
  `Hologram.Sync.FinalLimit.start_place/0`), below the saves running at the start rather than
  after them, since one of them can run for as long as it likes, or the first final limit when that
  comes first. Until either is found the dispatcher reads nothing, and no session can start (see
  `Hologram.Sync.Session`).

  Begun at the start rather than at the first wake, and the difference is a hole rather than a
  nicety. What wakes the dispatcher is usually the very append a client is waiting for - a limit
  worked out then can stand above that append and pass it by, for good. A client that filled from
  the rows before it and holds a store missing it would go on holding one until some later write to
  the same rows happened to refresh it.

  `:advance` runs one round of the final limit, `Hologram.Sync.FinalLimit.advance/1` unless given.
  Tests give their own, since a save a test's transaction runs never ends.

  `:start_place` works out where a dispatcher with nowhere to read from begins while the limit
  waits, `Hologram.Sync.FinalLimit.start_place/0` unless given. Tests give their own, since the
  test's transaction holds the serial lock.

  `:instance` is the `Hologram.DB.Instance` whose log this dispatcher reads, and whose sessions and
  final limit its handlers reach. The dispatcher runs under it. It is optional, and the dispatcher
  finds its instance as any process does unless given.

  `:notifications` names a `Postgrex.Notifications` process to hear appends on. It is optional
  because the announcements are an optimization over the poll rather than the mechanism: without
  one the dispatcher still reads, just no sooner than `:poll_interval_ms` after a write. That's 5
  seconds unless the option says otherwise, which only tests do.

  `:on_loss` is called when the server may have lost commits this dispatcher read: the digest of the
  sync tokens is no longer the one its place was taken under (see
  `Hologram.DB.Oplog.sync_tokens_digest/0`), or the limit lost the entry it stood on (see
  `Hologram.Sync.FinalLimit.losses/1`) or came out below the place, or, in a new run of the server,
  the log no longer holds the entry of the highest place it published as final, or was about to. It
  runs after the read edge is cleared and the digest changed, and before the dispatcher reads on
  from the next start place or final limit. The serials above what the server kept go to other
  saves, which a session dated past them would pass over, so whoever starts the sessions has them
  stopped here. It is optional, and does nothing unless given.

  `:rotate_sync_tokens_digest` changes the digest of the sync tokens once a loss is found under the
  one read last, `Hologram.DB.Oplog.rotate_sync_tokens_digest/1` unless given. Tests give their own
  to have it fail or to run it in the test's transaction.

  `:read_edge` names a `Hologram.Sync.ReadEdge` process keeping how far the log has been read,
  which is what a dispatcher put there before this one started resumes from - a restart that began
  at the edge as it stands would skip the effects the last one was reading. Beside the edge it keeps
  the highest place this dispatcher has published as final, or is about to, with the server run it
  was last found in the log in, which a dispatcher resuming checks in a new run before it reads. It
  is optional: without one the edge lives in this process alone, and dies with it.

  `:publish` is called with the seq every number at or below which is final, the digest of the
  sync tokens it was worked out under (see `Hologram.DB.Oplog.sync_tokens_digest/0`) and the server
  run the round that worked it out or checked it read (see `Hologram.Sync.FinalLimit.run/1`), each
  time the place moves or the digest or the run is first known, so that queries can tell a final
  number from one a running save may yet be ordered below (see `Hologram.Sync.FinalSeq`). The first
  round counted in a new run publishes the limit again under that run even when it didn't move. A
  round that moves the limit publishes it before the handler is called, so a session joining too
  late to be in the round's list reads it as it joins. A dispatcher resuming publishes its place or
  the limit published before it, whichever is higher, with the digest remembered beside the place
  and the run the place kept as final was last found in the log in, or nil when it names none, so a
  restart in the middle of a round never lowers it. It is called with 0, nil and nil when the
  dispatcher starts with nowhere to resume from and once a loss is found. It is optional, and does
  nothing unless given: only the node's own dispatcher publishes.

  `:published` reads the limit last published on this node, which a dispatcher resuming publishes
  again when it is above its place. It is optional, and reads 0 unless given.

  `:doubts` reads how many times a connection of this node opened in a server run other than the
  published limit's (see `Hologram.Sync.FinalSeq.doubts/0`), which a round reads before its first
  statement. It is optional, and reads 0 unless given.

  `:vouch` is called with the round's run and the count `:doubts` read before it after every
  counted round that read on, which has the published limit stand as checked when it was worked out
  or checked in that run (see `Hologram.Sync.FinalSeq.vouch/2`): a doubt added before the count was
  read came from a connection that read an older run, or none, as the round read the published
  limit's after it. It is optional, and does nothing unless given.

  `:final_checked` answers whether the published limit is checked (see
  `Hologram.Sync.FinalSeq.checked?/0`). While it isn't, no number reads as final, so a round looks
  again `:unchecked_retry_ms` after, 100 ms unless the option says otherwise, rather than waiting
  for the poll. Each look after that waits twice as long as the one before, up to
  `:poll_interval_ms`, and the wait starts over once the limit is checked. It is optional, and
  answers true unless given.

  `:recheck_interval_ms` is how soon a round waiting for a save looks again, 10 ms unless the
  option says otherwise.
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts) do
    {server_opts, init_opts} = Keyword.split(opts, [:name])

    GenServer.start_link(__MODULE__, init_opts, server_opts)
  end

  @doc """
  Tells the dispatcher there may be something new to read.
  """
  @spec wake(GenServer.server()) :: :ok
  def wake(dispatcher) do
    send(dispatcher, :wake)

    :ok
  end

  @impl GenServer
  def init(opts) do
    if instance = opts[:instance], do: Instance.put_current(instance)

    state = %{
      advance: Keyword.get(opts, :advance, &FinalLimit.advance/1),
      cursor: Keyword.get(opts, :cursor),
      doubts: Keyword.get(opts, :doubts, fn -> 0 end),
      # The highest place published as final, or about to be, with the server run it was last
      # found in the log in, or nil before the first: the one last put in the read edge, or noted
      # without one (see `keep_final/2` and `check_final/1`). Never below the place.
      final_kept: nil,
      handler: Keyword.fetch!(opts, :handler),
      limit: FinalLimit.new(),
      # Named apart from `final_checked?/1`, which asks whether the place kept as final was checked.
      limit_checked: Keyword.get(opts, :final_checked, fn -> true end),
      notifications: Keyword.get(opts, :notifications),
      on_loss: Keyword.get(opts, :on_loss, fn -> :ok end),
      poll_interval_ms: Keyword.get(opts, :poll_interval_ms, @default_poll_interval_ms),
      prepared_since: nil,
      publish: Keyword.get(opts, :publish, fn _seq, _sync_tokens_digest, _run -> :ok end),
      published: Keyword.get(opts, :published, fn -> 0 end),
      # The seq last published, which nothing short of a loss publishes below.
      published_seq: 0,
      # The server run last published with the seq.
      published_run: nil,
      # The digest of the sync tokens last published with the seq.
      published_sync_tokens_digest: nil,
      # The digest of the sync tokens the place was taken under, read from the first round's run
      # when the place isn't resumed (see `Hologram.DB.Oplog.sync_tokens_digest/0`).
      sync_tokens_digest: nil,
      # The digest of the sync tokens a loss was found under while changing it failed, which every
      # round tries again before it reads anything (see `recover_from_loss/2`).
      pending_rotation: nil,
      read_edge: Keyword.get(opts, :read_edge),
      recheck_interval_ms: Keyword.get(opts, :recheck_interval_ms, @default_recheck_interval_ms),
      recheck_scheduled: false,
      rotate_sync_tokens_digest:
        Keyword.get(opts, :rotate_sync_tokens_digest, &Oplog.rotate_sync_tokens_digest/1),
      # The highest seq sent, at or above the place, and the seqs between them not sent, as
      # `{first, last}` ranges in order (see `Hologram.DB.Oplog.read_unsent/2`).
      sent_through: nil,
      start_place: Keyword.get(opts, :start_place, &FinalLimit.start_place/0),
      unchecked_retry_ms: Keyword.get(opts, :unchecked_retry_ms, @default_unchecked_retry_ms),
      # How long the next look waits while the published limit is unchecked, or nil when it's
      # `:unchecked_retry_ms` (see `schedule_recheck/1`).
      unchecked_retry_next_ms: nil,
      unsent: [],
      vouch: Keyword.get(opts, :vouch, fn _run, _doubts -> :ok end),
      # When rounds began finding nowhere to start from, or :warned once that was said.
      unstarted_since: nil
    }

    {:ok, state, {:continue, :start_listening}}
  end

  @impl GenServer
  def handle_continue(:start_listening, state) do
    if state.notifications, do: listen_for_appends(state.notifications)

    schedule_poll(state.poll_interval_ms)

    # Here rather than in init/1, so that the supervisor starting this dispatcher waits on nothing
    # but the process being spawned. Nothing can be read before it: a continue runs ahead of every
    # message, including the poll just scheduled - so the round run here notes where the log stood
    # at the start, and no append can slip in below it in the meantime.
    {cursor, sync_tokens_digest} =
      if state.cursor, do: {state.cursor, nil}, else: remembered(state.read_edge)

    # A place resumed was final when it was put, and stays final unless a loss is found, which
    # publishes 0. So does a limit a round published before it put the place and then crashed: a
    # loss clears the edge before it publishes 0, so no loss was found since a place resumed was
    # put. Nothing to resume from leaves no number final until the first round's start place or
    # limit. A restore that kept the digest of the sync tokens can have lost what was published all
    # the same: the first counted round of the new run finds that out from the highest place kept
    # as final, before it reads anything (see `check_final/1`).
    resumed =
      publish_resumed(%{
        state
        | cursor: cursor,
          final_kept: resumed_final(state, cursor),
          sync_tokens_digest: sync_tokens_digest
      })

    {:noreply, resume(resumed)}
  end

  @impl GenServer
  def handle_info(:wake, state) do
    {:noreply, wake_up(state)}
  end

  def handle_info({:notification, _connection, _ref, _channel, _payload}, state) do
    {:noreply, wake_up(state)}
  end

  def handle_info(:poll, state) do
    schedule_poll(state.poll_interval_ms)

    {:noreply, wake_up(state)}
  end

  def handle_info(:recheck, state) do
    {:noreply, wake_up(%{state | recheck_scheduled: false})}
  end

  defp advance_limit(state) do
    limit = state.advance.(state.limit)

    advanced =
      state
      |> Map.put(:limit, limit)
      |> check_loss(state.limit)
      |> watch_prepared(FinalLimit.holders(limit))

    {:ok, advanced}
  rescue
    # A hot standby can't read the unlogged table of the sync token renewed on write loss, and a
    # restore has the system tables dropped for a while. Neither moves the log, so the limit stays
    # where it was and the next round tries again.
    error in [DBConnection.ConnectionError, MatchError, Postgrex.Error] ->
      Logger.debug("Hologram: the final limit wasn't worked out: " <> Exception.message(error))

      {:error, state}
  end

  # The server may have lost commits this dispatcher read when the run names another digest of the
  # sync tokens than the place's: a crash, a promoted standby or a restored dump changed it, or
  # another node found a loss and rotated it. That holds across a restart, which resumes with the
  # digest it read under. The digest already changed, so nothing rotates it. Under the same digest,
  # the server lost commits when the limit lost the entry it stood on, or came out below the place
  # read up to, and the digest is rotated here. In a new run of the server, it lost commits when
  # the log no longer holds the entry of the place kept as final (see `check_final/1`).
  #
  # Pruning has to keep the entry the limit stands on, the entry a dispatcher started from until its
  # first limit comes (no limit picked it), the entry of the place kept as final, which after a
  # resume can stand above the place with no limit on it, and the log's newest entry, or a limit
  # losing its entry, coming out below the place or a final no longer held would read as a loss and
  # send every client everything.
  defp check_loss(state, before) do
    run_sync_tokens_digest = run_sync_tokens_digest(state.limit)
    sync_tokens_digest = state.sync_tokens_digest || run_sync_tokens_digest

    cond do
      run_sync_tokens_digest && sync_tokens_digest != run_sync_tokens_digest ->
        recover_from_loss(state, nil)

      FinalLimit.losses(state.limit) > FinalLimit.losses(before) ->
        recover_from_loss(state, sync_tokens_digest)

      below?(FinalLimit.place(state.limit), state.cursor) ->
        recover_from_loss(state, sync_tokens_digest)

      true ->
        check_final(%{state | sync_tokens_digest: sync_tokens_digest})
    end
  end

  # The log can lose commits only across a restart of the server, so the place kept as final is
  # checked in the first counted round of every new run, before anything is read in it, the way
  # `Hologram.Sync.FinalLimit` checks the entry its limit stands on. This one covers what that one
  # can't: a limit published above the place by a dispatcher that died before putting the place,
  # and a place no limit stands on, as one resumed or started at a start place has. A restore that
  # kept the digest of the sync tokens leaves no other sign, since a log restored short of the place
  # can pass it again before the first round. For a backup of a stopped database, holding the
  # highest entry means holding the ones below it. The place before the log's first entry, which an
  # empty log keeps, is always held: `Hologram.DB.Oplog.place/1` gives it for no entry.
  #
  # Still held, the place is kept under the round's run, so later rounds and resumes look no more.
  # Read in another run than the round's, as when the server restarted between the two reads, it is
  # left unchecked, and the round reads nothing (see `dispatch/1`): the next round looks again.
  defp check_final(%{final_kept: {place, kept_run}} = state) do
    run = FinalLimit.run(state.limit)

    if FinalLimit.counted?(state.limit) and kept_run != run,
      do: check_final_in(state, place, run),
      else: state
  end

  defp check_final(state), do: state

  defp check_final_in(state, {seq, _transaction_id, _at} = place, run) do
    case Oplog.entry_at(seq) do
      {entry, ^run} ->
        if Oplog.place(entry) == place,
          do: put_final(state, {place, run}),
          else: recover_from_loss(state, state.sync_tokens_digest)

      {_entry, _other_run} ->
        state
    end
  end

  defp below?({seq, _transaction_id, _at}, {cursor_seq, _cursor_transaction_id, _cursor_at}),
    do: seq < cursor_seq

  defp below?(_place, _cursor), do: false

  defp dispatch(%{pending_rotation: sync_tokens_digest} = state)
       when is_binary(sync_tokens_digest) do
    finish_recovery(state)
  end

  # A round that couldn't work out the limit reads nothing: the database it would read is as likely
  # out of reach. Nor does one that couldn't date the log, which may come from a run that lost what
  # was sent (see `Hologram.Sync.FinalLimit.counted?/1`), and the round after finds out. Nor does
  # one that found a loss and couldn't change the digest of the sync tokens: its sessions are still
  # running, under a place the server may have lost. Nor does one whose place kept as final isn't
  # checked in its run yet (see `check_final/1`).
  #
  # The doubt count is read before the round's first statement, so a round that reads on vouches
  # only for the doubts added before it (see `vouch/2`).
  defp dispatch(state) do
    doubts = state.doubts.()

    case advance_limit(state) do
      {:ok, advanced} ->
        if advanced.pending_rotation == nil and FinalLimit.counted?(advanced.limit) and
             final_checked?(advanced) do
          advanced
          |> read_to(FinalLimit.place(advanced.limit))
          |> vouch(doubts)
          |> watch_unstarted()
          |> schedule_recheck()
        else
          schedule_recheck(advanced)
        end

      {:error, state} ->
        schedule_recheck(state)
    end
  end

  # Every announcement and every nudge asks the same question, so the ones already waiting are
  # answered by the round about to run. The poll is left where it is: dropping it would stop the
  # timer that keeps asking.
  defp drain_wakes do
    receive do
      :wake -> drain_wakes()
      {:notification, _connection, _ref, _channel, _payload} -> drain_wakes()
    after
      0 -> :ok
    end
  end

  defp final_checked?(%{final_kept: {_place, run}, limit: limit}),
    do: run == FinalLimit.run(limit)

  defp final_checked?(_state), do: true

  # The digest of the sync tokens changes before the sessions are stopped, since their clients come
  # straight back and must find it changed. Failing to change it stops nothing and resets nothing:
  # the edge stays cleared, and every round tries to change it again before anything else, since the
  # round that found the loss may not find it again - saves passing the place hide a limit that came
  # out below it. The dispatcher then begins again from nothing, as one with nowhere to resume from
  # does, so the next edge is put with the digest read in the round that works it out, and wakes
  # itself to run that round.
  defp finish_recovery(%{pending_rotation: nil} = state) do
    send(self(), :wake)
    state.on_loss.()
    if state.read_edge, do: ReadEdge.recovered(state.read_edge)

    %{
      state
      | cursor: nil,
        final_kept: nil,
        limit: FinalLimit.new(),
        sent_through: nil,
        sync_tokens_digest: nil,
        unsent: []
    }
  end

  defp finish_recovery(state) do
    state.rotate_sync_tokens_digest.(state.pending_rotation)

    finish_recovery(%{state | pending_rotation: nil})
  rescue
    error in [DBConnection.ConnectionError, MatchError, Postgrex.Error] ->
      Logger.debug(
        "Hologram: the digest of the sync tokens wasn't changed: " <> Exception.message(error)
      )

      state
  end

  # Put before the edge, and before a limit above the place kept is published, so the read edge
  # never holds an edge above it, nor this node a published limit above it. With the round's run:
  # only a counted round moves the place, so the place was read in that run. A place not above the
  # one kept puts nothing, so a round that doesn't raise the limit makes no call.
  defp keep_final(
         %{final_kept: {{kept_seq, _transaction_id, _at}, _run}} = state,
         {seq, _place_transaction_id, _place_at}
       )
       when seq <= kept_seq,
       do: state

  defp keep_final(state, place), do: put_final(state, {place, FinalLimit.run(state.limit)})

  # Two answers, both of them yes: the channel is registered either way, and `:eventually` only
  # means the connection has not opened yet - the server is told as soon as it does. Refusing to
  # accept that answer would make a database still coming up fail the process that is waiting for
  # it, which is the whole reason the connection is allowed to open late.
  defp listen_for_appends(notifications) do
    case Postgrex.Notifications.listen(notifications, Oplog.channel()) do
      {:ok, _ref} -> :ok
      {:eventually, _ref} -> :ok
    end
  end

  defp max_place(
         {seq, _transaction_id, _at} = place,
         {other_seq, _other_transaction_id, _other_at}
       )
       when seq >= other_seq,
       do: place

  defp max_place(_place, other_place), do: other_place

  # Kept where this process dying cannot take it, as well as in the process itself: the state of
  # one that crashed is gone, and its replacement resuming at the edge would leave every session on
  # this node holding a place past effects none of them was sent.
  defp move_to(state, place) do
    kept = keep_final(state, place)

    if kept.read_edge, do: ReadEdge.put(kept.read_edge, {place, kept.sync_tokens_digest})

    {seq, _transaction_id, _at} = place

    %{publish_above(kept, seq) | cursor: place}
  end

  # The seqs sent are taken out of the ranges not sent, and the ones skipped above the highest sent
  # before go in. Every save at or below the limit has ended, so a seq there not sent never will be.
  defp note_sent(state, seqs, sent_through, limit_seq) do
    {filled, above} = Enum.split_with(seqs, &(&1 <= sent_through))

    unsent =
      state.unsent
      |> punch(filled)
      |> Kernel.++(skipped(sent_through, above))
      |> Enum.flat_map(fn
        {_first, last} when last <= limit_seq -> []
        {first, last} -> [{max(first, limit_seq + 1), last}]
      end)

    %{state | sent_through: Enum.max([sent_through, limit_seq | above]), unsent: unsent}
  end

  # Both in order, so one walk takes every seq out of the ranges.
  defp punch(ranges, []), do: ranges

  defp punch([], _seqs), do: []

  defp punch([{first, _last} | _ranges] = ranges, [seq | seqs]) when seq < first,
    do: punch(ranges, seqs)

  defp punch([{_first, last} = range | ranges], [seq | _seqs] = seqs) when seq > last,
    do: [range | punch(ranges, seqs)]

  defp punch([{first, last} | ranges], [seq | seqs]) do
    left = if seq > first, do: [{first, seq - 1}], else: []
    right = if seq < last, do: [{seq + 1, last}], else: []

    left ++ punch(right ++ ranges, seqs)
  end

  # A dispatcher with nowhere to resume from begins at the start place, without waiting for the
  # limit, which the saves running as it started hold back.
  defp read_to(%{cursor: nil} = state, nil), do: start_at(state)

  # Or at the first limit, when that comes before a start place could be worked out.
  defp read_to(%{cursor: nil} = state, limit_place), do: move_to(state, limit_place)

  # Without a limit yet, as one resumed or started at a start place has until the saves its first
  # round saw end, the effects above the place go out and the place stays.
  defp read_to(state, nil), do: read_to(state, state.cursor)

  # The limit is a fact about the database once it is worked out, so it is published before the
  # sessions are listed: one registering after the list reads it as it joins, and one that read
  # before it is in the list (see `Hologram.Sync.Session`). Published before the round is read, so
  # a round skipped below keeps it noted.
  defp read_to(
         %{cursor: {cursor_seq, _transaction_id, _at}} = state,
         {limit_seq, _limit_tx, _limit_at} = limit_place
       ) do
    final_seq = max(limit_seq, cursor_seq)

    state
    |> keep_final(max_place(state.cursor, limit_place))
    |> publish_above(final_seq)
    |> hand_on(limit_place, final_seq)
  end

  defp hand_on(
         %{cursor: {cursor_seq, _transaction_id, _at} = cursor} = state,
         limit_place,
         final_seq
       ) do
    {limit_seq, _limit_tx, _limit_at} = limit_place
    sent_through = max(state.sent_through || cursor_seq, cursor_seq)

    effects = Oplog.read_unsent(sent_through, state.unsent)
    noted = note_sent(state, Enum.map(effects, & &1.seq), sent_through, limit_seq)

    # The place moves only once the handler has taken them: a round that crashes halfway, or is
    # skipped while the data model is held, reads the same effects again, which routing must
    # tolerate, rather than passing them silently.
    if effects != [] or final_seq > cursor_seq do
      state.handler.(effects, cursor, {noted.sent_through, noted.unsent}, final_seq)
    end

    move_to(noted, max_place(cursor, limit_place))
  rescue
    # A data model under a hold can't be routed against until it is released (see
    # Hologram.Entity.Model.hold/0). The round is skipped rather than crashed, which would restart
    # this process on every round for as long as the hold stands.
    Hologram.StaleDataModelError -> state
  end

  # The edge is cleared first, so a session joining from here on finds none and stops (see
  # `Hologram.Sync.Session`), and the sessions stopped are every one that may have read it.
  #
  # The recovery is noted with the edge cleared, and only finishing it takes the note away: one this
  # process dies in the middle of is finished by the dispatcher replacing it (see `resume/1`).
  defp recover_from_loss(state, rotated_sync_tokens_digest) do
    if state.read_edge, do: ReadEdge.lose(state.read_edge, rotated_sync_tokens_digest)

    # Whatever was read may be lost, so no number reads as final until a new limit is worked out.
    cleared = publish_none(state)

    finish_recovery(%{cleared | pending_rotation: rotated_sync_tokens_digest})
  end

  # A dispatcher that died recovering from a loss left the edge cleared and the rest owed: the
  # digest of the sync tokens may still need to change, and the sessions still run under places the
  # server may have lost. Nothing is read until that is done, as in the process that found the loss.
  defp resume(%{cursor: nil, read_edge: read_edge} = state) when read_edge != nil do
    case ReadEdge.recovery(read_edge) do
      {:recovering, sync_tokens_digest} ->
        finish_recovery(%{state | pending_rotation: sync_tokens_digest})

      nil ->
        dispatch(state)
    end
  end

  defp resume(state), do: dispatch(state)

  defp publish(state, seq, sync_tokens_digest, run) do
    state.publish.(seq, sync_tokens_digest, run)

    %{
      state
      | published_run: run,
        published_seq: seq,
        published_sync_tokens_digest: sync_tokens_digest
    }
  end

  # A seq at or below the one last published is final already, so only a higher one is published: a
  # round without a limit yet, as one resumed or started at a start place has, keeps its place,
  # which can be below the limit published before it. The first publish under a digest goes out
  # even when the seq isn't higher, as for an empty log, whose limit is 0, so that the digest goes
  # out. So does the first under a run, so that the round's vouch finds the published limit under
  # the run it read (see `vouch/2`). Called only in counted rounds, so the place was read in the
  # round's run.
  defp publish_above(state, seq) do
    run = FinalLimit.run(state.limit)

    if seq <= state.published_seq and
         state.published_sync_tokens_digest == state.sync_tokens_digest and
         state.published_run == run,
       do: state,
       else: publish(state, max(seq, state.published_seq), state.sync_tokens_digest, run)
  end

  defp publish_none(state), do: publish(state, 0, nil, nil)

  # The place's seq is final: the place is the limit, or a cursor above it every save at or below
  # which was read. So is the limit published before it, which a dispatcher that crashed after
  # publishing it and before putting its place leaves above the place - unless a restore lost it,
  # which the first counted round of the new run finds from the place kept as final, at or above
  # that limit (see `check_final/1`). A final kept above the limit published stays unpublished: the
  # dispatcher before died before publishing it, and nothing has checked it since.
  #
  # Published under the run the final kept was last found in the log in, which every final
  # published before it was checked in, or under none when it names none. Under the digest and the
  # run the cell published before names too, the cell and whatever vouched for it stay.
  defp publish_resumed(%{cursor: nil} = state), do: publish_none(state)

  defp publish_resumed(%{cursor: {seq, _transaction_id, _at}, final_kept: {_place, run}} = state) do
    publish(state, max(seq, state.published.()), state.sync_tokens_digest, run)
  end

  defp put_final(state, final) do
    if state.read_edge, do: ReadEdge.put_final(state.read_edge, final)

    %{state | final_kept: final}
  end

  defp remembered(nil), do: {nil, nil}

  defp remembered(read_edge), do: ReadEdge.get(read_edge) || {nil, nil}

  # A final kept counts only beside an edge, and at or above it: a dispatcher killed between its
  # first final put and its first edge put leaves a final with no edge. Without one, the place
  # itself is the highest final, and no run is named as having read it. A `:cursor` given leaves
  # the read edge's final aside, as it does the edge. With no place, the first one kept overwrites
  # whatever the read edge holds.
  defp resumed_final(_state, nil), do: nil

  defp resumed_final(
         %{cursor: nil, read_edge: read_edge},
         {cursor_seq, _transaction_id, _at} = cursor
       )
       when read_edge != nil do
    case ReadEdge.final(read_edge) do
      {{seq, _final_transaction_id, _final_at}, _run} = final when seq >= cursor_seq -> final
      _none_or_below -> {cursor, nil}
    end
  end

  defp resumed_final(_state, cursor), do: {cursor, nil}

  defp run_sync_tokens_digest(limit) do
    case FinalLimit.run(limit) do
      nil -> nil
      run -> Oplog.run_sync_tokens_digest(run)
    end
  end

  defp schedule_poll(interval_ms) do
    Process.send_after(self(), :poll, interval_ms)
  end

  # One look at a time: a round run meanwhile, by a wake or the poll, leaves the one scheduled be.
  #
  # While the published limit is unchecked, each look waits twice as long as the one before, up to
  # the poll interval: a database that stays up while no round is counted, like a hot standby,
  # would otherwise take a round every few milliseconds for as long as it lasts. The wait starts
  # over once the limit is checked.
  defp schedule_recheck(%{recheck_scheduled: false} = state) do
    cond do
      FinalLimit.waiting?(state.limit) ->
        schedule_recheck_in(state, state.recheck_interval_ms)

      not state.limit_checked.() ->
        retry_ms = state.unchecked_retry_next_ms || state.unchecked_retry_ms
        next_ms = min(retry_ms * 2, max(state.poll_interval_ms, state.unchecked_retry_ms))

        schedule_recheck_in(%{state | unchecked_retry_next_ms: next_ms}, retry_ms)

      true ->
        %{state | unchecked_retry_next_ms: nil}
    end
  end

  # A look already scheduled stays the only one, but a limit checked meanwhile still starts the wait
  # over, so a doubt added before that look comes waits the first delay again.
  defp schedule_recheck(state) do
    if state.limit_checked.(), do: %{state | unchecked_retry_next_ms: nil}, else: state
  end

  defp schedule_recheck_in(state, interval_ms) do
    Process.send_after(self(), :recheck, interval_ms)

    %{state | recheck_scheduled: true}
  end

  # Called with a round counted, so the start place is read in the run the limit was, under the
  # digest of the sync tokens that round read. Nothing is handed on: every session reads the edge,
  # and fills or reads its gap, after the committed entries above the place were read, so it holds
  # every effect those name as sent - the fill reads the rows, and the gap read takes every
  # committed entry above the client's place. What commits later goes out as on a running node,
  # through the highest seq sent and the seqs below it not sent.
  #
  # The waiting rounds that would release a limit below the place are dropped, as that limit would
  # read as a loss. Every one left stands on an entry at or above the place.
  defp start_at(state) do
    case start_from(state) do
      {:ok, {seq, _transaction_id, _at} = place, {sent_through, unsent}} ->
        move_to(
          %{
            state
            | limit: FinalLimit.drop_below(state.limit, seq),
              sent_through: sent_through,
              unsent: unsent
          },
          place
        )

      :none ->
        state
    end
  end

  # A start place that can't be read is passed over as a round that can't work out the limit is:
  # the next round tries again.
  defp start_from(state) do
    run = FinalLimit.run(state.limit)

    case state.start_place.() do
      {{seq, _transaction_id, _at} = place, ^run} -> {:ok, place, Oplog.committed_after(seq)}
      _none_or_other_run -> :none
    end
  rescue
    error in [DBConnection.ConnectionError, MatchError, Postgrex.Error] ->
      Logger.debug("Hologram: the start place wasn't worked out: " <> Exception.message(error))

      :none
  end

  defp skipped(_previous, []), do: []

  defp skipped(previous, [seq | seqs]) when seq == previous + 1, do: skipped(seq, seqs)

  defp skipped(previous, [seq | seqs]), do: [{previous + 1, seq - 1} | skipped(seq, seqs)]

  # A round that read on read the published limit's run when the limit was worked out or checked in
  # its own, so a doubt added before the count was read, ahead of the round's first statement, came
  # from a connection that read an older run, or none, and no longer stands.
  defp vouch(state, doubts) do
    run = FinalLimit.run(state.limit)

    state.vouch.(run, doubts)

    state
  end

  defp wake_up(state) do
    # Draining first is what makes the drain safe: the round after it notes the serials handed out
    # by then, so the wakes dropped here asked for nothing this round, or the rounds it waits on,
    # will not do. A wake arriving after the read stays in the mailbox and gets its own round,
    # which is the save that committed while this one was working.
    drain_wakes()

    dispatch(state)
  end

  # A prepared transaction names itself in pg_locks by a virtual transaction id starting with -1/,
  # since no session runs it any more. Warned of once per stretch it holds the limit back.
  defp watch_prepared(state, holders) do
    prepared? = Enum.any?(holders, &String.starts_with?(&1, "-1/"))
    now = System.monotonic_time(:millisecond)

    case {prepared?, state.prepared_since} do
      {false, _since} ->
        %{state | prepared_since: nil}

      {true, nil} ->
        %{state | prepared_since: now}

      {true, :warned} ->
        state

      {true, since} when now - since >= @prepared_warning_ms ->
        Logger.warning(
          "Hologram: a prepared transaction holding the serial lock has held back sync for " <>
            "over a minute. Commit it or roll it back (see pg_prepared_xacts)."
        )

        %{state | prepared_since: :warned}

      {true, _since} ->
        state
    end
  end

  # A counted round that leaves the dispatcher with nowhere to start from leaves every session on
  # the node waiting. Warned of once per stretch, naming the saves the first limit waits for. With
  # none, the start place is what holds it back.
  defp watch_unstarted(%{cursor: nil} = state) do
    now = System.monotonic_time(:millisecond)

    case state.unstarted_since do
      nil ->
        %{state | unstarted_since: now}

      :warned ->
        state

      since when now - since >= @unstarted_warning_ms ->
        state.limit
        |> FinalLimit.holders()
        |> Enum.sort()
        |> warn_unstarted()

        %{state | unstarted_since: :warned}

      _since ->
        state
    end
  end

  defp watch_unstarted(state), do: %{state | unstarted_since: nil}

  defp warn_unstarted([]) do
    Logger.warning(
      "Hologram: sync on this node hasn't started for over a minute: the start place read keeps " <>
        "failing or naming another server run. See the debug log."
    )
  end

  defp warn_unstarted(holders) do
    Logger.warning(
      "Hologram: sync on this node hasn't started for over a minute, waiting for these saves " <>
        "to end: #{Enum.join(holders, ", ")}. See pg_locks and pg_stat_activity."
    )
  end
end
