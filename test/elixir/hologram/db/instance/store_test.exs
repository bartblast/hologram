defmodule Hologram.DB.Instance.StoreTest do
  # async: false - the store is one for the whole VM.
  use Hologram.Test.BasicCase, async: false

  import Hologram.DB.Instance.Store

  alias Hologram.DB.Instance.Store

  # Starts a store outside the test supervisor, for a test that ends it itself.
  defp start_unlinked! do
    {:ok, store} = GenServer.start(Store, nil, name: Store)

    on_exit(fn ->
      if Process.alive?(store), do: GenServer.stop(store)
    end)

    store
  end

  describe "final_seq/1" do
    test "returns nil when nothing was put" do
      start_supervised!(Store)

      assert final_seq("a") == nil
    end

    test "returns nil for an instance nothing was put for" do
      start_supervised!(Store)
      put_final_seq("a", {:atomics.new(1, signed: true), "log"})

      assert final_seq("b") == nil
    end
  end

  describe "put_final_seq/2" do
    test "keeps what was put last for the instance" do
      start_supervised!(Store)
      first = {:atomics.new(1, signed: true), "first_log"}
      second = {:atomics.new(1, signed: true), "second_log"}

      assert put_final_seq("a", first) == :ok
      assert put_final_seq("a", second) == :ok

      assert final_seq("a") == second
    end

    test "keeps what another process puts" do
      start_supervised!(Store)
      published = {:atomics.new(1, signed: true), "log"}

      fn -> put_final_seq("a", published) end
      |> Task.async()
      |> Task.await()

      assert final_seq("a") == published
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
end
