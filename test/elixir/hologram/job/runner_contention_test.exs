defmodule Hologram.Job.RunnerContentionTest do
  # Two workers reaching for the same queued job at the same moment. What makes exactly one of them
  # run it is the claim's locked read: the loser waits on the winner's transaction, then reads the
  # row as it was committed - running - and leaves it alone. A cancel reads the row locked too, so
  # between it and a claim or an outcome write the first to commit wins as well.
  #
  # None of that can be seen under the sandboxed case, where every test is one
  # never-committed transaction on one connection, so this lives in the scratch tier with a
  # database of its own and a real session per worker.
  #
  # Both sides have to be IN FLIGHT for the race to be a race: a second worker arriving after the
  # first has committed answers :taken without ever waiting, and would pass just as happily against
  # a claim that took no lock at all. They are held at the row by a third session whose open
  # transaction holds it, and released together.
  #
  # async: false - the tier's modules run one at a time, since each opens raw sessions beside its
  # scratch connection.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Job.Runner

  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Mapper
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Job
  alias Hologram.Job.RunLock
  alias Hologram.Test.Fixtures.Job.Module1

  # A virgin database claims itself and converges to the whole model, so the job type has a table to be
  # queued in.
  setup %{scratch: scratch} do
    route(scratch, fn -> SchemaReconciler.reconcile(DB.reconciliation_context()) end)

    [job: route(scratch, fn -> Job.create!(Module1) end)]
  end

  defp on_own_session(scratch_opts, fun) do
    {:ok, session} = Postgrex.start_link(scratch_opts)

    route(session, fun)
  end

  # Holds the job's row against every reader until the test lets go, so that both workers are
  # waiting for it rather than arriving one after the other.
  defp start_row_holder(scratch_opts, id, test_pid) do
    statement =
      ~s|SELECT 1 FROM "hologram_data"."#{Mapper.table_name(Module1)}" WHERE "id" = $1 FOR UPDATE|

    Task.async(fn ->
      {:ok, session} = Postgrex.start_link(scratch_opts)

      Postgrex.transaction(session, fn connection ->
        Postgrex.query!(connection, statement, [Codec.encode(id, :id)])

        send(test_pid, :holding)

        receive do
          :release -> :ok
        end
      end)
    end)
  end

  # Runs the given function in a transaction on a session of its own and holds it open, with the locks
  # it took, until the test lets go.
  defp start_held_transaction(scratch_opts, test_pid, fun) do
    held_fun = fn ->
      result = fun.()

      send(test_pid, :holding)

      receive do
        :release -> result
      end
    end

    Task.async(fn ->
      on_own_session(scratch_opts, fn -> Connection.transaction(held_fun) end)
    end)
  end

  defp start_run_lock(scratch_opts) do
    start_supervised!(Supervisor.child_spec({RunLock, scratch_opts}, id: make_ref()))
  end

  # Each worker with a lock connection of its own, as on two nodes, on the scratch database: advisory
  # locks are per database.
  defp start_worker(scratch_opts, id) do
    run_lock = start_run_lock(scratch_opts)

    Task.async(fn -> on_own_session(scratch_opts, fn -> process(Module1, id, run_lock) end) end)
  end

  test "one of two workers reaching for a job at the same moment runs it", %{
    job: job,
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    holder = start_row_holder(scratch_opts, job.id, self())
    assert_receive :holding, 5_000

    first = start_worker(scratch_opts, job.id)
    second = start_worker(scratch_opts, job.id)

    wait_for_blocked_sessions(scratch_opts, 2)

    send(holder.pid, :release)
    assert {:ok, :ok} = Task.await(holder)

    assert Enum.sort([Task.await(first), Task.await(second)]) == [:done, :taken]

    assert route(scratch, fn -> EntityOperations.get(Module1, job.id) end).status == :done
  end

  test "a claim waiting behind a cancel doesn't run the job", %{
    job: job,
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    canceller = start_held_transaction(scratch_opts, self(), fn -> Job.cancel(job) end)
    assert_receive :holding, 5_000

    worker = start_worker(scratch_opts, job.id)

    wait_for_blocked_sessions(scratch_opts, 1)

    send(canceller.pid, :release)

    assert Task.await(canceller) == {:ok, :ok}
    assert Task.await(worker) == :taken

    assert %{attempt: 0, status: :cancelled} =
             route(scratch, fn -> EntityOperations.get(Module1, job.id) end)
  end

  # The claim and the outcome write share the held transaction here, so to the cancel the job is
  # still queued until it stops waiting.
  test "a cancel waiting behind an outcome write leaves the job as it ended", %{
    job: job,
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    run_lock = start_run_lock(scratch_opts)

    worker =
      start_held_transaction(scratch_opts, self(), fn -> process(Module1, job.id, run_lock) end)

    assert_receive :holding, 5_000

    canceller = Task.async(fn -> on_own_session(scratch_opts, fn -> Job.cancel(job) end) end)

    wait_for_blocked_sessions(scratch_opts, 1)

    send(worker.pid, :release)

    assert Task.await(worker) == {:ok, :done}
    assert Task.await(canceller) == :ok

    assert %{attempt: 1, status: :done} =
             route(scratch, fn -> EntityOperations.get(Module1, job.id) end)
  end
end
