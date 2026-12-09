defmodule Hologram.JobCancelTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.Job, only: [cancel: 1, cancel: 2]
  import Hologram.Query, only: [trust: 1]
  import Hologram.Test, only: [as_user: 2]

  alias Hologram.AccessDeniedError
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.Entity
  alias Hologram.Job
  alias Hologram.Job.Ref
  alias Hologram.MisuseError
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Job.Module1
  alias Hologram.Test.Fixtures.Job.Module2
  alias Hologram.Test.Fixtures.Job.Module4
  alias Hologram.Test.Fixtures.Job.Module5

  # What a failed attempt with retries left leaves on a row.
  @retry_wait %{
    attempt: 2,
    error: "boom",
    node: "my_node@my_host",
    scheduled_at: ~U[2040-01-02 03:04:05.000000Z],
    started_at: ~U[2025-01-02 03:04:05.000000Z]
  }

  defp create_user(email) do
    %{email: email}
    |> Module14.new()
    |> DB.create!()
  end

  # A job whose rules let the given user, and nobody else, cancel it.
  defp job_of(user, changes \\ %{}) do
    job = as_user(user, fn -> Job.create!(Module5) end)
    put_changes(job, changes)

    job
  end

  defp job_with(changes) do
    job = Job.create!(Module1)
    put_changes(job, changes)

    job
  end

  defp last_oplog_entry(entity_id) do
    entity_id
    |> entity_oplog_authorities()
    |> List.last()
  end

  defp last_oplog_job(entity_id) do
    {:ok, %{rows: [job]}} =
      Connection.query(
        ~s|SELECT "job_type", "job_id", "job_attempt" FROM "hologram_system"."oplog" | <>
          ~s|WHERE "entity_id" = $1 ORDER BY "seq" DESC LIMIT 1|,
        [Codec.encode(entity_id, :id)]
      )

    job
  end

  defp put_changes(_job, changes) when changes == %{}, do: :ok

  defp put_changes(%job_type{id: id}, changes) do
    :ok = EntityOperations.update(job_type, id, changes)
  end

  defp reload(%job_type{id: id}), do: EntityOperations.get(job_type, id)

  defp refusal(%job_type{id: id}), do: "not allowed to cancel #{inspect(job_type)} #{inspect(id)}"

  describe "cancel/1" do
    test "cancels a job waiting for its first run" do
      job = job_with(%{})
      before_cancel = DateTime.utc_now()

      assert cancel(job) == :ok

      row = reload(job)

      assert %{attempt: 0, error: nil, node: nil, started_at: nil, status: :cancelled} = row
      assert row.scheduled_at == job.scheduled_at
      assert DateTime.compare(row.ended_at, before_cancel) != :lt
      assert DateTime.compare(row.ended_at, DateTime.utc_now()) != :gt
    end

    test "cancels a job waiting for a retry, keeping what its attempts left" do
      job = job_with(@retry_wait)

      assert cancel(job) == :ok

      row = reload(job)

      assert %{ended_at: %DateTime{}, status: :cancelled} = row
      assert Map.take(row, Map.keys(@retry_wait)) == @retry_wait
    end

    test "cancels a running job, keeping its attempt" do
      changes = Map.put(@retry_wait, :status, :running)
      job = job_with(changes)

      assert cancel(job) == :ok

      row = reload(job)

      assert %{ended_at: %DateTime{}, status: :cancelled} = row
      assert Map.take(row, Map.keys(@retry_wait)) == @retry_wait
    end

    test "records the server's time as both of the cancel's times" do
      job = job_with(%{})

      assert cancel(job) == :ok

      {:ok, %{rows: [times]}} =
        Connection.query(
          ~s|SELECT "written_at", "server_written_at" FROM "hologram_system"."oplog" | <>
            ~s|WHERE "entity_id" = $1 ORDER BY "seq" DESC LIMIT 1|,
          [Codec.encode(job.id, :id)]
        )

      now = reload(job).server_updated_at

      assert times == [now, now]
    end

    test "records the job whose code cancels, and none for a cancel outside a job" do
      cancelling_job = job_with(%{})
      cancelled_in_job = job_with(%{})
      cancelled_outside = job_with(%{})

      ref = %{attempt: 1, id: cancelling_job.id, type: cancelling_job.__struct__}

      assert Ref.with_ref(ref, fn -> cancel(cancelled_in_job) end) == :ok
      assert cancel(cancelled_outside) == :ok

      assert last_oplog_job(cancelled_in_job.id) == [
               inspect(cancelling_job.__struct__),
               Codec.encode(cancelling_job.id, :id),
               1
             ]

      assert last_oplog_job(cancelled_outside.id) == [nil, nil, nil]
    end

    test "keeps who the job runs as" do
      user = create_user("kept-actor@example.com")
      job = job_of(user)

      assert cancel(job) == :ok
      assert %{actor_kind: :user, status: :cancelled} = row = reload(job)
      assert row.actor_id == user.id
    end

    for status <- [:done, :failed, :cancelled] do
      test "leaves a #{status} job as it is" do
        job = job_with(%{ended_at: ~U[2025-01-02 03:04:05.000000Z], status: unquote(status)})
        row = reload(job)
        entries = entity_oplog_authorities(job.id)

        assert cancel(job) == :ok

        assert reload(job) == row
        assert entity_oplog_authorities(job.id) == entries
      end
    end

    test "goes by the status of the row, not of the struct in hand" do
      job = job_with(%{status: :done})

      assert job.status == :queued
      assert cancel(job) == :ok
      assert reload(job).status == :done
    end

    test "is a no-op for an id naming no row" do
      user = create_user("ghost@example.com")
      job = %{Module5.new() | id: Entity.generate_id()}

      assert cancel(job) == :ok
      assert as_user(user, fn -> cancel(job) end) == :ok
    end

    test "lets a user the rules allow cancel" do
      user = create_user("canceller@example.com")
      job = job_of(user)

      assert as_user(user, fn -> cancel(job) end) == :ok
      assert reload(job).status == :cancelled
    end

    test "refuses a user the rules don't allow to cancel" do
      owner = create_user("owner@example.com")
      other = create_user("other@example.com")
      job = job_of(owner)

      assert_error AccessDeniedError, refusal(job), fn ->
        as_user(other, fn -> cancel(job) end)
      end

      assert reload(job).status == :queued
    end

    test "refuses a user the rules don't allow to cancel when the job has ended" do
      owner = create_user("ended-owner@example.com")
      other = create_user("ended-other@example.com")
      job = job_of(owner, %{status: :done})

      assert_error AccessDeniedError, refusal(job), fn ->
        as_user(other, fn -> cancel(job) end)
      end
    end

    test "evaluates the rules against the row as it stands, not the struct in hand" do
      owner = create_user("row-owner@example.com")
      other = create_user("row-other@example.com")
      job = job_of(owner)

      assert_error AccessDeniedError, refusal(job), fn ->
        as_user(other, fn -> cancel(%{job | actor_id: other.id}) end)
      end
    end

    test "refuses a signed-out visitor no rule allows to cancel" do
      job = job_of(create_user("visited@example.com"))

      assert_error AccessDeniedError, refusal(job), fn ->
        as_user(nil, fn -> cancel(job) end)
      end

      assert reload(job).status == :queued
    end

    test "refuses a session for a job type with no cancel rule" do
      user = create_user("undeclared@example.com")
      job = job_with(%{})

      assert_error AccessDeniedError, refusal(job), fn ->
        as_user(user, fn -> cancel(job) end)
      end
    end

    test "refuses a session for a job type with no allow lines" do
      user = create_user("no-lines@example.com")
      job = Job.create!(Module2)

      assert_error AccessDeniedError, refusal(job), fn ->
        as_user(user, fn -> cancel(job) end)
      end
    end

    test "goes by the cancel rule, not the delete one" do
      user = create_user("not-deleter@example.com")
      job = job_of(user)

      assert_error AccessDeniedError, ~r/^not allowed to delete/, fn ->
        as_user(user, fn -> DB.delete(job) end)
      end

      assert as_user(user, fn -> cancel(job) end) == :ok

      deletable_job = as_user(user, fn -> Job.create!(Module4) end)

      assert_error AccessDeniedError, refusal(deletable_job), fn ->
        as_user(user, fn -> cancel(deletable_job) end)
      end

      assert as_user(user, fn -> DB.delete(deletable_job) end) == :ok
    end

    test "goes past the rules with a trust claim" do
      user = create_user("truster@example.com")
      job = Job.create!(Module2)

      assert as_user(user, fn ->
               job
               |> trust()
               |> cancel()
             end) == :ok

      assert reload(job).status == :cancelled
      assert last_oplog_entry(job.id) == {"update", "trust", user.id}
    end

    test "records the rules and the user" do
      user = create_user("recorded@example.com")
      job = job_of(user)

      assert as_user(user, fn -> cancel(job) end) == :ok
      assert last_oplog_entry(job.id) == {"update", "rules", user.id}
    end

    test "records outside_session outside a session" do
      job = job_with(%{})

      assert cancel(job) == :ok
      assert last_oplog_entry(job.id) == {"update", "outside_session", nil}
    end

    test "is undone by a transaction that rolls back" do
      job = job_with(%{})

      assert DB.transaction(fn ->
               :ok = cancel(job)
               assert reload(job).status == :cancelled

               DB.rollback(:changed_my_mind)
             end) == {:error, :changed_my_mind}

      assert %{ended_at: nil, status: :queued} = reload(job)
    end

    test "raises on a struct that is not a job" do
      expected_msg =
        "Hologram.Test.Fixtures.Entity.Module14 is not a job type - Job.cancel takes a module defined with use Hologram.Job"

      assert_error MisuseError, expected_msg, fn -> cancel(Module14.new()) end
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      job = job_with(%{})

      assert_checkout_refused(fn -> cancel(job) end)
    end
  end

  describe "cancel/2" do
    test "cancels the job with the given id" do
      job = job_with(%{})
      other_job = job_with(%{})

      assert cancel(Module1, job.id) == :ok

      assert %{ended_at: %DateTime{}, status: :cancelled} = reload(job)
      assert reload(other_job).status == :queued
    end

    test "leaves a job that has ended as it is" do
      job = job_with(%{status: :done})
      row = reload(job)

      assert cancel(Module1, job.id) == :ok
      assert reload(job) == row
    end

    test "is a no-op for an id naming no row" do
      user = create_user("id-ghost@example.com")
      id = Entity.generate_id()

      assert cancel(Module5, id) == :ok
      assert as_user(user, fn -> cancel(Module5, id) end) == :ok
    end

    test "lets a user the rules allow cancel" do
      user = create_user("id-canceller@example.com")
      job = job_of(user)

      assert as_user(user, fn -> cancel(Module5, job.id) end) == :ok
      assert reload(job).status == :cancelled
      assert last_oplog_entry(job.id) == {"update", "rules", user.id}
    end

    test "refuses a user the rules don't allow to cancel" do
      owner = create_user("id-owner@example.com")
      other = create_user("id-other@example.com")
      job = job_of(owner)

      assert_error AccessDeniedError, refusal(job), fn ->
        as_user(other, fn -> cancel(Module5, job.id) end)
      end

      assert reload(job).status == :queued
    end

    test "raises on a module that is not a job type" do
      expected_msg =
        "Hologram.Test.Fixtures.Entity.Module14 is not a job type - Job.cancel takes a module defined with use Hologram.Job"

      assert_error MisuseError, expected_msg, fn -> cancel(Module14, Entity.generate_id()) end
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      assert_checkout_refused(fn -> cancel(Module1, Entity.generate_id()) end)
    end
  end
end
