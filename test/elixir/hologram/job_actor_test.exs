defmodule Hologram.JobActorTest do
  # async: false - the definitions of derived fields are persistent terms, shared by the whole node.
  # A job's actor read the ways any relationship is: in queries, rules and derived fields, and from
  # the user entity type through an inverse.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.Query
  import Hologram.Test, only: [as_user: 2]

  alias Hologram.AccessDeniedError
  alias Hologram.Auth
  alias Hologram.DB
  alias Hologram.Job
  alias Hologram.Policy.Validator
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Job.Module1
  alias Hologram.Test.Fixtures.Job.Module5
  alias Hologram.Test.Fixtures.Job.Module6
  alias Hologram.Test.Fixtures.Job.Module8

  defp create_job(job_type, user, label \\ nil) do
    as_user(user, fn -> Job.create!(job_type, [label: label], trust: true) end)
  end

  defp create_user(email) do
    %{email: email}
    |> Module14.new()
    |> DB.create!()
  end

  # A visitor's job, which a trust claim can't enqueue, as it makes the job the server's.
  defp create_visitor_job do
    as_user(nil, fn -> Job.create!(Module1) end)
  end

  defp ids(entities), do: Enum.map(entities, & &1.id)

  defp sorted_ids(query) do
    query
    |> DB.read()
    |> ids()
    |> Enum.sort()
  end

  setup do
    put_derived_definitions([Module14, Module5, Module6])

    [alice: create_user("alice@example.com"), bob: create_user("bob@example.com")]
  end

  describe "an include" do
    test "reads the user a job runs as", %{alice: alice} do
      job = create_job(Module5, alice)

      assert [%{id: job_id, actor: actor}] =
               Module5
               |> include(actor)
               |> DB.read()

      assert job_id == job.id
      assert actor.id == alice.id
      assert actor.email == "alice@example.com"
    end

    test "reads no actor of a job that runs as the server or a visitor" do
      server_job = Job.create!(Module1)
      visitor_job = create_visitor_job()

      jobs =
        Module1
        |> include(actor)
        |> DB.read()

      assert Map.new(jobs, &{&1.id, &1.actor}) == %{server_job.id => nil, visitor_job.id => nil}
    end

    test "reads the acting user's own row", %{alice: alice} do
      create_job(Module5, alice)

      assert [%{actor: %{email: "alice@example.com"}}] =
               as_user(alice, fn ->
                 Module5
                 |> include(actor)
                 |> DB.read()
               end)
    end

    test "leaves out an actor the acting user may not read", %{bob: bob} do
      shared = create_user("shared@example.com")
      create_job(Module6, shared)

      assert [job] =
               as_user(bob, fn ->
                 Module6
                 |> include(actor)
                 |> DB.read()
               end)

      assert job.actor_id == shared.id
      assert job.actor == nil
    end

    test "reads the jobs a user enqueued through an inverse", %{alice: alice, bob: bob} do
      job_1 = create_job(Module5, alice)
      job_2 = create_job(Module5, alice)

      create_job(Module5, nil)

      users =
        Module14
        |> include(jobs)
        |> DB.read()

      assert Map.new(users, &{&1.id, Enum.sort(ids(&1.jobs))}) == %{
               alice.id => Enum.sort([job_1.id, job_2.id]),
               bob.id => []
             }
    end

    test "reads the acting user's own jobs through an inverse", %{alice: alice} do
      job = create_job(Module5, alice)

      assert [%{jobs: [%{id: job_id}]}] =
               as_user(alice, fn ->
                 Module14
                 |> include(jobs)
                 |> DB.read()
               end)

      assert job_id == job.id
    end

    test "reads a job's actor under an inverse", %{alice: alice} do
      create_job(Module5, alice)

      assert %{jobs: [%{actor: %{email: "alice@example.com"}}]} =
               Module14
               |> filter(id == ^alice.id)
               |> include(jobs.actor)
               |> one()
               |> DB.read()
    end
  end

  describe "a filter" do
    test "reads the actor's reference", %{alice: alice, bob: bob} do
      job = create_job(Module5, alice)

      create_job(Module5, bob)
      create_job(Module5, nil)

      assert sorted_ids(filter(Module5, actor_id == ^alice.id)) == [job.id]
    end

    test "reads a missing actor" do
      job = Job.create!(Module1)
      create_job(Module5, create_user("other@example.com"))

      assert sorted_ids(filter(Module1, actor_id == nil)) == [job.id]
      assert sorted_ids(filter(Module5, actor_id == nil)) == []
    end

    test "reads an attribute of the actor", %{alice: alice, bob: bob} do
      job = create_job(Module5, alice)

      create_job(Module5, bob)
      create_job(Module5, nil)

      assert sorted_ids(filter(Module5, actor.email == "alice@example.com")) == [job.id]
    end

    test "reads an attribute of the actor as missing without an actor", %{alice: alice} do
      create_job(Module5, alice)
      server_job = create_job(Module5, nil)

      assert sorted_ids(filter(Module5, actor.email == nil)) == [server_job.id]
    end

    test "reads a quantifier over an inverse", %{alice: alice, bob: bob} do
      create_job(Module5, alice, "a")
      create_job(Module5, bob, "b")

      assert sorted_ids(filter(Module14, any(job <- jobs, job.label == "a"))) == [alice.id]
    end

    test "reads the actor from a quantifier over an inverse", %{alice: alice, bob: bob} do
      create_job(Module5, alice)

      query = filter(Module14, any(job <- jobs, job.actor.email == "alice@example.com"))

      assert sorted_ids(query) == [alice.id]
      assert sorted_ids(filter(Module14, none(job <- jobs, job.actor_id != nil))) == [bob.id]
    end
  end

  describe "a derived field" do
    test "reads an attribute of the actor", %{alice: alice, bob: bob} do
      job = create_job(Module5, alice)

      create_job(Module5, bob)

      assert sorted_ids(filter(Module5, actor_email == "alice@example.com")) == [job.id]

      assert [%{actor_email: "alice@example.com"}] =
               Module5
               |> filter(id == ^job.id)
               |> include(actor_email)
               |> DB.read()
    end

    test "is missing on a job with no actor" do
      job = create_job(Module5, nil)

      assert sorted_ids(filter(Module5, actor_email == nil)) == [job.id]

      assert [%{actor_email: nil}] =
               Module5
               |> include(actor_email)
               |> DB.read()
    end

    test "counts a user's jobs through the inverse", %{alice: alice, bob: bob} do
      create_job(Module5, alice)
      create_job(Module5, alice)
      create_job(Module5, nil)

      users =
        Module14
        |> include(job_count)
        |> DB.read()

      assert Map.new(users, &{&1.id, &1.job_count}) == %{alice.id => 2, bob.id => 0}
      assert sorted_ids(filter(Module14, job_count > 1)) == [alice.id]
    end
  end

  describe "a rule" do
    test "passes validation when it reads the actor" do
      assert Validator.validate_model!([Module14, Module5, Module6], []) == :ok
    end

    test "on the actor's reference grants a signed-in user's create", %{alice: alice} do
      assert {:ok, %{actor_id: actor_id}} = as_user(alice, fn -> Job.create(Module5) end)
      assert actor_id == alice.id
    end

    test "on the actor's reference refuses a visitor's create" do
      assert_error AccessDeniedError,
                   ~r/^not allowed to create Hologram\.Test\.Fixtures\.Job\.Module5 "/,
                   fn -> as_user(nil, fn -> Job.create(Module5) end) end
    end

    test "on the actor's reference leaves other users' jobs out of a read", %{
      alice: alice,
      bob: bob
    } do
      job = create_job(Module5, alice)

      create_job(Module5, bob)
      create_job(Module5, nil)

      assert as_user(alice, fn -> sorted_ids(Module5) end) == [job.id]
    end

    test "on the actor's reference gives a visitor no job, not even one with no actor", %{
      alice: alice
    } do
      create_job(Module5, alice)
      create_job(Module5, nil)

      assert as_user(nil, fn -> sorted_ids(Module5) end) == []
    end

    test "on the actor's reference answers can?", %{alice: alice, bob: bob} do
      job = create_job(Module5, alice)

      assert Auth.can?(alice, :read, job)
      refute Auth.can?(bob, :read, job)
      refute Auth.can?(nil, :read, job)
    end

    test "on signed_in() grants a user's create and refuses a visitor's", %{alice: alice} do
      assert {:ok, %{actor_id: actor_id}} = as_user(alice, fn -> Job.create(Module8) end)
      assert actor_id == alice.id

      assert_error AccessDeniedError,
                   ~r/^not allowed to create Hologram\.Test\.Fixtures\.Job\.Module8 "/,
                   fn -> as_user(nil, fn -> Job.create(Module8) end) end
    end

    test "on signed_in() gives every user the jobs and a visitor none", %{alice: alice, bob: bob} do
      job = as_user(alice, fn -> Job.create!(Module8) end)

      assert as_user(bob, fn -> sorted_ids(Module8) end) == [job.id]
      assert as_user(nil, fn -> sorted_ids(Module8) end) == []
      assert Auth.can?(bob, :read, job)
      refute Auth.can?(nil, :read, job)
    end

    test "on an attribute of the actor judges a create by the user enqueuing the job", %{bob: bob} do
      allowed = create_user("allowed@example.com")

      assert {:ok, %{actor_id: actor_id}} = as_user(allowed, fn -> Job.create(Module6) end)
      assert actor_id == allowed.id

      for user <- [bob, nil] do
        assert_error AccessDeniedError,
                     ~r/^not allowed to create Hologram\.Test\.Fixtures\.Job\.Module6 "/,
                     fn -> as_user(user, fn -> Job.create(Module6) end) end
      end
    end

    test "on an attribute of the actor grants a read to any user", %{alice: alice, bob: bob} do
      shared_job = create_job(Module6, create_user("shared@example.com"))

      create_job(Module6, alice)
      create_job(Module6, nil)

      assert as_user(bob, fn -> sorted_ids(Module6) end) == [shared_job.id]
      assert as_user(nil, fn -> sorted_ids(Module6) end) == [shared_job.id]
    end

    test "on an attribute of the actor answers can?", %{alice: alice, bob: bob} do
      shared_job = create_job(Module6, create_user("shared@example.com"))
      other_job = create_job(Module6, alice)

      assert Auth.can?(bob, :read, shared_job)
      refute Auth.can?(bob, :read, other_job)
    end

    test "delegating to the actor grants a read to a user who may read the actor", %{
      alice: alice,
      bob: bob
    } do
      job = create_job(Module6, alice)

      create_job(Module6, bob)
      create_job(Module6, nil)

      assert as_user(alice, fn -> sorted_ids(Module6) end) == [job.id]
      assert Auth.can?(alice, :read, job)
      refute Auth.can?(bob, :read, job)
      refute Auth.can?(nil, :read, job)
    end

    test "on a derived field over the actor judges a write", %{alice: alice, bob: bob} do
      deletable = create_job(Module6, create_user("deletable@example.com"))
      other = create_job(Module6, alice)

      assert Auth.can?(bob, :delete, deletable)
      refute Auth.can?(alice, :delete, other)

      assert_error AccessDeniedError, ~r/^not allowed to delete/, fn ->
        as_user(alice, fn -> DB.delete(other) end)
      end

      assert as_user(bob, fn -> DB.delete(deletable) end) == :ok
      assert ids(DB.read(Module6)) == [other.id]
    end
  end
end
