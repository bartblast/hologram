defmodule Hologram.DB.Instance.SupervisorTest do
  # Two units on two databases, with committed rows, so this lives in the scratch tier.
  #
  # async: false - the store is one for the whole VM, and the tier's modules run one at a time.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.DB.Instance.Supervisor

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.Listener
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.DB.Protocol
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Job
  alias Hologram.MisuseError
  alias Hologram.Sync
  alias Hologram.Sync.FinalSeq
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Job.Module1
  alias Hologram.Test.Fixtures.Job.Module3

  @other_run "0123456789abcdef0123456789abcdef/1765500000000000"

  @timeout_ms 5_000

  # Every name a unit registers a process under. An instance has no sync pool.
  @roles [
    :dispatcher,
    :gate,
    :job_notifications,
    :job_supervisor,
    :pool,
    :read_edge,
    :run_lock,
    :runs,
    :sessions,
    :sync_notifications,
    :sync_supervisor,
    :worker
  ]

  describe "init/1" do
    test "starts a pool on the instance's database, then its sync, then its jobs" do
      start_supervised!(Store)
      instance = Instance.new("my_db")

      assert {:ok, {%{strategy: :rest_for_one}, [pool, sync, job]}} = init(instance)

      assert %{
               start:
                 {DBConnection.ConnectionPool, :start_link,
                  [{Protocol, %DBConnection.SensitiveData{data: pool_opts}}]}
             } = pool

      assert pool_opts[:after_connect] == {DB, :apply_session_settings, [instance]}
      assert pool_opts[:database] == "my_db"
      assert pool_opts[:name] == instance.pool
      assert pool_opts[:pool_size] == 4

      assert sync.start == {Sync.Supervisor, :start_link, [[instance: instance]]}
      assert job.start == {Job.Supervisor, :start_link, [[instance: instance]]}
    end

    test "makes the instance's doubt counter, and keeps it and its count when run again" do
      start_supervised!(Store)
      instance = Instance.new("my_db")

      init(instance)
      counter = Store.doubts(instance.id)
      FinalSeq.doubt(instance, nil)

      init(instance)

      assert Store.doubts(instance.id) == counter
      assert :atomics.get(counter, 1) == 1
    end
  end

  describe "pool_size/0" do
    test "returns the size of a unit's pool" do
      assert pool_size() == 4
    end
  end

  describe "a unit of an instance with a relay" do
    test "has the processes of its sync and its jobs print through it", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      start_supervised!(Store)
      instance = Instance.new(scratch_opts[:database])
      relay = Store.start_relay(instance)

      start_unit!(scratch, instance)

      for role <- [:dispatcher, :sync_notifications, :worker, :job_notifications, :runs] do
        pid =
          instance
          |> Map.fetch!(role)
          |> GenServer.whereis()

        assert Process.info(pid, :group_leader) == {:group_leader, relay}
      end
    end
  end

  # A unit of an instance with no id, which is what makes one the default, on a database of the test's
  # own.
  describe "a default unit, while processes of no test are refused" do
    setup %{scratch: scratch, scratch_opts: scratch_opts} do
      start_supervised!(Store)
      Store.refuse_unowned()

      put_app_env(:sync, pool_size: 1)

      on_exit(fn -> :persistent_term.erase({FinalSeq, :published}) end)

      instance = %{Instance.new(scratch_opts[:database]) | id: nil}

      [unit: start_unit!(scratch, instance)]
    end

    test "reads the log, and publishes its place", %{unit: unit} do
      await_listening(unit)
      write(unit, "x")

      wait_until(fn -> within(unit, &FinalSeq.published/0) > 0 end)
    end

    test "runs jobs", %{unit: unit} do
      job = within(unit, fn -> Job.create!(Module3, [outcome: :create_row], trust: true) end)

      wait_until(fn ->
        within(unit, fn -> EntityOperations.get(Module3, job.id).status end) == :done
      end)

      assert within(unit, &created_by_job/0) == 1
    end

    test "refuses a process that belongs to no test" do
      assert_raise MisuseError, ~r/belongs to no test/, fn -> Connection.query("SELECT 1", []) end
    end
  end

  describe "init/1, while the store runs" do
    test "has the process print through the instance's relay" do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      relay = Store.start_relay(instance)

      init(instance)

      assert Process.group_leader() == relay
    end

    test "leaves the process's group leader when the instance has no relay" do
      start_supervised!(Store)
      group_leader = Process.group_leader()

      init(Instance.new("my_db"))

      assert Process.group_leader() == group_leader
    end
  end

  describe "start_link/1" do
    setup %{scratch: scratch, scratch_opts: scratch_opts} do
      start_supervised!(Store)

      other = start_scratch_database!()

      [
        first: start_unit!(scratch, Instance.new(scratch_opts[:database])),
        second: start_unit!(other.scratch, Instance.new(other.scratch_opts[:database]))
      ]
    end

    test "starts every process of the unit under the instance's names", context do
      first = pids(context.first)
      second = pids(context.second)

      assert Enum.all?(first ++ second, &is_pid/1)
      assert Enum.uniq(first ++ second) == first ++ second
    end

    test "has every process of the unit use the instance's database", context do
      for instance <- [context.first, context.second] do
        assert within(instance, fn -> current_database() end) == instance.database

        # A pool of 4, the two listeners and the run lock connection, beside the test's own scratch
        # connection.
        wait_until(fn -> within(instance, &session_count/0) == 8 end)
      end
    end

    test "has a write wake the dispatcher and the worker of its own unit only", context do
      [first_dispatcher, first_worker] = await_listening(context.first)
      [second_dispatcher, second_worker] = await_listening(context.second)

      for pid <- [first_dispatcher, first_worker, second_dispatcher, second_worker] do
        :erlang.trace(pid, true, [:receive])
      end

      write(context.first, "x")

      assert_notified(first_dispatcher, context.first.sync_notifications)
      assert_notified(first_worker, context.first.job_notifications)

      # Every listener hears a write at once, so one that is heard in the wrong unit shows up well
      # within this.
      refute_receive {:trace, ^second_dispatcher, :receive,
                      {:notification, _listener, _ref, _channel, _payload}},
                     500

      refute_received {:trace, ^second_worker, :receive,
                       {:notification, _listener, _ref, _channel, _payload}}

      write(context.second, "y")

      assert_notified(second_dispatcher, context.second.sync_notifications)
      assert_notified(second_worker, context.second.job_notifications)
    end

    test "has a job run in its own unit", context do
      job =
        within(context.first, fn -> Job.create!(Module3, [outcome: :create_row], trust: true) end)

      wait_until(fn ->
        within(context.first, fn -> EntityOperations.get(Module3, job.id).status end) == :done
      end)

      assert within(context.first, &created_by_job/0) == 1
      assert within(context.second, &created_by_job/0) == 0
    end

    test "leaves another unit going when one stops", context do
      second_pids = pids(context.second)

      stop_supervised!(context.first.id)

      first_pids = pids(context.first)

      assert Enum.all?(first_pids, &is_nil/1)
      assert pids(context.second) == second_pids

      job = within(context.second, fn -> Job.create!(Module1) end)

      wait_until(fn ->
        within(context.second, fn -> EntityOperations.get(Module1, job.id).status end) == :done
      end)
    end
  end

  # A pool connection of the unit reads the server run as it opens, against the run the published
  # limit was checked in.
  describe "start_link/1, as a connection of the unit's pool opens" do
    setup %{scratch: scratch, scratch_opts: scratch_opts} do
      start_supervised!(Store)

      instance = start_unit!(scratch, Instance.new(scratch_opts[:database]))
      row = write(instance, "x")

      # Every connection of the pool finished opening, its read of the server's run included, and the
      # dispatcher's round checked the limit. The ready count dips while a connection is checked out,
      # so it's polled until all of them are ready at once.
      wait_until(fn -> ready_connection_count(instance) == pool_size() end, 10_000)
      wait_until(fn -> read_seq(instance, row) end)

      dispatcher = GenServer.whereis(instance.dispatcher)
      :erlang.trace(dispatcher, true, [:receive])

      [dispatcher: dispatcher, instance: instance, row: row, seq: read_seq(instance, row)]
    end

    test "doubts a limit checked in another run, and wakes the dispatcher", context do
      %{dispatcher: dispatcher, instance: instance, row: row, seq: seq} = context

      # As if the limit had been checked before the server restarted.
      within(instance, fn ->
        {_ref, sync_tokens_digest, _run} = Store.final_seq(instance.id)
        :ok = FinalSeq.publish(FinalSeq.published(), sync_tokens_digest, @other_run)
        :ok = FinalSeq.vouch(@other_run, FinalSeq.doubts())
      end)

      assert read_seq(instance, row) == seq

      open_pool_connection(context.scratch_opts, instance)

      assert read_seq(instance, row) == nil
      assert_receive {:trace, ^dispatcher, :receive, :wake}, @timeout_ms

      # The dispatcher's next counted round publishes the limit under the server's run, and vouches
      # for it.
      write(instance, "y")

      wait_until(fn -> read_seq(instance, row) == seq end)
    end

    test "leaves a limit checked in the server's run as it is", context do
      %{dispatcher: dispatcher, instance: instance, row: row, seq: seq} = context

      doubts = within(instance, &FinalSeq.doubts/0)

      open_pool_connection(context.scratch_opts, instance)

      assert within(instance, &FinalSeq.doubts/0) == doubts
      assert read_seq(instance, row) == seq
      refute_receive {:trace, ^dispatcher, :receive, :wake}, 500
    end
  end

  defp assert_notified(pid, listener_name) do
    listener = GenServer.whereis(listener_name)

    assert_receive {:trace, ^pid, :receive, {:notification, ^listener, _ref, _channel, _payload}},
                   @timeout_ms
  end

  # Returns the unit's dispatcher and worker. Each has registered its channel once it answers, and its
  # session listens on it once a listen of the test's own is answered :ok.
  defp await_listening(instance) do
    for {role, notifications} <- [
          {instance.dispatcher, instance.sync_notifications},
          {instance.worker, instance.job_notifications}
        ] do
      pid = GenServer.whereis(role)
      :sys.get_state(pid)

      wait_until(fn ->
        match?({:ok, _ref}, Listener.listen(notifications, Oplog.channel()))
      end)

      pid
    end
  end

  defp created_by_job do
    %{rows: [[count]]} =
      Connection.query!(
        ~s|SELECT count(*) FROM "hologram_data"."#{Mapper.table_name(Module2)}" WHERE "c" = 'by job'|,
        []
      )

    count
  end

  defp current_database do
    %{rows: [[database]]} = Connection.query!("SELECT current_database()", [])

    database
  end

  # Opens a connection as the unit's pool does, and returns once it's ready, its after_connect done.
  defp open_pool_connection(scratch_opts, instance) do
    opts =
      Keyword.merge(scratch_opts,
        after_connect: {DB, :apply_session_settings, [instance]},
        pool_size: 1
      )

    connection = start_supervised!({Postgrex, opts}, id: :pool_connection)

    Postgrex.query!(connection, "SELECT 1", [])
  end

  # The connections of the unit's pool that are ready, their after_connect done, and not checked out.
  defp ready_connection_count(instance) do
    [%{ready_conn_count: count}] = DBConnection.get_connection_metrics(instance.pool)

    count
  end

  defp read_seq(instance, row) do
    within(instance, fn -> DB.read(Module2, row.id).server_created_seq end)
  end

  defp pids(instance) do
    Enum.map(@roles, fn role ->
      instance
      |> Map.fetch!(role)
      |> GenServer.whereis()
    end)
  end

  defp session_count do
    %{rows: [[count]]} =
      Connection.query!(
        "SELECT count(*) FROM pg_catalog.pg_stat_activity WHERE datname = current_database()",
        []
      )

    count
  end

  defp start_unit!(scratch, instance) do
    route(scratch, fn -> SchemaReconciler.reconcile(DB.reconciliation_context()) end)

    start_supervised!(
      Supervisor.child_spec({Instance.Supervisor, instance: instance}, id: instance.id)
    )

    instance
  end

  # In a process of its own, so each call starts with no instance put.
  defp within(instance, fun) do
    task =
      Task.async(fn ->
        Instance.put_current(instance)

        fun.()
      end)

    Task.await(task)
  end

  defp write(instance, value) do
    within(instance, fn ->
      %{c: value}
      |> Module2.new()
      |> DB.create!()
    end)
  end
end
