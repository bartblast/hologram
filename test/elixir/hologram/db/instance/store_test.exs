defmodule Hologram.DB.Instance.StoreTest do
  # async: false - the store is one for the whole VM.
  use Hologram.Test.BasicCase, async: false

  import Hologram.DB.Instance.Store

  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store

  # Starts a store outside the test supervisor, for a test that ends it itself.
  defp start_unlinked! do
    {:ok, store} = GenServer.start(Store, nil, name: Store)

    on_exit(fn ->
      if Process.alive?(store), do: GenServer.stop(store)
    end)

    store
  end

  describe "bound/1" do
    test "returns nil for a process that isn't bound" do
      start_supervised!(Store)

      assert bound(self()) == nil
    end
  end

  describe "claim/2" do
    setup do
      start_supervised!(Store)

      :ok
    end

    test "claims the process for the instance" do
      instance = Instance.new("my_db")

      assert claim(self(), instance) == :ok
      assert claimed(self()) == instance
    end

    test "returns :ok again for the same instance" do
      instance = Instance.new("my_db")
      claim(self(), instance)

      assert claim(self(), instance) == :ok
    end

    test "returns an error when another instance has claimed the process" do
      first = Instance.new("my_db")
      claim(self(), first)

      assert claim(self(), Instance.new("my_db")) == {:error, :taken}
      assert claimed(self()) == first
    end

    test "returns an error when the instance's lease has ended" do
      instance = Instance.new("my_db")
      end_lease(instance)

      assert claim(self(), instance) == {:error, :ended}
      assert claimed(self()) == nil
    end

    # As left by a lease that is just ending.
    test "takes over a process from an instance whose lease has ended" do
      first = Instance.new("my_db")
      second = Instance.new("my_db")
      end_lease(first)
      :ets.insert(Store, {{:claimed, self()}, first.id, first})

      assert claim(self(), second) == :ok
      assert claimed(self()) == second
    end
  end

  describe "claimed/1" do
    test "returns nil for a process no instance has claimed" do
      start_supervised!(Store)

      assert claimed(self()) == nil
    end
  end

  describe "delete_bound/1" do
    test "removes what was recorded of the process" do
      start_supervised!(Store)
      put_bound(self(), Process.group_leader(), nil)

      assert delete_bound(self()) == :ok
      assert bound(self()) == nil
    end
  end

  describe "end_lease/1" do
    setup do
      start_supervised!(Store)

      [instance: Instance.new("my_db"), other: Instance.new("my_db")]
    end

    test "ends the lease of the given instance only", %{instance: instance, other: other} do
      assert end_lease(instance) == :ok

      assert ended?(instance.id)
      refute ended?(other.id)
    end

    test "frees the processes the instance has claimed only", %{instance: instance, other: other} do
      other_pid = Process.whereis(registry())
      claim(self(), instance)
      claim(other_pid, other)

      end_lease(instance)

      assert claimed(self()) == nil
      assert claimed(other_pid) == other
    end

    test "ends the sharing of the instance only", %{instance: instance, other: other} do
      put_shared(instance)
      end_lease(other)

      assert shared() == instance

      end_lease(instance)

      assert shared() == nil
    end

    test "keeps the owner and the relay", %{instance: instance} do
      put_owner(self(), instance)
      relay = start_relay(instance)

      end_lease(instance)

      assert owned(self()) == instance
      assert leased(instance.id) == instance
      assert relayed(relay) == instance
      assert Process.alive?(relay)
    end
  end

  describe "ended?/1" do
    test "returns false for an instance whose lease hasn't ended" do
      start_supervised!(Store)

      refute ended?("a")
    end
  end

  describe "ending?/1" do
    setup do
      start_supervised!(Store)

      [instance: Instance.new("my_db")]
    end

    test "returns false for an instance whose lease goes on", %{instance: instance} do
      refute ending?(instance.id)
    end

    test "returns true once the lease has ended without the mark", %{instance: instance} do
      end_lease(instance)

      assert ending?(instance.id)
    end
  end

  describe "doubts/1" do
    test "returns nil when nothing was put" do
      start_supervised!(Store)

      assert doubts("a") == nil
    end

    test "returns nil for an instance nothing was put for" do
      start_supervised!(Store)
      put_new_doubts("a", :atomics.new(1, signed: false))

      assert doubts("b") == nil
    end
  end

  describe "final_seq/1" do
    test "returns nil when nothing was put" do
      start_supervised!(Store)

      assert final_seq("a") == nil
    end

    test "returns nil for an instance nothing was put for" do
      start_supervised!(Store)
      put_final_seq("a", {:atomics.new(2, signed: true), "log", nil})

      assert final_seq("b") == nil
    end
  end

  describe "leased/1" do
    test "returns nil for an instance that wasn't leased" do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      put_shared(instance)

      assert leased(instance.id) == nil
    end
  end

  describe "owned/1" do
    test "returns nil for a process no instance is leased to" do
      start_supervised!(Store)

      assert owned(self()) == nil
    end
  end

  describe "put_bound/3" do
    setup do
      start_supervised!(Store)

      [group_leader: Process.group_leader(), instance: Instance.new("my_db")]
    end

    test "records the group leader and the instance of the process", %{
      group_leader: group_leader,
      instance: instance
    } do
      put_owner(self(), instance)

      assert put_bound(self(), group_leader, instance) == :ok
      assert bound(self()) == {group_leader, instance}
    end

    test "records a process bound to none", %{group_leader: group_leader} do
      assert put_bound(self(), group_leader, nil) == :ok
      assert bound(self()) == {group_leader, nil}
    end

    test "is kept once the lease has ended", %{group_leader: group_leader, instance: instance} do
      put_owner(self(), instance)
      put_bound(self(), group_leader, instance)
      end_lease(instance)

      assert bound(self()) == {group_leader, instance}
    end
  end

  describe "put_ending/1" do
    test "marks the lease of the given instance only as ending, not as ended" do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      other = Instance.new("my_db")

      assert put_ending(instance) == :ok

      assert ending?(instance.id)
      refute ended?(instance.id)
      refute ending?(other.id)
    end
  end

  describe "put_new_doubts/2" do
    test "keeps the counter put first for the instance" do
      start_supervised!(Store)
      first = :atomics.new(1, signed: false)

      assert put_new_doubts("a", first) == :ok
      assert put_new_doubts("a", :atomics.new(1, signed: false)) == :ok

      assert doubts("a") == first
    end

    test "keeps what another process puts" do
      start_supervised!(Store)
      counter = :atomics.new(1, signed: false)

      fn -> put_new_doubts("a", counter) end
      |> Task.async()
      |> Task.await()

      assert doubts("a") == counter
    end
  end

  describe "put_final_seq/2" do
    test "keeps what was put last for the instance" do
      start_supervised!(Store)
      first = {:atomics.new(2, signed: true), "first_log", nil}
      second = {:atomics.new(2, signed: true), "second_log", "second_log/1"}

      assert put_final_seq("a", first) == :ok
      assert put_final_seq("a", second) == :ok

      assert final_seq("a") == second
    end

    test "keeps what another process puts" do
      start_supervised!(Store)
      published = {:atomics.new(2, signed: true), "log", "log/1"}

      fn -> put_final_seq("a", published) end
      |> Task.async()
      |> Task.await()

      assert final_seq("a") == published
    end
  end

  describe "put_owner/2" do
    test "records the instance leased to the process" do
      start_supervised!(Store)
      instance = Instance.new("my_db")

      assert put_owner(self(), instance) == :ok
      assert owned(self()) == instance
      assert leased(instance.id) == instance
    end
  end

  describe "put_shared/1" do
    test "shares the instance" do
      start_supervised!(Store)
      instance = Instance.new("my_db")

      assert put_shared(instance) == :ok
      assert shared() == instance
    end
  end

  describe "refusing?/0" do
    test "is true from refuse_unowned/0 until the store stops" do
      start_supervised!(Store)
      refute refusing?()

      assert refuse_unowned() == :ok
      assert refusing?()

      stop_supervised!(Store)
      refute refusing?()
    end

    # The registry logs being killed along with the store.
    @tag :capture_log
    test "is false in a store started after one that was killed" do
      store = start_unlinked!()
      ref = Process.monitor(store)
      refuse_unowned()
      Process.exit(store, :kill)
      assert_receive {:DOWN, ^ref, :process, ^store, :killed}

      start_supervised!(Store)

      refute refusing?()
    end
  end

  describe "relay/1" do
    test "returns nil for an instance with no relay" do
      start_supervised!(Store)

      assert relay("a") == nil
    end
  end

  describe "relayed/1" do
    test "returns nil for a process that is no relay" do
      start_supervised!(Store)

      assert relayed(self()) == nil
    end
  end

  describe "running?/0" do
    test "is true only while the store runs" do
      refute running?()

      start_supervised!(Store)
      assert running?()

      stop_supervised!(Store)
      refute running?()
    end

    test "is false once the registry's end has taken the store down" do
      store = start_unlinked!()
      ref = Process.monitor(store)

      Supervisor.stop(registry())

      assert_receive {:DOWN, ^ref, :process, ^store, :normal}
      refute running?()
    end
  end

  describe "shared/0" do
    test "returns nil when no instance is shared" do
      start_supervised!(Store)

      assert shared() == nil
    end
  end

  describe "start_link/1" do
    # The registry logs being killed along with the store.
    @tag :capture_log
    test "starts again right after the store was killed" do
      for _run <- 1..20 do
        store = start_unlinked!()
        ref = Process.monitor(store)
        Process.exit(store, :kill)
        assert_receive {:DOWN, ^ref, :process, ^store, :killed}

        start_supervised!(Store)
        assert running?()

        stop_supervised!(Store)
      end
    end

    test "starts the registry, and frees its name and the table's when it stops" do
      for _run <- 1..2 do
        start_supervised!(Store)

        assert is_pid(Process.whereis(registry()))
        assert final_seq("a") == nil

        stop_supervised!(Store)

        assert Process.whereis(registry()) == nil
        assert :ets.whereis(Store) == :undefined
      end
    end
  end

  describe "start_relay/1" do
    test "starts the instance's relay, passing on to the caller's group leader" do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      {:ok, group_leader} = StringIO.open("")
      Process.group_leader(self(), group_leader)

      relay = start_relay(instance)

      assert relay(instance.id) == relay
      assert relayed(relay) == instance

      IO.write(relay, "written")
      assert StringIO.flush(group_leader) == "written"
    end

    test "has the relay pass on to the given group leader" do
      start_supervised!(Store)
      {:ok, group_leader} = StringIO.open("")

      "my_db"
      |> Instance.new()
      |> start_relay(group_leader)
      |> IO.write("written")

      assert StringIO.flush(group_leader) == "written"
    end

    test "has the relay run until the store stops" do
      start_supervised!(Store)
      relay = start_relay(Instance.new("my_db"))
      ref = Process.monitor(relay)

      stop_supervised!(Store)

      assert_receive {:DOWN, ^ref, :process, ^relay, :normal}
    end
  end

  describe "unclaim/2" do
    setup do
      start_supervised!(Store)

      :ok
    end

    test "ends the claim of the process" do
      instance = Instance.new("my_db")
      claim(self(), instance)

      assert unclaim(self(), instance) == :ok
      assert claimed(self()) == nil
    end

    test "keeps the claim of another instance" do
      instance = Instance.new("my_db")
      other = Instance.new("other_db")
      claim(self(), other)

      assert unclaim(self(), instance) == :ok
      assert claimed(self()) == other
    end

    test "returns :ok for a process no instance has claimed" do
      assert unclaim(self(), Instance.new("my_db")) == :ok
    end
  end

  describe "unshare/1" do
    test "ends the sharing of the instance only, and leaves its lease" do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      put_shared(instance)

      unshare(Instance.new("my_db"))

      assert shared() == instance

      assert unshare(instance) == :ok
      assert shared() == nil
      refute ended?(instance.id)
    end
  end
end
