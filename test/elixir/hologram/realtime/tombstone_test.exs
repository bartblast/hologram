defmodule Hologram.Realtime.TombstoneTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Realtime.Tombstone

  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.Realtime.Tombstone

  @identities [user: 7, session: "session-1", instance: "instance-1"]
  @sub_key {:notifications, "c1"}
  @timestamp 1_700_000_000_000

  setup do
    wait_for_process_cleanup(Hologram.PubSub)
    start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})

    wait_for_process_cleanup(Tombstone)
    start_supervised!(Tombstone)

    :ok
  end

  describe "binding_times/2" do
    test "returns the current time for a key without a tombstone" do
      before_call = System.system_time(:millisecond)

      assert %{@sub_key => made_at} = binding_times([@sub_key], @identities)
      assert made_at in before_call..System.system_time(:millisecond)
    end

    test "returns the current time for a key with an older tombstone" do
      insert({{:user, 7}, :notifications, "c1"}, @timestamp)
      before_call = System.system_time(:millisecond)

      assert %{@sub_key => made_at} = binding_times([@sub_key], @identities)
      assert made_at in before_call..System.system_time(:millisecond)
    end

    test "returns a time past the newest tombstone when that isn't older than now" do
      removed_at = System.system_time(:millisecond) + 60_000
      other_key = {:alerts, "c1"}

      insert({{:session, "session-1"}, :notifications}, removed_at)
      insert({{:user, 7}, :notifications, "c1"}, removed_at - 1)

      assert %{@sub_key => made_at, ^other_key => other_made_at} =
               binding_times([@sub_key, other_key], @identities)

      assert made_at == removed_at + 1
      assert other_made_at < removed_at
    end

    test "returns an empty map for no keys" do
      assert binding_times([], @identities) == %{}
    end
  end

  describe "insert/2" do
    test "writes a binding-level tombstone {identity, channel, cid} to ETS with the timestamp" do
      key = {{:user, 7}, :notifications, "c1"}
      :ok = insert(key, @timestamp)

      assert :ets.lookup(ets_table_name(), key) == [{key, @timestamp}]
    end

    test "writes a channel-wide tombstone {identity, channel} to ETS with the timestamp" do
      key = {{:user, 7}, :notifications}
      :ok = insert(key, @timestamp)

      assert :ets.lookup(ets_table_name(), key) == [{key, @timestamp}]
    end

    test "binding-level and channel-wide tombstones at the same identity level coexist" do
      binding_key = {{:user, 7}, :notifications, "c1"}
      channel_key = {{:user, 7}, :notifications}

      :ok = insert(binding_key, @timestamp)
      :ok = insert(channel_key, @timestamp + 1)

      assert :ets.lookup(ets_table_name(), binding_key) == [{binding_key, @timestamp}]
      assert :ets.lookup(ets_table_name(), channel_key) == [{channel_key, @timestamp + 1}]
    end

    test "broadcasts the insert on the gossip topic" do
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, gossip_topic())
      key = {{:user, 7}, :notifications, "c1"}

      insert(key, @timestamp)

      assert_receive {:insert, ^key, @timestamp}
    end
  end

  describe "handle {:insert, ...}" do
    test "merges a peer-broadcast {:insert, ...} into local ETS" do
      key = {{:user, 7}, :notifications, "c1"}

      Phoenix.PubSub.broadcast(Hologram.PubSub, gossip_topic(), {:insert, key, @timestamp})

      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == [{key, @timestamp}]
    end

    test "keeps the later timestamp when an older peer insert arrives for an existing key" do
      key = {{:user, 7}, :notifications, "c1"}
      :ok = insert(key, @timestamp + 10)

      Phoenix.PubSub.broadcast(Hologram.PubSub, gossip_topic(), {:insert, key, @timestamp})

      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == [{key, @timestamp + 10}]
    end

    test "takes the later timestamp when a newer peer insert arrives for an existing key" do
      key = {{:user, 7}, :notifications, "c1"}
      :ok = insert(key, @timestamp)

      Phoenix.PubSub.broadcast(Hologram.PubSub, gossip_topic(), {:insert, key, @timestamp + 10})

      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == [{key, @timestamp + 10}]
    end
  end

  describe "handle {:purge, ...}" do
    test "deletes the tombstone for the key" do
      key = {{:user, 7}, :notifications, "c1"}
      :ok = insert(key, @timestamp)

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        gossip_topic(),
        {:purge, key, @timestamp + 10}
      )

      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == []
    end

    # A peer answers a sync request out of its own table, which can still hold the
    # tombstone this purge cancelled. The purge has to outrank it on arrival, or the
    # re-grant it recorded is undone.
    test "keeps a purged key out when a later sync reply carries the cancelled tombstone" do
      key = {{:user, 7}, :notifications, "c1"}

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        gossip_topic(),
        {:purge, key, @timestamp + 10}
      )

      :sys.get_state(Tombstone)

      send(Process.whereis(Tombstone), {:sync_reply, [{key, @timestamp}]})

      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == []
    end

    # The purge cancels the revocation it superseded, not one that came after it.
    test "admits a revocation newer than the purge that preceded it" do
      key = {{:user, 7}, :notifications, "c1"}

      Phoenix.PubSub.broadcast(Hologram.PubSub, gossip_topic(), {:purge, key, @timestamp})

      :sys.get_state(Tombstone)

      send(Process.whereis(Tombstone), {:sync_reply, [{key, @timestamp + 10}]})

      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == [{key, @timestamp + 10}]
    end

    # A node that has not been upgraded still gossips the timeless shape.
    test "accepts a purge from a peer that sends no time with it" do
      key = {{:user, 7}, :notifications, "c1"}
      :ok = insert(key, @timestamp)

      Phoenix.PubSub.broadcast(Hologram.PubSub, gossip_topic(), {:purge, key})

      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == []
    end
  end

  describe "handle :sweep_expired" do
    test "deletes entries whose created_at is older than the TTL" do
      key = {{:user, 7}, :notifications, "c1"}
      :ok = insert(key, @timestamp)

      send(Tombstone, :sweep_expired)
      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == []
    end

    test "preserves entries within the TTL" do
      key = {{:user, 7}, :notifications, "c1"}
      now = System.system_time(:millisecond)
      :ok = insert(key, now)

      send(Tombstone, :sweep_expired)
      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == [{key, now}]
    end
  end

  describe "handle {:sync_purges, ...}" do
    test "records a peer's purge markers" do
      key = {{:user, 7}, :notifications, "c1"}

      send(Process.whereis(Tombstone), {:sync_purges, [{key, @timestamp}]})

      :sys.get_state(Tombstone)

      assert :ets.lookup(purges_table_name(), key) == [{key, @timestamp}]
    end

    # Replies come from different nodes and land in whatever order they land, so a purge
    # that arrives after the tombstone it cancels still has to cancel it.
    test "cancels a tombstone the purge supersedes, even when it arrived first" do
      key = {{:user, 7}, :notifications, "c1"}

      send(Process.whereis(Tombstone), {:sync_reply, [{key, @timestamp}]})

      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == [{key, @timestamp}]

      send(Process.whereis(Tombstone), {:sync_purges, [{key, @timestamp + 10}]})

      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == []
    end

    # The purge cancels what preceded it, not a revocation that came after.
    test "leaves a tombstone newer than the purge alone" do
      key = {{:user, 7}, :notifications, "c1"}

      send(Process.whereis(Tombstone), {:sync_reply, [{key, @timestamp + 10}]})

      :sys.get_state(Tombstone)

      send(Process.whereis(Tombstone), {:sync_purges, [{key, @timestamp}]})

      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == [{key, @timestamp + 10}]
    end

    test "keeps the later marker when peers disagree on when a key was purged" do
      key = {{:user, 7}, :notifications, "c1"}

      send(Process.whereis(Tombstone), {:sync_purges, [{key, @timestamp + 10}]})
      send(Process.whereis(Tombstone), {:sync_purges, [{key, @timestamp}]})

      :sys.get_state(Tombstone)

      assert :ets.lookup(purges_table_name(), key) == [{key, @timestamp + 10}]
    end
  end

  describe "handle {:sync_reply, ...}" do
    test "merges a peer's tombstones into ETS" do
      key = {{:user, 7}, :notifications, "c1"}

      send(Process.whereis(Tombstone), {:sync_reply, [{key, @timestamp}]})

      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == [{key, @timestamp}]
    end

    # A reply arrives through the same per-entry rule as a gossiped insert, so a peer
    # holding an older record for a key cannot roll this node's back.
    test "keeps the later timestamp when a reply carries an older entry for an existing key" do
      key = {{:user, 7}, :notifications, "c1"}
      :ok = insert(key, @timestamp + 10)

      send(Process.whereis(Tombstone), {:sync_reply, [{key, @timestamp}]})

      :sys.get_state(Tombstone)

      assert :ets.lookup(ets_table_name(), key) == [{key, @timestamp + 10}]
    end

    # Readers look the keys up while the reply is merged, so the order shows only in the inserts.
    test "merges the tombstones under revoked keys before the others" do
      key_1 = {{:instance, "i1"}, :notifications, "c1"}
      key_2 = {{:instance, "i2"}, :notifications, "c2"}
      revoked_key_1 = revoked_key(key_1)
      revoked_key_2 = revoked_key(key_2)

      # The second pair is of a database instance (see key/1).
      reply = [
        {key_1, @timestamp},
        {{"my-db", key_2}, @timestamp},
        {revoked_key_1, @timestamp},
        {{"my-db", revoked_key_2}, @timestamp}
      ]

      tombstone_pid = Process.whereis(Tombstone)
      :erlang.trace_pattern({:ets, :insert, 2}, true, [])
      on_exit(fn -> :erlang.trace_pattern({:ets, :insert, 2}, false, []) end)
      :erlang.trace(tombstone_pid, true, [:call])

      send(tombstone_pid, {:sync_reply, reply})
      :sys.get_state(Tombstone)
      :erlang.trace(tombstone_pid, false, [:call])

      ref = :erlang.trace_delivered(tombstone_pid)
      assert_receive {:trace_delivered, ^tombstone_pid, ^ref}

      table_name = ets_table_name()

      inserted_keys =
        for _entry <- reply do
          assert_received {:trace, ^tombstone_pid, :call,
                           {:ets, :insert, [^table_name, {key, @timestamp}]}}

          key
        end

      assert inserted_keys == [
               revoked_key_1,
               {"my-db", revoked_key_2},
               key_1,
               {"my-db", key_2}
             ]
    end
  end

  describe "handle {:nodeup, ...}" do
    # A boot-time request only reaches peers this node can already see. Watching joins is
    # what lets a store that booted into a still-forming cluster catch up afterwards.
    test "asks the joining node for what it holds" do
      Phoenix.PubSub.subscribe(Hologram.PubSub, gossip_topic())

      tombstone_pid = Process.whereis(Tombstone)

      send(tombstone_pid, {:nodeup, node()})

      assert_receive {:sync_request, ^tombstone_pid}
    end
  end

  describe "handle {:sync_request, ...}" do
    # A peer that never heard a purge would otherwise hand back the tombstone it
    # cancelled, undoing the re-grant on whoever synced from it.
    test "answers with the purge markers as well as the tombstones" do
      tombstone_key = {{:user, 7}, :notifications, "c1"}
      purged_key = {{:user, 7}, :notifications, "c2"}

      :ok = insert(tombstone_key, @timestamp)

      Phoenix.PubSub.broadcast(
        Hologram.PubSub,
        gossip_topic(),
        {:purge, purged_key, @timestamp}
      )

      :sys.get_state(Tombstone)

      send(Process.whereis(Tombstone), {:sync_request, self()})

      assert_receive {:sync_reply, [{^tombstone_key, @timestamp}]}
      assert_receive {:sync_purges, [{^purged_key, @timestamp}]}
    end

    test "replies to the requester via direct send/2 with the current ETS dump" do
      key = {{:user, 7}, :notifications, "c1"}
      :ok = insert(key, @timestamp)

      Phoenix.PubSub.broadcast(Hologram.PubSub, gossip_topic(), {:sync_request, self()})

      assert_receive {:sync_reply, [{^key, @timestamp}]}
    end

    test "replies with an empty list when the ETS table is empty" do
      Phoenix.PubSub.broadcast(Hologram.PubSub, gossip_topic(), {:sync_request, self()})

      assert_receive {:sync_reply, []}
    end
  end

  describe "key/1" do
    test "returns the given key for the default instance" do
      assert key({{:user, 7}, :notifications, "c1"}) == {{:user, 7}, :notifications, "c1"}
    end

    test "names any other instance in the key" do
      start_supervised!(Store)

      instance = Instance.new("my_db")
      Instance.put_current(instance)

      assert key({{:user, 7}, :notifications, "c1"}) ==
               {instance.id, {{:user, 7}, :notifications, "c1"}}

      assert key({{:user, 7}, :notifications}) == {instance.id, {{:user, 7}, :notifications}}
    end
  end

  describe "newest/2" do
    test "returns nil when there is no tombstone" do
      assert newest(@sub_key, @identities) == nil
    end

    test "returns the time of a tombstone under any of the identities" do
      for identity <- @identities,
          key <- [{identity, :notifications, "c1"}, {identity, :notifications}] do
        insert(key, @timestamp)
        assert newest(@sub_key, @identities) == @timestamp

        :ets.delete(ets_table_name(), key)
      end
    end

    test "returns the newest time when there are several tombstones" do
      insert({{:user, 7}, :notifications, "c1"}, @timestamp)
      insert({{:session, "session-1"}, :notifications}, @timestamp + 2)
      insert({{:instance, "instance-1"}, :notifications, "c1"}, @timestamp + 1)

      assert newest(@sub_key, @identities) == @timestamp + 2
    end

    test "ignores tombstones under other identities, channels and cids" do
      insert({{:user, 8}, :notifications, "c1"}, @timestamp)
      insert({{:user, 7}, :alerts}, @timestamp)
      insert({{:user, 7}, :notifications, "c2"}, @timestamp)

      assert newest(@sub_key, @identities) == nil
    end

    test "reads the tombstones of the calling process's instance only" do
      start_supervised!(Store)

      insert({{:user, 7}, :notifications, "c1"}, @timestamp)

      instance = Instance.new("my_db")
      Instance.put_current(instance)

      assert newest(@sub_key, @identities) == nil

      own_key = key({{:user, 7}, :notifications, "c1"})
      insert(own_key, @timestamp + 1)
      assert newest(@sub_key, @identities) == @timestamp + 1
    end
  end

  describe "revoked?/4" do
    test "returns false when there is no tombstone" do
      refute revoked?(@sub_key, @identities, @timestamp)
    end

    test "returns true for a removal at or after the given time, under any of the identities" do
      keys = [
        {{:user, 7}, :notifications, "c1"},
        {{:user, 7}, :notifications},
        {{:session, "session-1"}, :notifications, "c1"},
        {{:session, "session-1"}, :notifications},
        {{:instance, "instance-1"}, :notifications}
      ]

      for key <- keys do
        insert(key, @timestamp)

        assert revoked?(@sub_key, @identities, @timestamp - 1)
        assert revoked?(@sub_key, @identities, @timestamp)
        refute revoked?(@sub_key, @identities, @timestamp + 1)

        :ets.delete(ets_table_name(), key)
      end
    end

    test "returns true for a removal of the instance's binding at or after the given time" do
      key = {{:instance, "instance-1"}, :notifications, "c1"}

      insert(revoked_key(key), @timestamp)
      insert(key, @timestamp)

      assert revoked?(@sub_key, @identities, @timestamp - 1)
      assert revoked?(@sub_key, @identities, @timestamp)
      refute revoked?(@sub_key, @identities, @timestamp + 1)
    end

    test "goes by the time of the instance's removal when the plain tombstone is newer" do
      key = {{:instance, "instance-1"}, :notifications, "c1"}

      insert(revoked_key(key), @timestamp)
      insert(key, @timestamp + 5)

      assert revoked?(@sub_key, @identities, @timestamp)
      refute revoked?(@sub_key, @identities, @timestamp + 1)
    end

    # A node on an earlier release leaves it behind when the subscription is made again.
    test "ignores the tombstone of the instance's removal when the plain one is gone" do
      key = {{:instance, "instance-1"}, :notifications, "c1"}

      insert(revoked_key(key), @timestamp)
      insert(key, @timestamp)
      assert revoked?(@sub_key, @identities, @timestamp)

      send(Tombstone, {:purge, key, @timestamp})
      :sys.get_state(Tombstone)

      refute revoked?(@sub_key, @identities, @timestamp)
    end

    test "ignores the instance's cancelled removal when a command's delete came after" do
      key = {{:instance, "instance-1"}, :notifications, "c1"}

      insert(revoked_key(key), @timestamp)
      insert(key, @timestamp)

      send(Tombstone, {:purge, key, @timestamp + 1})
      :sys.get_state(Tombstone)

      insert(key, @timestamp + 2)

      refute revoked?(@sub_key, @identities, @timestamp)
    end

    test "counts the instance's removal made after an earlier one was cancelled" do
      key = {{:instance, "instance-1"}, :notifications, "c1"}

      send(Tombstone, {:purge, key, @timestamp})
      :sys.get_state(Tombstone)

      insert(revoked_key(key), @timestamp + 1)
      insert(key, @timestamp + 1)

      assert revoked?(@sub_key, @identities, @timestamp)
    end

    test "doesn't count an own removal, but counts a later one under the same key" do
      keys = [
        {{:user, 7}, :notifications, "c1"},
        {{:session, "session-1"}, :notifications}
      ]

      for key <- keys do
        own_removals = %{key => @timestamp}

        insert(key, @timestamp)
        refute revoked?(@sub_key, @identities, @timestamp - 1, own_removals)

        insert(key, @timestamp + 1)
        assert revoked?(@sub_key, @identities, @timestamp - 1, own_removals)

        :ets.delete(ets_table_name(), key)
      end
    end

    test "matches an own removal of the instance's binding with the tombstone it's told by" do
      key = {{:instance, "instance-1"}, :notifications, "c1"}
      own_removals = %{key => @timestamp}

      insert(revoked_key(key), @timestamp)
      insert(key, @timestamp)
      refute revoked?(@sub_key, @identities, @timestamp, own_removals)

      insert(revoked_key(key), @timestamp + 1)
      insert(key, @timestamp + 1)
      assert revoked?(@sub_key, @identities, @timestamp, own_removals)
    end

    test "counts a removal under another key than the own one, also an earlier one" do
      own_removals = %{{{:user, 7}, :notifications, "c1"} => @timestamp + 5}

      insert({{:user, 7}, :notifications, "c1"}, @timestamp + 5)
      refute revoked?(@sub_key, @identities, @timestamp, own_removals)

      insert({{:user, 7}, :notifications}, @timestamp + 1)
      assert revoked?(@sub_key, @identities, @timestamp, own_removals)
    end

    test "doesn't count a removal before the given time when the own one is older still" do
      key = {{:user, 7}, :notifications, "c1"}
      insert(key, @timestamp - 1)

      refute revoked?(@sub_key, @identities, @timestamp, %{key => @timestamp - 5})
    end

    test "ignores the instance's plain binding-level tombstone" do
      insert({{:instance, "instance-1"}, :notifications, "c1"}, @timestamp)

      refute revoked?(@sub_key, @identities, @timestamp)
    end

    test "ignores removals under other identities, channels and cids" do
      insert({{:user, 8}, :notifications, "c1"}, @timestamp)
      insert({{:user, 7}, :alerts}, @timestamp)
      insert({{:user, 7}, :notifications, "c2"}, @timestamp)

      refute revoked?(@sub_key, @identities, @timestamp)
    end

    test "reads the tombstones of the calling process's instance only" do
      start_supervised!(Store)

      insert({{:user, 7}, :notifications, "c1"}, @timestamp)

      instance = Instance.new("my_db")
      Instance.put_current(instance)

      refute revoked?(@sub_key, @identities, @timestamp)

      own_key = key({{:user, 7}, :notifications, "c1"})
      insert(own_key, @timestamp)
      assert revoked?(@sub_key, @identities, @timestamp)
    end
  end

  test "revoked_key/1" do
    binding_key = {{:instance, "instance-1"}, :notifications, "c1"}

    assert revoked_key(binding_key) == {:revoked, binding_key}
  end

  describe "start_link/1" do
    test "starts under a supervisor and registers itself by module name" do
      assert process_name_registered?(Tombstone)
    end

    test "creates the backing ETS table" do
      assert :ets.info(ets_table_name()) != :undefined
    end

    # The reason the sync request does not wait: a node that is accepting requests has
    # to serve them. Against a blocking boot sync this call exits on its own timeout.
    test "serves an insert straight away, without waiting on peers" do
      :ok = stop_supervised(Tombstone)

      start_supervised!(Tombstone)

      key = {{:user, 7}, :notifications, "c1"}

      assert insert(key, @timestamp) == :ok
      assert :ets.lookup(ets_table_name(), key) == [{key, @timestamp}]
    end

    test "starts with an empty table when no peer replies" do
      :ok = stop_supervised(Tombstone)

      start_supervised!(Tombstone)

      # A synchronous call returns only once init/1 has run.
      :sys.get_state(Tombstone)

      assert :ets.tab2list(ets_table_name()) == []
    end

    # Asking is per connected node, so there is nobody to ask here. That a peer receives
    # the request and answers it is cluster-suite territory - what this pins is that
    # starting up asks without waiting, and stays open to gossip afterwards.
    test "still merges a steady-state {:insert, ...} a peer publishes after starting" do
      :ok = stop_supervised(Tombstone)

      start_supervised!(Tombstone)

      key = {{:user, 7}, :notifications, "c1"}

      Phoenix.PubSub.broadcast(Hologram.PubSub, gossip_topic(), {:insert, key, @timestamp})

      wait_until(fn -> :ets.lookup(ets_table_name(), key) == [{key, @timestamp}] end)

      assert :ets.lookup(ets_table_name(), key) == [{key, @timestamp}]
    end
  end
end
