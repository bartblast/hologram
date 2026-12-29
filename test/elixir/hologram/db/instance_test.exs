defmodule Hologram.DB.InstanceTest do
  # async: false - the store is one for the whole VM.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO
  import Hologram.DB.Instance

  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.MisuseError

  @ended_msg "the test this process was started for or worked for has ended, and its database with it. Wait for the process in the test, or start it with start_supervised!/1, so that it ends with the test."

  @unbound_msg "this request belongs to no test, so it has no database to use. In an async test only the Chrome browsers that `use Wallaby.Feature` starts use the test's database, with `use Hologram.Test.E2ECase` before it. A test that uses any other browser or client needs async: false. A test that calls the app's endpoint itself, like a controller test, needs Hologram.Test.DatabaseCase."

  @unowned_msg "this process belongs to no test, so it has no database to use. A test that uses the data layer needs Hologram.Test.DatabaseCase, or Hologram.Test.E2ECase when it drives the app from its UI, and a setup_all or on_exit block has no database in either. A process that was running before the test, like one the app started, can use the test's database after Hologram.Test.claim_process/1, and in a test with async: false it uses it without that."

  # Has the test process own a new instance and print through its relay, as a lease does.
  defp lease! do
    instance = new("my_db")
    Store.put_owner(self(), instance)

    relay = Store.start_relay(instance)
    Process.group_leader(self(), relay)

    instance
  end

  # Runs the function in a process that was spawned by one that has ended, so it has nothing of the
  # test but its group leader.
  defp in_orphan(fun) do
    test_pid = self()

    {starter, starter_ref} =
      spawn_monitor(fn ->
        orphan =
          spawn(fn ->
            receive do
              :go -> send(test_pid, {:answer, self(), run(fun)})
            end
          end)

        send(test_pid, {:orphan, orphan})
      end)

    assert_receive {:DOWN, ^starter_ref, :process, ^starter, :normal}
    assert_receive {:orphan, orphan}
    send(orphan, :go)
    assert_receive {:answer, ^orphan, answer}

    answer
  end

  defp in_task(fun) do
    fun
    |> Task.async()
    |> Task.await()
  end

  defp in_unowned(fun), do: in_process(start_unowned!(), fun)

  # The process calling Agent.get/2 isn't the agent's caller, so the agent has only what started it.
  defp in_process(agent, fun), do: Agent.get(agent, fn _state -> run(fun) end)

  defp run(fun) do
    fun.()
  rescue
    error in MisuseError -> {:raised, error.message}
  end

  # Starts an agent of no test: what started it has ended, and it prints through the node's own group
  # leader.
  defp start_unowned! do
    test_pid = self()

    {starter, ref} =
      spawn_monitor(fn ->
        Process.group_leader(self(), Process.whereis(:user))
        {:ok, agent} = Agent.start(fn -> nil end)
        send(test_pid, {:agent, agent})
      end)

    assert_receive {:DOWN, ^ref, :process, ^starter, :normal}
    assert_receive {:agent, agent}
    on_exit(fn -> Process.exit(agent, :kill) end)

    agent
  end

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

  describe "current/0, in a process of a test" do
    setup do
      start_supervised!(Store)

      :ok
    end

    test "returns the instance leased to the process" do
      instance = lease!()

      assert current() == instance
    end

    # It prints through no relay, so its parent is all it has of the test.
    test "returns the instance in a spawned process" do
      instance = new("my_db")
      Store.put_owner(self(), instance)
      test_pid = self()

      spawn_link(fn -> send(test_pid, {:current, current()}) end)

      assert_receive {:current, ^instance}
    end

    test "returns the instance in a spawned process whose starter has ended" do
      instance = lease!()

      assert in_orphan(&current/0) == instance
    end

    test "returns the instance in a task, and in a task of that one" do
      instance = lease!()

      task =
        Task.async(fn ->
          task = Task.async(&current/0)

          {current(), Task.await(task)}
        end)

      assert Task.await(task) == {instance, instance}
    end

    test "returns the caller's instance in a task of a supervisor that was running before" do
      supervisor = start_supervised!(Task.Supervisor)
      instance = lease!()

      assert supervisor
             |> Task.Supervisor.async(&current/0)
             |> Task.await() == instance
    end

    test "takes the caller's instance over the one of the supervisor's own" do
      first = new("my_db")
      supervisor = start_supervised!(Task.Supervisor)
      Store.claim(supervisor, first)
      second = lease!()

      assert supervisor
             |> Task.Supervisor.async(&current/0)
             |> Task.await() == second
    end

    test "returns the instance in a process started with start_supervised!/1" do
      instance = lease!()
      agent = start_supervised!({Agent, fn -> nil end})

      assert in_process(agent, &current/0) == instance
    end

    # The process that went by it may have ended since, and another test's process taken it.
    test "passes over an ancestor given by its name" do
      lease!()
      name = __MODULE__.Starter
      Process.register(self(), name)

      agent = start_unowned!()
      in_process(agent, fn -> Process.put(:"$ancestors", [name]) end)

      assert in_process(agent, &current/0) == default()
    end

    # It prints through no relay, and $ancestors has the name only.
    test "returns the instance through a starter that has a name" do
      instance = new("my_db")
      Store.put_owner(self(), instance)
      Process.register(self(), __MODULE__.Starter)
      {:ok, agent} = Agent.start(fn -> nil end)
      on_exit(fn -> Agent.stop(agent) end)

      assert in_process(agent, fn -> Process.get(:"$ancestors") end) == [__MODULE__.Starter]
      assert in_process(agent, &current/0) == instance
    end

    # $ancestors has the name of the starter, and the pid of the test process after it.
    test "takes the instance of a starter that has a name over the one of an earlier starter" do
      lease!()
      instance = new("other_db")
      {:ok, starter} = Agent.start(fn -> nil end, name: __MODULE__.NamedStarter)
      on_exit(fn -> Agent.stop(starter) end)
      Store.claim(starter, instance)

      child = in_process(starter, fn -> elem(Agent.start_link(fn -> nil end), 1) end)

      assert in_process(child, fn -> Process.get(:"$ancestors") end) ==
               [__MODULE__.NamedStarter, self()]

      assert in_process(child, &current/0) == instance
    end

    test "returns the instance put in the starter" do
      instance = new("my_db")
      put_current(instance)

      assert in_task(&current/0) == instance
    end

    test "returns the instance through a starter that has ended" do
      test_pid = self()
      instance = new("my_db")

      {owner, ref} =
        spawn_monitor(fn ->
          receive do
            :go ->
              {:ok, agent} = Agent.start(fn -> nil end)
              send(test_pid, {:agent, agent})
          end
        end)

      Store.put_owner(owner, instance)
      send(owner, :go)
      assert_receive {:DOWN, ^ref, :process, ^owner, :normal}
      assert_receive {:agent, agent}
      on_exit(fn -> Agent.stop(agent) end)

      assert in_process(agent, &current/0) == instance
    end

    test "returns the instance while the output is captured" do
      instance = lease!()
      test_pid = self()

      output =
        capture_io(fn ->
          send(test_pid, {:current, current(), in_task(&current/0)})
          IO.write("captured")
        end)

      assert output == "captured"
      assert_received {:current, ^instance, ^instance}
    end

    test "passes over what isn't a local process in the process dictionary" do
      Process.put(:"$callers", [nil, :no_such_process, "caller", make_ref() | :improper])
      Process.put(:"$ancestors", :ancestors)

      assert current() == default()
    end

    test "puts the leased instance it finds in the process" do
      instance = lease!()

      {current, dictionary} = in_orphan(fn -> {current(), Process.get()} end)

      assert current == instance
      assert instance in Keyword.values(dictionary)
    end

    test "puts no default instance it finds in the process" do
      put_current(default())

      task = Task.async(fn -> {current(), Process.get()} end)
      {current, dictionary} = Task.await(task)

      assert current == default()
      refute default() in Keyword.values(dictionary)
    end

    test "raises once the lease has ended, in a process that has used it" do
      instance = lease!()
      agent = start_supervised!({Agent, fn -> nil end})
      in_process(agent, &current/0)

      Store.end_lease(instance)

      assert in_process(agent, &current/0) == {:raised, @ended_msg}
    end

    test "raises once the lease has ended, in a process that hasn't used it" do
      instance = lease!()
      Store.end_lease(instance)

      assert in_orphan(&current/0) == {:raised, @ended_msg}
      assert_error MisuseError, @ended_msg, fn -> current() end
    end
  end

  describe "current/0, in a process of no test" do
    setup do
      start_supervised!(Store)

      :ok
    end

    test "returns the default instance" do
      lease!()

      assert in_unowned(&current/0) == default()
    end

    test "returns the shared instance" do
      instance = lease!()
      Store.put_shared(instance)

      assert in_unowned(&current/0) == instance
    end

    test "returns the default instance while it's refused the data layer" do
      Store.refuse_unowned()

      assert in_unowned(&current/0) == default()
    end

    test "returns the shared instance while such processes are refused the data layer" do
      instance = lease!()
      Store.refuse_unowned()
      Store.put_shared(instance)

      assert in_unowned(&current/0) == instance
    end

    test "is asked again each time, so it doesn't outlive the sharing" do
      instance = lease!()
      agent = start_unowned!()
      Store.put_shared(instance)

      assert in_process(agent, &current/0) == instance

      Store.end_lease(instance)

      assert in_process(agent, &current/0) == default()
    end

    test "doesn't outlive the sharing in a process it starts either" do
      instance = lease!()
      agent = start_unowned!()
      Store.put_shared(instance)

      child = in_process(agent, fn -> elem(Agent.start_link(fn -> nil end), 1) end)

      assert in_process(child, &current/0) == instance

      Store.end_lease(instance)

      assert in_process(child, &current/0) == default()
    end
  end

  describe "current/0, in a process an instance has claimed" do
    setup do
      start_supervised!(Store)

      [agent: start_unowned!(), instance: lease!()]
    end

    test "returns the instance", %{agent: agent, instance: instance} do
      Store.claim(agent, instance)

      assert in_process(agent, &current/0) == instance
    end

    test "takes it over the shared instance", %{agent: agent, instance: instance} do
      other = new("other_db")
      Store.put_shared(other)
      Store.claim(agent, instance)

      assert in_process(agent, &current/0) == instance
    end

    test "returns the instance in a process it starts", %{agent: agent, instance: instance} do
      Store.claim(agent, instance)

      assert in_process(agent, fn -> in_task(&current/0) end) == instance
    end

    test "is free again once the lease has ended", %{agent: agent, instance: instance} do
      Store.claim(agent, instance)
      child = in_process(agent, fn -> elem(Agent.start_link(fn -> nil end), 1) end)

      assert in_process(agent, &current/0) == instance
      assert in_process(child, &current/0) == instance

      Store.end_lease(instance)

      assert in_process(agent, &current/0) == default()
      assert in_process(child, &current/0) == default()

      other = new("other_db")
      Store.claim(agent, other)

      assert in_process(agent, &current/0) == other
      assert in_process(child, &current/0) == other
    end

    # One still running from an ended test, that had not used its database.
    test "returns the instance in a process whose own test has ended", %{instance: instance} do
      {:ok, agent} = Agent.start(fn -> nil end)
      on_exit(fn -> Agent.stop(agent) end)
      Store.end_lease(instance)

      assert in_process(agent, &current/0) == {:raised, @ended_msg}

      other = new("other_db")
      Store.claim(agent, other)

      assert in_process(agent, &current/0) == other
    end
  end

  describe "current!/0" do
    test "returns the default instance when no store runs" do
      put_current(new("my_db"))

      assert current!() == default()
    end

    test "returns the instance of a process of a test" do
      start_supervised!(Store)
      Store.refuse_unowned()
      instance = lease!()

      assert current!() == instance
      assert in_orphan(&current!/0) == instance
    end

    test "returns the instance that has claimed the process" do
      start_supervised!(Store)
      Store.refuse_unowned()
      instance = lease!()
      agent = start_unowned!()
      Store.claim(agent, instance)

      assert in_process(agent, &current!/0) == instance

      Store.end_lease(instance)

      assert in_process(agent, &current!/0) == {:raised, @unowned_msg}
    end

    test "returns the default instance in a process it's put in, and in one of its own" do
      start_supervised!(Store)
      Store.refuse_unowned()
      agent = start_unowned!()
      in_process(agent, fn -> put_current(default()) end)

      assert in_process(agent, &current!/0) == default()
      assert in_process(agent, fn -> in_task(&current!/0) end) == default()
    end

    test "returns the default instance in a process of no test" do
      start_supervised!(Store)

      assert in_unowned(&current!/0) == default()
    end

    test "returns the shared instance in a process of no test" do
      start_supervised!(Store)
      instance = lease!()
      Store.put_shared(instance)

      assert in_unowned(&current!/0) == instance
    end

    test "raises in a process of no test while such processes are refused" do
      start_supervised!(Store)
      lease!()
      Store.refuse_unowned()

      assert in_unowned(&current!/0) == {:raised, @unowned_msg}
    end

    test "raises in a process bound to none, and in one it started, while such processes are refused" do
      start_supervised!(Store)
      Store.refuse_unowned()

      result =
        in_unowned(fn ->
          Store.put_bound(self(), Process.group_leader(), nil)

          {run(&current!/0), in_task(fn -> run(&current!/0) end)}
        end)

      assert result == {{:raised, @unbound_msg}, {:raised, @unbound_msg}}
    end

    test "returns the default instance in a process bound to none while such processes aren't refused" do
      start_supervised!(Store)

      result =
        in_unowned(fn ->
          Store.put_bound(self(), Process.group_leader(), nil)

          {current!(), in_task(&current!/0)}
        end)

      assert result == {default(), default()}
    end

    test "returns the shared instance in a process of no test while such processes are refused" do
      start_supervised!(Store)
      instance = lease!()
      Store.refuse_unowned()
      Store.put_shared(instance)

      assert in_unowned(&current!/0) == instance
    end

    test "raises once the lease has ended" do
      start_supervised!(Store)
      instance = lease!()
      Store.end_lease(instance)

      assert_error MisuseError, @ended_msg, fn -> current!() end
    end
  end

  describe "database_opts/1" do
    test "names the database of an instance that has one" do
      assert database_opts(new("my_db")) == [database: "my_db"]
    end

    test "is empty for the default instance" do
      assert database_opts(default()) == []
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
               job_supervisor: Hologram.Job.Supervisor,
               mode: :default,
               owner: nil,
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
  end

  describe "new/1" do
    test "carries the database and an id of its own" do
      first = new("my_db")
      second = new("my_db")

      assert first.database == "my_db"
      assert first.id =~ ~r/\A[0-9a-f]{32}\z/
      assert first.id != second.id
    end

    test "has its own database and no owner" do
      assert %Instance{mode: :own, owner: nil} = new("my_db")
    end

    test "names its processes in the store's registry, by its id and their role" do
      instance = new("my_db")

      for role <- [
            :dispatcher,
            :gate,
            :job_notifications,
            :job_supervisor,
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

  describe "new_sandbox/3" do
    test "carries the database, the pool, the owner and an id of its own" do
      first = new_sandbox("my_db", :my_pool, self())
      second = new_sandbox("my_db", :my_pool, self())

      assert %Instance{database: "my_db", mode: :sandbox, pool: :my_pool} = first
      assert first.owner == self()
      assert first.id =~ ~r/\A[0-9a-f]{32}\z/
      assert first.id != second.id
    end

    test "has no run lock" do
      assert new_sandbox("my_db", :my_pool, self()).run_lock == nil
    end

    test "has nobody under its other names" do
      start_supervised!(Store)
      instance = new_sandbox("my_db", :my_pool, self())

      assert GenServer.whereis(instance.dispatcher) == nil
      assert GenServer.whereis(instance.worker) == nil
    end
  end

  describe "peek/0" do
    setup do
      start_supervised!(Store)

      :ok
    end

    test "returns the instance of the process" do
      instance = lease!()

      assert peek() == instance
    end

    test "returns an instance whose lease has ended" do
      instance = lease!()
      Store.end_lease(instance)

      assert peek() == instance
    end

    test "returns the shared instance in a process of no test" do
      shared = new("my_db")
      Store.put_shared(shared)

      assert in_unowned(&peek/0) == shared
    end

    test "returns nil in a process of no test while no instance is shared" do
      assert in_unowned(&peek/0) == nil
    end
  end

  describe "put_current/1" do
    test "puts the instance in the calling process" do
      start_supervised!(Store)
      instance = new("my_db")

      assert put_current(instance) == :ok
      assert current() == instance
    end

    test "takes the place of the instance leased to the process" do
      start_supervised!(Store)
      lease!()
      instance = new("other_db")
      put_current(instance)

      assert current() == instance
    end
  end

  describe "delete_current/0" do
    test "takes the instance out of the process" do
      start_supervised!(Store)
      put_current(new("my_db"))

      assert delete_current() == :ok
      assert current() == default()
    end
  end

  describe "lookup/1" do
    setup do
      start_supervised!(Store)

      :ok
    end

    test "returns the instance leased to the process and doesn't put it in it" do
      instance = lease!()

      assert lookup() == {:lease, instance}

      other = new("my_db")
      Store.claim(self(), other)

      assert lookup() == {:passing, other}
    end

    test "returns the instance put in the process" do
      instance = new("my_db")
      put_current(instance)

      assert lookup() == {:lease, instance}
    end

    test "returns the instance whose relay is the group leader" do
      instance = lease!()

      assert in_orphan(&lookup/0) == {:lease, instance}
    end

    test "returns the instance once its lease has ended" do
      instance = lease!()
      Store.end_lease(instance)

      assert lookup() == {:lease, instance}
    end

    test "returns the instance that has claimed the process" do
      instance = new("my_db")
      agent = start_unowned!()
      Store.claim(agent, instance)

      assert in_process(agent, &lookup/0) == {:passing, instance}
    end

    test "returns the default instance put in the process" do
      put_current(default())

      assert lookup() == {:passing, default()}
    end

    test "returns the instance the starter is bound to, also once the starter has ended" do
      instance = new("my_db")
      owner = spawn(fn -> :ok end)
      Store.put_owner(owner, instance)
      starter = start_unowned!()
      Store.put_bound(starter, Process.group_leader(), instance)

      assert in_unowned(fn ->
               Process.put(:"$callers", [starter])
               lookup()
             end) == {:lease, instance}

      Agent.stop(starter)

      assert in_unowned(fn ->
               Process.put(:"$callers", [starter])
               lookup()
             end) == {:lease, instance}
    end

    test "returns :none in a process bound to none, and in one it started" do
      result =
        in_unowned(fn ->
          Store.put_bound(self(), Process.group_leader(), nil)

          task = Task.async(&lookup/0)

          {lookup(), Task.await(task)}
        end)

      assert result == {:none, :none}
    end

    test "returns nil in a process of no test, also while an instance is shared" do
      shared = new("my_db")
      Store.put_shared(shared)

      assert in_unowned(&lookup/0) == nil
    end

    test "returns nil for another process of no test, also when the calling one is a test's" do
      agent = start_unowned!()
      lease!()

      assert lookup(agent) == nil
    end

    test "returns the instance put in another process" do
      instance = new("my_db")
      agent = start_unowned!()
      in_process(agent, fn -> put_current(instance) end)

      assert lookup(agent) == {:lease, instance}
    end

    test "returns the instance of the starter of another process" do
      instance = lease!()
      agent = start_supervised!({Agent, fn -> nil end})

      assert lookup(agent) == {:lease, instance}
    end

    test "returns the instance whose relay is the group leader of another process" do
      instance = new("my_db")
      relay = Store.start_relay(instance)
      agent = start_unowned!()
      Process.group_leader(agent, relay)

      assert lookup(agent) == {:lease, instance}
    end

    test "takes the relay of another process over what its starter is bound to" do
      starter_instance = new("my_db")
      owner = spawn(fn -> :ok end)
      Store.put_owner(owner, starter_instance)
      starter = start_unowned!()
      Store.put_bound(starter, Process.group_leader(), starter_instance)

      instance = new("other_db")
      relay = Store.start_relay(instance)
      agent = start_unowned!()
      Process.group_leader(agent, relay)
      in_process(agent, fn -> Process.put(:"$callers", [starter]) end)

      assert lookup(agent) == {:lease, instance}
    end

    test "returns nil for a process that has ended and is of no test" do
      agent = start_unowned!()
      Agent.stop(agent)

      assert lookup(agent) == nil
    end
  end

  describe "refused?/0" do
    test "is false when no store runs" do
      refute refused?()
    end

    test "is false in a process of no test while such processes aren't refused" do
      start_supervised!(Store)

      refute in_unowned(&refused?/0)
    end

    test "is true in a process of no test while such processes are refused" do
      start_supervised!(Store)
      Store.refuse_unowned()

      assert in_unowned(&refused?/0)
    end

    test "is false in a process of no test while an instance is shared" do
      start_supervised!(Store)
      Store.refuse_unowned()
      shared = new("my_db")
      Store.put_shared(shared)

      refute in_unowned(&refused?/0)
    end

    test "is true in a process bound to none, also while an instance is shared" do
      start_supervised!(Store)
      Store.refuse_unowned()
      shared = new("my_db")
      Store.put_shared(shared)

      result =
        in_unowned(fn ->
          Store.put_bound(self(), Process.group_leader(), nil)
          assert_raise MisuseError, ~r/belongs to no test/, &current!/0

          refused?()
        end)

      assert result
    end

    test "is false in a process of a test, also once its lease has ended" do
      start_supervised!(Store)
      Store.refuse_unowned()
      instance = lease!()

      refute refused?()

      Store.end_lease(instance)

      refute refused?()
    end
  end

  describe "sandbox?/0" do
    test "is false when no store runs" do
      refute sandbox?()
    end

    test "is false in a process of no test" do
      start_supervised!(Store)

      refute in_unowned(&sandbox?/0)
    end

    test "is false for an instance that is a unit" do
      start_supervised!(Store)
      lease!()

      refute sandbox?()
    end

    test "is true for a sandbox, also once its lease has ended" do
      start_supervised!(Store)
      sandbox = new_sandbox("my_db", :my_pool, self())
      Store.put_owner(self(), sandbox)

      assert sandbox?()

      Store.end_lease(sandbox)

      assert sandbox?()
    end

    test "is true for a shared sandbox" do
      start_supervised!(Store)
      sandbox = new_sandbox("my_db", :my_pool, self())
      Store.put_shared(sandbox)

      assert in_unowned(&sandbox?/0)
    end
  end
end
