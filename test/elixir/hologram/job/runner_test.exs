defmodule Hologram.Job.RunnerTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.Job.Runner
  import Hologram.Test, only: [as_user: 2]

  alias Hologram.Auth
  alias Hologram.Auth.Context
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.Entity
  alias Hologram.Job
  alias Hologram.Job.RunLock
  alias Hologram.Sync.FinalSeq
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2, as: Entity2
  alias Hologram.Test.Fixtures.Job.Module1
  alias Hologram.Test.Fixtures.Job.Module3
  alias Hologram.Test.Fixtures.Job.Module5
  alias Hologram.Test.Fixtures.Policy.Module9, as: PolicyModule9

  # The worker's lock connection, a session of its own beside the sandboxed one: advisory locks are
  # the database's, so what it holds is seen by every other session whatever the sandbox has not
  # committed.
  setup do
    [run_lock: start_supervised!(RunLock)]
  end

  # Whether some other session - another worker, or a sweep - could take the job's run lock.
  defp lock_free?(job) do
    other = start_supervised!(Supervisor.child_spec(RunLock, id: make_ref()))
    name = lock_name(job.__struct__, job.id)
    free? = RunLock.acquire(other, name)

    if free?, do: RunLock.release(other, name)

    free?
  end

  # The wait is timed from when the outcome was written, which is after the operation began and
  # before it returned, so the bounds are the operation's window plus the wait's own range.
  defp assert_scheduled_between(scheduled_at, before, after_op, min_ms, max_ms) do
    assert DateTime.compare(scheduled_at, DateTime.add(before, min_ms, :millisecond)) != :lt
    assert DateTime.compare(scheduled_at, DateTime.add(after_op, max_ms, :millisecond)) != :gt
  end

  defp assert_between(time, before, after_op) do
    assert DateTime.compare(time, before) != :lt
    assert DateTime.compare(time, after_op) != :gt
  end

  defp create_user(email) do
    %{email: email}
    |> Module14.new()
    |> DB.create!()
  end

  # A job of the outcome fixture on its last attempt, so that a run failing leaves it failed.
  defp job(outcome, user \\ nil) do
    job = fresh_job(outcome, user)
    attempt = Job.options(Module3)[:max_attempts] - 1

    :ok = EntityOperations.update(Module3, job.id, %{attempt: attempt})

    %{job | attempt: attempt}
  end

  # A job of the outcome fixture with all its attempts ahead, created as the given user or as
  # nobody. Module3 declares no allow :create, so a create under an acting user claims the server's
  # authority - what the run is under is the actor the row carries, which is stamped either way.
  defp fresh_job(outcome, user \\ nil) do
    create = fn -> Job.create!(Module3, [outcome: outcome], trust: true) end

    if user, do: as_user(user, create), else: create.()
  end

  # The log's entries for the given row, in order, as {authority, actor id}.
  defp oplog_authorities(entity_id) do
    statement =
      ~s|SELECT "authority", "actor_id" FROM "hologram_system"."oplog" | <>
        ~s|WHERE "entity_id" = $1 ORDER BY "seq"|

    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(statement, [Codec.encode(entity_id, :id)])

    Enum.map(rows, fn [authority, actor_id] -> {authority, Codec.decode(actor_id, :id)} end)
  end

  # The nodes the log's entries for the given row set, in order.
  defp oplog_nodes(entity_id) do
    statement =
      ~s|SELECT "new_data"->>'node' FROM "hologram_system"."oplog" | <>
        ~s|WHERE "entity_id" = $1 AND "new_data" ? 'node' ORDER BY "seq"|

    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(statement, [Codec.encode(entity_id, :id)])

    List.flatten(rows)
  end

  # The job the log's entries for the given row name, in order, as {type, id, attempt}, nil for none.
  defp oplog_jobs(entity_id) do
    statement =
      ~s|SELECT "job_type", "job_id", "job_attempt" FROM "hologram_system"."oplog" | <>
        ~s|WHERE "entity_id" = $1 ORDER BY "seq"|

    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(statement, [Codec.encode(entity_id, :id)])

    Enum.map(rows, fn
      [nil, nil, nil] -> nil
      [type, id, attempt] -> {type, Codec.decode(id, :id), attempt}
    end)
  end

  # What the log says the given job's code wrote, in order, as {op, entity type}.
  defp oplog_writes_of(job) do
    statement =
      ~s|SELECT "op", "entity_type" FROM "hologram_system"."oplog" | <>
        ~s|WHERE "job_id" = $1 ORDER BY "seq"|

    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(statement, [Codec.encode(job.id, :id)])

    Enum.map(rows, &List.to_tuple/1)
  end

  describe "cancel/1" do
    test "raises the error a failed announcement returns" do
      job = job(:ok)
      :ok = EntityOperations.update(Module3, job.id, %{status: :running})

      # The update's own announcement has to pass for the cancel's to be reached.
      refuse_announcements(cancel_channel())

      assert_raise Postgrex.Error, ~r/announcement refused/, fn ->
        cancel(%{job | status: :running})
      end
    end
  end

  describe "cancel_channel/0" do
    test "returns the channel's name" do
      assert cancel_channel() == "hologram_job_cancel"
    end
  end

  describe "cancelled_ids/2" do
    defp job_with_status(status) do
      job = job(:ok)
      :ok = EntityOperations.update(Module3, job.id, %{status: status})

      job.id
    end

    test "returns the given ids whose jobs are cancelled" do
      first = job_with_status(:cancelled)
      second = job_with_status(:cancelled)
      _not_asked = job_with_status(:cancelled)

      others = Enum.map([:queued, :running, :done, :failed], &job_with_status/1)
      ids = MapSet.new([first, second, Entity.generate_id() | others])

      assert cancelled_ids(Module3, ids) == MapSet.new([first, second])
    end

    test "returns only jobs of the given type" do
      id = job_with_status(:cancelled)

      assert cancelled_ids(Module1, MapSet.new([id])) == MapSet.new()
    end

    test "returns the jobs under an acting user who may not read them" do
      job = Job.create!(Module5)
      :ok = EntityOperations.update(Module5, job.id, %{status: :cancelled})
      user = create_user("cancelled-ids@example.com")
      ids = MapSet.new([job.id])

      assert as_user(user, fn -> DB.read(Module5) end) == []
      assert as_user(user, fn -> cancelled_ids(Module5, ids) end) == ids
    end
  end

  describe "claim/3" do
    test "claims a queued job", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      assert {:claimed, claimed_job} = claim(Module1, job.id, run_lock)

      assert claimed_job.id == job.id
      assert claimed_job.status == :running
      assert EntityOperations.get(Module1, job.id).status == :running
    end

    # The claim's update is not committed while the job runs, so its number is not final, and the
    # job holds it the way a query of the row would.
    test "hands over the job with the claim's updated number nil", %{run_lock: run_lock} do
      job = Job.create!(Module1)
      stored = EntityOperations.get(Module1, job.id)

      assert {:claimed, claimed_job} = claim(Module1, job.id, run_lock)

      assert claimed_job.server_created_seq == stored.server_created_seq
      assert claimed_job.server_updated_seq == nil
    end

    test "hands over the job with a created number above the limit nil", %{run_lock: run_lock} do
      job = Job.create!(Module1)
      stored = EntityOperations.get(Module1, job.id)

      assert {:claimed, claimed_job} =
               FinalSeq.with_pinned(stored.server_created_seq - 1, fn ->
                 claim(Module1, job.id, run_lock)
               end)

      assert claimed_job.server_created_seq == nil
    end

    test "skips a job another worker has claimed", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      assert {:claimed, _job} = claim(Module1, job.id, run_lock)
      assert claim(Module1, job.id, run_lock) == :taken
    end

    test "holds the run lock of the job it claims", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      assert {:claimed, _job} = claim(Module1, job.id, run_lock)

      refute lock_free?(job)
    end

    # A browser picks the id of a row it creates, so a job of another type can hold one id too.
    test "claims a job while one of another type with the same id runs", %{run_lock: run_lock} do
      first = Job.create!(Module1)
      second = Job.create!(Module3, [id: first.id, outcome: :ok], trust: true)
      other = start_supervised!(Supervisor.child_spec(RunLock, id: make_ref()))

      assert {:claimed, _job} = claim(Module1, first.id, other)
      assert {:claimed, _job} = claim(Module3, second.id, run_lock)
    end

    test "takes no run lock for a job that is not queued", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      :ok = EntityOperations.update(Module1, job.id, %{status: :done})

      assert claim(Module1, job.id, run_lock) == :taken
      assert lock_free?(job)
    end

    # Only a key two jobs share gets here, or a claim on another node that failed and has not given
    # the lock back yet - and the job is left queued for a later try.
    test "leaves a queued job whose run lock another session holds", %{run_lock: run_lock} do
      job = Job.create!(Module1)
      other = start_supervised!(Supervisor.child_spec(RunLock, id: make_ref()))

      assert RunLock.acquire(other, lock_name(Module1, job.id))

      assert claim(Module1, job.id, run_lock) == :locked
      assert EntityOperations.get(Module1, job.id).status == :queued
    end

    test "skips a job that has already run", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      :ok = EntityOperations.update(Module1, job.id, %{status: :done})

      assert claim(Module1, job.id, run_lock) == :taken
      assert EntityOperations.get(Module1, job.id).status == :done
    end

    test "skips a cancelled job", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      :ok = EntityOperations.update(Module1, job.id, %{status: :cancelled})

      assert claim(Module1, job.id, run_lock) == :taken

      row = EntityOperations.get(Module1, job.id)

      assert row.status == :cancelled
      assert row.attempt == 0
      assert lock_free?(job)
    end

    test "skips a job that is not there", %{run_lock: run_lock} do
      assert claim(Module1, Entity.generate_id(), run_lock) == :taken
    end

    test "leaves a queued job with no due time", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      :ok = EntityOperations.update(Module1, job.id, %{scheduled_at: nil})

      assert claim(Module1, job.id, run_lock) == :taken
      assert EntityOperations.get(Module1, job.id).status == :queued
    end

    test "counts the attempt", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      assert {:claimed, claimed_job} = claim(Module1, job.id, run_lock)

      assert claimed_job.attempt == 1
      assert EntityOperations.get(Module1, job.id).attempt == 1
    end

    test "counts on from the attempts the job has had", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      :ok = EntityOperations.update(Module1, job.id, %{attempt: 3})

      assert {:claimed, %{attempt: 4}} = claim(Module1, job.id, run_lock)
    end

    test "records when the run started and on which node", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      before_claim = DateTime.utc_now()
      assert {:claimed, claimed_job} = claim(Module1, job.id, run_lock)
      after_claim = DateTime.utc_now()

      row = EntityOperations.get(Module1, job.id)

      assert_between(row.started_at, before_claim, after_claim)
      assert row.node == Atom.to_string(node())
      assert row.ended_at == nil
      assert claimed_job.started_at == row.started_at
      assert claimed_job.node == row.node
    end

    test "keeps the node of the claim in the change log", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      assert {:claimed, _job} = claim(Module1, job.id, run_lock)

      claim_node =
        job.id
        |> oplog_nodes()
        |> List.last()

      assert claim_node == Atom.to_string(node())
    end

    test "replaces the start and the node of an earlier attempt", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      :ok =
        EntityOperations.update(Module1, job.id, %{
          attempt: 1,
          node: "earlier@host",
          started_at: ~U[2000-01-01 00:00:00.000000Z]
        })

      before_claim = DateTime.utc_now()
      assert {:claimed, _job} = claim(Module1, job.id, run_lock)

      row = EntityOperations.get(Module1, job.id)

      assert_between(row.started_at, before_claim, DateTime.utc_now())
      assert row.node == Atom.to_string(node())
    end

    # The look that named it read it before another node put it back to wait.
    test "leaves a queued job that isn't due yet", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      set_scheduled_at(Module1, job.id, DateTime.add(DateTime.utc_now(), 1, :hour))

      assert claim(Module1, job.id, run_lock) == :taken

      row = EntityOperations.get(Module1, job.id)

      assert row.status == :queued
      assert row.attempt == 0
      assert lock_free?(job)
    end

    test "records the claim as the framework's own write", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      assert {:claimed, _job} = claim(Module1, job.id, run_lock)
      assert oplog_authorities(job.id) == [{"outside_session", nil}, {"framework", nil}]
    end
  end

  describe "invoke/1" do
    test "answers done for :ok" do
      assert invoke(job(:ok)) == :done
    end

    test "answers done for an ok tuple" do
      assert invoke(job(:ok_tuple)) == :done
    end

    test "answers failed for an error tuple" do
      assert invoke(job(:error)) == {:failed, "run/1 returned {:error, :smtp_down}"}
    end

    test "answers failed for a raise, with the exception and where it was raised" do
      assert {:failed, text} = invoke(job(:raise))

      assert text =~ "** (RuntimeError) boom"
      assert text =~ "module_3.ex"
    end

    test "answers failed for a throw" do
      assert {:failed, text} = invoke(job(:throw))

      assert text =~ "** (throw) :boom"
    end

    test "answers failed for an exit" do
      assert {:failed, text} = invoke(job(:exit))

      assert text =~ "** (exit) :boom"
    end

    test "answers failed for any other return" do
      assert invoke(job(:garbage)) ==
               {:failed, "run/1 must return :ok, {:ok, value} or {:error, reason}, got: nil"}
    end

    test "runs run/1 as the user who created the job" do
      user = create_user("runner@example.com")

      assert invoke(job(:record_actor, user)) == :done
      assert Process.get(:ran_as) == user.id

      # The actor the run was given is put back afterwards, so a worker's next job starts clean.
      assert Auth.user_id() == nil
    end

    test "runs a job created with no actor raw" do
      assert invoke(job(:record_actor)) == :done
      assert Process.get(:ran_as) == nil
      assert Process.get(:ran_in_session?) == false
    end

    test "runs a job created with no actor with no session, whatever session calls it" do
      user = create_user("caller@example.com")
      job = job(:record_actor)

      as_user(user, fn ->
        assert invoke(job) == :done
        assert Auth.user_id() == user.id
      end)

      assert Process.get(:ran_as) == nil
      assert Process.get(:ran_in_session?) == false
    end

    test "runs a visitor's job as an anonymous session" do
      job = %{job(:record_actor) | actor_kind: :visitor}

      assert invoke(job) == :done
      assert Process.get(:ran_as) == nil
      assert Process.get(:ran_in_session?) == true
      assert Context.session?() == false
    end

    test "judges a write of a visitor's job by the rules" do
      job = %{job(:create_row) | actor_kind: :visitor}

      assert {:failed, text} = invoke(job)

      assert text =~ "** (Hologram.AccessDeniedError) not allowed to create"
      assert DB.read(Entity2) == []
    end

    test "runs a job created by a user in that user's session" do
      user = create_user("session@example.com")

      assert invoke(job(:record_actor, user)) == :done
      assert Process.get(:ran_in_session?) == true
    end

    for {actor_kind, actor_id} <- [
          user: nil,
          visitor: "02wTiQpCtbKJxz7pUTfNFB",
          server: "02wTiQpCtbKJxz7pUTfNFB"
        ] do
      test "answers failed without calling run/1 for a #{actor_kind} kind with actor id #{inspect(actor_id)}" do
        actor_id = unquote(actor_id)
        actor_kind = unquote(actor_kind)
        job = %{job(:record_actor) | actor_id: actor_id, actor_kind: actor_kind}

        assert invoke(job) ==
                 {:failed,
                  "run/1 was not called, because the job's actor_kind #{inspect(actor_kind)} and actor_id #{inspect(actor_id)} disagree on who it runs as"}

        assert Process.get(:ran_as, :not_run) == :not_run
      end
    end

    test "answers failed for a write the creating user may not make" do
      user = create_user("writer@example.com")

      assert {:failed, text} = invoke(job(:create_row, user))

      assert text =~ "** (Hologram.AccessDeniedError) not allowed to create"
      assert DB.read(Entity2) == []
    end

    test "lands a write of a job created with no actor" do
      assert invoke(job(:create_row)) == :done
      assert [%Entity2{c: "by job"}] = DB.read(Entity2)
    end

    test "records the rules and the user for a write of a job run as its user" do
      user = create_user("rules-writer@example.com")

      assert invoke(job(:create_allowed_row, user)) == :done
      assert [entity] = DB.read(PolicyModule9)
      assert oplog_authorities(entity.id) == [{"rules", user.id}]
    end

    test "records the server for a write of a job run as the server" do
      user = create_user("server-writer@example.com")
      job = job(:create_row)

      assert as_user(user, fn -> invoke(job) end) == :done
      assert [entity] = DB.read(Entity2)
      assert oplog_authorities(entity.id) == [{"outside_session", nil}]
    end
  end

  describe "process/3" do
    # A lock request exits only when its connection is gone, taking the lock with it if it was
    # granted - and the run must go down with it rather than carry on with no lock held, so nothing
    # on the way may swallow the exit.
    test "lets a lock request that exits end the run" do
      job = job(:ok)

      dead = spawn(fn -> :ok end)
      monitor_ref = Process.monitor(dead)
      assert_receive {:DOWN, ^monitor_ref, :process, ^dead, _reason}

      assert catch_exit(process(Module3, job.id, dead))
    end

    test "runs a job stored with no actor with no session", %{run_lock: run_lock} do
      job = job(:record_actor)

      assert process(Module3, job.id, run_lock) == :done
      assert Process.get(:ran_as) == nil
      assert Process.get(:ran_in_session?) == false
    end

    test "records a failed attempt of a job whose actor kind and id disagree", %{
      run_lock: run_lock
    } do
      job = fresh_job(:ok)

      :ok = EntityOperations.update(Module3, job.id, %{actor_kind: :user})

      assert process(Module3, job.id, run_lock) == :failed

      row = EntityOperations.get(Module3, job.id)

      assert row.status == :queued
      assert row.attempt == 1
      assert row.error =~ "disagree on who it runs as"
    end

    test "leaves a queued job whose run lock another session holds", %{run_lock: run_lock} do
      job = job(:ok)
      other = start_supervised!(Supervisor.child_spec(RunLock, id: make_ref()))

      assert RunLock.acquire(other, lock_name(Module3, job.id))

      assert process(Module3, job.id, run_lock) == :locked
      assert EntityOperations.get(Module3, job.id).status == :queued
    end

    test "runs a queued job to done", %{run_lock: run_lock} do
      job = job(:ok)

      assert process(Module3, job.id, run_lock) == :done

      row = EntityOperations.get(Module3, job.id)

      assert row.status == :done
      assert row.error == nil
      assert row.node == Atom.to_string(node())
      assert_between(row.ended_at, row.started_at, DateTime.utc_now())
    end

    test "runs a queued job to failed, with the error on its row", %{run_lock: run_lock} do
      job = job(:raise)

      assert process(Module3, job.id, run_lock) == :failed

      row = EntityOperations.get(Module3, job.id)

      assert row.status == :failed
      assert row.error =~ "** (RuntimeError) boom"
      assert row.node == Atom.to_string(node())
      assert_between(row.ended_at, row.started_at, DateTime.utc_now())
    end

    test "puts a failed job with attempts left back to wait, with the error on its row", %{
      run_lock: run_lock
    } do
      job = fresh_job(:raise)
      before_run = DateTime.utc_now()

      assert process(Module3, job.id, run_lock) == :failed

      after_run = DateTime.utc_now()
      row = EntityOperations.get(Module3, job.id)

      assert row.status == :queued
      assert row.attempt == 1
      assert row.ended_at == nil
      assert row.error =~ "** (RuntimeError) boom"
      assert row.node == Atom.to_string(node())
      assert_between(row.started_at, before_run, after_run)
      assert_scheduled_between(row.scheduled_at, before_run, after_run, 27_000, 33_000)
      assert lock_free?(job)
    end

    test "waits longer after a later attempt", %{run_lock: run_lock} do
      job = fresh_job(:raise)
      before_run = DateTime.utc_now()

      :ok = EntityOperations.update(Module3, job.id, %{attempt: 2})

      assert process(Module3, job.id, run_lock) == :failed

      after_run = DateTime.utc_now()
      row = EntityOperations.get(Module3, job.id)

      assert row.attempt == 3
      assert_scheduled_between(row.scheduled_at, before_run, after_run, 432_000, 528_000)
    end

    test "doesn't run a job again before its wait is over", %{run_lock: run_lock} do
      job = fresh_job(:raise)

      assert process(Module3, job.id, run_lock) == :failed

      assert queued(Module3, MapSet.new(), 5) == []
      assert process(Module3, job.id, run_lock) == :taken
      assert EntityOperations.get(Module3, job.id).attempt == 1
    end

    test "runs a job waiting for a retry once its wait is over", %{run_lock: run_lock} do
      job = fresh_job(:raise)

      assert process(Module3, job.id, run_lock) == :failed

      set_scheduled_at(Module3, job.id, DateTime.add(DateTime.utc_now(), -1))

      assert [%{id: id}] = queued(Module3, MapSet.new(), 5)
      assert id == job.id
      assert process(Module3, job.id, run_lock) == :failed
      assert EntityOperations.get(Module3, job.id).attempt == 2
    end

    test "clears the error of an earlier attempt when the job ends done", %{run_lock: run_lock} do
      job = fresh_job(:ok)

      :ok = EntityOperations.update(Module3, job.id, %{attempt: 1, error: "earlier"})

      assert process(Module3, job.id, run_lock) == :done

      row = EntityOperations.get(Module3, job.id)

      assert row.status == :done
      assert row.error == nil
    end

    # A run that lost its lock can be swept back into the queue and claimed again while it is still
    # going, so the row reads running under a newer attempt when the old run comes to record.
    test "leaves the row of a newer attempt alone", %{run_lock: run_lock} do
      job = fresh_job(:superseded)

      assert process(Module3, job.id, run_lock) == :failed

      row = EntityOperations.get(Module3, job.id)

      assert row.status == :running
      assert row.attempt == 2
      assert row.error == nil
    end

    # Deleted and created again under its id, the row counts its attempts from the start, so the
    # old run's number can come round again on a row that isn't its own.
    test "leaves a row created again under the same id alone", %{run_lock: run_lock} do
      job = fresh_job(:recreated)

      assert process(Module3, job.id, run_lock) == :failed

      row = EntityOperations.get(Module3, job.id)

      assert row.outcome == :ok
      assert row.status == :running
      assert row.attempt == 1
      assert row.error == nil
    end

    test "records the outcome of a run whose due time was moved meanwhile", %{run_lock: run_lock} do
      job = fresh_job(:rescheduled)

      assert process(Module3, job.id, run_lock) == :done
      assert EntityOperations.get(Module3, job.id).status == :done
    end

    test "skips a job another worker has claimed", %{run_lock: run_lock} do
      job = job(:ok)

      assert {:claimed, _job} = claim(Module3, job.id, run_lock)
      assert process(Module3, job.id, run_lock) == :taken
      assert EntityOperations.get(Module3, job.id).status == :running
    end

    test "gives up the run lock once the job is done", %{run_lock: run_lock} do
      job = job(:ok)

      assert process(Module3, job.id, run_lock) == :done
      assert lock_free?(job)
    end

    test "gives up the run lock once the job has failed", %{run_lock: run_lock} do
      job = job(:raise)

      assert process(Module3, job.id, run_lock) == :failed
      assert lock_free?(job)
    end

    # The lock is the claim's, which process did not make - giving it up would leave a run in
    # progress looking abandoned.
    test "keeps the run lock of a job another claim holds", %{run_lock: run_lock} do
      job = job(:ok)

      assert {:claimed, _job} = claim(Module3, job.id, run_lock)
      assert process(Module3, job.id, run_lock) == :taken

      refute lock_free?(job)
    end

    # Another node's sweep failed the row while run/1 ran - its lock was lost mid-run, so the run
    # looked abandoned - and that verdict is what the row keeps.
    test "keeps the failure a sweep recorded while the job ran", %{run_lock: run_lock} do
      job = job(:swept)

      assert process(Module3, job.id, run_lock) == :done

      row = EntityOperations.get(Module3, job.id)

      assert row.status == :failed
      assert row.error == "swept"
      assert lock_free?(job)
    end

    # With attempts left, so a failure recorded on the row would put it back in the queue.
    for {outcome, answer} <- [cancelled_error: :failed, cancelled_ok: :done] do
      test "leaves a job cancelled while it ran cancelled when the run ends #{answer}", %{
        run_lock: run_lock
      } do
        job = fresh_job(unquote(outcome))

        :ok = EntityOperations.update(Module3, job.id, %{error: "earlier"})

        assert process(Module3, job.id, run_lock) == unquote(answer)

        row = EntityOperations.get(Module3, job.id)

        assert row.status == :cancelled
        assert row.attempt == 1
        assert row.error == "earlier"
        assert row.scheduled_at == job.scheduled_at
        assert lock_free?(job)
      end
    end

    test "records nothing for a job whose row is gone", %{run_lock: run_lock} do
      job = job(:delete_self)

      assert process(Module3, job.id, run_lock) == :done

      assert EntityOperations.get(Module3, job.id) == nil
      assert lock_free?(job)
    end

    test "records the outcome outside the creating user's authority", %{run_lock: run_lock} do
      user = create_user("recorder@example.com")
      job = job(:ok, user)

      # Module3 grants nobody an update, so an outcome written as the creating user would be
      # denied - which is what makes this an assertion about whose write it is.
      assert as_user(user, fn -> process(Module3, job.id, run_lock) end) == :done
      assert EntityOperations.get(Module3, job.id).status == :done
    end

    test "records the outcome as the framework's own write", %{run_lock: run_lock} do
      user = create_user("framework-recorder@example.com")
      job = job(:create_allowed_row, user)

      assert process(Module3, job.id, run_lock) == :done

      # The create, the attempt count the helper sets, the claim and the outcome.
      assert oplog_authorities(job.id) == [
               {"trust", user.id},
               {"framework", nil},
               {"framework", nil},
               {"framework", nil}
             ]
    end

    test "records the job and its attempt for a row its code writes", %{run_lock: run_lock} do
      job = fresh_job(:create_row)

      assert process(Module3, job.id, run_lock) == :done
      assert [entity] = DB.read(Entity2)
      assert oplog_jobs(entity.id) == [{"Hologram.Test.Fixtures.Job.Module3", job.id, 1}]
    end

    test "records the attempt of a retried job", %{run_lock: run_lock} do
      job = fresh_job(:raise)

      assert process(Module3, job.id, run_lock) == :failed

      :ok =
        EntityOperations.update(Module3, job.id, %{
          outcome: :create_row,
          scheduled_at: DateTime.add(DateTime.utc_now(), -1)
        })

      assert process(Module3, job.id, run_lock) == :done
      assert [entity] = DB.read(Entity2)
      assert oplog_jobs(entity.id) == [{"Hologram.Test.Fixtures.Job.Module3", job.id, 2}]
    end

    test "records the running job for a job its code creates", %{run_lock: run_lock} do
      job = fresh_job(:create_next)

      assert process(Module3, job.id, run_lock) == :done
      assert [next_job] = DB.read(Module1)
      assert oplog_jobs(next_job.id) == [{"Hologram.Test.Fixtures.Job.Module3", job.id, 1}]

      # The next job's own run leaves its row to Hologram, which names no job.
      assert process(Module1, next_job.id, run_lock) == :done

      assert oplog_jobs(next_job.id) == [
               {"Hologram.Test.Fixtures.Job.Module3", job.id, 1},
               nil,
               nil
             ]
    end

    test "records the job for the role a create in its code grants", %{run_lock: run_lock} do
      user = create_user("granting-writer@example.com")
      job = fresh_job(:create_granting_row, user)

      assert process(Module3, job.id, run_lock) == :done

      assert oplog_writes_of(job) == [
               {"create", "Hologram.Test.Fixtures.Entity.Module13"},
               {"create", "Hologram.Auth.RoleGrant"}
             ]
    end

    for {outcome, answer} <- [ok: :done, raise: :failed] do
      test "records no job for its own updates of a job that ends #{answer}", %{
        run_lock: run_lock
      } do
        job = fresh_job(unquote(outcome))

        assert process(Module3, job.id, run_lock) == unquote(answer)

        # The create, the claim and the outcome.
        assert oplog_jobs(job.id) == [nil, nil, nil]
      end
    end
  end

  describe "job_types/0" do
    test "returns the model's job types alone, in module order" do
      job_types = job_types()

      assert Module1 in job_types
      assert Module3 in job_types
      refute Entity2 in job_types
      assert job_types == Enum.sort(job_types)
    end
  end

  describe "lock_name/2" do
    # A browser picks the id of a row it creates, so two job types can hold one id - and two runs
    # sharing a lock would stack on one session, where the release for one frees the other's.
    test "names the run locks of two job types' jobs with one id apart" do
      id = Entity.generate_id()

      assert lock_name(Module1, id) != lock_name(Module3, id)
    end

    test "names a job's run lock the same way every time" do
      assert lock_name(Module1, "0350sGF52T0oVNH9XZLF5z") ==
               "Hologram.Test.Fixtures.Job.Module1:0350sGF52T0oVNH9XZLF5z"
    end
  end

  # Runs the function on the test's sandboxed connection in a Task a session started, the way a
  # worker started by a process working for a session runs.
  defp in_session_task(fun) do
    test_pid = self()
    user = create_user("runner_session_task@example.com")

    Context.with_actor(user.id, fn ->
      fn ->
        :ok = DBConnection.Ownership.ownership_allow(DB.pool_name(), test_pid, self(), [])
        Connection.enter_sandbox()

        fun.()
      end
      |> Task.async()
      |> Task.await()
    end)
  end

  describe "queued/3" do
    # Each job is made due a second before the one created before it, an order no insertion order
    # could produce by accident.
    defp jobs_oldest_first(count) do
      for index <- 1..count do
        job = job(:ok)
        set_scheduled_at(Module3, job.id, DateTime.add(~U[2026-01-01 00:00:00.000000Z], -index))

        job
      end
      |> Enum.reverse()
      |> Enum.map(& &1.id)
    end

    defp queued_ids(skip_ids, count) do
      Module3
      |> queued(MapSet.new(skip_ids), count)
      |> Enum.map(& &1.id)
    end

    test "answers the longest due queued jobs of the type, longest due first" do
      [first, second, _third] = jobs_oldest_first(3)

      assert queued_ids([], 2) == [first, second]
    end

    # A browser's clock can be set as far back as it likes, and created_at is what it says.
    test "doesn't let a job with a backdated creation time jump the queue" do
      [first, second] = jobs_oldest_first(2)

      set_created_at(Module3, second, ~U[2000-01-01 00:00:00.000000Z])

      assert queued_ids([], 2) == [first, second]
    end

    test "leaves out queued jobs that aren't due yet" do
      [waiting, due] = jobs_oldest_first(2)

      set_scheduled_at(Module3, waiting, DateTime.add(DateTime.utc_now(), 1, :hour))

      assert queued_ids([], 5) == [due]
    end

    test "answers only jobs of the given type" do
      Job.create!(Module1)
      [job_id] = jobs_oldest_first(1)

      assert queued_ids([], 5) == [job_id]
    end

    test "leaves out jobs that are not queued" do
      [running, done, cancelled, queued] = jobs_oldest_first(4)

      :ok = EntityOperations.update(Module3, running, %{status: :running})
      :ok = EntityOperations.update(Module3, done, %{status: :done})
      :ok = EntityOperations.update(Module3, cancelled, %{status: :cancelled})

      assert queued_ids([], 5) == [queued]
    end

    test "leaves out the given ids, and still answers the count" do
      [first, second, third, fourth] = jobs_oldest_first(4)

      assert queued_ids([first, third], 2) == [second, fourth]
    end

    test "answers nothing when nothing is queued" do
      assert queued(Module3, MapSet.new(), 5) == []
    end

    test "answers nothing for a count of 0" do
      jobs_oldest_first(1)

      assert queued(Module3, MapSet.new(), 0) == []
    end

    test "reads the queue from a process a session started" do
      [job_id] = jobs_oldest_first(1)

      assert in_session_task(fn -> queued_ids([], 5) end) == [job_id]
    end
  end

  describe "retry_delay_ms/1" do
    for {attempt, delay_ms} <- [
          {1, 30_000},
          {2, 120_000},
          {3, 480_000},
          {4, 1_920_000},
          {5, 7_680_000},
          {6, 21_600_000},
          {9, 21_600_000},
          {1_000, 21_600_000}
        ] do
      test "waits within 10% of #{delay_ms} ms after attempt #{attempt}" do
        delays = for _try <- 1..200, do: retry_delay_ms(unquote(attempt))

        assert Enum.min(delays) >= unquote(delay_ms) - div(unquote(delay_ms), 10)
        assert Enum.max(delays) <= unquote(delay_ms) + div(unquote(delay_ms), 10)
        assert length(Enum.uniq(delays)) > 1
      end
    end

    # A row running from before attempts were counted.
    test "waits as after the first attempt for an attempt count of 0" do
      assert retry_delay_ms(0) in 27_000..33_000
    end
  end

  describe "time_out/3" do
    test "fails a job on its last attempt, saying it passed its limit" do
      job = abandoned_job()

      before_failure = DateTime.utc_now()
      assert time_out(Module1, job.id, 5_000) == :ok

      row = EntityOperations.get(Module1, job.id)

      assert row.status == :failed
      assert row.error =~ "the run passed its time limit of 5000 ms and was killed"
      assert_between(row.ended_at, before_failure, DateTime.utc_now())
    end

    test "puts a job with attempts left back to wait" do
      job = fresh_job(:ok)

      :ok = EntityOperations.update(Module3, job.id, %{attempt: 1, status: :running})

      assert time_out(Module3, job.id, 5_000) == :ok

      row = EntityOperations.get(Module3, job.id)

      assert row.status == :queued
      assert row.attempt == 1
      assert row.ended_at == nil
      assert row.error =~ "the run passed its time limit of 5000 ms and was killed"
      assert DateTime.compare(row.scheduled_at, DateTime.utc_now()) == :gt
    end

    test "leaves a job whose outcome was recorded before the kill landed" do
      job = abandoned_job()

      :ok = EntityOperations.update(Module1, job.id, %{status: :done})

      assert time_out(Module1, job.id, 5_000) == :ok

      row = EntityOperations.get(Module1, job.id)

      assert row.status == :done
      assert row.error == nil
    end

    test "leaves a job cancelled before the kill landed" do
      job = abandoned_job()

      :ok = EntityOperations.update(Module1, job.id, %{status: :cancelled})

      assert time_out(Module1, job.id, 5_000) == :ok

      row = EntityOperations.get(Module1, job.id)

      assert row.status == :cancelled
      assert row.error == nil
    end

    # Swept and claimed again on another node, between the kill and this write.
    test "leaves a job another worker's run holds the lock of", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      assert {:claimed, _job} = claim(Module1, job.id, run_lock)
      assert time_out(Module1, job.id, 5_000) == :ok

      row = EntityOperations.get(Module1, job.id)

      assert row.status == :running
      assert row.error == nil
    end

    test "leaves a job that is gone" do
      assert time_out(Module1, Entity.generate_id(), 5_000) == :ok
    end

    test "records the failure as the framework's own write" do
      job = abandoned_job()

      assert time_out(Module1, job.id, 5_000) == :ok

      # The create, the update leaving it running and the failure.
      assert oplog_authorities(job.id) == [
               {"outside_session", nil},
               {"framework", nil},
               {"framework", nil}
             ]
    end
  end

  describe "sweep/2" do
    # Running with no lock held, the way a node that stopped mid-run leaves it, on its last attempt.
    defp abandoned_job do
      job = Job.create!(Module1)
      :ok = EntityOperations.update(Module1, job.id, %{attempt: 1, status: :running})

      job
    end

    test "puts a job cut short with attempts left back to wait" do
      job = fresh_job(:ok)
      :ok = EntityOperations.update(Module3, job.id, %{attempt: 1, status: :running})

      before_sweep = DateTime.utc_now()
      assert sweep([Module3], MapSet.new()) == :ok
      after_sweep = DateTime.utc_now()

      row = EntityOperations.get(Module3, job.id)

      assert row.status == :queued
      assert row.attempt == 1
      assert row.ended_at == nil
      assert row.error =~ "the run was cut short before its outcome was recorded"
      assert_scheduled_between(row.scheduled_at, before_sweep, after_sweep, 27_000, 33_000)
    end

    test "sweeps from a process a session started" do
      job = abandoned_job()

      assert in_session_task(fn -> sweep([Module1], MapSet.new()) end) == :ok
      assert EntityOperations.get(Module1, job.id).status == :failed
    end

    test "fails a running job whose run lock nobody holds" do
      job = abandoned_job()

      before_failure = DateTime.utc_now()
      assert sweep([Module1], MapSet.new()) == :ok

      row = EntityOperations.get(Module1, job.id)

      assert row.status == :failed
      assert row.error =~ "the run was cut short before its outcome was recorded"
      assert_between(row.ended_at, before_failure, DateTime.utc_now())
    end

    # The sandbox keeps one transaction open for the whole test, so the first sweep's lock on the
    # job is still held by this session when the second one looks.
    test "doesn't take a lock its own session holds for another run's" do
      job = fresh_job(:ok)

      :ok = EntityOperations.update(Module3, job.id, %{attempt: 1, status: :running})

      assert sweep([Module3], MapSet.new()) == :ok
      assert EntityOperations.get(Module3, job.id).status == :queued

      :ok =
        EntityOperations.update(Module3, job.id, %{
          attempt: Job.options(Module3)[:max_attempts],
          status: :running
        })

      assert sweep([Module3], MapSet.new()) == :ok
      assert EntityOperations.get(Module3, job.id).status == :failed
    end

    test "leaves a running job whose run lock another session holds", %{run_lock: run_lock} do
      job = Job.create!(Module1)

      assert {:claimed, _job} = claim(Module1, job.id, run_lock)
      assert sweep([Module1], MapSet.new()) == :ok

      assert EntityOperations.get(Module1, job.id).status == :running
    end

    test "leaves a running job whose id it is given" do
      job = abandoned_job()

      assert sweep([Module1], MapSet.new([job.id])) == :ok

      assert EntityOperations.get(Module1, job.id).status == :running
    end

    test "leaves queued jobs" do
      job = Job.create!(Module1)

      assert sweep([Module1], MapSet.new()) == :ok

      assert EntityOperations.get(Module1, job.id).status == :queued
    end

    test "leaves cancelled jobs" do
      job = abandoned_job()

      :ok = EntityOperations.update(Module1, job.id, %{status: :cancelled})

      assert sweep([Module1], MapSet.new()) == :ok

      row = EntityOperations.get(Module1, job.id)

      assert row.status == :cancelled
      assert row.error == nil
    end

    test "sweeps every type it is given" do
      module_1_job = abandoned_job()
      module_3_job = job(:ok)

      :ok =
        EntityOperations.update(Module3, module_3_job.id, %{
          attempt: Job.options(Module3)[:max_attempts],
          status: :running
        })

      assert sweep([Module1, Module3], MapSet.new()) == :ok

      assert EntityOperations.get(Module1, module_1_job.id).status == :failed
      assert EntityOperations.get(Module3, module_3_job.id).status == :failed
    end

    test "records the failure as the framework's own write" do
      job = abandoned_job()

      assert sweep([Module1], MapSet.new()) == :ok

      # The create, the update leaving it running and the failure.
      assert oplog_authorities(job.id) == [
               {"outside_session", nil},
               {"framework", nil},
               {"framework", nil}
             ]
    end
  end
end
