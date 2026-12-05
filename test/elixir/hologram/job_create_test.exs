defmodule Hologram.JobCreateTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.Job, only: [create: 1, create: 2, create: 3, create!: 1, create!: 2, create!: 3]
  import Hologram.Query, only: [filter: 2]
  import Hologram.Test, only: [as_user: 2]

  alias Hologram.AccessDeniedError
  alias Hologram.Auth.Context
  alias Hologram.DatabaseError
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.Entity
  alias Hologram.Entity.ServerOnly
  alias Hologram.MisuseError
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Job.Module1
  alias Hologram.Test.Fixtures.Job.Module2
  alias Hologram.Test.Fixtures.Job.Module3
  alias Hologram.Test.Fixtures.Job.Module4
  alias Hologram.WriteError

  @placeholder %ServerOnly{__meta__: %{field: :token}}

  # Built at run time rather than written as a literal: the clauses of the option parser make a
  # literal the type checker refuses at the call site, which is the point of them - what these two
  # tests exercise is the raise that answers options a program computed. Mapped over a list rather
  # than taken from a map, because a map's atom keys come out in the order the atoms were created,
  # which differs between runs.
  defp computed_opts(opts) do
    Enum.map(opts, & &1)
  end

  defp create_user(email) do
    %{email: email}
    |> Module14.new()
    |> DB.create!()
  end

  defp job_ids(query) do
    query
    |> DB.read()
    |> Enum.map(& &1.id)
  end

  defp oplog_authorities(entity_id) do
    statement =
      ~s|SELECT "authority", "actor_id" FROM "hologram_system"."oplog" WHERE "entity_id" = $1|

    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(statement, [Codec.encode(entity_id, :id)])

    Enum.map(rows, fn [authority, actor_id] -> {authority, Codec.decode(actor_id, :id)} end)
  end

  describe "create/3" do
    test "writes the job queued" do
      assert {:ok, job} = create(Module1)

      assert job.status == :queued
      assert job.error == nil
      assert DB.read(Module1, job.id).status == :queued
    end

    test "applies the given values" do
      assert {:ok, job} = create(Module3, outcome: :ok)

      assert job.outcome == :ok
      assert DB.read(Module3, job.id).outcome == :ok
    end

    test "stamps the acting user" do
      user = create_user("enqueuer@example.com")

      assert {:ok, job} = as_user(user, fn -> create(Module1) end)
      assert job.actor_id == user.id
    end

    test "stamps no actor without an acting user" do
      assert {:ok, job} = create(Module1)
      assert job.actor_id == nil
    end

    test "marks a job created with no session to run as the server" do
      assert {:ok, job} = create(Module1)

      assert job.actor_kind == :server
      assert DB.read(Module1, job.id).actor_kind == :server
    end

    test "marks a trust claim from a signed-out session to run as the server" do
      assert {:ok, job} = as_user(nil, fn -> create(Module1, %{}, trust: true) end)

      assert job.actor_id == nil
      assert job.actor_kind == :server
    end

    test "marks a trust claim under a user id no user entity can have to run as the server" do
      assert {:ok, job} = as_user(7, fn -> create(Module1, %{}, trust: true) end)

      assert job.actor_id == nil
      assert job.actor_kind == :server
    end

    test "marks a signed-out visitor's job to run as a visitor" do
      assert {:ok, job} = as_user(nil, fn -> create(Module1) end)

      assert job.actor_id == nil
      assert job.actor_kind == :visitor
      assert DB.read(Module1, job.id).actor_kind == :visitor
    end

    test "marks a job under a user id no user entity can have to run as a visitor" do
      assert {:ok, job} = as_user(7, fn -> create(Module1) end)

      assert job.actor_id == nil
      assert job.actor_kind == :visitor
    end

    test "marks a signed-in user's job to run as that user" do
      user = create_user("marked@example.com")

      assert {:ok, job} = as_user(user, fn -> create(Module1) end)

      assert job.actor_kind == :user
    end

    test "returns the violation of an acting user whose own row is gone" do
      user_id = Entity.generate_id()

      assert as_user(user_id, fn -> create(Module1) end) == {:error, %{actor_id: [:not_found]}}

      assert as_user(user_id, fn -> create(Module1, %{}, trust: true) end) ==
               {:error, %{actor_id: [:not_found]}}

      assert DB.read(Module1) == []
    end

    test "marks a signed-in user's trust claim to run as that user" do
      user = create_user("marked-trust@example.com")

      assert {:ok, job} = as_user(user, fn -> create(Module1, %{}, trust: true) end)

      assert job.actor_id == user.id
      assert job.actor_kind == :user
    end

    test "answers a filter on who the job runs as" do
      user = create_user("filtered@example.com")

      {:ok, user_job} = as_user(user, fn -> create(Module1) end)
      {:ok, visitor_job} = as_user(nil, fn -> create(Module1) end)
      {:ok, server_job} = create(Module1)

      assert job_ids(filter(Module1, actor_kind == :user)) == [user_job.id]
      assert job_ids(filter(Module1, actor_kind == :visitor)) == [visitor_job.id]
      assert job_ids(filter(Module1, actor_kind == :server)) == [server_job.id]
    end

    test "evaluates a rule on who the job runs as against the stamped value" do
      user = create_user("ruled@example.com")

      assert {:ok, %{actor_kind: :user}} = as_user(user, fn -> create(Module4) end)

      assert_error AccessDeniedError, ~r/^not allowed to create/, fn ->
        as_user(nil, fn -> create(Module4) end)
      end
    end

    test "leaves the jobs a rule on who they run as refuses out of a read" do
      user = create_user("rule-reader@example.com")

      {:ok, job} = as_user(user, fn -> create(Module4) end)
      {:ok, _server_job} = create(Module4)

      assert [%{id: job_id}] = as_user(user, fn -> DB.read(Module4) end)
      assert job_id == job.id
    end

    test "starts with no attempts" do
      assert {:ok, job} = create(Module1)

      assert job.attempt == 0
      assert DB.read(Module1, job.id).attempt == 0
    end

    test "makes the job due from now" do
      before_create = DateTime.utc_now()

      assert {:ok, job} = create(Module1)

      assert DateTime.compare(job.scheduled_at, before_create) != :lt
      assert DateTime.compare(job.scheduled_at, DateTime.utc_now()) != :gt
      assert DB.read(Module1, job.id).scheduled_at == job.scheduled_at
    end

    test "evaluates the write as create for the acting user" do
      user = create_user("refused@example.com")

      expected_msg = ~r/^not allowed to create Hologram.Test.Fixtures.Job.Module3 "/

      assert_error AccessDeniedError, expected_msg, fn ->
        as_user(user, fn -> create(Module3, outcome: :ok) end)
      end

      assert DB.read(Module3) == []
    end

    test "claims the server's authority with the trust option" do
      user = create_user("truster@example.com")

      assert {:ok, job} = as_user(user, fn -> create(Module2, %{}, trust: true) end)
      assert job.actor_id == user.id
      assert DB.read(Module2, job.id) != nil
    end

    test "records trust as the authority of a trust claim in a session" do
      user = create_user("recorded-truster@example.com")

      assert {:ok, job} = as_user(user, fn -> create(Module2, %{}, trust: true) end)
      assert oplog_authorities(job.id) == [{"trust", user.id}]
    end

    test "creates a job type that declares no allow lines without an acting user" do
      assert {:ok, job} = create(Module2)
      assert DB.read(Module2, job.id) != nil
    end

    test "raises on a module that is not a job type" do
      expected_msg =
        "Hologram.Test.Fixtures.Entity.Module14 is not a job type - Job.create takes a module defined with use Hologram.Job"

      assert_error MisuseError, expected_msg, fn -> create(Module14) end
    end

    test "raises on a value of an attribute the framework sets" do
      expected_msg =
        ":status of Hologram.Test.Fixtures.Job.Module1 is set by the framework - a job is enqueued as queued, and the worker records the rest"

      assert_error MisuseError, expected_msg, fn -> create(Module1, status: :done) end
    end

    test "raises on a value of the actor" do
      expected_msg =
        ":actor of Hologram.Test.Fixtures.Job.Module1 is set by the framework - a job is enqueued as queued, and the worker records the rest"

      assert_error MisuseError, expected_msg, fn -> create(Module1, actor: nil) end
    end

    test "raises on a value of the actor's reference" do
      expected_msg =
        ":actor_id of Hologram.Test.Fixtures.Job.Module1 is set by the framework - a job is enqueued as queued, and the worker records the rest"

      assert_error MisuseError, expected_msg, fn ->
        create(Module1, actor_id: Entity.generate_id())
      end
    end

    test "raises on a value of the attempt count" do
      expected_msg =
        ":attempt of Hologram.Test.Fixtures.Job.Module1 is set by the framework - a job is enqueued as queued, and the worker records the rest"

      assert_error MisuseError, expected_msg, fn -> create(Module1, attempt: 5) end
    end

    test "raises on a value of the due time" do
      expected_msg =
        ":scheduled_at of Hologram.Test.Fixtures.Job.Module1 is set by the framework - a job is enqueued as queued, and the worker records the rest"

      assert_error MisuseError, expected_msg, fn ->
        create(Module1, scheduled_at: ~U[2000-01-01 00:00:00Z])
      end
    end

    test "raises on an unknown option" do
      expected_msg = "Job.create takes trust: true as its only option, got: [retry: true]"

      assert_error MisuseError, expected_msg, fn ->
        create(Module1, %{}, computed_opts(retry: true))
      end
    end

    test "raises on claiming an operation" do
      expected_msg = "Job.create takes trust: true as its only option, got: [authorize: :update]"

      assert_error MisuseError, expected_msg, fn ->
        create(Module1, %{}, computed_opts(authorize: :update))
      end
    end

    test "returns the violations of a value the declarations refuse" do
      assert create(Module3, %{}) == {:error, %{outcome: [:required]}}

      assert DB.read(Module3) == []
    end

    test "raises on a job type that declares no allow lines in a signed-out session" do
      expected_msg =
        "cannot create Hologram.Test.Fixtures.Job.Module2 in a session - it declares no allow lines, so no rule can grant the create. Add \"allow :create, ...\" to enqueue it from an action, or create it from server code with trust: true."

      assert_error AccessDeniedError, expected_msg, fn ->
        as_user(nil, fn -> create(Module2) end)
      end

      assert DB.read(Module2) == []
    end

    test "raises on a job type that declares no allow lines under an acting user" do
      user = create_user("blocked@example.com")

      expected_msg =
        "cannot create Hologram.Test.Fixtures.Job.Module2 in a session - it declares no allow lines, so no rule can grant the create. Add \"allow :create, ...\" to enqueue it from an action, or create it from server code with trust: true."

      assert_error AccessDeniedError, expected_msg, fn ->
        as_user(user, fn -> create(Module2) end)
      end

      assert DB.read(Module2) == []
    end

    test "returns the server-only default it wrote outside a render" do
      assert {:ok, %{token: "token-default"}} = create(Module2, label: "a", token: @placeholder)
    end

    test "returns the placeholder for a server-only default it wrote in a render" do
      {:ok, job} = Context.in_render(fn -> create(Module2, label: "a", token: @placeholder) end)

      assert Entity.server_only?(job.error)
      assert Entity.server_only?(job.token)
      assert job.status == :queued
      assert DB.read(Module2, job.id).token == "token-default"
    end

    test "returns the violations in a render" do
      create!(Module2, label: "a")

      assert Context.in_render(fn -> create(Module2, label: "a", token: @placeholder) end) ==
               {:error, %{label: [unique: [:label, :token]], token: [unique: [:label, :token]]}}
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      assert_checkout_refused(fn -> create(Module1) end)
    end

    test "raises DatabaseError with the server's code and whole text" do
      error =
        assert_raise DatabaseError, fn ->
          DB.transaction(fn ->
            {:error, _error} = Connection.query("SELECT 1 / 0")
            create(Module1)
          end)
        end

      assert error.code == :in_failed_sql_transaction

      assert error.message =~
               "ERROR 25P02 (in_failed_sql_transaction) current transaction is aborted, " <>
                 "commands ignored until end of transaction block"
    end
  end

  describe "create!/3" do
    test "returns the written job" do
      job = create!(Module1)

      assert job.status == :queued
      assert DB.read(Module1, job.id) != nil
    end

    test "raises on an acting user whose own row is gone" do
      user_id = Entity.generate_id()

      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Job.Module1:
          * reference :actor_id "#{user_id}" names no existing entity\
        """)

      assert_error WriteError, expected_msg, fn ->
        as_user(user_id, fn -> create!(Module1) end)
      end

      assert_error WriteError, expected_msg, fn ->
        as_user(user_id, fn -> create!(Module1, %{}, trust: true) end)
      end
    end

    test "raises on a value the declarations refuse" do
      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Job.Module3:
          * attribute :outcome is required\
        """)

      assert_error Hologram.WriteError, expected_msg, fn -> create!(Module3, %{}) end
    end

    test "raises on a denial" do
      user = create_user("banged@example.com")

      expected_msg = ~r/^not allowed to create Hologram.Test.Fixtures.Job.Module3 "/

      assert_error AccessDeniedError, expected_msg, fn ->
        as_user(user, fn -> create!(Module3, outcome: :ok) end)
      end
    end

    test "returns the placeholder for a server-only default it wrote in a render" do
      job = Context.in_render(fn -> create!(Module2, label: "a", token: @placeholder) end)

      assert Entity.server_only?(job.token)
    end

    test "raises a write error printing a server-only default outside a render" do
      create!(Module2, label: "a")

      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Job.Module2:
          * key [:label, :token] is already taken (label "a", token "token-default")\
        """)

      assert_error WriteError, expected_msg, fn ->
        create!(Module2, label: "a", token: @placeholder)
      end
    end

    test "raises a write error printing the placeholder for a server-only default in a render" do
      create!(Module2, label: "a")

      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Job.Module2:
          * key [:label, :token] is already taken (label "a", token %Hologram.Entity.ServerOnly{__meta__: %{field: :token}})\
        """)

      assert_error WriteError, expected_msg, fn ->
        Context.in_render(fn -> create!(Module2, label: "a", token: @placeholder) end)
      end
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      assert_checkout_refused(fn -> create!(Module1) end)
    end
  end
end
