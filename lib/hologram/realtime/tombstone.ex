defmodule Hologram.Realtime.Tombstone do
  @moduledoc false

  use GenServer

  alias Hologram.DB.Instance
  alias Hologram.Realtime.Gossip

  @gossip_topic "hologram:gossip:tombstones"

  # Decoupled from the TTL on purpose: sweeping only once per TTL would let an
  # entry inserted just after a sweep survive for almost another full TTL past
  # expiry (~2x TTL retention). A shorter interval bounds retention to roughly
  # TTL + this interval, so the working set stays close to the documented
  # `rate × TTL` even under heavy tombstone-write traffic.
  @sweep_interval_ms 30 * 60 * 1000

  # Purges are kept apart from the tombstones they cancel. Readers of the tombstone
  # table compare the stored value against a receipt timestamp, and in Erlang term order
  # any tuple outranks any integer - a marker sharing that table would read as a
  # tombstone newer than everything and reject every receipt.
  @purges_table_name :hologram_tombstone_purges

  @table_name :hologram_tombstones
  @tombstone_ttl_ms 72 * 60 * 60 * 1000

  # The time each of the given subscription keys counts as made at when it's made now, for the
  # subscription registry: now, or past the newest tombstone known under the given identities when
  # that isn't older. A handler can remove a subscription and make it again in one millisecond, and a
  # tombstone can come from a node whose clock runs ahead. The new subscription would count as removed
  # then.
  #
  # It says nothing about whether the subscription may be made: the callers check that with revoked?/4.
  # The clock is read before the tombstones, so that one which arrives in between isn't outlived by
  # more than it has to be.
  @doc false
  @spec binding_times([{atom | tuple, String.t()}], [{atom, term}]) ::
          %{{atom | tuple, String.t()} => integer}
  def binding_times(sub_keys, identities) do
    now = System.system_time(:millisecond)

    Map.new(sub_keys, fn sub_key ->
      case newest(sub_key, identities) do
        nil -> {sub_key, now}
        removed_at -> {sub_key, max(now, removed_at + 1)}
      end
    end)
  end

  @doc """
  Returns the name of the ETS table that backs the tombstone store.
  """
  @spec ets_table_name() :: atom
  def ets_table_name, do: @table_name

  @doc """
  Returns the name of the ETS table that records which keys have been purged and when.
  """
  @spec purges_table_name() :: atom
  def purges_table_name, do: @purges_table_name

  @doc """
  Returns the PubSub topic used for cluster-wide gossip of tombstone inserts.
  """
  @spec gossip_topic() :: String.t()
  def gossip_topic, do: @gossip_topic

  @doc """
  Inserts a tombstone for the given `key` with the given `created_at`
  timestamp (in milliseconds).

  The key is one made by `key/1`. Accepts both of its key shapes:

    * Binding-level - `{identity, channel, cid}`
    * Channel-wide - `{identity, channel}`

  where `identity` is one of `{:instance, I}`, `{:session, S}`, or
  `{:user, U}`. The two shapes have different arities and are keyed
  independently in ETS, so both can coexist at the same identity level.
  For an instance there is also the key made by `revoked_key/1`.
  """
  @spec insert(tuple, integer) :: :ok
  def insert(key, created_at) do
    GenServer.call(__MODULE__, {:insert, key, created_at})
  end

  @doc """
  Returns the key the tombstone with the given key is stored, purged and looked
  up by. That's the given key itself for the default database instance. For any
  other one it also names the instance, so that tests running at the same time
  don't revoke each other's subscriptions.

  Takes the calling process's instance, so it's called by what asks for the
  tombstone rather than by the store's process, which is shared by all instances.
  """
  @spec key(tuple) :: tuple
  def key(tombstone_key) do
    case Instance.current() do
      %Instance{id: nil} -> tombstone_key
      %Instance{id: id} -> {id, tombstone_key}
    end
  end

  @doc """
  Returns the time in milliseconds of the newest tombstone that refuses a receipt for the given
  subscription key under any of the given identities, or nil when there is none.

  Counts the ones a command's `delete_subscription` leaves too, unlike `revoked?/4`.
  """
  @spec newest({atom | tuple, String.t()}, [{atom, term}]) :: integer | nil
  def newest({channel, cid}, identities) do
    identities
    |> Enum.flat_map(&[{&1, channel, cid}, {&1, channel}])
    |> newest_of()
  end

  @doc """
  Returns true if the given subscription key was removed at or after `valid_from` (in milliseconds)
  under any of the given identities, by `Hologram.Realtime.unsubscribe/3` or `unsubscribe_all/2`.

  `own_removals` are the removals that don't count: the time of each by its `{identity, channel, cid}`
  or `{identity, channel}`. A removal under another key counts, and so does a later one under the same
  key.

  A command's `delete_subscription` doesn't count, since it's about the page that sent the command.
  It leaves the same `{{:instance, id}, channel, cid}` tombstone `unsubscribe/3` does, so the key
  made by `revoked_key/1` tells the two apart. A node on an earlier release leaves only the plain
  tombstone for `unsubscribe/3` too, so such a removal of an instance's binding isn't seen here.

  The tombstone under that key counts only when the plain one wasn't purged since. When a subscription
  is made again with `Hologram.Realtime.subscribe/3`, a node on an earlier release purges only the
  plain one, and the one left behind would refuse the subscription until it expires. The plain one
  being there says nothing, since a later `delete_subscription` leaves it again.
  """
  @spec revoked?({atom | tuple, String.t()}, [{atom, term}], integer, %{tuple => integer}) ::
          boolean
  def revoked?({channel, cid}, identities, valid_from, own_removals \\ %{}) do
    identities
    |> Enum.flat_map(&[{&1, channel, cid}, {&1, channel}])
    |> Enum.any?(fn key ->
      counts_from =
        case own_removals do
          %{^key => own_removed_at} -> max(valid_from, own_removed_at + 1)
          _no_own_removal -> valid_from
        end

      removed_at = removed_at(key)

      removed_at != nil and removed_at >= counts_from
    end)
  end

  @doc """
  Returns the key of the tombstone that marks the given binding-level key of an instance as removed by
  `Hologram.Realtime.unsubscribe/3`. It's passed through `key/1` like any other.
  """
  @spec revoked_key({{:instance, String.t()}, atom | tuple, String.t()}) :: tuple
  def revoked_key({{:instance, _id}, _channel, _cid} = binding_key), do: {:revoked, binding_key}

  @doc """
  Starts the tombstone store process.
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Returns the tombstone TTL in milliseconds.
  """
  @spec tombstone_ttl_ms() :: pos_integer
  def tombstone_ttl_ms, do: @tombstone_ttl_ms

  @impl GenServer
  def init(_opts) do
    :ets.new(@table_name, [:set, :public, :named_table, read_concurrency: true])
    :ets.new(@purges_table_name, [:set, :public, :named_table, read_concurrency: true])
    Phoenix.PubSub.subscribe(Hologram.PubSub, @gossip_topic)

    # Peers are asked for what they hold, and whatever they send back merges as it
    # arrives. Nothing is waited for, so this process serves inserts from the moment it
    # starts, and readers hitting the table meanwhile see the same catch-up window they
    # always have - a tombstone a peer has not sent yet is simply not there yet.
    Gossip.request_sync(@gossip_topic)

    # The ask above reaches the nodes connected right now. A node that connects later -
    # one still joining as this one boots, or a peer coming back - was never asked, and
    # monitoring reports only joins that happen from here on, so this is the only signal
    # that such a node exists.
    :net_kernel.monitor_nodes(true)

    schedule_sweep()

    {:ok, %{}}
  end

  @impl GenServer
  def handle_call({:insert, key, created_at}, _from, state) do
    merge_insert(key, created_at)

    Phoenix.PubSub.broadcast_from(
      Hologram.PubSub,
      self(),
      @gossip_topic,
      {:insert, key, created_at}
    )

    {:reply, :ok, state}
  end

  @impl GenServer
  def handle_info({:insert, key, created_at}, state) do
    merge_insert(key, created_at)

    {:noreply, state}
  end

  # A purge says a revocation has been superseded by a re-grant, so it has to outrank the
  # tombstone it cancels even when that tombstone arrives afterwards - a peer answering a
  # sync request replies out of a table this purge has not reached. When it happened is
  # what settles that, so the time travels with it and is kept until it can no longer be
  # contradicted.
  @impl GenServer
  def handle_info({:purge, key, purged_at}, state) do
    merge_purge(key, purged_at)

    {:noreply, state}
  end

  # A purge from a node that has not been upgraded carries no time. Reading it as "now"
  # is the only option left, and it is the safe direction: it can hold back a revocation
  # older than this moment, never one that comes after.
  @impl GenServer
  def handle_info({:purge, key}, state) do
    handle_info({:purge, key, System.system_time(:millisecond)}, state)
  end

  @impl GenServer
  def handle_info(:sweep_expired, state) do
    delete_expired()
    schedule_sweep()

    {:noreply, state}
  end

  @impl GenServer
  def handle_info({:nodedown, _node}, state) do
    {:noreply, state}
  end

  @impl GenServer
  def handle_info({:nodeup, node}, state) do
    # Asked in both directions on purpose. This node asks the newcomer because a peer
    # that went away and came back can hold what this one is missing, and the newcomer
    # asks this node through the same handler on its own side.
    Gossip.request_sync_from(node, @gossip_topic)

    {:noreply, state}
  end

  @impl GenServer
  def handle_info({:sync_purges, purges}, state) do
    Enum.each(purges, fn {key, purged_at} -> merge_purge(key, purged_at) end)

    {:noreply, state}
  end

  # The reply carries the tombstones in no order. The ones under the keys made by revoked_key/1 go
  # first, as in Hologram.Realtime.unsubscribe/3, so that whoever finds the plain tombstone of a
  # removal finds the one that tells it from a command's delete too.
  @impl GenServer
  def handle_info({:sync_reply, tombstones}, state) do
    {revoked, others} =
      Enum.split_with(tombstones, fn {key, _created_at} -> made_by_revoked_key?(key) end)

    Enum.each(revoked, fn {key, created_at} -> merge_insert(key, created_at) end)
    Enum.each(others, fn {key, created_at} -> merge_insert(key, created_at) end)

    {:noreply, state}
  end

  # The purges travel with the tombstones they cancel. Without them a node that never
  # heard a purge keeps the tombstone it cancelled and hands it to whoever syncs from it,
  # so a re-grant would be undone by whichever peer happened to miss it.
  @impl GenServer
  def handle_info({:sync_request, requester_pid}, state) do
    Gossip.reply_to_sync_request(@table_name, requester_pid)
    send(requester_pid, {:sync_purges, :ets.tab2list(@purges_table_name)})

    {:noreply, state}
  end

  # Purge markers age out on the tombstone TTL as well: past it, no tombstone old enough
  # for a marker to contradict can still be held by a peer, so the marker has nothing
  # left to do.
  defp delete_expired do
    cutoff = System.system_time(:millisecond) - @tombstone_ttl_ms

    match_spec = [
      {{:_, :"$1"}, [{:<, :"$1", cutoff}], [true]}
    ]

    :ets.select_delete(@purges_table_name, match_spec)
    :ets.select_delete(@table_name, match_spec)
  end

  # Records a purge and cancels the tombstone it supersedes, in that order, so the
  # outcome does not depend on which arrives first. Replies come from different nodes,
  # and one peer's tombstone can land before another peer's purge of it.
  defp merge_purge(key, purged_at) do
    case :ets.lookup(@purges_table_name, key) do
      [{^key, existing_at}] when existing_at >= purged_at ->
        :ok

      _older_or_absent ->
        :ets.insert(@purges_table_name, {key, purged_at})
    end

    cancel_superseded_tombstone(key, purged_at)
  end

  defp cancel_superseded_tombstone(key, purged_at) do
    case :ets.lookup(@table_name, key) do
      [{^key, created_at}] when purged_at >= created_at ->
        :ets.delete(@table_name, key)
        :ok

      _newer_or_absent ->
        :ok
    end
  end

  # Whether the given stored key is one made by revoked_key/1, with or without the database instance
  # that key/1 names.
  defp made_by_revoked_key?({:revoked, _binding_key}), do: true

  defp made_by_revoked_key?({_instance_id, {:revoked, _binding_key}}), do: true

  defp made_by_revoked_key?(_key), do: false

  defp merge_insert(key, created_at) do
    if superseded_by_purge?(key, created_at) do
      :ok
    else
      case :ets.lookup(@table_name, key) do
        [{^key, existing_at}] when existing_at >= created_at ->
          :ok

        _other ->
          :ets.insert(@table_name, {key, created_at})
      end
    end
  end

  defp newest_of(tombstone_keys) do
    tombstone_keys
    |> Enum.flat_map(&:ets.lookup(@table_name, key(&1)))
    |> Enum.map(fn {_key, created_at} -> created_at end)
    |> Enum.max(fn -> nil end)
  end

  # The time of the newest removal made with Hologram.Realtime under the given key, nil when there is
  # none or it was cancelled (see revoked?/4).
  defp removed_at({{:instance, _id}, _channel, _cid} = key) do
    removed_at = newest_of([revoked_key(key)])

    if removed_at && !superseded_by_purge?(key(key), removed_at), do: removed_at
  end

  defp removed_at(key), do: newest_of([key])

  defp superseded_by_purge?(key, created_at) do
    case :ets.lookup(@purges_table_name, key) do
      [{^key, purged_at}] -> purged_at >= created_at
      [] -> false
    end
  end

  defp schedule_sweep do
    Process.send_after(self(), :sweep_expired, @sweep_interval_ms)
  end
end
