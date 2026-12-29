defmodule Hologram.Realtime.SubscriptionRegistryTest do
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Realtime.SubscriptionRegistry

  alias Hologram.Realtime
  alias Hologram.Realtime.Handshake
  alias Hologram.Realtime.SubscriptionRegistry

  # Shortened so tests exercising the timeout path don't each pay the production
  # window, which is sized for a slow client connection.
  @attach_wait_ms 50

  # For tests that inspect or release a parked caller themselves. Fifty milliseconds is less than
  # a slow runner can take between parking a caller and seeing it parked, so a caller parked under
  # the short window can time out before the test gets to it. Under this one it stays parked until
  # the test releases it, firing its timer by hand where the timer's answer is what is under test.
  @parked_wait_ms 60_000

  setup context do
    # Parking a caller asks the cluster over PubSub, so it must be up first - the same
    # order Hologram.Application starts them in.
    wait_for_process_cleanup(Hologram.PubSub)
    start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})

    attach_wait_ms = Map.get(context, :attach_wait_ms, @attach_wait_ms)

    wait_for_process_cleanup(SubscriptionRegistry)
    start_supervised!({SubscriptionRegistry, attach_wait_ms: attach_wait_ms})

    :ok
  end

  defp flush_remote_requests do
    receive do
      {:apply_deltas_remote, _instance_id, _adds, _drops, _user_id, _registry_pid, _slot} ->
        flush_remote_requests()
    after
      0 -> :ok
    end
  end

  # Issues apply_deltas/4 from a task and returns once the registry has actually
  # parked it, so a test can attach without racing the park.
  defp park_apply_deltas(instance_id, adds, drops, authorizing_user_id) do
    task = Task.async(fn -> apply_deltas(instance_id, adds, drops, authorizing_user_id) end)

    wait_until(fn ->
      SubscriptionRegistry
      |> :sys.get_state()
      |> Map.fetch!(:waiters)
      |> Map.has_key?(instance_id)
    end)

    task
  end

  # Sends the registry what the parked caller's own timer sends when the window elapses. The waiter
  # ref doubles as the timer's ref, so a stale ref fires a timer whose waiter is gone.
  defp fire_park_timer(instance_id, waiter_ref) do
    send(
      Process.whereis(SubscriptionRegistry),
      {:apply_deltas_timeout, instance_id, waiter_ref}
    )
  end

  # The ref a parked caller carries, which the connection's holder echoes back to address
  # exactly that waiter.
  defp parked_waiter_ref(instance_id) do
    [{_from, waiter_ref, _adds, _drops, _user_id, _started_at, _add_times}] =
      SubscriptionRegistry
      |> :sys.get_state()
      |> Map.fetch!(:waiters)
      |> Map.fetch!(instance_id)

    waiter_ref
  end

  defp grants_of(instance_id) do
    [{^instance_id, entry}] = :ets.lookup(ets_table_name(), instance_id)
    Map.get(entry, :grants)
  end

  defp replaced_at_of(instance_id) do
    [{^instance_id, entry}] = :ets.lookup(ets_table_name(), instance_id)
    Map.get(entry, :replaced_at)
  end

  defp sse_pid_of(instance_id) do
    [{^instance_id, entry}] = :ets.lookup(ets_table_name(), instance_id)
    entry.sse_pid
  end

  # Attaches a connection of one user with the given bindings, then one of another user onto its
  # entry, and returns what the second attach did.
  defp supersede(prior_user_id, new_user_id, bindings) do
    prior_pid = spawn(fn -> Process.sleep(:infinity) end)
    new_pid = spawn(fn -> Process.sleep(:infinity) end)

    attach_connection("test-instance-id", nil, prior_user_id, prior_pid, bindings)
    attach_connection("test-instance-id", nil, new_user_id, new_pid, [])
  end

  # Gives the binding the time in the entry's `:since` or `:withheld` map.
  defp put_time_at(instance_id, kind, key, time) do
    [{^instance_id, entry}] = :ets.lookup(ets_table_name(), instance_id)
    new_entry = Map.update!(entry, kind, &Map.replace!(&1, key, time))

    :ets.insert(ets_table_name(), {instance_id, new_entry})
  end

  defp put_user_since(instance_id, time) do
    [{^instance_id, entry}] = :ets.lookup(ets_table_name(), instance_id)
    :ets.insert(ets_table_name(), {instance_id, %{entry | user_since: time}})
  end

  defp since_of(instance_id) do
    [{^instance_id, entry}] = :ets.lookup(ets_table_name(), instance_id)
    entry.since
  end

  # The times of the bindings that are silent but not withheld.
  defp unheard_of(instance_id) do
    withheld_keys = withheld_keys_of(instance_id)

    for {key, {_owner_id, _made_at, silent_from}} <- timed_bindings_of(instance_id),
        silent_from != nil,
        key not in withheld_keys,
        into: %{},
        do: {key, silent_from}
  end

  defp user_since_of(instance_id) do
    [{^instance_id, entry}] = :ets.lookup(ets_table_name(), instance_id)
    entry.user_since
  end

  defp withheld_keys_of(instance_id) do
    instance_id
    |> withheld_of()
    |> Map.keys()
    |> Enum.sort()
  end

  defp withheld_of(instance_id) do
    [{^instance_id, entry}] = :ets.lookup(ets_table_name(), instance_id)
    entry.withheld
  end

  describe "apply_deltas/4" do
    test "adds new bindings tagged with authorizing_user_id" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

      {add_keys, drop_keys} =
        apply_deltas(
          "test-instance-id",
          [{:room_a, "page"}, {:room_b, "comp_1"}],
          [],
          "test-user-id"
        )

      assert Enum.sort(add_keys) == [{:room_a, "page"}, {:room_b, "comp_1"}]
      assert drop_keys == []

      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")

      assert entry.bindings == %{
               {:room_a, "page"} => "test-user-id",
               {:room_b, "comp_1"} => "test-user-id"
             }
    end

    test "drops existing bindings" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

      apply_deltas(
        "test-instance-id",
        [{:room_a, "page"}, {:room_b, "comp_1"}],
        [],
        "test-user-id"
      )

      {add_keys, drop_keys} =
        apply_deltas("test-instance-id", [], [{:room_a, "page"}], "test-user-id")

      assert add_keys == []
      assert Enum.sort(drop_keys) == [{:room_a, "page"}]

      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")

      assert entry.bindings == %{{:room_b, "comp_1"} => "test-user-id"}
    end

    test "is a no-op when re-adding an already-present key (does not retag)" do
      attach_connection("test-instance-id", nil, "test-original-user-id", self(), [])

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-original-user-id")

      {add_keys, _drop_keys} =
        apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-different-user-id")

      assert add_keys == []

      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")

      assert entry.bindings == %{{:room_a, "page"} => "test-original-user-id"}
    end

    test "is a no-op when dropping a missing key" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

      {_add_keys, drop_keys} =
        apply_deltas("test-instance-id", [], [{:room_b, "comp_1"}], "test-user-id")

      assert drop_keys == []

      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")

      assert entry.bindings == %{{:room_a, "page"} => "test-user-id"}
    end

    test "applies mixed adds and drops in a single call" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

      apply_deltas(
        "test-instance-id",
        [{:room_a, "page"}, {:room_b, "comp_1"}],
        [],
        "test-user-id"
      )

      {add_keys, drop_keys} =
        apply_deltas(
          "test-instance-id",
          [{:room_c, "comp_2"}],
          [{:room_a, "page"}],
          "test-user-id"
        )

      assert Enum.sort(add_keys) == [{:room_c, "comp_2"}]
      assert Enum.sort(drop_keys) == [{:room_a, "page"}]

      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")

      assert entry.bindings == %{
               {:room_b, "comp_1"} => "test-user-id",
               {:room_c, "comp_2"} => "test-user-id"
             }
    end

    test "persists authorizing_user_id per binding for both anonymous and authenticated values" do
      sse_pid_anon = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id-anon", sse_pid_anon)

      apply_deltas("test-instance-id-anon", [{:room_x, "page"}], [], nil)

      [{"test-instance-id-anon", anon_entry}] =
        :ets.lookup(ets_table_name(), "test-instance-id-anon")

      assert anon_entry.bindings == %{{:room_x, "page"} => nil}

      sse_pid_auth = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id-auth", sse_pid_auth)

      apply_deltas("test-instance-id-auth", [{:room_y, "page"}], [], "test-user-id")

      [{"test-instance-id-auth", auth_entry}] =
        :ets.lookup(ets_table_name(), "test-instance-id-auth")

      assert auth_entry.bindings == %{{:room_y, "page"} => "test-user-id"}
    end

    test "sends {:sub, channel} to sse_pid on add of the channel's first cid-binding" do
      :ok = register_connection("test-instance-id", self())

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

      assert_receive {:sub, :room_a}
    end

    test "sends {:unsub, channel} to sse_pid on drop of the channel's last cid-binding" do
      :ok = register_connection("test-instance-id", self())

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

      assert_receive {:sub, :room_a}

      apply_deltas("test-instance-id", [], [{:room_a, "page"}], "test-user-id")

      assert_receive {:unsub, :room_a}
    end

    test "sends no message when the channel still has other cid-bindings after the add" do
      :ok = register_connection("test-instance-id", self())

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

      assert_receive {:sub, :room_a}

      apply_deltas("test-instance-id", [{:room_a, "comp_1"}], [], "test-user-id")

      refute_receive {:sub, :room_a}
    end

    test "sends no message when the channel still has other cid-bindings after the drop" do
      :ok = register_connection("test-instance-id", self())

      apply_deltas(
        "test-instance-id",
        [{:room_a, "page"}, {:room_a, "comp_1"}],
        [],
        "test-user-id"
      )

      assert_receive {:sub, :room_a}

      apply_deltas("test-instance-id", [], [{:room_a, "comp_1"}], "test-user-id")

      refute_receive {:unsub, :room_a}
    end

    test "preserves the surviving cid's binding when another cid for the same channel is dropped" do
      :ok = register_connection("test-instance-id", self())

      apply_deltas(
        "test-instance-id",
        [{:room_a, "page"}, {:room_a, "comp_1"}],
        [],
        "test-user-id"
      )

      apply_deltas("test-instance-id", [], [{:room_a, "comp_1"}], "test-user-id")

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => "test-user-id"}
    end

    test "sends no messages on idempotent re-add or idempotent drop-of-missing" do
      :ok = register_connection("test-instance-id", self())

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

      assert_receive {:sub, :room_a}

      # Re-add an already-present key
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

      refute_receive {:sub, _channel}
      refute_receive {:unsub, _channel}

      # Drop a missing key
      apply_deltas("test-instance-id", [], [{:room_b, "comp_1"}], "test-user-id")

      refute_receive {:sub, _channel}
      refute_receive {:unsub, _channel}
    end

    test "parks the caller for the wait window when no entry exists" do
      started_at = System.monotonic_time(:millisecond)

      apply_deltas("test-unknown-instance-id", [{:room_a, "page"}], [], "test-user-id")

      elapsed_ms = System.monotonic_time(:millisecond) - started_at

      assert elapsed_ms >= @attach_wait_ms
    end

    test "returns the input adds and drops when no connection attaches within the wait window" do
      adds = [{:room_a, "page"}, {:room_b, "comp_1"}]
      drops = [{:room_c, "page"}]

      {add_keys, drop_keys} =
        apply_deltas("test-unknown-instance-id", adds, drops, "test-user-id")

      assert Enum.sort(add_keys) == Enum.sort(adds)
      assert Enum.sort(drop_keys) == Enum.sort(drops)
    end

    test "creates no entry when no connection attaches within the wait window" do
      apply_deltas("test-unknown-instance-id", [{:room_a, "page"}], [], "test-user-id")

      assert :ets.lookup(ets_table_name(), "test-unknown-instance-id") == []
    end

    test "sends no zero-crossing messages when no connection attaches within the wait window" do
      apply_deltas("test-unknown-instance-id", [{:room_a, "page"}], [], "test-user-id")

      refute_receive {:sub, _channel}
      refute_receive {:unsub, _channel}
    end

    test "discards the parked caller once the wait window has elapsed" do
      apply_deltas("test-unknown-instance-id", [{:room_a, "page"}], [], "test-user-id")

      assert :sys.get_state(SubscriptionRegistry).waiters == %{}
    end

    test "asks the connection's holder to apply the deltas when the caller is parked" do
      instance_id = "test-unknown-instance-id"
      Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.instance_announce_topic(instance_id))

      registry_pid = Process.whereis(SubscriptionRegistry)

      capture_log(fn ->
        apply_deltas(instance_id, [{:room_a, "page"}], [{:room_b, "comp_1"}], "test-user-id")
      end)

      assert_receive {:apply_deltas_remote, ^instance_id, [{:room_a, "page"}],
                      [{:room_b, "comp_1"}], "test-user-id", ^registry_pid, {waiter_ref, nil}}

      assert is_reference(waiter_ref)
    end

    test "asks nobody when the connection is registered on this node" do
      :ok = register_connection("test-instance-id", self())

      Phoenix.PubSub.subscribe(
        Hologram.PubSub,
        Realtime.instance_announce_topic("test-instance-id")
      )

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

      refute_receive {:apply_deltas_remote, _instance_id, _adds, _drops, _user_id, _registry_pid,
                      _slot}
    end

    test "repeats the ask while the caller stays parked" do
      stop_supervised!(SubscriptionRegistry)

      start_supervised!({SubscriptionRegistry, attach_wait_ms: 200, republish_interval_ms: 10})

      instance_id = "test-unknown-instance-id"
      Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.instance_announce_topic(instance_id))

      capture_log(fn ->
        apply_deltas(instance_id, [{:room_a, "page"}], [], "test-user-id")
      end)

      assert_receive {:apply_deltas_remote, ^instance_id, [{:room_a, "page"}], [], "test-user-id",
                      _registry_pid, {waiter_ref, nil}}

      assert_receive {:apply_deltas_remote, ^instance_id, [{:room_a, "page"}], [], "test-user-id",
                      _registry_pid, {^waiter_ref, nil}}
    end

    test "stops repeating once the caller is released" do
      stop_supervised!(SubscriptionRegistry)

      start_supervised!({SubscriptionRegistry, attach_wait_ms: 2_000, republish_interval_ms: 10})

      instance_id = "test-instance-id"
      Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.instance_announce_topic(instance_id))

      task = park_apply_deltas(instance_id, [{:room_a, "page"}], [], "test-user-id")

      assert_receive {:apply_deltas_remote, ^instance_id, _adds, _drops, _user_id, registry_pid,
                      slot}

      send(registry_pid, {:apply_deltas_remote_reply, instance_id, slot, {[], []}})
      Task.await(task)

      # Give in-flight ticks time to drain, then a released waiter must stay silent.
      Process.sleep(50)
      flush_remote_requests()

      refute_receive {:apply_deltas_remote, _instance_id, _adds, _drops, _user_id, _registry_pid,
                      _slot},
                     100
    end

    test "logs the unapplied deltas when no connection attaches within the wait window" do
      log =
        capture_log(fn ->
          apply_deltas(
            "test-unknown-instance-id",
            [{:room_a, "page"}],
            [{:room_b, "comp_1"}],
            "test-user-id"
          )
        end)

      assert log =~ ~s(No connection attached for instance "test-unknown-instance-id")
      assert log =~ "within #{@attach_wait_ms}ms"
      assert log =~ ~s(adds: [room_a: "page"])
      assert log =~ ~s(drops: [room_b: "comp_1"])
    end

    @tag attach_wait_ms: @parked_wait_ms
    test "logs nothing when a connection attaches within the wait window" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)

      log =
        capture_log(fn ->
          task = park_apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

          attach_connection("test-instance-id", "test-session-id", "test-user-id", sse_pid, [])

          Task.await(task)
        end)

      refute log =~ "No connection attached"
    end

    test "takes an add for a withheld key as new" do
      supersede("user-1", nil, [{{:room_a, "page"}, "user-1"}, {{:room_b, "page"}, "user-1"}])

      assert apply_deltas("test-instance-id", [{:room_a, "page"}], [], "user-2") ==
               {[{:room_a, "page"}], []}

      assert bindings_of("test-instance-id") == %{
               {:room_a, "page"} => "user-2",
               {:room_b, "page"} => "user-1"
             }

      assert withheld_keys_of("test-instance-id") == [{:room_b, "page"}]
    end

    test "records when a binding of a user the entry doesn't know was made" do
      attach_connection("test-instance-id", nil, "my-user", self(), [])
      before_add = System.system_time(:millisecond)

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "other-user")
      apply_deltas("test-instance-id", [{:room_b, "page"}], [], "my-user")
      apply_deltas("test-instance-id", [{:room_c, "page"}], [], nil)

      assert %{{:room_a, "page"} => made_at} = unheard = unheard_of("test-instance-id")
      assert map_size(unheard) == 1
      assert made_at >= before_add

      assert map_size(deliverable_bindings_of("test-instance-id")) == 3
    end

    test "takes an add for an unheard key as new" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, nil, self(), [])
      apply_deltas("test-instance-id", [key], [], "my-user")
      put_time_at("test-instance-id", :since, key, 1_000)

      before_add = System.system_time(:millisecond)

      assert apply_deltas("test-instance-id", [key], [], "my-user") == {[key], []}
      assert %{^key => made_at} = unheard_of("test-instance-id")
      assert made_at >= before_add
    end

    test "keeps the time of an unheard binding until it is dropped" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, nil, self(), [])
      apply_deltas("test-instance-id", [key], [], "my-user")
      put_time_at("test-instance-id", :since, key, 1_000)

      apply_deltas("test-instance-id", [{:room_b, "page"}], [], "my-user")
      assert %{^key => 1_000} = unheard_of("test-instance-id")

      apply_deltas("test-instance-id", [], [key], nil)
      refute is_map_key(unheard_of("test-instance-id"), key)
    end

    test "drops a withheld binding with its mark" do
      key = {:room_a, "page"}
      supersede("user-1", nil, [{key, "user-1"}])

      assert apply_deltas("test-instance-id", [], [key], nil) == {[], [key]}
      assert bindings_of("test-instance-id") == %{}
      assert withheld_keys_of("test-instance-id") == []
    end
  end

  describe "apply_deltas/6" do
    test "applies a command that started after the bindings were replaced" do
      :ok = register_connection("test-instance-id", self())
      replace_bindings("test-instance-id", [{:room_a, "page"}], "test-user-id")

      started_at = replaced_at_of("test-instance-id") + 1

      assert apply_deltas(
               "test-instance-id",
               [{:room_b, "comp_1"}],
               [{:room_a, "page"}],
               "test-user-id",
               started_at
             ) == {[{:room_b, "comp_1"}], [{:room_a, "page"}]}

      assert bindings_of("test-instance-id") == %{{:room_b, "comp_1"} => "test-user-id"}
    end

    test "applies a command that started at the moment the bindings were replaced" do
      :ok = register_connection("test-instance-id", self())
      replace_bindings("test-instance-id", [], "test-user-id")

      started_at = replaced_at_of("test-instance-id")

      assert apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id", started_at) ==
               {[{:room_a, "page"}], []}

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => "test-user-id"}
    end

    test "refuses a command that started before the bindings were replaced" do
      :ok = register_connection("test-instance-id", self())
      replace_bindings("test-instance-id", [{:room_a, "page"}], "test-user-id")

      assert_receive {:sub, :room_a}

      started_at = replaced_at_of("test-instance-id") - 1

      capture_log(fn ->
        assert apply_deltas(
                 "test-instance-id",
                 [{:room_b, "comp_1"}],
                 [{:room_a, "page"}],
                 "test-user-id",
                 started_at
               ) == :stale
      end)

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => "test-user-id"}

      refute_receive {:sub, _channel}
      refute_receive {:unsub, _channel}
    end

    test "logs the refused deltas" do
      :ok = register_connection("test-instance-id", self())
      replace_bindings("test-instance-id", [], "test-user-id")

      started_at = replaced_at_of("test-instance-id") - 1

      log =
        capture_log(fn ->
          apply_deltas(
            "test-instance-id",
            [{:room_a, "page"}],
            [{:room_b, "comp_1"}],
            "test-user-id",
            started_at
          )
        end)

      assert log =~ ~s(A command for instance "test-instance-id" started before)
      assert log =~ ~s(adds: [room_a: "page"])
      assert log =~ ~s(drops: [room_b: "comp_1"])
    end

    test "applies any command while the bindings were never replaced" do
      :ok = register_connection("test-instance-id", self())

      assert apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id", 0) ==
               {[{:room_a, "page"}], []}
    end

    test "applies ungated when started_at is nil" do
      :ok = register_connection("test-instance-id", self())
      replace_bindings("test-instance-id", [], "test-user-id")

      assert apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id", nil) ==
               {[{:room_a, "page"}], []}
    end

    test "asks the connection's holder with the start time when the caller is parked" do
      instance_id = "test-unknown-instance-id"
      Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.instance_announce_topic(instance_id))

      registry_pid = Process.whereis(SubscriptionRegistry)

      capture_log(fn ->
        apply_deltas(instance_id, [{:room_a, "page"}], [], "test-user-id", 1_234)
      end)

      assert_receive {:apply_deltas_remote, ^instance_id, [{:room_a, "page"}], [], "test-user-id",
                      ^registry_pid, {_waiter_ref, 1_234}}
    end

    test "repeats the ask with the start time while the caller stays parked" do
      stop_supervised!(SubscriptionRegistry)

      start_supervised!({SubscriptionRegistry, attach_wait_ms: 200, republish_interval_ms: 10})

      instance_id = "test-unknown-instance-id"
      Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.instance_announce_topic(instance_id))

      capture_log(fn ->
        apply_deltas(instance_id, [{:room_a, "page"}], [], "test-user-id", 1_234)
      end)

      assert_receive {:apply_deltas_remote, ^instance_id, _adds, _drops, _user_id, _registry_pid,
                      {waiter_ref, 1_234}}

      assert_receive {:apply_deltas_remote, ^instance_id, _adds, _drops, _user_id, _registry_pid,
                      {^waiter_ref, 1_234}}
    end

    @tag attach_wait_ms: @parked_wait_ms
    test "applies a parked command against the entry a fresh attach creates" do
      task =
        Task.async(fn ->
          apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id", 0)
        end)

      wait_until(fn ->
        SubscriptionRegistry
        |> :sys.get_state()
        |> Map.fetch!(:waiters)
        |> Map.has_key?("test-instance-id")
      end)

      attach_connection("test-instance-id", nil, nil, self(), [])

      assert Task.await(task) == {[{:room_a, "page"}], []}
      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => "test-user-id"}
    end

    test "keeps the time of an unheard binding made since the command started" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, nil, self(), [])
      apply_deltas("test-instance-id", [key], [], "my-user")
      put_time_at("test-instance-id", :since, key, 1_000)

      assert apply_deltas("test-instance-id", [key], [], "my-user", 1_000, %{key => 3_000}) ==
               {[], []}

      assert unheard_of("test-instance-id") == %{key => 1_000}
    end

    test "takes an add for an unheard key as new when the command started after it was made" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, nil, self(), [])
      apply_deltas("test-instance-id", [key], [], "my-user")
      put_time_at("test-instance-id", :since, key, 1_000)

      assert apply_deltas("test-instance-id", [key], [], "my-user", 1_001) == {[key], []}
      assert %{^key => made_at} = unheard_of("test-instance-id")
      assert made_at > 1_000
    end

    test "takes an add by another user for an unheard key as new" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, nil, self(), [])
      apply_deltas("test-instance-id", [key], [], "my-user")
      put_time_at("test-instance-id", :since, key, 1_000)

      assert apply_deltas("test-instance-id", [key], [], "other-user", 1_000) == {[key], []}
      assert bindings_of("test-instance-id") == %{key => "other-user"}
    end

    test "makes a bound key's binding again at the given time" do
      key = {:room_a, "page"}
      other_key = {:room_b, "page"}

      attach_connection("test-instance-id", nil, "my-user", self(), [])
      apply_deltas("test-instance-id", [key, other_key], [], "my-user")
      put_time_at("test-instance-id", :since, key, 1_000)
      put_time_at("test-instance-id", :since, other_key, 1_000)

      assert apply_deltas("test-instance-id", [key], [], "my-user", 2_000, %{key => 3_000}) ==
               {[], []}

      assert since_of("test-instance-id") == %{key => 3_000, other_key => 1_000}
    end

    test "keeps the time of a bound key's binding when it's later than the given one" do
      key = {:room_a, "page"}

      attach_connection("test-instance-id", nil, "my-user", self(), [])
      apply_deltas("test-instance-id", [key], [], "my-user")
      put_time_at("test-instance-id", :since, key, 4_000)

      assert apply_deltas("test-instance-id", [key], [], "my-user", 2_000, %{key => 3_000}) ==
               {[], []}

      assert since_of("test-instance-id") == %{key => 4_000}
    end

    test "keeps the time of a bound key's binding when no time is given for the key" do
      key = {:room_a, "page"}

      attach_connection("test-instance-id", nil, "my-user", self(), [])
      apply_deltas("test-instance-id", [key], [], "my-user")
      put_time_at("test-instance-id", :since, key, 1_000)

      assert apply_deltas("test-instance-id", [key], [], "my-user", 2_000) == {[], []}
      assert since_of("test-instance-id") == %{key => 1_000}
    end

    test "keeps the time of a bound key's binding when the start of the command isn't known" do
      key = {:room_a, "page"}

      attach_connection("test-instance-id", nil, "my-user", self(), [])
      apply_deltas("test-instance-id", [key], [], "my-user")
      put_time_at("test-instance-id", :since, key, 1_000)

      assert apply_deltas("test-instance-id", [key], [], "my-user", nil, %{key => 3_000}) ==
               {[], []}

      assert since_of("test-instance-id") == %{key => 1_000}
    end

    test "makes the added bindings at the given times, and now without one" do
      timed_key = {:room_a, "page"}
      other_key = {:room_b, "page"}

      attach_connection("test-instance-id", nil, "my-user", self(), [])
      before_add = System.system_time(:millisecond)

      apply_deltas("test-instance-id", [timed_key, other_key], [], "my-user", before_add, %{
        timed_key => 3_000
      })

      assert %{^timed_key => 3_000, ^other_key => made_at} = since_of("test-instance-id")
      assert made_at >= before_add
    end

    test "makes a withheld and an unheard binding at the given times" do
      withheld_key = {:room_a, "page"}
      unheard_key = {:room_b, "page"}

      supersede("user-1", nil, [{withheld_key, "user-1"}])
      apply_deltas("test-instance-id", [unheard_key], [], "user-1")
      put_time_at("test-instance-id", :since, unheard_key, 1_000)

      adds = [withheld_key, unheard_key]
      add_times = %{withheld_key => 3_000, unheard_key => 4_000}

      assert {_added, []} =
               apply_deltas("test-instance-id", adds, [], "user-1", 2_000, add_times)

      assert since_of("test-instance-id") == add_times
      assert withheld_of("test-instance-id") == %{}
    end

    test "hands an anonymous binding over to the entry's user" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, "my-user", self(), [{key, nil}])
      put_time_at("test-instance-id", :since, key, 1_000)
      put_user_since("test-instance-id", 5_000)

      # Started before the user became known, as when it runs during the login.
      assert apply_deltas("test-instance-id", [key], [], "my-user", 2_000, %{key => 3_000}) ==
               {[key], []}

      assert bindings_of("test-instance-id") == %{key => "my-user"}
      assert since_of("test-instance-id") == %{key => 3_000}
      refute_receive {:sub, :room_a}

      # A repeated ask finds the binding made already.
      assert apply_deltas("test-instance-id", [key], [], "my-user", 2_000, %{key => 3_000}) ==
               {[], []}
    end

    test "hands an anonymous binding over to the user a command logs in, once" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, nil, self(), [{key, nil}])
      put_user_since("test-instance-id", 2_000)

      assert apply_deltas("test-instance-id", [key], [], "my-user", 2_000, %{key => 3_000}) ==
               {[key], []}

      assert bindings_of("test-instance-id") == %{key => "my-user"}
      assert unheard_of("test-instance-id") == %{key => 3_000}

      # A repeated ask finds the binding made already.
      assert apply_deltas("test-instance-id", [key], [], "my-user", 2_000, %{key => 4_000}) ==
               {[], []}

      assert unheard_of("test-instance-id") == %{key => 3_000}
    end

    test "hands an anonymous binding over to the user a command switches to" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, "user-1", self(), [{key, nil}])
      put_user_since("test-instance-id", 2_000)

      assert apply_deltas("test-instance-id", [key], [], "user-2", 3_000) == {[key], []}
      assert bindings_of("test-instance-id") == %{key => "user-2"}

      update_identity("test-instance-id", self(), nil, "user-2")
      assert drop_for_identity_change("test-instance-id", self(), "user-2") == {[], []}
      assert unheard_of("test-instance-id") == %{}
    end

    test "keeps an anonymous binding from a late command of a user who logged out or was replaced" do
      key = {:room_a, "page"}

      for current_user_id <- [nil, "user-2"] do
        attach_connection("test-instance-id", nil, "user-1", self(), [{key, nil}])
        update_identity("test-instance-id", self(), nil, current_user_id)
        put_user_since("test-instance-id", 2_000)

        assert apply_deltas("test-instance-id", [key], [], "user-1", 1_999) == {[], []}
        assert bindings_of("test-instance-id") == %{key => nil}
      end
    end

    test "goes by the entry's user only when the start of the command isn't known" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, "user-1", self(), [{key, nil}])

      assert apply_deltas("test-instance-id", [key], [], "user-2", nil) == {[], []}
      assert bindings_of("test-instance-id") == %{key => nil}

      assert apply_deltas("test-instance-id", [key], [], "user-1", nil) == {[key], []}
      assert bindings_of("test-instance-id") == %{key => "user-1"}
    end

    test "keeps a user's or an anonymous binding from an add by nobody" do
      user_key = {:room_a, "page"}
      anonymous_key = {:room_b, "page"}
      bindings = %{user_key => "my-user", anonymous_key => nil}

      attach_connection("test-instance-id", nil, "my-user", self(), Map.to_list(bindings))
      started_at = user_since_of("test-instance-id")

      assert apply_deltas("test-instance-id", [user_key, anonymous_key], [], nil, started_at) ==
               {[], []}

      assert bindings_of("test-instance-id") == bindings
    end

    test "drops a taken over binding at the logout, unlike the other anonymous ones" do
      key = {:room_a, "page"}
      other_key = {:room_b, "page"}

      attach_connection("test-instance-id", nil, "my-user", self(), [
        {key, nil},
        {other_key, nil}
      ])

      apply_deltas("test-instance-id", [key], [], "my-user", System.system_time(:millisecond))
      update_identity("test-instance-id", self(), nil, nil)

      assert drop_for_identity_change("test-instance-id", self(), nil) == {[key], [:room_a]}
      assert bindings_of("test-instance-id") == %{other_key => nil}
    end

    @tag attach_wait_ms: @parked_wait_ms
    test "makes the bindings of a parked command at the given times" do
      key = {:room_a, "page"}

      task =
        Task.async(fn ->
          apply_deltas("test-instance-id", [key], [], "my-user", 2_000, %{key => 3_000})
        end)

      wait_until(fn ->
        SubscriptionRegistry
        |> :sys.get_state()
        |> Map.fetch!(:waiters)
        |> Map.has_key?("test-instance-id")
      end)

      attach_connection("test-instance-id", nil, "my-user", self(), [])

      assert Task.await(task) == {[key], []}
      assert since_of("test-instance-id") == %{key => 3_000}
    end
  end

  describe "attach_connection/8" do
    test "creates a fresh entry whose bindings field equals the supplied validated_bindings" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection(
        "test-instance-id",
        "test-session-id",
        "test-user-id",
        sse_pid,
        [
          {{:room_a, "page"}, "test-user-id"},
          {{:room_b, "comp_1"}, "test-user-id"}
        ]
      )

      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")

      assert entry.bindings == %{
               {:room_a, "page"} => "test-user-id",
               {:room_b, "comp_1"} => "test-user-id"
             }

      assert entry.sse_pid == sse_pid
      assert entry.session_id == "test-session-id"
      assert entry.user_id == "test-user-id"
    end

    test "returns the deduped list of channels in the bindings set" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)

      validated_channels =
        attach_connection(
          "test-instance-id",
          "test-session-id",
          "test-user-id",
          sse_pid,
          [
            {{:room_a, "page"}, "test-user-id"},
            {{:room_a, "comp_1"}, "test-user-id"},
            {{:room_b, "page"}, "test-user-id"}
          ]
        )

      assert Enum.sort(validated_channels) == [:room_a, :room_b]
    end

    test "persists authorizing_user_id per binding for both anonymous and authenticated values" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection(
        "test-instance-id",
        "test-session-id",
        "test-user-id",
        sse_pid,
        [
          {{:room_anon, "page"}, nil},
          {{:room_auth, "page"}, 7}
        ]
      )

      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")

      assert entry.bindings == %{
               {:room_anon, "page"} => nil,
               {:room_auth, "page"} => 7
             }
    end

    test "supersedes a prior live attachment: demonitors prior, sends :superseded, swaps the pid" do
      test_pid = self()

      # Forwards the first message it receives back to the test so we can
      # observe what the registry sent it.
      prior_pid =
        spawn(fn ->
          receive do
            msg -> send(test_pid, {:prior_received, msg})
          end
        end)

      new_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", nil, nil, prior_pid, [])
      attach_connection("test-instance-id", nil, nil, new_pid, [])

      assert_receive {:prior_received, {:close, :superseded}}

      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")

      assert entry.sse_pid == new_pid

      # Prior exits naturally after forwarding its one message; if demonitor
      # had failed, the :DOWN handler would delete the entry. Sync via an
      # unrelated GenServer call so any pending :DOWN has been processed.
      :ok = register_connection("sync-barrier", spawn(fn -> Process.sleep(:infinity) end))

      assert :ets.lookup(ets_table_name(), "test-instance-id") != []
    end

    test "keeps the prior bindings across a supersede and ignores the supplied ones" do
      prior_pid = spawn(fn -> Process.sleep(:infinity) end)
      new_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection(
        "test-instance-id",
        "test-session",
        "test-user",
        prior_pid,
        [
          {{:room_a, "page"}, "test-user"},
          {{:room_b, "comp_1"}, "test-user"}
        ]
      )

      # New client claims different bindings - registry should ignore them
      # and keep the prior canonical set.
      attach_connection(
        "test-instance-id",
        "test-session",
        "test-user",
        new_pid,
        [{{:room_c, "page"}, "test-user"}]
      )

      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")

      assert entry.bindings == %{
               {:room_a, "page"} => "test-user",
               {:room_b, "comp_1"} => "test-user"
             }

      assert entry.session_id == "test-session"
      assert entry.user_id == "test-user"
    end

    test "withholds the prior bindings another user authorized" do
      supersede("old-user", "new-user", [
        {{:room_a, "page"}, "old-user"},
        {{:room_b, "page"}, nil},
        {{:room_c, "page"}, "new-user"}
      ])

      assert bindings_of("test-instance-id") == %{
               {:room_a, "page"} => "old-user",
               {:room_b, "page"} => nil,
               {:room_c, "page"} => "new-user"
             }

      assert withheld_keys_of("test-instance-id") == [{:room_a, "page"}]
    end

    test "withholds every prior binding a user authorized from an anonymous connection" do
      supersede("old-user", nil, [
        {{:room_a, "page"}, "old-user"},
        {{:room_b, "page"}, nil}
      ])

      assert withheld_keys_of("test-instance-id") == [{:room_a, "page"}]
    end

    test "returns the channels of withheld bindings too" do
      validated_channels = supersede("old-user", nil, [{{:room_a, "page"}, "old-user"}])

      assert validated_channels == [:room_a]
    end

    test "works out anew what is withheld on each attach" do
      supersede("user-1", nil, [
        {{:room_a, "page"}, "user-1"},
        {{:room_b, "page"}, "user-2"}
      ])

      next_pid = spawn(fn -> Process.sleep(:infinity) end)
      attach_connection("test-instance-id", nil, "user-1", next_pid, [])

      assert withheld_keys_of("test-instance-id") == [{:room_b, "page"}]
    end

    test "marks a withheld binding with the time it went silent" do
      before_attach = System.system_time(:millisecond)
      supersede("old-user", nil, [{{:room_a, "page"}, "old-user"}])
      after_attach = System.system_time(:millisecond)

      assert %{{:room_a, "page"} => withheld_at} = withheld_of("test-instance-id")
      assert withheld_at in before_attach..after_attach
    end

    test "keeps the earlier time of a binding that is still withheld" do
      supersede("old-user", nil, [{{:room_a, "page"}, "old-user"}])
      put_time_at("test-instance-id", :withheld, {:room_a, "page"}, 1_000)

      next_pid = spawn(fn -> Process.sleep(:infinity) end)
      attach_connection("test-instance-id", nil, "other-user", next_pid, [])

      assert withheld_of("test-instance-id") == %{{:room_a, "page"} => 1_000}
    end

    test "keeps the time of a binding withheld on the node that handed it over" do
      handed_over = %{
        bindings: %{{:room_a, "page"} => "old-user"},
        replaced_at: nil,
        session_id: nil,
        since: %{{:room_a, "page"} => 500},
        switch_number: nil,
        user_id: "old-user",
        user_since: 400,
        withheld: %{{:room_a, "page"} => 1_000}
      }

      attach_connection("test-instance-id", nil, nil, self(), [], nil, handed_over)

      assert withheld_of("test-instance-id") == %{{:room_a, "page"} => 1_000}
    end

    test "withholds an unheard binding from the time it was made" do
      attach_connection("test-instance-id", nil, nil, self(), [])
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "my-user")
      put_time_at("test-instance-id", :since, {:room_a, "page"}, 1_000)

      next_pid = spawn(fn -> Process.sleep(:infinity) end)
      attach_connection("test-instance-id", nil, "other-user", next_pid, [])

      assert withheld_of("test-instance-id") == %{{:room_a, "page"} => 1_000}
      assert unheard_of("test-instance-id") == %{}
    end

    test "keeps the time of an unheard binding handed over, made before or after the ask" do
      handed_over = %{
        asked_at: 1_000,
        bindings: %{{:room_a, "page"} => "old-user", {:room_b, "page"} => "old-user"},
        replaced_at: nil,
        session_id: nil,
        since: %{{:room_a, "page"} => 999, {:room_b, "page"} => 1_001},
        switch_number: nil,
        user_id: "other-user",
        user_since: 400,
        withheld: %{}
      }

      attach_connection("test-instance-id", nil, nil, self(), [], nil, handed_over)

      assert withheld_of("test-instance-id") == %{
               {:room_a, "page"} => 999,
               {:room_b, "page"} => 1_001
             }
    end

    test "keeps the times of an entry of the same session and user, here or handed over" do
      key = {:room_a, "page"}
      prior_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", nil, "my-user", prior_pid, [{key, "my-user"}])
      put_time_at("test-instance-id", :since, key, 1_000)
      put_user_since("test-instance-id", 2_000)

      next_pid = spawn(fn -> Process.sleep(:infinity) end)
      validated = [{key, "my-user"}]
      attach_connection("test-instance-id", nil, "my-user", next_pid, validated, nil, nil, 3_000)

      assert since_of("test-instance-id") == %{key => 1_000}
      assert user_since_of("test-instance-id") == 2_000

      handed_over = hand_over("test-instance-id", next_pid, nil)

      attach_connection(
        "test-instance-id",
        nil,
        "my-user",
        self(),
        validated,
        nil,
        handed_over,
        3_000
      )

      assert since_of("test-instance-id") == %{key => 1_000}
      assert user_since_of("test-instance-id") == 2_000
    end

    test "keeps the times of the prior bindings but not of the user when the user changed" do
      prior_pid = spawn(fn -> Process.sleep(:infinity) end)
      attach_connection("test-instance-id", nil, nil, prior_pid, [{{:room_a, "page"}, nil}])
      put_time_at("test-instance-id", :since, {:room_a, "page"}, 1_000)
      put_user_since("test-instance-id", 2_000)

      before_attach = System.system_time(:millisecond)

      attach_connection("test-instance-id", nil, "my-user", self(), [
        {{:room_b, "page"}, "my-user"}
      ])

      assert %{{:room_a, "page"} => 1_000, {:room_b, "page"} => made_at} =
               since_of("test-instance-id")

      assert made_at >= before_attach
      assert user_since_of("test-instance-id") >= before_attach
    end

    test "takes the validated bindings and the user as of the handshake's check" do
      key = {:room_a, "page"}

      attach_connection(
        "test-instance-id",
        "session-1",
        "my-user",
        self(),
        [{key, "my-user"}],
        nil,
        nil,
        1_000
      )

      assert since_of("test-instance-id") == %{key => 1_000}
      assert user_since_of("test-instance-id") == 1_000

      # An entry of another session gives no times.
      attach_connection(
        "test-instance-id",
        "session-2",
        "my-user",
        self(),
        [{key, "my-user"}],
        nil,
        nil,
        500
      )

      assert since_of("test-instance-id") == %{key => 500}
      assert user_since_of("test-instance-id") == 500
    end

    test "gives a validated binding the later of the check and the prior time when the user changed" do
      older_key = {:room_a, "page"}
      newer_key = {:room_b, "page"}
      other_key = {:room_c, "page"}
      prior_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", nil, "user-1", prior_pid, [
        {older_key, nil},
        {newer_key, nil},
        {other_key, nil}
      ])

      put_time_at("test-instance-id", :since, older_key, 1_000)
      put_time_at("test-instance-id", :since, newer_key, 3_000)
      put_time_at("test-instance-id", :since, other_key, 1_000)

      attach_connection(
        "test-instance-id",
        nil,
        "user-2",
        self(),
        [{older_key, nil}, {newer_key, nil}],
        nil,
        nil,
        2_000
      )

      assert since_of("test-instance-id") == %{
               older_key => 2_000,
               newer_key => 3_000,
               other_key => 1_000
             }

      assert user_since_of("test-instance-id") == 2_000
    end

    test "takes a validated binding that replaces another owner's as of the handshake's check" do
      key = {:room_a, "page"}

      for {prior_owner_id, owner_id} <- [{"user-1", "user-2"}, {"user-1", nil}, {nil, "user-2"}] do
        prior_pid = spawn(fn -> Process.sleep(:infinity) end)
        instance_id = "test-instance-#{:erlang.unique_integer([:positive])}"

        attach_connection(instance_id, nil, "user-1", prior_pid, [{key, prior_owner_id}])
        put_time_at(instance_id, :since, key, 3_000)

        attach_connection(
          instance_id,
          nil,
          "user-2",
          self(),
          [{key, owner_id}],
          nil,
          nil,
          2_000
        )

        assert bindings_of(instance_id) == %{key => owner_id}
        assert since_of(instance_id) == %{key => 2_000}
      end
    end

    test "takes no time from a binding left out of an entry handed over" do
      key = {:room_a, "page"}

      handed_over = %{
        bindings: %{},
        replaced_at: nil,
        session_id: nil,
        since: %{key => 1_000},
        switch_number: nil,
        user_id: nil,
        user_since: 1_000,
        withheld: %{key => 1_000}
      }

      before_attach = System.system_time(:millisecond)

      attach_connection(
        "test-instance-id",
        nil,
        "my-user",
        self(),
        [{key, "my-user"}],
        nil,
        handed_over
      )

      assert since_of("test-instance-id")[key] >= before_attach
    end

    test "takes no times from an entry of another session" do
      key = {:room_a, "page"}
      prior_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", "session-1", "my-user", prior_pid, [{key, "my-user"}])
      put_time_at("test-instance-id", :since, key, 1_000)
      put_user_since("test-instance-id", 2_000)

      before_attach = System.system_time(:millisecond)
      attach_connection("test-instance-id", "session-2", "my-user", self(), [{key, "my-user"}])

      assert since_of("test-instance-id")[key] >= before_attach
      assert user_since_of("test-instance-id") >= before_attach
    end

    test "withholds what was handed over from the ask on" do
      handed_over = %{
        asked_at: 1_000,
        bindings: %{{:room_a, "page"} => "old-user"},
        replaced_at: nil,
        session_id: nil,
        since: %{{:room_a, "page"} => 500},
        switch_number: nil,
        user_id: "old-user",
        user_since: 400,
        withheld: %{}
      }

      attach_connection("test-instance-id", nil, nil, self(), [], nil, handed_over)

      assert withheld_of("test-instance-id") == %{{:room_a, "page"} => 1_000}
    end

    test "withholds from now on when there is no time of the ask" do
      handed_over = %{
        bindings: %{{:room_a, "page"} => "old-user"},
        replaced_at: nil,
        session_id: nil,
        since: %{{:room_a, "page"} => 500},
        switch_number: nil,
        user_id: "old-user",
        user_since: 400
      }

      before_attach = System.system_time(:millisecond)
      attach_connection("test-instance-id", nil, nil, self(), [], nil, handed_over)

      assert %{{:room_a, "page"} => withheld_at} = withheld_of("test-instance-id")
      assert withheld_at >= before_attach
    end

    test "adds the validated bindings to the prior ones when the session's user changed" do
      prior_pid = spawn(fn -> Process.sleep(:infinity) end)
      new_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", "test-session", "old-user", prior_pid, [], 10)

      replace_bindings(
        "test-instance-id",
        [{:room_a, "page"}, {:room_b, "page"}],
        "old-user"
      )

      apply_deltas("test-instance-id", [{:room_d, "page"}], [], nil)
      apply_deltas("test-instance-id", [{:room_e, "page"}], [], "new-user")

      replaced_at = replaced_at_of("test-instance-id")

      channels =
        attach_connection(
          "test-instance-id",
          "test-session",
          "new-user",
          new_pid,
          [{{:room_b, "page"}, nil}, {{:room_c, "page"}, "new-user"}],
          20
        )

      assert Enum.sort(channels) == [:room_a, :room_b, :room_c, :room_d, :room_e]

      assert bindings_of("test-instance-id") == %{
               {:room_a, "page"} => "old-user",
               {:room_b, "page"} => nil,
               {:room_c, "page"} => "new-user",
               {:room_d, "page"} => nil,
               {:room_e, "page"} => "new-user"
             }

      assert withheld_keys_of("test-instance-id") == [{:room_a, "page"}]
      refute is_map_key(deliverable_bindings_of("test-instance-id"), {:room_a, "page"})

      assert replaced_at_of("test-instance-id") == replaced_at
      assert switch_number_of("test-instance-id") == 20
    end

    test "ignores the validated bindings of a page left before the session's user changed" do
      prior_pid = spawn(fn -> Process.sleep(:infinity) end)
      new_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", "test-session", "old-user", prior_pid, [], 20)

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "old-user")
      apply_deltas("test-instance-id", [{:room_b, "page"}], [], "new-user")

      channels =
        attach_connection(
          "test-instance-id",
          "test-session",
          "new-user",
          new_pid,
          [{{:room_c, "page"}, "new-user"}],
          10
        )

      assert Enum.sort(channels) == [:room_a, :room_b]

      assert deliverable_bindings_of("test-instance-id") == %{{:room_b, "page"} => "new-user"}
      assert switch_number_of("test-instance-id") == 20
    end

    test "takes over only the time of the last switch when the prior entry belongs to another session" do
      test_pid = self()

      prior_pid =
        spawn(fn ->
          receive do
            {:close, _reason} = msg -> send(test_pid, {:prior_received, msg})
          end
        end)

      new_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", "session-1", "user-1", prior_pid, [
        {{:room_a, "page"}, "user-1"}
      ])

      replace_bindings("test-instance-id", [{:room_b, "page"}], "user-1")
      replaced_at = replaced_at_of("test-instance-id")

      attach_connection("test-instance-id", "session-2", "user-2", new_pid, [
        {{:room_c, "page"}, "user-2"}
      ])

      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")

      assert entry.bindings == %{{:room_c, "page"} => "user-2"}
      assert entry.session_id == "session-2"
      assert entry.sse_pid == new_pid
      assert entry.user_id == "user-2"
      assert is_integer(replaced_at)
      assert replaced_at_of("test-instance-id") == replaced_at

      assert_receive {:prior_received, {:close, {:superseded, prior_entry}}}
      assert prior_entry.bindings == %{{:room_b, "page"} => "user-1"}
    end

    test "refuses a connection older than the last switch when the prior entry belongs to another session" do
      new_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", "session-1", "user-1", self(), [], 10)
      replace_bindings("test-instance-id", [{:room_b, "page"}], "user-2", 20)

      entries = :ets.lookup(ets_table_name(), "test-instance-id")

      result =
        attach_connection(
          "test-instance-id",
          "session-2",
          "user-2",
          new_pid,
          [{{:room_a, "page"}, "user-2"}],
          10
        )

      assert result == :stale
      assert :ets.lookup(ets_table_name(), "test-instance-id") == entries
      refute_receive {:close, _reason}
    end

    test "takes a connection as new as the last switch when the prior entry belongs to another session" do
      attach_connection("test-instance-id", "session-1", "user-1", self(), [], 10)
      replace_bindings("test-instance-id", [{:room_a, "page"}], "user-1", 20)

      channels =
        attach_connection(
          "test-instance-id",
          "session-2",
          "user-2",
          self(),
          [{{:room_b, "page"}, "user-2"}],
          20
        )

      assert channels == [:room_b]
      assert bindings_of("test-instance-id") == %{{:room_b, "page"} => "user-2"}
      assert switch_number_of("test-instance-id") == 20
    end

    test "keeps the switch number of another session's entry when the client gave none" do
      attach_connection("test-instance-id", "session-1", "user-1", self(), [], 10)
      attach_connection("test-instance-id", "session-2", "user-2", self(), [])

      assert switch_number_of("test-instance-id") == 10
    end

    test "keeps refusing a command that started before a switch made under another session" do
      attach_connection("test-instance-id", "session-1", "user-1", self(), [])

      started_at = System.system_time(:millisecond) - 1
      replace_bindings("test-instance-id", [{:room_a, "page"}], "user-1")

      attach_connection("test-instance-id", "session-2", "user-2", self(), [
        {{:room_b, "page"}, "user-2"}
      ])

      {result, _log} =
        with_log(fn ->
          apply_deltas(
            "test-instance-id",
            [{:room_c, "page"}],
            [{:room_b, "page"}],
            "user-1",
            started_at
          )
        end)

      assert result == :stale
      assert bindings_of("test-instance-id") == %{{:room_b, "page"} => "user-2"}
    end

    test "starts a fresh entry with no replaced_at" do
      attach_connection("test-instance-id", nil, nil, self(), [])

      assert replaced_at_of("test-instance-id") == nil
    end

    test "keeps the prior entry's replaced_at across a supersede" do
      prior_pid = spawn(fn -> Process.sleep(:infinity) end)
      new_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", nil, nil, prior_pid, [])
      replace_bindings("test-instance-id", [{:room_a, "page"}], nil)

      replaced_at = replaced_at_of("test-instance-id")

      attach_connection("test-instance-id", nil, nil, new_pid, [])

      assert replaced_at_of("test-instance-id") == replaced_at
    end

    test "starts a fresh entry with no grants" do
      attach_connection("test-instance-id", nil, nil, self(), [{{:room_a, "page"}, nil}])

      assert grants_of("test-instance-id") == %{}
    end

    test "clears the prior entry's grants across a supersede, but keeps their bindings" do
      prior_pid = spawn(fn -> Process.sleep(:infinity) end)
      new_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", nil, nil, prior_pid, [])
      :ok = grant_binding("test-instance-id", {:room_a, "page"}, nil, 10, prior_pid)

      attach_connection("test-instance-id", nil, nil, new_pid, [])

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => nil}
      assert grants_of("test-instance-id") == %{}
    end

    test "starts a fresh entry with no switch number when none is given" do
      attach_connection("test-instance-id", nil, nil, self(), [])

      assert switch_number_of("test-instance-id") == nil
    end

    test "records the given switch number on a fresh entry, which then refuses a lower one" do
      attach_connection("test-instance-id", nil, nil, self(), [{{:room_b, "page"}, nil}], 20)

      assert switch_number_of("test-instance-id") == 20

      replace_bindings("test-instance-id", [{:room_a, "page"}], nil, 10)

      assert bindings_of("test-instance-id") == %{{:room_b, "page"} => nil}
    end

    test "keeps the prior entry's switch number across a supersede" do
      prior_pid = spawn(fn -> Process.sleep(:infinity) end)
      new_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", nil, nil, prior_pid, [], 10)
      attach_connection("test-instance-id", nil, nil, new_pid, [], 20)

      assert switch_number_of("test-instance-id") == 10
    end

    test "takes the given switch number across a supersede when the prior entry has none" do
      prior_pid = spawn(fn -> Process.sleep(:infinity) end)
      new_pid = spawn(fn -> Process.sleep(:infinity) end)

      :ok = register_connection("test-instance-id", prior_pid)
      attach_connection("test-instance-id", nil, nil, new_pid, [], 20)

      assert switch_number_of("test-instance-id") == 20
    end

    test "attaches onto an entry handed over from another node as onto a prior one" do
      handed_over = %{
        bindings: %{{:room_a, "page"} => "old-user", {:room_b, "page"} => nil},
        replaced_at: 1_234,
        session_id: "new-session",
        since: %{{:room_a, "page"} => 500, {:room_b, "page"} => 501},
        switch_number: 10,
        user_id: "old-user",
        user_since: 400
      }

      validated_channels =
        attach_connection(
          "test-instance-id",
          "new-session",
          "new-user",
          self(),
          [{{:room_c, "page"}, nil}],
          20,
          handed_over
        )

      assert Enum.sort(validated_channels) == [:room_a, :room_b, :room_c]

      assert bindings_of("test-instance-id") ==
               Map.put(handed_over.bindings, {:room_c, "page"}, nil)

      assert withheld_keys_of("test-instance-id") == [{:room_a, "page"}]
      assert replaced_at_of("test-instance-id") == 1_234
      assert switch_number_of("test-instance-id") == 20
      assert identity_of("test-instance-id") == {"new-session", "new-user"}
    end

    test "takes no binding from an entry of another session handed over from another node" do
      handed_over = %{
        asked_at: 1_000,
        bindings: %{{:room_a, "page"} => "test-user", {:room_b, "page"} => nil},
        replaced_at: 1_234,
        session_id: "session-1",
        since: %{{:room_a, "page"} => 500, {:room_b, "page"} => 501},
        switch_number: 10,
        user_id: "test-user",
        user_since: 400,
        withheld: %{}
      }

      validated_channels =
        attach_connection(
          "test-instance-id",
          "session-2",
          "test-user",
          self(),
          [{{:room_c, "page"}, "test-user"}],
          20,
          handed_over
        )

      assert validated_channels == [:room_c]
      assert bindings_of("test-instance-id") == %{{:room_c, "page"} => "test-user"}
      assert withheld_of("test-instance-id") == %{}
      assert unheard_of("test-instance-id") == %{}
    end

    test "takes over no withheld or unheard binding when the prior entry belongs to another session" do
      prior_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", "session-1", "user-1", prior_pid, [
        {{:room_a, "page"}, "user-1"}
      ])

      next_pid = spawn(fn -> Process.sleep(:infinity) end)
      attach_connection("test-instance-id", "session-1", "user-2", next_pid, [])
      apply_deltas("test-instance-id", [{:room_b, "page"}], [], "user-3")

      assert attach_connection("test-instance-id", "session-2", "user-1", self(), []) == []

      assert bindings_of("test-instance-id") == %{}
      assert withheld_of("test-instance-id") == %{}
      assert unheard_of("test-instance-id") == %{}
    end

    test "takes the given switch number when the entry handed over has none" do
      handed_over = %{
        bindings: %{},
        replaced_at: nil,
        session_id: nil,
        since: %{},
        switch_number: nil,
        user_id: nil,
        user_since: 400
      }

      attach_connection("test-instance-id", nil, nil, self(), [], 20, handed_over)

      assert switch_number_of("test-instance-id") == 20
    end

    test "attaches onto the entry of this node rather than onto one handed over" do
      prior_pid = spawn(fn -> Process.sleep(:infinity) end)
      attach_connection("test-instance-id", nil, nil, prior_pid, [{{:room_a, "page"}, nil}])

      handed_over = %{
        bindings: %{{:room_b, "page"} => nil},
        replaced_at: 1_234,
        session_id: nil,
        since: %{{:room_b, "page"} => 500},
        switch_number: 10,
        user_id: nil,
        user_since: 400
      }

      attach_connection("test-instance-id", nil, nil, self(), [], nil, handed_over)

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => nil}
      assert replaced_at_of("test-instance-id") == nil
    end

    @tag attach_wait_ms: @parked_wait_ms
    test "refuses a parked command that started before the page swap of an entry handed over" do
      task =
        Task.async(fn ->
          apply_deltas("test-instance-id", [{:room_b, "page"}], [], nil, 1_233)
        end)

      wait_until(fn ->
        SubscriptionRegistry
        |> :sys.get_state()
        |> Map.fetch!(:waiters)
        |> Map.has_key?("test-instance-id")
      end)

      handed_over = %{
        bindings: %{{:room_a, "page"} => nil},
        replaced_at: 1_234,
        session_id: nil,
        since: %{{:room_a, "page"} => 500},
        switch_number: nil,
        user_id: nil,
        user_since: 400
      }

      capture_log(fn ->
        attach_connection("test-instance-id", nil, nil, self(), [], nil, handed_over)

        assert Task.await(task) == :stale
      end)

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => nil}
    end

    @tag attach_wait_ms: @parked_wait_ms
    test "applies deltas parked by apply_deltas/4 against the entry it creates" do
      task = park_apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

      sse_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", "test-session-id", "test-user-id", sse_pid, [])

      assert Task.await(task) == {[{:room_a, "page"}], []}
      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => "test-user-id"}
    end

    @tag attach_wait_ms: @parked_wait_ms
    test "folds parked deltas on top of the validated bindings rather than replacing them" do
      task = park_apply_deltas("test-instance-id", [{:room_b, "page"}], [], "test-user-id")

      sse_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection(
        "test-instance-id",
        "test-session-id",
        "test-user-id",
        sse_pid,
        [{{:room_a, "page"}, "test-user-id"}]
      )

      Task.await(task)

      assert bindings_of("test-instance-id") == %{
               {:room_a, "page"} => "test-user-id",
               {:room_b, "page"} => "test-user-id"
             }
    end

    @tag attach_wait_ms: @parked_wait_ms
    test "sends zero-crossing messages for channels a parked delta newly binds" do
      task = park_apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

      attach_connection("test-instance-id", "test-session-id", "test-user-id", self(), [])

      Task.await(task)

      assert_receive {:sub, :room_a}
    end

    @tag attach_wait_ms: @parked_wait_ms
    test "releases callers parked for the same instance in the order they were issued" do
      task_a = park_apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")
      task_b = park_apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

      sse_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", "test-session-id", "test-user-id", sse_pid, [])

      # Both park the same add. The first applies it, so the second finds the key
      # already present and reports nothing added - which it can only do by seeing
      # the first one's effect.
      assert Task.await(task_a) == {[{:room_a, "page"}], []}
      assert Task.await(task_b) == {[], []}

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => "test-user-id"}
    end

    @tag attach_wait_ms: @parked_wait_ms
    test "leaves callers parked for other instances untouched" do
      # Captured because the untouched caller goes on to time out, which logs.
      capture_log(fn ->
        task =
          park_apply_deltas("test-other-instance-id", [{:room_a, "page"}], [], "test-user-id")

        sse_pid = spawn(fn -> Process.sleep(:infinity) end)

        attach_connection("test-instance-id", "test-session-id", "test-user-id", sse_pid, [])

        assert Map.has_key?(
                 :sys.get_state(SubscriptionRegistry).waiters,
                 "test-other-instance-id"
               )

        fire_park_timer("test-other-instance-id", parked_waiter_ref("test-other-instance-id"))
        Task.await(task)
      end)
    end
  end

  describe "attach_wait_ms/0" do
    test "returns the window apply_deltas/4 waits for a connection to attach" do
      assert is_integer(attach_wait_ms())
    end

    test "exceeds the handshake redeem wait it has to clear" do
      assert attach_wait_ms() > Handshake.server_wait_ms()
    end
  end

  describe "bindings_of/1" do
    test "returns the bindings map for a registered entry with seeded bindings" do
      :ok = register_connection("test-instance-id", self())

      apply_deltas(
        "test-instance-id",
        [{:room_a, "page"}, {:room_b, "comp_1"}],
        [],
        "test-user-id"
      )

      assert bindings_of("test-instance-id") == %{
               {:room_a, "page"} => "test-user-id",
               {:room_b, "comp_1"} => "test-user-id"
             }
    end

    test "returns the default empty map for a freshly registered entry" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

      assert bindings_of("test-instance-id") == %{}
    end

    test "returns nil for an unknown instance_id" do
      assert bindings_of("test-unknown-instance-id") == nil
    end
  end

  describe "deliverable_bindings_of/1" do
    test "leaves out the withheld bindings" do
      supersede("user-1", nil, [{{:room_a, "page"}, "user-1"}, {{:room_b, "page"}, nil}])

      assert deliverable_bindings_of("test-instance-id") == %{{:room_b, "page"} => nil}
    end

    test "returns every binding of an entry made by register_connection/2" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      register_connection("test-instance-id", sse_pid)

      assert deliverable_bindings_of("test-instance-id") == %{}

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "user-1")

      assert deliverable_bindings_of("test-instance-id") == %{{:room_a, "page"} => "user-1"}
    end

    test "returns an empty map when no entry exists" do
      assert deliverable_bindings_of("unknown-instance") == %{}
    end
  end

  describe "diff_sub_keys/2" do
    test "returns every new key as an add and every claimed key as a drop when disjoint" do
      assert diff_sub_keys([{:room_a, "page"}], [{:room_b, "page"}]) ==
               {[{:room_a, "page"}], [{:room_b, "page"}]}
    end

    test "excludes keys held on both sides" do
      new_sub_keys = [{:room_a, "page"}, {:room_b, "page"}]
      client_claimed_sub_keys = [{:room_b, "page"}, {:room_c, "page"}]

      assert diff_sub_keys(new_sub_keys, client_claimed_sub_keys) ==
               {[{:room_a, "page"}], [{:room_c, "page"}]}
    end

    test "returns empty diffs for identical key sets" do
      keys = [{:room_a, "page"}, {:room_b, "comp_1"}]

      assert diff_sub_keys(keys, keys) == {[], []}
    end

    test "returns empty diffs when both sides are empty" do
      assert diff_sub_keys([], []) == {[], []}
    end

    test "distinguishes cids of the same channel" do
      assert diff_sub_keys([{:room_a, "page"}], [{:room_a, "comp_1"}]) ==
               {[{:room_a, "page"}], [{:room_a, "comp_1"}]}
    end

    test "ignores the registry's own bindings" do
      :ok = register_connection("test-instance-id", self())

      apply_deltas("test-instance-id", [{:room_z, "page"}], [], "test-user-id")

      assert diff_sub_keys([{:room_a, "page"}], []) == {[{:room_a, "page"}], []}
    end
  end

  describe "drop_for_identity_change/3" do
    test "drops bindings whose authorizing_user_id is non-nil and not equal to new_user_id" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}, {:room_b, "comp_1"}], [], 7)

      {dropped_keys, _zero_crossings} = drop_for_identity_change("test-instance-id", sse_pid, 8)

      assert Enum.sort(dropped_keys) == [{:room_a, "page"}, {:room_b, "comp_1"}]
      assert bindings_of("test-instance-id") == %{}
    end

    test "keeps anonymous-authorized bindings across the identity change" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], nil)
      apply_deltas("test-instance-id", [{:room_b, "comp_1"}], [], 7)

      {dropped_keys, _zero_crossings} = drop_for_identity_change("test-instance-id", sse_pid, 8)

      assert dropped_keys == [{:room_b, "comp_1"}]
      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => nil}
    end

    test "keeps bindings already authorized by the new user_id" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)
      apply_deltas("test-instance-id", [{:room_b, "comp_1"}], [], 8)

      {dropped_keys, _zero_crossings} = drop_for_identity_change("test-instance-id", sse_pid, 8)

      assert dropped_keys == [{:room_a, "page"}]
      assert bindings_of("test-instance-id") == %{{:room_b, "comp_1"} => 8}
    end

    test "returns a zero-crossing channel when its last cid-binding is dropped" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)

      {_dropped_keys, zero_crossing_channels} =
        drop_for_identity_change("test-instance-id", sse_pid, 8)

      assert zero_crossing_channels == [:room_a]
    end

    test "does not return a channel that still has a surviving cid-binding" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)
      apply_deltas("test-instance-id", [{:room_a, "comp_1"}], [], nil)

      {_dropped_keys, zero_crossing_channels} =
        drop_for_identity_change("test-instance-id", sse_pid, 8)

      assert zero_crossing_channels == []
    end

    test "returns {[], []} for an unknown instance_id" do
      assert drop_for_identity_change("test-unknown-instance-id", self(), 8) == {[], []}
    end

    test "withholds the new user's bindings no more and drops the other withheld ones" do
      supersede("user-1", nil, [{{:room_a, "page"}, "user-1"}, {{:room_b, "page"}, "user-2"}])

      assert drop_for_identity_change(
               "test-instance-id",
               sse_pid_of("test-instance-id"),
               "user-2"
             ) ==
               {[{:room_a, "page"}], [:room_a]}

      assert bindings_of("test-instance-id") == %{{:room_b, "page"} => "user-2"}
      assert withheld_keys_of("test-instance-id") == []
    end

    test "drops nothing for a connection that doesn't own the entry" do
      supersede("user-1", "user-1", [{{:room_a, "page"}, "user-1"}])

      assert drop_for_identity_change("test-instance-id", self(), nil) == {[], []}
      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => "user-1"}
    end
  end

  describe "drop_keys/2" do
    test "drops the given keys from bindings and returns them as actually_dropped" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}, {:room_b, "comp_1"}], [], 7)

      {actually_dropped, _zero_crossings} =
        drop_keys("test-instance-id", [{:room_a, "page"}])

      assert actually_dropped == [{:room_a, "page"}]
      assert bindings_of("test-instance-id") == %{{:room_b, "comp_1"} => 7}
    end

    test "returns a zero-crossing channel when its last cid-binding is dropped" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)

      {_actually_dropped, zero_crossing_channels} =
        drop_keys("test-instance-id", [{:room_a, "page"}])

      assert zero_crossing_channels == [:room_a]
    end

    test "does not return a channel that still has a surviving cid-binding" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}, {:room_a, "comp_1"}], [], 7)

      {_actually_dropped, zero_crossing_channels} =
        drop_keys("test-instance-id", [{:room_a, "comp_1"}])

      assert zero_crossing_channels == []
    end

    test "filters keys that don't exist in the bindings" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)

      {actually_dropped, _zero_crossings} =
        drop_keys("test-instance-id", [{:room_b, "missing"}])

      assert actually_dropped == []
      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => 7}
    end

    test "does not send {:unsub, channel} self-messages on zero-crossing" do
      :ok = register_connection("test-instance-id", self())
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)

      assert_receive {:sub, :room_a}

      drop_keys("test-instance-id", [{:room_a, "page"}])

      refute_receive {:unsub, :room_a}
    end

    test "returns {[], []} for an unknown instance_id" do
      assert drop_keys("test-unknown-instance-id", [{:room_a, "page"}]) == {[], []}
    end

    test "drops a withheld binding with its mark" do
      key = {:room_a, "page"}
      supersede("user-1", nil, [{key, "user-1"}, {{:room_b, "page"}, "user-1"}])

      assert drop_keys("test-instance-id", [key]) == {[key], [:room_a]}
      assert withheld_keys_of("test-instance-id") == [{:room_b, "page"}]

      # Bound again, the key is not withheld.
      apply_deltas("test-instance-id", [key], [], "user-1")
      assert deliverable_bindings_of("test-instance-id") == %{key => "user-1"}
    end
  end

  describe "drop_revoked/2" do
    test "drops the given withheld bindings and returns their keys" do
      supersede("old-user", nil, [
        {{:room_a, "page"}, "old-user"},
        {{:room_b, "page"}, "old-user"}
      ])

      revoked =
        "test-instance-id"
        |> withheld_bindings_of()
        |> Map.take([{:room_a, "page"}])

      assert drop_revoked("test-instance-id", revoked) == [{:room_a, "page"}]

      assert bindings_of("test-instance-id") == %{{:room_b, "page"} => "old-user"}
      assert withheld_keys_of("test-instance-id") == [{:room_b, "page"}]
    end

    test "drops the given unheard bindings" do
      attach_connection("test-instance-id", nil, nil, self(), [])
      replace_bindings("test-instance-id", [{:room_a, "page"}], "my-user")

      revoked = timed_bindings_of("test-instance-id")

      assert drop_revoked("test-instance-id", revoked) == [{:room_a, "page"}]
      assert bindings_of("test-instance-id") == %{}
      assert unheard_of("test-instance-id") == %{}
    end

    test "drops a watched binding whose time is the same and leaves one made anew" do
      attach_connection("test-instance-id", nil, "my-user", self(), [
        {{:room_a, "page"}, "my-user"},
        {{:room_b, "page"}, "my-user"}
      ])

      put_time_at("test-instance-id", :since, {:room_a, "page"}, 1_000)
      put_time_at("test-instance-id", :since, {:room_b, "page"}, 1_000)
      revoked = timed_bindings_of("test-instance-id")

      apply_deltas("test-instance-id", [], [{:room_b, "page"}], nil)
      apply_deltas("test-instance-id", [{:room_b, "page"}], [], "my-user")

      assert drop_revoked("test-instance-id", revoked) == [{:room_a, "page"}]
      assert bindings_of("test-instance-id") == %{{:room_b, "page"} => "my-user"}

      assert %{{:room_b, "page"} => _made_at} = since = since_of("test-instance-id")
      assert map_size(since) == 1
    end

    test "leaves alone a binding made anew since it was read" do
      supersede("old-user", nil, [
        {{:room_a, "page"}, "old-user"},
        {{:room_b, "page"}, "old-user"}
      ])

      put_time_at("test-instance-id", :withheld, {:room_a, "page"}, 1_000)
      put_time_at("test-instance-id", :withheld, {:room_b, "page"}, 1_000)
      revoked = withheld_bindings_of("test-instance-id")

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], nil)
      apply_deltas("test-instance-id", [{:room_b, "page"}], [], "old-user")

      assert drop_revoked("test-instance-id", revoked) == []

      assert bindings_of("test-instance-id") == %{
               {:room_a, "page"} => nil,
               {:room_b, "page"} => "old-user"
             }
    end

    test "tells the connection of a channel only when its last binding is dropped" do
      attach_connection("test-instance-id", nil, nil, self(), [
        {{:room_a, "chat"}, nil},
        {{:room_a, "page"}, "old-user"},
        {{:room_b, "page"}, "old-user"}
      ])

      revoked = withheld_bindings_of("test-instance-id")
      drop_revoked("test-instance-id", revoked)

      assert_received {:unsub, :room_b}
      refute_received {:unsub, :room_a}
    end

    test "returns an empty list when there is no entry" do
      assert drop_revoked("test-instance-id", %{
               {:room_a, "page"} => {"my-user", 1_000, 1_000}
             }) == []
    end
  end

  describe "hand_over/3" do
    test "removes the caller's entry and returns what the next attach needs" do
      supersede("old-user", nil, [{{:room_a, "page"}, "old-user"}, {{:room_b, "page"}, nil}])
      sse_pid = sse_pid_of("test-instance-id")

      replace_bindings("test-instance-id", [{:room_a, "page"}], "old-user", 10)
      replaced_at = replaced_at_of("test-instance-id")

      put_time_at("test-instance-id", :since, {:room_a, "page"}, 1_000)
      put_user_since("test-instance-id", 2_000)

      assert hand_over("test-instance-id", sse_pid, nil) == %{
               bindings: %{{:room_a, "page"} => "old-user"},
               replaced_at: replaced_at,
               session_id: nil,
               since: %{{:room_a, "page"} => 1_000},
               switch_number: 10,
               user_id: nil,
               user_since: 2_000,
               withheld: %{}
             }

      assert bindings_of("test-instance-id") == nil
    end

    test "returns the withheld bindings too" do
      bindings = [{{:room_a, "page"}, "old-user"}, {{:room_b, "page"}, nil}]
      supersede("old-user", nil, bindings)

      assert %{bindings: handed_bindings} =
               hand_over("test-instance-id", sse_pid_of("test-instance-id"), nil)

      assert handed_bindings == Map.new(bindings)
    end

    test "returns the times the withheld bindings went silent" do
      supersede("old-user", nil, [{{:room_a, "page"}, "old-user"}])
      put_time_at("test-instance-id", :withheld, {:room_a, "page"}, 1_000)

      assert %{withheld: %{{:room_a, "page"} => 1_000}} =
               hand_over("test-instance-id", sse_pid_of("test-instance-id"), nil)
    end

    test "returns no numbers for an entry that never had them" do
      :ok = register_connection("test-instance-id", self())
      put_user_since("test-instance-id", 2_000)

      assert hand_over("test-instance-id", self(), nil) == %{
               bindings: %{},
               replaced_at: nil,
               session_id: nil,
               since: %{},
               switch_number: nil,
               user_id: nil,
               user_since: 2_000,
               withheld: %{}
             }
    end

    test "leaves the entry of another connection alone" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      attach_connection("test-instance-id", nil, nil, sse_pid, [{{:room_a, "page"}, nil}])

      assert hand_over("test-instance-id", self(), nil) == nil
      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => nil}
    end

    test "leaves the entry of another session alone" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)

      attach_connection("test-instance-id", "session-1", "user-1", sse_pid, [
        {{:room_a, "page"}, nil},
        {{:room_b, "page"}, "user-1"}
      ])

      entries = :ets.lookup(ets_table_name(), "test-instance-id")

      assert hand_over("test-instance-id", sse_pid, "session-2") == nil
      assert hand_over("test-instance-id", sse_pid, nil) == nil
      assert :ets.lookup(ets_table_name(), "test-instance-id") == entries
    end

    test "returns nil for an unknown instance_id" do
      assert hand_over("test-unknown-instance-id", self(), nil) == nil
    end

    test "stops watching the caller, whose end leaves a later entry in place" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      attach_connection("test-instance-id", nil, nil, sse_pid, [])

      hand_over("test-instance-id", sse_pid, nil)

      assert :sys.get_state(SubscriptionRegistry).refs == %{}

      registry_pid = Process.whereis(SubscriptionRegistry)
      assert Process.info(registry_pid, :monitors) == {:monitors, []}
    end
  end

  describe "grant_binding/6" do
    test "binds the key tagged with authorizing_user_id and records the grant id" do
      :ok = register_connection("test-instance-id", self())

      assert grant_binding("test-instance-id", {:room_a, "page"}, 7, 10, self()) == :ok

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => 7}
      assert grants_of("test-instance-id") == %{{:room_a, "page"} => 10}
    end

    test "sends {:sub, channel} to sse_pid on the channel's first cid-binding only" do
      :ok = register_connection("test-instance-id", self())

      :ok = grant_binding("test-instance-id", {:room_a, "page"}, 7, 10, self())
      assert_receive {:sub, :room_a}

      :ok = grant_binding("test-instance-id", {:room_a, "comp_1"}, 7, 20, self())
      refute_receive {:sub, :room_a}
    end

    test "records the grant id of a key bound already, without retagging it" do
      attach_connection("test-instance-id", nil, 7, self(), [])
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)

      :ok = grant_binding("test-instance-id", {:room_a, "page"}, 8, 10, self())

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => 7}
      assert grants_of("test-instance-id") == %{{:room_a, "page"} => 10}
    end

    test "hands an anonymous binding over to the entry's user, made at the given time" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, 7, self(), [{key, nil}])
      put_time_at("test-instance-id", :since, key, 2_000)

      :ok = grant_binding("test-instance-id", key, 7, 10, self(), 1_000)

      assert bindings_of("test-instance-id") == %{key => 7}
      assert since_of("test-instance-id") == %{key => 1_000}
      assert grants_of("test-instance-id") == %{key => 10}
    end

    test "keeps an anonymous binding from another user than the entry's" do
      key = {:room_a, "page"}

      for entry_user_id <- [nil, 8] do
        attach_connection("test-instance-id", nil, entry_user_id, self(), [{key, nil}])
        :ok = grant_binding("test-instance-id", key, 7, 10, self())

        assert bindings_of("test-instance-id") == %{key => nil}
      end
    end

    test "retags a key bound for a user the entry doesn't know" do
      :ok = register_connection("test-instance-id", self())
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)

      :ok = grant_binding("test-instance-id", {:room_a, "page"}, 8, 20, self())

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => 8}
      assert grants_of("test-instance-id") == %{{:room_a, "page"} => 20}
    end

    test "records the last grant id of a key granted again" do
      :ok = register_connection("test-instance-id", self())

      :ok = grant_binding("test-instance-id", {:room_a, "page"}, 7, 10, self())
      :ok = grant_binding("test-instance-id", {:room_a, "page"}, 7, 20, self())

      assert grants_of("test-instance-id") == %{{:room_a, "page"} => 20}
    end

    test "binds the key without recording the grant id for another process than the entry's stream" do
      other_pid = spawn(fn -> Process.sleep(:infinity) end)
      attach_connection("test-instance-id", nil, nil, self(), [])

      assert grant_binding("test-instance-id", {:room_a, "page"}, 7, 10, other_pid) == :ok

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => 7}
      assert grants_of("test-instance-id") == %{}
      assert_receive {:sub, :room_a}
    end

    test "leaves an anonymous binding to nobody for another process than the entry's stream" do
      key = {:room_a, "page"}
      other_pid = spawn(fn -> Process.sleep(:infinity) end)
      attach_connection("test-instance-id", nil, 7, self(), [{key, nil}])
      put_time_at("test-instance-id", :since, key, 1_000)

      :ok = grant_binding("test-instance-id", key, 7, 10, other_pid, 2_000)

      assert bindings_of("test-instance-id") == %{key => nil}
      assert since_of("test-instance-id") == %{key => 2_000}

      # The entry's own stream gets the grant too, and its receipt reaches the tab.
      :ok = grant_binding("test-instance-id", key, 7, 20, self(), 2_000)

      assert bindings_of("test-instance-id") == %{key => 7}
    end

    test "makes the binding at the given time, one bound already too" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, 7, self(), [])

      :ok = grant_binding("test-instance-id", key, 7, 10, self(), 1_000)
      assert since_of("test-instance-id") == %{key => 1_000}

      :ok = grant_binding("test-instance-id", key, 7, 20, self(), 2_000)
      assert since_of("test-instance-id") == %{key => 2_000}

      # From a superseded stream, which records no grant id.
      other_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = grant_binding("test-instance-id", key, 7, 30, other_pid, 3_000)
      assert since_of("test-instance-id") == %{key => 3_000}
    end

    test "keeps the time of a bound key's binding made later than the given one" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, 7, self(), [{key, 7}])
      put_time_at("test-instance-id", :since, key, 2_000)

      :ok = grant_binding("test-instance-id", key, 7, 10, self(), 1_000)

      assert since_of("test-instance-id") == %{key => 2_000}
    end

    test "keeps a later time of an unheard binding, but not another owner's" do
      own_key = {:room_a, "page"}
      other_key = {:room_b, "page"}

      attach_connection("test-instance-id", nil, nil, self(), [])
      apply_deltas("test-instance-id", [own_key], [], 7)
      apply_deltas("test-instance-id", [other_key], [], 8)
      put_time_at("test-instance-id", :since, own_key, 2_000)
      put_time_at("test-instance-id", :since, other_key, 2_000)

      :ok = grant_binding("test-instance-id", own_key, 7, 10, self(), 1_000)
      :ok = grant_binding("test-instance-id", other_key, 7, 20, self(), 1_000)

      assert unheard_of("test-instance-id") == %{own_key => 2_000, other_key => 1_000}
    end

    test "keeps a later time of a withheld binding" do
      key = {:room_a, "page"}
      supersede("user-1", nil, [{key, "user-1"}])
      put_time_at("test-instance-id", :since, key, 2_000)

      :ok = grant_binding("test-instance-id", key, "user-1", 10, self(), 1_000)

      assert since_of("test-instance-id") == %{key => 2_000}
      assert withheld_of("test-instance-id") == %{}
    end

    test "makes a binding that is bound already again now when no time is given" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, 7, self(), [{key, 7}])
      put_time_at("test-instance-id", :since, key, 1_000)

      before_grant = System.system_time(:millisecond)
      :ok = grant_binding("test-instance-id", key, 7, 10, self())

      assert since_of("test-instance-id")[key] >= before_grant
    end

    test "writes nothing when no entry exists" do
      assert grant_binding("test-unknown-instance-id", {:room_a, "page"}, 7, 10, self()) == :ok

      assert :ets.lookup(ets_table_name(), "test-unknown-instance-id") == []
      refute_receive {:sub, :room_a}
    end
  end

  describe "identity_of/1" do
    test "returns the defaulted {nil, nil} for a freshly registered entry" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

      assert identity_of("test-instance-id") == {nil, nil}
    end

    test "returns nil for an unknown instance_id" do
      assert identity_of("test-unknown-instance-id") == nil
    end
  end

  describe "other_users_keys/2" do
    test "returns the keys of the bindings other users authorized" do
      bindings = %{
        {:room_a, "page"} => "user-1",
        {:room_b, "page"} => "user-2",
        {:room_c, "page"} => nil
      }

      assert other_users_keys(bindings, "user-1") == [{:room_b, "page"}]
    end

    test "returns the keys of all users' bindings for nobody" do
      bindings = %{{:room_a, "page"} => "user-1", {:room_b, "page"} => nil}

      assert other_users_keys(bindings, nil) == [{:room_a, "page"}]
    end
  end

  describe "register_connection/2" do
    test "inserts an entry whose sse_pid and sse_ref round-trip through the documented shape" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")

      assert entry.sse_pid == sse_pid
      assert is_reference(entry.sse_ref)
    end

    test "defaults session_id and user_id to nil in the inserted entry" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")

      assert entry.session_id == nil
      assert entry.user_id == nil
    end

    test "defaults bindings to an empty map in the inserted entry" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")

      assert entry.bindings == %{}
    end
  end

  describe "replace_bindings/6" do
    test "keeps the silent time of a newer grant, and its grant id" do
      key = {:room_a, "page"}

      :ok = register_connection("test-instance-id", self())
      :ok = grant_binding("test-instance-id", key, 7, 10, self())
      put_time_at("test-instance-id", :since, key, 1_000)

      replace_bindings("test-instance-id", [{:room_b, "page"}], 7, 1, 9)

      assert bindings_of("test-instance-id") == %{key => 7, {:room_b, "page"} => 7}
      assert grants_of("test-instance-id") == %{key => 10}
      assert %{^key => 1_000} = unheard_of("test-instance-id")
    end

    test "forgets the silent time of a grant the page's request had heard of" do
      key = {:room_a, "page"}

      :ok = register_connection("test-instance-id", self())
      :ok = grant_binding("test-instance-id", key, 7, 10, self())

      replace_bindings("test-instance-id", [], 7, 1, 10)

      assert bindings_of("test-instance-id") == %{}
      assert grants_of("test-instance-id") == %{}
      assert unheard_of("test-instance-id") == %{}
    end

    test "replaces the binding set wholesale" do
      :ok = register_connection("test-instance-id", self())

      apply_deltas(
        "test-instance-id",
        [{:room_a, "page"}, {:room_b, "comp_1"}],
        [],
        "test-user-id"
      )

      replace_bindings("test-instance-id", [{:room_c, "page"}], "test-user-id")

      assert bindings_of("test-instance-id") == %{{:room_c, "page"} => "test-user-id"}
    end

    test "retags surviving keys with the new authorizing_user_id" do
      :ok = register_connection("test-instance-id", self())

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-original-user-id")

      replace_bindings("test-instance-id", [{:room_a, "page"}], "test-new-user-id")

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => "test-new-user-id"}
    end

    test "makes the declared bindings at the given times, and now without one" do
      timed_key = {:room_a, "page"}
      other_key = {:room_b, "page"}

      attach_connection("test-instance-id", nil, 7, self(), [{timed_key, 7}, {other_key, 7}])
      put_time_at("test-instance-id", :since, timed_key, 1_000)
      put_time_at("test-instance-id", :since, other_key, 1_000)

      before_replacement = System.system_time(:millisecond)

      replace_bindings("test-instance-id", [timed_key, other_key], 7, 1, nil, %{
        timed_key => 3_000
      })

      assert %{^timed_key => 3_000, ^other_key => made_at} = since_of("test-instance-id")
      assert made_at >= before_replacement
    end

    test "keeps a later time of a declared binding, but not another owner's" do
      own_key = {:room_a, "page"}
      other_key = {:room_b, "page"}

      attach_connection("test-instance-id", nil, 7, self(), [{own_key, 7}, {other_key, nil}])
      put_time_at("test-instance-id", :since, own_key, 2_000)
      put_time_at("test-instance-id", :since, other_key, 2_000)

      replace_bindings("test-instance-id", [own_key, other_key], 7, 1, nil, %{
        own_key => 1_000,
        other_key => 1_000
      })

      assert since_of("test-instance-id") == %{own_key => 2_000, other_key => 1_000}
    end

    test "keeps the time of an undeclared grant that stays" do
      key = {:room_a, "page"}

      attach_connection("test-instance-id", nil, 7, self(), [])
      :ok = grant_binding("test-instance-id", key, 7, 10, self(), 1_000)

      replace_bindings("test-instance-id", [], 7, 1, 9, %{key => 3_000})

      assert since_of("test-instance-id") == %{key => 1_000}
    end

    test "takes every binding of a user the entry doesn't know as made now" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, nil, self(), [])
      replace_bindings("test-instance-id", [key], "my-user")
      put_time_at("test-instance-id", :since, key, 1_000)

      before_replacement = System.system_time(:millisecond)
      replace_bindings("test-instance-id", [key], "my-user")

      assert %{^key => made_at} = unheard_of("test-instance-id")
      assert made_at >= before_replacement
    end

    test "sends {:sub, channel} for a channel the replacement newly binds" do
      :ok = register_connection("test-instance-id", self())

      replace_bindings("test-instance-id", [{:room_a, "page"}], "test-user-id")

      assert_receive {:sub, :room_a}
    end

    test "sends {:unsub, channel} for a channel the replacement drops" do
      :ok = register_connection("test-instance-id", self())

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

      assert_receive {:sub, :room_a}

      replace_bindings("test-instance-id", [], "test-user-id")

      assert_receive {:unsub, :room_a}
    end

    test "sends no message for a channel bound on both sides of the replacement" do
      :ok = register_connection("test-instance-id", self())

      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

      assert_receive {:sub, :room_a}

      replace_bindings("test-instance-id", [{:room_a, "comp_1"}], "test-user-id")

      refute_receive {:sub, :room_a}
      refute_receive {:unsub, :room_a}
    end

    test "records when the bindings were replaced" do
      :ok = register_connection("test-instance-id", self())

      before_ms = System.system_time(:millisecond)
      replace_bindings("test-instance-id", [{:room_a, "page"}], "test-user-id")
      after_ms = System.system_time(:millisecond)

      assert replaced_at_of("test-instance-id") in before_ms..after_ms
    end

    test "refuses a switch number lower than the entry's" do
      :ok = register_connection("test-instance-id", self())

      replace_bindings("test-instance-id", [{:room_b, "page"}], "test-user-id", 20)
      assert_receive {:sub, :room_b}

      # Set by hand, so that a refused replacement which still recorded its time would show
      # even within the same millisecond.
      [{"test-instance-id", entry}] = :ets.lookup(ets_table_name(), "test-instance-id")
      :ets.insert(ets_table_name(), {"test-instance-id", %{entry | replaced_at: 123}})

      assert replace_bindings("test-instance-id", [{:room_a, "page"}], "test-user-id", 10) == []

      assert bindings_of("test-instance-id") == %{{:room_b, "page"} => "test-user-id"}
      assert replaced_at_of("test-instance-id") == 123
      assert switch_number_of("test-instance-id") == 20

      refute_receive {:sub, :room_a}
      refute_receive {:unsub, :room_b}
    end

    test "applies and records a switch number higher than the entry's" do
      :ok = register_connection("test-instance-id", self())

      replace_bindings("test-instance-id", [{:room_a, "page"}], "test-user-id", 10)
      replace_bindings("test-instance-id", [{:room_b, "page"}], "test-user-id", 20)

      assert bindings_of("test-instance-id") == %{{:room_b, "page"} => "test-user-id"}
      assert switch_number_of("test-instance-id") == 20
    end

    test "applies a switch number equal to the entry's" do
      :ok = register_connection("test-instance-id", self())

      replace_bindings("test-instance-id", [{:room_a, "page"}], "test-user-id", 10)
      replace_bindings("test-instance-id", [{:room_b, "page"}], "test-user-id", 10)

      assert bindings_of("test-instance-id") == %{{:room_b, "page"} => "test-user-id"}
      assert switch_number_of("test-instance-id") == 10
    end

    test "applies with no switch number and keeps the entry's" do
      :ok = register_connection("test-instance-id", self())

      replace_bindings("test-instance-id", [{:room_a, "page"}], "test-user-id", 10)
      replace_bindings("test-instance-id", [{:room_b, "page"}], "test-user-id")

      assert bindings_of("test-instance-id") == %{{:room_b, "page"} => "test-user-id"}
      assert switch_number_of("test-instance-id") == 10
    end

    test "applies and records a switch number on an entry without one" do
      :ok = register_connection("test-instance-id", self())

      replace_bindings("test-instance-id", [{:room_a, "page"}], "test-user-id", 10)

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => "test-user-id"}
      assert switch_number_of("test-instance-id") == 10
    end

    test "keeps a key granted after the last grant the client had heard of, with its tag" do
      :ok = register_connection("test-instance-id", self())

      :ok = grant_binding("test-instance-id", {:room_a, "page"}, 7, 20, self())
      assert_receive {:sub, :room_a}

      assert replace_bindings("test-instance-id", [{:room_b, "page"}], 7, 1, 10) == []

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => 7, {:room_b, "page"} => 7}
      assert grants_of("test-instance-id") == %{{:room_a, "page"} => 20}

      refute_receive {:unsub, :room_a}
    end

    test "keeps a newer grant made for nobody, whoever the page was requested as" do
      :ok = register_connection("test-instance-id", self())

      :ok = grant_binding("test-instance-id", {:room_a, "page"}, nil, 20, self())

      assert replace_bindings("test-instance-id", [], 8, 1, 10) == []

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => nil}
      assert grants_of("test-instance-id") == %{{:room_a, "page"} => 20}
    end

    test "drops and returns a newer grant made for another user" do
      Enum.each([8, nil], fn authorizing_user_id ->
        :ok = register_connection("test-instance-id", self())

        :ok = grant_binding("test-instance-id", {:room_a, "page"}, 7, 20, self())

        assert replace_bindings("test-instance-id", [], authorizing_user_id, 1, 10) ==
                 [{:room_a, "page"}]

        assert bindings_of("test-instance-id") == %{}
        assert grants_of("test-instance-id") == %{}
        assert_receive {:unsub, :room_a}
      end)
    end

    test "doesn't return another user's key that is dropped for an older grant or for none" do
      :ok = register_connection("test-instance-id", self())

      :ok = grant_binding("test-instance-id", {:room_a, "page"}, 7, 10, self())
      apply_deltas("test-instance-id", [{:room_b, "page"}], [], 7)

      assert replace_bindings("test-instance-id", [], 8, 1, 10) == []
      assert bindings_of("test-instance-id") == %{}
    end

    test "drops a key whose grant id is equal to or lower than the last one heard of" do
      :ok = register_connection("test-instance-id", self())

      :ok = grant_binding("test-instance-id", {:room_a, "page"}, 7, 10, self())
      :ok = grant_binding("test-instance-id", {:room_b, "page"}, 7, 20, self())

      replace_bindings("test-instance-id", [], 7, 1, 20)

      assert bindings_of("test-instance-id") == %{}
      assert grants_of("test-instance-id") == %{}

      assert_receive {:unsub, :room_a}
      assert_receive {:unsub, :room_b}
    end

    test "drops every undeclared granted key when no last grant id is given" do
      :ok = register_connection("test-instance-id", self())

      :ok = grant_binding("test-instance-id", {:room_a, "page"}, 7, 10, self())

      replace_bindings("test-instance-id", [{:room_b, "page"}], 7, 1)

      assert bindings_of("test-instance-id") == %{{:room_b, "page"} => 7}
      assert grants_of("test-instance-id") == %{}
    end

    test "drops an undeclared key that was never granted" do
      :ok = register_connection("test-instance-id", self())
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)

      replace_bindings("test-instance-id", [], 7, 1, 0)

      assert bindings_of("test-instance-id") == %{}
    end

    test "retags a declared granted key and keeps its grant for the next switch" do
      :ok = register_connection("test-instance-id", self())

      :ok = grant_binding("test-instance-id", {:room_a, "page"}, 7, 20, self())

      assert replace_bindings("test-instance-id", [{:room_a, "page"}], 8, 1, 10) == []
      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => 8}

      assert replace_bindings("test-instance-id", [], 8, 2, 10) == []
      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => 8}
    end

    test "leaves the grants as they are when the switch is refused" do
      :ok = register_connection("test-instance-id", self())

      replace_bindings("test-instance-id", [], 7, 20)
      :ok = grant_binding("test-instance-id", {:room_a, "page"}, 7, 10, self())

      assert replace_bindings("test-instance-id", [], 8, 10, 5) == []

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => 7}
      assert grants_of("test-instance-id") == %{{:room_a, "page"} => 10}
    end

    test "drops a key bound again after its granted binding was dropped" do
      drops = [
        fn -> apply_deltas("test-instance-id", [], [{:room_a, "page"}], 7) end,
        fn -> drop_keys("test-instance-id", [{:room_a, "page"}]) end,
        fn -> drop_for_identity_change("test-instance-id", self(), 8) end
      ]

      :ok = register_connection("test-instance-id", self())

      Enum.each(drops, fn drop ->
        :ok = grant_binding("test-instance-id", {:room_a, "page"}, 7, 20, self())
        drop.()
        apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)

        replace_bindings("test-instance-id", [], 7, nil, 10)

        assert bindings_of("test-instance-id") == %{}
      end)
    end

    test "writes nothing when no entry exists" do
      assert replace_bindings("test-unknown-instance-id", [{:room_a, "page"}], "test-user-id") ==
               []

      assert :ets.lookup(ets_table_name(), "test-unknown-instance-id") == []
      refute_receive {:sub, _channel}
    end

    test "leaves nothing withheld" do
      key = {:room_a, "page"}
      supersede("user-1", nil, [{key, "user-1"}, {{:room_b, "page"}, "user-1"}])

      replace_bindings("test-instance-id", [key], "user-1")

      assert bindings_of("test-instance-id") == %{key => "user-1"}
      assert withheld_keys_of("test-instance-id") == []
    end
  end

  describe "start_link/1" do
    test "starts under a supervisor and registers itself by module name" do
      assert process_name_registered?(SubscriptionRegistry)
    end

    test "creates the backing ETS table with the documented name and options" do
      table_name = ets_table_name()

      assert table_name == :hologram_subscriptions
      assert ets_table_name_registered?(table_name)

      info = :ets.info(table_name)

      assert info[:type] == :set
      assert info[:protection] == :public
      assert info[:named_table] == true
      assert info[:read_concurrency] == true
    end
  end

  describe "update_identity/4" do
    test "updates session_id and user_id on an existing entry" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

      :ok = update_identity("test-instance-id", sse_pid, "test-session-id", "test-user-id")

      assert identity_of("test-instance-id") == {"test-session-id", "test-user-id"}
    end

    test "is a no-op for an unknown instance_id" do
      :ok = update_identity("test-unknown-instance-id", self(), "test-session-id", "test-user-id")

      assert identity_of("test-unknown-instance-id") == nil
    end

    test "withholds the bindings of the given user no more, and only those" do
      supersede("user-1", nil, [{{:room_a, "page"}, "user-1"}, {{:room_b, "page"}, "user-2"}])

      update_identity("test-instance-id", sse_pid_of("test-instance-id"), nil, "user-1")

      assert withheld_keys_of("test-instance-id") == [{:room_b, "page"}]
    end

    test "has the bindings of the given user unheard no more, and only those" do
      attach_connection("test-instance-id", nil, nil, self(), [])
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], "user-1")
      apply_deltas("test-instance-id", [{:room_b, "page"}], [], "user-2")
      put_time_at("test-instance-id", :since, {:room_b, "page"}, 1_000)

      update_identity("test-instance-id", self(), nil, "user-1")

      assert unheard_of("test-instance-id") == %{{:room_b, "page"} => 1_000}
    end

    test "withholds the bindings of the user before from now on, until they are dropped" do
      key = {:room_a, "page"}
      attach_connection("test-instance-id", nil, "user-1", self(), [{key, "user-1"}])
      put_time_at("test-instance-id", :since, key, 1_000)

      before_change = System.system_time(:millisecond)
      update_identity("test-instance-id", self(), nil, "user-2")

      assert %{^key => {"user-1", 1_000, silent_from}} = timed_bindings_of("test-instance-id")
      assert silent_from >= before_change
    end

    test "renews the time the user became known only when the user changes" do
      attach_connection("test-instance-id", "session-1", "user-1", self(), [
        {{:room_a, "page"}, nil}
      ])

      put_time_at("test-instance-id", :since, {:room_a, "page"}, 1_000)
      put_user_since("test-instance-id", 2_000)

      update_identity("test-instance-id", self(), "session-2", "user-1")
      assert user_since_of("test-instance-id") == 2_000

      before_change = System.system_time(:millisecond)
      update_identity("test-instance-id", self(), "session-2", "user-2")

      assert user_since_of("test-instance-id") >= before_change
      assert since_of("test-instance-id") == %{{:room_a, "page"} => 1_000}
    end

    test "keeps every withheld binding withheld when nobody is logged in" do
      supersede("user-1", nil, [{{:room_a, "page"}, "user-1"}])

      update_identity("test-instance-id", sse_pid_of("test-instance-id"), nil, nil)

      assert withheld_keys_of("test-instance-id") == [{:room_a, "page"}]
    end

    test "changes nothing for a connection that doesn't own the entry" do
      supersede("user-1", nil, [{{:room_a, "page"}, "user-1"}])

      :ok = update_identity("test-instance-id", self(), "other-session", "user-1")

      assert identity_of("test-instance-id") == {nil, nil}
      assert withheld_keys_of("test-instance-id") == [{:room_a, "page"}]
    end
  end

  describe "handle {:apply_deltas_remote_reply, ...}" do
    @describetag attach_wait_ms: @parked_wait_ms

    test "releases the parked caller with the holder's result" do
      task = park_apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")
      waiter_ref = parked_waiter_ref("test-instance-id")

      send(
        Process.whereis(SubscriptionRegistry),
        {:apply_deltas_remote_reply, "test-instance-id", {waiter_ref, nil},
         {[{:room_a, "page"}], [{:room_b, "comp_1"}]}}
      )

      assert Task.await(task) == {[{:room_a, "page"}], [{:room_b, "comp_1"}]}
    end

    test "releases the parked caller when the reply echoes the slot its ask carried" do
      stop_supervised!(SubscriptionRegistry)
      start_supervised!({SubscriptionRegistry, attach_wait_ms: @parked_wait_ms})

      instance_id = "test-instance-id"
      Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.instance_announce_topic(instance_id))

      task =
        Task.async(fn ->
          apply_deltas(instance_id, [{:room_a, "page"}], [], "test-user-id", 1_234)
        end)

      assert_receive {:apply_deltas_remote, ^instance_id, _adds, _drops, _user_id, registry_pid,
                      slot}

      # Both a holder on this release and one on an earlier release send the slot back as is.
      send(
        registry_pid,
        {:apply_deltas_remote_reply, instance_id, slot, {[{:room_a, "page"}], []}}
      )

      assert Task.await(task) == {[{:room_a, "page"}], []}
    end

    test "releases the parked caller when the reply carries a bare waiter ref" do
      task = park_apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")
      waiter_ref = parked_waiter_ref("test-instance-id")

      send(
        Process.whereis(SubscriptionRegistry),
        {:apply_deltas_remote_reply, "test-instance-id", waiter_ref, {[{:room_a, "page"}], []}}
      )

      assert Task.await(task) == {[{:room_a, "page"}], []}
    end

    test "releases the parked caller with a holder's refusal" do
      task =
        Task.async(fn ->
          apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id", 0)
        end)

      wait_until(fn ->
        SubscriptionRegistry
        |> :sys.get_state()
        |> Map.fetch!(:waiters)
        |> Map.has_key?("test-instance-id")
      end)

      waiter_ref = parked_waiter_ref("test-instance-id")

      send(
        Process.whereis(SubscriptionRegistry),
        {:apply_deltas_remote_reply, "test-instance-id", {waiter_ref, 0}, :stale}
      )

      assert Task.await(task) == :stale
    end

    test "drops the released waiter from the parked set" do
      task = park_apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")
      waiter_ref = parked_waiter_ref("test-instance-id")

      send(
        Process.whereis(SubscriptionRegistry),
        {:apply_deltas_remote_reply, "test-instance-id", {waiter_ref, nil}, {[], []}}
      )

      # get_state queues behind the reply, so the waiter must already be gone by the time
      # it returns. The window is long enough that only the reply can have cleared it.
      assert :sys.get_state(SubscriptionRegistry).waiters == %{}

      Task.await(task)
    end

    test "logs nothing when the waiter's timer fires after the holder answered" do
      task = park_apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")
      waiter_ref = parked_waiter_ref("test-instance-id")

      log =
        capture_log(fn ->
          send(
            Process.whereis(SubscriptionRegistry),
            {:apply_deltas_remote_reply, "test-instance-id", {waiter_ref, nil}, {[], []}}
          )

          Task.await(task)

          # The stale timer fires against an absent waiter. get_state queues behind it, so it
          # has been handled by the time get_state returns.
          fire_park_timer("test-instance-id", waiter_ref)
          :sys.get_state(SubscriptionRegistry)
        end)

      refute log =~ "No connection attached"
    end

    test "leaves parked callers untouched when no waiter carries the ref" do
      task = park_apply_deltas("test-instance-id", [{:room_a, "page"}], [], "test-user-id")

      send(
        Process.whereis(SubscriptionRegistry),
        {:apply_deltas_remote_reply, "test-instance-id", {make_ref(), nil}, {[], []}}
      )

      assert Map.has_key?(:sys.get_state(SubscriptionRegistry).waiters, "test-instance-id")

      # The caller stays parked until its timer fires, and is answered the way the timer answers.
      fire_park_timer("test-instance-id", parked_waiter_ref("test-instance-id"))
      capture_log(fn -> assert Task.await(task) == {[{:room_a, "page"}], []} end)
    end

    test "is a no-op for an instance with no parked callers" do
      state_before = :sys.get_state(SubscriptionRegistry)

      send(
        Process.whereis(SubscriptionRegistry),
        {:apply_deltas_remote_reply, "test-unknown-instance-id", {make_ref(), nil}, {[], []}}
      )

      assert :sys.get_state(SubscriptionRegistry) == state_before
    end
  end

  describe "handle {:apply_deltas_republish, ...}" do
    test "is a no-op when no waiter carries the ref" do
      Phoenix.PubSub.subscribe(
        Hologram.PubSub,
        Realtime.instance_announce_topic("test-instance-id")
      )

      state_before = :sys.get_state(SubscriptionRegistry)

      send(
        Process.whereis(SubscriptionRegistry),
        {:apply_deltas_republish, "test-instance-id", make_ref()}
      )

      assert :sys.get_state(SubscriptionRegistry) == state_before

      refute_receive {:apply_deltas_remote, _instance_id, _adds, _drops, _user_id, _registry_pid,
                      _slot}
    end
  end

  describe "handle {:DOWN, ...}" do
    test "deletes the entry when the monitored SSE pid dies" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

      test_ref = Process.monitor(sse_pid)
      Process.exit(sse_pid, :kill)
      assert_receive {:DOWN, ^test_ref, :process, _object, _reason}

      # Sync with the registry's mailbox so its DOWN is processed before we check ETS
      :sys.get_state(SubscriptionRegistry)

      assert :ets.lookup(ets_table_name(), "test-instance-id") == []
    end

    test "leaves entries for other instances untouched when one pid dies" do
      sse_pid_a = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id-a", sse_pid_a)

      sse_pid_b = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id-b", sse_pid_b)

      test_ref = Process.monitor(sse_pid_a)
      Process.exit(sse_pid_a, :kill)
      assert_receive {:DOWN, ^test_ref, :process, _object, _reason}

      # Sync with the registry's mailbox so its DOWN is processed before we check ETS
      :sys.get_state(SubscriptionRegistry)

      assert :ets.lookup(ets_table_name(), "test-instance-id-a") == []

      assert [{"test-instance-id-b", _entry}] =
               :ets.lookup(ets_table_name(), "test-instance-id-b")
    end

    test "ignores DOWN messages from non-monitored refs and leaves existing entries untouched" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

      send(
        Process.whereis(SubscriptionRegistry),
        {:DOWN, make_ref(), :process, self(), :normal}
      )

      # Sync with the registry's mailbox so its DOWN is processed before we check ETS
      :sys.get_state(SubscriptionRegistry)

      assert [{"test-instance-id", _entry}] = :ets.lookup(ets_table_name(), "test-instance-id")
    end
  end

  describe "switch_number_of/1" do
    test "returns the number of the last numbered switch" do
      attach_connection("test-instance-id", nil, nil, self(), [], 10)

      assert switch_number_of("test-instance-id") == 10
    end

    test "returns nil when there was no numbered switch" do
      :ok = register_connection("test-instance-id", self())

      assert switch_number_of("test-instance-id") == nil
    end

    test "returns nil when there is no entry" do
      assert switch_number_of("test-instance-id") == nil
    end
  end

  describe "timed_bindings/1" do
    test "returns each binding with its user, the time it was made and the time it went silent" do
      entry = %{
        bindings: %{
          {:room_a, "page"} => "user-1",
          {:room_b, "page"} => nil,
          {:room_c, "page"} => "user-2",
          {:room_d, "page"} => "user-3"
        },
        since: %{
          {:room_a, "page"} => 1_000,
          {:room_b, "page"} => 2_000,
          {:room_c, "page"} => 3_000,
          {:room_d, "page"} => 4_000
        },
        user_id: "user-3",
        withheld: %{{:room_a, "page"} => 1_500}
      }

      assert timed_bindings(entry) == %{
               {:room_a, "page"} => {"user-1", 1_000, 1_500},
               {:room_b, "page"} => {nil, 2_000, nil},
               {:room_c, "page"} => {"user-2", 3_000, 3_000},
               {:room_d, "page"} => {"user-3", 4_000, nil}
             }
    end
  end

  describe "timed_bindings_of/1" do
    test "returns all the bindings of the entry" do
      attach_connection("test-instance-id", nil, "my-user", self(), [
        {{:room_a, "page"}, "my-user"},
        {{:room_b, "page"}, nil}
      ])

      put_time_at("test-instance-id", :since, {:room_a, "page"}, 1_000)
      put_time_at("test-instance-id", :since, {:room_b, "page"}, 2_000)

      assert timed_bindings_of("test-instance-id") == %{
               {:room_a, "page"} => {"my-user", 1_000, nil},
               {:room_b, "page"} => {nil, 2_000, nil}
             }
    end

    test "returns an empty map when there is no entry" do
      assert timed_bindings_of("test-instance-id") == %{}
    end
  end

  describe "unwatched_bindings/1" do
    test "returns only the withheld and the unheard bindings, with their times" do
      entry = %{
        bindings: %{
          {:room_a, "page"} => "user-1",
          {:room_b, "page"} => nil,
          {:room_c, "page"} => "user-2",
          {:room_d, "page"} => "user-3"
        },
        since: %{
          {:room_a, "page"} => 1_000,
          {:room_b, "page"} => 1_000,
          {:room_c, "page"} => 2_000,
          {:room_d, "page"} => 1_000
        },
        user_id: "user-3",
        withheld: %{{:room_a, "page"} => 1_500}
      }

      assert unwatched_bindings(entry) == %{
               {:room_a, "page"} => {"user-1", 1_000, 1_500},
               {:room_c, "page"} => {"user-2", 2_000, 2_000}
             }
    end
  end

  describe "user_since/2" do
    test "returns the time the user became known" do
      assert user_since(%{user_id: "my-user", user_since: 1_000}, "my-user") == 1_000
    end

    test "returns nil for another user" do
      assert user_since(%{user_id: "my-user", user_since: 1_000}, "other-user") == nil
    end
  end

  describe "user_since_of/2" do
    test "returns the time the user of the entry became known" do
      attach_connection("test-instance-id", nil, "my-user", self(), [])
      put_user_since("test-instance-id", 1_000)

      assert user_since_of("test-instance-id", "my-user") == 1_000
    end

    test "returns nil for another user" do
      attach_connection("test-instance-id", nil, "my-user", self(), [])

      assert user_since_of("test-instance-id", "other-user") == nil
    end

    test "returns nil when there is no entry" do
      assert user_since_of("test-instance-id", "my-user") == nil
    end
  end

  describe "watched_bindings_of/1" do
    test "leaves out the withheld and the unheard bindings" do
      supersede("user-1", nil, [{{:room_a, "page"}, "user-1"}, {{:room_b, "page"}, nil}])
      apply_deltas("test-instance-id", [{:room_c, "page"}], [], "user-2")

      put_time_at("test-instance-id", :since, {:room_b, "page"}, 1_000)

      assert watched_bindings_of("test-instance-id") == %{{:room_b, "page"} => {nil, 1_000, nil}}
    end

    test "returns an empty map when there is no entry" do
      assert watched_bindings_of("test-instance-id") == %{}
    end
  end

  describe "withheld_bindings_of/1" do
    test "returns the withheld bindings of the entry" do
      supersede("old-user", nil, [{{:room_a, "page"}, "old-user"}, {{:room_b, "page"}, nil}])
      apply_deltas("test-instance-id", [{:room_c, "page"}], [], "other-user")
      put_time_at("test-instance-id", :since, {:room_a, "page"}, 1_000)
      put_time_at("test-instance-id", :withheld, {:room_a, "page"}, 1_500)

      assert withheld_bindings_of("test-instance-id") == %{
               {:room_a, "page"} => {"old-user", 1_000, 1_500}
             }
    end

    test "returns an empty map when there is no entry" do
      assert withheld_bindings_of("test-instance-id") == %{}
    end
  end
end
