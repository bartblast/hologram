defmodule Hologram.Realtime.SubscriptionRegistry do
  @moduledoc false

  use GenServer

  require Logger

  alias Hologram.Realtime
  alias Hologram.Realtime.Handshake

  # One client round trip on a slow connection: the span between a boot-time command
  # reaching the server and the handshake it raced completing.
  @client_round_trip_ms 3_000

  # `Hologram.Realtime.SSE` redeems the handshake *before* it attaches, and that redemption
  # blocks for up to this long. A window at or below it can be consumed entirely by the
  # redeem wait, leaving no chance for the attach to land. Summing it in makes that floor
  # structural instead of something to remember.
  @redeem_wait_ms Handshake.server_wait_ms()

  # Headroom for server-side queueing. After a deploy, tabs reconnect in a herd, handshake
  # requests queue, and `redeem/2` grows likelier to burn its full wait - precisely when
  # first connects are most numerous.
  @server_queueing_ms 1_500

  # Summed rather than picked as one figure, so each term above carries its own reason.
  # Defined after its components because it depends on them.
  #
  # Only one situation truly needs this window: a tab's first connect, where a command
  # issued during page boot reaches the server before the handshake has attached. That
  # stream goes on to connect *successfully*, so nothing errors, the client's reconnect
  # backoff never runs, and no retry replays the receipt. Undershooting there leaves the
  # subscription unapplied until something unrelated breaks the stream or the user reloads,
  # which for a short-lived tab may be never.
  #
  # Do NOT size this against the client's reconnect cadence (`MAX_RECONNECT_DELAY` and its
  # backoff in sse.mjs). When a stream genuinely errors the client *is* retrying, and the
  # receipt signed on the timeout path replays at the next handshake and attaches the
  # binding anyway. Waiting long enough to catch that retry only withholds the command's
  # response while a working recovery is already under way.
  @attach_wait_ms @client_round_trip_ms + @redeem_wait_ms + @server_queueing_ms

  # A single routed ask can be published before the connection has attached anywhere -
  # into an announce topic nobody subscribes to yet - and a lost publish is never
  # retried by PubSub. So a parked caller repeats the ask on this cadence until it is
  # released or times out. Policy: fast enough that an attach at any point inside the
  # window is heard within half a second, bounded to ~10 cheap publishes worst case.
  @republish_interval_ms 500

  @table_name :hologram_subscriptions

  @typedoc """
  The part of an entry that goes to the node its tab moved to (see `hand_over/3`).
  """
  @type handed_over :: %{
          optional(:asked_at) => integer,
          bindings: %{{any, String.t()} => term | nil},
          replaced_at: integer | nil,
          session_id: term | nil,
          since: %{{any, String.t()} => integer},
          switch_number: integer | nil,
          user_id: term | nil,
          user_since: integer,
          withheld: %{{any, String.t()} => integer}
        }

  @typedoc """
  Bindings with their times, each key with the user who authorized it, or `nil`, the time the
  binding was last made, and the time since when no stream may have heard a kick of that user, or
  `nil` when one hears them. The times are system times in milliseconds.
  """
  @type timed_bindings :: %{{any, String.t()} => {term | nil, integer, integer | nil}}

  @doc """
  Applies `adds` and `drops` deltas to the registry's bindings for
  `instance_id`. Called after a same-page `command/3` returns, to fold the
  command's subscription changes into the live binding set without
  disturbing bindings the command didn't touch.

  Idempotent:

    * Re-adding an already-present key is a no-op for the caller: the existing
      binding's `authorizing_user_id` is not retagged and the key isn't among the
      returned adds. Only the time the binding was made can change (see
      `apply_deltas/6`). A withheld binding (see
      `attach_connection/8`) and an unheard one (see `register_connection/2`)
      are the exception: an add for it counts as new, so it takes the new
      `authorizing_user_id`, is withheld no more and is among the returned adds.
      So does an add by a user for an anonymous binding, which that user takes over
      when the entry's user is that one (see `apply_deltas/6` for a command's).

    * Dropping a missing key is a no-op.

  Returns `{add_keys, drop_keys}` of the actually-applied deltas, after
  idempotence filtering, so the framework knows which adds need fresh
  receipts signed and which drops to acknowledge to the client.

  Emits zero-crossing `{:sub, channel}` / `{:unsub, channel}` messages to
  the entry's `sse_pid`: a channel sees `:sub` only when it gains its first
  cid-binding, and `:unsub` only when it loses its last. Adding or dropping
  cids for an already-bound channel is silent.

  Each added binding is tagged with `authorizing_user_id` (the authenticated
  user_id at handler time, or `nil` for anonymous). The per-binding tag lets
  later identity changes selectively drop bindings whose authorization no
  longer holds.

  When no entry exists at call time the caller is parked rather than answered.
  A lookup miss has three causes with different correct responses: the
  connection is attaching right now (a command issued during page boot races the
  SSE handshake), it is live on another node of the cluster, or it is genuinely
  gone (the connection died and was garbage-collected by the registry's `:DOWN`
  handler). Answering immediately assumes the last and silently discards the
  deltas in the other two.

  So a parked caller is released by whichever of these resolves first:

    * `attach_connection/8`, which applies the deltas against the entry it has
      just created and replies with the real result. Ordering is therefore
      correct by construction: the attach establishes the handshake baseline and
      the parked deltas fold in on top of it, rather than the two racing.
      Callers parked for the same instance are released in the order they were
      issued.

    * The node that holds the connection, which is asked over the instance's
      announce topic, applies the deltas against its own registry and answers.
      The ask is repeated on a short cadence while the caller stays parked,
      since the first one can fire before the connection has attached anywhere -
      into an announce topic with no subscriber yet. Repeats are harmless:
      applying the same deltas again changes no binding, at most the time one
      counts as made at (see `apply_deltas/6`), and a second answer finds no
      waiter carrying its ref.

  If no connection attaches within `attach_wait_ms/0`, no entry is created and
  no zero-crossing messages are emitted, and the input `adds` and `drops` are
  returned unchanged so the framework can still sign receipts and ship a
  coherent response to the client. Receipts signed on that path stay valid and
  reattach their bindings at the client's next handshake, and the unapplied
  deltas are logged as a warning so the case is visible rather than silent.

  This form is ungated: it applies whatever page the entry's bindings belong to,
  which is right for changes made outside any command. A command's changes go
  through `apply_deltas/6`.
  """
  @spec apply_deltas(String.t(), [{any, String.t()}], [{any, String.t()}], term | nil) ::
          {[{any, String.t()}], [{any, String.t()}]}
  def apply_deltas(instance_id, adds, drops, authorizing_user_id) do
    apply_deltas(instance_id, adds, drops, authorizing_user_id, nil)
  end

  @doc """
  Applies a command's `adds` and `drops` the way `apply_deltas/4` does, unless
  the tab's page moved on after the command started.

  `started_at` is the system time in milliseconds at which the command request
  came in. When `replace_bindings/6` swapped in another page's binding set after
  that (the entry's `replaced_at` is later than `started_at`), the command's
  changes are for the page the tab left, so they are refused: nothing is
  written, no zero-crossing messages are emitted, a warning is logged and
  `:stale` is returned. A tie applies. `nil` applies ungated.

  A caller parked because no entry exists is gated when a connection attaches, by
  the `replaced_at` of the entry that attach creates: none for a fresh one, so the
  changes apply, or the one handed over from another node. The ask routed to the
  node holding the connection carries `started_at`, and that node gates it.

  `add_times` has the system time in milliseconds each added binding counts as made at (see
  `Hologram.Realtime.Tombstone.binding_times/2`). A key without one is made now. The routed
  ask doesn't carry them: the node holding the connection works out its own.

  An add for a key that is bound already, and neither withheld nor unheard, makes the
  subscription again as of its time in `add_times`, unless the binding's time is later. So a
  removal the stream missed before that says nothing about it, the command's own included. Nor
  does one that somebody else made while the command ran, so that one isn't found when the
  stream missed it. A repeated ask moves the time again. With `started_at` as `nil`, or with no
  time given for the key, the binding keeps its time.

  A user's add for an anonymous binding takes it over: it counts as new, so the binding is that
  user's from then on, made at its time in `add_times`, and ends with the login. That's only when the
  entry's user is that one, or when the command started at or after the time the entry's user became
  known, whoever that is. The second is a command that logs the user in or switches to them, whose
  changes are applied before the stream hears of the new user. A late command of a user who logged
  out or was replaced started before that time, so it leaves the binding as it is. With `started_at`
  as `nil` only the entry's user counts. An add by nobody takes no user's binding over, except an
  unheard or a withheld one.
  """
  @spec apply_deltas(
          String.t(),
          [{any, String.t()}],
          [{any, String.t()}],
          term | nil,
          integer | nil,
          %{{any, String.t()} => integer}
        ) ::
          {[{any, String.t()}], [{any, String.t()}]} | :stale
  def apply_deltas(
        instance_id,
        adds,
        drops,
        authorizing_user_id,
        started_at,
        add_times \\ %{}
      ) do
    message =
      {:apply_deltas, instance_id, adds, drops, authorizing_user_id, started_at, add_times}

    # The server bounds this call on its own: a parked caller is released either by
    # attach_connection/8 or by its own timer, so every path replies. A client-side
    # timeout would be a second bound that has to track whatever wait `start_link/1`
    # was given, and would cut the caller off early whenever the two drift.
    # `GenServer.call/3` monitors the server regardless, so a dead registry still
    # exits the caller immediately rather than hanging it.
    GenServer.call(__MODULE__, message, :infinity)
  end

  @doc """
  Attaches a fresh SSE connection to `instance_id`. The handshake endpoint
  owns all signature / identity / tombstone verification ahead of this
  call - `attach_connection/8` itself trusts the supplied bindings.

  `validated_bindings` is a list of `{{channel, cid}, authorizing_user_id}`
  pairs (map-compatible). The function monitors `sse_pid` so the entry is
  cleaned up when the connection dies, and returns the deduped list of
  channels in the resulting binding set so the caller can subscribe the SSE
  process to PubSub topics, or `:stale` when it refuses the connection.

  `handed_over` is what `hand_over/3` gave of the tab's entry on another node, or
  `nil`. It is treated as a prior entry, except that its stream isn't told to close,
  since it ends on its own. An entry on this node wins over it. The caller puts the
  time it asked for the entry in it, as `asked_at`, in system time milliseconds.

  Four paths:

    * **No prior entry** (initial attach, or reconnect after the prior entry
      was garbage-collected): create a fresh entry whose `bindings` field
      equals exactly the supplied `validated_bindings`.

    * **Prior entry of the same session and user** (newest-attach-wins): demonitor the prior
      `sse_pid`, send it `{:close, :superseded}` for graceful shutdown, and
      swap the entry to the new pid + monitor. The prior canonical binding
      set (including each binding's `authorizing_user_id`) is preserved so
      PubSub subs don't churn through zero-crossings during the swap; the
      new client's `validated_bindings` is intentionally ignored in this
      path because the live registry's state is the source of truth.

    * **Prior entry of the same session but another user**, when the session's
      user changed without the prior connection hearing of it, or the new connection
      is the one that hasn't: supersede the prior `sse_pid` the same way and keep the
      prior bindings, with those of the other user withheld (see below). The
      `validated_bindings` are added to them, unless the prior entry's last switch is
      newer than `switch_number`, since they then belong to a page the tab left. The
      time of that switch carries over, and so does the higher of the two numbers.

    * **Prior entry of another session**: supersede the prior `sse_pid` with
      `{:close, {:superseded, handed_over}}`, which holds what its own entry held,
      and create an entry with the supplied `validated_bindings` and `switch_number`. The prior bindings were granted to the other session, so
      they don't carry over. The time of the prior entry's last switch does, so
      that a command which started before it is still refused. When that switch is
      newer than `switch_number`, the `validated_bindings` belong to a page the tab
      left, and those of its current page aren't known here. The connection is then
      refused with `:stale`, and the prior entry and its `sse_pid` stay as they are.
      The client then does another handshake, with the receipts it holds by then.

  Within one session, the bindings authorized by a user other than `user_id` are withheld:
  they stay in the entry, but no broadcast is delivered on them (see `deliverable_bindings_of/1`).
  Either stream can be the outdated one. The prior one can have missed a logout, and
  then those bindings must not deliver to the new one. Or the new one was made before
  a login whose command already added bindings to the entry, and then they have to
  deliver once it learns of that user (see `update_identity/4`), so they can't be
  dropped here.

  Each withheld binding is kept with the system time in milliseconds it went silent:
  the time of this attach, or `asked_at` for one handed over. One the prior entry
  already withheld keeps that time, and one that was unheard there (see
  `register_connection/2`) went silent when it was made. A binding of `user_id` that was
  withheld delivers again, and any kept one can have missed a removal, so the caller drops the
  removed ones first (see `drop_revoked/2`): this process doesn't look at tombstones.

  `checked_at` is the system time in milliseconds at which the handshake began to check the
  receipts behind the `validated_bindings`, or `nil` for now. They count as made then, as a
  removal before it was judged by the handshake. One that the prior entry of the session has
  for the same owner keeps the time from there when that is later. One that takes its key over
  from another owner doesn't. The bindings kept from a prior entry keep their times, so with
  one of the same session and user `checked_at` isn't used. The time the entry's user became
  known carries over from such an entry too. Otherwise it's `checked_at`.

  `switch_number` is the latest number the client gave to a request that switches
  its subscriptions, or `nil` when it gave none. An entry with no prior one, or with
  one of another session, records it, so that after a reconnect `replace_bindings/6`
  still refuses the switch of a page the tab left before the stream dropped. When it's
  `nil`, the number of the other session's entry stays. An entry attached onto a prior
  one of the same session and user keeps the prior number and takes the given one only
  when the prior has none.

  The entry starts with no recorded grants, also when attached onto a prior one:
  the grant ids are about what one stream sent, and this stream sent nothing yet.
  """
  @spec attach_connection(
          String.t(),
          term | nil,
          term | nil,
          pid,
          [{{any, String.t()}, term | nil}],
          integer | nil,
          handed_over | nil,
          integer | nil
        ) :: [any] | :stale
  def attach_connection(
        instance_id,
        session_id,
        user_id,
        sse_pid,
        validated_bindings,
        switch_number \\ nil,
        handed_over \\ nil,
        checked_at \\ nil
      ) do
    message =
      {:attach_connection, instance_id, session_id, user_id, sse_pid, validated_bindings,
       switch_number, handed_over, checked_at}

    GenServer.call(__MODULE__, message)
  end

  @doc """
  Returns how long `apply_deltas/4` waits for a connection to attach before
  giving up and returning its deltas unapplied. A parked caller is released as
  soon as one attaches, so the full window is only ever paid when none arrives.
  """
  @spec attach_wait_ms() :: pos_integer
  def attach_wait_ms, do: @attach_wait_ms

  @doc """
  Returns the `bindings` map (`%{ {channel, cid} => authorizing_user_id | nil }`)
  for the given `instance_id`, or `nil` if no entry exists. Withheld bindings are
  included (see `deliverable_bindings_of/1`). Reads ETS directly to bypass the
  registry's GenServer mailbox.
  """
  @spec bindings_of(String.t()) :: %{{any, String.t()} => term | nil} | nil
  def bindings_of(instance_id) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, entry}] -> entry.bindings
      [] -> nil
    end
  end

  @doc """
  Returns the bindings of the entry for `instance_id` that broadcasts are delivered
  on: all but the withheld ones (see `attach_connection/8`). Empty when no entry
  exists. Reads ETS directly to bypass the registry's GenServer mailbox.
  """
  @spec deliverable_bindings_of(String.t()) :: %{{any, String.t()} => term | nil}
  def deliverable_bindings_of(instance_id) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, entry}] -> Map.drop(entry.bindings, Map.keys(withheld_of(entry)))
      [] -> %{}
    end
  end

  @doc """
  Returns `{add_keys, drop_keys}` between the subscription keys a page declares
  and the ones the client claims to hold: keys only the page declares, and keys
  only the client holds.

  Pure set arithmetic over the two given lists. Neither the registry's own
  bindings nor any process state takes part, so the answer is the same on any
  node.
  """
  @spec diff_sub_keys([{any, String.t()}], [{any, String.t()}]) ::
          {[{any, String.t()}], [{any, String.t()}]}
  def diff_sub_keys(new_sub_keys, client_claimed_sub_keys) do
    new_keys_set = MapSet.new(new_sub_keys)
    client_keys_set = MapSet.new(client_claimed_sub_keys)

    add_keys =
      new_keys_set
      |> MapSet.difference(client_keys_set)
      |> MapSet.to_list()

    drop_keys =
      client_keys_set
      |> MapSet.difference(new_keys_set)
      |> MapSet.to_list()

    {add_keys, drop_keys}
  end

  @doc """
  Drops every binding from the entry for `instance_id` whose
  `authorizing_user_id` is non-nil and does not equal `new_user_id`.
  Anonymous-authorized bindings (`authorizing_user_id == nil`) stay live -
  the elevation rule means they apply equally to any subsequent identity.

  Returns `{dropped_keys, zero_crossing_channels}`:

    * `dropped_keys` is the list of `{channel, cid}` pairs that were removed.

    * `zero_crossing_channels` is the list of channels whose last cid-binding
      was dropped (i.e., the channel is no longer present in the resulting
      binding set). Channels that still have surviving cid-bindings under
      anonymous or matching-user authorization are not included.

  When no entry exists for `instance_id`, or `sse_pid` isn't the connection that owns
  it, nothing is dropped and `{[], []}` is returned (see `update_identity/4`).
  """
  @spec drop_for_identity_change(String.t(), pid, term | nil) ::
          {[{any, String.t()}], [any]}
  def drop_for_identity_change(instance_id, sse_pid, new_user_id) do
    GenServer.call(__MODULE__, {:drop_for_identity_change, instance_id, sse_pid, new_user_id})
  end

  @doc """
  Drops the given `keys` from the entry's `bindings` for `instance_id`.

  Returns `{actually_dropped, zero_crossing_channels}`:

    * `actually_dropped` is the subset of `keys` that were present in the
      bindings before the call.

    * `zero_crossing_channels` is the list of channels whose last cid-binding
      was dropped.

  Unlike `apply_deltas/4`, this function does *not* emit `{:unsub, channel}`
  self-messages to the SSE process - the caller drives synchronous PubSub
  unsubscribe based on the returned `zero_crossing_channels` to control
  ordering against downstream notifications.

  When no entry exists for `instance_id`, returns `{[], []}`.
  """
  @spec drop_keys(String.t(), [{any, String.t()}]) ::
          {[{any, String.t()}], [any]}
  def drop_keys(instance_id, keys) do
    GenServer.call(__MODULE__, {:drop_keys, instance_id, keys})
  end

  @doc """
  Drops the given bindings from the entry for `instance_id` and returns their keys. For
  the ones revoked with no stream acting on it (see `attach_connection/8` and
  `update_identity/4`), also because the message of the removal was lost.

  They are given the way `timed_bindings_of/1`, `watched_bindings_of/1` or
  `withheld_bindings_of/1` returned them. A key bound anew since then has another time, so
  it stays.

  Emits the zero-crossing `{:unsub, channel}` messages to the entry's `sse_pid`, which
  may not be the caller.
  """
  @spec drop_revoked(String.t(), timed_bindings) :: [{any, String.t()}]
  def drop_revoked(instance_id, revoked) do
    GenServer.call(__MODULE__, {:drop_revoked, instance_id, revoked})
  end

  @doc """
  Returns the name of the ETS table that backs the registry.
  """
  @spec ets_table_name() :: atom
  def ets_table_name, do: @table_name

  @doc """
  Binds `sub_key` for a subscription granted from outside any handler, tagged with
  `authorizing_user_id`, and records `grant_id` as the last grant of that key.

  `grant_id` is the id of the event that carries the grant's receipt to the client.
  The ids rise in the order the stream sends the events, so `replace_bindings/6` can
  tell a grant the client had heard of from one it hadn't.

  The binding is added the way `apply_deltas/4` does it: a key that is bound already
  isn't retagged, unless it's one that `apply_deltas/4` takes as new, like an anonymous one
  granted to the entry's user. `{:sub, channel}` is sent only for the channel's first
  cid-binding. The grant id is recorded for a key that is bound already too.

  `granted_at` is the system time in milliseconds the binding counts as made at (see
  `Hologram.Realtime.Tombstone.binding_times/2`), or `nil` for now. A key that is bound already
  takes it too, so that a removal from before the grant doesn't count against it. When its own
  time is later it keeps that, except for a binding of another owner than `authorizing_user_id`
  that the grant makes anew for that one: a withheld, an unheard or an anonymous one.

  `sse_pid` is the stream that sends the receipt. When it isn't the entry's own, the
  key is bound but the grant id isn't recorded, since a superseded stream still handles
  messages until it reads its `{:close, :superseded}`, and its receipt never replaces one
  the tab holds. An anonymous binding stays anonymous then, to match that receipt. Nothing is written when no entry exists. Unlike `apply_deltas/4` this doesn't wait
  for one to attach, since the caller is the stream itself.
  """
  @spec grant_binding(
          String.t(),
          {any, String.t()},
          term | nil,
          integer,
          pid,
          integer | nil
        ) :: :ok
  def grant_binding(
        instance_id,
        sub_key,
        authorizing_user_id,
        grant_id,
        sse_pid,
        granted_at \\ nil
      ) do
    GenServer.call(
      __MODULE__,
      {:grant_binding, instance_id, sub_key, authorizing_user_id, grant_id, sse_pid, granted_at}
    )
  end

  @doc """
  Removes the entry for `instance_id` and returns what of it goes to the node where
  the tab's new stream attaches (see `attach_connection/8`), or `nil`, with nothing
  removed, when no entry exists, `sse_pid` isn't the connection that owns it, or the entry is
  of a session other than `session_id`, the new stream's (see `same_session?/2`).

  All the bindings are returned, along with the times they were made, the times the withheld
  ones went silent and the time the entry's user became known (see `register_connection/2`).
  The attach works out for its own user which of them stay withheld.
  """
  @spec hand_over(String.t(), pid, term | nil) :: handed_over | nil
  def hand_over(instance_id, sse_pid, session_id) do
    GenServer.call(__MODULE__, {:hand_over, instance_id, sse_pid, session_id})
  end

  @doc """
  Returns `{session_id, user_id}` for the given `instance_id`, or `nil` if no
  entry exists. Reads ETS directly to bypass the registry's GenServer mailbox.
  """
  @spec identity_of(String.t()) :: {term | nil, term | nil} | nil
  def identity_of(instance_id) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, entry}] -> {entry.session_id, entry.user_id}
      [] -> nil
    end
  end

  @doc """
  Whether the entry for `instance_id` belongs to a connection other than `sse_pid` and to
  a session other than `session_id`. Reads ETS directly to bypass the registry's GenServer
  mailbox.
  """
  @spec of_another_session?(String.t(), pid, term | nil) :: boolean
  def of_another_session?(instance_id, sse_pid, session_id) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, entry}] ->
        entry.sse_pid != sse_pid and not same_session?(entry, session_id)

      [] ->
        false
    end
  end

  @doc """
  Returns the keys of the `bindings` authorized by a user other than `user_id`.
  Anonymous bindings are nobody's, so they're never among them.
  """
  @spec other_users_keys(%{{any, String.t()} => term | nil}, term | nil) :: [{any, String.t()}]
  def other_users_keys(bindings, user_id) do
    for {key, authorizing_user_id} <- bindings,
        authorizing_user_id != nil and authorizing_user_id != user_id,
        do: key
  end

  @doc """
  Registers an SSE connection for the given `instance_id` by inserting an entry
  into the ETS table. The registry monitors `sse_pid` so the entry can be
  cleaned up when the pid goes down.

  Inserted entry shape per `instance_id`:

      %{
        bindings:   %{ {channel, cid} => authorizing_user_id | nil },
        session_id: term | nil,
        since:      %{ {channel, cid} => integer },
        sse_pid:    pid,
        sse_ref:    reference,
        user_id:    term | nil,
        user_since: integer
      }

  `bindings` is initialized to `%{}` and populated later via `transition/4` /
  `apply_deltas/4`. `session_id` and `user_id` are initialized to `nil` and
  populated later via the identity-update helpers.

  `since` has the system time in milliseconds each binding was last made, from which a removal
  counts against it, and `user_since` the one at which the entry's user became known.

  Four more keys are absent here. `attach_connection/8` and `replace_bindings/6` set
  `replaced_at`, the system time in milliseconds of the last replacement, and
  `switch_number`, the number of the last numbered one. Either can be `nil`.

  `grants`, a map of the bound keys granted by `grant_binding/6` to the id of their last
  grant, is set by `attach_connection/8` and by every function that writes bindings to
  the entry later.

  `withheld`, a map of the keys of the withheld bindings to the system
  time in milliseconds each went silent, is set by `attach_connection/8` and by every
  change of the bindings or the identity.

  The other bindings authorized by a user who isn't the entry's are the unheard ones. They
  deliver, but the stream isn't told when that user is kicked, as it doesn't know of the
  user yet. So they are silent from the time they were made.
  """
  @spec register_connection(String.t(), pid) :: :ok
  def register_connection(instance_id, sse_pid) do
    GenServer.call(__MODULE__, {:register_connection, instance_id, sse_pid})
  end

  @doc """
  Replaces the binding set for `instance_id` with the bindings derived from
  `new_sub_keys`, each tagged with `authorizing_user_id`.

  A page navigation declares the complete set rather than a delta, so unlike
  `apply_deltas/4` every declared key is retagged - including keys that were bound
  already. None of the declared ones is withheld afterwards.

  Every declared key counts as made anew too, at its time in `declared_times`, a system time in
  milliseconds (see `Hologram.Realtime.Tombstone.binding_times/2`), or now without one. A
  key with a given time that is bound for the same user already keeps its own when that is
  later. An undeclared key that stays keeps its time.

  `last_grant_id` is the id of the last grant the client had heard of when it sent the
  request behind the replacement. A key granted by `grant_binding/6` with a higher id
  is one the client couldn't take into account, so it stays bound, with the tag it
  has, even when `new_sub_keys` doesn't list it. A grant with an equal or lower id
  belongs to the page the tab left. `nil` keeps no undeclared key.

  Such an undeclared key is kept only when its tag is `nil` or `authorizing_user_id`,
  the rule `drop_for_identity_change/3` follows. Otherwise it's refused and dropped, so
  that a stream which missed an identity change can't carry one user's subscription over
  to a page of another.

  Emits zero-crossing `{:sub, channel}` / `{:unsub, channel}` messages to the
  entry's `sse_pid`: a channel bound on only one side of the replacement is
  announced, one bound on both is silent.

  `switch_number` is the number the client gave to the request behind the
  replacement. The numbers rise in the order the tab moved between pages, while
  the requests can be answered in any order. So a replacement with a number lower
  than the entry's is for a page the tab left, and it's refused: nothing is
  written and no messages are emitted. An equal number applies. `nil` applies
  ungated and leaves the entry's number as it is.

  Returns the keys refused for their tag, for the caller to tell the client about,
  since the client counts them as kept. The list is empty for a refused replacement.
  It's empty too when no entry exists. Nothing is written and no messages are emitted
  then, which is the correct reading of an initial page render - no connection exists
  yet, and the receipts ride the page response into the handshake.
  """
  @spec replace_bindings(
          String.t(),
          [{any, String.t()}],
          term | nil,
          integer | nil,
          integer | nil,
          %{{any, String.t()} => integer}
        ) :: [{any, String.t()}]
  def replace_bindings(
        instance_id,
        new_sub_keys,
        authorizing_user_id,
        switch_number \\ nil,
        last_grant_id \\ nil,
        declared_times \\ %{}
      ) do
    GenServer.call(
      __MODULE__,
      {:replace_bindings, instance_id, new_sub_keys, authorizing_user_id, switch_number,
       last_grant_id, declared_times}
    )
  end

  @doc """
  Whether a connection of the given session may take over the given entry, or what was
  handed over of one: only when the entry is of that session. The one rule for an attach
  onto an entry on this node (see `attach_connection/8`) and for one handed over from
  another node (see `hand_over/3`).
  """
  @spec same_session?(%{:session_id => term | nil, optional(any) => any}, term | nil) :: boolean
  def same_session?(entry, session_id), do: entry.session_id == session_id

  @doc """
  Starts the subscription registry process.

  ## Options

    * `:attach_wait_ms` - overrides how long `apply_deltas/4` parks a caller
      whose instance has no entry yet. Defaults to `attach_wait_ms/0`.

    * `:republish_interval_ms` - overrides the cadence on which a parked
      caller's routed ask is repeated.
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Returns the number of the last numbered switch the entry for `instance_id` took (see
  `replace_bindings/6`), or `nil` when it took none or no entry exists. Reads ETS
  directly to bypass the registry's GenServer mailbox.
  """
  @spec switch_number_of(String.t()) :: integer | nil
  def switch_number_of(instance_id) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, entry}] -> Map.get(entry, :switch_number)
      [] -> nil
    end
  end

  @doc """
  Returns all the bindings of an entry or of what `hand_over/3` gave with their times (see
  `t:timed_bindings/0`).
  """
  @spec timed_bindings(map) :: timed_bindings
  def timed_bindings(entry) do
    withheld = withheld_of(entry)

    Map.new(entry.bindings, fn {key, owner_id} ->
      made_at = Map.fetch!(entry.since, key)

      silent_from =
        case withheld do
          %{^key => withheld_at} -> withheld_at
          _not_withheld when owner_id != nil and owner_id != entry.user_id -> made_at
          _not_withheld -> nil
        end

      {key, {owner_id, made_at, silent_from}}
    end)
  end

  @doc """
  Returns all the bindings of the entry for `instance_id` with their times (see
  `t:timed_bindings/0`). Empty when no entry exists. Reads ETS directly to bypass the
  registry's GenServer mailbox.
  """
  @spec timed_bindings_of(String.t()) :: timed_bindings
  def timed_bindings_of(instance_id) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, entry}] -> timed_bindings(entry)
      [] -> %{}
    end
  end

  @doc """
  Returns the withheld and the unheard bindings of an entry or of what `hand_over/3` gave
  (see `register_connection/2`) with their times. A kick of a binding's user since it went
  silent may have reached no stream that acts on it.
  """
  @spec unwatched_bindings(map) :: timed_bindings
  def unwatched_bindings(entry) do
    entry
    |> timed_bindings()
    |> Map.filter(fn {_key, {_owner_id, _made_at, silent_from}} -> silent_from != nil end)
  end

  @doc """
  Updates the `session_id` and `user_id` fields of the entry for the given
  `instance_id`. No-op when no entry exists, or when `sse_pid` isn't the connection
  that owns it. A superseded stream can still have an outdated change of user waiting
  ahead of its `{:close, :superseded}`, and the entry is the new stream's by then.

  The withheld bindings that `user_id` authorized are withheld no more. The others
  stay withheld, also when `user_id` is the one the entry already has: a stream that
  attached after a logout it wasn't told of is then told that nobody is logged in.
  The bindings of the user before, which the caller drops next (see
  `drop_for_identity_change/3`), are withheld from now on.
  The bindings of `user_id` aren't unheard any more either (see
  `register_connection/2`). The bindings keep the times they were made. The time the
  entry's user became known is now when `user_id` is another user than before.

  The caller first drops the ones whose removal the stream missed, also since it didn't know of
  the user yet (see `drop_revoked/2`).
  """
  @spec update_identity(String.t(), pid, term | nil, term | nil) :: :ok
  def update_identity(instance_id, sse_pid, session_id, user_id) do
    GenServer.call(__MODULE__, {:update_identity, instance_id, sse_pid, session_id, user_id})
  end

  @doc """
  Returns the time at which `user_id` became known as the user of an entry or of what
  `hand_over/3` gave, or `nil` when its user is another one. A system time in milliseconds.
  """
  @spec user_since(map, term | nil) :: integer | nil
  def user_since(entry, user_id) do
    if entry.user_id == user_id, do: entry.user_since
  end

  @doc """
  Returns the time at which `user_id` became known as the user of the entry for
  `instance_id` (see `user_since/2`), or `nil` when no entry exists. Reads ETS directly to
  bypass the registry's GenServer mailbox.
  """
  @spec user_since_of(String.t(), term | nil) :: integer | nil
  def user_since_of(instance_id, user_id) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, entry}] -> user_since(entry, user_id)
      [] -> nil
    end
  end

  @doc """
  Returns the bindings of the entry for `instance_id` without the withheld and the unheard
  ones (see `unwatched_bindings/1`), with their times (see `t:timed_bindings/0`). All from one
  read, so that a stream attaching meanwhile can't make one of them count as watched. Empty
  when no entry exists. Reads ETS directly to bypass the registry's GenServer mailbox.
  """
  @spec watched_bindings_of(String.t()) :: timed_bindings
  def watched_bindings_of(instance_id) do
    instance_id
    |> timed_bindings_of()
    |> Map.filter(fn {_key, {_owner_id, _made_at, silent_from}} -> silent_from == nil end)
  end

  @doc """
  Returns the withheld bindings of the entry for `instance_id` with their times (see
  `t:timed_bindings/0`). Empty when no entry exists. Reads ETS directly to bypass the
  registry's GenServer mailbox.
  """
  @spec withheld_bindings_of(String.t()) :: timed_bindings
  def withheld_bindings_of(instance_id) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, entry}] ->
        withheld_keys =
          entry
          |> withheld_of()
          |> Map.keys()

        entry
        |> timed_bindings()
        |> Map.take(withheld_keys)

      [] ->
        %{}
    end
  end

  @impl GenServer
  def init(opts) do
    :ets.new(@table_name, [:set, :public, :named_table, read_concurrency: true])

    attach_wait_ms = Keyword.get(opts, :attach_wait_ms, @attach_wait_ms)
    republish_interval_ms = Keyword.get(opts, :republish_interval_ms, @republish_interval_ms)

    # `refs` maps each monitor reference to its instance_id, so a :DOWN can find
    # the entry to delete. `waiters` holds callers parked because their instance
    # has no entry yet, keyed by instance_id.
    {:ok,
     %{
       attach_wait_ms: attach_wait_ms,
       refs: %{},
       republish_interval_ms: republish_interval_ms,
       waiters: %{}
     }}
  end

  @impl GenServer
  def handle_call(
        {:apply_deltas, instance_id, adds, drops, authorizing_user_id, started_at, add_times},
        from,
        state
      ) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, entry}] ->
        reply =
          apply_gated_deltas(
            instance_id,
            entry,
            adds,
            drops,
            authorizing_user_id,
            started_at,
            add_times
          )

        {:reply, reply, state}

      # The connection may be attaching right now, live on another node, or gone. Park
      # the caller and ask the cluster in the same breath - whichever resolves first
      # releases it.
      [] ->
        {new_state, waiter_ref} =
          park_caller(
            state,
            instance_id,
            from,
            adds,
            drops,
            authorizing_user_id,
            started_at,
            add_times
          )

        publish_remote_request(
          instance_id,
          adds,
          drops,
          authorizing_user_id,
          started_at,
          waiter_ref
        )

        {:noreply, new_state}
    end
  end

  @impl GenServer
  def handle_call(
        {:attach_connection, instance_id, session_id, _user_id, _sse_pid, _validated_bindings,
         given_switch_number, _handed_over, _checked_at} = message,
        _from,
        state
      ) do
    if stale_attach?(instance_id, session_id, given_switch_number) do
      {:reply, :stale, state}
    else
      attach(message, state)
    end
  end

  @impl GenServer
  def handle_call({:drop_for_identity_change, instance_id, sse_pid, new_user_id}, _from, state) do
    reply =
      case :ets.lookup(@table_name, instance_id) do
        [{^instance_id, %{sse_pid: ^sse_pid} = entry}] ->
          prior_bindings = entry.bindings

          dropped_keys = other_users_keys(prior_bindings, new_user_id)
          new_bindings = Map.drop(prior_bindings, dropped_keys)

          new_entry =
            put_bindings(entry, new_bindings, withheld_after_learning(entry, new_user_id))

          :ets.insert(@table_name, {instance_id, new_entry})

          prior_channels = channels_of(prior_bindings)
          new_channels = channels_of(new_bindings)

          {dropped_keys, unsub_channels(prior_channels, new_channels)}

        _no_entry_or_not_owned ->
          {[], []}
      end

    {:reply, reply, state}
  end

  @impl GenServer
  def handle_call({:drop_keys, instance_id, keys}, _from, state) do
    reply =
      case :ets.lookup(@table_name, instance_id) do
        [{^instance_id, entry}] ->
          prior_bindings = entry.bindings

          actually_dropped = Enum.filter(keys, &Map.has_key?(prior_bindings, &1))
          new_bindings = Map.drop(prior_bindings, actually_dropped)

          new_entry = put_bindings(entry, new_bindings, withheld_of(entry))
          :ets.insert(@table_name, {instance_id, new_entry})

          prior_channels = channels_of(prior_bindings)
          new_channels = channels_of(new_bindings)

          {actually_dropped, unsub_channels(prior_channels, new_channels)}

        [] ->
          {[], []}
      end

    {:reply, reply, state}
  end

  @impl GenServer
  def handle_call({:drop_revoked, instance_id, revoked}, _from, state) do
    reply =
      case :ets.lookup(@table_name, instance_id) do
        [{^instance_id, entry}] ->
          current = timed_bindings(entry)

          dropped_keys =
            for {key, owner_and_times} <- revoked, current[key] == owner_and_times, do: key

          new_bindings = Map.drop(entry.bindings, dropped_keys)
          new_entry = put_bindings(entry, new_bindings, withheld_of(entry))

          :ets.insert(@table_name, {instance_id, new_entry})

          emit_zero_crossings(
            entry.sse_pid,
            channels_of(entry.bindings),
            channels_of(new_bindings)
          )

          dropped_keys

        [] ->
          []
      end

    {:reply, reply, state}
  end

  @impl GenServer
  def handle_call(
        {:grant_binding, instance_id, sub_key, authorizing_user_id, grant_id, sse_pid,
         given_granted_at},
        _from,
        state
      ) do
    granted_at = given_granted_at || System.system_time(:millisecond)

    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, %{sse_pid: ^sse_pid} = entry}] ->
        new_grants =
          entry
          |> grants_of()
          |> Map.put(sub_key, grant_id)

        granted_entry = Map.put(entry, :grants, new_grants)
        apply_grant_to_entry(instance_id, granted_entry, sub_key, authorizing_user_id, granted_at)

      # The client holds a receipt for a binding there is, and doesn't replace it with one from a
      # superseded stream. So nobody's binding stays nobody's here, like its receipt.
      [{^instance_id, %{bindings: %{^sub_key => nil}} = entry}] ->
        apply_grant_to_entry(instance_id, entry, sub_key, nil, granted_at)

      [{^instance_id, entry}] ->
        apply_grant_to_entry(instance_id, entry, sub_key, authorizing_user_id, granted_at)

      [] ->
        :noop
    end

    {:reply, :ok, state}
  end

  @impl GenServer
  def handle_call({:hand_over, instance_id, sse_pid, session_id}, _from, state) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, %{sse_pid: ^sse_pid, sse_ref: sse_ref} = entry}] ->
        if same_session?(entry, session_id) do
          Process.demonitor(sse_ref, [:flush])
          :ets.delete(@table_name, instance_id)

          {:reply, handed_over_of(entry), %{state | refs: Map.delete(state.refs, sse_ref)}}
        else
          {:reply, nil, state}
        end

      _no_entry_or_not_owned ->
        {:reply, nil, state}
    end
  end

  @impl GenServer
  def handle_call({:register_connection, instance_id, sse_pid}, _from, state) do
    sse_ref = Process.monitor(sse_pid)

    entry = %{
      bindings: %{},
      session_id: nil,
      since: %{},
      sse_pid: sse_pid,
      sse_ref: sse_ref,
      user_id: nil,
      user_since: System.system_time(:millisecond)
    }

    :ets.insert(@table_name, {instance_id, entry})

    new_refs = Map.put(state.refs, sse_ref, instance_id)

    {:reply, :ok, %{state | refs: new_refs}}
  end

  @impl GenServer
  def handle_call(
        {:replace_bindings, instance_id, new_sub_keys, authorizing_user_id, switch_number,
         last_grant_id, declared_times},
        _from,
        state
      ) do
    refused_keys =
      case :ets.lookup(@table_name, instance_id) do
        [{^instance_id, entry}] ->
          # A refusal isn't logged: the switch is for a page the visitor left, so nothing the
          # page shown asked for is lost.
          if switched_past?(entry, switch_number) do
            []
          else
            replace_entry_bindings(
              instance_id,
              entry,
              new_sub_keys,
              authorizing_user_id,
              switch_number,
              last_grant_id,
              declared_times
            )
          end

        [] ->
          []
      end

    {:reply, refused_keys, state}
  end

  @impl GenServer
  def handle_call({:update_identity, instance_id, sse_pid, session_id, user_id}, _from, state) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, %{sse_pid: ^sse_pid} = entry}] ->
        now = System.system_time(:millisecond)
        user_since = if user_id == entry.user_id, do: entry.user_since, else: now

        withheld =
          entry
          |> silenced_by_change(user_id, now)
          |> Map.merge(withheld_after_learning(entry, user_id))

        new_entry =
          put_bindings(
            %{entry | session_id: session_id, user_id: user_id, user_since: user_since},
            entry.bindings,
            withheld
          )

        :ets.insert(@table_name, {instance_id, new_entry})

      _no_entry_or_not_owned ->
        :noop
    end

    {:reply, :ok, state}
  end

  @impl GenServer
  def handle_info({:apply_deltas_remote_reply, instance_id, slot, result}, state) do
    case pop_waiter(state.waiters, instance_id, remote_ask_waiter_ref(slot)) do
      # The waiter is already gone - a local attach drained it, or it timed out - so the
      # holder's answer arrived too late to be anyone's. Nothing to do.
      {nil, _waiters} ->
        {:noreply, state}

      {{from, _ref, _adds, _drops, _user_id, _started_at, _add_times}, new_waiters} ->
        GenServer.reply(from, result)

        {:noreply, %{state | waiters: new_waiters}}
    end
  end

  @impl GenServer
  def handle_info({:apply_deltas_republish, instance_id, waiter_ref}, state) do
    case find_waiter(state.waiters, instance_id, waiter_ref) do
      # Released or timed out in the meantime - the cadence simply stops.
      nil ->
        {:noreply, state}

      {_from, _ref, adds, drops, authorizing_user_id, started_at, _add_times} ->
        publish_remote_request(
          instance_id,
          adds,
          drops,
          authorizing_user_id,
          started_at,
          waiter_ref
        )

        republish_message = {:apply_deltas_republish, instance_id, waiter_ref}
        Process.send_after(self(), republish_message, state.republish_interval_ms)

        {:noreply, state}
    end
  end

  @impl GenServer
  def handle_info({:apply_deltas_timeout, instance_id, timer_ref}, state) do
    case pop_waiter(state.waiters, instance_id, timer_ref) do
      {nil, _waiters} ->
        {:noreply, state}

      {{from, _ref, adds, drops, _user_id, _started_at, _add_times}, new_waiters} ->
        log_unapplied_deltas(instance_id, adds, drops, state.attach_wait_ms)
        GenServer.reply(from, {adds, drops})

        {:noreply, %{state | waiters: new_waiters}}
    end
  end

  @impl GenServer
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.pop(state.refs, ref) do
      {nil, _refs} ->
        {:noreply, state}

      {instance_id, new_refs} ->
        :ets.delete(@table_name, instance_id)
        {:noreply, %{state | refs: new_refs}}
    end
  end

  defp apply_deltas_to_entry(
         instance_id,
         entry,
         adds,
         drops,
         authorizing_user_id,
         started_at,
         add_times
       ) do
    prior_bindings = entry.bindings
    prior_unwatched = unwatched_bindings(entry)

    # An add for a withheld or an unheard binding is a new authorization, so it counts as new. A
    # kick that was missed before it says nothing about it. An add that takes over an anonymous
    # binding is one too.
    actually_added =
      Enum.filter(adds, fn key ->
        cond do
          not is_map_key(prior_bindings, key) ->
            true

          is_map_key(prior_unwatched, key) ->
            not made_since?(entry, key, authorizing_user_id, started_at)

          true ->
            takes_over?(entry, key, authorizing_user_id, started_at)
        end
      end)

    actually_dropped = Enum.filter(drops, &Map.has_key?(prior_bindings, &1))

    # An unheard binding that a repeated ask made keeps its time (see made_since?/4).
    watched_adds = Enum.reject(adds, &is_map_key(prior_unwatched, &1))

    new_bindings =
      prior_bindings
      |> Map.drop(actually_dropped)
      |> Map.merge(Map.new(actually_added, fn key -> {key, authorizing_user_id} end))

    kept_withheld =
      entry
      |> withheld_of()
      |> Map.drop(actually_added)

    new_since =
      entry
      |> renewed_since(watched_adds, started_at, add_times)
      |> Map.drop(actually_added)
      |> Map.merge(Map.take(add_times, actually_added))

    new_entry = put_bindings(entry, new_bindings, kept_withheld, new_since)

    :ets.insert(@table_name, {instance_id, new_entry})

    prior_channels = channels_of(prior_bindings)
    new_channels = channels_of(new_bindings)

    emit_zero_crossings(entry.sse_pid, prior_channels, new_channels)

    {actually_added, actually_dropped}
  end

  defp apply_gated_deltas(
         instance_id,
         entry,
         adds,
         drops,
         authorizing_user_id,
         started_at,
         add_times
       ) do
    if replaced_since?(entry, started_at) do
      log_stale_deltas(instance_id, adds, drops)
      :stale
    else
      apply_deltas_to_entry(
        instance_id,
        entry,
        adds,
        drops,
        authorizing_user_id,
        started_at,
        add_times
      )
    end
  end

  # The time is put in the entry first, for a key that is bound already, which the add leaves alone. A
  # later time there stays, as the binding can have been made since the caller read the clock. The add
  # takes a withheld, an unheard or a taken over one as new, so it's given the later time too, for the
  # same owner.
  defp apply_grant_to_entry(instance_id, entry, sub_key, authorizing_user_id, granted_at) do
    granted_entry = %{
      entry
      | since: Map.update(entry.since, sub_key, granted_at, &max(&1, granted_at))
    }

    add_times = %{sub_key => renewed_time(entry, sub_key, authorizing_user_id, granted_at)}

    apply_deltas_to_entry(
      instance_id,
      granted_entry,
      [sub_key],
      [],
      authorizing_user_id,
      nil,
      add_times
    )
  end

  defp attach(
         {:attach_connection, instance_id, session_id, user_id, sse_pid, validated_bindings,
          given_switch_number, handed_over, given_checked_at},
         state
       ) do
    {local_prior, refs_without_prior} = release_prior(instance_id, state.refs)
    prior = local_prior || handed_over

    {kept_bindings, added_bindings, replaced_at, switch_number} =
      attached_state(prior, session_id, user_id, validated_bindings, given_switch_number)

    bindings = Map.merge(kept_bindings, added_bindings)

    # One that was withheld or unheard before this attach keeps its time, as no stream was told of a
    # kick since then. Any other that was handed over counts from when the new stream asked for it, as
    # the old one may not have acted on a kick it got after the ask.
    prior_unwatched = if prior, do: unwatched_bindings(prior), else: %{}
    now = System.system_time(:millisecond)
    checked_at = given_checked_at || now
    withheld_from = if prior, do: Map.get(prior, :asked_at, now), else: now

    # None with a prior entry of another session, as the handshake only validates the bindings of
    # its own user.
    withheld =
      bindings
      |> other_users_keys(user_id)
      |> Map.new(fn key ->
        case prior_unwatched do
          %{^key => {_owner_id, _made_at, silent_from}} -> {key, silent_from}
          _watched -> {key, withheld_from}
        end
      end)

    sse_ref = Process.monitor(sse_pid)

    entry = %{
      bindings: bindings,
      grants: %{},
      replaced_at: replaced_at,
      session_id: session_id,
      since: attached_since(prior, kept_bindings, added_bindings, checked_at),
      sse_pid: sse_pid,
      sse_ref: sse_ref,
      switch_number: switch_number,
      user_id: user_id,
      user_since: attached_user_since(prior, session_id, user_id, checked_at),
      withheld: withheld
    }

    :ets.insert(@table_name, {instance_id, entry})

    # Sent after the insert, as the prior stream goes on delivering by what the entry holds. Told
    # earlier, it could still deliver on a binding that is about to be withheld.
    if local_prior, do: send(local_prior.sse_pid, close_message(local_prior, session_id))

    validated_channels =
      bindings
      |> channels_of()
      |> MapSet.to_list()

    new_refs = Map.put(refs_without_prior, sse_ref, instance_id)

    # Drained after the insert so the parked deltas fold into the entry this attach
    # just established. Channels they newly bind reach the SSE process as ordinary
    # zero-crossing messages, so they need no place in validated_channels.
    new_waiters = drain_waiters(state.waiters, instance_id)

    {:reply, validated_channels, %{state | refs: new_refs, waiters: new_waiters}}
  end

  # When each binding of a new stream's entry was made. The kept ones carry their times over. The added
  # ones count from the handshake's check of their receipts, unless the prior entry held the same
  # binding, for the same owner, with a later time.
  defp attached_since(prior, kept_bindings, added_bindings, checked_at) do
    # Only of the kept bindings: a handed-over entry can still have the time of one the caller left out
    # as revoked, which says nothing about one made anew with that key.
    kept_since = if prior, do: Map.take(prior.since, Map.keys(kept_bindings)), else: %{}

    Enum.reduce(added_bindings, kept_since, fn {key, owner_id}, acc ->
      case kept_bindings do
        %{^key => ^owner_id} -> Map.update!(acc, key, &max(&1, checked_at))
        _another_owner_or_new -> Map.put(acc, key, checked_at)
      end
    end)
  end

  # What a new stream's entry is made of: the bindings it keeps from the prior one, the validated ones
  # added to them, the time of the prior one's last switch and that switch's number. An entry with no
  # prior one has no replaced_at, so commands parked during page boot drain normally.
  defp attached_state(nil, _session_id, _user_id, validated_bindings, switch_number) do
    {%{}, Map.new(validated_bindings), nil, switch_number}
  end

  defp attached_state(prior, session_id, user_id, validated_bindings, given_switch_number) do
    replaced_at = Map.get(prior, :replaced_at)
    prior_number = Map.get(prior, :switch_number)

    cond do
      # The time of the switch carries over from another session's entry too, so that a command which
      # started on a page the tab left before its session changed is still refused. A given number is
      # at least the prior one here, since an older one is refused before (see stale_attach?/3).
      not same_session?(prior, session_id) ->
        {%{}, Map.new(validated_bindings), replaced_at, given_switch_number || prior_number}

      prior.user_id == user_id ->
        {prior.bindings, %{}, replaced_at, prior_number || given_switch_number}

      switched_past?(prior, given_switch_number) ->
        {prior.bindings, %{}, replaced_at, prior_number}

      true ->
        {
          prior.bindings,
          Map.new(validated_bindings),
          replaced_at,
          given_switch_number || prior_number
        }
    end
  end

  # When the user of a new stream's entry became known.
  defp attached_user_since(nil, _session_id, _user_id, checked_at), do: checked_at

  defp attached_user_since(prior, session_id, user_id, checked_at) do
    if same_session?(prior, session_id) and prior.user_id == user_id,
      do: prior.user_since,
      else: checked_at
  end

  defp channels_of(bindings) do
    MapSet.new(bindings, fn {{channel, _cid}, _user_id} -> channel end)
  end

  # A prior stream of the same session goes on by the new entry. One of another session gets what its
  # own entry held, as it has no part in the new one.
  defp close_message(prior_entry, session_id) do
    if same_session?(prior_entry, session_id) do
      {:close, :superseded}
    else
      {:close, {:superseded, handed_over_of(prior_entry)}}
    end
  end

  defp drain_waiters(waiters, instance_id) do
    {waiter_list, remaining_waiters} = Map.pop(waiters, instance_id, [])

    waiter_list
    |> Enum.reverse()
    # Gated, as the entry the attach just created has a replaced_at when it was handed over
    # from another node.
    |> Enum.each(fn {from, _timer_ref, adds, drops, authorizing_user_id, started_at, add_times} ->
      # Re-read per waiter so each set of deltas folds into the result of the last.
      [{^instance_id, entry}] = :ets.lookup(@table_name, instance_id)

      reply =
        apply_gated_deltas(
          instance_id,
          entry,
          adds,
          drops,
          authorizing_user_id,
          started_at,
          add_times
        )

      GenServer.reply(from, reply)
    end)

    remaining_waiters
  end

  defp emit_zero_crossings(sse_pid, prior_channels, new_channels) do
    new_channels
    |> MapSet.difference(prior_channels)
    |> Enum.each(fn channel -> send(sse_pid, {:sub, channel}) end)

    prior_channels
    |> MapSet.difference(new_channels)
    |> Enum.each(fn channel -> send(sse_pid, {:unsub, channel}) end)
  end

  defp find_waiter(waiters, instance_id, waiter_ref) do
    waiters
    |> Map.get(instance_id, [])
    |> Enum.find(fn {_from, ref, _adds, _drops, _user_id, _started_at, _add_times} ->
      ref == waiter_ref
    end)
  end

  defp handed_over_of(entry) do
    # An entry made by register_connection/2 has neither replaced_at nor a number.
    %{
      bindings: entry.bindings,
      replaced_at: Map.get(entry, :replaced_at),
      session_id: entry.session_id,
      since: entry.since,
      switch_number: Map.get(entry, :switch_number),
      user_id: entry.user_id,
      user_since: entry.user_since,
      withheld: withheld_of(entry)
    }
  end

  # Entries made by register_connection/2 have no grants key.
  defp grants_of(entry), do: Map.get(entry, :grants, %{})

  defp log_unapplied_deltas(instance_id, adds, drops, wait_ms) do
    message = """
    No connection attached for instance #{inspect(instance_id)} within #{wait_ms}ms, \
    so its subscription deltas were not applied \
    (adds: #{inspect(adds)}, drops: #{inspect(drops)}). \
    Receipts already issued for these bindings stay valid and reattach the subscriptions \
    at the client's next handshake.\
    """

    Logger.warning(message)
  end

  defp log_stale_deltas(instance_id, adds, drops) do
    message = """
    A command for instance #{inspect(instance_id)} started before the tab's page moved on, \
    so its subscription deltas were not applied to the next page's bindings \
    (adds: #{inspect(adds)}, drops: #{inspect(drops)}).\
    """

    Logger.warning(message)
  end

  defp newer_grants(_entry, nil), do: %{}

  defp newer_grants(entry, last_grant_id) do
    entry
    |> grants_of()
    |> Map.filter(fn {_key, grant_id} -> grant_id > last_grant_id end)
  end

  defp park_caller(
         state,
         instance_id,
         from,
         adds,
         drops,
         authorizing_user_id,
         started_at,
         add_times
       ) do
    timer_ref = make_ref()
    timeout_message = {:apply_deltas_timeout, instance_id, timer_ref}
    republish_message = {:apply_deltas_republish, instance_id, timer_ref}

    Process.send_after(self(), timeout_message, state.attach_wait_ms)
    Process.send_after(self(), republish_message, state.republish_interval_ms)

    # The timer is left to fire even when the waiter is released early. Its handler
    # matches on timer_ref, finds nothing, and returns - cheaper than tracking a
    # second reference solely to cancel it.
    # started_at is kept for the routed ask, which the holder gates, and for the drain.
    # add_times is kept for the drain only.
    waiter = {from, timer_ref, adds, drops, authorizing_user_id, started_at, add_times}

    # Prepended for O(1) insert. The drain reverses, so deltas parked for the same
    # instance apply in the order they were issued.
    waiters = Map.update(state.waiters, instance_id, [waiter], &[waiter | &1])

    # The ref goes back to the caller so it can be sent to the connection's holder as a
    # correlation id, letting a reply address exactly this waiter.
    {%{state | waiters: waiters}, timer_ref}
  end

  # Removes the waiter carrying `waiter_ref` and returns it alongside the remaining
  # waiters, or `{nil, waiters}` when none carries it. Refs are unique per park, so at
  # most one can match. Shared by the two ways a parked caller is released, which differ
  # only in what they answer with.
  defp pop_waiter(waiters, instance_id, waiter_ref) do
    waiter_list = Map.get(waiters, instance_id, [])

    {matching, remaining} =
      Enum.split_with(waiter_list, fn {_from, ref, _adds, _drops, _user_id, _started_at,
                                       _add_times} ->
        ref == waiter_ref
      end)

    case matching do
      [] ->
        {nil, waiters}

      [waiter] ->
        remaining_waiters =
          case remaining do
            [] -> Map.delete(waiters, instance_id)
            _other -> Map.put(waiters, instance_id, remaining)
          end

        {waiter, remaining_waiters}
    end
  end

  defp publish_remote_request(
         instance_id,
         adds,
         drops,
         authorizing_user_id,
         started_at,
         waiter_ref
       ) do
    topic = Realtime.instance_announce_topic(instance_id)

    # The ask keeps the shape of earlier releases, whose holders match it with no guard and
    # echo the last slot back unchanged, so the slot carries both the waiter's ref and the
    # command's start time. A holder on this release reads the start time and gates the
    # deltas, one on an earlier release applies them ungated, and either reply finds the
    # waiter by the ref in the slot.
    message =
      {:apply_deltas_remote, instance_id, adds, drops, authorizing_user_id, self(),
       {waiter_ref, started_at}}

    Phoenix.PubSub.broadcast(Hologram.PubSub, topic, message)
  end

  # Every change of an entry's bindings goes through here, so that a binding that leaves the entry
  # takes its withheld mark and its grant with it. Otherwise a later binding with the same key would be
  # withheld, or a later switch would keep it.
  #
  # A binding with a time in the given `since` keeps it, any other is taken as made now.
  defp put_bindings(entry, bindings, withheld, since) do
    kept_withheld = Map.take(withheld, Map.keys(bindings))
    now = System.system_time(:millisecond)

    new_since = Map.new(bindings, fn {key, _user_id} -> {key, Map.get(since, key, now)} end)

    new_grants =
      entry
      |> grants_of()
      |> Map.take(Map.keys(bindings))

    Map.merge(entry, %{
      bindings: bindings,
      grants: new_grants,
      since: new_since,
      withheld: kept_withheld
    })
  end

  defp put_bindings(entry, bindings, withheld),
    do: put_bindings(entry, bindings, withheld, entry.since)

  # Whether the binding is an unheard one the given user authorized since the given time, when the
  # command adding it started. An ask from another node is repeated until it's answered, so the add
  # can be one that's already applied. Its binding keeps its time then, or a kick that came between
  # the two asks would be missed.
  defp made_since?(_entry, _key, _user_id, nil), do: false

  defp made_since?(entry, key, user_id, started_at) do
    not is_map_key(withheld_of(entry), key) and entry.bindings[key] == user_id and
      entry.since[key] >= started_at
  end

  # The slot a remote reply echoes back is the {waiter_ref, started_at} pair this node sent.
  # A bare ref is what a node on an earlier release sent, kept so its reply can't crash this
  # process.
  defp remote_ask_waiter_ref({waiter_ref, _started_at}), do: waiter_ref
  defp remote_ask_waiter_ref(waiter_ref), do: waiter_ref

  defp replace_entry_bindings(
         instance_id,
         entry,
         new_sub_keys,
         authorizing_user_id,
         switch_number,
         last_grant_id,
         declared_times
       ) do
    # The grants of declared keys are kept too: the request for the page after this one can
    # have been sent before the client heard of them, and that page may not declare the keys.
    newer_grants = newer_grants(entry, last_grant_id)
    declared_bindings = Map.new(new_sub_keys, fn key -> {key, authorizing_user_id} end)

    {kept_bindings, refused_bindings} =
      entry.bindings
      |> Map.take(Map.keys(newer_grants))
      |> Map.drop(new_sub_keys)
      |> Map.split_with(fn {_key, user_id} ->
        user_id == nil or user_id == authorizing_user_id
      end)

    new_bindings = Map.merge(kept_bindings, declared_bindings)

    # A declared binding is made anew, so it keeps no earlier time. A later one stays, as the
    # same subscription can have been made since the caller read the clock. A binding of an undeclared
    # key is kept, and so is its time.
    kept_keys = Map.keys(kept_bindings)

    kept_withheld =
      entry
      |> withheld_of()
      |> Map.take(kept_keys)

    new_since =
      entry.since
      |> Map.take(kept_keys)
      |> Map.merge(renewed_declared_times(entry, declared_bindings, declared_times))

    # replaced_at is recorded so that a command which started before the swap - on the page
    # the tab left - is refused by apply_deltas/6 rather than landing on this page's set.
    new_entry =
      entry
      |> Map.put(:grants, newer_grants)
      |> put_bindings(new_bindings, kept_withheld, new_since)
      |> Map.put(:replaced_at, System.system_time(:millisecond))
      |> Map.put(:switch_number, switch_number || Map.get(entry, :switch_number))

    :ets.insert(@table_name, {instance_id, new_entry})

    prior_channels = channels_of(entry.bindings)
    new_channels = channels_of(new_bindings)

    emit_zero_crossings(entry.sse_pid, prior_channels, new_channels)

    Map.keys(refused_bindings)
  end

  # The times of the declared bindings that have a given one (see renewed_time/4).
  defp renewed_declared_times(entry, declared_bindings, declared_times) do
    declared_times
    |> Map.take(Map.keys(declared_bindings))
    |> Map.new(fn {key, declared_at} ->
      {key, renewed_time(entry, key, declared_bindings[key], declared_at)}
    end)
  end

  # The times of the entry's bindings, with the added ones that are bound already made again as of
  # their given times. Not as of the command's start: the command can have removed the subscription
  # itself before it made it again, and that removal is later than its start. The price is that a
  # removal somebody else made while the command ran isn't found when the stream missed it. An ask
  # from another node is repeated until it's answered, and each repeat moves the times again. One from
  # a node on an earlier release has no start time and moves none.
  defp renewed_since(entry, _adds, nil, _add_times), do: entry.since

  defp renewed_since(entry, adds, _started_at, add_times) do
    add_times
    |> Map.take(adds)
    |> Map.take(Map.keys(entry.since))
    |> then(&Map.merge(entry.since, &1, fn _key, made_at, added_at -> max(made_at, added_at) end))
  end

  # The given time of a binding made again, or the entry's own time of the same binding, for the same
  # owner, when that is later.
  defp renewed_time(entry, key, owner_id, given_at) do
    case entry.bindings do
      %{^key => ^owner_id} -> max(entry.since[key], given_at)
      _another_owner_or_new -> given_at
    end
  end

  # Strictly later, so a tie applies.
  defp replaced_since?(_entry, nil), do: false

  defp replaced_since?(entry, started_at) do
    case Map.get(entry, :replaced_at) do
      nil -> false
      replaced_at -> replaced_at > started_at
    end
  end

  # Detaches the stream the instance's entry holds, telling it to close, and returns that entry, or nil
  # when there is none, with the refs left without the stream's monitor.
  defp release_prior(instance_id, refs) do
    case :ets.lookup(@table_name, instance_id) do
      [] ->
        {nil, refs}

      [{^instance_id, %{sse_ref: prior_ref} = prior_entry}] ->
        Process.demonitor(prior_ref, [:flush])

        {prior_entry, Map.delete(refs, prior_ref)}
    end
  end

  # The bindings of the entry's user when another one takes that user's place, silent from now on. The
  # stream drops them next, but another stream can attach before it does. It would take them for unheard
  # ones, silent since they were made.
  defp silenced_by_change(%{user_id: user_id}, user_id, _now), do: %{}
  defp silenced_by_change(%{user_id: nil}, _new_user_id, _now), do: %{}

  defp silenced_by_change(entry, _new_user_id, now) do
    for {key, owner_id} <- entry.bindings, owner_id == entry.user_id, into: %{}, do: {key, now}
  end

  # Whether the entry already took a switch with a higher number. Strictly higher, so a tie
  # applies.
  defp switched_past?(_entry, nil), do: false

  defp switched_past?(entry, switch_number) do
    case Map.get(entry, :switch_number) do
      nil -> false
      entry_switch_number -> entry_switch_number > switch_number
    end
  end

  # Whether the connection comes from a handshake made before the last switch of an entry of another
  # session. With the same session the prior bindings are kept instead (see attached_state/5).
  defp stale_attach?(instance_id, session_id, switch_number) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, prior_entry}] ->
        not same_session?(prior_entry, session_id) and switched_past?(prior_entry, switch_number)

      [] ->
        false
    end
  end

  # Whether an add by the given user takes over the entry's binding, one that is nobody's. The entry's
  # user can. So can the user of a command that started since the entry's user became known: it's the
  # one that logs its user in, and the stream hears of that only after the add. A late command of a user
  # who logged out or was replaced started before that. Its takeover would leave the tab with a
  # subscription and a receipt of a user who is gone. The two times can come from two nodes' clocks. An
  # add with no start time goes by the entry's user only.
  defp takes_over?(_entry, _key, nil, _started_at), do: false

  defp takes_over?(entry, key, user_id, started_at) do
    entry.bindings[key] == nil and
      (entry.user_id == user_id or (started_at != nil and started_at >= entry.user_since))
  end

  defp unsub_channels(prior_channels, new_channels) do
    prior_channels
    |> MapSet.difference(new_channels)
    |> Enum.to_list()
  end

  # What stays withheld once the tab's user is known to be the given one: all but the bindings that
  # user authorized. For nobody (nil) that's all of them, as an anonymous binding is never withheld.
  defp withheld_after_learning(entry, user_id) do
    entry
    |> withheld_of()
    |> Map.reject(fn {key, _withheld_at} -> entry.bindings[key] == user_id end)
  end

  # An entry made by register_connection/2 has no withheld key.
  defp withheld_of(entry), do: Map.get(entry, :withheld, %{})
end
