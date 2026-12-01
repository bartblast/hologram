defmodule Hologram.DB.InstanceTest do
  # async: false - the store is one for the whole VM.
  use Hologram.Test.BasicCase, async: false

  import Hologram.DB.Instance

  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store

  describe "current/0" do
    test "returns the default instance when no store runs" do
      assert current() == default()
    end

    test "passes over the instance put when no store runs" do
      put_current(new("my_db"))

      assert current() == default()
    end

    test "returns the instance put while the store runs" do
      start_supervised!(Store)
      instance = new("my_db")
      put_current(instance)

      assert current() == instance
    end

    test "returns the default instance in a process with none put while the store runs" do
      start_supervised!(Store)

      assert current() == default()
    end

    test "returns the default instance again once the store has stopped" do
      start_supervised!(Store)
      put_current(new("my_db"))
      stop_supervised!(Store)

      assert current() == default()
    end
  end

  describe "default/0" do
    test "carries the names a node's processes run under" do
      assert default() == %Instance{
               database: nil,
               dispatcher: Hologram.Sync.Dispatcher,
               gate: Hologram.Sync.Gate,
               id: nil,
               job_notifications: Hologram.Job.Notifications,
               pool: Hologram.DB.Pool,
               read_edge: Hologram.Sync.ReadEdge,
               run_lock: Hologram.Job.RunLock,
               runs: Hologram.Job.Runs,
               sessions: Hologram.Sync.SessionRegistry,
               sync_notifications: Hologram.Sync.Notifications,
               sync_pool: Hologram.Sync.Pool,
               sync_supervisor: Hologram.Sync.Supervisor,
               worker: Hologram.Job.Worker
             }
    end

    # The job unit keeps its own names for now, and the two have to agree.
    test "agrees with the names the job unit starts its processes under" do
      {:ok, {_flags, children}} = Hologram.Job.Supervisor.init([])

      names =
        Enum.map(children, fn %{start: {_module, _function, [opts]}} -> opts[:name] end)

      assert names == [
               default().job_notifications,
               default().run_lock,
               default().runs,
               default().worker
             ]
    end
  end

  describe "new/1" do
    test "carries the database and an id of its own" do
      first = new("my_db")
      second = new("my_db")

      assert first.database == "my_db"
      assert first.id =~ ~r/\A[0-9a-f]{32}\z/
      assert first.id != second.id
    end

    test "names its processes in the store's registry, by its id and their role" do
      instance = new("my_db")

      for role <- [
            :dispatcher,
            :gate,
            :job_notifications,
            :pool,
            :read_edge,
            :run_lock,
            :runs,
            :sync_notifications,
            :sync_pool,
            :sync_supervisor,
            :worker
          ] do
        assert Map.fetch!(instance, role) ==
                 {:via, Registry, {Store.registry(), {instance.id, role}}}
      end
    end

    test "names its session registry by its id" do
      instance = new("my_db")

      assert Atom.to_string(instance.sessions) ==
               "Elixir.Hologram.Sync.SessionRegistry.#{instance.id}"
    end

    test "names processes another instance's names don't find" do
      start_supervised!(Store)
      first = new("my_db")
      second = new("my_db")

      {:ok, _owner} = Registry.register(Store.registry(), {first.id, :gate}, nil)

      assert GenServer.whereis(first.gate) == self()
      assert GenServer.whereis(second.gate) == nil
    end
  end

  describe "put_current/1" do
    test "puts the instance for the calling process only" do
      start_supervised!(Store)

      assert put_current(new("my_db")) == :ok

      other =
        fn -> current() end
        |> Task.async()
        |> Task.await()

      # Nothing looks past the process's own dictionary.
      assert other == default()
    end
  end
end
