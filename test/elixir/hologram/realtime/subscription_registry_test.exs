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
    [{_from, waiter_ref, _adds, _drops, _user_id, _started_at}] =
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

  defp switch_number_of(instance_id) do
    [{^instance_id, entry}] = :ets.lookup(ets_table_name(), instance_id)
    Map.get(entry, :switch_number)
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
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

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
  end

  describe "apply_deltas/5" do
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
  end

  describe "attach_connection/6" do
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

    test "preserves the prior bindings across a supersede" do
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

    test "adds the validated bindings to the ones not granted to the session's prior user" do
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

      assert Enum.sort(channels) == [:room_b, :room_c, :room_d, :room_e]

      assert bindings_of("test-instance-id") == %{
               {:room_b, "page"} => nil,
               {:room_c, "page"} => "new-user",
               {:room_d, "page"} => nil,
               {:room_e, "page"} => "new-user"
             }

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

      assert channels == [:room_b]
      assert bindings_of("test-instance-id") == %{{:room_b, "page"} => "new-user"}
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

      assert_receive {:prior_received, {:close, :superseded}}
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
      refute_receive {:close, :superseded}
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

  describe "drop_for_identity_change/2" do
    test "drops bindings whose authorizing_user_id is non-nil and not equal to new_user_id" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}, {:room_b, "comp_1"}], [], 7)

      {dropped_keys, _zero_crossings} = drop_for_identity_change("test-instance-id", 8)

      assert Enum.sort(dropped_keys) == [{:room_a, "page"}, {:room_b, "comp_1"}]
      assert bindings_of("test-instance-id") == %{}
    end

    test "keeps anonymous-authorized bindings across the identity change" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], nil)
      apply_deltas("test-instance-id", [{:room_b, "comp_1"}], [], 7)

      {dropped_keys, _zero_crossings} = drop_for_identity_change("test-instance-id", 8)

      assert dropped_keys == [{:room_b, "comp_1"}]
      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => nil}
    end

    test "keeps bindings already authorized by the new user_id" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)
      apply_deltas("test-instance-id", [{:room_b, "comp_1"}], [], 8)

      {dropped_keys, _zero_crossings} = drop_for_identity_change("test-instance-id", 8)

      assert dropped_keys == [{:room_a, "page"}]
      assert bindings_of("test-instance-id") == %{{:room_b, "comp_1"} => 8}
    end

    test "returns a zero-crossing channel when its last cid-binding is dropped" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)

      {_dropped_keys, zero_crossing_channels} = drop_for_identity_change("test-instance-id", 8)

      assert zero_crossing_channels == [:room_a]
    end

    test "does not return a channel that still has a surviving cid-binding" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)
      apply_deltas("test-instance-id", [{:room_a, "comp_1"}], [], nil)

      {_dropped_keys, zero_crossing_channels} = drop_for_identity_change("test-instance-id", 8)

      assert zero_crossing_channels == []
    end

    test "returns {[], []} for an unknown instance_id" do
      assert drop_for_identity_change("test-unknown-instance-id", 8) == {[], []}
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
  end

  describe "grant_binding/5" do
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
      :ok = register_connection("test-instance-id", self())
      apply_deltas("test-instance-id", [{:room_a, "page"}], [], 7)

      :ok = grant_binding("test-instance-id", {:room_a, "page"}, 8, 10, self())

      assert bindings_of("test-instance-id") == %{{:room_a, "page"} => 7}
      assert grants_of("test-instance-id") == %{{:room_a, "page"} => 10}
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

  describe "replace_bindings/5" do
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
        fn -> drop_for_identity_change("test-instance-id", 8) end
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

  describe "update_identity/3" do
    test "updates session_id and user_id on an existing entry" do
      sse_pid = spawn(fn -> Process.sleep(:infinity) end)
      :ok = register_connection("test-instance-id", sse_pid)

      :ok = update_identity("test-instance-id", "test-session-id", "test-user-id")

      assert identity_of("test-instance-id") == {"test-session-id", "test-user-id"}
    end

    test "is a no-op for an unknown instance_id" do
      :ok = update_identity("test-unknown-instance-id", "test-session-id", "test-user-id")

      assert identity_of("test-unknown-instance-id") == nil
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
end
