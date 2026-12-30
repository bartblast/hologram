defmodule Hologram.Realtime do
  @moduledoc """
  Public API for Hologram's realtime layer.
  """

  alias Hologram.Component.Action
  alias Hologram.DB.Instance
  alias Hologram.Realtime.Channel
  alias Hologram.Realtime.RemovalNotes
  alias Hologram.Realtime.Tombstone
  alias Hologram.Server
  alias Hologram.Server.Broadcast

  @doc """
  Broadcasts an action to subscribers of the given channel.

  Immediate counterpart to `put_broadcast`. Called from outside `Hologram.Page`
  and `Hologram.Component` handlers (`init/3`, `command/3`) - e.g. background jobs,
  GenServers, controllers, plugs, mix tasks. Silent no-op if no connections are
  subscribed. Delivered to every cid that registered the channel via
  `put_subscription` on each receiving connection.
  """
  # Fires through Phoenix.PubSub.
  @spec broadcast_action(atom | tuple, atom, keyword | map) :: :ok
  def broadcast_action(channel, action_name, params \\ %{}) do
    Channel.validate!(channel)
    publish(channel, action_name, params, [])
  end

  @doc """
  Broadcasts an action to subscribers of the given channel, excluding the
  listed identities.

  Like `broadcast_action/3` but takes an `excluded_identities` argument first.
  Pass either a single identity tuple - `{:instance, id}`, `{:session, id}`,
  or `{:user, id}` - or a list of such tuples. A connection matching any listed
  identity does not receive the broadcast.
  """
  # Exclusion is enforced receiver-side: each SSE connection drops the broadcast
  # when any of its own identities matches an entry in excluded_identities.
  @spec broadcast_action_except(tuple | [tuple], atom | tuple, atom, keyword | map) :: :ok
  def broadcast_action_except(excluded, channel, action_name, params \\ %{})

  def broadcast_action_except({_kind, _id} = identity, channel, action_name, params) do
    broadcast_action_except([identity], channel, action_name, params)
  end

  def broadcast_action_except(excluded_identities, channel, action_name, params)
      when is_list(excluded_identities) do
    Channel.validate!(channel)
    publish(channel, action_name, params, excluded_identities)
  end

  # Encodes a channel value to the cluster-wide PubSub topic string. Bare atoms
  # become `"hologram:channel:<atom>"`; tuples join all elements with `:` so
  # identity tuples like `{:instance, X}` round-trip through the same encoding
  # as `identity_topic/2`. Shared by `Hologram.Realtime.publish/5` and the SSE
  # process (subscribe/unsubscribe on PubSub topics).
  #
  # Scoped to the calling process's database instance (see scoped/1), so both
  # sides have to call it in processes of the same one.
  @doc false
  @spec channel_topic(atom | tuple) :: String.t()
  def channel_topic(channel) when is_atom(channel) do
    scoped("hologram:channel:#{channel}")
  end

  def channel_topic(channel) when is_tuple(channel) do
    parts =
      channel
      |> Tuple.to_list()
      |> Enum.join(":")

    scoped("hologram:channel:#{parts}")
  end

  # Closes the streams of the given database instance, whose lease has ended.
  @doc false
  @spec close_streams(Instance.t()) :: :ok
  def close_streams(instance) do
    if Process.whereis(Hologram.PubSub) do
      Phoenix.PubSub.local_broadcast(
        Hologram.PubSub,
        streams_topic(instance),
        {:close, :lease_ended}
      )
    end

    :ok
  end

  # Returns the PubSub topic string for an identity channel. `kind` must be one
  # of `:instance`, `:session`, or `:user`. Scoped as `channel_topic/1` is.
  @doc false
  @spec identity_topic(:instance | :session | :user, term) :: String.t()
  def identity_topic(kind, id) when kind in [:instance, :session, :user] do
    scoped("hologram:channel:#{kind}:#{id}")
  end

  # Returns the framework-private instance announcement PubSub topic.
  #
  # Carries framework-internal signals scoped to a single instance (the
  # `{:instance, I}` variant of `unsubscribe` / `unsubscribe_all`). Every SSE
  # process auto-subscribes to its own instance announce topic at stream open;
  # `instance_id` is stable for the SSE process's lifetime so no reconciliation
  # is needed. Not user-addressable.
  #
  # Not scoped to a database instance: the id is random, and
  # `SubscriptionRegistry` publishes here from a process shared by all of them.
  @doc false
  @spec instance_announce_topic(term) :: String.t()
  def instance_announce_topic(instance_id) do
    "hologram:announce:instance:#{instance_id}"
  end

  # Invoked by the framework (controller / renderer) after a handler returns
  # successfully. Iterates the LIFO list in call order, publishes each entry
  # via broadcast_action_except/5 with the originator's instance auto-added to
  # `excluded_identities` (the dev never sees this; it just prevents duplicate
  # PubSub-side delivery to the originator, who instead receives via the
  # response payload's self_echoes when subscribed). Returns the server with
  # broadcasts cleared. If the handler raises, the server state is discarded
  # before reaching here.
  @doc false
  @spec flush_broadcasts(Server.t()) :: Server.t()
  def flush_broadcasts(%Server{instance_id: instance_id} = server) do
    publish_queued_broadcasts(server, [{:instance, instance_id}])
  end

  # Invoked by the framework (controller) when middleware or a page's init/3 ended the
  # request with a status, and the response carries no self_echoes: it is a page request's, a
  # command's redirect, or a command's response sent as it stands. Like flush_broadcasts/1, but
  # the originator's instance is not excluded. The originator's copy reaches
  # it only where it has a live connection that still holds the subscription: a first load
  # has no connection yet, and an identity change drops the bindings the previous user
  # authorized.
  @doc false
  @spec flush_terminal_broadcasts(Server.t()) :: Server.t()
  def flush_terminal_broadcasts(%Server{} = server) do
    publish_queued_broadcasts(server, [])
  end

  # Returns the list of `%Action{}`s the framework should self-echo to the
  # originator via the HTTP response payload (command POST or the first page's boot data).
  # An entry self-echoes iff its channel is in the originator's effective
  # subscription set (`server.subscriptions` ∪ identity channels) AND its
  # `except` list does not cover any of the originator's identities. Caller
  # must invoke this BEFORE `flush_broadcasts/1` clears the broadcasts queue.
  @doc false
  @spec get_self_echoes(Server.t(), [tuple]) :: [Action.t()]
  def get_self_echoes(%Server{} = server, subscriptions) do
    server
    |> get_self_echoes_with_channels(subscriptions)
    |> Enum.map(fn {_channel, action} -> action end)
  end

  # Like get_self_echoes/2, but pairs each `%Action{}` with the channel of the broadcast it
  # echoes, in the same order. A command reply sends the channels along, so that the client
  # delivers an echo only where the tab still holds the {channel, target} subscription.
  @doc false
  @spec get_self_echoes_with_channels(Server.t(), [tuple]) :: [{term, Action.t()}]
  def get_self_echoes_with_channels(%Server{broadcasts: broadcasts} = server, subscriptions) do
    own_identities = Server.identities(server)

    broadcasts
    |> Enum.reverse()
    |> Enum.reject(fn %Broadcast{except: except} ->
      Enum.any?(except, &(&1 in own_identities))
    end)
    |> Enum.flat_map(fn %Broadcast{} = entry ->
      for {ch, cid} <- subscriptions,
          ch == entry.channel,
          do:
            {entry.channel,
             %Action{name: entry.action_name, params: Map.new(entry.params), target: cid}}
    end)
  end

  # Announces an identity change on the session announce topic when the
  # post-handler identity differs from the pre-handler identity. Compares
  # `session_id` and `user_id` between `pre` and `post`; if either differs and
  # `pre.session_id` is not nil, broadcasts `{:identity_changed,
  # post.session_id, post.user_id, identity_tag}` on
  # `"hologram:announce:session:<pre.session_id>"`. The tag is the one the
  # response making the change names (see `Hologram.Runtime.Session.identity_tag/1`),
  # which each stream passes on to its client. Returns `:ok` either way.
  @doc false
  @spec maybe_announce_identity_change(Server.t(), Server.t(), String.t()) :: :ok
  def maybe_announce_identity_change(%Server{} = pre, %Server{} = post, identity_tag) do
    identity_changed? = pre.session_id != post.session_id or pre.user_id != post.user_id

    if identity_changed? and pre.session_id != nil do
      topic = session_announce_topic(pre.session_id)

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        topic,
        {:identity_changed, post.session_id, post.user_id, identity_tag}
      )
    end

    :ok
  end

  # Returns the framework-private session announcement PubSub topic.
  #
  # Carries framework-internal cross-tab announcements scoped to a session
  # (`:identity_changed` today, other framework state-transition announcements
  # in the future). Every SSE process auto-subscribes to this topic at stream
  # open and reconciles it on session change. Not user-addressable - the
  # public realtime API surface never publishes here. Not scoped to a database
  # instance, as the id is random.
  @doc false
  @spec session_announce_topic(term) :: String.t()
  def session_announce_topic(session_id) do
    "hologram:announce:session:#{session_id}"
  end

  # Returns the framework-private PubSub topic of the streams of the given database
  # instance, which its lease ending closes (see `Hologram.Test.Databases.Lease`).
  # The default instance's streams have none, as it isn't leased.
  @doc false
  @spec streams_topic(Instance.t()) :: String.t()
  def streams_topic(%Instance{id: id}) when is_binary(id) do
    "hologram:streams:#{id}"
  end

  @doc """
  Subscribes the connections identified by `identity` to a `{channel, cid}`
  binding.

  `identity` is `{:instance, id}`, `{:session, id}`, or `{:user, id}`. Every
  live connection matching the identity begins receiving broadcasts on `channel`
  for the given `cid`. An explicit subscribe is a re-grant that supersedes any
  prior `unsubscribe`/`unsubscribe_all` for the same identity and channel.

  A subscription made while a tab is moving to another page carries over to that
  page, also through a redirect. One that had already reached the tab when it
  started moving goes away with the page it was on, unless the next page declares
  it too. The `"page"` cid means whichever page the tab shows, so the next page
  needs an action for the channel's broadcasts.

  A user id has to have the type the user is logged in with: `7` and `"7"` are
  two users. A `nil` user id is no user, so the call does nothing.

  When no live connection matches the identity, the call has no effect on
  delivery. Returns `:ok`. Raises `ArgumentError` on an invalid channel, and
  `Hologram.MisuseError` on a user id that is not a UTF-8 string, an integer or
  `nil`.
  """
  # Published on the identity's announce topic, which every matching connection
  # subscribes to at stream open - so the grant reaches them wherever in the cluster
  # they live, exactly as unsubscribe/3's revocation does. Each connection registers
  # the binding against its own node's registry (emitting a {:sub, channel}
  # zero-crossing), signs a receipt under the user_id it holds at delivery time (so
  # the authorization stamp tracks identity at issue time, per the elevation rule),
  # and pushes it to the client in an add_sub_receipts event. Then
  # gossips a cluster-wide tombstone auto-purge for both the binding-level key
  # {identity, channel, cid} and the channel-wide key {identity, channel}, and for an
  # instance also the key made by Tombstone.revoked_key/1 - the re-grant supersedes any
  # prior revocation. The purge fires regardless of whether any connection is listening.
  @spec subscribe(
          {:instance, String.t()} | {:session, term} | {:user, String.t() | integer | nil},
          atom | tuple,
          String.t()
        ) :: :ok
  def subscribe(identity, channel, cid)

  def subscribe({:user, nil}, channel, cid) when is_binary(cid) do
    Channel.validate!(channel)
    :ok
  end

  def subscribe({kind, id} = identity, channel, cid)
      when kind in [:instance, :session, :user] and is_binary(cid) do
    Channel.validate!(channel)
    validate_identity!(identity)

    topic = announce_topic_for(kind, id)
    envelope = {:add_subscription, channel, cid}

    Phoenix.PubSub.broadcast(Hologram.PubSub, topic, envelope)

    gossip_topic = Tombstone.gossip_topic()
    binding_key = Tombstone.key({identity, channel, cid})
    channel_key = Tombstone.key({identity, channel})

    # The purge carries when it happened rather than letting each node stamp it on
    # arrival. A revocation raced against this re-grant has its own time, and comparing
    # the two is what decides which one stands - stamping on arrival would put every
    # purge after everything, cancelling revocations that came later than it.
    purged_at = System.system_time(:millisecond)

    Phoenix.PubSub.broadcast(Hologram.PubSub, gossip_topic, {:purge, binding_key, purged_at})
    Phoenix.PubSub.broadcast(Hologram.PubSub, gossip_topic, {:purge, channel_key, purged_at})

    if kind == :instance do
      revoked_key = revoked_tombstone_key(identity, channel, cid)
      Phoenix.PubSub.broadcast(Hologram.PubSub, gossip_topic, {:purge, revoked_key, purged_at})
    end

    :ok
  end

  @doc """
  Unsubscribes a `{channel, cid}` binding under `identity`.

  A user id has to have the type the user is logged in with: `7` and `"7"` are
  two users. A `nil` user id is no user, so the call does nothing.

  Returns `:ok`. Raises `ArgumentError` on an invalid channel, and
  `Hologram.MisuseError` on a user id that is not a UTF-8 string, an integer or
  `nil`.
  """
  @spec unsubscribe(
          {:instance, String.t()} | {:session, term} | {:user, String.t() | integer | nil},
          atom | tuple,
          String.t()
        ) :: :ok
  def unsubscribe(identity, channel, cid)

  def unsubscribe({:user, nil}, channel, cid) when is_binary(cid) do
    Channel.validate!(channel)
    :ok
  end

  def unsubscribe({kind, id} = identity, channel, cid)
      when kind in [:instance, :session, :user] and is_binary(cid) do
    Channel.validate!(channel)
    validate_identity!(identity)

    removed_at = System.system_time(:millisecond)

    # Goes first, so that a page request that finds the plain tombstone of this removal finds this one
    # too. It signs its receipts past a plain one with nothing else beside it (see
    # Tombstone.revoked?/4). The order holds for the calling node, for live gossip and for a sync
    # reply, which the store merges in this order too. Only a node that joins between the two can have
    # the plain one alone, and for longer than until the sync reply comes, as that can be read before
    # the removal.
    if kind == :instance do
      revoked_key = revoked_tombstone_key(identity, channel, cid)
      Tombstone.insert(revoked_key, removed_at)
    end

    binding_key = {identity, channel, cid}
    tombstone_key = Tombstone.key(binding_key)
    Tombstone.insert(tombstone_key, removed_at)

    RemovalNotes.put(binding_key, removed_at)

    topic = announce_topic_for(kind, id)
    envelope = {:drop_sub_receipts, [{channel, cid}]}

    Phoenix.PubSub.broadcast(Hologram.PubSub, topic, envelope)

    :ok
  end

  @doc """
  Unsubscribes every cid binding under `identity` on `channel`.

  A user id has to have the type the user is logged in with: `7` and `"7"` are
  two users. A `nil` user id is no user, so the call does nothing.

  Returns `:ok`. Raises `ArgumentError` on an invalid channel, and
  `Hologram.MisuseError` on a user id that is not a UTF-8 string, an integer or
  `nil`.
  """
  @spec unsubscribe_all(
          {:instance, String.t()} | {:session, term} | {:user, String.t() | integer | nil},
          atom | tuple
        ) :: :ok
  def unsubscribe_all(identity, channel)

  def unsubscribe_all({:user, nil}, channel) do
    Channel.validate!(channel)
    :ok
  end

  def unsubscribe_all({kind, id} = identity, channel)
      when kind in [:instance, :session, :user] do
    Channel.validate!(channel)
    validate_identity!(identity)

    removed_at = System.system_time(:millisecond)
    channel_key = {identity, channel}

    tombstone_key = Tombstone.key(channel_key)
    Tombstone.insert(tombstone_key, removed_at)

    RemovalNotes.put(channel_key, removed_at)

    topic = announce_topic_for(kind, id)
    envelope = {:drop_channel, channel}

    Phoenix.PubSub.broadcast(Hologram.PubSub, topic, envelope)

    :ok
  end

  # Returns the framework-private user announcement PubSub topic.
  #
  # Carries framework-internal signals scoped to a single user (the
  # `{:user, U}` variant of `unsubscribe` / `unsubscribe_all`). Every
  # authenticated SSE process auto-subscribes to its user announce topic at
  # stream open and reconciles it on identity change. Not user-addressable.
  # Scoped to the calling process's database instance, as `channel_topic/1` is.
  #
  # `7` and `"7"` are two users, so a string that reads as an integer gets a topic
  # of its own. Other strings can't collide with an integer and keep the plain
  # topic, which nodes on an earlier release use for every id: during a rolling
  # deploy the two hear each other only on a topic both of them use.
  @doc false
  @spec user_announce_topic(String.t() | integer) :: String.t()
  def user_announce_topic(user_id) when is_integer(user_id) do
    scoped("hologram:announce:user:#{user_id}")
  end

  def user_announce_topic(user_id) when is_binary(user_id) do
    if integer_text?(user_id) do
      scoped("hologram:announce:user_text:#{user_id}")
    else
      scoped("hologram:announce:user:#{user_id}")
    end
  end

  defp announce_topic_for(:instance, id), do: instance_announce_topic(id)

  defp announce_topic_for(:session, id), do: session_announce_topic(id)

  defp announce_topic_for(:user, id), do: user_announce_topic(id)

  # Whether the text is exactly what an integer is written as: "7" and "-7" are, "007" isn't.
  defp integer_text?(text) do
    case Integer.parse(text) do
      {integer, ""} -> Integer.to_string(integer) == text
      _fallback -> false
    end
  end

  # Each broadcast has an id of its own, by which a client that gets it on two streams runs it
  # once. The id travels as the first of the excluded identities rather than in a slot of its own,
  # because a node on an earlier release ignores a message of another shape, which would lose the
  # broadcast during a rolling deploy. Such a node only looks for its connection's identities in
  # the list, so the extra entry changes nothing there.
  defp publish(channel, action_name, params, excluded_identities) do
    topic = channel_topic(channel)
    exclusions = [{:broadcast, UUID.uuid4()} | excluded_identities]
    message = {:broadcast_action, channel, action_name, Map.new(params), exclusions}

    Phoenix.PubSub.broadcast(Hologram.PubSub, topic, message)
  end

  defp publish_queued_broadcasts(%Server{broadcasts: broadcasts} = server, excluded_identities) do
    broadcasts
    |> Enum.reverse()
    |> Enum.each(fn %Broadcast{} = entry ->
      excluded = Enum.uniq(excluded_identities ++ entry.except)
      broadcast_action_except(excluded, entry.channel, entry.action_name, entry.params)
    end)

    %{server | broadcasts: []}
  end

  defp revoked_tombstone_key(identity, channel, cid) do
    {identity, channel, cid}
    |> Tombstone.revoked_key()
    |> Tombstone.key()
  end

  # Keeps tests that run at the same time on databases of their own from hearing
  # each other, where they use the same channel or user id. Outside of a test run
  # there is one instance, the default one, whose topics are left as they are.
  defp scoped(topic) do
    case Instance.current() do
      %Instance{id: nil} -> topic
      %Instance{id: id} -> "#{id}:#{topic}"
    end
  end

  defp validate_identity!({:user, user_id}), do: Server.validate_user_id!(user_id)

  # Hologram makes the instance and session ids itself.
  defp validate_identity!(identity), do: identity
end
