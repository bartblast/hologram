defmodule Hologram.JobTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Job

  alias Hologram.Entity
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Job.Module1
  alias Hologram.Test.Fixtures.Job.Module2
  alias Hologram.Test.Fixtures.Job.Module3

  describe "__using__/1" do
    test "marks the module as a job type" do
      assert Module1.__is_hologram_job__() == true
    end

    test "marks the module as an entity type" do
      assert Module1.__is_hologram_entity__() == true
    end

    test "declares the attributes the framework owns" do
      assert Module1.__attributes__() == [
               {:actor_kind, :enum, [values: [:user, :visitor, :server], default: :visitor]},
               {:attempt, :integer, [default: 0]},
               {:ended_at, :datetime, [optional: true]},
               {:error, :string, [optional: true, server_only: true]},
               {:node, :string, [optional: true, server_only: true]},
               {:scheduled_at, :datetime, [optional: true]},
               {:started_at, :datetime, [optional: true]},
               {:status, :enum,
                [
                  values: [:queued, :running, :done, :failed, :cancelled],
                  default: :queued
                ]}
             ]
    end

    test "declares the actor with a placeholder for the user entity type" do
      assert Module1.__declared_relationships__() == [{:actor, :user_entity, [optional: true]}]
    end

    test "points the actor at the user entity type" do
      assert Module1.__relationships__() == [{:actor, Module14, [optional: true]}]
    end

    test "lists the declared relationships, sorted by name" do
      defmodule RelatedJob do
        use Hologram.Job

        relationship :above, Module14, optional: true
        relationship :below, [Module14]

        @impl Hologram.Job
        def run(_job), do: :ok
      end

      assert RelatedJob.__declared_relationships__() == [
               {:above, Module14, [optional: true]},
               {:actor, :user_entity, [optional: true]},
               {:below, [Module14], []}
             ]

      assert RelatedJob.__relationships__() == [
               {:above, Module14, [optional: true]},
               {:actor, Module14, [optional: true]},
               {:below, [Module14], []}
             ]
    end

    test "builds a job queued, with nothing recorded of a run" do
      job = Module1.new()

      assert job.status == :queued
      assert job.actor == %Entity.NotIncluded{__meta__: %{field: :actor}}
      assert job.actor_id == nil
      assert job.actor_kind == :visitor
      assert job.ended_at == nil
      assert job.error == nil
      assert job.node == nil
      assert job.started_at == nil
    end

    test "raises when a framework attribute is redeclared" do
      expected_msg =
        "duplicate name :status used for attribute in Hologram.Test.Fixtures.Job.RedeclaringJob - attribute, relationship and derived field names share one namespace and must be unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.eval_string("""
        defmodule Hologram.Test.Fixtures.Job.RedeclaringJob do
          use Hologram.Job

          attribute :status, :string

          @impl Hologram.Job
          def run(_job), do: :ok
        end
        """)
      end
    end

    test "raises when the actor is redeclared" do
      expected_msg =
        "duplicate name :actor used for relationship in Hologram.Test.Fixtures.Job.RedeclaringActorJob - attribute, relationship and derived field names share one namespace and must be unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.eval_string("""
        defmodule Hologram.Test.Fixtures.Job.RedeclaringActorJob do
          use Hologram.Job

          relationship :actor, Hologram.Test.Fixtures.Entity.Module14

          @impl Hologram.Job
          def run(_job), do: :ok
        end
        """)
      end
    end

    test "raises when the actor as an attribute is redeclared" do
      expected_msg =
        "duplicate name :actor used for attribute in Hologram.Test.Fixtures.Job.RedeclaringActorAttributeJob - attribute, relationship and derived field names share one namespace and must be unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.eval_string("""
        defmodule Hologram.Test.Fixtures.Job.RedeclaringActorAttributeJob do
          use Hologram.Job

          attribute :actor, :string

          @impl Hologram.Job
          def run(_job), do: :ok
        end
        """)
      end
    end

    test "raises when the actor reference is redeclared" do
      expected_msg =
        "attribute :actor_id in Hologram.Test.Fixtures.Job.RedeclaringActorReferenceJob derives entity field :actor_id, which collides with relationship :actor - every declaration must derive distinct fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.eval_string("""
        defmodule Hologram.Test.Fixtures.Job.RedeclaringActorReferenceJob do
          use Hologram.Job

          attribute :actor_id, :id

          @impl Hologram.Job
          def run(_job), do: :ok
        end
        """)
      end
    end

    test "raises when the module defines no run/1" do
      expected_msg =
        "Hologram.Test.Fixtures.Job.RunlessJob uses Hologram.Job but defines no run/1 - run/1 is the work a job does, run after its row commits"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.eval_string("""
        defmodule Hologram.Test.Fixtures.Job.RunlessJob do
          use Hologram.Job
        end
        """)
      end
    end

    test "raises when an unknown option is given" do
      expected_msg =
        "unknown option :user for use Hologram.Job in Hologram.Test.Fixtures.Job.UserOptJob - use Hologram.Job takes only :max_attempts, :max_concurrency and :timeout"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.eval_string("""
        defmodule Hologram.Test.Fixtures.Job.UserOptJob do
          use Hologram.Job, user: true

          @impl Hologram.Job
          def run(_job), do: :ok
        end
        """)
      end
    end

    for {label, value} <- [
          {"zero", "0"},
          {"a negative integer", "-1"},
          {"a float", "2.0"},
          {"a string", ~s("2")},
          {"a module attribute", "@limit"}
        ] do
      test "raises when max_attempts is #{label}" do
        expected_msg =
          "invalid max_attempts #{unquote(value)} for use Hologram.Job in Hologram.Test.Fixtures.Job.BadLimitJob - it must be a positive integer, written as a literal"

        assert_error Hologram.CompileError, expected_msg, fn ->
          Code.eval_string("""
          defmodule Hologram.Test.Fixtures.Job.BadLimitJob do
            @limit 2

            use Hologram.Job, max_attempts: #{unquote(value)}

            @impl Hologram.Job
            def run(_job), do: :ok
          end
          """)
        end
      end
    end

    # The plain number isn't the 2 the message shows, whose form is fixed.
    for {label, value} <- [
          {"a plain number", "3"},
          {"an empty list", "[]"},
          {"an unknown key", "[per_cluster: 3]"},
          {"per_node next to another key", "[per_node: 3, per_cluster: 3]"},
          {"per_node given twice", "[per_node: 3, per_node: 3]"},
          {"per_node of zero", "[per_node: 0]"},
          {"per_node of a negative integer", "[per_node: -1]"},
          {"per_node of a float", "[per_node: 2.0]"},
          {"per_node of a string", ~s([per_node: "2"])},
          {"per_node of a module attribute", "[per_node: @limit]"}
        ] do
      test "raises when max_concurrency is #{label}" do
        expected_msg =
          "invalid max_concurrency #{unquote(value)} for use Hologram.Job in Hologram.Test.Fixtures.Job.BadConcurrencyJob - it must be written as [per_node: 2], with a positive integer literal"

        assert_error Hologram.CompileError, expected_msg, fn ->
          Code.eval_string("""
          defmodule Hologram.Test.Fixtures.Job.BadConcurrencyJob do
            @limit 2

            use Hologram.Job, max_concurrency: #{unquote(value)}

            @impl Hologram.Job
            def run(_job), do: :ok
          end
          """)
        end
      end
    end

    for {label, value} <- [
          {"zero", "0"},
          {"a negative integer", "-1"},
          {"a float", "2.0"},
          {"a string", ~s("2")},
          {"a module attribute", "@limit"},
          {"past the longest limit", "4_294_967_296"}
        ] do
      test "raises when timeout is #{label}" do
        expected_msg =
          "invalid timeout #{unquote(value)} for use Hologram.Job in Hologram.Test.Fixtures.Job.BadTimeoutJob - it must be a positive integer of milliseconds, at most 4294967295, written as a literal"

        assert_error Hologram.CompileError, expected_msg, fn ->
          Code.eval_string("""
          defmodule Hologram.Test.Fixtures.Job.BadTimeoutJob do
            @limit 2

            use Hologram.Job, timeout: #{unquote(value)}

            @impl Hologram.Job
            def run(_job), do: :ok
          end
          """)
        end
      end
    end

    test "takes the longest limit" do
      [{module, _binary}] =
        Code.compile_string("""
        defmodule Hologram.Test.Fixtures.Job.LongestTimeoutJob do
          use Hologram.Job, timeout: 4_294_967_295

          @impl Hologram.Job
          def run(_job), do: :ok
        end
        """)

      assert options(module)[:timeout] == 4_294_967_295
    end

    test "raises when the options are not a keyword list" do
      expected_msg =
        "invalid options :abc for use Hologram.Job in Hologram.Test.Fixtures.Job.NonKeywordOptsJob - options must be a keyword list"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.eval_string("""
        defmodule Hologram.Test.Fixtures.Job.NonKeywordOptsJob do
          use Hologram.Job, :abc

          @impl Hologram.Job
          def run(_job), do: :ok
        end
        """)
      end
    end
  end

  describe "options/1" do
    test "answers the defaults for a job type that sets no options" do
      assert options(Module3) == [
               max_attempts: 10,
               max_concurrency: [per_node: 10],
               timeout: 3_600_000
             ]
    end

    test "answers the attempt limit a job type's use line sets, with defaults for the rest" do
      assert options(Module1) == [
               max_attempts: 1,
               max_concurrency: [per_node: 10],
               timeout: 3_600_000
             ]
    end

    # 1 is the lowest limit there is, which tells a limit refused below 1 apart from one refused
    # below 2.
    test "answers the concurrency and time limits a job type's use line sets, with the default for the rest" do
      assert options(Module2) == [
               max_attempts: 10,
               max_concurrency: [per_node: 1],
               timeout: 5_000
             ]
    end

    test "answers the options in one order, whatever their order on the use line" do
      defmodule ReorderedOptionsJob do
        use Hologram.Job, timeout: 5_000, max_concurrency: [per_node: 2], max_attempts: 3

        @impl Hologram.Job
        def run(_job), do: :ok
      end

      assert options(ReorderedOptionsJob) == [
               max_attempts: 3,
               max_concurrency: [per_node: 2],
               timeout: 5_000
             ]
    end
  end

  describe "framework_attribute_names/0" do
    test "names the attributes only the framework sets" do
      assert framework_attribute_names() ==
               [
                 :actor_kind,
                 :attempt,
                 :ended_at,
                 :error,
                 :node,
                 :scheduled_at,
                 :started_at,
                 :status
               ]
    end

    test "names every declared attribute of a job type declaring none of its own" do
      names = Enum.map(Module1.__attributes__(), fn {name, _type, _opts} -> name end)

      assert framework_attribute_names() == names
    end
  end

  describe "framework_field_names/0" do
    test "names the fields only the framework sets" do
      assert framework_field_names() ==
               [
                 :actor,
                 :actor_id,
                 :actor_kind,
                 :attempt,
                 :ended_at,
                 :error,
                 :node,
                 :scheduled_at,
                 :started_at,
                 :status
               ]
    end
  end

  describe "framework_field_update_message/2" do
    test "names the field and the job type" do
      assert framework_field_update_message(Module1, :actor) ==
               ":actor of Hologram.Test.Fixtures.Job.Module1 is set by the framework - an update can't change it"
    end
  end
end
