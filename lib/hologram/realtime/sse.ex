defmodule Hologram.Realtime.SSE do
  @moduledoc false

  require Logger

  alias Hologram.Assets.ChunkRegistry
  alias Hologram.Assets.PathRegistry, as: AssetPathRegistry
  alias Hologram.Auth
  alias Hologram.Component.Action
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.QueryCache
  alias Hologram.Entity.Model
  alias Hologram.LiveReload
  alias Hologram.Migration.History
  alias Hologram.Policy
  alias Hologram.Realtime
  alias Hologram.Realtime.Handshake
  alias Hologram.Realtime.Receipt
  alias Hologram.Realtime.SSE.Adapters
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Realtime.Tombstone
  alias Hologram.Runtime.ReplicaIdentity
  alias Hologram.Runtime.Serializer
  alias Hologram.Runtime.Session
  alias Hologram.Server
  alias Hologram.StaleDataModelError
  alias Hologram.Sync.Catchup
  alias Hologram.Sync.Cursor
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Handshake, as: SyncHandshake
  alias Hologram.Sync.Rebuild
  alias Hologram.Sync.Request, as: SyncRequest
  alias Hologram.Sync.Rules
  alias Hologram.Sync.Session, as: SyncSession
  alias Hologram.Template.Renderer
  alias Hologram.WriteBatch.Record

  # Read only when the host app enables the test seams - see maybe_delay_attach/1.
  @attach_delay_cookie "hologram_sse_attach_delay_ms"

  # Read only when the host app enables the test seams - see heartbeat_interval_ms/1.
  @heartbeat_interval_cookie "hologram_sse_heartbeat_interval_ms"

  # Read only when the host app enables the test seams - see maybe_delay_subscribe/1.
  @subscribe_delay_cookie "hologram_sse_subscribe_delay_ms"

  # How long a stream whose entry was taken over waits for the message that says so. The registry sends
  # it right after it changes the entry.
  @close_message_timeout_ms 1_000

  # How long a new stream waits for the tab's previous one, on another node, to hand over its
  # subscriptions. No answer comes from a node on an earlier release, or when that stream is gone.
  @hand_over_wait_ms 500

  @heartbeat_interval_ms 15_000
  @max_heap_size_words 1_000_000

  # How much the requests a client's sync session has yet to run may come to, as
  # `Hologram.Sync.Request.size/1` counts them.
  @max_waiting_sync_size 16_000_000

  @receipts_refresh_interval_ms 12 * 60 * 60 * 1000

  # How long a stream whose test has ended waits for its sync session to stop. A session stops after the
  # read it is in.
  @session_stop_timeout_ms 2_000

  # How long a superseded stream keeps delivering broadcasts. The stream that replaced it
  # subscribes to the channels right after its attach, so this only has to outlast those
  # subscribes and a publisher that read the subscribers just before them.
  @superseded_drain_ms 250

  @doc """
  Returns the name of the cookie carrying the test-only attach delay.

  Honored only when the host app sets `:__sse_test_seams_enabled__`, so it has
  no effect in production. See `maybe_delay_attach/1`.
  """
  @spec attach_delay_cookie() :: String.t()
  def attach_delay_cookie, do: @attach_delay_cookie

  @doc """
  Builds the SSE event-stream chunk for an `action` broadcast: the standard
  `event:`/`id:`/`data:` framing with the given id and, as the data payload, a JSON
  object holding the serialized `%Action{}` struct under `action`, nested as a value
  the client's reader walks, and the digests of the chunks its struct types need under
  `chunks` (see `Hologram.Assets.ChunkRegistry`), which the client loads before it runs
  the action.
  """
  @spec encode_action_envelope(integer, Action.t()) :: String.t()
  def encode_action_envelope(id, %Action{} = action) do
    serialized_action = serialize_to_fragment(action)
    data = Jason.encode!(%{action: serialized_action, chunks: ChunkRegistry.lookup_term(action)})

    "event: action\nid: #{id}\ndata: #{data}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk for an `add_sub_receipts` event: the
  standard `event:`/`id:`/`data:` framing with the given id and the serialized
  list of `{channel, cid, token}` triples as the data payload.
  """
  @spec encode_add_sub_receipts_envelope(integer, [{any, String.t(), String.t()}]) ::
          String.t()
  def encode_add_sub_receipts_envelope(id, receipts) do
    data = Serializer.serialize!(receipts)
    "event: add_sub_receipts\nid: #{id}\ndata: #{data}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk for a `broadcast` event: the standard
  `event:`/`id:`/`data:` framing with the given id and, as the data payload, a JSON
  object holding the serialized `{action_name, params, [cid1, cid2, ...]}` tuple under
  `data`, nested as a value the client's reader walks, and the digests of the chunks
  the struct types in the params need under `chunks` (see
  `Hologram.Assets.ChunkRegistry`), which the client loads before it runs the actions.

  The object also holds the broadcast's own id under `id`, the same on every stream that
  carries the broadcast and nil when a node on an earlier release sent it, and under
  `owner` the user who authorized the cids' subscriptions, as `Hologram.Auth.actor_key/1`
  writes it, nil when nobody was logged in.

  The cids list lets the client iterate per-cid dispatch from a single
  bundled chunk rather than receiving one `event: action` per matching cid.
  """
  @spec encode_broadcast_envelope(
          integer,
          String.t() | nil,
          Server.identity_id() | nil,
          atom,
          map,
          [String.t()]
        ) :: String.t()
  def encode_broadcast_envelope(
        id,
        broadcast_id,
        authorizing_user_id,
        action_name,
        params,
        cids
      ) do
    data =
      Jason.encode!(%{
        chunks: ChunkRegistry.lookup_term(params),
        data: serialize_to_fragment({action_name, params, cids}),
        id: broadcast_id,
        owner: Auth.actor_key(authorizing_user_id)
      })

    "event: broadcast\nid: #{id}\ndata: #{data}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk for a `compilation_error` event: the standard
  `event:`/`id:`/`data:` framing with the given id and the JSON-encoded lines of the
  error (see `Hologram.LiveReload.Diagnostic`) as the data payload.
  """
  @spec encode_compilation_error_envelope(integer, [[map]]) :: String.t()
  def encode_compilation_error_envelope(id, lines) do
    "event: compilation_error\nid: #{id}\ndata: #{Jason.encode!(lines)}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk for a `compiled` event: the standard
  `event:`/`id:`/`data:` framing with the given id and an empty data payload,
  since the event says only that a live reload compiled. The empty `data:` line
  is still sent: the browser drops an event that carries no data field.
  """
  @spec encode_compiled_envelope(integer) :: String.t()
  def encode_compiled_envelope(id) do
    "event: compiled\nid: #{id}\ndata:\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk for a `css_changed` event: the standard
  `event:`/`id:`/`data:` framing with the given id, and the given asset paths of
  the app, by static path, as plain JSON, so that the tab can follow a
  stylesheet whose URL changed.
  """
  @spec encode_css_changed_envelope(integer, %{String.t() => String.t()}) :: String.t()
  def encode_css_changed_envelope(id, app_asset_paths) do
    "event: css_changed\nid: #{id}\ndata: #{Jason.encode!(app_asset_paths)}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk for a `database_mismatch` event: the standard
  `event:`/`id:`/`data:` framing with the given id and an empty data payload, since the event says
  only that the code compiled while the dev database isn't in step with it. The empty `data:` line
  is still sent: the browser drops an event that carries no data field.
  """
  @spec encode_database_mismatch_envelope(integer) :: String.t()
  def encode_database_mismatch_envelope(id) do
    "event: database_mismatch\nid: #{id}\ndata:\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk for a `drop_sub_receipts` event: the
  standard `event:`/`id:`/`data:` framing with the given id and the serialized
  list of `{channel, cid}` keys as the data payload.
  """
  @spec encode_drop_sub_receipts_envelope(integer, [{any, String.t()}]) :: String.t()
  def encode_drop_sub_receipts_envelope(id, keys) do
    data = Serializer.serialize!(keys)
    "event: drop_sub_receipts\nid: #{id}\ndata: #{data}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk for a `heartbeat` event: an `event:` line and
  an empty `data:` line. The data line is what makes browsers dispatch the event -
  the SSE parser discards an event with no data, and never surfaces a comment to
  JavaScript at all.
  """
  @spec encode_heartbeat_envelope() :: String.t()
  def encode_heartbeat_envelope, do: "event: heartbeat\ndata:\n\n"

  @doc """
  Builds the SSE event-stream chunk for a `refresh_sub_receipts` event: the
  standard `event:`/`id:`/`data:` framing with the given id and the serialized
  list of `{channel, cid, token}` triples as the data payload.
  """
  @spec encode_refresh_sub_receipts_envelope(integer, [{any, String.t(), String.t()}]) ::
          String.t()
  def encode_refresh_sub_receipts_envelope(id, receipts) do
    data = Serializer.serialize!(receipts)
    "event: refresh_sub_receipts\nid: #{id}\ndata: #{data}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk for a `reload` event: the standard
  `event:`/`id:`/`data:` framing with the given id and, as the data payload, the JSON
  list of the page modules whose bundles a live reload rebuilt or removed (`"Elixir.MyApp.HomePage"`),
  or `"all"` when every tab must reload.
  """
  @spec encode_reload_envelope(integer, [module] | :all) :: String.t()
  def encode_reload_envelope(id, pages) do
    "event: reload\nid: #{id}\ndata: #{Jason.encode!(pages)}\n\n"
  end

  # Public so tests can read what a client said without standing up a stream to say it on.
  #
  # The rules are the ones the client holds now: those this stream handed it, once it has, rather
  # than those its bundle greeted with. A change of identity starts syncing again from the same
  # request, and a client already told the current rules is not told them twice.
  @doc false
  @spec greeting(Plug.Conn.t()) :: map
  def greeting(conn) do
    conn = Plug.Conn.fetch_query_params(conn)

    case conn.query_params do
      %{
        "data_model_digest" => data_model_digest,
        "page" => page,
        "protocol_version" => protocol_version
      } =
          params ->
        %{
          cursor: params["cursor"],
          data_model_digest: data_model_digest,
          lazy_types: parse_synced_types(params["lazy_types"]),
          page: page_module(page),
          policy_digest: conn.assigns[:hologram_sync_policy_digest] || params["policy_digest"],
          protocol_version: parse_protocol_version(protocol_version),
          replica_id: params["replica_id"],
          replica_token: params["replica_token"],
          synced_types: parse_synced_types(params["synced_types"])
        }

      # A client built before any of this existed says nothing about sync, and keeps its stream.
      _no_greeting ->
        %{}
    end
  end

  @doc """
  Returns the name of the cookie carrying the test-only heartbeat interval.

  Honored only when the host app sets `:__sse_test_seams_enabled__`, so it has
  no effect in production. See `heartbeat_interval_ms/1`.
  """
  @spec heartbeat_interval_cookie() :: String.t()
  def heartbeat_interval_cookie, do: @heartbeat_interval_cookie

  @doc """
  Returns the heartbeat interval for the given connection, in milliseconds.

  The handshake response tells the client this number and the stream keeps it, so
  the client's liveness check and the server's writes agree. Test-only: when the
  host app sets `:__sse_test_seams_enabled__`, a positive integer in the
  `hologram_sse_heartbeat_interval_ms` cookie overrides the default, per browser.
  """
  @spec heartbeat_interval_ms(Plug.Conn.t()) :: pos_integer
  def heartbeat_interval_ms(initial_conn) do
    if Application.get_env(:hologram, :__sse_test_seams_enabled__, false) do
      conn = Plug.Conn.fetch_cookies(initial_conn)

      with value when is_binary(value) <- conn.cookies[@heartbeat_interval_cookie],
           {interval_ms, ""} when interval_ms > 0 <- Integer.parse(value) do
        interval_ms
      else
        _no_override -> @heartbeat_interval_ms
      end
    else
      @heartbeat_interval_ms
    end
  end

  # Over HTTP/1.x the connection is closed once the stream ends. A server can keep it alive for
  # the next request, and Bandit runs that request in the same process, which still holds what the
  # stream left behind: its PubSub subscriptions, its registry entry and its timers. The client's
  # next stream would then get each broadcast once per stream the connection ran, and the registry
  # would close it as superseding itself. Closed, the process ends and takes all of that with it,
  # as it does when the client goes. A stream ends this way when its sync session is cut.
  #
  # No `connection` header over HTTP/2: it forbids connection-specific header fields and treats a
  # response carrying one as malformed, which WebKit enforces by dropping the stream. Each stream
  # runs in a process of its own there.
  #
  # Public so tests can exercise the prep step without entering the blocking
  # message-pump loop.
  @doc false
  @spec prepare(Plug.Conn.t()) :: Plug.Conn.t()
  def prepare(conn) do
    conn
    |> Plug.Conn.put_resp_header("cache-control", "no-cache")
    |> Plug.Conn.put_resp_header("content-type", "text/event-stream")
    |> close_after_stream()
    |> Plug.Conn.send_chunked(200)
  end

  # Hands the tab's entry over to the stream that asked for it, and drains by what it handed over.
  # Goes on as before when there's nothing to hand over to that stream.
  defp answer_hand_over(initial_conn, {reply_to, ref}, identity, new_identity, sync_session) do
    conn = Plug.Conn.fetch_query_params(initial_conn)
    instance_id = conn.query_params["instance_id"]
    {new_session_id, new_user_id} = new_identity

    case SubscriptionRegistry.hand_over(instance_id, self(), new_session_id) do
      nil ->
        {:cont, conn}

      handed_over ->
        send(reply_to, {:handed_over, ref, handed_over})
        follow_pending_channel_changes()

        if is_pid(sync_session), do: stop_sync_session(sync_session)

        # The bindings handed over can be the new user's, so a kick of that user has to reach
        # this stream too. Joined before the check for the kicks already made.
        join_announce_topics_of(identity, new_identity)

        {%{bindings: bindings, switch_number: switch_number}, _revoked_keys} =
          drop_missed_kicks(handed_over, instance_id, new_session_id, new_user_id)

        withheld_keys = SubscriptionRegistry.other_users_keys(bindings, new_user_id)

        {:drain, conn,
         %{
           bindings: Map.drop(bindings, withheld_keys),
           session_id: new_session_id,
           switch_number: switch_number,
           user_id: new_user_id
         }}
    end
  end

  defp close_after_stream(conn) do
    if Plug.Conn.get_http_protocol(conn) in [:"HTTP/1.0", :"HTTP/1.1"] do
      Plug.Conn.put_resp_header(conn, "connection", "close")
    else
      conn
    end
  end

  defp command_started_at({_waiter_ref, started_at}), do: started_at

  # A bare ref, from a node on an earlier release.
  defp command_started_at(_waiter_ref), do: nil

  # What a draining stream leaves out of what it delivers, as nothing was dropped yet (see
  # process_drain_message/4):
  #
  #   * `:dropped_channels` and `:dropped_keys` - what was unsubscribed.
  #   * `:page_keys` - the keys of the page switched to, nil for no switch.
  #   * `:switch_number` - the number of that switch.
  #   * `:user` - `{:only, user_id}` once told who the client is: a binding authorized by another
  #     user is left out.
  #
  # Public so tests can compare with it.
  @doc false
  @spec new_drain_filter() :: map
  def new_drain_filter do
    %{
      dropped_channels: MapSet.new(),
      dropped_keys: MapSet.new(),
      page_keys: nil,
      switch_number: nil,
      user: :any
    }
  end

  # One step of the loop a superseded stream ends with (see drain/4). It delivers broadcasts and
  # leaves the registry entry alone, but for the one case below. The entry is now the one of the
  # stream that replaced it, which joined the announce topics before it attached, so a message acted
  # on there could take its effect from that stream.
  #
  # The exception is a kick of a withheld binding. The new stream isn't on the topics of that
  # binding's user, so it finds the kick only if it's told of that user later, and the client would
  # keep the receipt until then. One subscribed again isn't withheld any more, so it stays.
  #
  # The bindings are the entry's, so a subscription removed or withheld since is not delivered to.
  # The client may have become somebody else with the new stream, so a broadcast is left out for the
  # entry's identities as well as for this stream's.
  #
  # A stream that handed its entry over to another node finds none here. The `:handed_over` option
  # then holds the bindings to deliver on, the identities of the stream that took the entry and the
  # number of the last page switch.
  #
  # The new stream may not have acted yet on a kick, a change of user or a page switch, and nothing
  # keeps the handed over bindings current. So this stream follows them for itself, in the
  # `:drain_filter` option (see new_drain_filter/0). It only narrows down the bindings above: what
  # those messages add is for the new stream to deliver. A message that changes the filter or who
  # the client is returns the new session id, user id and filter for the next step.
  #
  # Public so tests can step the loop one message at a time.
  @doc false
  @spec process_drain_message(Plug.Conn.t(), term | nil, term | nil, keyword) ::
          {:cont, Plug.Conn.t()}
          | {:cont, Plug.Conn.t(), term | nil, term | nil, map}
          | {:halt, Plug.Conn.t()}
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def process_drain_message(conn, session_id, user_id, opts \\ []) do
    adapter = Keyword.get(opts, :adapter, Adapters.Passive)
    filter = Keyword.get_lazy(opts, :drain_filter, &new_drain_filter/0)
    handed_over = Keyword.get(opts, :handed_over)

    # The first message can be one that the pump took already (see leave_taken_entry/5).
    message =
      case Keyword.fetch(opts, :first_message) do
        {:ok, first_message} -> first_message
        :error -> receive(do: (message -> message))
      end

    case message do
      {:broadcast_action, channel, action_name, params, excluded_identities} ->
        conn = Plug.Conn.fetch_query_params(conn)
        instance_id = conn.query_params["instance_id"]

        {bindings, new_identities} =
          case handed_over do
            nil ->
              entry_bindings_and_identities(conn, instance_id, session_id)

            %{bindings: bindings, session_id: new_session_id, user_id: new_user_id} ->
              {bindings, own_identities(instance_id, new_session_id, new_user_id)}
          end

        identities = own_identities(instance_id, session_id, user_id) ++ new_identities

        deliver_broadcast(
          conn,
          identities,
          Map.reject(bindings, &filtered_out?(filter, &1)),
          channel,
          action_name,
          params,
          excluded_identities
        )

      {:drop_channel, channel} ->
        dropped_channels = MapSet.put(filter.dropped_channels, channel)

        with {:cont, conn} <-
               drop_kicked_withheld(conn, handed_over, session_id, &match?({^channel, _cid}, &1)) do
          {:cont, conn, session_id, user_id, %{filter | dropped_channels: dropped_channels}}
        end

      {:drop_sub_receipts, keys} ->
        dropped_keys = Enum.into(keys, filter.dropped_keys)

        with {:cont, conn} <- drop_kicked_withheld(conn, handed_over, session_id, &(&1 in keys)) do
          {:cont, conn, session_id, user_id, %{filter | dropped_keys: dropped_keys}}
        end

      # The client is told of it by the new stream. The filter is set also when this stream's user
      # stays the same: the bindings can be of the new stream's user, who this message says is gone.
      {:identity_changed, new_session_id, new_user_id, _identity_tag} ->
        reconcile_identity_topics({session_id, user_id}, {new_session_id, new_user_id})

        {:cont, conn, new_session_id, new_user_id, %{filter | user: {:only, new_user_id}}}

      {:replace_subscriptions, subscriptions, _authorizing_user_id, switch_number, _last_grant} ->
        conn = Plug.Conn.fetch_query_params(conn)

        known_numbers = [
          filter.switch_number,
          known_switch_number(conn.query_params["instance_id"], handed_over)
        ]

        # Refused by the same rule as in the registry (see `SubscriptionRegistry.replace_bindings/6`).
        if Enum.any?(known_numbers, &(&1 != nil and switch_number < &1)) do
          {:cont, conn}
        else
          new_filter = %{
            filter
            | page_keys: unrefused_page_keys(subscriptions),
              switch_number: switch_number
          }

          {:cont, conn, session_id, user_id, new_filter}
        end

      # The copy of a numbered switch, passed over as in process_message/4.
      {:replace_subscriptions, %MapSet{}, _authorizing_user_id} ->
        {:cont, conn}

      {:replace_subscriptions, new_sub_keys, _authorizing_user_id} ->
        {:cont, conn, session_id, user_id, %{filter | page_keys: MapSet.new(new_sub_keys)}}

      # A message rather than a time to compare with, so that every broadcast that arrived before
      # it is delivered, however slow the client is, and a steady run of them can't put the end off.
      :superseded_drain_over ->
        {:halt, conn}

      message ->
        handle_adapter_message(conn, adapter, message)
    end
  end

  # Public so tests can step the pump one message at a time without spawning
  # the blocking loop.
  @doc false
  @spec process_message(Plug.Conn.t(), term | nil, term | nil, keyword) ::
          {:cont, Plug.Conn.t()}
          | {:cont, Plug.Conn.t(), term | nil, term | nil, pid | {:held, boolean} | nil}
          | {:drain, Plug.Conn.t()}
          | {:drain, Plug.Conn.t(), map}
          | {:drain, Plug.Conn.t(), map | nil, term}
          | {:halt, Plug.Conn.t()}
  def process_message(conn, session_id, user_id, opts \\ []) do
    message = receive(do: (message -> message))

    if uses_entry?(message) and entry_taken?(conn, session_id) do
      leave_taken_entry(message, conn, session_id, user_id, opts)
    else
      handle_message(message, conn, session_id, user_id, opts)
    end
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp handle_message(message, conn, session_id, user_id, opts) do
    heartbeat_interval_ms =
      Keyword.get(opts, :heartbeat_interval_ms, @heartbeat_interval_ms)

    receipts_refresh_interval_ms =
      Keyword.get(opts, :receipts_refresh_interval_ms, @receipts_refresh_interval_ms)

    adapter = Keyword.get(opts, :adapter, Adapters.Passive)
    sync_session = Keyword.get(opts, :sync_session)

    case message do
      # A frame or marker of the sync session, encoded by the session (see `Hologram.Sync.Outbox`)
      # and written as it came. The session is told once it is written, since it sends no more than
      # a few ahead of what this stream has written.
      {:sync_frame, ^sync_session, chunk_data} ->
        case Plug.Conn.chunk(conn, chunk_data) do
          {:ok, conn} ->
            send(sync_session, :sync_written)
            {:cont, conn}

          {:error, _reason} ->
            {:halt, conn}
        end

      # One from a session this stream replaced on a change of identity, sent before it stopped,
      # and possibly after the stream told the client to drop what it holds: written, it would hand
      # the client rows of who it was.
      {:sync_frame, _other_session, _chunk_data} ->
        {:cont, conn}

      {:sync_reload, reason} ->
        id = System.unique_integer([:positive, :monotonic])
        chunk_data = Frame.encode_reload_envelope(id, reason)

        case Plug.Conn.chunk(conn, chunk_data) do
          {:ok, conn} -> {:cont, conn}
          {:error, _reason} -> {:halt, conn}
        end

      # What the client asks of its sync session, sent by its own POST (see
      # `Hologram.Controller.handle_sync_request/1`). One reaching a stream with no session, or
      # whose session waits for a held data model, is dropped: the client asks again once it hears
      # of a session.
      {:sync_request, token, request} when is_pid(sync_session) ->
        forward_sync_request(conn, sync_session, token, request)

      {:sync_request, _token, _request} ->
        {:cont, conn}

      # The session ran requests of the given size.
      {:sync_requests_run, ^sync_session, size} ->
        {:cont, put_waiting_sync_size(conn, sync_session, -size)}

      # One from a session this stream replaced.
      {:sync_requests_run, _other_session, _size} ->
        {:cont, conn}

      {:sync_resync, reason} ->
        id = System.unique_integer([:positive, :monotonic])
        chunk_data = Frame.encode_resync_envelope(id, reason)

        case Plug.Conn.chunk(conn, chunk_data) do
          {:ok, conn} -> {:cont, conn}
          {:error, _reason} -> {:halt, conn}
        end

      # A resync for a change of identity, naming the tag of the identity it is for.
      {:sync_resync, reason, identity_tag} ->
        id = System.unique_integer([:positive, :monotonic])
        chunk_data = Frame.encode_resync_envelope(id, reason, identity_tag)

        case Plug.Conn.chunk(conn, chunk_data) do
          {:ok, conn} -> {:cont, conn}
          {:error, _reason} -> {:halt, conn}
        end

      {:sync_rules, policy_digest, rules} ->
        id = System.unique_integer([:positive, :monotonic])
        chunk_data = Frame.encode_rules_envelope(id, policy_digest, rules)

        case Plug.Conn.chunk(conn, chunk_data) do
          {:ok, conn} -> {:cont, conn}
          {:error, _reason} -> {:halt, conn}
        end

      # A subscription granted from outside any handler. The binding is registered and
      # its receipt signed here rather than by the grantor, so the authorization carries
      # the identity this connection holds at delivery time.
      #
      # The event's id is recorded with the binding. The client names the last such id it heard of
      # when it asks for a page, which tells a later switch whether the client knew of this
      # subscription.
      {:add_subscription, channel, cid} ->
        conn = Plug.Conn.fetch_query_params(conn)
        instance_id = conn.query_params["instance_id"]
        id = System.unique_integer([:positive, :monotonic])

        sub_key = {channel, cid}
        identities = own_identities(instance_id, session_id, user_id)
        %{^sub_key => granted_at} = Tombstone.binding_times([sub_key], identities)

        SubscriptionRegistry.grant_binding(instance_id, sub_key, user_id, id, self(), granted_at)

        # Signed as of the binding's time, or a known removal that the binding is past, like one from a
        # node whose clock runs ahead, would refuse the receipt.
        token = Receipt.issue(channel, cid, instance_id, user_id, granted_at)
        chunk_data = encode_add_sub_receipts_envelope(id, [{channel, cid, token}])

        case Plug.Conn.chunk(conn, chunk_data) do
          {:ok, conn} -> {:cont, conn}
          {:error, _reason} -> {:halt, conn}
        end

      # Deltas a node that does not hold this connection could not apply itself. The
      # instance id travels in the message rather than being read from the query params,
      # since the sender identified the connection, not this stream.
      #
      # Only the node holding the connection answers. Being subscribed to the announce
      # topic implies holding the entry in every steady state, but not in recovery ones
      # (a registry restart empties the table while streams live on) - and applying
      # against a missing entry would park this pump for the whole attach window.
      # Staying silent leaves the ask to the requester's republish cadence instead.
      #
      # The ask keeps the shape of earlier releases so their holders still apply it during a
      # rolling deploy, which is why the last slot carries two things: the asker's waiter ref
      # and the time the command started, as a pair. The pair gates the deltas, so a command
      # that began before this tab's page moved on is refused here, as it would be on the
      # asker's node. A bare ref is an ask from a node on an earlier release, which carries
      # no start time and so applies ungated. The slot goes back unchanged either way, since
      # that's what the asker finds its waiter by.
      {:apply_deltas_remote, instance_id, adds, drops, authorizing_user_id, reply_to, slot} ->
        if SubscriptionRegistry.bindings_of(instance_id) do
          identities = own_identities(instance_id, session_id, authorizing_user_id)

          result =
            SubscriptionRegistry.apply_deltas(
              instance_id,
              adds,
              drops,
              authorizing_user_id,
              command_started_at(slot),
              Tombstone.binding_times(adds, identities)
            )

          send(reply_to, {:apply_deltas_remote_reply, instance_id, slot, result})
        end

        {:cont, conn}

      {:broadcast_action, channel, action_name, params, excluded_identities} ->
        conn = Plug.Conn.fetch_query_params(conn)
        instance_id = conn.query_params["instance_id"]

        bindings = SubscriptionRegistry.deliverable_bindings_of(instance_id)

        # The entry can be the tab's new stream's already, with the message that says so further back in
        # the mailbox. So its identities are excluded too, as in the drain.
        identities =
          own_identities(instance_id, session_id, user_id) ++ entry_identities(instance_id)

        # Checked again after the read, as the entry can be taken over between the two.
        if entry_taken?(conn, session_id) do
          leave_taken_entry(message, conn, session_id, user_id, opts)
        else
          deliver_broadcast(
            conn,
            identities,
            bindings,
            channel,
            action_name,
            params,
            excluded_identities
          )
        end

      # Another stream of the same tab attached. This one still delivers broadcasts for a moment,
      # as the new one isn't subscribed to the channels yet (see drain/4). It syncs no more: the new
      # stream has a sync session of its own.
      {:close, :superseded} ->
        if is_pid(sync_session), do: stop_sync_session(sync_session)

        # The entry can hold bindings of the new stream's user, so a kick of that user has to reach
        # this stream too. Not when a stream of another session took the entry over since, as this
        # one delivers nothing by it then.
        instance_id = Plug.Conn.fetch_query_params(conn).query_params["instance_id"]
        new_identity = SubscriptionRegistry.identity_of(instance_id)

        if new_identity && !entry_taken?(conn, session_id) do
          join_announce_topics_of({session_id, user_id}, new_identity)
        end

        {:drain, conn}

      # The same, but the stream that attached is of another session, and the entry holds only what
      # is its own. So this one ends by what its own entry held.
      {:close, {:superseded, own_entry}} ->
        follow_pending_channel_changes()

        if is_pid(sync_session), do: stop_sync_session(sync_session)

        withheld_keys = SubscriptionRegistry.other_users_keys(own_entry.bindings, user_id)

        {:drain, conn,
         %{
           bindings: Map.drop(own_entry.bindings, withheld_keys),
           session_id: session_id,
           switch_number: own_entry.switch_number,
           user_id: user_id
         }}

      # The lease of the test database the stream uses is ending. It waits for this stream, but can't see
      # a session that hasn't registered yet, which would crash once the database is gone. So the stream
      # ends only after its session.
      {:close, :lease_ended} ->
        stop_sync_session_and_wait(sync_session)

        {:halt, conn}

      {:close, _reason} ->
        {:halt, conn}

      # The tab's new stream attaches on another node and asks for the entry (see
      # ask_for_hand_over/2). Only the stream that owns the entry answers, and only to a stream of
      # the entry's session. The others stay silent and go on. Once handed over, the entry is the new
      # stream's, so this one ends the way a superseded one does, leaving out the bindings that the
      # new stream's attach withholds.
      {:hand_over, reply_to, ref, new_session_id, new_user_id} ->
        new_identity = {new_session_id, new_user_id}
        answer_hand_over(conn, {reply_to, ref}, {session_id, user_id}, new_identity, sync_session)

      # The sync session ended, cut for a client it can no longer speak for. The link takes the
      # stream down with it, but a server whose connection process traps exits, as Bandit's does,
      # hands the exit over as a message instead, and the stream would stay open with nothing left
      # to send on it. Ended, it sends the client through the doors again. A session the stream
      # replaced on a change of identity is no longer this one, so its exit is passed over.
      {:EXIT, ^sync_session, _reason} ->
        {:halt, conn}

      # The sync session found its client's gap can't be caught up, the log having moved since the
      # start's check, or since a check the pool turned away. The client is told to resync and
      # filled by a session started in its place, as on a change of identity, with no reconnect.
      # That session reads how far the replica's batches are applied itself, on sync's pool, rather
      # than this stream asking the app's again, which may be the one turning reads away. One from a
      # session this stream already replaced is passed over.
      {:sync_refill, ^sync_session, reason} ->
        send(self(), {:sync_resync, reason})
        stop_sync_session(sync_session)

        {conn, new_sync_session} = start_syncing(conn, user_id, false, false)

        {:cont, conn, session_id, user_id, new_sync_session}

      {:sync_refill, _other_session, _reason} ->
        {:cont, conn}

      # A live reload whose compile failed, Elixir's or Hologram's. Forwarded as it came:
      # the tab shows it until a live reload compiles.
      {:compilation_error, lines} ->
        id = System.unique_integer([:positive, :monotonic])
        chunk_data = encode_compilation_error_envelope(id, lines)

        case Plug.Conn.chunk(conn, chunk_data) do
          {:ok, conn} -> {:cont, conn}
          {:error, _reason} -> {:halt, conn}
        end

      # A live reload compiled. Forwarded to every tab: one showing a compilation error
      # takes it down, whether or not the live reload rebuilt its page. A stream that connected
      # while the data model was held asks again now, and starts syncing if the hold is gone (see
      # start_syncing/3).
      :compiled ->
        id = System.unique_integer([:positive, :monotonic])
        chunk_data = encode_compiled_envelope(id)

        case Plug.Conn.chunk(conn, chunk_data) do
          {:ok, conn} ->
            maybe_start_held_sync(conn, session_id, user_id, Keyword.get(opts, :sync_session))

          {:error, _reason} ->
            {:halt, conn}
        end

      # A live reload compiled, but the dev database isn't in step with the code. Forwarded to
      # every tab, which shows the dev database notice over its page, a compilation error it shows
      # included. A stream held by the data model starts no sync: the database it would read is
      # behind, and the tab reloads once it is in step.
      :database_mismatch ->
        id = System.unique_integer([:positive, :monotonic])
        chunk_data = encode_database_mismatch_envelope(id)

        case Plug.Conn.chunk(conn, chunk_data) do
          {:ok, conn} -> {:cont, conn}
          {:error, _reason} -> {:halt, conn}
        end

      # The app's CSS changed. Forwarded to every tab, which swaps its stylesheets in place, with
      # the app's asset paths as they are when the event is written, which a replay to a tab that
      # missed several changes needs too. Hologram's own bundles are left out: the tab keeps the
      # ones its document loaded.
      :css_changed ->
        id = System.unique_integer([:positive, :monotonic])

        asset_paths = AssetPathRegistry.get_mapping()

        app_asset_paths =
          Map.reject(asset_paths, fn {static_path, _asset_path} ->
            String.starts_with?(static_path, "hologram/")
          end)

        chunk_data = encode_css_changed_envelope(id, app_asset_paths)

        case Plug.Conn.chunk(conn, chunk_data) do
          {:ok, conn} -> {:cont, conn}
          {:error, _reason} -> {:halt, conn}
        end

      {:drop_channel, channel} ->
        conn = Plug.Conn.fetch_query_params(conn)
        instance_id = conn.query_params["instance_id"]
        bindings = SubscriptionRegistry.bindings_of(instance_id) || %{}

        keys =
          bindings
          |> Map.keys()
          |> Enum.filter(fn {ch, _cid} -> ch == channel end)

        drop_keys_and_emit(conn, instance_id, keys)

      {:drop_sub_receipts, keys} ->
        conn = Plug.Conn.fetch_query_params(conn)
        instance_id = conn.query_params["instance_id"]
        drop_keys_and_emit(conn, instance_id, keys)

      # Sent by the attach, which runs before the response starts. One subscribed again since then
      # keeps its receipt.
      {:missed_kicks, keys} ->
        conn = Plug.Conn.fetch_query_params(conn)

        emit_sub_receipt_drops(conn, unbound_keys(conn.query_params["instance_id"], keys))

      # The keys left out of the attach because they were removed while this stream opened (see
      # split_removed_bindings/3). The client counts on them, so it's told. Not of one that is bound
      # by now, by the stream this one took over from or by a message handled since, whose receipt the
      # client has to keep.
      {:emit_removed_while_opening, keys} ->
        conn = Plug.Conn.fetch_query_params(conn)

        emit_sub_receipt_drops(conn, unbound_keys(conn.query_params["instance_id"], keys))

      :heartbeat ->
        case Plug.Conn.chunk(conn, encode_heartbeat_envelope()) do
          {:ok, conn} ->
            schedule_heartbeat(heartbeat_interval_ms)
            {:cont, conn}

          {:error, _reason} ->
            {:halt, conn}
        end

      {:identity_changed, new_session_id, new_user_id, identity_tag} ->
        reconcile_identity_topics({session_id, user_id}, {new_session_id, new_user_id})

        conn = Plug.Conn.fetch_query_params(conn)
        instance_id = conn.query_params["instance_id"]

        # Checked after joining the new user's topics, so a kick is either found here or comes as
        # a message, and before the bindings of that user deliver again.
        revoked_keys = drop_missed_kicks(instance_id, new_session_id, new_user_id)

        SubscriptionRegistry.update_identity(instance_id, self(), new_session_id, new_user_id)

        with {:cont, conn} <- emit_sub_receipt_drops(conn, revoked_keys),
             {:cont, conn} <-
               maybe_drop_identity_change_bindings(conn, instance_id, user_id, new_user_id),
             {:cont, conn} <- tell_identity(conn, new_user_id, identity_tag) do
          {conn, sync_session} =
            restart_syncing(
              conn,
              Keyword.get(opts, :sync_session),
              user_id,
              new_user_id,
              identity_tag
            )

          {:cont, conn, new_session_id, new_user_id, sync_session}
        end

      :refresh_receipts ->
        case dispatch_receipts_refresh(conn, session_id, user_id) do
          {:cont, conn} ->
            schedule_receipts_refresh(receipts_refresh_interval_ms)
            {:cont, conn}

          {:halt, conn} ->
            {:halt, conn}
        end

      # A live reload rebuilt or removed these pages' bundles. Every tab gets the list, and the
      # client decides whether the page it shows is among them. As :all, every tab
      # reloads: the runtime, data model or chunk bundles changed, or an asset of the
      # app other than CSS changed.
      {:reload, pages} ->
        id = System.unique_integer([:positive, :monotonic])
        chunk_data = encode_reload_envelope(id, pages)

        case Plug.Conn.chunk(conn, chunk_data) do
          {:ok, conn} -> {:cont, conn}
          {:error, _reason} -> {:halt, conn}
        end

      # A page render declares the complete subscription set, and so does a prefetched
      # page when it mounts, so the bindings are replaced rather than folded. The renderer
      # computed the client's diff without the registry.
      #
      # The number is the one the client gave to the request, and the registry refuses a
      # switch that arrives after one with a higher number.
      #
      # The last grant is what the client had heard of when it sent the request. A subscription
      # granted later is kept, which the client expects. So it's told only of the ones that were
      # refused, since they were made for another user than the page was requested as, and of
      # the page's own that were removed.
      {:replace_subscriptions, subscriptions, authorizing_user_id, switch_number, last_grant} ->
        conn
        |> Plug.Conn.fetch_query_params()
        |> switch_subscriptions(
          session_id,
          subscriptions,
          authorizing_user_id,
          switch_number,
          last_grant
        )

      # The copies of a numbered switch, sent during a rolling deploy for connections on an
      # earlier release, which don't know the message the sender's own release has. That one came
      # for this connection too, and applying a copy would go around its checks. The keys being a
      # MapSet is what tells a copy from the switches below.
      {:replace_subscriptions, %MapSet{}, _authorizing_user_id, _switch_number} ->
        {:cont, conn}

      {:replace_subscriptions, %MapSet{}, _authorizing_user_id} ->
        {:cont, conn}

      # A numbered switch sent by a node on v0.13.4. It names neither the last grant nor the
      # times the subscriptions are valid from. Without the times nothing tells whether one was
      # removed since the page's run, so no receipt is sent for the ones this stream dropped before.
      {:replace_subscriptions, new_sub_keys, authorizing_user_id, switch_number} ->
        conn = Plug.Conn.fetch_query_params(conn)
        instance_id = conn.query_params["instance_id"]

        SubscriptionRegistry.replace_bindings(
          instance_id,
          new_sub_keys,
          authorizing_user_id,
          switch_number
        )

        {:cont, conn}

      # A switch with no number, asked for by a client or sent by a node on an earlier
      # release, so there's nothing to compare and it always applies. It names no times either.
      {:replace_subscriptions, new_sub_keys, authorizing_user_id} ->
        conn = Plug.Conn.fetch_query_params(conn)
        instance_id = conn.query_params["instance_id"]

        SubscriptionRegistry.replace_bindings(instance_id, new_sub_keys, authorizing_user_id)

        {:cont, conn}

      {:sub, channel} ->
        topic = Realtime.channel_topic(channel)
        Phoenix.PubSub.subscribe(Hologram.PubSub, topic)
        {:cont, conn}

      # Sent for the subscriptions a command of the given user made, each with the time it's valid
      # from, once the node that ran the command found none of them removed since.
      {:subscriptions_added, subscriptions, authorizing_user_id} ->
        conn
        |> Plug.Conn.fetch_query_params()
        |> renew_dropped_receipts(session_id, subscriptions, authorizing_user_id)

      {:unsub, channel} ->
        topic = Realtime.channel_topic(channel)
        Phoenix.PubSub.unsubscribe(Hologram.PubSub, topic)
        {:cont, conn}

      # Whatever the pump doesn't recognise goes to the server's adapter, which is the only
      # part that knows what the server sends here.
      message ->
        handle_adapter_message(conn, adapter, message)
    end
  end

  # Public so tests can start syncing under a hold without standing up a stream to start it on.
  #
  # Everything starting a sync session reads of the data model, read before anything is sent: the
  # rules to hand a client built with others, and whether a returning client can be told what it
  # missed - or why it is to start over. The session reads the gap for itself, after these are
  # sent. A hold can begin after the
  # handshake found none, and every one of these refuses to read under it, so meeting one answers
  # `:held` rather than raising - and with nothing sent yet, the client is told nothing it would
  # have to take back when it is started again.
  #
  # A compile can also come and go between the handshake and these reads, held and released before
  # any of them looked. The reads are then of rules other than the ones the handshake compared the
  # client's with, and a returning client would resume under the old ones. So the rules are asked
  # for once more after the reads, and other rules answer `:rules_changed`, for the start to be made
  # again from the handshake. So does another model than the one an old client's lens translates
  # from.
  #
  # `serving` is how the handshake serves the client (see `Hologram.Sync.Handshake.check/1`): an old
  # client's lens and the types it is sent travel on to its session, and its place names those
  # types.
  @doc false
  @spec read_sync_start(String.t() | nil, term | nil, String.t(), boolean, boolean, map) ::
          {:ok, map} | :held | :rules_changed
  def read_sync_start(
        cursor,
        _user_id,
        policy_digest,
        stale_rules?,
        resume?,
        serving \\ %{lens: nil, types: nil}
      ) do
    rules = if stale_rules?, do: Rules.rendered()

    # What a cursor names the rules by: keyed, unlike the policy digest the browser holds, so a
    # cursor lets no one check a guess of the rules (see `Hologram.Policy.cursor_digest/0`). Read
    # once, so the door a returning client passes and the places its session stamps name the same
    # rules.
    cursor_digest = Policy.cursor_digest()

    # A client of another model is sent only the types its bundle names (see
    # `Hologram.Sync.Handshake.check/1`), and a place names those.
    synced_types = serving.types || QueryCache.synced_types()

    # The types this build syncs, which a place names beside the rules: a client filled with others
    # holds no rows of a type added since. Which of them sync lazily: a client filled while one
    # synced whole holds rows no query of its asks for. Whether its browser checks permissions: a
    # client filled without the checks holds rows carrying no verdicts. And the model the rows were
    # read under, which a migration can change at rest - named by the build's client digest, as a
    # migration that ends at the same model can change what its rows mean. The model digest is read
    # once for the checks of an old client's lens below. The client digest reads the model on its
    # own, so a model swapped in between, which only a dev reload does, has the place name the
    # newer one.
    data_model_digest = Model.digest()

    lazy_types = Enum.filter(synced_types, &QueryCache.lazy?/1)

    types_digest =
      Cursor.types_digest(
        synced_types,
        lazy_types,
        QueryCache.permission_checking?(),
        History.client_digest()
      )

    resumes = resume? and cursor != nil

    # Read once, so the door and the places name the same number.
    rebuild_seq = Rebuild.seq()

    {check_refused?, resync_reason} =
      if resumes,
        do: check_place(cursor, cursor_digest, types_digest, rebuild_seq),
        else: {false, nil}

    resumed_cursor = if resumes and resync_reason == nil, do: cursor

    # Only whether the client resumes at all, from where, and whether the pool turned the check away
    # travels on: the session reads the gap for itself, once its turn comes.
    start = %{
      check_refused?: check_refused?,
      cursor: resumed_cursor,
      cursor_digest: cursor_digest,
      lens: serving.lens,
      rebuild_seq: start_rebuild_seq(resumed_cursor, rebuild_seq),
      resync_reason: resync_reason,
      rules: rules,
      synced_types: serving.types,
      types_digest: types_digest
    }

    if rules_unchanged?(policy_digest, cursor_digest) and
         model_unchanged?(serving, data_model_digest),
       do: {:ok, start},
       else: :rules_changed
  rescue
    StaleDataModelError -> :held
  end

  # The number of the last rebuild the places the session hands over name: the node's, or the one
  # the client resumes with when it's higher. Two nodes of one deploy can hold different numbers, and
  # naming the lower one would rebuild a browser each time it moves from one node to the other. A
  # client that's filled again, or whose cursor can't be read and so will be, has done the node's.
  defp start_rebuild_seq(resumed_cursor, node_seq) do
    case Cursor.decode(resumed_cursor) do
      {:ok, _place, _sync_tokens_digest, _policy_digest, _types_digest, rebuild_seq} ->
        max(rebuild_seq, node_seq)

      :error ->
        node_seq
    end
  end

  # Whether the rules are still the ones the start was read under, both by the digest the client
  # holds and by the one its cursor names: a change to a value only the server reads moves the
  # cursor's alone.
  defp rules_unchanged?(policy_digest, cursor_digest) do
    Policy.digest() == policy_digest and Policy.cursor_digest() == cursor_digest
  end

  # An old client's lens translates rows of the model running when it was built, and a live reload
  # can have changed it since: the start is then made again, as for rules that changed.
  defp model_unchanged?(%{lens: nil}, _data_model_digest), do: true

  defp model_unchanged?(%{data_model_digest: lens_data_model_digest}, data_model_digest),
    do: lens_data_model_digest == data_model_digest

  # The options a sync session is started with, for the given user and page, from what the start
  # read decided (see `read_sync_start/6`) - the rules too, by the cursor digest it read - and what
  # was read beside the connection's identity: its replica, and how far that replica's batches are
  # applied, or `:unread` for the session to read that itself. Public so tests can check what the
  # session is handed without standing up a stream.
  @doc false
  @spec sync_session_opts(term | nil, term, map, map) :: keyword
  def sync_session_opts(user_id, page, start, connection) do
    # Handed over as a reader rather than read here, because the session decides WHEN the gap is
    # read - which runs it in the session's process, query and memory alike. Closing over the
    # cursor alone keeps the rest of `start` out of the session's heap.
    cursor = start.cursor
    cursor_digest = start.cursor_digest
    types_digest = start.types_digest

    # The higher of the cursor's number and the node's (see `read_sync_start/6`), which a cursor is
    # below only when it's below the node's.
    rebuild_seq = start.rebuild_seq

    read_gap =
      cursor && fn -> Catchup.gap(cursor, user_id, cursor_digest, types_digest, rebuild_seq) end

    [
      actor_user_id: user_id,
      applied_seq: connection.applied_seq,
      client: self(),
      lens: start[:lens],
      page: page,
      policy_digest: cursor_digest,
      read_gap: read_gap,
      rebuild_seq: rebuild_seq,
      replica_id: connection.replica_id,
      synced_types: start[:synced_types],
      types_digest: types_digest
    ]
  end

  # How far the given replica's batches are applied, as the stream hands it to a session started
  # with the given start (see `read_sync_start/6`), nil for no replica. Read by the stream, beside
  # the identity it is read for, unless the pool just turned the start's check away or the start
  # says not to: the session then reads it itself, once its turn comes, and one checkout fewer
  # queued on the app's pool sends the first heartbeat sooner. Public so tests can reach it without
  # standing up a stream.
  @doc false
  @spec start_applied_seq(map, String.t() | nil) :: non_neg_integer | nil | :unread
  def start_applied_seq(_start, nil), do: nil

  def start_applied_seq(%{check_refused?: true}, _replica_id), do: :unread

  def start_applied_seq(%{reads_applied_seq?: false}, _replica_id), do: :unread

  def start_applied_seq(_start, replica_id), do: read_applied_seq(replica_id)

  # How far the given replica's batches are applied, nil for no replica, or `:unread` when the pool
  # turns the read away - the session then reads it itself, once its turn comes (see
  # `Hologram.Sync.Session`). Public so tests can reach it without standing up a stream.
  @doc false
  @spec read_applied_seq(String.t() | nil) :: non_neg_integer | nil | :unread
  def read_applied_seq(nil), do: nil

  def read_applied_seq(replica_id) do
    Record.highest_confirmed_seq(replica_id)
  rescue
    error in DBConnection.ConnectionError ->
      warn_start_read_refused("count of applied batches", error)

      :unread
  end

  # The handshake's answer for the given greeting (see `Hologram.Sync.Handshake.check/1`), or
  # `:refused` when the pool turns away the migration history an old client's lens is worked out
  # from. The stream can't start a session without the lens, so it ends, and the browser comes back
  # after its backoff. A history read once is kept for good while the model runs, so this costs one
  # read per node. Public so tests can reach it without standing up a stream.
  @doc false
  @spec check_handshake(map) ::
          {:sync, module, String.t() | nil, String.t(), boolean, map}
          | {:reload, atom}
          | :held
          | :no_sync
          | :refused
  def check_handshake(greeting) do
    SyncHandshake.check(greeting)
  rescue
    error in DBConnection.ConnectionError ->
      warn_read_refused(
        "the migration history a sync stream of an older build needs, so the stream ends and the " <>
          "browser comes back",
        error
      )

      :refused
  end

  # Public so tests can check what a greeting's identity is worth without standing up a stream.
  @doc false
  @spec verified_replica_id(map, Plug.Conn.t(), term | nil) :: String.t() | nil
  def verified_replica_id(greeting, conn, user_id) do
    replica_id = greeting[:replica_id]
    token = greeting[:replica_token]

    if is_binary(replica_id) and is_binary(token) and
         ReplicaIdentity.verify(token, replica_id, Session.get_session_id(conn), user_id) == :ok do
      replica_id
    end
  end

  @doc """
  Returns the name of the cookie carrying the test-only subscribe delay.

  Honored only when the host app sets `:__sse_test_seams_enabled__`, so it has
  no effect in production. See `maybe_delay_subscribe/1`.
  """
  @spec subscribe_delay_cookie() :: String.t()
  def subscribe_delay_cookie, do: @subscribe_delay_cookie

  @doc """
  Opens an SSE stream on the given conn and enters a message-pump loop that
  runs until the connection is closed.

  ## Options

    * `:hand_over_wait_ms` - milliseconds to wait for the tab's previous stream, on
      another node, to hand over its subscriptions. Defaults to `500`.

    * `:heartbeat_interval_ms` - milliseconds between heartbeat events. A proxy
      keep-alive on the server side, and the client's proof that the stream is
      alive. Defaults to `15_000`.

    * `:superseded_drain_ms` - milliseconds a stream keeps delivering broadcasts
      after another stream of the same tab replaced it. Defaults to `250`.
  """
  @spec stream(Plug.Conn.t(), keyword) :: Plug.Conn.t()
  def stream(conn, opts \\ []) do
    conn = Plug.Conn.fetch_query_params(conn)

    # Before anything else, so that the end of the lease waits for this stream from here on.
    leased_instance = leased_instance()
    subscribe_to_lease_end(leased_instance)

    opened =
      unless_lease_over(
        leased_instance,
        fn -> {:rejected, refuse_ended(conn)} end,
        fn -> open(conn, opts) end
      )

    case opened do
      {:ok, attached_conn, removed_keys, message_pump_opts} ->
        run(attached_conn, removed_keys, leased_instance, message_pump_opts)

      # The process can outlive the stream, when a test calls the endpoint itself.
      {:rejected, rejected_conn} ->
        unsubscribe_from_lease_end(leased_instance)

        rejected_conn
    end
  end

  # Public so tests can exercise the registry attach + per-channel PubSub
  # subscribes without entering the blocking message-pump loop.
  @doc false
  @spec attach_validated_subscriptions(
          Plug.Conn.t(),
          [{{any, String.t()}, term | nil}],
          keyword
        ) :: Plug.Conn.t() | :stale
  def attach_validated_subscriptions(initial_conn, validated_bindings, opts \\ []) do
    conn = Plug.Conn.fetch_query_params(initial_conn)

    instance_id = conn.query_params["instance_id"]
    session_id = Session.get_session_id(conn)
    user_id = Session.get_user_id(conn)

    hand_over_wait_ms = Keyword.get(opts, :hand_over_wait_ms, @hand_over_wait_ms)

    {handed_over, revoked_keys_handed_over} =
      conn
      |> ask_for_hand_over(hand_over_wait_ms)
      |> drop_missed_kicks(instance_id, session_id, user_id)

    # The announce topics are joined by now, so a later kick comes as a message.
    revoked_keys =
      revoked_keys_handed_over ++ drop_missed_kicks(instance_id, session_id, user_id)

    if revoked_keys != [], do: send(self(), {:missed_kicks, revoked_keys})

    attach_result =
      SubscriptionRegistry.attach_connection(
        instance_id,
        session_id,
        user_id,
        self(),
        validated_bindings,
        parse_switch_number(conn.query_params["switch_number"]),
        handed_over,
        Keyword.get(opts, :checked_at)
      )

    case attach_result do
      :stale ->
        :stale

      validated_channels ->
        Enum.each(validated_channels, fn channel ->
          topic = Realtime.channel_topic(channel)
          Phoenix.PubSub.subscribe(Hologram.PubSub, topic)
        end)

        conn
    end
  end

  # Public so tests can exercise the pure refresh-list build without entering
  # the blocking message-pump loop.
  #
  # Each binding comes with the user who authorized it and the time its receipt is stamped with. That
  # isn't the current time: a removal this node hasn't heard of yet would then be older than the
  # receipt, and the handshake would accept it. How long the receipt lives goes by when the token is
  # signed, so it isn't shortened.
  @doc false
  @spec build_refresh_receipts(String.t(), %{{any, String.t()} => {term | nil, integer}}) ::
          [{any, String.t(), String.t()}]
  def build_refresh_receipts(instance_id, bindings) do
    Enum.map(bindings, fn {{channel, cid}, {authorizing_user_id, created_at}} ->
      token = Receipt.issue(channel, cid, instance_id, authorizing_user_id, created_at)
      {channel, cid, token}
    end)
  end

  # Caps the SSE process's heap so a slow consumer can't bloat the BEAM by
  # accumulating broadcasts in its mailbox. Depends on the default `:on_heap`
  # mailbox - do NOT switch the SSE process to `message_queue_data: :off_heap`
  # without revisiting this guard, since off-heap message data is not counted
  # against `:max_heap_size`.
  #
  # Sync frames reach the process encoded, as binaries too big for a process heap, and depend on
  # the opposite: shared binaries not counting against the cap, which is the VM's default
  # (`+hmaxib false`). Counted, a fill's frames would pass the cap again. The key that pins it,
  # `include_shared_binaries`, needs OTP 27.
  #
  # Public so tests can run a stream's work under the cap a stream runs under.
  @doc false
  @spec configure_backpressure_safety_net() :: :ok
  def configure_backpressure_safety_net do
    Process.flag(:max_heap_size, %{
      size: @max_heap_size_words,
      kill: true,
      error_logger: true
    })

    :ok
  end

  # Public so tests can exercise the identity-topic diff without entering the
  # blocking message-pump loop.
  @doc false
  @spec maybe_reconcile_identity_subs(:session | :user, term | nil, term | nil) :: :ok
  def maybe_reconcile_identity_subs(kind, old, new) when kind in [:session, :user] and old == new,
    do: :ok

  def maybe_reconcile_identity_subs(kind, nil, new) when kind in [:session, :user] do
    new_topic = Realtime.identity_topic(kind, new)
    Phoenix.PubSub.subscribe(Hologram.PubSub, new_topic)
  end

  def maybe_reconcile_identity_subs(kind, old, nil) when kind in [:session, :user] do
    old_topic = Realtime.identity_topic(kind, old)
    Phoenix.PubSub.unsubscribe(Hologram.PubSub, old_topic)
  end

  def maybe_reconcile_identity_subs(kind, old, new) when kind in [:session, :user] do
    old_topic = Realtime.identity_topic(kind, old)
    new_topic = Realtime.identity_topic(kind, new)

    Phoenix.PubSub.unsubscribe(Hologram.PubSub, old_topic)
    Phoenix.PubSub.subscribe(Hologram.PubSub, new_topic)
  end

  # Public so tests can exercise the announce-topic swap without entering the
  # blocking message-pump loop.
  @doc false
  @spec maybe_reconcile_session_announce_sub(term | nil, term | nil) :: :ok
  def maybe_reconcile_session_announce_sub(old, new) when old == new, do: :ok

  def maybe_reconcile_session_announce_sub(nil, new) do
    new_topic = Realtime.session_announce_topic(new)
    Phoenix.PubSub.subscribe(Hologram.PubSub, new_topic)
  end

  def maybe_reconcile_session_announce_sub(old, nil) do
    old_topic = Realtime.session_announce_topic(old)
    Phoenix.PubSub.unsubscribe(Hologram.PubSub, old_topic)
  end

  def maybe_reconcile_session_announce_sub(old, new) do
    old_topic = Realtime.session_announce_topic(old)
    new_topic = Realtime.session_announce_topic(new)

    Phoenix.PubSub.unsubscribe(Hologram.PubSub, old_topic)
    Phoenix.PubSub.subscribe(Hologram.PubSub, new_topic)
  end

  # Public so tests can exercise the announce-topic swap without entering the
  # blocking message-pump loop.
  @doc false
  @spec maybe_reconcile_user_announce_sub(term | nil, term | nil) :: :ok
  def maybe_reconcile_user_announce_sub(old, new) when old == new, do: :ok

  def maybe_reconcile_user_announce_sub(nil, new) do
    new_topic = Realtime.user_announce_topic(new)
    Phoenix.PubSub.subscribe(Hologram.PubSub, new_topic)
  end

  def maybe_reconcile_user_announce_sub(old, nil) do
    old_topic = Realtime.user_announce_topic(old)
    Phoenix.PubSub.unsubscribe(Hologram.PubSub, old_topic)
  end

  def maybe_reconcile_user_announce_sub(old, new) do
    old_topic = Realtime.user_announce_topic(old)
    new_topic = Realtime.user_announce_topic(new)

    Phoenix.PubSub.unsubscribe(Hologram.PubSub, old_topic)
    Phoenix.PubSub.subscribe(Hologram.PubSub, new_topic)
  end

  # Public so tests can exercise subscription wiring without entering the
  # blocking message-pump loop.
  @doc false
  @spec subscribe_to_announce_topics(Plug.Conn.t()) :: Plug.Conn.t()
  def subscribe_to_announce_topics(conn) do
    conn = Plug.Conn.fetch_query_params(conn)

    instance_id = conn.query_params["instance_id"]
    instance_topic = Realtime.instance_announce_topic(instance_id)
    Phoenix.PubSub.subscribe(Hologram.PubSub, instance_topic)

    session_id = Session.get_session_id(conn)
    session_topic = Realtime.session_announce_topic(session_id)
    Phoenix.PubSub.subscribe(Hologram.PubSub, session_topic)

    if user_id = Session.get_user_id(conn) do
      user_topic = Realtime.user_announce_topic(user_id)
      Phoenix.PubSub.subscribe(Hologram.PubSub, user_topic)
    end

    conn
  end

  # The server-specific half of the stream, picked from the conn so nothing needs
  # configuring. Bandit is matched by name only - Hologram doesn't depend on it.
  defp adapter_for(%Plug.Conn{adapter: {Bandit.Adapter, _state}}), do: Adapters.Bandit

  defp adapter_for(_conn), do: Adapters.Passive

  # The registry is local to a node, so when the client says this stream replaces another one and
  # there is no entry here, the other one can be on another node. It is asked for its entry, which
  # holds what the handshake's bindings may miss: a subscription added or dropped since the
  # handshake. Nil when there is nobody to ask, when no answer came in time, or when the entry is of
  # another session, which the other stream stays silent about.
  #
  # Asked after joining the announce topics, so that a change published from then on reaches this
  # stream too. An answer that comes too late is ignored by the pump, like any unknown message.
  #
  # The answer is given the time of the ask, taken before it's sent. The other stream can have a
  # kick waiting behind the ask, which it won't act on in the entry any more.
  defp ask_for_hand_over(conn, wait_ms) do
    instance_id = conn.query_params["instance_id"]
    session_id = Session.get_session_id(conn)

    if conn.query_params["replaces"] == "1" and
         SubscriptionRegistry.bindings_of(instance_id) == nil do
      ref = make_ref()
      topic = Realtime.instance_announce_topic(instance_id)

      message =
        {:hand_over, self(), ref, session_id, Session.get_user_id(conn)}

      asked_at = System.system_time(:millisecond)
      Phoenix.PubSub.broadcast_from(Hologram.PubSub, self(), topic, message)

      receive do
        {:handed_over, ^ref, handed_over} ->
          if SubscriptionRegistry.same_session?(handed_over, session_id) do
            Map.put(handed_over, :asked_at, asked_at)
          end
      after
        wait_ms -> nil
      end
    end
  end

  # Nil for a broadcast from a node on an earlier release, which sends no id
  # (see `Hologram.Realtime.publish/4`).
  defp broadcast_id([{:broadcast, id} | _excluded_identities]), do: id

  defp broadcast_id(_excluded_identities), do: nil

  defp claimed_identity(conn) do
    {
      conn.query_params["instance_id"],
      Session.get_session_id(conn),
      Session.get_user_id(conn)
    }
  end

  # Writes a broadcast for those of the given bindings that are of its channel, unless it excludes
  # one of the given identities.
  defp deliver_broadcast(
         conn,
         identities,
         bindings,
         channel,
         action_name,
         params,
         excluded_identities
       ) do
    if Enum.any?(identities, &(&1 in excluded_identities)) do
      {:cont, conn}
    else
      # One event per authorizing user, as each event names one owner.
      cids_by_authorizing_user_id =
        bindings
        |> Enum.filter(fn {{ch, _cid}, _user_id} -> ch == channel end)
        |> Enum.group_by(
          fn {_sub_key, authorizing_user_id} -> authorizing_user_id end,
          fn {{_channel, cid}, _user_id} -> cid end
        )

      broadcast_id = broadcast_id(excluded_identities)

      Enum.reduce_while(
        cids_by_authorizing_user_id,
        {:cont, conn},
        fn {authorizing_user_id, cids}, {:cont, acc_conn} ->
          result =
            dispatch_broadcast_to_cids(
              acc_conn,
              broadcast_id,
              authorizing_user_id,
              action_name,
              params,
              cids
            )

          {elem(result, 0), result}
        end
      )
    end
  end

  defp dispatch_broadcast_to_cids(
         conn,
         broadcast_id,
         authorizing_user_id,
         action_name,
         params,
         cids
       ) do
    id = System.unique_integer([:positive, :monotonic])

    chunk =
      encode_broadcast_envelope(id, broadcast_id, authorizing_user_id, action_name, params, cids)

    case Plug.Conn.chunk(conn, chunk) do
      {:ok, conn} -> {:cont, conn}
      {:error, _reason} -> {:halt, conn}
    end
  end

  # Drops the bindings whose removal this stream wasn't told of, as when the message was lost while the
  # nodes were cut off from each other, and signs new receipts for the others.
  defp dispatch_receipts_refresh(initial_conn, session_id, user_id) do
    conn = Plug.Conn.fetch_query_params(initial_conn)
    instance_id = conn.query_params["instance_id"]

    bindings = own_watched_bindings(conn, instance_id, session_id)

    # Read before the check, so that every tombstone found here was judged by it. The receipts are
    # signed past these, which would undo a removal made between the two the other way round.
    tombstone_times = past_tombstone_times(bindings, instance_id, session_id)

    # Without the wait, a removal made right after the check could get the same millisecond as one of
    # those tombstones, and the receipt would outlive it. The cases that are left are listed in
    # `Hologram.Controller.check_subscriptions/3`.
    now = System.system_time(:millisecond)
    if Enum.any?(tombstone_times, fn {_key, time} -> time > now end), do: Process.sleep(1)

    user_since = SubscriptionRegistry.user_since_of(instance_id, user_id)
    revoked = filter_revoked(bindings, user_since, instance_id, session_id, user_id)
    dropped_keys = drop_revoked(instance_id, revoked)

    with {:cont, conn} <- emit_sub_receipt_drops(conn, dropped_keys) do
      if length(dropped_keys) < map_size(revoked) do
        # One was made again since the read. Its new time can still be older than the removal, when
        # it was worked out before the removal came, so it's checked again.
        dispatch_receipts_refresh(conn, session_id, user_id)
      else
        # The tombstone of a dropped one isn't signed past: when it's made again, the new time says
        # whether the tombstone still counts.
        outlived_times = Map.drop(tombstone_times, dropped_keys)
        emit_refreshed_receipts(conn, instance_id, session_id, outlived_times)
      end
    end
  end

  # The loop a superseded stream ends with, until `:superseded_drain_over` arrives or the client
  # goes (see process_drain_message/4).
  defp drain(conn, session_id, user_id, opts) do
    result = process_drain_message(conn, session_id, user_id, opts)
    opts = Keyword.delete(opts, :first_message)

    case result do
      {:cont, conn} ->
        drain(conn, session_id, user_id, opts)

      {:cont, conn, new_session_id, new_user_id, filter} ->
        drain(conn, new_session_id, new_user_id, Keyword.put(opts, :drain_filter, filter))

      {:halt, conn} ->
        conn
    end
  end

  defp drop_keys_and_emit(conn, _instance_id, []), do: {:cont, conn}

  defp drop_keys_and_emit(conn, instance_id, keys) do
    {_actually_dropped, zero_crossing_channels} =
      SubscriptionRegistry.drop_keys(instance_id, keys)

    Enum.each(zero_crossing_channels, fn channel ->
      topic = Realtime.channel_topic(channel)
      Phoenix.PubSub.unsubscribe(Hologram.PubSub, topic)
    end)

    emit_sub_receipt_drops(conn, keys)
  end

  # Drops the withheld bindings whose keys match, for a stream that drains with the entry still on
  # this node, and has the client drop their receipts (see process_drain_message/4). What it handed
  # over is with the new stream, which finds the kick by itself (see ask_for_hand_over/2).
  defp drop_kicked_withheld(conn, nil = _handed_over, session_id, matches?) do
    conn = Plug.Conn.fetch_query_params(conn)
    instance_id = conn.query_params["instance_id"]

    if entry_taken?(conn, session_id) do
      {:cont, conn}
    else
      kicked =
        instance_id
        |> SubscriptionRegistry.withheld_bindings_of()
        |> Map.filter(fn {key, _owner_and_times} -> matches?.(key) end)

      emit_sub_receipt_drops(conn, drop_revoked(instance_id, kicked))
    end
  end

  defp drop_kicked_withheld(conn, _handed_over, _session_id, _matches?), do: {:cont, conn}

  # Drops the bindings of the given user, or of nobody, that were removed while no stream acted on it,
  # from the entry here, and returns their keys. Any of them can have missed a removal. The message can
  # be lost while the nodes are cut off from each other, or wait at a stream that is replaced before it
  # reads it. And a stream isn't on the announce topic of a user it doesn't know of.
  #
  # Decided by filter_revoked/5. Checked in the stream's process rather than the registry's, as the
  # tombstone keys are of the calling process's database instance.
  #
  # An entry of another session is left alone, as nothing of it goes to the given user's stream.
  defp drop_missed_kicks(instance_id, session_id, user_id) do
    if SubscriptionRegistry.of_another_session?(instance_id, self(), session_id) do
      []
    else
      bindings = SubscriptionRegistry.timed_bindings_of(instance_id)
      user_since = SubscriptionRegistry.user_since_of(instance_id, user_id)
      revoked = filter_revoked(bindings, user_since, instance_id, session_id, user_id)

      drop_revoked(instance_id, revoked)
    end
  end

  # The same for what another node hands over. Returns it without the removed bindings, and their
  # keys.
  defp drop_missed_kicks(nil = _handed_over, _instance_id, _session_id, _user_id),
    do: {nil, []}

  defp drop_missed_kicks(handed_over, instance_id, session_id, user_id) do
    user_since = SubscriptionRegistry.user_since(handed_over, user_id)

    keys =
      handed_over
      |> SubscriptionRegistry.timed_bindings()
      |> filter_revoked(user_since, instance_id, session_id, user_id)
      |> Map.keys()

    {%{handed_over | bindings: Map.drop(handed_over.bindings, keys)}, keys}
  end

  # Most changes of user revoke nothing, so the registry's process is spared the call.
  defp drop_revoked(_instance_id, revoked) when map_size(revoked) == 0, do: []

  defp drop_revoked(instance_id, revoked),
    do: SubscriptionRegistry.drop_revoked(instance_id, revoked)

  # Signs new receipts for the bindings the entry has now, each past the time given for its key. They
  # are read again here, for the times of the ones made again since the check.
  defp emit_refreshed_receipts(conn, instance_id, session_id, outlived_times) do
    bindings =
      conn
      |> own_watched_bindings(instance_id, session_id)
      |> Map.new(fn {key, {owner_id, made_at, _silent_from}} ->
        {key, {owner_id, max(made_at, Map.get(outlived_times, key, made_at))}}
      end)

    emit_sub_receipt_refreshes(conn, instance_id, bindings)
  end

  defp emit_sub_receipt_drops(conn, []), do: {:cont, conn}

  # The keys are kept for the life of the stream (see renew_dropped_receipts/4).
  defp emit_sub_receipt_drops(conn, keys) do
    id = System.unique_integer([:positive, :monotonic])
    chunk_data = encode_drop_sub_receipts_envelope(id, keys)

    case Plug.Conn.chunk(conn, chunk_data) do
      {:ok, conn} -> {:cont, put_dropped_sub_keys(conn, keys)}
      {:error, _reason} -> {:halt, conn}
    end
  end

  defp emit_sub_receipt_refreshes(conn, _instance_id, bindings) when map_size(bindings) == 0,
    do: {:cont, conn}

  defp emit_sub_receipt_refreshes(conn, instance_id, bindings) do
    receipts = build_refresh_receipts(instance_id, bindings)
    id = System.unique_integer([:positive, :monotonic])

    case Plug.Conn.chunk(conn, encode_refresh_sub_receipts_envelope(id, receipts)) do
      {:ok, conn} -> {:cont, conn}
      {:error, _reason} -> {:halt, conn}
    end
  end

  # Nothing when a stream of another session took the entry over. Checked after the reads, as that can
  # happen between them.
  defp entry_bindings_and_identities(conn, instance_id, session_id) do
    bindings = SubscriptionRegistry.deliverable_bindings_of(instance_id)
    identities = entry_identities(instance_id)

    if entry_taken?(conn, session_id), do: {%{}, []}, else: {bindings, identities}
  end

  defp entry_identities(instance_id) do
    case SubscriptionRegistry.identity_of(instance_id) do
      {session_id, user_id} -> own_identities(instance_id, session_id, user_id)
      nil -> []
    end
  end

  # Whether a stream of another session took the tab's entry over, so nothing in it is this stream's.
  defp entry_taken?(initial_conn, session_id) do
    conn = Plug.Conn.fetch_query_params(initial_conn)

    SubscriptionRegistry.of_another_session?(conn.query_params["instance_id"], self(), session_id)
  end

  # The bindings of the given user, or of nobody, that were removed at or after the time they were
  # made. An older tombstone says nothing, as a subscribe made by a command doesn't remove it. Neither
  # does the one of a command's delete (see `Tombstone.revoked?/4`): it's stamped after the delete is
  # applied, so a subscription made again in between looks older than it.
  #
  # A binding silent for longer than a tombstone lives counts as removed too: nobody can tell any more,
  # and a receipt that old is refused as well.
  #
  # A removal of the user counts for a binding authorized with no user as well, as the message of one
  # drops it, but only from `user_since` on, the time the user became known. It's nil when the entry's
  # user is still another one, and no such removal counts then.
  defp filter_revoked(bindings, user_since, instance_id, session_id, user_id) do
    oldest_tombstone_at = System.system_time(:millisecond) - Tombstone.tombstone_ttl_ms()

    Map.filter(bindings, fn {key, {owner_id, made_at, silent_from}} ->
      owner_id in [nil, user_id] and
        ((silent_from != nil and silent_from < oldest_tombstone_at) or
           Tombstone.revoked?(key, own_identities(instance_id, session_id, owner_id), made_at) or
           (owner_id == nil and user_id != nil and user_since != nil and
              Tombstone.revoked?(key, [{:user, user_id}], max(made_at, user_since))))
    end)
  end

  # Whether a draining stream leaves the binding out (see new_drain_filter/0).
  defp filtered_out?(filter, {{channel, _cid} = key, authorizing_user_id}) do
    channel in filter.dropped_channels or
      key in filter.dropped_keys or
      (filter.page_keys != nil and key not in filter.page_keys) or
      (filter.user != :any and authorizing_user_id != nil and
         filter.user != {:only, authorizing_user_id})
  end

  # A subscription added while the ask waited in the mailbox is among the bindings handed over, but
  # the registry's message about its channel is behind the ask, where the drain would throw it away.
  # The registry sent every such message before it answered the hand-over, so all of them are here.
  defp follow_pending_channel_changes do
    receive do
      {:sub, channel} ->
        Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.channel_topic(channel))
        follow_pending_channel_changes()

      {:unsub, channel} ->
        Phoenix.PubSub.unsubscribe(Hologram.PubSub, Realtime.channel_topic(channel))
        follow_pending_channel_changes()
    after
      0 -> :ok
    end
  end

  # A session runs what its client asks only once the fill or the catch-up ended, and one request
  # after another, so a client sending faster than that would pile them up in its session for as
  # long as it liked. A stream whose session has too much to run ends, and the session with it.
  defp forward_sync_request(conn, session, token, request) do
    waiting_conn = put_waiting_sync_size(conn, session, SyncRequest.size(request))
    {_session, waiting_size} = waiting_conn.assigns.hologram_sync_waiting

    if waiting_size > @max_waiting_sync_size do
      {:halt, conn}
    else
      send(session, {:sync_request, token, request})

      {:cont, waiting_conn}
    end
  end

  defp handle_adapter_message(conn, adapter, message) do
    case adapter.handle_message(conn, message) do
      {:cont, conn} -> {:cont, conn}
      :closed -> {:halt, conn}
    end
  end

  # The announce topics of the new identity, without leaving the ones of the old.
  defp join_announce_topics_of({session_id, user_id}, {new_session_id, new_user_id}) do
    if new_session_id != session_id,
      do: maybe_reconcile_session_announce_sub(nil, new_session_id)

    if new_user_id != user_id, do: maybe_reconcile_user_announce_sub(nil, new_user_id)

    :ok
  end

  defp known_switch_number(instance_id, nil = _handed_over),
    do: SubscriptionRegistry.switch_number_of(instance_id)

  defp known_switch_number(_instance_id, handed_over), do: handed_over.switch_number

  # Returns the instance the stream uses when it's leased to a test, also once the lease has ended, else
  # nil. It's always nil anywhere but in a test run.
  defp leased_instance do
    if Store.running?() do
      case Instance.peek() do
        %Instance{id: nil} -> nil
        instance -> instance
      end
    end
  end

  # A store that has stopped, as it does at the end of a test run, has no leases any more.
  defp lease_over?(instance), do: not Store.running?() or Store.ending?(instance.id)

  # A stream of another session took the entry over, and the message that tells this stream of it is
  # further back in the mailbox, or about to come. It's acted on now, and the message at hand is the
  # first one of the drain, so a removal that came before a broadcast still counts for it.
  #
  # The message never comes when the registry restarted and forgot this stream before the other one
  # attached. The stream ends then, as it has no entry left to deliver by.
  defp leave_taken_entry(message, conn, session_id, user_id, opts) do
    close_message =
      receive do
        {:close, _reason} = close_message -> close_message
      after
        Keyword.get(opts, :close_message_timeout_ms, @close_message_timeout_ms) ->
          {:close, :entry_taken}
      end

    case handle_message(close_message, conn, session_id, user_id, opts) do
      {:drain, conn} -> {:drain, conn, nil, message}
      {:drain, conn, handed_over} -> {:drain, conn, handed_over, message}
      {:halt, conn} -> {:halt, conn}
    end
  end

  # Test-only seam. Holds the stream open before it attaches, so a test can put a
  # command on the wire while the instance still has no registry entry - the boot-time
  # race a subscription declared from a command has to survive. That race is otherwise
  # unreproducible over a local loop, where the attach reliably wins.
  #
  # Scoped by cookie rather than application env so concurrently running test files
  # cannot disturb each other, and gated on the host app opting in so a client can
  # never slow its own attach in production.
  defp maybe_delay_attach(initial_conn) do
    if Application.get_env(:hologram, :__sse_test_seams_enabled__, false) do
      conn = Plug.Conn.fetch_cookies(initial_conn)

      with value when is_binary(value) <- conn.cookies[@attach_delay_cookie],
           {delay_ms, ""} when delay_ms > 0 <- Integer.parse(value) do
        Process.sleep(delay_ms)
      end

      conn
    else
      initial_conn
    end
  end

  # Test-only seam. Holds the stream before it subscribes to the announce topics, so a
  # test can reproduce a stream whose request carried the previous cookie and that
  # subscribes only after the server announced a change of user: such a stream runs as
  # the previous user and never hears of the change. Scoped and gated the same way as
  # maybe_delay_attach/1.
  defp maybe_delay_subscribe(initial_conn) do
    if Application.get_env(:hologram, :__sse_test_seams_enabled__, false) do
      conn = Plug.Conn.fetch_cookies(initial_conn)

      with value when is_binary(value) <- conn.cookies[@subscribe_delay_cookie],
           {delay_ms, ""} when delay_ms > 0 <- Integer.parse(value) do
        Process.sleep(delay_ms)
      end

      conn
    else
      initial_conn
    end
  end

  defp maybe_drop_identity_change_bindings(conn, _instance_id, user_id, user_id),
    do: {:cont, conn}

  defp maybe_drop_identity_change_bindings(conn, instance_id, _old_user_id, new_user_id) do
    {dropped_keys, zero_crossing_channels} =
      SubscriptionRegistry.drop_for_identity_change(instance_id, self(), new_user_id)

    Enum.each(zero_crossing_channels, fn channel ->
      topic = Realtime.channel_topic(channel)
      Phoenix.PubSub.unsubscribe(Hologram.PubSub, topic)
    end)

    emit_sub_receipt_drops(conn, dropped_keys)
  end

  defp maybe_send_resync(nil), do: :ok

  defp maybe_send_resync(reason) do
    send(self(), {:sync_resync, reason})

    :ok
  end

  # Remembered on the stream once sent, so the greeting a later start reads names the rules the
  # client holds now (see greeting/1).
  defp maybe_send_rules(conn, _policy_digest, nil = _rules), do: conn

  defp maybe_send_rules(conn, policy_digest, rules) do
    send(self(), {:sync_rules, policy_digest, rules})

    Plug.Conn.assign(conn, :hologram_sync_policy_digest, policy_digest)
  end

  # The session ids are handed back unchanged: only the sync session moves.
  defp maybe_start_held_sync(conn, session_id, user_id, {:held, resume?}) do
    {conn, sync_session} = start_syncing(conn, user_id, resume?)

    {:cont, conn, session_id, user_id, sync_session}
  end

  defp maybe_start_held_sync(conn, _session_id, _user_id, _sync_session), do: {:cont, conn}

  # Live reload runs in dev only, so nothing publishes on the topic elsewhere except a test,
  # which is why test streams listen too: the feature tests reload tabs this way.
  #
  # The outcome of the last live reload is asked for once subscribed, since a broadcast reaches
  # only the streams attached when it is sent: a tab reloaded while a live reload was still
  # building, or one reconnecting, would otherwise miss the compilation error, or keep one a
  # later live reload compiled past. A change to the app's assets or to the bundles every tab may
  # hold, or a rebuild of a page the tab rendered, that the tab missed is asked for too,
  # since the tab would otherwise keep the ones it loaded.
  defp maybe_subscribe_to_live_reload(conn) do
    if Hologram.env() in [:dev, :test] do
      Phoenix.PubSub.subscribe(Hologram.PubSub, "hologram_live_reload")
      LiveReload.replay_outcome(self())
      LiveReload.replay_asset_change(self(), conn.query_params["instance_id"])
    end

    conn
  end

  defp message_pump(conn, session_id, user_id, opts) do
    case process_message(conn, session_id, user_id, opts) do
      {:cont, conn} ->
        message_pump(conn, session_id, user_id, opts)

      # A change of identity replaces the sync session as well as naming who the client now is,
      # so what the next turn is handed has to carry the new one.
      {:cont, conn, new_session_id, new_user_id, new_sync_session} ->
        opts = Keyword.put(opts, :sync_session, new_sync_session)

        message_pump(conn, new_session_id, new_user_id, opts)

      {:drain, conn} ->
        start_drain(conn, session_id, user_id, opts)

      {:drain, conn, handed_over} ->
        start_drain(conn, session_id, user_id, [{:handed_over, handed_over} | opts])

      {:drain, conn, handed_over, message} ->
        opts = [{:handed_over, handed_over}, {:first_message, message} | opts]

        start_drain(conn, session_id, user_id, opts)

      {:halt, conn} ->
        conn
    end
  end

  # Redeems the handshake and attaches the stream. Returns the conn to stream on, the keys of the
  # bindings removed meanwhile and the pump's options, or the conn of a stream that was rejected.
  defp open(conn, opts) do
    handshake_id = conn.query_params["handshake_id"]

    server_wait_ms =
      Keyword.get(opts, :server_wait_ms, Handshake.server_wait_ms())

    claimed = claimed_identity(conn)

    case Handshake.redeem(handshake_id, server_wait_ms) do
      {:ok, validated_bindings, ^claimed, checked_at} ->
        configure_backpressure_safety_net()

        heartbeat_interval_ms =
          Keyword.get(opts, :heartbeat_interval_ms, heartbeat_interval_ms(conn))

        receipts_refresh_interval_ms =
          Keyword.get(opts, :receipts_refresh_interval_ms, @receipts_refresh_interval_ms)

        schedule_heartbeat(heartbeat_interval_ms)
        schedule_receipts_refresh(receipts_refresh_interval_ms)

        message_pump_opts = [
          adapter: adapter_for(conn),
          heartbeat_interval_ms: heartbeat_interval_ms,
          receipts_refresh_interval_ms: receipts_refresh_interval_ms,
          superseded_drain_ms: Keyword.get(opts, :superseded_drain_ms, @superseded_drain_ms)
        ]

        # Announce topics are joined before the registry attach, so the window between
        # the connection becoming discoverable and this process listening does not
        # exist. Anything published in the meantime waits in the mailbox and is applied
        # once the pump starts, by which point the attach has folded in the handshake's
        # own bindings.
        listening_conn =
          conn
          |> maybe_subscribe_to_live_reload()
          |> maybe_delay_subscribe()
          |> subscribe_to_announce_topics()
          |> maybe_delay_attach()

        # A removal published before the topics were joined is in no mailbox, so it's looked up,
        # which has to come after the joining.
        {kept_bindings, removed_keys} =
          split_removed_bindings(validated_bindings, claimed, checked_at)

        attach_opts = Keyword.put(opts, :checked_at, checked_at)

        case attach_validated_subscriptions(listening_conn, kept_bindings, attach_opts) do
          # The client does a new handshake then, with the receipts of the page it shows now. The
          # process has joined topics by now, so it doesn't serve the connection's next request.
          :stale ->
            rejected_conn =
              listening_conn
              |> close_after_stream()
              |> reject_4xx("Handshake older than the last page switch")

            {:rejected, rejected_conn}

          attached_conn ->
            {:ok, attached_conn, removed_keys, message_pump_opts}
        end

      :error ->
        {:rejected, reject_4xx(conn, "Handshake redemption failed")}

      {:ok, _bindings, _stashed, _checked_at} ->
        {:rejected, reject_4xx(conn, "Handshake identity mismatch")}
    end
  end

  # What the client says about its own sync arrives on the stream's own request rather than
  # through the handshake stash: the page is its claim either way (what it names decides which
  # types fill first, never what it may see of them), and the stash is a flat tuple gossiped
  # between nodes, which is not a shape to grow for a claim that needs no protecting.
  # A client arriving for the first time holds nothing and is simply filled. One coming back is
  # either told what it missed, or told to let go of what it holds - and is then filled the same
  # way a first arrival is. Deciding it here rather than in the session puts the answer beside the
  # reload notice it stands next to, both sent before the session's first frame.
  #
  # Asked without reading what the client missed (see `Hologram.Sync.Catchup.check/4`): a wave of
  # clients coming back after a deploy asks this once each, all at once, before any of them waits
  # its turn to be caught up. A few indexed statements, so on the app's own pool rather than
  # queued behind the fills and catch-ups on sync's.
  #
  # Answers whether the pool refused the check, and the reason the client resyncs, nil for none.
  #
  # That pool can be too busy to take the check, and the stream can't wait long for it: it sends no
  # heartbeat until it starts pumping. So a check the pool turns away answers no reason, and the
  # client resumes from its cursor: the session's own gap read, on sync's pool once its turn comes,
  # answers the same doors, and has the stream fill it again from nothing when it can't be caught up.
  # A pool that's down exits rather than raises, and stays a crash: it is the supervisor's to
  # restart, where an overloaded pool is a moment to wait out.
  defp check_place(cursor, cursor_digest, types_digest, rebuild_seq) do
    case Catchup.check(cursor, cursor_digest, types_digest, rebuild_seq) do
      :ok -> {false, nil}
      {:full_resync, reason} -> {false, reason}
    end
  rescue
    error in DBConnection.ConnectionError ->
      warn_start_read_refused("catch-up check", error)

      {true, nil}
  end

  # Nothing is said once the lease of the stream's test database is over: the pool is stopped then, and
  # the warning would land in the log of a test that runs beside it.
  defp warn_read_refused(what, error) do
    unless own_lease_over?() do
      Logger.warning("Hologram: the database pool turned away #{what}: " <> first_line(error))
    end
  end

  defp warn_start_read_refused(what, error) do
    warn_read_refused(
      "a sync stream's #{what} as it started, so its session reads it once its turn comes",
      error
    )
  end

  # A pool's refusal explains itself over several lines, and a wave of refused starts logs one
  # warning each: the first line says what happened.
  defp first_line(error) do
    error
    |> Exception.message()
    |> String.split("\n", parts: 2)
    |> hd()
    |> String.trim()
  end

  # The first millisecond past the newest tombstone of each of the given bindings, for the ones that
  # have one, by what the handshake refuses a receipt of the binding for.
  defp past_tombstone_times(bindings, instance_id, session_id) do
    for {key, {owner_id, _made_at, _silent_from}} <- bindings,
        removed_at = Tombstone.newest(key, own_identities(instance_id, session_id, owner_id)),
        into: %{},
        do: {key, removed_at + 1}
  end

  defp own_identities(instance_id, session_id, user_id) do
    base = [{:instance, instance_id}, {:session, session_id}]

    case user_id do
      nil -> base
      user_id -> [{:user, user_id} | base]
    end
  end

  # The id of the last grant the client had heard of on this stream, nil when the request names no last
  # grant. The client names a stream once it has opened. So a request that names another one was sent
  # before the client heard anything on this one, and 0 counts every grant made here as unheard. The
  # other way round, a superseded stream can take a request that names the one after it, and must leave
  # that one's grants alone.
  defp own_last_grant_id(_conn, nil), do: nil

  defp own_last_grant_id(conn, {handshake_id, last_grant_id}) do
    if conn.query_params["handshake_id"] == handshake_id, do: last_grant_id, else: 0
  end

  # Whether the lease of the database this stream uses is over, false when it uses no leased one.
  defp own_lease_over? do
    leased_instance = leased_instance()

    leased_instance != nil and lease_over?(leased_instance)
  end

  # Without the ones of users this stream isn't told the kicks of. Nothing when a stream of another
  # session took the entry over. Checked after the read, as that can happen before it.
  defp own_watched_bindings(conn, instance_id, session_id) do
    bindings = SubscriptionRegistry.watched_bindings_of(instance_id)

    if entry_taken?(conn, session_id), do: %{}, else: bindings
  end

  defp put_dropped_sub_keys(conn, keys) do
    dropped_keys = Map.get(conn.assigns, :hologram_dropped_sub_keys, MapSet.new())

    Plug.Conn.assign(conn, :hologram_dropped_sub_keys, Enum.into(keys, dropped_keys))
  end

  # Kept beside the session it is of: one replaced on a change of identity takes its requests with
  # it.
  defp put_waiting_sync_size(conn, session, added_size) do
    waiting_size =
      case conn.assigns[:hologram_sync_waiting] do
        {^session, size} -> size
        _none_of_this_session -> 0
      end

    Plug.Conn.assign(conn, :hologram_sync_waiting, {session, waiting_size + added_size})
  end

  defp maybe_send_removed_while_opening([]), do: :ok

  # Called this late so that the message is handled after everything queued while the stream opened.
  # A switch or a grant among that can bind a removed key again, with a receipt the client has to
  # keep.
  defp maybe_send_removed_while_opening(removed_keys) do
    send(self(), {:emit_removed_while_opening, removed_keys})
    :ok
  end

  # Answers a stream whose test ended while it was opening, as the router answers a request of such a
  # test. The process may have joined topics by now, so it doesn't serve the connection's next request.
  defp refuse_ended(conn) do
    conn
    |> close_after_stream()
    |> Plug.Conn.send_resp(503, "The test this request was made for has ended")
    |> Plug.Conn.halt()
  end

  # Sends new receipts for the subscriptions a command or a page of the given user just made, given as
  # `{sub_key, valid_from}` pairs, whose earlier receipts this stream told the client to drop. The
  # client deletes a receipt by its key, and it can get the one of the new binding, in the answer to the
  # command or the page, before it handles the drop, which then takes that one. The events of a stream
  # arrive in order, so the receipt sent here always comes after the drop.
  #
  # A renewed key still counts as dropped: commands can delete it and add it again while the drop is on
  # its way.
  #
  # The subscriptions were checked for removals, but the binding found here can be of a command that
  # nobody checked yet: one that started before a removal which came after that check, and made the
  # subscription again. So a binding of another user is left out, and so is a key removed since its
  # time. That's checked after the bindings are read, so that it finds the removal behind any of them
  # that this node knows of. One it can miss is a removal of the key under another identity that the
  # command's node hadn't heard of and that is older than the command's own removal of the key, as
  # `valid_from` is past the latter. The answer to the command carries a valid receipt then too.
  #
  # Nothing when a stream of another session took the entry over. Checked after the read too, as that
  # can happen before it.
  defp renew_dropped_receipts(conn, session_id, subscriptions, authorizing_user_id) do
    dropped_keys = Map.get(conn.assigns, :hologram_dropped_sub_keys, MapSet.new())

    valid_from_times =
      for {key, valid_from} <- subscriptions,
          key in dropped_keys,
          into: %{},
          do: {key, valid_from}

    instance_id = conn.query_params["instance_id"]
    identities = own_identities(instance_id, session_id, authorizing_user_id)

    # Each receipt is signed past these, as a command's delete made before the binding can have a later
    # time than it. They are read before the bindings, so that the delete behind any of them is not of a
    # binding found here, and before the check, so that it judges every removal among them that
    # `Tombstone.revoked?/4` can tell from a command's delete.
    outlived_times =
      for {key, _valid_from} <- valid_from_times,
          removed_at = Tombstone.newest(key, identities),
          into: %{},
          do: {key, removed_at + 1}

    # As in dispatch_receipts_refresh/3.
    now = System.system_time(:millisecond)
    if Enum.any?(outlived_times, fn {_key, time} -> time > now end), do: Process.sleep(1)

    bindings =
      for {key, {^authorizing_user_id, made_at, _silent_from}} <-
            SubscriptionRegistry.timed_bindings_of(instance_id),
          valid_from = valid_from_times[key],
          not Tombstone.revoked?(key, identities, valid_from),
          into: %{},
          do: {key, {authorizing_user_id, max(made_at, Map.get(outlived_times, key, made_at))}}

    if bindings == %{} or entry_taken?(conn, session_id) do
      {:cont, conn}
    else
      emit_sub_receipt_refreshes(conn, instance_id, bindings)
    end
  end

  # The bindings of the given keys that have another owner than in the given prior bindings, each with
  # its owner and the time it was made at. The ones of a user the stream doesn't know yet count too, as
  # with a page whose run logs the user in. Nothing when a stream of another session took the entry
  # over. Checked after the read, as that can happen before it.
  defp reowned_bindings(conn, session_id, sub_keys, prior_bindings) do
    timed_bindings = SubscriptionRegistry.timed_bindings_of(conn.query_params["instance_id"])

    if entry_taken?(conn, session_id) do
      %{}
    else
      for sub_key <- sub_keys,
          {:ok, prior_owner_id} <- [Map.fetch(prior_bindings, sub_key)],
          {:ok, {owner_id, made_at, _silent_from}} <- [Map.fetch(timed_bindings, sub_key)],
          owner_id != prior_owner_id,
          into: %{},
          do: {sub_key, {owner_id, made_at}}
    end
  end

  # sobelow_skip ["XSS.SendResp"]
  defp reject_4xx(conn, message) do
    conn
    |> Plug.Conn.send_resp(400, message)
    |> Plug.Conn.halt()
  end

  # In a test run a stream that belongs to no test has no database to sync from, and the handshake can
  # read it as well. A sandbox's rows are never committed, so nothing of them would be synced.
  defp check_start(%{data_model_digest: _data_model_digest} = greeting) do
    cond do
      Instance.refused?() ->
        warn_unowned()

        :no_sync

      Instance.sandbox?() ->
        :no_sync

      true ->
        check_handshake(greeting)
    end
  end

  defp check_start(greeting), do: check_handshake(greeting)

  # A page this build has never compiled stays the string it arrived as, which names no page types
  # and leaves the client filled in the build's order rather than with an error.
  defp page_module(page) do
    String.to_existing_atom("Elixir." <> page)
  rescue
    ArgumentError -> page
  end

  # The entity types a bundle names, or those of them it syncs lazily, as a frame spells them, and
  # an empty list for a bundle naming none. Nil when the greeting doesn't say: a bundle built before
  # bundles named them, one whose list is too long to carry, or a value that isn't one string.
  defp parse_synced_types(nil), do: nil

  defp parse_synced_types(""), do: []

  defp parse_synced_types(labels) when is_binary(labels), do: String.split(labels, ",")

  defp parse_synced_types(_not_a_list), do: nil

  defp parse_protocol_version(protocol_version) do
    case Integer.parse(protocol_version) do
      {version, ""} -> version
      _not_a_version -> protocol_version
    end
  end

  defp parse_switch_number(switch_number) when is_binary(switch_number) do
    case Integer.parse(switch_number) do
      {number, ""} -> number
      _not_an_integer -> nil
    end
  end

  defp parse_switch_number(_not_a_string), do: nil

  defp reconcile_identity_topics({session_id, user_id}, {new_session_id, new_user_id}) do
    maybe_reconcile_identity_subs(:session, session_id, new_session_id)
    maybe_reconcile_session_announce_sub(session_id, new_session_id)
    maybe_reconcile_identity_subs(:user, user_id, new_user_id)
    maybe_reconcile_user_announce_sub(user_id, new_user_id)
  end

  # Runs an attached stream until it ends.
  defp run(attached_conn, removed_keys, leased_instance, opts) do
    {_instance_id, session_id, user_id} = claimed_identity(attached_conn)

    streaming_conn =
      attached_conn
      |> prepare()
      |> watch_client(opts[:adapter])

    synced =
      unless_lease_over(
        leased_instance,
        fn -> :lease_over end,
        fn -> start_syncing(streaming_conn, user_id) end
      )

    case synced do
      # Ended quietly, as the pump answers a close.
      :lease_over ->
        streaming_conn

      {conn, sync_session} ->
        # The pump would handle what came before the close first, and that can need the database.
        if leased_instance != nil and lease_over?(leased_instance) do
          stop_sync_session_and_wait(sync_session)

          conn
        else
          maybe_send_removed_while_opening(removed_keys)

          message_pump(conn, session_id, user_id, [{:sync_session, sync_session} | opts])
        end
    end
  end

  defp schedule_heartbeat(heartbeat_interval_ms) do
    Process.send_after(self(), :heartbeat, heartbeat_interval_ms)
  end

  defp schedule_receipts_refresh(interval_ms) do
    Process.send_after(self(), :refresh_receipts, interval_ms)
  end

  defp start_drain(conn, session_id, user_id, opts) do
    Process.send_after(self(), :superseded_drain_over, opts[:superseded_drain_ms])

    drain(conn, session_id, user_id, opts)
  end

  # Ahead of anything the session sends: the rules first, so the client answers by the rules the
  # rows that follow were judged under from the first render they reach, then the instruction to
  # let go of what it holds, when it has to.
  defp start_session(conn, greeting, user_id, page, policy_digest, start) do
    conn = maybe_send_rules(conn, policy_digest, start.rules)
    :ok = maybe_send_resync(start.resync_reason)

    replica_id = verified_replica_id(greeting, conn, user_id)
    connection = %{applied_seq: start_applied_seq(start, replica_id), replica_id: replica_id}

    # The lease can have ended during the reads, which answer also when the pool refuses them. A session
    # would crash then, as its unit stops.
    if own_lease_over?() do
      send(self(), {:close, :lease_ended})

      {conn, nil}
    else
      {:ok, session} =
        user_id
        |> sync_session_opts(page, start, connection)
        |> SyncSession.start_link()

      {conn, session}
    end
  end

  # Splits the handshake's bindings into the ones to attach and the keys of the ones removed since the
  # handshake began to check their receipts. The handshake judged the removals it had heard of before
  # that itself.
  #
  # The plain tombstones count here, unlike in switch_subscriptions/6: what the handshake checked is
  # for the page the tab shows, so a command's delete is about it too. A removal of the user counts
  # for a binding authorized with no user as well, as the drop it asks for does once the stream listens.
  defp split_removed_bindings(
         validated_bindings,
         {instance_id, session_id, user_id},
         checked_at
       ) do
    identities = own_identities(instance_id, session_id, user_id)

    {removed, kept} =
      Enum.split_with(validated_bindings, fn {sub_key, _authorizing_user_id} ->
        removed_at = Tombstone.newest(sub_key, identities)

        removed_at != nil and removed_at >= checked_at
      end)

    {kept, Enum.map(removed, fn {sub_key, _authorizing_user_id} -> sub_key end)}
  end

  # The session is linked, and it watches the stream as well, so it goes when the connection does -
  # a link alone takes nothing down over HTTP/2, where the stream's process ends normally (see
  # `Hologram.Sync.Outbox`). What a client holds is only worth keeping while there is a client to
  # tell about it. Handed back so the connection can
  # reach it later: who the client IS can change while the stream stays open, and the session
  # decides what that client may see.
  #
  # `resume?` is false for a client being filled again from nothing, which is what a change of
  # identity leaves it needing - the place it named belongs to a store it has been told to drop.
  # `reads_applied_seq?` is false for a session to read how far the replica's batches are applied
  # itself (see `start_applied_seq/2`).
  defp start_syncing(conn, user_id, resume? \\ true, reads_applied_seq? \\ true) do
    greeting = greeting(conn)

    case check_start(greeting) do
      # The rules the handshake compared the client's with are the ones this session judges rows
      # by, named for the frame handing them over by the policy digest the handshake read. The door
      # a returning client passes and the places the session hands over name them by the cursor
      # digest `read_sync_start/6` reads once: read again for each, a live reload between two reads
      # could let a client resume under the old rules and be handed places vouching for the new
      # ones. Both digests are asked for once more after the start reads, as a check that nothing
      # moved them.
      {:sync, page, cursor, policy_digest, stale_rules?, serving} ->
        case read_sync_start(cursor, user_id, policy_digest, stale_rules?, resume?, serving) do
          {:ok, start} ->
            start = Map.put(start, :reads_applied_seq?, reads_applied_seq?)

            start_session(conn, greeting, user_id, page, policy_digest, start)

          # A hold began after the handshake looked: the client waits for the compile like one
          # arriving under it, and nothing was sent it yet that it would have to unlearn.
          :held ->
            {conn, {:held, resume?}}

          # The rules changed after the handshake - or the model an old client's lens translates
          # from - and nothing was sent yet: the start is made again from the handshake, under the
          # rules and the model the build has now.
          :rules_changed ->
            start_syncing(conn, user_id, resume?, reads_applied_seq?)
        end

      {:reload, reason} ->
        send(self(), {:sync_reload, reason})

        {conn, nil}

      # The data model is under a hold, so whether this client can be served isn't known yet.
      # Kept in place of a session, with whether it resumes, and asked again on each live reload
      # that compiles. Raising here instead would end the stream before it forwards the live reload
      # outcome it asked for (see maybe_subscribe_to_live_reload/1).
      :held ->
        {conn, {:held, resume?}}

      :no_sync ->
        {conn, nil}

      # Ended quietly, as the pump answers a close.
      :refused ->
        send(self(), {:close, :start_refused})

        {conn, nil}
    end
  end

  # A client whose identity changed holds rows it was given as someone else, and the session
  # serving it filters by the actor it was started with. Neither can be corrected in place: the
  # store is dropped through the door the client already has, and a session is started for who it
  # is now. Told to drop BEFORE the new one begins filling, since a self-send is ahead of anything
  # the new session will queue behind it.
  #
  # The old session is asked to stop rather than stopped. It may be waiting for this stream to say
  # it wrote a chunk (see `Hologram.Sync.Outbox`), which a stream waiting for it to stop never
  # would, and killing it could land in the middle of a read and take its database connection
  # down. It ends after the read it is in, and what it sends until then is dropped, since it is no
  # longer this stream's session. Unlinked first, so whatever it ends with is not this stream's
  # business.
  #
  # The resync names the identity's tag, so a client that already followed the change from
  # `sync_identity` lets it pass (see tell_identity/3).
  defp restart_syncing(conn, nil, _old_user_id, _new_user_id, _identity_tag), do: {conn, nil}

  # Nothing to stop yet, but the client may hold rows from before the hold as who it was.
  defp restart_syncing(conn, {:held, _resume?}, old_user_id, new_user_id, identity_tag) do
    send(self(), {:sync_resync, identity_resync_reason(old_user_id, new_user_id), identity_tag})

    start_syncing(conn, new_user_id, false)
  end

  defp restart_syncing(conn, session, old_user_id, new_user_id, identity_tag) do
    send(self(), {:sync_resync, identity_resync_reason(old_user_id, new_user_id), identity_tag})
    stop_sync_session(session)

    start_syncing(conn, new_user_id, false)
  end

  # Asked rather than stopped, and unlinked first (see restart_syncing/5).
  defp stop_sync_session(session) do
    Process.unlink(session)
    send(session, :sync_stop)

    :ok
  end

  # Only for a stream that ends: what the session sends until it stops is left in the mailbox.
  defp stop_sync_session_and_wait(session) when is_pid(session) do
    ref = Process.monitor(session)
    stop_sync_session(session)

    receive do
      {:DOWN, ^ref, :process, ^session, _reason} -> :ok
    after
      @session_stop_timeout_ms -> Process.demonitor(ref, [:flush])
    end

    :ok
  end

  # The stream has no session, or holds one back.
  defp stop_sync_session_and_wait(_no_session), do: :ok

  # A stream of a database leased to a test ends with the lease, whether or not it syncs. Nothing is
  # subscribed to anywhere but in a test run.
  defp subscribe_to_lease_end(nil), do: :ok

  defp subscribe_to_lease_end(instance) do
    Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.streams_topic(instance))
  end

  # Runs a part of the opening of a stream of the given leased instance, nil when it has none. Once the
  # lease is ending the on_over function's result is returned instead, also when the part failed then,
  # as its database can be gone. An error of a stream whose test goes on is raised as it came.
  #
  # A lease released after the look tells the stream to close, as it's subscribed by now.
  defp unless_lease_over(nil, _on_over, fun), do: fun.()

  defp unless_lease_over(instance, on_over, fun) do
    if lease_over?(instance) do
      on_over.()
    else
      try do
        fun.()
      catch
        kind, reason ->
          if lease_over?(instance) do
            on_over.()
          else
            :erlang.raise(kind, reason, __STACKTRACE__)
          end
      end
    end
  end

  defp unsubscribe_from_lease_end(nil), do: :ok

  defp unsubscribe_from_lease_end(instance) do
    Phoenix.PubSub.unsubscribe(Hologram.PubSub, Realtime.streams_topic(instance))
  end

  # The client drops its rows at once only for `:identity`, since those were somebody else's. A new
  # session id for the same user leaves the rows that user's, so they stay readable until the
  # refill ends, as on any other resync.
  defp identity_resync_reason(user_id, user_id), do: :session

  defp identity_resync_reason(_old_user_id, _new_user_id), do: :identity

  # A term travels as a nested JSON value rather than as a JSON string holding one: the client then
  # parses the event's data once, and no quote inside the term is escaped on the way.
  defp serialize_to_fragment(term) do
    serialized = Serializer.serialize!(term)
    Jason.Fragment.new(serialized)
  end

  # Replaces the bindings with the given `{sub_key, valid_from}` pairs, without the keys removed since
  # their time. The node that handled the request checked them too, but a removal can come after that
  # check, or be one that node hadn't heard of yet. A key it refused itself comes with nil for the time.
  #
  # A removal stores its tombstone before it asks for the drop. So one made on this node whose drop was
  # handled before this switch is found here. The tombstone of one made on another node can arrive after
  # its drop, and is missed then.
  #
  # The client counts on the removed keys, so it's told of them. Not of one that is bound all the same,
  # granted after the removal or declared by a newer page, whose receipt the client has to keep.
  #
  # The page's answer brings no receipt for a subscription the client holds already, unless its run
  # changed the user. So the client gets a new one here when the switch gave the binding another owner.
  # With the old one, a reconnect would bring the subscription back as the previous owner's. A page's
  # subscription that wasn't bound gets one too when this stream dropped it before (see
  # renew_dropped_receipts/4).
  defp switch_subscriptions(
         conn,
         session_id,
         subscriptions,
         authorizing_user_id,
         switch_number,
         last_grant
       ) do
    instance_id = conn.query_params["instance_id"]
    identities = own_identities(instance_id, session_id, authorizing_user_id)

    # Read before the check, so that a removal it's too early for is found by the check. The other way
    # round, the binding would be made past a removal nobody judged.
    declared_times =
      subscriptions
      |> Enum.map(fn {sub_key, _valid_from} -> sub_key end)
      |> Tombstone.binding_times(identities)

    {removed, kept} =
      Enum.split_with(subscriptions, fn {sub_key, valid_from} ->
        valid_from == nil or Tombstone.revoked?(sub_key, identities, valid_from)
      end)

    kept_keys = Enum.map(kept, fn {sub_key, _valid_from} -> sub_key end)
    prior_bindings = SubscriptionRegistry.bindings_of(instance_id) || %{}

    refused_keys =
      SubscriptionRegistry.replace_bindings(
        instance_id,
        kept_keys,
        authorizing_user_id,
        switch_number,
        own_last_grant_id(conn, last_grant),
        declared_times
      )

    removed_keys = Enum.map(removed, fn {sub_key, _valid_from} -> sub_key end)

    # A removed key granted to another user before the switch is among the refused ones too.
    dropped_keys = Enum.uniq(refused_keys ++ unbound_keys(instance_id, removed_keys))

    reowned_bindings = reowned_bindings(conn, session_id, kept_keys, prior_bindings)

    newly_bound =
      Enum.reject(kept, fn {sub_key, _valid_from} -> is_map_key(prior_bindings, sub_key) end)

    with {:cont, conn} <- emit_sub_receipt_drops(conn, dropped_keys),
         {:cont, conn} <- emit_sub_receipt_refreshes(conn, instance_id, reowned_bindings) do
      renew_dropped_receipts(conn, session_id, newly_bound, authorizing_user_id)
    end
  end

  # Tells the client who its session is now, on every stream whether or not it syncs, so that each
  # tab hears it from its own stream, whichever tab of its group leads. Written ahead of the resync
  # restart_syncing/5 sends itself, so a client that follows it can tell that resync is the same
  # change's.
  defp tell_identity(conn, user_id, identity_tag) do
    id = System.unique_integer([:positive, :monotonic])

    {user_rows, sync_tokens_digest, inverses} =
      Renderer.try_session_user_rows(user_id, fn -> of_current_model?(conn) end)

    chunk_data =
      Frame.encode_identity_envelope(
        id,
        user_id,
        identity_tag,
        user_rows,
        sync_tokens_digest,
        inverses
      )

    case Plug.Conn.chunk(conn, chunk_data) do
      {:ok, conn} -> {:cont, conn}
      {:error, _reason} -> {:halt, conn}
    end
  end

  # A client that greets with no model reads no rows.
  defp of_current_model?(conn) do
    case greeting(conn) do
      %{data_model_digest: data_model_digest} -> data_model_digest == History.client_digest()
      _no_greeting -> true
    end
  end

  defp unbound_keys(instance_id, sub_keys) do
    bindings = SubscriptionRegistry.bindings_of(instance_id) || %{}

    Enum.reject(sub_keys, &is_map_key(bindings, &1))
  end

  # The keys of a page switch's `{sub_key, valid_from}` pairs, without the refused ones, whose time is
  # nil (see switch_subscriptions/6).
  defp unrefused_page_keys(subscriptions) do
    for {sub_key, valid_from} <- subscriptions, valid_from != nil, into: MapSet.new(), do: sub_key
  end

  defp warn_unowned do
    Logger.warning(
      "Hologram: a live stream that belongs to no test doesn't sync, since it has no database to " <>
        "use. In an async test only the Chrome browsers that `use Wallaby.Feature` starts use the " <>
        "test's database, with `use Hologram.Test.E2ECase` before it. A test that uses any other " <>
        "browser or client needs async: false"
    )
  end

  defp watch_client(conn, adapter) do
    :ok = adapter.watch(conn)
    conn
  end

  # A channel change is followed as it came, since the drain leaves it out. A close needs no look at
  # the entry first.
  defp uses_entry?({kind, _channel_or_reason}) when kind in [:close, :sub, :unsub], do: false

  defp uses_entry?(_message), do: true
end
