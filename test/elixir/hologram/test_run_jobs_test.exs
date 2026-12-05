defmodule Hologram.TestRunJobsTest do
  # Hologram.Test.run_jobs/0 in a sandbox instance, the kind Hologram.Test.DatabaseCase gives a test.
  #
  # async: false - the store is one for the whole VM.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test, only: [as_user: 1, as_user: 2, run_jobs: 0]

  alias Hologram.Auth
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.Job
  alias Hologram.MisuseError
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Job.Module1
  alias Hologram.Test.Fixtures.Job.Module3
  alias Hologram.Test.Fixtures.Policy.Module9, as: PolicyModule9
  alias Hologram.Test.SandboxOwner

  @moduletag :database

  @misuse_msg "run_jobs/0 works only in a test that uses Hologram.Test.DatabaseCase. Elsewhere the worker runs the jobs by itself once they are committed."

  setup do
    start_supervised!(Store)

    :ok
  end

  defp create_job(outcome), do: Job.create!(Module3, [outcome: outcome], trust: true)

  defp create_user do
    [email: "user@example.com"]
    |> Module14.new()
    |> DB.create!()
  end

  # The log's entries for the given row, in order, as {authority, actor id}.
  defp oplog_authorities(entity_id) do
    statement =
      ~s|SELECT "authority", "actor_id" FROM "hologram_system"."oplog" | <>
        ~s|WHERE "entity_id" = $1 ORDER BY "seq"|

    %{rows: rows} = Connection.query!(statement, [Codec.encode(entity_id, :id)])

    Enum.map(rows, fn [authority, actor_id] -> {authority, Codec.decode(actor_id, :id)} end)
  end

  defp reload(%job_type{id: id}), do: EntityOperations.get(job_type, id)

  defp schedule(%job_type{id: id}, seconds_from_now) do
    scheduled_at = DateTime.add(DateTime.utc_now(), seconds_from_now, :second)

    :ok = EntityOperations.update(job_type, id, %{scheduled_at: scheduled_at})
  end

  defp start_sandbox(_context) do
    pool = DB.pool_name()
    owner = SandboxOwner.start!(pool)
    on_exit(fn -> SandboxOwner.stop!(owner) end)

    Store.put_owner(self(), Instance.new_sandbox("my_db", pool, owner))

    :ok
  end

  describe "run_jobs/0" do
    setup :start_sandbox

    test "returns no runs when no job is queued" do
      assert run_jobs() == []
    end

    test "runs the due jobs" do
      job = create_job(:create_row)

      assert run_jobs() == [{Module3, job.id, :done}]

      assert %{attempt: 1, status: :done} = reload(job)
      assert [%Module2{c: "by job"}] = DB.read(Module2)
    end

    test "runs them in the calling process" do
      create_job(:record_actor)
      run_jobs()

      assert Process.get(:ran_in_session?) == false
    end

    test "runs the jobs of all types, the longest due first" do
      first = create_job(:ok)
      second = Job.create!(Module1)
      third = create_job(:ok)

      schedule(third, -30)
      schedule(second, -20)
      schedule(first, -10)

      assert run_jobs() == [
               {Module3, third.id, :done},
               {Module1, second.id, :done},
               {Module3, first.id, :done}
             ]
    end

    test "runs no job that isn't due or has run" do
      waiting = create_job(:ok)
      schedule(waiting, 3_600)

      ran = create_job(:ok)
      :ok = EntityOperations.update(Module3, ran.id, %{status: :done})

      assert run_jobs() == []
      assert %{attempt: 0, status: :queued} = reload(waiting)
    end

    test "runs no cancelled job" do
      job = create_job(:ok)
      :ok = Job.cancel(job)

      assert run_jobs() == []
      assert %{attempt: 0, status: :cancelled} = reload(job)
    end

    test "runs a job once" do
      create_job(:ok)

      assert [_run] = run_jobs()
      assert run_jobs() == []
    end

    test "runs the jobs that jobs enqueue" do
      job = create_job(:create_next)

      assert [{Module3, job_id, :done}, {Module1, next_id, :done}] = run_jobs()

      assert job_id == job.id
      assert [%Module1{id: ^next_id, status: :done}] = DB.read(Module1)
    end

    test "runs a job as the user who enqueued it" do
      user = create_user()
      job = as_user(user, fn -> create_job(:record_actor) end)

      assert run_jobs() == [{Module3, job.id, :done}]
      assert Process.get(:ran_as) == user.id
      assert Auth.user_id() == nil
    end

    test "judges what a job does by the rules of the user who enqueued it" do
      user = create_user()

      allowed = as_user(user, fn -> create_job(:create_allowed_row) end)
      refused = as_user(user, fn -> create_job(:create_row) end)

      assert Enum.sort(run_jobs()) ==
               Enum.sort([{Module3, allowed.id, :done}, {Module3, refused.id, :failed}])

      assert [_row] = DB.read(PolicyModule9)
      assert DB.read(Module2) == []
      assert reload(refused).error =~ "** (Hologram.AccessDeniedError) not allowed to create"
    end

    test "runs a job enqueued by no user as the server, whoever calls" do
      job = create_job(:create_row)
      user = create_user()
      as_user(user)

      assert run_jobs() == [{Module3, job.id, :done}]
      assert Auth.user_id() == user.id
    end

    test "leaves a failing job queued for its retry time" do
      job = create_job(:raise)

      assert run_jobs() == [{Module3, job.id, :failed}]

      row = reload(job)

      assert %{attempt: 1, status: :queued} = row
      assert row.error =~ "** (RuntimeError) boom"
      assert DateTime.after?(row.scheduled_at, DateTime.utc_now())

      assert run_jobs() == []
    end

    test "doesn't run a failed job again whose retry comes due during the call" do
      failing = create_job(:raise)
      schedule(failing, -10)
      job = create_job(:make_due)

      assert run_jobs() == [{Module3, failing.id, :failed}, {Module3, job.id, :done}]
      assert %{attempt: 1, status: :queued} = row = reload(failing)
      refute DateTime.after?(row.scheduled_at, DateTime.utc_now())
    end

    test "runs a failed job again in a later call once its retry is due" do
      job = create_job(:raise)
      run_jobs()
      schedule(job, -1)

      assert run_jobs() == [{Module3, job.id, :failed}]
      assert reload(job).attempt == 2
    end

    test "leaves a job that fails on its last attempt failed" do
      job = create_job(:error)
      attempt = Job.options(Module3)[:max_attempts] - 1
      :ok = EntityOperations.update(Module3, job.id, %{attempt: attempt})

      assert run_jobs() == [{Module3, job.id, :failed}]
      assert reload(job).status == :failed
    end

    test "goes on after a job that fails" do
      failing = create_job(:exit)
      schedule(failing, -10)
      job = create_job(:ok)

      assert run_jobs() == [{Module3, failing.id, :failed}, {Module3, job.id, :done}]
    end

    test "runs in a child process of the test" do
      job = create_job(:ok)
      task = Task.async(&run_jobs/0)

      assert Task.await(task) == [{Module3, job.id, :done}]
      assert reload(job).status == :done
    end

    test "leaves out a job that a job before it made wait" do
      postponing = create_job(:postpone)
      schedule(postponing, -10)
      job = create_job(:ok)

      assert run_jobs() == [{Module3, postponing.id, :done}]
      assert %{attempt: 0, status: :queued} = reload(job)
    end

    test "runs a job that was made wait and came due again during the call" do
      postponing = create_job(:postpone_then_make_due)
      schedule(postponing, -10)
      job = create_job(:ok)

      assert [
               {Module3, postponing_id, :done},
               {Module3, _making_due_id, :done},
               {Module3, job_id, :done}
             ] = run_jobs()

      assert postponing_id == postponing.id
      assert job_id == job.id
    end

    test "records the claim and the outcome as the framework's own writes, whoever calls" do
      job = create_job(:ok)
      as_user(create_user())
      run_jobs()

      assert [{"outside_session", nil}, {"framework", nil}, {"framework", nil}] =
               oplog_authorities(job.id)
    end

    test "raises in a transaction" do
      job = create_job(:ok)

      expected_msg =
        "run_jobs/0 can't be called inside a transaction, since jobs run once the transaction that enqueued them has committed. Call it after the transaction."

      DB.transaction(fn ->
        assert_error MisuseError, expected_msg, fn -> run_jobs() end

        :ok
      end)

      assert reload(job).status == :queued
    end
  end

  describe "run_jobs/0 outside a sandbox" do
    test "raises in an instance with a database of its own" do
      Store.put_owner(self(), Instance.new("my_db"))

      assert_error MisuseError, @misuse_msg, fn -> run_jobs() end
    end

    test "raises on the default instance" do
      assert_error MisuseError, @misuse_msg, fn -> run_jobs() end
    end

    test "raises where no store runs" do
      :ok = stop_supervised(Store)

      assert_error MisuseError, @misuse_msg, fn -> run_jobs() end
    end
  end
end
