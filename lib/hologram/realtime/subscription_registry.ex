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

  @doc """
  Applies `adds` and `drops` deltas to the registry's bindings for
  `instance_id`. Called after a same-page `command/3` returns, to fold the
  command's subscription changes into the live binding set without
  disturbing bindings the command didn't touch.

  Idempotent:

    * Re-adding an already-present key is a no-op; the existing binding's
      `authorizing_user_id` is not retagged.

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

    * `attach_connection/6`, which applies the deltas against the entry it has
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
      applying the same deltas again is a no-op, and a second answer finds no
      waiter carrying its ref.

  If no connection attaches within `attach_wait_ms/0`, no entry is created and
  no zero-crossing messages are emitted, and the input `adds` and `drops` are
  returned unchanged so the framework can still sign receipts and ship a
  coherent response to the client. Receipts signed on that path stay valid and
  reattach their bindings at the client's next handshake, and the unapplied
  deltas are logged as a warning so the case is visible rather than silent.

  This form is ungated: it applies whatever page the entry's bindings belong to,
  which is right for changes made outside any command. A command's changes go
  through `apply_deltas/5`.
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
  came in. When `replace_bindings/5` swapped in another page's binding set after
  that (the entry's `replaced_at` is later than `started_at`), the command's
  changes are for the page the tab left, so they are refused: nothing is
  written, no zero-crossing messages are emitted, a warning is logged and
  `:stale` is returned. A tie applies. `nil` applies ungated.

  A caller parked because no entry exists is drained ungated, since a fresh
  attach starts with no `replaced_at`. The ask routed to the node holding the
  connection carries `started_at`, and that node gates it.
  """
  @spec apply_deltas(
          String.t(),
          [{any, String.t()}],
          [{any, String.t()}],
          term | nil,
          integer | nil
        ) ::
          {[{any, String.t()}], [{any, String.t()}]} | :stale
  def apply_deltas(instance_id, adds, drops, authorizing_user_id, started_at) do
    message = {:apply_deltas, instance_id, adds, drops, authorizing_user_id, started_at}

    # The server bounds this call on its own: a parked caller is released either by
    # attach_connection/6 or by its own timer, so every path replies. A client-side
    # timeout would be a second bound that has to track whatever wait `start_link/1`
    # was given, and would cut the caller off early whenever the two drift.
    # `GenServer.call/3` monitors the server regardless, so a dead registry still
    # exits the caller immediately rather than hanging it.
    GenServer.call(__MODULE__, message, :infinity)
  end

  @doc """
  Attaches a fresh SSE connection to `instance_id`. The handshake endpoint
  owns all signature / identity / tombstone verification ahead of this
  call - `attach_connection/6` itself trusts the supplied bindings.

  `validated_bindings` is a list of `{{channel, cid}, authorizing_user_id}`
  pairs (map-compatible). The function monitors `sse_pid` so the entry is
  cleaned up when the connection dies, and returns the deduped list of
  channels in the resulting binding set so the caller can subscribe the SSE
  process to PubSub topics, or `:stale` when it refuses the connection.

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
      user changed without the prior connection hearing of it: supersede the prior
      `sse_pid` the same way, but leave out the prior bindings that were granted
      to the other user. The `validated_bindings` are added to the rest, unless the
      prior entry's last switch is newer than `switch_number`, since they then
      belong to a page the tab left. The time of that switch carries over, and so
      does the higher of the two numbers.

    * **Prior entry of another session**: supersede the prior `sse_pid` the
      same way, and create an entry with the supplied `validated_bindings` and
      `switch_number`. The prior bindings were granted to the other session, so
      they don't carry over. The time of the prior entry's last switch does, so
      that a command which started before it is still refused. When that switch is
      newer than `switch_number`, the `validated_bindings` belong to a page the tab
      left, and those of its current page aren't known here. The connection is then
      refused with `:stale`, and the prior entry and its `sse_pid` stay as they are.
      The client then does another handshake, with the receipts it holds by then.

  `switch_number` is the latest number the client gave to a request that switches
  its subscriptions, or `nil` when it gave none. An entry with no prior one, or with
  one of another session, records it, so that after a reconnect `replace_bindings/5`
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
          integer | nil
        ) :: [any] | :stale
  def attach_connection(
        instance_id,
        session_id,
        user_id,
        sse_pid,
        validated_bindings,
        switch_number \\ nil
      ) do
    message =
      {:attach_connection, instance_id, session_id, user_id, sse_pid, validated_bindings,
       switch_number}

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
  for the given `instance_id`, or `nil` if no entry exists. Reads ETS directly
  to bypass the registry's GenServer mailbox.
  """
  @spec bindings_of(String.t()) :: %{{any, String.t()} => term | nil} | nil
  def bindings_of(instance_id) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, entry}] -> entry.bindings
      [] -> nil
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

  When no entry exists for `instance_id`, returns `{[], []}`.
  """
  @spec drop_for_identity_change(String.t(), term | nil) ::
          {[{any, String.t()}], [any]}
  def drop_for_identity_change(instance_id, new_user_id) do
    GenServer.call(__MODULE__, {:drop_for_identity_change, instance_id, new_user_id})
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
  Returns the name of the ETS table that backs the registry.
  """
  @spec ets_table_name() :: atom
  def ets_table_name, do: @table_name

  @doc """
  Binds `sub_key` for a subscription granted from outside any handler, tagged with
  `authorizing_user_id`, and records `grant_id` as the last grant of that key.

  `grant_id` is the id of the event that carries the grant's receipt to the client.
  The ids rise in the order the stream sends the events, so `replace_bindings/5` can
  tell a grant the client had heard of from one it hadn't.

  The binding is added the way `apply_deltas/4` does it: a key that is bound already
  isn't retagged, and `{:sub, channel}` is sent only for the channel's first
  cid-binding. The grant id is recorded for a key that is bound already too.

  `sse_pid` is the stream that sends the receipt. When it isn't the entry's own, the
  key is bound but the grant id isn't recorded, since a superseded stream still handles
  messages until it reads its `{:close, :superseded}`, and its receipt never reaches the
  tab. Nothing is written when no entry exists. Unlike `apply_deltas/4` this doesn't wait
  for one to attach, since the caller is the stream itself.
  """
  @spec grant_binding(String.t(), {any, String.t()}, term | nil, integer, pid) :: :ok
  def grant_binding(instance_id, sub_key, authorizing_user_id, grant_id, sse_pid) do
    GenServer.call(
      __MODULE__,
      {:grant_binding, instance_id, sub_key, authorizing_user_id, grant_id, sse_pid}
    )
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
  Registers an SSE connection for the given `instance_id` by inserting an entry
  into the ETS table. The registry monitors `sse_pid` so the entry can be
  cleaned up when the pid goes down.

  Inserted entry shape per `instance_id`:

      %{
        bindings:   %{ {channel, cid} => authorizing_user_id | nil },
        session_id: term | nil,
        sse_pid:    pid,
        sse_ref:    reference,
        user_id:    term | nil
      }

  `bindings` is initialized to `%{}` and populated later via `transition/4` /
  `apply_deltas/4`. `session_id` and `user_id` are initialized to `nil` and
  populated later via the identity-update helpers.

  Three more keys are absent here. `attach_connection/6` and `replace_bindings/5` set
  `replaced_at`, the system time in milliseconds of the last replacement, and
  `switch_number`, the number of the last numbered one. Either can be `nil`. `grants`,
  a map of the bound keys granted by `grant_binding/5` to the id of their last grant,
  is set by every function that writes bindings to the entry later.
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
  already.

  `last_grant_id` is the id of the last grant the client had heard of when it sent the
  request behind the replacement. A key granted by `grant_binding/5` with a higher id
  is one the client couldn't take into account, so it stays bound, with the tag it
  has, even when `new_sub_keys` doesn't list it. A grant with an equal or lower id
  belongs to the page the tab left. `nil` keeps no undeclared key.

  Such an undeclared key is kept only when its tag is `nil` or `authorizing_user_id`,
  the rule `drop_for_identity_change/2` follows. Otherwise it's refused and dropped, so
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
          integer | nil
        ) :: [{any, String.t()}]
  def replace_bindings(
        instance_id,
        new_sub_keys,
        authorizing_user_id,
        switch_number \\ nil,
        last_grant_id \\ nil
      ) do
    GenServer.call(
      __MODULE__,
      {:replace_bindings, instance_id, new_sub_keys, authorizing_user_id, switch_number,
       last_grant_id}
    )
  end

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
  Updates the `session_id` and `user_id` fields of the entry for the given
  `instance_id`. No-op when no entry exists.
  """
  @spec update_identity(String.t(), term | nil, term | nil) :: :ok
  def update_identity(instance_id, session_id, user_id) do
    GenServer.call(__MODULE__, {:update_identity, instance_id, session_id, user_id})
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
        {:apply_deltas, instance_id, adds, drops, authorizing_user_id, started_at},
        from,
        state
      ) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, entry}] ->
        reply =
          if replaced_since?(entry, started_at) do
            log_stale_deltas(instance_id, adds, drops)
            :stale
          else
            apply_deltas_to_entry(instance_id, entry, adds, drops, authorizing_user_id)
          end

        {:reply, reply, state}

      # The connection may be attaching right now, live on another node, or gone. Park
      # the caller and ask the cluster in the same breath - whichever resolves first
      # releases it.
      [] ->
        {new_state, waiter_ref} =
          park_caller(state, instance_id, from, adds, drops, authorizing_user_id, started_at)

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
         given_switch_number} = message,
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
  def handle_call({:drop_for_identity_change, instance_id, new_user_id}, _from, state) do
    reply =
      case :ets.lookup(@table_name, instance_id) do
        [{^instance_id, entry}] ->
          prior_bindings = entry.bindings

          dropped_keys =
            prior_bindings
            |> Enum.filter(fn {_key, authorizing_user_id} ->
              authorizing_user_id != nil and authorizing_user_id != new_user_id
            end)
            |> Enum.map(fn {key, _user_id} -> key end)

          new_bindings = Map.drop(prior_bindings, dropped_keys)

          :ets.insert(@table_name, {instance_id, put_bindings(entry, new_bindings)})

          prior_channels = channels_of(prior_bindings)
          new_channels = channels_of(new_bindings)

          {dropped_keys, unsub_channels(prior_channels, new_channels)}

        [] ->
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

          :ets.insert(@table_name, {instance_id, put_bindings(entry, new_bindings)})

          prior_channels = channels_of(prior_bindings)
          new_channels = channels_of(new_bindings)

          {actually_dropped, unsub_channels(prior_channels, new_channels)}

        [] ->
          {[], []}
      end

    {:reply, reply, state}
  end

  @impl GenServer
  def handle_call(
        {:grant_binding, instance_id, sub_key, authorizing_user_id, grant_id, sse_pid},
        _from,
        state
      ) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, %{sse_pid: ^sse_pid} = entry}] ->
        new_grants =
          entry
          |> grants_of()
          |> Map.put(sub_key, grant_id)

        granted_entry = Map.put(entry, :grants, new_grants)
        apply_deltas_to_entry(instance_id, granted_entry, [sub_key], [], authorizing_user_id)

      [{^instance_id, entry}] ->
        apply_deltas_to_entry(instance_id, entry, [sub_key], [], authorizing_user_id)

      [] ->
        :noop
    end

    {:reply, :ok, state}
  end

  @impl GenServer
  def handle_call({:register_connection, instance_id, sse_pid}, _from, state) do
    sse_ref = Process.monitor(sse_pid)

    entry = %{
      bindings: %{},
      session_id: nil,
      sse_pid: sse_pid,
      sse_ref: sse_ref,
      user_id: nil
    }

    :ets.insert(@table_name, {instance_id, entry})

    new_refs = Map.put(state.refs, sse_ref, instance_id)

    {:reply, :ok, %{state | refs: new_refs}}
  end

  @impl GenServer
  def handle_call(
        {:replace_bindings, instance_id, new_sub_keys, authorizing_user_id, switch_number,
         last_grant_id},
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
              last_grant_id
            )
          end

        [] ->
          []
      end

    {:reply, refused_keys, state}
  end

  @impl GenServer
  def handle_call({:update_identity, instance_id, session_id, user_id}, _from, state) do
    case :ets.lookup(@table_name, instance_id) do
      [{^instance_id, entry}] ->
        new_entry = %{entry | session_id: session_id, user_id: user_id}
        :ets.insert(@table_name, {instance_id, new_entry})

      [] ->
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

      {{from, _ref, _adds, _drops, _user_id, _started_at}, new_waiters} ->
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

      {_from, _ref, adds, drops, authorizing_user_id, started_at} ->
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

      {{from, _ref, adds, drops, _user_id, _started_at}, new_waiters} ->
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

  defp apply_deltas_to_entry(instance_id, entry, adds, drops, authorizing_user_id) do
    prior_bindings = entry.bindings

    actually_added = Enum.reject(adds, &Map.has_key?(prior_bindings, &1))
    actually_dropped = Enum.filter(drops, &Map.has_key?(prior_bindings, &1))

    new_bindings =
      prior_bindings
      |> Map.drop(actually_dropped)
      |> Map.merge(Map.new(actually_added, fn key -> {key, authorizing_user_id} end))

    :ets.insert(@table_name, {instance_id, put_bindings(entry, new_bindings)})

    prior_channels = channels_of(prior_bindings)
    new_channels = channels_of(new_bindings)

    emit_zero_crossings(entry.sse_pid, prior_channels, new_channels)

    {actually_added, actually_dropped}
  end

  defp attach(
         {:attach_connection, instance_id, session_id, user_id, sse_pid, validated_bindings,
          given_switch_number},
         state
       ) do
    {prior_entry, refs_without_prior} = supersede_prior(instance_id, state.refs)

    {bindings, replaced_at, switch_number} =
      attached_state(prior_entry, session_id, user_id, validated_bindings, given_switch_number)

    sse_ref = Process.monitor(sse_pid)

    entry = %{
      bindings: bindings,
      grants: %{},
      replaced_at: replaced_at,
      session_id: session_id,
      sse_pid: sse_pid,
      sse_ref: sse_ref,
      switch_number: switch_number,
      user_id: user_id
    }

    :ets.insert(@table_name, {instance_id, entry})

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

  # What a new stream's entry takes over from the prior one: its bindings, the time of its
  # last switch and that switch's number. An entry with no prior one has no replaced_at, so
  # commands parked during page boot drain normally.
  defp attached_state(
         %{session_id: session_id, user_id: user_id} = prior_entry,
         session_id,
         user_id,
         _validated_bindings,
         given_switch_number
       ) do
    {
      prior_entry.bindings,
      Map.get(prior_entry, :replaced_at),
      Map.get(prior_entry, :switch_number) || given_switch_number
    }
  end

  defp attached_state(
         %{session_id: session_id} = prior_entry,
         session_id,
         user_id,
         validated_bindings,
         given_switch_number
       ) do
    kept_bindings =
      Map.filter(prior_entry.bindings, fn {_key, authorizing_user_id} ->
        authorizing_user_id in [nil, user_id]
      end)

    replaced_at = Map.get(prior_entry, :replaced_at)

    if switched_past?(prior_entry, given_switch_number) do
      {kept_bindings, replaced_at, prior_entry.switch_number}
    else
      {
        Map.merge(kept_bindings, Map.new(validated_bindings)),
        replaced_at,
        given_switch_number || Map.get(prior_entry, :switch_number)
      }
    end
  end

  defp attached_state(nil, _session_id, _user_id, validated_bindings, switch_number) do
    {Map.new(validated_bindings), nil, switch_number}
  end

  # The time of the switch carries over from another session's entry too, so that a command which
  # started on a page the tab left before its session changed is still refused. A given number is
  # at least the prior one here, since an older one is refused before (see stale_attach?/3).
  defp attached_state(prior_entry, _session_id, _user_id, validated_bindings, switch_number) do
    {
      Map.new(validated_bindings),
      Map.get(prior_entry, :replaced_at),
      switch_number || Map.get(prior_entry, :switch_number)
    }
  end

  defp channels_of(bindings) do
    MapSet.new(bindings, fn {{channel, _cid}, _user_id} -> channel end)
  end

  defp drain_waiters(waiters, instance_id) do
    {waiter_list, remaining_waiters} = Map.pop(waiters, instance_id, [])

    waiter_list
    |> Enum.reverse()
    # Ungated: a waiter exists only while there is no entry, and the fresh entry the
    # attach just created has no replaced_at to compare against.
    |> Enum.each(fn {from, _timer_ref, adds, drops, authorizing_user_id, _started_at} ->
      # Re-read per waiter so each set of deltas folds into the result of the last.
      [{^instance_id, entry}] = :ets.lookup(@table_name, instance_id)
      reply = apply_deltas_to_entry(instance_id, entry, adds, drops, authorizing_user_id)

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
    |> Enum.find(fn {_from, ref, _adds, _drops, _user_id, _started_at} -> ref == waiter_ref end)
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

  defp park_caller(state, instance_id, from, adds, drops, authorizing_user_id, started_at) do
    timer_ref = make_ref()
    timeout_message = {:apply_deltas_timeout, instance_id, timer_ref}
    republish_message = {:apply_deltas_republish, instance_id, timer_ref}

    Process.send_after(self(), timeout_message, state.attach_wait_ms)
    Process.send_after(self(), republish_message, state.republish_interval_ms)

    # The timer is left to fire even when the waiter is released early. Its handler
    # matches on timer_ref, finds nothing, and returns - cheaper than tracking a
    # second reference solely to cancel it.
    # started_at is kept only for the routed ask, which the holder gates.
    waiter = {from, timer_ref, adds, drops, authorizing_user_id, started_at}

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
      Enum.split_with(waiter_list, fn {_from, ref, _adds, _drops, _user_id, _started_at} ->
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

  # Every change of an entry's bindings goes through here, so that a dropped key's grant goes
  # with it. A grant left behind would keep the key across a later switch if a command binds
  # it again.
  defp put_bindings(entry, new_bindings) do
    new_grants =
      entry
      |> grants_of()
      |> Map.filter(fn {key, _grant_id} -> Map.has_key?(new_bindings, key) end)

    entry
    |> Map.put(:bindings, new_bindings)
    |> Map.put(:grants, new_grants)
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
         last_grant_id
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

    # replaced_at is recorded so that a command which started before the swap - on the page
    # the tab left - is refused by apply_deltas/5 rather than landing on this page's set.
    new_entry =
      entry
      |> Map.put(:grants, newer_grants)
      |> put_bindings(new_bindings)
      |> Map.put(:replaced_at, System.system_time(:millisecond))
      |> Map.put(:switch_number, switch_number || Map.get(entry, :switch_number))

    :ets.insert(@table_name, {instance_id, new_entry})

    prior_channels = channels_of(entry.bindings)
    new_channels = channels_of(new_bindings)

    emit_zero_crossings(entry.sse_pid, prior_channels, new_channels)

    Map.keys(refused_bindings)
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
  defp supersede_prior(instance_id, refs) do
    case :ets.lookup(@table_name, instance_id) do
      [] ->
        {nil, refs}

      [{^instance_id, %{sse_pid: prior_pid, sse_ref: prior_ref} = prior_entry}] ->
        Process.demonitor(prior_ref, [:flush])
        send(prior_pid, {:close, :superseded})

        {prior_entry, Map.delete(refs, prior_ref)}
    end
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
      [{^instance_id, %{session_id: prior_session_id} = prior_entry}]
      when prior_session_id != session_id ->
        switched_past?(prior_entry, switch_number)

      _same_session_or_none ->
        false
    end
  end

  defp unsub_channels(prior_channels, new_channels) do
    prior_channels
    |> MapSet.difference(new_channels)
    |> Enum.to_list()
  end
end
