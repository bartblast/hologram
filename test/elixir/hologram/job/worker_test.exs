defmodule Hologram.Job.WorkerTest do
  use Hologram.Test.BasicCase, async: true

  import ExUnit.CaptureLog
  import Hologram.Job.Worker

  alias Hologram.DatabaseError
  alias Hologram.DB.Instance
  alias Hologram.Job.Runner
  alias Hologram.Job.Worker
  alias Hologram.Test.Fixtures.Job.Module1
  alias Hologram.Test.Fixtures.Job.Module2
  alias Hologram.Test.Fixtures.Job.Module3

  @poll_interval_ms 20

  @timeout_ms 2_000

  # Stands in for a Hologram.DB.Listener connection, which answers listen/2 with a reference and
  # would otherwise need a connection of its own.
  defmodule NotificationsStub do
    @moduledoc false

    use GenServer

    @spec start_link(keyword) :: GenServer.on_start()
    def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

    @impl GenServer
    def init(opts), do: {:ok, opts[:reply_to]}

    @impl GenServer
    def handle_call({{:listen, channel}, _caller}, _from, reply_to) do
      send(reply_to, {:listening, channel})

      {:reply, {:ok, make_ref()}, reply_to}
    end
  end

  # The queues the stubs below read and run from, a list of job ids per job type, oldest first.
  defp start_queues(queues) do
    {:ok, agent} = Agent.start_link(fn -> queues end)

    agent
  end

  defp add_jobs(queues, job_type, ids) do
    Agent.update(queues, fn queues -> Map.update(queues, job_type, ids, &(&1 ++ ids)) end)
  end

  # Answers the oldest ids of the type not in the skip set, the way Runner.queued/3 does, and
  # reports each ask to the test.
  defp queued_stub(test_pid, queues) do
    fn job_type, skip_ids, count ->
      send(test_pid, {:asked, job_type, skip_ids})

      queues
      |> Agent.get(&Map.get(&1, job_type, []))
      |> Enum.reject(&MapSet.member?(skip_ids, &1))
      |> Enum.take(count)
      |> Enum.map(&%{id: &1})
    end
  end

  defp take_off(queues, job_type, id) do
    Agent.update(queues, fn queues -> Map.update!(queues, job_type, &List.delete(&1, id)) end)
  end

  # Runs a job by taking it off its queue, the way a claim moves its row out of queued, and reports
  # it to the test. What it answers comes from the given function, :done unless it says otherwise,
  # and a job it answers :locked for stays queued.
  defp run_stub(test_pid, queues, answer \\ fn _id -> :done end) do
    fn job_type, id ->
      send(test_pid, {:ran, job_type, id})

      case answer.(id) do
        :locked ->
          :locked

        result ->
          take_off(queues, job_type, id)
          result
      end
    end
  end

  # A run that reports it started, then waits for the test to let it finish.
  defp blocking_run_stub(test_pid, queues) do
    fn job_type, id ->
      take_off(queues, job_type, id)
      send(test_pid, {:running, job_type, id, self()})

      receive do
        :finish -> :done
      end
    end
  end

  defp crashing_run_stub(test_pid, end_run) do
    fn job_type, id ->
      send(test_pid, {:ran, job_type, id})

      end_run.()
    end
  end

  defp release_stub(test_pid) do
    fn _job_type, id ->
      send(test_pid, {:released, id})

      :ok
    end
  end

  defp sweep_stub(test_pid) do
    fn job_types, skip_ids ->
      send(test_pid, {:swept, job_types, skip_ids})

      :ok
    end
  end

  defp time_out_stub(test_pid) do
    fn job_type, id, timeout ->
      send(test_pid, {:timed_out, job_type, id, timeout})

      :ok
    end
  end

  # The look a worker makes as it starts asks each type once, in the order of Runner.job_types/0. On
  # queues the test fills only after it, a job the test adds is run by a look the test asks for, and
  # the asks left in the mailbox are the ones made after it.
  defp await_first_look do
    last_job_type = List.last(Runner.job_types())
    assert_receive {:asked, ^last_job_type, _skip_ids}, @timeout_ms

    flush_asks()
  end

  # Drops the asks the looks so far made, so that a test can tell the asks of the next look.
  defp flush_asks do
    receive do
      {:asked, _job_type, _skip_ids} -> flush_asks()
    after
      0 -> :ok
    end
  end

  # The ids of the jobs run, in the order they ran.
  defp ran(count) do
    for _run <- 1..count do
      assert_receive {:ran, job_type, id}, @timeout_ms

      {job_type, id}
    end
  end

  defp start_runs do
    start_supervised!(Supervisor.child_spec(Task.Supervisor, id: make_ref()))
  end

  defp start_worker!(opts) do
    opts =
      opts
      |> Keyword.put_new(:cancelled, fn _job_type, _ids -> MapSet.new() end)
      |> Keyword.put_new(:max_concurrency, fn _job_type -> 10 end)
      |> Keyword.put_new(:queued, fn _job_type, _skip_ids, _count -> [] end)
      |> Keyword.put_new(:release, fn _job_type, _id -> :ok end)
      |> Keyword.put_new(:run, fn _job_type, _id -> :done end)
      |> Keyword.put_new(:sweep, fn _job_types, _skip_ids -> :ok end)
      |> Keyword.put_new(:time_out, fn _job_type, _id, _timeout -> :ok end)
      |> Keyword.put_new(:poll_interval_ms, :timer.minutes(1))
      |> Keyword.put_new_lazy(:runs, &start_runs/0)

    start_supervised!({Worker, opts})
  end

  defp start_worker_on!(queues, opts \\ []) do
    test_pid = self()

    opts
    |> Keyword.put_new(:queued, queued_stub(test_pid, queues))
    |> Keyword.put_new(:run, run_stub(test_pid, queues))
    |> start_worker!()
  end

  describe "start_link/1" do
    test "listens for writes on the oplog channel" do
      notifications = start_supervised!({NotificationsStub, reply_to: self()})

      start_worker!(notifications: notifications)

      assert_receive {:listening, "hologram_oplog"}, @timeout_ms
    end

    test "listens for cancels on a channel of their own" do
      notifications = start_supervised!({NotificationsStub, reply_to: self()})

      start_worker!(notifications: notifications)

      assert_receive {:listening, "hologram_job_cancel"}, @timeout_ms
    end

    test "listens for nothing when given no notifications process" do
      start_worker!([])

      refute_receive {:listening, _channel}, 100
    end

    # The jobs queued while no worker ran wait for nothing.
    test "runs the queued jobs as it starts" do
      start_worker_on!(start_queues(%{Module1 => ["a"]}))

      assert_receive {:ran, Module1, "a"}, @timeout_ms
    end

    # The runs a predecessor left are failed at once, not at the first poll.
    test "sweeps every job type as it starts" do
      start_worker!(sweep: sweep_stub(self()))

      for job_type <- Runner.job_types() do
        assert_receive {:swept, [^job_type], skip_ids}, @timeout_ms
        assert skip_ids == MapSet.new()
      end
    end

    # A run its predecessor left would go on with its lock given up under it.
    test "kills the runs its predecessor left as it starts" do
      runs = start_runs()
      # Started the way the worker starts its runs.
      {:ok, left} =
        Task.Supervisor.start_child(runs, fn -> Process.sleep(:infinity) end,
          shutdown: :brutal_kill
        )

      monitor_ref = Process.monitor(left)

      start_worker!(runs: runs)

      assert_receive {:DOWN, ^monitor_ref, :process, ^left, :killed}, @timeout_ms
    end

    # Each worker restarting would otherwise crash at once on a sweep that keeps failing, past the
    # supervisor's limit - the poll's sweep tries again at its own pace.
    test "stays up, and logs nothing, when the sweep as it starts raises" do
      {:ok, refusing} = Agent.start_link(fn -> true end)

      sweep = fn _job_types, _skip_ids ->
        if Agent.get_and_update(refusing, &{&1, false}), do: raise("refused"), else: :ok
      end

      log =
        capture_log(fn ->
          worker = start_worker_on!(start_queues(%{Module1 => ["a"]}), sweep: sweep)

          # A sweep failing for a reason of its own doesn't hold up the look.
          assert_receive {:ran, Module1, "a"}, @timeout_ms
          assert Process.alive?(worker)
        end)

      # Only an earlier go at what the first poll does and logs. Asserted on the worker's own lines,
      # since the capture holds every process's, the other async tests' included.
      refute log =~ "the job worker"
    end

    test "stays up, and logs nothing, when the look as it starts raises" do
      queues = start_queues(%{Module1 => ["a"]})
      {:ok, refusing} = Agent.start_link(fn -> true end)
      stub = queued_stub(self(), queues)

      queued = fn job_type, skip_ids, count ->
        if Agent.get_and_update(refusing, &{&1, false}), do: raise("refused")

        stub.(job_type, skip_ids, count)
      end

      log =
        capture_log(fn ->
          worker = start_worker_on!(queues, queued: queued)

          refute_receive {:ran, Module1, "a"}, 100

          wake(worker)

          assert_receive {:ran, Module1, "a"}, @timeout_ms
        end)

      # A worker can start before the job tables are there, in a test env, and a log line then
      # would only be noise.
      refute log =~ "the job worker"
    end
  end

  describe "start_link/1, as it starts" do
    test "logs nothing when it can't get a database connection" do
      {:ok, refusing} = Agent.start_link(fn -> true end)

      sweep = fn _job_types, _skip_ids ->
        if Agent.get_and_update(refusing, &{&1, false}) do
          raise DBConnection.ConnectionError, "connection not available"
        end

        :ok
      end

      log =
        capture_log(fn ->
          worker = start_worker!(sweep: sweep)
          :sys.get_state(worker)
        end)

      refute log =~ "the job worker"
    end
  end

  describe "start_link/1, with an instance" do
    # It carries the default instance's names, as a store another module runs meanwhile would have
    # what runs here read through it.
    test "runs the worker and its runs under it" do
      instance = %{Instance.default() | database: "my_db"}
      test_pid = self()
      queues = start_queues(%{Module1 => ["a"]})

      run = fn job_type, id ->
        take_off(queues, job_type, id)
        {:dictionary, dictionary} = Process.info(self(), :dictionary)
        send(test_pid, {:run_dictionary, dictionary})

        :done
      end

      worker = start_worker_on!(queues, instance: instance, run: run)

      assert_receive {:run_dictionary, run_dictionary}, @timeout_ms
      assert Enum.any?(run_dictionary, &match?({_key, ^instance}, &1))

      {:dictionary, worker_dictionary} = Process.info(worker, :dictionary)
      assert Enum.any?(worker_dictionary, &match?({_key, ^instance}, &1))
    end
  end

  describe "init/1" do
    # The default run takes the lock on it, and a job run without a lock connection would look
    # abandoned.
    test "requires a run lock connection when given no run" do
      assert_raise KeyError, ~r/:run_lock/, fn ->
        init(release: fn _job_type, _id -> :ok end, runs: self())
      end
    end

    test "requires a run lock connection when given no release" do
      assert_raise KeyError, ~r/:run_lock/, fn ->
        init(run: fn _job_type, _id -> :done end, runs: self())
      end
    end

    test "requires the supervisor the runs are started under" do
      assert_raise KeyError, ~r/:runs/, fn ->
        init(release: fn _job_type, _id -> :ok end, run: fn _job_type, _id -> :done end)
      end
    end
  end

  describe "handle :wake" do
    test "runs the queued jobs of a type oldest first" do
      queues = start_queues(%{})
      worker = start_worker_on!(queues, max_concurrency: fn _job_type -> 1 end)
      await_first_look()

      add_jobs(queues, Module1, ["a", "b"])
      wake(worker)

      assert ran(2) == [{Module1, "a"}, {Module1, "b"}]
    end

    test "runs up to a type's limit at once, and the next as one ends" do
      queues = start_queues(%{})
      test_pid = self()

      worker =
        start_worker_on!(queues,
          max_concurrency: fn _job_type -> 2 end,
          run: blocking_run_stub(test_pid, queues)
        )

      await_first_look()

      add_jobs(queues, Module1, ["a", "b", "c"])
      wake(worker)

      assert_receive {:running, Module1, "a", first}, @timeout_ms
      assert_receive {:running, Module1, "b", _second}, @timeout_ms
      refute_receive {:running, Module1, "c", _third}, 100

      send(first, :finish)

      assert_receive {:running, Module1, "c", _third}, @timeout_ms
    end

    # Started past start_worker!/1, which gives every type a limit of its own.
    test "runs up to the limit a type's use line sets when given no other" do
      queues = start_queues(%{Module2 => ["a", "b"]})
      test_pid = self()

      start_supervised!(
        {Worker,
         cancelled: fn _job_type, _ids -> MapSet.new() end,
         queued: queued_stub(test_pid, queues),
         release: release_stub(test_pid),
         run: blocking_run_stub(test_pid, queues),
         runs: start_runs(),
         sweep: sweep_stub(test_pid),
         time_out: time_out_stub(test_pid)}
      )

      assert_receive {:running, Module2, "a", first}, @timeout_ms
      refute_receive {:running, Module2, "b", _second}, 100

      send(first, :finish)

      assert_receive {:running, Module2, "b", _second}, @timeout_ms
    end

    test "runs the jobs of one type while another type is at its limit" do
      queues = start_queues(%{})
      test_pid = self()
      blocking = blocking_run_stub(test_pid, queues)
      running = run_stub(test_pid, queues)

      run = fn
        Module1, id -> blocking.(Module1, id)
        job_type, id -> running.(job_type, id)
      end

      worker = start_worker_on!(queues, max_concurrency: fn _job_type -> 1 end, run: run)
      await_first_look()

      add_jobs(queues, Module1, ["a", "b"])
      add_jobs(queues, Module3, ["c"])
      wake(worker)

      assert_receive {:running, Module1, "a", _pid}, @timeout_ms
      assert_receive {:ran, Module3, "c"}, @timeout_ms
      refute_receive {:running, Module1, "b", _pid}, 100
    end

    test "leaves out of a look the jobs it runs" do
      queues = start_queues(%{})
      worker = start_worker_on!(queues, run: blocking_run_stub(self(), queues))
      await_first_look()

      add_jobs(queues, Module1, ["a"])
      wake(worker)
      assert_receive {:running, Module1, "a", _pid}, @timeout_ms

      wake(worker)

      skip_ids = MapSet.new(["a"])

      assert_receive {:asked, Module1, ^skip_ids}, @timeout_ms
    end

    # Not queued any more, the job is never answered again, and leaving it out of the next look
    # would only make the look read further.
    test "runs the next job after one another worker took, leaving out nothing" do
      queues = start_queues(%{})
      answer = fn id -> if id == "a", do: :taken, else: :done end

      worker =
        start_worker_on!(queues,
          max_concurrency: fn _job_type -> 1 end,
          run: run_stub(self(), queues, answer)
        )

      await_first_look()

      add_jobs(queues, Module1, ["a", "b"])
      wake(worker)

      # The wake's ask, then the one after the run that ended.
      assert_receive {:asked, Module1, _skip_ids}, @timeout_ms
      assert_receive {:ran, Module1, "a"}, @timeout_ms
      assert_receive {:asked, Module1, skip_ids}, @timeout_ms
      assert skip_ids == MapSet.new()
      assert_receive {:ran, Module1, "b"}, @timeout_ms
    end

    # Asked for again at once, a job whose lock another session holds would be answered the same
    # way for as long as the lock lasts.
    test "leaves a job whose run lock another session holds until the next wake" do
      queues = start_queues(%{})
      answer = fn id -> if id == "a", do: :locked, else: :done end

      worker =
        start_worker_on!(queues,
          max_concurrency: fn _job_type -> 1 end,
          run: run_stub(self(), queues, answer)
        )

      await_first_look()

      add_jobs(queues, Module1, ["a", "b"])
      wake(worker)

      assert ran(2) == [{Module1, "a"}, {Module1, "b"}]

      skip_ids = MapSet.new(["a"])

      assert_receive {:asked, Module1, ^skip_ids}, @timeout_ms
      refute_receive {:ran, Module1, "a"}, 100

      wake(worker)

      assert_receive {:ran, Module1, "a"}, @timeout_ms
    end

    # A browser picks the id of a row it creates, so a job of another type can hold the same id -
    # and it never failed.
    test "leaves out only the job of the type whose run went down" do
      queues = start_queues(%{})
      test_pid = self()
      crashing = crashing_run_stub(test_pid, fn -> Process.exit(self(), :kill) end)
      running = run_stub(test_pid, queues)

      run = fn
        Module1, id -> crashing.(Module1, id)
        job_type, id -> running.(job_type, id)
      end

      worker = start_worker_on!(queues, release: release_stub(test_pid), run: run)
      await_first_look()

      add_jobs(queues, Module1, ["a"])
      wake(worker)
      assert_receive {:ran, Module1, "a"}, @timeout_ms
      assert_receive {:released, "a"}, @timeout_ms
      :sys.get_state(worker)
      flush_asks()

      # The wake leaves Module1's "a" out until the next poll, and not Module3's.
      add_jobs(queues, Module3, ["a"])
      wake(worker)

      skip_ids = MapSet.new(["a"])

      assert_receive {:asked, Module1, ^skip_ids}, @timeout_ms
      assert_receive {:asked, Module3, module_3_skip_ids}, @timeout_ms
      assert module_3_skip_ids == MapSet.new()
      assert_receive {:ran, Module3, "a"}, @timeout_ms
    end

    test "leaves out only the job of the type whose run lock another session holds" do
      queues = start_queues(%{})
      test_pid = self()
      locking = run_stub(test_pid, queues, fn _id -> :locked end)
      blocking = blocking_run_stub(test_pid, queues)

      run = fn
        Module1, id -> locking.(Module1, id)
        job_type, id -> blocking.(job_type, id)
      end

      worker = start_worker_on!(queues, max_concurrency: fn _job_type -> 1 end, run: run)
      await_first_look()

      # Module3's "b" runs while Module1's "a" is left out. Once "b" ends, the look of Module3 alone
      # that follows finds Module3's "a".
      add_jobs(queues, Module1, ["a"])
      add_jobs(queues, Module3, ["b"])
      wake(worker)
      assert_receive {:ran, Module1, "a"}, @timeout_ms
      assert_receive {:running, Module3, "b", run_pid}, @timeout_ms

      # The look after Module1's :locked answer, which has passed "a" over.
      skip_ids = MapSet.new(["a"])

      assert_receive {:asked, Module1, ^skip_ids}, @timeout_ms

      add_jobs(queues, Module3, ["a"])
      send(run_pid, :finish)

      assert_receive {:running, Module3, "a", _run_pid}, @timeout_ms
    end

    # A hold on the data model refuses the claim, and asking again at once would be refused the
    # same way for as long as the hold stands.
    test "leaves a job whose run finds the data model under a hold until the next wake" do
      queues = start_queues(%{})
      {:ok, held} = Agent.start_link(fn -> true end)
      test_pid = self()

      run = fn job_type, id ->
        send(test_pid, {:ran, job_type, id})

        if Agent.get_and_update(held, &{&1, false}), do: raise(Hologram.StaleDataModelError)

        take_off(queues, job_type, id)
        :done
      end

      worker = start_worker_on!(queues, run: run)
      await_first_look()

      add_jobs(queues, Module1, ["a"])
      wake(worker)

      assert_receive {:ran, Module1, "a"}, @timeout_ms

      # The look after the run's :held answer, which has passed "a" over. A wake before it would find
      # the run still going, and leave "a" out.
      skip_ids = MapSet.new(["a"])

      assert_receive {:asked, Module1, ^skip_ids}, @timeout_ms
      refute_receive {:ran, Module1, "a"}, 100
      assert Process.alive?(worker)

      wake(worker)

      assert_receive {:ran, Module1, "a"}, @timeout_ms
    end

    test "skips a look that finds the data model under a hold" do
      test_pid = self()
      {:ok, held} = Agent.start_link(fn -> false end)

      queued = fn job_type, _skip_ids, _count ->
        send(test_pid, {:asked, job_type})

        if Agent.get_and_update(held, &{&1, false}),
          do: raise(Hologram.StaleDataModelError),
          else: []
      end

      worker = start_worker!(queued: queued)

      for job_type <- Runner.job_types() do
        assert_receive {:asked, ^job_type}, @timeout_ms
      end

      # The start look done before the hold is set, so it can't use up the hold meant for the wake's.
      :sys.get_state(worker)

      # The look finds the hold, and gives up before the other types.
      Agent.update(held, fn _held -> true end)
      wake(worker)

      assert_receive {:asked, Module1}, @timeout_ms
      refute_receive {:asked, Module2}, 100

      wake(worker)

      assert_receive {:asked, Module1}, @timeout_ms
      assert_receive {:asked, Module2}, @timeout_ms
    end

    # A job type whose module is gone - deleted in dev while one of its runs was in flight - raises
    # reading its limit, and crashing on that would kill every other run on the node.
    test "looks at the other types when a type's limit can't be read" do
      queues = start_queues(%{})

      max_concurrency = fn
        Module1 ->
          raise UndefinedFunctionError, module: Module1, function: :__job_options__

        _job_type ->
          10
      end

      log =
        capture_log(fn ->
          worker = start_worker_on!(queues, max_concurrency: max_concurrency)
          await_first_look()

          add_jobs(queues, Module3, ["a"])
          wake(worker)

          assert_receive {:ran, Module3, "a"}, @timeout_ms

          # The look the wake makes, which the start look may have run "a" ahead of.
          :sys.get_state(worker)
        end)

      assert log =~ "UndefinedFunctionError"
    end

    # Crashing would kill every run on the node, through the kill as the next worker starts, for a
    # wait the next wake or poll gets past.
    test "keeps its runs going when a look can't get a database connection" do
      queues = start_queues(%{})
      test_pid = self()
      {:ok, refusing} = Agent.start_link(fn -> false end)
      stub = queued_stub(test_pid, queues)

      queued = fn job_type, skip_ids, count ->
        if Agent.get(refusing, & &1) do
          raise DBConnection.ConnectionError, "connection not available"
        end

        stub.(job_type, skip_ids, count)
      end

      worker =
        start_worker_on!(queues, queued: queued, run: blocking_run_stub(test_pid, queues))

      await_first_look()

      add_jobs(queues, Module1, ["a"])
      wake(worker)
      assert_receive {:running, Module1, "a", run}, @timeout_ms

      run_ref = Process.monitor(run)

      # The first wake's look done before the pool starts refusing, so only the second one's logs.
      :sys.get_state(worker)
      Agent.update(refusing, fn _refusing -> true end)

      log =
        capture_log(fn ->
          wake(worker)

          # The wake's look, which logs the refusal, done before the capture ends.
          :sys.get_state(worker)
        end)

      assert log =~ "the job worker couldn't get a database connection"
      refute_received {:DOWN, ^run_ref, :process, ^run, _reason}
      assert Process.alive?(worker)

      Agent.update(refusing, fn _refusing -> false end)
      send(run, :finish)

      assert_receive {:DOWN, ^run_ref, :process, ^run, :normal}, @timeout_ms
    end

    # What a look raises through the data layer's own functions. Stopped at, like the driver's error, so
    # the types after it aren't looked at, and tried again at the next wake.
    test "tries again after a look the data layer couldn't get a database connection for" do
      queues = start_queues(%{})
      {:ok, refusing} = Agent.start_link(fn -> false end)
      stub = queued_stub(self(), queues)

      queued = fn job_type, skip_ids, count ->
        if job_type == Module1 and Agent.get(refusing, & &1) do
          raise %DatabaseError{code: nil, message: "connection not available"}
        end

        stub.(job_type, skip_ids, count)
      end

      worker = start_worker_on!(queues, queued: queued)
      await_first_look()
      :sys.get_state(worker)

      Agent.update(refusing, fn _refusing -> true end)
      add_jobs(queues, Module3, ["a"])

      log =
        capture_log(fn ->
          wake(worker)
          :sys.get_state(worker)
        end)

      assert log =~
               "the job worker couldn't get a database connection, and tries again by the next " <>
                 "poll: connection not available"

      refute_received {:ran, Module3, "a"}

      Agent.update(refusing, fn _refusing -> false end)
      wake(worker)

      assert_receive {:ran, Module3, "a"}, @timeout_ms
    end

    test "looks at the types after one whose look the server refused" do
      queues = start_queues(%{})
      stub = queued_stub(self(), queues)

      queued = fn
        Module1, _skip_ids, _count ->
          raise %DatabaseError{code: :undefined_table, message: "no such table"}

        job_type, skip_ids, count ->
          stub.(job_type, skip_ids, count)
      end

      log =
        capture_log(fn ->
          worker = start_worker_on!(queues, queued: queued)
          await_first_look()

          add_jobs(queues, Module3, ["a"])
          wake(worker)

          assert_receive {:ran, Module3, "a"}, @timeout_ms
          :sys.get_state(worker)
        end)

      assert log =~ "the job worker failed to look for jobs"
      assert log =~ "no such table"
    end

    # A run the fill started before a later type's look failed is still the worker's to hear from:
    # its answer would otherwise match none of the runs the worker knows of.
    test "keeps the runs a look started when a later type's look fails" do
      queues = start_queues(%{})
      test_pid = self()
      {:ok, refusing} = Agent.start_link(fn -> false end)
      stub = queued_stub(test_pid, queues)

      queued = fn job_type, skip_ids, count ->
        if job_type == Module2 and Agent.get(refusing, & &1) do
          raise DBConnection.ConnectionError, "connection not available"
        end

        stub.(job_type, skip_ids, count)
      end

      worker =
        start_worker_on!(queues, queued: queued, run: blocking_run_stub(test_pid, queues))

      await_first_look()

      add_jobs(queues, Module1, ["a"])
      Agent.update(refusing, fn _refusing -> true end)

      capture_log(fn ->
        wake(worker)
        assert_receive {:running, Module1, "a", run}, @timeout_ms
        assert_receive {:asked, Module1, _skip_ids}, @timeout_ms

        add_jobs(queues, Module1, ["b"])
        send(run, :finish)

        assert_receive {:running, Module1, "b", _run}, @timeout_ms
      end)

      assert Process.alive?(worker)
    end

    # A failure of one type's own, like an error on its table, would otherwise hold up every type
    # after it in module order for as long as it lasts.
    test "looks at the types after one whose look fails for a reason of its own" do
      queues = start_queues(%{})
      stub = queued_stub(self(), queues)

      queued = fn
        Module1, _skip_ids, _count -> raise "no such table"
        job_type, skip_ids, count -> stub.(job_type, skip_ids, count)
      end

      log =
        capture_log(fn ->
          worker = start_worker_on!(queues, queued: queued)
          await_first_look()

          add_jobs(queues, Module3, ["a"])
          wake(worker)

          assert_receive {:ran, Module3, "a"}, @timeout_ms

          # The look the wake makes, which the start look may have run "a" ahead of.
          :sys.get_state(worker)
        end)

      assert log =~ "no such table"
    end

    # Only that type's slot freed.
    test "looks again at the type of a run that ends, and no other" do
      queues = start_queues(%{})
      worker = start_worker_on!(queues, run: blocking_run_stub(self(), queues))
      await_first_look()

      add_jobs(queues, Module1, ["a"])
      wake(worker)
      assert_receive {:running, Module1, "a", run}, @timeout_ms
      assert_receive {:asked, Module3, _skip_ids}, @timeout_ms
      flush_asks()

      send(run, :finish)

      assert_receive {:asked, Module1, _skip_ids}, @timeout_ms
      refute_receive {:asked, Module2, _skip_ids}, 100
    end

    # The wakes that arrive while a look works ask what the look after them answers. A look that
    # blocks as the worker starts holds three wakes up behind it: Module1 is asked twice in all -
    # once by the look as it starts, and once by the look the three wakes get.
    test "answers the wakes that arrived while it worked with one look" do
      test_pid = self()
      {:ok, first?} = Agent.start_link(fn -> true end)

      queued = fn job_type, _skip_ids, _count ->
        send(test_pid, {:asked, job_type, self()})

        if Agent.get_and_update(first?, &{&1, false}) do
          receive do
            :finish -> :ok
          end
        end

        []
      end

      worker = start_worker!(queued: queued)

      assert_receive {:asked, Module1, ^worker}, @timeout_ms

      wake(worker)
      wake(worker)
      wake(worker)
      send(worker, :finish)

      assert_receive {:asked, Module1, ^worker}, @timeout_ms
      refute_receive {:asked, Module1, ^worker}, 100
    end

    test "sweeps nothing" do
      worker = start_worker!(sweep: sweep_stub(self()))

      for job_type <- Runner.job_types() do
        assert_receive {:swept, [^job_type], _skip_ids}, @timeout_ms
      end

      wake(worker)

      refute_receive {:swept, _job_types, _skip_ids}, 100
    end
  end

  describe "handle a run going down" do
    for {label, end_run} <- [
          {"raises", quote(do: fn -> raise "boom" end)},
          {"is killed", quote(do: fn -> Process.exit(self(), :kill) end)}
        ] do
      # A run that went down never answered, so its lock may still be held, its row may be left
      # running, and its claim, tried again at once, would most likely go down the same way.
      test "gives up the lock of a run that #{label}, sweeps its type, and leaves the job until the next poll" do
        queues = start_queues(%{})
        test_pid = self()

        worker =
          start_worker_on!(queues,
            release: release_stub(test_pid),
            run: crashing_run_stub(test_pid, unquote(end_run)),
            sweep: sweep_stub(test_pid)
          )

        for job_type <- Runner.job_types() do
          assert_receive {:swept, [^job_type], _skip_ids}, @timeout_ms
        end

        await_first_look()

        add_jobs(queues, Module1, ["a"])

        capture_log(fn ->
          wake(worker)

          assert_receive {:ran, Module1, "a"}, @timeout_ms
          assert_receive {:released, "a"}, @timeout_ms
        end)

        assert_receive {:swept, [Module1], _skip_ids}, @timeout_ms

        skip_ids = MapSet.new(["a"])

        assert_receive {:asked, Module1, ^skip_ids}, @timeout_ms
        assert Process.alive?(worker)
      end
    end

    # A wake comes with every write, so a claim that goes down each time would otherwise be tried
    # again at the rate the app writes.
    test "leaves the job of a run that went down out of the looks until the next poll" do
      queues = start_queues(%{})
      test_pid = self()

      worker =
        start_worker_on!(queues,
          release: release_stub(test_pid),
          run: crashing_run_stub(test_pid, fn -> Process.exit(self(), :kill) end)
        )

      await_first_look()
      add_jobs(queues, Module1, ["a"])
      wake(worker)
      assert_receive {:ran, Module1, "a"}, @timeout_ms
      assert_receive {:released, "a"}, @timeout_ms

      skip_ids = MapSet.new(["a"])

      # Past the run's DOWN, so the asks left are the ones the wake below makes.
      :sys.get_state(worker)
      flush_asks()

      wake(worker)
      assert_receive {:asked, Module1, ^skip_ids}, @timeout_ms
      refute_receive {:ran, Module1, "a"}, 100

      send(worker, :poll)

      assert_receive {:ran, Module1, "a"}, @timeout_ms
    end

    test "leaves the job of a run that went down on a busy pool out only until the next wake" do
      queues = start_queues(%{})
      test_pid = self()

      refusing =
        crashing_run_stub(test_pid, fn ->
          raise DBConnection.ConnectionError, "connection not available"
        end)

      worker = start_worker_on!(queues, release: release_stub(test_pid), run: refusing)
      await_first_look()
      add_jobs(queues, Module1, ["a"])

      capture_log(fn ->
        wake(worker)
        assert_receive {:ran, Module1, "a"}, @timeout_ms

        # Its DOWN handled, so the wake below comes after it.
        assert_receive {:released, "a"}, @timeout_ms

        wake(worker)
        assert_receive {:ran, Module1, "a"}, @timeout_ms
      end)
    end

    # Only the type's own runs hold locks the sweep would find held: another type's run with the
    # same id is no reason to leave this type's row running.
    test "sweeps the type of a run that went down, leaving out that type's own runs alone" do
      queues = start_queues(%{})
      test_pid = self()
      blocking = blocking_run_stub(test_pid, queues)
      crashing = crashing_run_stub(test_pid, fn -> Process.exit(self(), :kill) end)

      run = fn
        Module1, id -> crashing.(Module1, id)
        job_type, id -> blocking.(job_type, id)
      end

      worker = start_worker_on!(queues, run: run, sweep: sweep_stub(test_pid))

      for job_type <- Runner.job_types() do
        assert_receive {:swept, [^job_type], _skip_ids}, @timeout_ms
      end

      await_first_look()

      add_jobs(queues, Module3, ["x"])
      wake(worker)
      assert_receive {:running, Module3, "x", _run_pid}, @timeout_ms

      add_jobs(queues, Module1, ["x"])

      capture_log(fn ->
        wake(worker)
        assert_receive {:swept, [Module1], skip_ids}, @timeout_ms
        assert skip_ids == MapSet.new()
      end)
    end

    test "frees the run's slot" do
      queues = start_queues(%{})
      test_pid = self()
      crashing = crashing_run_stub(test_pid, fn -> Process.exit(self(), :kill) end)
      running = run_stub(test_pid, queues)

      run = fn
        job_type, "a" -> crashing.(job_type, "a")
        job_type, id -> running.(job_type, id)
      end

      worker = start_worker_on!(queues, max_concurrency: fn _job_type -> 1 end, run: run)
      await_first_look()

      add_jobs(queues, Module1, ["a", "b"])
      wake(worker)

      assert ran(2) == [{Module1, "a"}, {Module1, "b"}]
    end
  end

  describe "handle a run past its time limit" do
    # Long enough never to fire on its own, however slow the machine: each test fires it itself.
    @time_limit_ms :timer.minutes(1)

    defp time_limit(_job_type), do: @time_limit_ms

    # The worker clears a run when it handles the run's reply or DOWN, which the test process can't
    # see. Asking the worker for its state can come before that, so wait until the state shows it.
    defp await_run_cleared(worker) do
      wait_until(fn ->
        state = :sys.get_state(worker)

        state.runs == %{} and state.timers == %{}
      end)

      :sys.get_state(worker)
    end

    defp expire_run(worker, job_type, id) do
      %{runs: runs} = :sys.get_state(worker)

      {ref, _job} = Enum.find(runs, fn {_ref, job} -> job == {job_type, id} end)

      send(worker, {:run_timeout, ref})

      :ok
    end

    test "kills a run once its limit passes" do
      queues = start_queues(%{Module1 => ["a"]})

      start_worker_on!(queues,
        run: blocking_run_stub(self(), queues),
        time_out: time_out_stub(self()),
        timeout: fn _job_type -> 30 end
      )

      assert_receive {:timed_out, Module1, "a", 30}, @timeout_ms
    end

    test "takes the limit a type's use line sets when given no other" do
      queues = start_queues(%{Module2 => ["a"]})

      worker =
        start_worker_on!(queues,
          run: blocking_run_stub(self(), queues),
          time_out: time_out_stub(self())
        )

      assert_receive {:running, Module2, "a", _run_pid}, @timeout_ms

      expire_run(worker, Module2, "a")

      assert_receive {:timed_out, Module2, "a", 5_000}, @timeout_ms
    end

    test "kills the run, gives up its lock and records it" do
      queues = start_queues(%{Module1 => ["a"]})

      test_pid = self()

      # Both report through one envelope, so the order they arrive in is the order they are read in.
      worker =
        start_worker_on!(queues,
          release: fn _job_type, id ->
            send(test_pid, {:event, {:released, id}})

            :ok
          end,
          run: blocking_run_stub(self(), queues),
          time_out: fn job_type, id, timeout ->
            send(test_pid, {:event, {:timed_out, job_type, id, timeout}})

            :ok
          end,
          timeout: &time_limit/1
        )

      assert_receive {:running, Module1, "a", run_pid}, @timeout_ms

      monitor_ref = Process.monitor(run_pid)

      expire_run(worker, Module1, "a")

      assert_receive {:DOWN, ^monitor_ref, :process, ^run_pid, :killed}, @timeout_ms
      assert_receive {:event, first}, @timeout_ms
      assert_receive {:event, second}, @timeout_ms

      assert first == {:released, "a"}
      assert second == {:timed_out, Module1, "a", @time_limit_ms}
    end

    test "kills a run that traps exits" do
      test_pid = self()
      queues = start_queues(%{Module1 => ["a"]})

      run = fn job_type, id ->
        Process.flag(:trap_exit, true)
        take_off(queues, job_type, id)
        send(test_pid, {:running, job_type, id, self()})

        Process.sleep(:infinity)
      end

      worker =
        start_worker_on!(queues,
          run: run,
          time_out: time_out_stub(test_pid),
          timeout: &time_limit/1
        )

      assert_receive {:running, Module1, "a", run_pid}, @timeout_ms

      monitor_ref = Process.monitor(run_pid)

      expire_run(worker, Module1, "a")

      assert_receive {:DOWN, ^monitor_ref, :process, ^run_pid, :killed}, @timeout_ms
      assert_receive {:timed_out, Module1, "a", @time_limit_ms}, @timeout_ms
    end

    test "records it before sweeping its type, which would call it cut short" do
      test_pid = self()
      queues = start_queues(%{})

      worker =
        start_worker_on!(queues,
          run: blocking_run_stub(test_pid, queues),
          sweep: fn _job_types, _skip_ids ->
            send(test_pid, {:event, :swept})

            :ok
          end,
          time_out: fn _job_type, _id, _timeout ->
            send(test_pid, {:event, :timed_out})

            :ok
          end,
          timeout: &time_limit/1
        )

      await_first_look()

      for _job_type <- Runner.job_types(), do: assert_receive({:event, :swept}, @timeout_ms)

      add_jobs(queues, Module1, ["a"])
      wake(worker)

      assert_receive {:running, Module1, "a", _run_pid}, @timeout_ms

      expire_run(worker, Module1, "a")

      assert_receive {:event, first}, @timeout_ms
      assert_receive {:event, second}, @timeout_ms

      assert {first, second} == {:timed_out, :swept}
    end

    test "cancels the limit of a run that ends in time" do
      queues = start_queues(%{Module1 => ["a"]})

      worker =
        start_worker_on!(queues,
          run: blocking_run_stub(self(), queues),
          time_out: time_out_stub(self()),
          timeout: &time_limit/1
        )

      assert_receive {:running, Module1, "a", run_pid}, @timeout_ms

      [{timer, ^run_pid, @time_limit_ms}] = Map.values(:sys.get_state(worker).timers)
      monitor_ref = Process.monitor(run_pid)

      send(run_pid, :finish)

      assert_receive {:DOWN, ^monitor_ref, :process, ^run_pid, _reason}, @timeout_ms

      state = await_run_cleared(worker)

      assert Process.read_timer(timer) == false
      assert state.timers == %{}
      assert state.timed_out == MapSet.new()
      refute_received {:timed_out, _job_type, _id, _timeout}
    end

    test "ignores the timer of a run that has ended" do
      worker = start_worker!(time_out: time_out_stub(self()))

      send(worker, {:run_timeout, make_ref()})

      assert :sys.get_state(worker).timers == %{}
      refute_received {:timed_out, _job_type, _id, _timeout}
    end

    # The timer fires, and the run's reply is already on its way, so the kill finds nothing.
    test "leaves nothing behind for a run whose reply races the kill" do
      queues = start_queues(%{Module1 => ["a"]})

      worker =
        start_worker_on!(queues,
          run: blocking_run_stub(self(), queues),
          time_out: time_out_stub(self()),
          timeout: &time_limit/1
        )

      assert_receive {:running, Module1, "a", run_pid}, @timeout_ms

      [ref] = Map.keys(:sys.get_state(worker).runs)
      monitor_ref = Process.monitor(run_pid)

      :sys.suspend(worker)

      send(worker, {:run_timeout, ref})
      send(run_pid, :finish)

      assert_receive {:DOWN, ^monitor_ref, :process, ^run_pid, _reason}, @timeout_ms

      :sys.resume(worker)

      state = await_run_cleared(worker)

      assert state.runs == %{}
      assert state.timers == %{}
      assert state.timed_out == MapSet.new()
      refute_received {:timed_out, _job_type, _id, _timeout}
    end

    # It went down for a reason of its own, so its row says it was cut short rather than killed.
    test "leaves a run that crashed as its limit passed to the sweep" do
      test_pid = self()
      queues = start_queues(%{Module1 => ["a"]})

      run = fn job_type, id ->
        take_off(queues, job_type, id)
        send(test_pid, {:running, job_type, id, self()})

        receive do
          :crash -> exit(:boom)
        end
      end

      worker =
        start_worker_on!(queues,
          run: run,
          sweep: sweep_stub(test_pid),
          time_out: time_out_stub(test_pid),
          timeout: &time_limit/1
        )

      assert_receive {:running, Module1, "a", run_pid}, @timeout_ms

      [ref] = Map.keys(:sys.get_state(worker).runs)
      monitor_ref = Process.monitor(run_pid)

      for job_type <- Runner.job_types() do
        assert_receive {:swept, [^job_type], _skip_ids}, @timeout_ms
      end

      capture_log(fn ->
        :sys.suspend(worker)

        send(worker, {:run_timeout, ref})
        send(run_pid, :crash)

        assert_receive {:DOWN, ^monitor_ref, :process, ^run_pid, :boom}, @timeout_ms

        :sys.resume(worker)

        assert_receive {:swept, [Module1], _skip_ids}, @timeout_ms
      end)

      assert :sys.get_state(worker).timed_out == MapSet.new()
      refute_received {:timed_out, _job_type, _id, _timeout}
    end

    test "keeps the node's other runs going" do
      queues = start_queues(%{Module1 => ["slow"], Module2 => ["other"]})

      worker =
        start_worker_on!(queues,
          run: blocking_run_stub(self(), queues),
          time_out: time_out_stub(self()),
          timeout: &time_limit/1
        )

      assert_receive {:running, Module1, "slow", _slow_pid}, @timeout_ms
      assert_receive {:running, Module2, "other", other_pid}, @timeout_ms

      expire_run(worker, Module1, "slow")

      assert_receive {:timed_out, Module1, "slow", @time_limit_ms}, @timeout_ms

      assert Process.alive?(other_pid)
    end

    test "frees the run's slot" do
      test_pid = self()
      queues = start_queues(%{Module1 => ["a", "b"]})

      run = fn job_type, id ->
        take_off(queues, job_type, id)
        send(test_pid, {:running, job_type, id, self()})

        if id == "a", do: Process.sleep(:infinity), else: :done
      end

      worker =
        start_worker_on!(queues,
          max_concurrency: fn _job_type -> 1 end,
          run: run,
          time_out: time_out_stub(test_pid),
          timeout: &time_limit/1
        )

      assert_receive {:running, Module1, "a", _run_pid}, @timeout_ms

      :sys.get_state(worker)

      refute_received {:running, Module1, "b", _run_pid}

      expire_run(worker, Module1, "a")

      assert_receive {:timed_out, Module1, "a", @time_limit_ms}, @timeout_ms
      assert_receive {:running, Module1, "b", _run_pid}, @timeout_ms
    end

    # The row stays running with no lock held, which is what a sweep records as cut short.
    test "leaves the run to its sweep when recording it fails" do
      test_pid = self()
      queues = start_queues(%{})

      worker =
        start_worker_on!(queues,
          run: blocking_run_stub(test_pid, queues),
          sweep: sweep_stub(test_pid),
          time_out: fn _job_type, _id, _timeout -> raise "refused" end,
          timeout: &time_limit/1
        )

      await_first_look()

      for job_type <- Runner.job_types() do
        assert_receive {:swept, [^job_type], _skip_ids}, @timeout_ms
      end

      log =
        capture_log(fn ->
          add_jobs(queues, Module1, ["a"])
          wake(worker)

          assert_receive {:running, Module1, "a", _run_pid}, @timeout_ms

          expire_run(worker, Module1, "a")

          assert_receive {:swept, [Module1], _skip_ids}, @timeout_ms

          :sys.get_state(worker)
        end)

      assert log =~ "refused"
      assert Process.alive?(worker)
    end
  end

  describe "handle :notification" do
    test "runs the job a write announces" do
      queues = start_queues(%{})
      worker = start_worker_on!(queues)
      await_first_look()

      add_jobs(queues, Module2, ["a"])
      send(worker, {:notification, self(), make_ref(), "hologram_oplog", ""})

      assert_receive {:ran, Module2, "a"}, @timeout_ms
    end
  end

  describe "handle :notification, of a cancel" do
    # Answers the ids cancelled so far among the given ones, the way Runner.cancelled_ids/2 does, and
    # reports each check to the test.
    defp cancelled_stub(test_pid, cancelled) do
      fn job_type, ids ->
        send(test_pid, {:checked, job_type, ids})

        cancelled
        |> Agent.get(& &1)
        |> Enum.filter(fn {cancelled_type, id} -> cancelled_type == job_type and id in ids end)
        |> MapSet.new(fn {_job_type, id} -> id end)
      end
    end

    defp start_cancelled(jobs \\ []) do
      {:ok, agent} = Agent.start_link(fn -> jobs end)

      agent
    end

    defp announce_cancel(worker, job_type, id) do
      payload = Runner.lock_name(job_type, id)

      send(worker, {:notification, self(), make_ref(), "hologram_job_cancel", payload})
    end

    defp start_cancel_worker!(queues, cancelled, opts \\ []) do
      test_pid = self()

      opts =
        opts
        |> Keyword.put_new(:cancelled, cancelled_stub(test_pid, cancelled))
        |> Keyword.put_new(:run, blocking_run_stub(test_pid, queues))

      start_worker_on!(queues, opts)
    end

    test "kills the run it names and gives up its lock" do
      queues = start_queues(%{Module1 => ["a"]})

      worker =
        start_cancel_worker!(queues, start_cancelled([{Module1, "a"}]),
          release: release_stub(self())
        )

      assert_receive {:running, Module1, "a", run_pid}, @timeout_ms
      monitor_ref = monitor_delivered(run_pid)

      announce_cancel(worker, Module1, "a")

      assert_receive {:DOWN, ^monitor_ref, :process, ^run_pid, :killed}, @timeout_ms
      assert_receive {:released, "a"}, @timeout_ms
      assert Process.alive?(worker)
    end

    test "kills a run that traps exits" do
      test_pid = self()
      queues = start_queues(%{Module1 => ["a"]})

      run = fn job_type, id ->
        Process.flag(:trap_exit, true)
        take_off(queues, job_type, id)
        send(test_pid, {:running, job_type, id, self()})

        Process.sleep(:infinity)
      end

      worker = start_cancel_worker!(queues, start_cancelled([{Module1, "a"}]), run: run)

      assert_receive {:running, Module1, "a", run_pid}, @timeout_ms
      monitor_ref = monitor_delivered(run_pid)

      announce_cancel(worker, Module1, "a")

      assert_receive {:DOWN, ^monitor_ref, :process, ^run_pid, :killed}, @timeout_ms
    end

    # Every node hears every cancel, so one of a run elsewhere must cost it no read.
    test "reads nothing for a run the node doesn't have" do
      queues = start_queues(%{Module1 => ["a"]})
      worker = start_cancel_worker!(queues, start_cancelled([{Module1, "a"}]))

      assert_receive {:running, Module1, "a", run_pid}, @timeout_ms

      announce_cancel(worker, Module1, "b")
      announce_cancel(worker, Module2, "a")
      :sys.get_state(worker)

      refute_received {:checked, _job_type, _ids}
      assert Process.alive?(run_pid)
    end

    # An old announcement, of a job deleted and created again under the same id.
    test "leaves a run whose job isn't cancelled" do
      queues = start_queues(%{Module1 => ["a"]})
      worker = start_cancel_worker!(queues, start_cancelled())

      assert_receive {:running, Module1, "a", run_pid}, @timeout_ms

      announce_cancel(worker, Module1, "a")

      ids = MapSet.new(["a"])

      assert_receive {:checked, Module1, ^ids}, @timeout_ms
      :sys.get_state(worker)
      assert Process.alive?(run_pid)
    end

    # The other type's job holds the same id, since a browser picks the id of a row it creates.
    test "keeps the node's other runs going" do
      queues = start_queues(%{Module1 => ["a", "b"], Module2 => ["a"]})
      worker = start_cancel_worker!(queues, start_cancelled([{Module1, "a"}]))

      assert_receive {:running, Module1, "a", run_pid}, @timeout_ms
      assert_receive {:running, Module1, "b", same_type_pid}, @timeout_ms
      assert_receive {:running, Module2, "a", other_type_pid}, @timeout_ms
      monitor_ref = monitor_delivered(run_pid)

      announce_cancel(worker, Module1, "a")

      assert_receive {:DOWN, ^monitor_ref, :process, ^run_pid, :killed}, @timeout_ms
      :sys.get_state(worker)
      assert Process.alive?(same_type_pid)
      assert Process.alive?(other_type_pid)
    end

    test "frees the run's slot and starts the next job" do
      queues = start_queues(%{Module1 => ["a", "b"]})

      worker =
        start_cancel_worker!(queues, start_cancelled([{Module1, "a"}]),
          max_concurrency: fn _job_type -> 1 end
        )

      assert_receive {:running, Module1, "a", _run_pid}, @timeout_ms
      :sys.get_state(worker)
      refute_received {:running, Module1, "b", _run_pid}

      announce_cancel(worker, Module1, "a")

      assert_receive {:running, Module1, "b", _run_pid}, @timeout_ms
    end

    test "doesn't record the run as past its time limit" do
      queues = start_queues(%{Module1 => ["a"]})
      test_pid = self()

      worker =
        start_cancel_worker!(queues, start_cancelled([{Module1, "a"}]),
          time_out: time_out_stub(test_pid)
        )

      assert_receive {:running, Module1, "a", _run_pid}, @timeout_ms

      announce_cancel(worker, Module1, "a")

      wait_until(fn -> :sys.get_state(worker).runs == %{} end)

      refute_received {:timed_out, _job_type, _id, _timeout}
    end

    # The look a wake gets drops the announcements of writes waiting behind it. The cancel waits there
    # too, and no look answers it.
    test "survives the look that drops the wakes waiting with it" do
      queues = start_queues(%{Module1 => ["a"]})
      worker = start_cancel_worker!(queues, start_cancelled([{Module1, "a"}]))

      assert_receive {:running, Module1, "a", run_pid}, @timeout_ms
      monitor_ref = Process.monitor(run_pid)

      :sys.suspend(worker)
      wake(worker)
      announce_cancel(worker, Module1, "a")
      wake(worker)
      :sys.resume(worker)

      assert_receive {:DOWN, ^monitor_ref, :process, ^run_pid, :killed}, @timeout_ms
    end

    test "leaves the run to the next poll when the check fails" do
      queues = start_queues(%{Module1 => ["a"]})
      test_pid = self()
      stub = cancelled_stub(test_pid, start_cancelled([{Module1, "a"}]))
      {:ok, refusing} = Agent.start_link(fn -> true end)

      cancelled = fn job_type, ids ->
        if Agent.get_and_update(refusing, &{&1, false}), do: raise("refused")

        stub.(job_type, ids)
      end

      worker = start_cancel_worker!(queues, start_cancelled(), cancelled: cancelled)

      assert_receive {:running, Module1, "a", run_pid}, @timeout_ms
      monitor_ref = Process.monitor(run_pid)

      log =
        capture_log(fn ->
          announce_cancel(worker, Module1, "a")
          :sys.get_state(worker)
        end)

      assert log =~ "to stop the runs of cancelled jobs"
      assert log =~ "refused"
      assert Process.alive?(run_pid)

      send(worker, :poll)

      assert_receive {:DOWN, ^monitor_ref, :process, ^run_pid, :killed}, @timeout_ms
      assert Process.alive?(worker)
    end
  end

  describe "handle :poll" do
    # A pooler can drop the announcements.
    test "kills the runs of cancelled jobs, with no announcement" do
      queues = start_queues(%{Module1 => ["a", "b"], Module2 => ["c"]})
      cancelled = start_cancelled([{Module1, "a"}, {Module2, "c"}])
      worker = start_cancel_worker!(queues, cancelled)

      assert_receive {:running, Module1, "a", first_pid}, @timeout_ms
      assert_receive {:running, Module1, "b", other_pid}, @timeout_ms
      assert_receive {:running, Module2, "c", second_pid}, @timeout_ms
      first_ref = monitor_delivered(first_pid)
      second_ref = monitor_delivered(second_pid)

      send(worker, :poll)

      assert_receive {:DOWN, ^first_ref, :process, ^first_pid, :killed}, @timeout_ms
      assert_receive {:DOWN, ^second_ref, :process, ^second_pid, :killed}, @timeout_ms

      # One read per type with runs, however many it has.
      ids = MapSet.new(["a", "b"])

      assert_received {:checked, Module1, ^ids}
      assert_received {:checked, Module2, _ids}
      refute_received {:checked, _job_type, _ids}
      assert Process.alive?(other_pid)
    end

    # Deleted in dev while its run is in flight. Reading its table would fail at every poll.
    test "asks nothing about a run whose job type is gone" do
      queues = start_queues(%{Module1 => ["a"], Module2 => ["b"]})
      worker = start_cancel_worker!(queues, start_cancelled())

      assert_receive {:running, Module1, "a", _run_pid}, @timeout_ms
      assert_receive {:running, Module2, "b", _run_pid}, @timeout_ms

      :sys.replace_state(worker, fn state ->
        runs =
          Map.new(state.runs, fn
            {ref, {Module1, id}} -> {ref, {__MODULE__.DeletedJob, id}}
            run -> run
          end)

        %{state | runs: runs}
      end)

      send(worker, :poll)

      assert_receive {:checked, Module2, _ids}, @timeout_ms
      :sys.get_state(worker)
      refute_received {:checked, _job_type, _ids}
    end

    test "kills the runs of cancelled jobs when the sweep is stopped" do
      queues = start_queues(%{Module1 => ["a"]})

      {:ok, refusing} = Agent.start_link(fn -> false end)

      sweep = fn _job_types, _skip_ids ->
        if Agent.get(refusing, & &1) do
          raise DBConnection.ConnectionError, "connection not available"
        end

        :ok
      end

      worker = start_cancel_worker!(queues, start_cancelled([{Module1, "a"}]), sweep: sweep)

      assert_receive {:running, Module1, "a", run_pid}, @timeout_ms
      monitor_ref = Process.monitor(run_pid)

      Agent.update(refusing, fn _refusing -> true end)

      capture_log(fn ->
        send(worker, :poll)

        assert_receive {:DOWN, ^monitor_ref, :process, ^run_pid, :killed}, @timeout_ms
        :sys.get_state(worker)
      end)
    end

    test "checks the runs of the types after one whose check fails for a reason of its own" do
      queues = start_queues(%{Module1 => ["a"], Module2 => ["b"]})
      stub = cancelled_stub(self(), start_cancelled([{Module2, "b"}]))

      cancelled = fn
        Module1, _ids -> raise "no such table"
        job_type, ids -> stub.(job_type, ids)
      end

      worker = start_cancel_worker!(queues, start_cancelled(), cancelled: cancelled)

      assert_receive {:running, Module1, "a", _run_pid}, @timeout_ms
      assert_receive {:running, Module2, "b", run_pid}, @timeout_ms
      monitor_ref = Process.monitor(run_pid)

      capture_log(fn ->
        send(worker, :poll)

        assert_receive {:DOWN, ^monitor_ref, :process, ^run_pid, :killed}, @timeout_ms
        :sys.get_state(worker)
      end)
    end

    test "runs the queued jobs on its own, without being told to" do
      queues = start_queues(%{})
      start_worker_on!(queues, poll_interval_ms: @poll_interval_ms)

      # Past the look as it starts, so only a poll can find the job.
      await_first_look()
      add_jobs(queues, Module1, ["a"])

      assert_receive {:ran, Module1, "a"}, @timeout_ms
    end

    # A run cut short on another node is failed within one poll interval.
    test "keeps sweeping every job type" do
      start_worker!(sweep: sweep_stub(self()), poll_interval_ms: @poll_interval_ms)

      for _sweep <- 1..3, job_type <- Runner.job_types() do
        assert_receive {:swept, [^job_type], _skip_ids}, @timeout_ms
      end
    end

    # A type whose read raises would otherwise keep every type after it from being swept, and
    # their runs cut short from being failed, for as long as it keeps raising.
    test "sweeps the types after one whose sweep fails for a reason of its own" do
      test_pid = self()

      sweep = fn
        [Module1], _skip_ids -> raise "no such table"
        job_types, skip_ids -> sweep_stub(test_pid).(job_types, skip_ids)
      end

      capture_log(fn ->
        start_worker!(sweep: sweep, poll_interval_ms: @poll_interval_ms)

        # Once as it starts, and once at the first poll.
        for _sweep <- 1..2, job_type <- [Module2, Module3] do
          assert_receive {:swept, [^job_type], _skip_ids}, @timeout_ms
        end
      end)
    end

    test "stops sweeping when it can't get a database connection" do
      test_pid = self()

      sweep = fn
        [Module1], _skip_ids -> raise DBConnection.ConnectionError, "connection not available"
        job_types, skip_ids -> sweep_stub(test_pid).(job_types, skip_ids)
      end

      capture_log(fn ->
        worker = start_worker!(sweep: sweep)
        send(worker, :poll)
        :sys.get_state(worker)
      end)

      refute_received {:swept, _job_types, _skip_ids}
    end

    # Their locks are held by this node's own session, so a sweep would only find them held.
    test "leaves out of a sweep the jobs it runs" do
      queues = start_queues(%{Module1 => ["a"]})
      test_pid = self()

      start_worker_on!(queues,
        poll_interval_ms: @poll_interval_ms,
        run: blocking_run_stub(test_pid, queues),
        sweep: sweep_stub(test_pid)
      )

      assert_receive {:running, Module1, "a", _pid}, @timeout_ms

      skip_ids = MapSet.new(["a"])

      assert_receive {:swept, [Module1], ^skip_ids}, @timeout_ms
    end

    test "looks when its sweep fails for a reason of its own" do
      queues = start_queues(%{})

      log =
        capture_log(fn ->
          start_worker_on!(queues,
            poll_interval_ms: @poll_interval_ms,
            sweep: fn _job_types, _skip_ids -> raise "no such table" end
          )

          await_first_look()
          add_jobs(queues, Module1, ["a"])

          assert_receive {:ran, Module1, "a"}, @timeout_ms
        end)

      # Logged at the poll, which a sweep failing as the worker starts is left to.
      assert log =~ "the job worker failed to look for jobs, to fail the runs cut short or to"
      assert log =~ "no such table"
    end

    test "tries a job left queued again" do
      queues = start_queues(%{Module1 => ["a"]})
      answer = fn _id -> :locked end

      start_worker_on!(queues,
        poll_interval_ms: @poll_interval_ms,
        run: run_stub(self(), queues, answer)
      )

      assert_receive {:ran, Module1, "a"}, @timeout_ms
      assert_receive {:ran, Module1, "a"}, @timeout_ms
    end
  end
end
