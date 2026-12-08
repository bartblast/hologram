defmodule Hologram.JobWithoutUserEntityTest do
  # async: false - the model's facts and the mapping are persistent terms, shared by the whole node.
  # Jobs in an app that designates no user entity type, so a job's actor has nothing to point at.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.Job.Runner, only: [invoke: 1]
  import Hologram.Query, only: [filter: 2, include: 2]
  import Hologram.Test, only: [as_user: 2]

  alias Hologram.AccessDeniedError
  alias Hologram.Auth
  alias Hologram.Auth.Context
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Mapper
  alias Hologram.DB.Writer
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Job
  alias Hologram.MisuseError
  alias Hologram.Policy
  alias Hologram.Policy.Validator
  alias Hologram.Query.Stage
  alias Hologram.Test.Fixtures.Job.Module1
  alias Hologram.Test.Fixtures.Job.Module3
  alias Hologram.Test.Fixtures.Job.Module4
  alias Hologram.WriteBatch.Envelope

  setup do
    on_exit(fn ->
      Model.reset_caches()
      RoleGrant.reset_resolution_cache()
      DB.put_boot_facts()
    end)

    Model.put_facts([Module1, Module3, Module4], [], nil)
    RoleGrant.reset_resolution_cache()
    DB.put_boot_facts()
  end

  describe "declarations" do
    test "have no actor" do
      assert Module1.__relationships__() == []
      assert Module1.__declared_relationships__() == [{:actor, :user_entity, [optional: true]}]
    end

    test "leave the struct's actor fields in place" do
      job = Module1.new()

      assert job.actor_id == nil
      refute Entity.included?(job.actor)
    end

    test "give the mapping no actor column" do
      names =
        Module1
        |> Mapper.columns()
        |> Enum.map(& &1.name)

      assert "actor_kind" in names
      refute "actor_id" in names
    end
  end

  describe "a create" do
    test "in a session records a visitor, whatever user is signed in" do
      for user_id <- [nil, 7, Entity.generate_id()] do
        assert {:ok, job} = as_user(user_id, fn -> Job.create(Module1) end)

        assert job.actor_id == nil
        assert job.actor_kind == :visitor
        assert DB.read(Module1, job.id).actor_kind == :visitor
      end
    end

    test "with a trust claim in a session records the server" do
      for user_id <- [nil, 7, Entity.generate_id()] do
        assert {:ok, job} = as_user(user_id, fn -> Job.create(Module1, %{}, trust: true) end)

        assert job.actor_id == nil
        assert job.actor_kind == :server
      end
    end

    test "with no session records the server" do
      assert Job.create!(Module1).actor_kind == :server
    end

    test "is judged by the rules as a visitor's" do
      assert_raise AccessDeniedError, fn ->
        as_user(Entity.generate_id(), fn -> Job.create(Module4) end)
      end
    end

    test "refuses a value of each framework field" do
      for name <- Job.framework_field_names() do
        expected_msg =
          "#{inspect(name)} of Hologram.Test.Fixtures.Job.Module1 is set by the framework - a job is enqueued as queued, and the worker records the rest"

        assert_error MisuseError, expected_msg, fn -> Job.create(Module1, %{name => nil}) end
      end
    end
  end

  describe "a run" do
    test "of a session's job is an anonymous session" do
      job = Job.create!(Module3, [outcome: :record_actor], trust: true)

      assert invoke(%{job | actor_kind: :visitor}) == :done
      assert Process.get(:ran_as) == nil
      assert Process.get(:ran_in_session?) == true
      assert Auth.user_id() == nil
      assert Context.session?() == false
    end

    test "of a trusted job is the server's" do
      create = fn -> Job.create!(Module3, [outcome: :record_actor], trust: true) end
      job = as_user(Entity.generate_id(), create)

      assert invoke(job) == :done
      assert Process.get(:ran_as) == nil
      assert Process.get(:ran_in_session?) == false
    end
  end

  describe "an update" do
    test "refuses each framework field with the framework's message" do
      job = Job.create!(Module1)

      for name <- Job.framework_field_names() do
        assert_error MisuseError, Job.framework_field_update_message(Module1, name), fn ->
          Writer.update(Module1, job.id, [{name, nil}])
        end
      end
    end

    test "refuses an actor put or linked on the struct with the framework's message" do
      job = Module1.new()

      for name <- [:actor, :actor_id] do
        expected_msg = Job.framework_field_update_message(Module1, name)

        assert_error MisuseError, expected_msg, fn -> Stage.put_attribute(job, name, nil) end

        assert_error MisuseError, expected_msg, fn ->
          Stage.add_relationship(job, name, Entity.generate_id())
        end

        assert_error MisuseError, expected_msg, fn ->
          Stage.delete_relationship(job, name, Entity.generate_id())
        end
      end
    end
  end

  test "a client's write can't name the actor" do
    for field <- ["actor", "actor_id"] do
      write = %{
        "op" => "create",
        "entity_type" => "Hologram.Test.Fixtures.Job.Module1",
        "entity_id" => "02wTiQpCtbKJxz7pUTfNFB",
        "new_data" => %{field => nil},
        "claim" => nil,
        "stamp" => 5
      }

      raw = %{
        "batch_id" => "02wTiQpCtbKJxz7pUTfNFC",
        "instance_id" => "i1",
        "replica_id" => "7c9e6679-7425-40de-944b-e07fc1f90ae7",
        "data_model_digest" => "0123456789abcdef0123456789abcdef",
        "seq" => 1,
        "writes" => [write]
      }

      assert Envelope.parse(raw) ==
               {:error,
                ~s[write 0: "#{field}" is not a field of Hologram.Test.Fixtures.Job.Module1 a client can write]}
    end
  end

  test "an allow line can cover no framework field" do
    assert Policy.update_fields(Module1) == []
  end

  test "an only or except list naming the actor names a framework field" do
    defmodule OnlyActorFixture do
      use Hologram.Job

      attribute :reason, :string, optional: true

      allow :update, only: [actor]

      @impl Hologram.Job
      def run(_job), do: :ok
    end

    defmodule OnlyActorIdFixture do
      use Hologram.Job

      attribute :reason, :string, optional: true

      allow :update, only: [actor_id]

      @impl Hologram.Job
      def run(_job), do: :ok
    end

    defmodule ExceptActorFixture do
      use Hologram.Job

      attribute :reason, :string, optional: true

      allow :update, except: [actor]

      @impl Hologram.Job
      def run(_job), do: :ok
    end

    defmodule ExceptActorIdFixture do
      use Hologram.Job

      attribute :reason, :string, optional: true

      allow :update, except: [actor_id]

      @impl Hologram.Job
      def run(_job), do: :ok
    end

    fixtures = [
      {OnlyActorFixture, :only, :actor},
      {OnlyActorIdFixture, :only, :actor_id},
      {ExceptActorFixture, :except, :actor},
      {ExceptActorIdFixture, :except, :actor_id}
    ]

    for {job_type, key, name} <- fixtures do
      expected_msg =
        "invalid #{key} option [#{name}] for allow :update in #{inspect(job_type)} - #{inspect(name)} is the framework's to set, so no only or except list names it"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Validator.validate_model!([job_type], [])
      end
    end
  end

  test "a query naming the actor names no field" do
    expected_msg =
      "unknown attribute :actor_id in Hologram.Test.Fixtures.Job.Module1 - known attributes: :actor_kind, :attempt, :created_at, :ended_at, :error, :id, :node, :scheduled_at, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :started_at, :status, :updated_at"

    assert_error MisuseError, expected_msg, fn -> filter(Module1, actor_id: nil) end
  end

  test "an include naming the actor names no relationship" do
    expected_msg =
      "unknown relationship :actor in Hologram.Test.Fixtures.Job.Module1 - known relationships and derived fields: "

    assert_error MisuseError, expected_msg, fn -> include(Module1, actor) end
  end

  test "a rule naming the actor's reference names no field" do
    defmodule RuleFixture do
      use Hologram.Job

      allow :read, when: actor_id == "02wTiQpCtbKJxz7pUTfNFB"

      @impl Hologram.Job
      def run(_job), do: :ok
    end

    expected_msg =
      "invalid predicate for allow :read in Hologram.JobWithoutUserEntityTest.RuleFixture - unknown attribute :actor_id in Hologram.JobWithoutUserEntityTest.RuleFixture - known attributes: :actor_kind, :attempt, :created_at, :ended_at, :error, :id, :node, :scheduled_at, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :started_at, :status, :updated_at"

    assert_error Hologram.CompileError, expected_msg, fn ->
      Validator.validate_model!([RuleFixture], [])
    end
  end
end
