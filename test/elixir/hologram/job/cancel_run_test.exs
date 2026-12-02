defmodule Hologram.Job.CancelRunTest do
  # A job running on one node, cancelled on another. Two whole units on one database stand for the two
  # nodes: each worker listens, reads and holds its run locks through connections of its own. An
  # announcement is delivered only once its transaction commits, so this lives in the scratch tier.
  #
  # async: false - the store is one for the whole VM, and the tier's modules run one at a time.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Job.Runner, only: [cancel_channel: 0, lock_name: 2]

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.Listener
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Job
  alias Hologram.Job.RunLock
  alias Hologram.Test.Fixtures.Job.Module3

  # Past the 5 seconds between two polls, so a stop by the poll passes too. That cancels are announced
  # is tested apart.
  @timeout_ms 15_000

  setup %{scratch: scratch} do
    route(scratch, fn -> SchemaReconciler.reconcile(DB.reconciliation_context()) end)

    :ok
  end

  defp create_job(outcome), do: Job.create!(Module3, [outcome: outcome], trust: true)

  defp run_pids(instance), do: Task.Supervisor.children(instance.runs)

  defp start_unit!(database) do
    instance = Instance.new(database)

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

  describe "a job running on one node" do
    setup %{scratch_opts: scratch_opts} do
      start_supervised!(Store)

      [nodes: for(_node <- 1..2, do: start_unit!(scratch_opts[:database]))]
    end

    test "is stopped by a cancel on another, and isn't run again", context do
      %{nodes: [first, second] = nodes, scratch_opts: scratch_opts} = context

      job = within(first, fn -> create_job(:hang) end)
      read = fn -> within(first, fn -> EntityOperations.get(Module3, job.id) end) end

      wait_until(fn -> read.().status == :running end, @timeout_ms)

      # The other node may have found the job queued too. Once its worker answers, a look that did has
      # started its run, which ends as it finds the job taken, and no later look finds the job.
      for node <- nodes do
        node.worker
        |> GenServer.whereis()
        |> :sys.get_state()
      end

      wait_until(fn -> length(Enum.flat_map(nodes, &run_pids/1)) == 1 end)

      {running, other} = if run_pids(first) == [], do: {second, first}, else: {first, second}
      [run_pid] = run_pids(running)
      monitor_ref = Process.monitor(run_pid)

      assert within(other, fn -> Job.cancel(job) end) == :ok

      assert_receive {:DOWN, ^monitor_ref, :process, ^run_pid, :killed}, @timeout_ms

      run_lock = start_supervised!(Supervisor.child_spec({RunLock, scratch_opts}, id: make_ref()))
      RunLock.await_connected(run_lock)
      wait_until(fn -> RunLock.acquire(run_lock, lock_name(Module3, job.id)) end)
      RunLock.release(run_lock, lock_name(Module3, job.id))

      # A job created after it runs, so the queue was looked at with the cancelled one's lock free.
      next_job = within(first, fn -> create_job(:ok) end)

      wait_until(fn ->
        within(first, fn -> EntityOperations.get(Module3, next_job.id).status end) == :done
      end)

      assert %{attempt: 1, error: nil, status: :cancelled} = read.()
    end
  end

  describe "the announcement of a cancel" do
    setup %{scratch_opts: scratch_opts} do
      listener = start_supervised!({Listener, Keyword.put(scratch_opts, :sync_connect, true)})
      channel = cancel_channel()

      wait_until(fn -> match?({:ok, _ref}, Listener.listen(listener, channel)) end)

      [channel: channel]
    end

    defp running_job do
      job = create_job(:ok)
      :ok = EntityOperations.update(Module3, job.id, %{attempt: 1, status: :running})

      job
    end

    test "names the run of a running job", %{channel: channel, scratch: scratch} do
      job = route(scratch, &running_job/0)
      name = lock_name(Module3, job.id)

      assert route(scratch, fn -> Job.cancel(job) end) == :ok

      assert_receive {:notification, _listener, _ref, ^channel, ^name}, @timeout_ms
    end

    # Announcements arrive in the order they were committed, so once the last job's is here the ones
    # before it would be too.
    test "isn't made for a job that isn't running, or when the cancel rolls back", context do
      %{channel: channel, scratch: scratch} = context

      last_name =
        route(scratch, fn ->
          queued = create_job(:ok)
          :ok = Job.cancel(queued)

          rolled_back = running_job()

          {:error, :undone} =
            Connection.transaction(fn ->
              :ok = Job.cancel(rolled_back)
              Connection.rollback(:undone)
            end)

          cancelled_twice = running_job()
          :ok = EntityOperations.update(Module3, cancelled_twice.id, %{status: :cancelled})
          :ok = Job.cancel(cancelled_twice)

          last = running_job()
          :ok = Job.cancel(last)

          lock_name(Module3, last.id)
        end)

      assert_receive {:notification, _listener, _ref, ^channel, payload}, @timeout_ms
      assert payload == last_name
    end
  end
end
