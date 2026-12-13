defmodule Hologram.Entity.ModelTest do
  # async: false - the digest cache is one persistent term for the whole node, and proving it is
  # READ means standing a value in it that is not the real digest. Every concurrent caller of
  # digest/0 sees that value while it stands, and the sync tests compare two reads of it against
  # each other: one landing either side of the write disagrees with itself. The window is small -
  # small enough that it has never been caught - but it is the whole suite that would pay for it.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO
  import Hologram.Entity.Model

  alias Hologram.Auth.RoleGrant
  alias Hologram.Entity
  alias Hologram.Migration.Value
  alias Hologram.Policy
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module10
  alias Hologram.Test.Fixtures.Entity.Module13
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module26
  alias Hologram.Test.Fixtures.Entity.Module27
  alias Hologram.Test.Fixtures.Entity.Module28
  alias Hologram.Test.Fixtures.Entity.Module29
  alias Hologram.Test.Fixtures.Entity.Module32
  alias Hologram.Test.Fixtures.Entity.Module52
  alias Hologram.Test.Fixtures.Job.Module1, as: JobModule1
  alias Hologram.Test.Fixtures.Job.Module2, as: JobModule2
  alias Hologram.Test.Fixtures.Role.Module1, as: RoleModule1
  alias Hologram.Test.Fixtures.Role.Module2, as: RoleModule2

  @digest_key {Hologram.Entity.Model, :digest}
  @facts_key {Hologram.Entity.Model, :facts}

  @first_build_msg "this code runs while its module compiles and needs the data model, which isn't built yet - move the code into a function"

  @stale_data_model_msg "the code changed since the last compile that validated the data model - fix the compile error, if there is one, and save again"

  # Creates a type and then rows of it.
  defp creating_ops(:add_relationship) do
    [
      %{op: :create_entity_type, entity_type: MyApp.Job, line: 3},
      %{
        op: :add_relationship,
        entity_type: MyApp.Task,
        name: :job,
        type: MyApp.Job,
        opts: [backfill: %Value{term: {:create, []}}],
        line: 5
      }
    ]
  end

  defp creating_ops(:update_relationship) do
    [
      %{op: :create_entity_type, entity_type: MyApp.Job, line: 3},
      %{
        op: :add_relationship,
        entity_type: MyApp.Task,
        name: :job,
        type: MyApp.Job,
        opts: [optional: true],
        line: 5
      },
      %{
        op: :update_relationship,
        entity_type: MyApp.Task,
        name: :job,
        changes: [optional: false, backfill: %Value{term: {:create, []}}],
        line: 6
      }
    ]
  end

  defp task_model(entry_overrides) do
    entry =
      Map.merge(
        %{attributes: [], relationships: [], roles: [], uniques: []},
        entry_overrides
      )

    %{empty() | entity_types: %{MyApp.Task => entry}, roles: [], user_entity_type: nil}
  end

  # Compiles a module whose body runs the given code, the way a build compiles a file, and returns
  # the messages of the errors it raised.
  defp compile_module_body(code) do
    tmp_dir = Path.join([Reflection.tmp_dir(), "tests", "entity", "model"])
    clean_dir(tmp_dir)

    path = Path.join(tmp_dir, "module_body.ex")

    File.write!(path, """
    defmodule Hologram.Entity.ModelTest.ModuleBody do
      import Hologram.Query

      @value #{code}

      def value, do: @value
    end
    """)

    {result, _stderr} =
      with_io(:stderr, fn ->
        Kernel.ParallelCompiler.compile([path], return_diagnostics: true)
      end)

    case result do
      {:ok, modules, _warnings} ->
        Enum.each(modules, &:code.delete/1)
        Enum.each(modules, &:code.purge/1)

        []

      {:error, errors, _warnings} ->
        Enum.map(errors, & &1.message)
    end
  end

  # Stands for a build that has written no module info dump yet.
  defp move_dump_away do
    dump_path = Path.join(Reflection.build_dir(), Reflection.module_info_plt_dump_file_name())
    moved_path = dump_path <> ".moved"

    File.rename!(dump_path, moved_path)
    on_exit(fn -> File.rename!(moved_path, dump_path) end)

    dump_path
  end

  # The model term of one entity type declared with the given use options, compiled under the same
  # module name each time, so terms of two declarations differ only by what the options record.
  defp sync_mode_model(use_opts) do
    ignore_module_conflict? = Code.get_compiler_option(:ignore_module_conflict)
    Code.put_compiler_option(:ignore_module_conflict, true)

    try do
      Code.compile_string("""
      defmodule Hologram.Entity.ModelTest.InlineSyncModeFixture do
        use Hologram.Entity#{use_opts}

        attribute :name, :string
      end
      """)
    after
      Code.put_compiler_option(:ignore_module_conflict, ignore_module_conflict?)
    end

    from_modules([Hologram.Entity.ModelTest.InlineSyncModeFixture])
  end

  describe "compiling/1" do
    setup do
      on_exit(&release/0)
    end

    test "returns what the given function returns" do
      assert compiling(fn -> :result end) == :result
    end

    test "the calling process reads the model through a hold" do
      hold()

      assert compiling(fn -> entity_types() end) == Reflection.list_entities()
    end

    test "a task the calling process starts reads the model through a hold" do
      hold()

      result =
        compiling(fn ->
          fn -> entity_types() end
          |> Task.async()
          |> Task.await()
        end)

      assert result == Reflection.list_entities()
    end

    test "a process the calling process spawns does not read the model through a hold" do
      hold()
      test_pid = self()

      compiling(fn ->
        spawn(fn -> send(test_pid, {:held?, held?()}) end)

        assert_receive {:held?, true}
      end)
    end

    test "the calling process no longer reads through a hold once the function returns" do
      compiling(fn -> :ok end)

      hold()

      assert held?() == true
    end

    test "the calling process no longer reads through a hold once the function raises" do
      assert_error RuntimeError, "failed", fn -> compiling(fn -> raise "failed" end) end

      hold()

      assert held?() == true
    end
  end

  describe "current/0" do
    setup do
      on_exit(&reset_model_caches/0)

      reset_caches()
    end

    test "returns the term of the project's compiled data model" do
      expected = from_modules(Reflection.list_entities(), Reflection.list_roles())

      assert current() == expected
    end

    test "answers from the cache once it has been derived" do
      :persistent_term.put(@digest_key, {"cached", empty()})

      assert current() == empty()
    end

    test "returns the term digest/0 is the digest of" do
      assert digest(current()) == digest()
    end

    test "follows the stored entity types and roles" do
      current()
      put_facts([Module1], [RoleModule1], nil)

      assert current() == from_modules([Module1], [RoleModule1])
    end

    test "raises when the model is under a hold, even when cached" do
      on_exit(&release/0)

      current()
      hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn -> current() end
    end
  end

  describe "current_hold/0" do
    setup do
      on_exit(&release/0)
    end

    test "nil when the model is under no hold" do
      release()

      assert current_hold() == nil
    end

    test "each hold has a positive integer id of its own" do
      hold()
      first_hold = current_hold()

      hold()
      second_hold = current_hold()

      assert is_integer(first_hold) and first_hold > 0
      assert is_integer(second_hold) and second_hold > 0
      refute second_hold == first_hold
    end
  end

  # The cache is process-global, so these leave it holding the project's real digest rather than
  # anything a concurrently running test could be surprised by.
  describe "digest/0" do
    setup do
      on_exit(&reset_caches/0)

      reset_caches()
    end

    test "hashes the project's compiled data model" do
      derived =
        Reflection.list_entities()
        |> from_modules(Reflection.list_roles())
        |> digest()

      assert digest() == derived
    end

    test "answers from the cache once it has been derived" do
      derived = digest()

      :persistent_term.put(@digest_key, {"cached", empty()})

      assert digest() == "cached"

      reset_caches()

      refute derived == "cached"
    end

    test "keeps the derived digest for the calls after it" do
      assert :persistent_term.get(@digest_key, nil) == nil

      derived = digest()

      assert {^derived, _model} = :persistent_term.get(@digest_key, nil)
    end

    test "raises when the model is under a hold, even when cached" do
      on_exit(&release/0)

      digest()
      hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn -> digest() end
    end
  end

  describe "digest/1" do
    test "returns a lowercase hex string of the truncated SHA-256" do
      data_model_digest =
        %{attributes: [{:title, :string, []}]}
        |> task_model()
        |> digest()

      assert data_model_digest == "d54cde9a54debaf7085fbd6b16f02683"
    end

    # Erlang stores a map with more than 32 keys in another way, and promises the same bytes for it
    # from :deterministic only within a major version.
    test "gives a fixed digest for a data model with more than 32 entity types" do
      entry = %{attributes: [{:title, :string, []}], relationships: [], roles: [], uniques: []}

      entities =
        Map.new(1..40, fn number ->
          # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
          {Module.concat(MyApp, "Entity#{number}"), entry}
        end)

      model = %{empty() | entity_types: entities, roles: [], user_entity_type: nil}

      assert digest(model) == "a7691b64b919aed6f2b8ab165e2ae6dd"
    end

    test "tells apart two terms differing only in the role grant store's fixed shape" do
      model = task_model(%{attributes: [{:title, :string, []}]})

      role_grant =
        Map.update!(
          model.role_grant,
          :attributes,
          &[{:expires_at, :datetime, [optional: true]} | &1]
        )

      assert digest(model) != digest(%{model | role_grant: role_grant})
    end

    test "tells apart two terms differing only in the system attributes" do
      model = task_model(%{attributes: [{:title, :string, []}]})
      system_attributes = [{:deleted_at, :datetime, []} | model.system_attributes]

      assert digest(model) != digest(%{model | system_attributes: system_attributes})
    end

    test "tells apart two terms differing only in their keys" do
      attributes = [{:slug, :string, []}, {:title, :string, []}]

      without_key = task_model(%{attributes: attributes})
      with_key = task_model(%{attributes: attributes, uniques: [{[:slug, :title], []}]})

      assert digest(without_key) != digest(with_key)
    end

    test "an entity type hashes the same whichever sync mode it declares" do
      eager_digest = digest(sync_mode_model(", sync_mode: :eager"))

      assert digest(sync_mode_model(", sync_mode: :lazy")) == eager_digest
    end

    test "terms describing the same model share a digest" do
      one_term =
        %{attributes: [{:title, :string, []}]}
        |> task_model()
        |> digest()

      other_term =
        %{attributes: [{:title, :string, []}]}
        |> task_model()
        |> digest()

      assert one_term == other_term
    end

    test "a model read twice hashes the same when an option holds a regex" do
      one_read =
        [Module10]
        |> from_modules()
        |> digest()

      other_read =
        [Module10]
        |> from_modules()
        |> digest()

      assert one_read == other_read
    end

    test "a role declared once and a role declared in a policy and the entity digest the same" do
      defmodule InlineDigestRolesPolicyFixture do
        use Hologram.Policy

        role :editor
        role :owner, extends: :editor
      end

      defmodule InlineDigestRoleOnceFixture do
        use Hologram.Entity

        attribute :title, :string

        role :editor
        role :owner, extends: :editor, granted_to: :creator
      end

      defmodule InlineDigestRoleTwiceFixture do
        use Hologram.Entity

        attribute :title, :string

        policy InlineDigestRolesPolicyFixture

        role :owner, granted_to: :creator
      end

      # Each entry goes under one entity type name, since the two fixtures' own names differ.
      once_digest =
        [InlineDigestRoleOnceFixture]
        |> from_modules()
        |> get_in([:entity_types, InlineDigestRoleOnceFixture])
        |> task_model()
        |> digest()

      twice_digest =
        [InlineDigestRoleTwiceFixture]
        |> from_modules()
        |> get_in([:entity_types, InlineDigestRoleTwiceFixture])
        |> task_model()
        |> digest()

      assert once_digest == twice_digest
    end

    test "a global role listing a role twice in its extends digests the same as one listing it once" do
      once_op = %{
        op: :create_role,
        role: MyApp.Roles.Owner,
        opts: [extends: [RoleModule1]],
        line: 3
      }

      twice_op = %{once_op | opts: [extends: [RoleModule1, RoleModule1]]}

      once_digest =
        empty()
        |> fold([once_op])
        |> digest()

      twice_digest =
        empty()
        |> fold([twice_op])
        |> digest()

      assert once_digest == twice_digest
    end

    test "adding an entity type changes the digest" do
      one_entity = task_model(%{attributes: [{:title, :string, []}]})

      two_entities =
        put_in(one_entity, [:entity_types, Module1], %{
          attributes: [],
          relationships: [],
          roles: [],
          uniques: []
        })

      refute digest(two_entities) == digest(one_entity)
    end

    test "changing an attribute's type changes the digest" do
      integer_title =
        %{attributes: [{:title, :integer, []}]}
        |> task_model()
        |> digest()

      string_title =
        %{attributes: [{:title, :string, []}]}
        |> task_model()
        |> digest()

      refute integer_title == string_title
    end

    test "changing an attribute's options changes the digest" do
      server_only_title =
        %{attributes: [{:title, :string, [server_only: true]}]}
        |> task_model()
        |> digest()

      plain_title =
        %{attributes: [{:title, :string, []}]}
        |> task_model()
        |> digest()

      refute server_only_title == plain_title
    end

    test "adding a relationship changes the digest" do
      with_author =
        %{relationships: [{:author, Module1, []}]}
        |> task_model()
        |> digest()

      without_author =
        %{relationships: []}
        |> task_model()
        |> digest()

      refute with_author == without_author
    end

    test "changing a role declaration changes the digest" do
      creator_owner =
        %{roles: [{:owner, [granted_to: :creator]}]}
        |> task_model()
        |> digest()

      plain_owner =
        %{roles: [{:owner, []}]}
        |> task_model()
        |> digest()

      refute creator_owner == plain_owner
    end

    test "changing the user entity type changes the digest" do
      without_user_type = task_model(%{attributes: []})
      with_user_type = %{without_user_type | user_entity_type: Module14}

      refute digest(with_user_type) == digest(without_user_type)
    end
  end

  describe "empty/0" do
    test "returns a model with no entity types, no global roles, and no designated user entity type" do
      assert empty() == %{
               entity_types: %{},
               role_grant: RoleGrant.fixed_shape(),
               roles: [],
               system_attributes: Entity.system_attributes(),
               user_entity_type: nil
             }
    end
  end

  describe "ensure_released!/0" do
    setup do
      on_exit(&release/0)
    end

    test ":ok when the model is under no hold" do
      release()

      assert ensure_released!() == :ok
    end

    test "raises when the model is under a hold" do
      hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn ->
        ensure_released!()
      end
    end

    test ":ok for the compile when the model is under a hold" do
      hold()

      assert compiling(&ensure_released!/0) == :ok
    end

    # Checked here rather than in the policy tests, which run async while the hold is node-global.
    test "Policy.build/1 checks it" do
      hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn ->
        Policy.build(Module1)
      end
    end

    # Filled first, so that the check is the cached read's, not the model read's that fills it.
    test "the cached global role chains check it" do
      on_exit(&Policy.reset_model_facts_cache/0)

      Policy.expand_global_role(RoleModule1)
      hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn ->
        Policy.expand_global_role(RoleModule1)
      end
    end

    # Filled first, so that the check is the cached read's, not the model read's that fills it.
    test "the cached role grant resolution checks it" do
      on_exit(&RoleGrant.reset_resolution_cache/0)

      RoleGrant.user_entity()
      hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn ->
        RoleGrant.user_entity()
      end
    end
  end

  describe "entity_types/0" do
    setup do
      on_exit(&reset_caches/0)

      reset_caches()
    end

    test "lists the entity types of the project's compiled data model" do
      assert entity_types() == Reflection.list_entities()
    end

    test "reads the module info dump, not the beams" do
      assert count_calls({Reflection, :list_entities, 0}, &entity_types/0) == 0
    end

    # The model is read on every client handshake, so the cache is the point rather than a nicety.
    # Asserted through the store rather than by timing.
    test "remembers the list rather than reading the dump again" do
      assert :persistent_term.get(@facts_key, nil) == nil

      entity_types()

      assert :persistent_term.get(@facts_key).entity_types == Reflection.list_entities()
    end

    test "raises when the model is under a hold, even when cached" do
      on_exit(&release/0)

      entity_types()
      hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn -> entity_types() end
    end
  end

  describe "fold/2" do
    test "keeps the role grant store's fixed shape the term carries" do
      role_grant = %{RoleGrant.fixed_shape() | identity: [:user, :role]}

      ops = [
        %{op: :create_entity_type, entity_type: MyApp.User, line: 3},
        %{op: :set_user_entity_type, entity_type: MyApp.User, line: 4},
        %{op: :add_role, entity_type: MyApp.User, name: :editor, opts: [], line: 5},
        %{op: :rename_entity_type, from: MyApp.User, to: MyApp.Account, line: 6},
        %{op: :delete_role_grants, line: 7},
        %{op: :delete_entity_type, entity_type: MyApp.Account, line: 8}
      ]

      assert fold(%{empty() | role_grant: role_grant}, ops).role_grant == role_grant
    end

    test "keeps the system attributes the term carries" do
      system_attributes = [{:deleted_at, :datetime, []} | Entity.system_attributes()]

      ops = [
        %{op: :create_entity_type, entity_type: MyApp.User, line: 3},
        %{op: :set_user_entity_type, entity_type: MyApp.User, line: 4},
        %{
          op: :add_attribute,
          entity_type: MyApp.User,
          name: :email,
          type: :string,
          opts: [],
          line: 5
        },
        %{op: :rename_entity_type, from: MyApp.User, to: MyApp.Account, line: 6},
        %{op: :delete_role_grants, line: 7},
        %{op: :delete_entity_type, entity_type: MyApp.Account, line: 8}
      ]

      assert fold(%{empty() | system_attributes: system_attributes}, ops).system_attributes ==
               system_attributes
    end

    test "adds attributes, relationships, and roles to their entity type" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :title,
          type: :string,
          opts: [],
          line: 4
        },
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          type: :integer,
          opts: [optional: true],
          line: 5
        },
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :author,
          type: MyApp.User,
          opts: [],
          line: 6
        },
        %{op: :add_role, entity_type: MyApp.Task, name: :editor, opts: [], line: 7}
      ]

      assert fold(empty(), ops) ==
               task_model(%{
                 attributes: [{:priority, :integer, [optional: true]}, {:title, :string, []}],
                 relationships: [{:author, MyApp.User, []}],
                 roles: [{:editor, []}]
               })
    end

    test "adds enum values at the given positions" do
      model = task_model(%{attributes: [{:status, :enum, [values: [:todo, :done]]}]})

      ops = [
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          value: :archived,
          opts: [],
          line: 3
        },
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          value: :draft,
          opts: [before: :todo],
          line: 4
        },
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          value: :doing,
          opts: [after: :todo],
          line: 5
        }
      ]

      assert fold(model, ops) ==
               task_model(%{
                 attributes: [
                   {:status, :enum, [values: [:draft, :todo, :doing, :done, :archived]]}
                 ]
               })
    end

    test "adds, renames, and deletes global roles" do
      ops = [
        %{op: :create_role, role: MyApp.Roles.Admin, opts: [], line: 3},
        %{op: :create_role, role: MyApp.Roles.Owner, opts: [extends: MyApp.Roles.Admin], line: 4},
        %{op: :create_role, role: MyApp.Roles.Support, opts: [], line: 5},
        %{op: :rename_role, from: MyApp.Roles.Admin, to: MyApp.Roles.Manager, line: 6},
        %{op: :delete_role, role: MyApp.Roles.Support, line: 7}
      ]

      assert fold(empty(), ops) == %{
               empty()
               | entity_types: %{},
                 roles: [
                   {MyApp.Roles.Manager, []},
                   {MyApp.Roles.Owner, [extends: [MyApp.Roles.Manager]]}
                 ],
                 user_entity_type: nil
             }
    end

    test "changes an attribute's type and options as deltas" do
      model = task_model(%{attributes: [{:estimate, :integer, [min: 0]}]})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :estimate,
          changes: [type: :float, max: 10],
          line: 3
        }
      ]

      assert fold(model, ops) ==
               task_model(%{attributes: [{:estimate, :float, [max: 10, min: 0]}]})
    end

    test "removes attribute options spelled as their neutral values" do
      model =
        task_model(%{
          attributes: [{:priority, :integer, [default: 0, optional: true, unique: true]}]
        })

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          changes: [default: nil, optional: false, unique: false],
          line: 3
        }
      ]

      assert fold(model, ops) == task_model(%{attributes: [{:priority, :integer, []}]})
    end

    test "changes an attribute to :enum with its initial values" do
      model = task_model(%{attributes: [{:status, :string, []}]})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :status,
          changes: [type: :enum, values: [:todo, :done]],
          line: 3
        }
      ]

      assert fold(model, ops) ==
               task_model(%{attributes: [{:status, :enum, [values: [:todo, :done]]}]})
    end

    test "drops the values when an attribute leaves :enum" do
      model = task_model(%{attributes: [{:status, :enum, [values: [:todo, :done]]}]})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :status,
          changes: [type: :string],
          line: 3
        }
      ]

      assert fold(model, ops) == task_model(%{attributes: [{:status, :string, []}]})
    end

    test "leaves out a text attribute's min_length of 1" do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :title,
          type: :string,
          opts: [min_length: 1, optional: true],
          line: 3
        }
      ]

      assert fold(task_model(%{}), ops) ==
               task_model(%{attributes: [{:title, :string, [optional: true]}]})
    end

    test "keeps a min_length of 1 on a text attribute that sets length" do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :code,
          type: :string,
          opts: [length: 3, min_length: 1, optional: true],
          line: 3
        }
      ]

      assert fold(task_model(%{}), ops) ==
               task_model(%{
                 attributes: [{:code, :string, [length: 3, min_length: 1, optional: true]}]
               })
    end

    test "leaves out a min_length of 1 an update sets on a text attribute" do
      model = task_model(%{attributes: [{:title, :string, [min_length: 0]}]})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :title,
          changes: [min_length: 1],
          line: 3
        }
      ]

      assert fold(model, ops) == task_model(%{attributes: [{:title, :string, []}]})
    end

    test "removes a text attribute's min_length an update sets to nil" do
      model = task_model(%{attributes: [{:title, :string, [min_length: 0]}]})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :title,
          changes: [min_length: nil],
          line: 3
        }
      ]

      assert fold(model, ops) == task_model(%{attributes: [{:title, :string, []}]})
    end

    test "leaves out a min_length of 1 when an attribute turns text" do
      model = task_model(%{attributes: [{:code, :integer, []}]})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :code,
          changes: [type: :string, min_length: 1],
          line: 3
        }
      ]

      assert fold(model, ops) == task_model(%{attributes: [{:code, :string, []}]})
    end

    test "changes a relationship's target and options as deltas" do
      model = task_model(%{relationships: [{:tags, [MyApp.Tag], []}]})

      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :tags,
          changes: [type: [MyApp.Label], optional: true],
          line: 3
        }
      ]

      assert fold(model, ops) ==
               task_model(%{relationships: [{:tags, [MyApp.Label], [optional: true]}]})
    end

    test "changes a to-one relationship to unique and back" do
      model = task_model(%{relationships: [{:owner, MyApp.User, []}]})

      unique_model =
        fold(model, [
          %{
            op: :update_relationship,
            entity_type: MyApp.Task,
            name: :owner,
            changes: [unique: true],
            line: 3
          }
        ])

      assert unique_model == task_model(%{relationships: [{:owner, MyApp.User, [unique: true]}]})

      assert fold(unique_model, [
               %{
                 op: :update_relationship,
                 entity_type: MyApp.Task,
                 name: :owner,
                 changes: [unique: false],
                 line: 4
               }
             ]) == model
    end

    test "changes a global role's extends as deltas" do
      model =
        fold(empty(), [
          %{op: :create_role, role: MyApp.Roles.Admin, opts: [], line: 3},
          %{op: :create_role, role: MyApp.Roles.Owner, opts: [], line: 4}
        ])

      update_ops = [
        %{
          op: :update_role,
          role: MyApp.Roles.Owner,
          changes: [extends: MyApp.Roles.Admin],
          line: 5
        }
      ]

      changed = fold(model, update_ops)

      assert changed.roles == [
               {MyApp.Roles.Admin, []},
               {MyApp.Roles.Owner, [extends: [MyApp.Roles.Admin]]}
             ]

      for neutral_value <- [nil, []] do
        removal_op = %{
          op: :update_role,
          role: MyApp.Roles.Owner,
          changes: [extends: neutral_value],
          line: 6
        }

        assert fold(changed, [removal_op]) == model
      end
    end

    test "keeps global roles and their extends sorted, without repeats" do
      ops = [
        %{
          op: :create_role,
          role: MyApp.Roles.Owner,
          opts: [extends: [MyApp.Roles.Staff, MyApp.Roles.Admin, MyApp.Roles.Staff]],
          line: 3
        },
        %{op: :create_role, role: MyApp.Roles.Staff, opts: [extends: []], line: 4},
        %{op: :create_role, role: MyApp.Roles.Admin, opts: [], line: 5},
        %{
          op: :update_role,
          role: MyApp.Roles.Admin,
          changes: [extends: [MyApp.Roles.Staff, MyApp.Roles.Staff]],
          line: 6
        }
      ]

      assert fold(empty(), ops).roles == [
               {MyApp.Roles.Admin, [extends: [MyApp.Roles.Staff]]},
               {MyApp.Roles.Owner, [extends: [MyApp.Roles.Admin, MyApp.Roles.Staff]]},
               {MyApp.Roles.Staff, []}
             ]
    end

    test "changes a role's options as deltas" do
      model = task_model(%{roles: [{:owner, [extends: [:editor]]}]})

      ops = [
        %{
          op: :update_role,
          entity_type: MyApp.Task,
          name: :owner,
          changes: [granted_to: :creator],
          line: 3
        }
      ]

      assert fold(model, ops) ==
               task_model(%{roles: [{:owner, [extends: [:editor], granted_to: :creator]}]})
    end

    test "keeps the first value of an option given twice" do
      ops = [
        %{
          op: :create_role,
          role: MyApp.Roles.Owner,
          opts: [extends: MyApp.Roles.Staff, extends: MyApp.Roles.Admin],
          line: 3
        },
        %{op: :create_role, role: MyApp.Roles.Support, opts: [], line: 4},
        %{
          op: :update_role,
          role: MyApp.Roles.Support,
          changes: [extends: MyApp.Roles.Staff, extends: MyApp.Roles.Admin],
          line: 5
        },
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 6},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :title,
          type: :string,
          opts: [default: "b", default: "a"],
          line: 7
        }
      ]

      model = fold(empty(), ops)

      assert model.roles == [
               {MyApp.Roles.Owner, [extends: [MyApp.Roles.Staff]]},
               {MyApp.Roles.Support, [extends: [MyApp.Roles.Staff]]}
             ]

      assert model.entity_types[MyApp.Task].attributes == [{:title, :string, [default: "b"]}]
    end

    test "folds the extends of an entity type's role to a sorted list however the op spells it" do
      model = task_model(%{roles: [{:editor, []}, {:viewer, []}]})

      ops = [
        %{
          op: :add_role,
          entity_type: MyApp.Task,
          name: :owner,
          opts: [extends: :editor],
          line: 3
        },
        %{
          op: :add_role,
          entity_type: MyApp.Task,
          name: :admin,
          opts: [extends: [:viewer, :editor, :viewer]],
          line: 4
        },
        %{
          op: :update_role,
          entity_type: MyApp.Task,
          name: :owner,
          changes: [extends: :viewer],
          line: 5
        }
      ]

      assert fold(model, ops) ==
               task_model(%{
                 roles: [
                   {:admin, [extends: [:editor, :viewer]]},
                   {:editor, []},
                   {:owner, [extends: [:viewer]]},
                   {:viewer, []}
                 ]
               })
    end

    test "deletes an enum value" do
      model = task_model(%{attributes: [{:status, :enum, [values: [:todo, :doing, :done]]}]})

      ops = [
        %{
          op: :delete_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          value: :doing,
          line: 3
        }
      ]

      assert fold(model, ops) ==
               task_model(%{attributes: [{:status, :enum, [values: [:todo, :done]]}]})
    end

    test "renames an enum value in place and rewrites the default" do
      model =
        task_model(%{
          attributes: [{:status, :enum, [default: :done, values: [:todo, :done, :archived]]}]
        })

      ops = [
        %{
          op: :rename_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          from: :done,
          to: :completed,
          line: 3
        }
      ]

      assert fold(model, ops) ==
               task_model(%{
                 attributes: [
                   {:status, :enum, [default: :completed, values: [:todo, :completed, :archived]]}
                 ]
               })
    end

    test "reorders enum values" do
      model = task_model(%{attributes: [{:status, :enum, [values: [:todo, :doing, :done]]}]})

      ops = [
        %{
          op: :reorder_enum_values,
          entity_type: MyApp.Task,
          attribute: :status,
          values: [:done, :todo, :doing],
          line: 3
        }
      ]

      assert fold(model, ops) ==
               task_model(%{attributes: [{:status, :enum, [values: [:done, :todo, :doing]]}]})
    end

    test "renames attributes, relationships, and roles" do
      model =
        task_model(%{
          attributes: [{:name, :string, []}],
          relationships: [{:author, MyApp.User, []}],
          roles: [{:moderator, []}]
        })

      ops = [
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :name, to: :title, line: 3},
        %{
          op: :rename_relationship,
          entity_type: MyApp.Task,
          from: :author,
          to: :creator,
          line: 4
        },
        %{op: :rename_role, entity_type: MyApp.Task, from: :moderator, to: :maintainer, line: 5}
      ]

      assert fold(model, ops) ==
               task_model(%{
                 attributes: [{:title, :string, []}],
                 relationships: [{:creator, MyApp.User, []}],
                 roles: [{:maintainer, []}]
               })
    end

    test "retargets the roles that extend a renamed role of an entity type" do
      model =
        task_model(%{
          roles: [
            {:admin, [extends: [:editor, :owner]]},
            {:editor, []},
            {:owner, [granted_to: :creator]}
          ]
        })

      ops = [%{op: :rename_role, entity_type: MyApp.Task, from: :editor, to: :reviewer, line: 3}]

      assert fold(model, ops) ==
               task_model(%{
                 roles: [
                   {:admin, [extends: [:owner, :reviewer]]},
                   {:owner, [granted_to: :creator]},
                   {:reviewer, []}
                 ]
               })
    end

    test "sorts the global roles and the extends of the others again after a rename" do
      model = %{
        empty()
        | roles: [
            {MyApp.Roles.Admin, []},
            {MyApp.Roles.Manager, []},
            {MyApp.Roles.Owner, [extends: [MyApp.Roles.Admin, MyApp.Roles.Manager]]},
            {MyApp.Roles.Staff, [extends: [MyApp.Roles.Admin, MyApp.Roles.Support]]}
          ]
      }

      ops = [%{op: :rename_role, from: MyApp.Roles.Admin, to: MyApp.Roles.Support, line: 3}]

      assert fold(model, ops).roles == [
               {MyApp.Roles.Manager, []},
               {MyApp.Roles.Owner, [extends: [MyApp.Roles.Manager, MyApp.Roles.Support]]},
               {MyApp.Roles.Staff, [extends: [MyApp.Roles.Support]]},
               {MyApp.Roles.Support, []}
             ]
    end

    test "deletes attributes, relationships, and roles" do
      model =
        task_model(%{
          attributes: [{:legacy, :string, []}, {:title, :string, []}],
          relationships: [{:author, MyApp.User, []}],
          roles: [{:viewer, []}]
        })

      ops = [
        %{op: :delete_attribute, entity_type: MyApp.Task, name: :legacy, line: 3},
        %{op: :delete_relationship, entity_type: MyApp.Task, name: :author, line: 4},
        %{op: :delete_role, entity_type: MyApp.Task, name: :viewer, line: 5}
      ]

      assert fold(model, ops) == task_model(%{attributes: [{:title, :string, []}]})
    end

    test "adds keys to their entity type, sorted, each in its given order" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, []}],
          relationships: [{:owner, MyApp.User, []}]
        })

      ops = [
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:slug, :owner], opts: [], line: 3},
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:kind, :slug], opts: [], line: 4}
      ]

      assert fold(model, ops).entity_types[MyApp.Task].uniques == [
               {[:kind, :slug], []},
               {[:slug, :owner], []}
             ]
    end

    test "deletes a key" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, []}, {:title, :string, []}],
          uniques: [{[:kind, :slug], []}, {[:slug, :title], []}]
        })

      ops = [%{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug], line: 3}]

      assert fold(model, ops).entity_types[MyApp.Task].uniques == [{[:slug, :title], []}]
    end

    test "a key follows the rename of an attribute and of a to-one relationship it names" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, []}],
          relationships: [{:owner, MyApp.User, []}],
          uniques: [{[:kind, :slug], []}, {[:slug, :owner], []}]
        })

      ops = [
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 3},
        %{op: :rename_relationship, entity_type: MyApp.Task, from: :owner, to: :author, line: 4}
      ]

      assert fold(model, ops).entity_types[MyApp.Task].uniques == [
               {[:handle, :author], []},
               {[:kind, :handle], []}
             ]
    end

    test "adds a key with a condition, its checks in key order without repeats" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:number, :integer, [optional: true]}],
          relationships: [{:owner, MyApp.User, [optional: true]}]
        })

      ops = [
        %{
          op: :add_unique,
          entity_type: MyApp.Task,
          fields: [:owner, :kind, :number],
          opts: [when: [number: {:!=, nil}, owner: {:!=, nil}, number: {:!=, nil}]],
          line: 3
        }
      ]

      assert fold(model, ops).entity_types[MyApp.Task].uniques == [
               {[:owner, :kind, :number], [when: [owner: {:!=, nil}, number: {:!=, nil}]]}
             ]
    end

    test "two spellings of one condition give one model digest" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:number, :integer, [optional: true]}],
          relationships: [{:owner, MyApp.User, [optional: true]}]
        })

      digest_of = fn conditions ->
        op = %{
          op: :add_unique,
          entity_type: MyApp.Task,
          fields: [:owner, :kind, :number],
          opts: [when: conditions],
          line: 3
        }

        digest(fold(model, [op]))
      end

      assert digest_of.(number: {:!=, nil}, owner: {:!=, nil}) ==
               digest_of.(owner: {:!=, nil}, number: {:!=, nil}, owner: {:!=, nil})
    end

    test "deletes a key with a condition by its fields" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, [optional: true]}],
          uniques: [{[:kind, :slug], [when: [slug: {:!=, nil}]]}]
        })

      ops = [%{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug], line: 3}]

      assert fold(model, ops).entity_types[MyApp.Task].uniques == []
    end

    test "a key's condition follows the rename of an attribute and of a to-one relationship it checks" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, [optional: true]}],
          relationships: [{:owner, MyApp.User, [optional: true]}],
          uniques: [{[:owner, :kind, :slug], [when: [owner: {:!=, nil}, slug: {:!=, nil}]]}]
        })

      ops = [
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 3},
        %{op: :rename_relationship, entity_type: MyApp.Task, from: :owner, to: :author, line: 4}
      ]

      assert fold(model, ops).entity_types[MyApp.Task].uniques == [
               {[:author, :kind, :handle], [when: [author: {:!=, nil}, handle: {:!=, nil}]]}
             ]
    end

    test "a key stays with its entity type through a rename of the type" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, []}],
          uniques: [{[:kind, :slug], []}]
        })

      ops = [%{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Chore, line: 3}]

      assert fold(model, ops).entity_types[MyApp.Chore].uniques == [{[:kind, :slug], []}]
    end

    test "deletes a field once the key naming it is deleted" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, []}],
          uniques: [{[:kind, :slug], []}]
        })

      ops = [
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug], line: 3},
        %{op: :delete_attribute, entity_type: MyApp.Task, name: :kind, line: 4}
      ]

      assert fold(model, ops) == task_model(%{attributes: [{:slug, :string, []}]})
    end

    test "applies the ops in order" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Draft, line: 3},
        %{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 4},
        %{op: :create_entity_type, entity_type: MyApp.Draft, line: 5}
      ]

      assert fold(empty(), ops) == %{
               empty()
               | entity_types: %{
                   MyApp.Draft => %{attributes: [], relationships: [], roles: [], uniques: []},
                   MyApp.Sketch => %{attributes: [], relationships: [], roles: [], uniques: []}
                 },
                 roles: [],
                 user_entity_type: nil
             }
    end

    test "produces the entry the entity's declarations give" do
      defmodule InlineFoldRolesPolicyFixture do
        use Hologram.Policy

        role :editor
        role :owner, extends: :editor
      end

      defmodule InlineFoldRolesEntityFixture do
        use Hologram.Entity

        attribute :title, :string

        policy InlineFoldRolesPolicyFixture

        role :owner, granted_to: :creator
      end

      ops = [
        %{op: :create_entity_type, entity_type: InlineFoldRolesEntityFixture, line: 3},
        %{
          op: :add_attribute,
          entity_type: InlineFoldRolesEntityFixture,
          name: :title,
          type: :string,
          opts: [],
          line: 4
        },
        %{
          op: :add_role,
          entity_type: InlineFoldRolesEntityFixture,
          name: :editor,
          opts: [],
          line: 5
        },
        %{
          op: :add_role,
          entity_type: InlineFoldRolesEntityFixture,
          name: :owner,
          opts: [extends: :editor, granted_to: :creator],
          line: 6
        }
      ]

      assert fold(empty(), ops) == from_modules([InlineFoldRolesEntityFixture])
    end

    test "creates an entity type with no declarations" do
      ops = [%{op: :create_entity_type, entity_type: MyApp.Task, line: 3}]

      assert fold(empty(), ops) == %{
               empty()
               | entity_types: %{
                   MyApp.Task => %{attributes: [], relationships: [], roles: [], uniques: []}
                 },
                 roles: [],
                 user_entity_type: nil
             }
    end

    test "deletes an entity type" do
      model = fold(empty(), [%{op: :create_entity_type, entity_type: MyApp.Task, line: 3}])
      ops = [%{op: :delete_entity_type, entity_type: MyApp.Task, line: 4}]

      assert fold(model, ops) == empty()
    end

    test "renames an entity type" do
      model = fold(empty(), [%{op: :create_entity_type, entity_type: MyApp.Draft, line: 3}])
      ops = [%{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 4}]

      assert fold(model, ops) == %{
               empty()
               | entity_types: %{
                   MyApp.Sketch => %{attributes: [], relationships: [], roles: [], uniques: []}
                 },
                 roles: [],
                 user_entity_type: nil
             }
    end

    test "points the user entity type at its new name when it is renamed" do
      model =
        empty()
        |> fold([%{op: :create_entity_type, entity_type: MyApp.User, line: 3}])
        |> Map.put(:user_entity_type, MyApp.User)

      ops = [%{op: :rename_entity_type, from: MyApp.User, to: MyApp.Account, line: 4}]

      assert fold(model, ops).user_entity_type == MyApp.Account
    end

    test "leaves the user entity type alone when another entity type is renamed" do
      model =
        empty()
        |> fold([
          %{op: :create_entity_type, entity_type: MyApp.Draft, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.User, line: 4}
        ])
        |> Map.put(:user_entity_type, MyApp.User)

      ops = [%{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 5}]

      assert fold(model, ops).user_entity_type == MyApp.User
    end

    test "clears the user entity type when it is deleted" do
      model =
        empty()
        |> fold([%{op: :create_entity_type, entity_type: MyApp.User, line: 3}])
        |> Map.put(:user_entity_type, MyApp.User)

      ops = [
        %{op: :delete_role_grants, line: 4},
        %{op: :delete_entity_type, entity_type: MyApp.User, line: 5}
      ]

      assert fold(model, ops).user_entity_type == nil
    end

    test "leaves the user entity type alone when another entity type is deleted" do
      model =
        empty()
        |> fold([
          %{op: :create_entity_type, entity_type: MyApp.Draft, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.User, line: 4}
        ])
        |> Map.put(:user_entity_type, MyApp.User)

      ops = [%{op: :delete_entity_type, entity_type: MyApp.Draft, line: 5}]

      assert fold(model, ops).user_entity_type == MyApp.User
    end

    test "sets an entity type as the user entity type" do
      model = fold(empty(), [%{op: :create_entity_type, entity_type: MyApp.User, line: 3}])
      ops = [%{op: :set_user_entity_type, entity_type: MyApp.User, line: 4}]

      assert fold(model, ops).user_entity_type == MyApp.User
    end

    test "changes the user entity type to another one" do
      model =
        empty()
        |> fold([
          %{op: :create_entity_type, entity_type: MyApp.Account, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.User, line: 4}
        ])
        |> Map.put(:user_entity_type, MyApp.User)

      ops = [
        %{op: :delete_role_grants, line: 5},
        %{op: :set_user_entity_type, entity_type: MyApp.Account, line: 6}
      ]

      assert fold(model, ops).user_entity_type == MyApp.Account
    end

    test "sets a user entity type once the previous one was removed" do
      model =
        empty()
        |> fold([
          %{op: :create_entity_type, entity_type: MyApp.Account, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.User, line: 4}
        ])
        |> Map.put(:user_entity_type, MyApp.User)

      ops = [
        %{op: :delete_role_grants, line: 5},
        %{op: :set_user_entity_type, entity_type: nil, line: 6},
        %{op: :set_user_entity_type, entity_type: MyApp.Account, line: 7}
      ]

      assert fold(model, ops).user_entity_type == MyApp.Account
    end

    test "keeps the model unchanged when setting the user entity type already set" do
      model =
        empty()
        |> fold([%{op: :create_entity_type, entity_type: MyApp.User, line: 3}])
        |> Map.put(:user_entity_type, MyApp.User)

      ops = [%{op: :set_user_entity_type, entity_type: MyApp.User, line: 4}]

      assert fold(model, ops) == model
    end

    test "removes the user entity type with nil" do
      model =
        empty()
        |> fold([%{op: :create_entity_type, entity_type: MyApp.User, line: 3}])
        |> Map.put(:user_entity_type, MyApp.User)

      ops = [
        %{op: :delete_role_grants, line: 4},
        %{op: :set_user_entity_type, entity_type: nil, line: 5}
      ]

      assert fold(model, ops).user_entity_type == nil
    end

    test "needs no grant deletion when the user entity type follows a rename" do
      model =
        empty()
        |> fold([%{op: :create_entity_type, entity_type: MyApp.User, line: 3}])
        |> Map.put(:user_entity_type, MyApp.User)

      # The rename carries the user entity type, so the later op re-sets what it already holds -
      # no rows moved, so no grant is left describing the wrong ones.
      ops = [
        %{op: :rename_entity_type, from: MyApp.User, to: MyApp.Account, line: 4},
        %{op: :set_user_entity_type, entity_type: MyApp.Account, line: 5}
      ]

      assert fold(model, ops).user_entity_type == MyApp.Account
    end

    test "accepts the grant deletion anywhere in the file" do
      model =
        empty()
        |> fold([
          %{op: :create_entity_type, entity_type: MyApp.Account, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.User, line: 4}
        ])
        |> Map.put(:user_entity_type, MyApp.User)

      # Position is the renderer's job - it always empties the store before the ops that
      # re-point it, whatever order the file lists them in.
      ops = [
        %{op: :set_user_entity_type, entity_type: MyApp.Account, line: 5},
        %{op: :delete_role_grants, line: 6}
      ]

      assert fold(model, ops).user_entity_type == MyApp.Account
    end

    test "carries a job's actor through a user entity type that arrives, changes, is renamed and goes" do
      actor = fn model -> model.entity_types[MyApp.Job].relationships end

      created =
        fold(empty(), [
          %{op: :create_entity_type, entity_type: MyApp.Account, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.Job, line: 4},
          %{op: :create_entity_type, entity_type: MyApp.User, line: 5}
        ])

      arrived =
        fold(created, [
          %{
            op: :add_relationship,
            entity_type: MyApp.Job,
            name: :actor,
            type: MyApp.User,
            opts: [optional: true],
            line: 3
          },
          %{op: :set_user_entity_type, entity_type: MyApp.User, line: 4}
        ])

      assert arrived.user_entity_type == MyApp.User
      assert actor.(arrived) == [{:actor, MyApp.User, [optional: true]}]

      moved =
        fold(arrived, [
          %{
            op: :update_relationship,
            entity_type: MyApp.Job,
            name: :actor,
            changes: [type: MyApp.Account],
            line: 3
          },
          %{op: :delete_role_grants, line: 4},
          %{op: :set_user_entity_type, entity_type: MyApp.Account, line: 5}
        ])

      assert moved.user_entity_type == MyApp.Account
      assert actor.(moved) == [{:actor, MyApp.Account, [optional: true]}]

      renamed =
        fold(moved, [%{op: :rename_entity_type, from: MyApp.Account, to: MyApp.Member, line: 3}])

      assert renamed.user_entity_type == MyApp.Member
      assert actor.(renamed) == [{:actor, MyApp.Member, [optional: true]}]

      gone =
        fold(renamed, [
          %{op: :delete_relationship, entity_type: MyApp.Job, name: :actor, line: 3},
          %{op: :delete_role_grants, line: 4},
          %{op: :set_user_entity_type, entity_type: nil, line: 5}
        ])

      assert gone.user_entity_type == nil
      assert actor.(gone) == []
    end

    test "points the relationships targeting a renamed entity type at its new name" do
      model = %{
        empty()
        | entity_types: %{
            MyApp.Draft => %{attributes: [], relationships: [], roles: [], uniques: []},
            MyApp.Task => %{
              attributes: [],
              relationships: [
                {:draft, MyApp.Draft, []},
                {:drafts, [MyApp.Draft], []},
                {:other, MyApp.Other, []}
              ],
              roles: [],
              uniques: []
            }
          },
          roles: [],
          user_entity_type: nil
      }

      ops = [%{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 3}]

      assert fold(model, ops) == %{
               empty()
               | entity_types: %{
                   MyApp.Sketch => %{attributes: [], relationships: [], roles: [], uniques: []},
                   MyApp.Task => %{
                     attributes: [],
                     relationships: [
                       {:draft, MyApp.Sketch, []},
                       {:drafts, [MyApp.Sketch], []},
                       {:other, MyApp.Other, []}
                     ],
                     roles: [],
                     uniques: []
                   }
                 },
                 roles: [],
                 user_entity_type: nil
             }
    end

    test "raises when creating an entity type that already exists" do
      model = fold(empty(), [%{op: :create_entity_type, entity_type: MyApp.Task, line: 3}])
      ops = [%{op: :create_entity_type, entity_type: MyApp.Task, line: 4}]

      expected_msg =
        "entity type MyApp.Task already exists at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when deleting an entity type that does not exist" do
      ops = [%{op: :delete_entity_type, entity_type: MyApp.Task, line: 3}]

      expected_msg = "no such entity type MyApp.Task at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(empty(), ops) end
    end

    test "raises when renaming an entity type that does not exist" do
      ops = [%{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 3}]

      expected_msg = "no such entity type MyApp.Draft at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(empty(), ops) end
    end

    test "raises when renaming an entity type to a name that already exists" do
      model =
        fold(empty(), [
          %{op: :create_entity_type, entity_type: MyApp.Draft, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.Sketch, line: 4}
        ])

      ops = [%{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 5}]

      expected_msg = "entity type MyApp.Sketch already exists at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when adding a unique to-many relationship" do
      model = task_model(%{})

      ops = [
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :tags,
          type: [MyApp.Tag],
          opts: [unique: true],
          line: 3
        }
      ]

      expected_msg =
        "unique relationship :tags on MyApp.Task is to-many at this point in migration history - unique applies to a to-one relationship, and a to-many holds no reference to repeat"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when a change leaves a to-many relationship unique" do
      model = task_model(%{relationships: [{:owner, MyApp.User, [unique: true]}]})

      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          changes: [type: [MyApp.User]],
          line: 3
        }
      ]

      expected_msg =
        "unique relationship :owner on MyApp.Task is to-many at this point in migration history - unique applies to a to-one relationship, and a to-many holds no reference to repeat"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when adding a key that is not a list of 2 to 32 distinct field names" do
      model = task_model(%{attributes: [{:kind, :string, []}, {:slug, :string, []}]})

      too_many =
        ~w(f1 f2 f3 f4 f5 f6 f7 f8 f9 f10 f11 f12 f13 f14 f15 f16 f17 f18 f19 f20 f21 f22 f23 f24 f25 f26 f27 f28 f29 f30 f31 f32 f33)a

      Enum.each(
        [[:slug], [:slug, :slug], :slug, [:kind, "slug"], [:kind | :slug], too_many],
        fn fields ->
          ops = [%{op: :add_unique, entity_type: MyApp.Task, fields: fields, opts: [], line: 3}]

          expected_msg =
            "invalid key #{inspect(fields)} on MyApp.Task - a key is a list of 2 to 32 distinct field names"

          assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
        end
      )
    end

    test "raises when adding a key with a condition on a field outside the key" do
      model =
        task_model(%{
          attributes: [
            {:kind, :string, []},
            {:slug, :string, []},
            {:title, :string, [optional: true]}
          ]
        })

      ops = [
        %{
          op: :add_unique,
          entity_type: MyApp.Task,
          fields: [:kind, :slug],
          opts: [when: [slug: {:!=, nil}, title: {:!=, nil}]],
          line: 3
        }
      ]

      expected_msg =
        "key [:kind, :slug] on MyApp.Task has a condition on :title, which is not a field of the key - a key's condition takes only != nil checks on the key's own fields"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when adding a key with options other than a list of != nil checks" do
      model = task_model(%{attributes: [{:kind, :string, []}, {:slug, :string, []}]})

      Enum.each(
        [
          [unknown: true],
          [when: []],
          [when: [slug: {:!=, nil}], when: [kind: {:!=, nil}]],
          [when: [slug: {:==, nil}]],
          [when: [slug: {:!=, 1}]],
          [when: [{"slug", {:!=, nil}}]],
          [when: [{:slug, {:!=, nil}} | :kind]],
          [when: {:slug, {:!=, nil}}],
          :when,
          nil
        ],
        fn opts ->
          ops = [
            %{
              op: :add_unique,
              entity_type: MyApp.Task,
              fields: [:kind, :slug],
              opts: opts,
              line: 3
            }
          ]

          expected_msg =
            "invalid options #{inspect(opts)} of key [:kind, :slug] on MyApp.Task - a key takes only when:, a list of {field, {:!=, nil}} checks"

          assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
        end
      )
    end

    test "adds a key of 32 fields" do
      names =
        ~w(f1 f2 f3 f4 f5 f6 f7 f8 f9 f10 f11 f12 f13 f14 f15 f16 f17 f18 f19 f20 f21 f22 f23 f24 f25 f26 f27 f28 f29 f30 f31 f32)a

      model = task_model(%{attributes: Enum.map(names, &{&1, :integer, []})})

      ops = [%{op: :add_unique, entity_type: MyApp.Task, fields: names, opts: [], line: 3}]

      assert fold(model, ops).entity_types[MyApp.Task].uniques == [{names, []}]
    end

    test "raises when adding a key naming a field its entity type does not hold" do
      model = task_model(%{attributes: [{:slug, :string, []}]})

      ops = [
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:kind, :slug], opts: [], line: 3}
      ]

      expected_msg =
        "key [:kind, :slug] on MyApp.Task names :kind, which is not an attribute or a to-one relationship of it at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when adding a key naming a to-many relationship" do
      model =
        task_model(%{
          attributes: [{:slug, :string, []}],
          relationships: [{:tags, [MyApp.Tag], []}]
        })

      ops = [
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:slug, :tags], opts: [], line: 3}
      ]

      expected_msg =
        "key [:slug, :tags] on MyApp.Task names :tags, a to-many relationship at this point in migration history - a to-many holds no reference a row could repeat"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when adding a key over the fields of an existing one, in any order" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, []}],
          uniques: [{[:kind, :slug], []}]
        })

      Enum.each([[:kind, :slug], [:slug, :kind]], fn fields ->
        ops = [%{op: :add_unique, entity_type: MyApp.Task, fields: fields, opts: [], line: 3}]

        expected_msg =
          "key [:kind, :slug] already exists on MyApp.Task at this point in migration history"

        assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
      end)
    end

    test "raises when adding a key to an entity type that does not exist" do
      ops = [
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:kind, :slug], opts: [], line: 3}
      ]

      expected_msg = "no such entity type MyApp.Task at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(empty(), ops) end
    end

    test "raises when deleting a key that does not exist, naming the keys that do" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, []}, {:title, :string, []}],
          uniques: [{[:kind, :slug], []}, {[:kind, :title], []}]
        })

      Enum.each([[:slug, :title], [:slug | :title], :slug], fn fields ->
        ops = [%{op: :delete_unique, entity_type: MyApp.Task, fields: fields, line: 3}]

        expected_msg =
          "no such key #{inspect(fields)} on MyApp.Task at this point in migration history - its keys are: [:kind, :slug], [:kind, :title]"

        assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
      end)
    end

    test "raises when deleting a key from an entity type that has none" do
      model = task_model(%{attributes: [{:kind, :string, []}, {:slug, :string, []}]})

      ops = [%{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug], line: 3}]

      expected_msg = "no such key [:kind, :slug] on MyApp.Task at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when deleting a key spelled in another order, naming its spelling" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, []}],
          uniques: [{[:kind, :slug], []}]
        })

      ops = [%{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3}]

      expected_msg =
        "no such key [:slug, :kind] on MyApp.Task at this point in migration history - the key over these fields is [:kind, :slug]"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when a member is added under the name of another kind's member a key names" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, []}],
          relationships: [{:owner, MyApp.User, []}],
          uniques: [{[:kind, :slug], []}, {[:owner, :slug], []}]
        })

      attribute_op = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :owner,
        type: :string,
        opts: [optional: true],
        line: 3
      }

      relationship_op = %{
        op: :add_relationship,
        entity_type: MyApp.Task,
        name: :kind,
        type: MyApp.User,
        opts: [],
        line: 3
      }

      assert_error Hologram.CompileError,
                   "attribute :owner on MyApp.Task would share its name with a field of key [:owner, :slug] at this point in migration history - delete the key first with `delete_unique [:owner, :slug]`",
                   fn -> fold(model, [attribute_op]) end

      assert_error Hologram.CompileError,
                   "relationship :kind on MyApp.Task would share its name with a field of key [:kind, :slug] at this point in migration history - delete the key first with `delete_unique [:kind, :slug]`",
                   fn -> fold(model, [relationship_op]) end
    end

    test "raises when a member is renamed to the name of another kind's member a key names" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, []}],
          relationships: [{:author, MyApp.User, []}, {:owner, MyApp.User, []}],
          uniques: [{[:kind, :slug], []}, {[:owner, :slug], []}]
        })

      attribute_op = %{
        op: :rename_attribute,
        entity_type: MyApp.Task,
        from: :kind,
        to: :owner,
        line: 3
      }

      relationship_op = %{
        op: :rename_relationship,
        entity_type: MyApp.Task,
        from: :author,
        to: :kind,
        line: 3
      }

      assert_error Hologram.CompileError,
                   "attribute :owner on MyApp.Task would share its name with a field of key [:owner, :slug] at this point in migration history - delete the key first with `delete_unique [:owner, :slug]`",
                   fn -> fold(model, [attribute_op]) end

      assert_error Hologram.CompileError,
                   "relationship :kind on MyApp.Task would share its name with a field of key [:kind, :slug] at this point in migration history - delete the key first with `delete_unique [:kind, :slug]`",
                   fn -> fold(model, [relationship_op]) end
    end

    test "raises when a key's field is renamed to the name of another kind's member" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, []}],
          relationships: [{:owner, MyApp.User, []}, {:team, MyApp.Group, []}],
          uniques: [{[:kind, :slug], []}, {[:team, :slug], []}]
        })

      attribute_op = %{
        op: :rename_attribute,
        entity_type: MyApp.Task,
        from: :kind,
        to: :owner,
        line: 3
      }

      relationship_op = %{
        op: :rename_relationship,
        entity_type: MyApp.Task,
        from: :team,
        to: :kind,
        line: 3
      }

      assert_error Hologram.CompileError,
                   "attribute :kind on MyApp.Task is named by key [:kind, :slug], and the name :owner is taken by another member at this point in migration history - delete the key first with `delete_unique [:kind, :slug]`",
                   fn -> fold(model, [attribute_op]) end

      free_model = put_in(model, [:entity_types, MyApp.Task, :uniques], [{[:team, :slug], []}])

      assert_error Hologram.CompileError,
                   "relationship :team on MyApp.Task is named by key [:team, :slug], and the name :kind is taken by another member at this point in migration history - delete the key first with `delete_unique [:team, :slug]`",
                   fn -> fold(free_model, [relationship_op]) end
    end

    test "renames a member no key names to the name of another kind's member no key names" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:size, :string, []}, {:slug, :string, []}],
          relationships: [{:owner, MyApp.User, []}],
          uniques: [{[:size, :slug], []}]
        })

      ops = [%{op: :rename_attribute, entity_type: MyApp.Task, from: :kind, to: :owner, line: 3}]

      assert fold(model, ops).entity_types[MyApp.Task].uniques == [{[:size, :slug], []}]
    end

    test "raises when adding a key naming a name an attribute and a relationship share" do
      model =
        task_model(%{
          attributes: [{:owner, :string, []}, {:slug, :string, []}],
          relationships: [{:owner, MyApp.User, []}]
        })

      ops = [
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:owner, :slug], opts: [], line: 3}
      ]

      expected_msg =
        "key [:owner, :slug] on MyApp.Task names :owner, which is both an attribute and a relationship at this point in migration history - a key names one field"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when deleting an attribute a key names" do
      model =
        task_model(%{
          attributes: [{:kind, :string, []}, {:slug, :string, []}],
          uniques: [{[:kind, :slug], []}]
        })

      ops = [%{op: :delete_attribute, entity_type: MyApp.Task, name: :slug, line: 3}]

      expected_msg =
        "attribute :slug on MyApp.Task is named by key [:kind, :slug] at this point in migration history - delete the key first with `delete_unique [:kind, :slug]`"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when deleting a relationship a key names" do
      model =
        task_model(%{
          attributes: [{:slug, :string, []}],
          relationships: [{:owner, MyApp.User, []}],
          uniques: [{[:owner, :slug], []}]
        })

      ops = [%{op: :delete_relationship, entity_type: MyApp.Task, name: :owner, line: 3}]

      expected_msg =
        "relationship :owner on MyApp.Task is named by key [:owner, :slug] at this point in migration history - delete the key first with `delete_unique [:owner, :slug]`"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when a to-one relationship a key names becomes to-many" do
      model =
        task_model(%{
          attributes: [{:slug, :string, []}],
          relationships: [{:owner, MyApp.User, []}],
          uniques: [{[:owner, :slug], []}]
        })

      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          changes: [type: [MyApp.User]],
          line: 3
        }
      ]

      expected_msg =
        "relationship :owner on MyApp.Task becomes to-many, and key [:owner, :slug] names it at this point in migration history - a to-many holds no reference a row could repeat - delete the key first with `delete_unique [:owner, :slug]`"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "changes a to-one relationship a key names while it stays to-one" do
      model =
        task_model(%{
          attributes: [{:slug, :string, []}],
          relationships: [{:owner, MyApp.User, []}],
          uniques: [{[:owner, :slug], []}]
        })

      ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          changes: [type: MyApp.Account],
          line: 3
        }
      ]

      assert fold(model, ops).entity_types[MyApp.Task].relationships == [
               {:owner, MyApp.Account, []}
             ]
    end

    test "raises on an unresolved draft op" do
      ops = [%{op: :resolve!, kind: :attributes, payload: [], line: 7}]

      expected_msg =
        "unresolved resolve! op at line 7 - " <>
          "a draft migration is resolved by hand before it can be replayed"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(empty(), ops) end
    end

    test "raises when adding a member that already exists" do
      model = task_model(%{attributes: [{:title, :string, []}]})

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :title,
          type: :string,
          opts: [],
          line: 3
        }
      ]

      expected_msg =
        "attribute :title already exists on MyApp.Task at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when changing a member that does not exist" do
      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :title,
          changes: [type: :string],
          line: 3
        }
      ]

      expected_msg = "no such attribute :title on MyApp.Task at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn ->
        fold(task_model(%{}), ops)
      end
    end

    test "raises when a required attribute is added to an entity type the history carries" do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :title,
          type: :string,
          opts: [],
          line: 3
        }
      ]

      expected_msg =
        "required attributes added without a value for existing rows - " <>
          ":title on MyApp.Task - declare backfill: <value> for a one-time value, " <>
          "default: <value> to give every row one, or optional: true to leave them empty"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(task_model(%{}), ops) end
    end

    test "raises when a required to-one is added to a type the file didn't create" do
      ops = [
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          type: MyApp.Task,
          opts: [],
          line: 3
        }
      ]

      expected_msg =
        "required to-one relationships added without a value for existing rows - " <>
          ":owner on MyApp.Task - declare backfill: <entity or id> for a one-time value, or " <>
          "optional: true to leave them empty"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(task_model(%{}), ops) end
    end

    test "accepts a to-one that is optional, carries a backfill or is a to-many" do
      for {type, opts} <- [
            {MyApp.Task, [optional: true]},
            {MyApp.Task, [backfill: "018f0000-0000-7000-8000-000000000000"]},
            {[MyApp.Task], []}
          ] do
        op = %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          type: type,
          opts: opts,
          line: 3
        }

        assert %{entity_types: %{MyApp.Task => %{relationships: [{:owner, ^type, _opts}]}}} =
                 fold(task_model(%{}), [op])
      end
    end

    test "accepts a required to-one on a type the file creates" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Job, line: 2},
        %{
          op: :add_relationship,
          entity_type: MyApp.Job,
          name: :task,
          type: MyApp.Task,
          opts: [],
          line: 3
        }
      ]

      assert %{entity_types: %{MyApp.Job => _entry}} = fold(task_model(%{}), ops)
    end

    test "raises when a required attribute is added with a default carrying no value" do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :title,
          type: :string,
          opts: [default: nil],
          line: 3
        }
      ]

      # nil is what the option's own absence means, and normalization drops it - so this
      # leaves the rows exactly as empty-handed as writing no default at all.
      expected_msg =
        "required attributes added without a value for existing rows - " <>
          ":title on MyApp.Task - declare backfill: <value> for a one-time value, " <>
          "default: <value> to give every row one, or optional: true to leave them empty"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(task_model(%{}), ops) end
    end

    test "allows a required attribute on an entity type created by the same ops" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Comment, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Comment,
          name: :body,
          type: :string,
          opts: [],
          line: 4
        }
      ]

      # The table is born here, so there are no rows to leave without a value.
      assert %{entity_types: entity_types} = fold(task_model(%{}), ops)
      assert entity_types[MyApp.Comment].attributes == [{:body, :string, []}]
    end

    test "allows a required attribute on an entity type the same ops created and renamed" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Job, line: 3},
        %{op: :rename_entity_type, from: MyApp.Job, to: MyApp.Work, line: 4},
        %{
          op: :add_attribute,
          entity_type: MyApp.Work,
          name: :code,
          type: :integer,
          opts: [],
          line: 5
        }
      ]

      assert %{entity_types: entity_types} = fold(task_model(%{}), ops)
      assert entity_types[MyApp.Work].attributes == [{:code, :integer, []}]
    end

    # The add lands on Task's table and its rows - the Task the ops create afterwards is a
    # new, empty table that only takes the name.
    test "raises when a required attribute is added before the same ops create another entity type under its name" do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :code,
          type: :integer,
          opts: [],
          line: 3
        },
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 4},
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 5}
      ]

      expected_msg =
        "required attributes added without a value for existing rows - " <>
          ":code on MyApp.Task - declare backfill: <value> for a one-time value, " <>
          "default: <value> to give every row one, or optional: true to leave them empty"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(task_model(%{}), ops) end
    end

    test "raises when a required attribute is added to an entity type taking the name of one the same ops created and deleted" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Job, line: 3},
        %{op: :delete_entity_type, entity_type: MyApp.Job, line: 4},
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 5},
        %{
          op: :add_attribute,
          entity_type: MyApp.Job,
          name: :code,
          type: :integer,
          opts: [],
          line: 6
        }
      ]

      expected_msg =
        "required attributes added without a value for existing rows - " <>
          ":code on MyApp.Job - declare backfill: <value> for a one-time value, " <>
          "default: <value> to give every row one, or optional: true to leave them empty"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(task_model(%{}), ops) end
    end

    test "raises when a required attribute is added to an entity type taking the name a created one was renamed away from" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Job, line: 3},
        %{op: :rename_entity_type, from: MyApp.Job, to: MyApp.Work, line: 4},
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 5},
        %{
          op: :add_attribute,
          entity_type: MyApp.Job,
          name: :code,
          type: :integer,
          opts: [],
          line: 6
        }
      ]

      expected_msg =
        "required attributes added without a value for existing rows - " <>
          ":code on MyApp.Job - declare backfill: <value> for a one-time value, " <>
          "default: <value> to give every row one, or optional: true to leave them empty"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(task_model(%{}), ops) end
    end

    for {kind, label} <- [add_relationship: "added", update_relationship: "changed"] do
      test "raises when a required attribute is added below a create backfill on an #{label} to-one into a type the same ops created" do
        add_op = %{
          op: :add_attribute,
          entity_type: MyApp.Job,
          name: :code,
          type: :integer,
          opts: [],
          line: 8
        }

        creating_ops = creating_ops(unquote(kind))
        ops = creating_ops ++ List.wrap(add_op)

        expected_msg =
          "required attributes added without a value for existing rows - " <>
            ":code on MyApp.Job - declare backfill: <value> for a one-time value, " <>
            "default: <value> to give every row one, or optional: true to leave them empty"

        assert_error Hologram.CompileError, expected_msg, fn -> fold(task_model(%{}), ops) end
      end

      test "raises when a required to-one is added below a create backfill on an #{label} to-one into a type the same ops created and renamed" do
        ops =
          creating_ops(unquote(kind)) ++
            [
              %{op: :rename_entity_type, from: MyApp.Job, to: MyApp.Work, line: 7},
              %{
                op: :add_relationship,
                entity_type: MyApp.Work,
                name: :task,
                type: MyApp.Task,
                opts: [],
                line: 8
              }
            ]

        expected_msg =
          "required to-one relationships added without a value for existing rows - " <>
            ":task on MyApp.Work - declare backfill: <entity or id> for a one-time value, or " <>
            "optional: true to leave them empty"

        assert_error Hologram.CompileError, expected_msg, fn -> fold(task_model(%{}), ops) end
      end

      test "allows a required attribute above a create backfill on an #{label} to-one" do
        [create_op | later_ops] = creating_ops(unquote(kind))

        add_op = %{
          op: :add_attribute,
          entity_type: MyApp.Job,
          name: :code,
          type: :integer,
          opts: [],
          line: 4
        }

        assert %{entity_types: entity_types} =
                 fold(task_model(%{}), [create_op, add_op | later_ops])

        assert entity_types[MyApp.Job].attributes == [{:code, :integer, []}]
      end
    end

    test "allows a required attribute below a create backfill into another type" do
      ops =
        creating_ops(:add_relationship) ++
          [
            %{op: :create_entity_type, entity_type: MyApp.Other, line: 7},
            %{
              op: :add_attribute,
              entity_type: MyApp.Other,
              name: :code,
              type: :integer,
              opts: [],
              line: 8
            }
          ]

      assert %{entity_types: entity_types} = fold(task_model(%{}), ops)
      assert entity_types[MyApp.Other].attributes == [{:code, :integer, []}]
    end

    test "allows a required attribute carrying a backfill" do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :title,
          type: :string,
          opts: [backfill: "untitled"],
          line: 3
        }
      ]

      # The backfill is a transition value, so it never reaches the model it unblocks.
      assert %{entity_types: entity_types} = fold(task_model(%{}), ops)
      assert entity_types[MyApp.Task].attributes == [{:title, :string, []}]
    end

    test "allows a required attribute carrying a false default" do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :archived,
          type: :boolean,
          opts: [default: false],
          line: 3
        }
      ]

      # false is a value the rows can receive - only :default's own neutral, nil, leaves
      # them without one.
      assert %{entity_types: entity_types} = fold(task_model(%{}), ops)
      assert entity_types[MyApp.Task].attributes == [{:archived, :boolean, [default: false]}]
    end

    test "raises when a backfill carries no value" do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :status,
          type: :string,
          opts: [backfill: nil],
          line: 3
        }
      ]

      expected_msg =
        "backfill: nil on attribute :status of MyApp.Task - a backfill is the value " <>
          "existing rows receive, so it needs one - make the attribute optional: true " <>
          "instead, or declare backfill: <value>"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(task_model(%{}), ops) end
    end

    test "raises when a deleted entity type is still targeted by a relationship" do
      model =
        fold(empty(), [
          %{op: :create_entity_type, entity_type: MyApp.User, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
          %{
            op: :add_relationship,
            entity_type: MyApp.Task,
            name: :author,
            type: MyApp.User,
            opts: [],
            line: 5
          }
        ])

      ops = [%{op: :delete_entity_type, entity_type: MyApp.User, line: 3}]

      expected_msg =
        "relationship targets deleted at this point in migration history - " <>
          ":author on MyApp.Task targets MyApp.User - delete the relationship in the " <>
          "migration that deletes its target, or an earlier one"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "allows a migration deleting an entity type before the relationship targeting it" do
      model =
        fold(empty(), [
          %{op: :create_entity_type, entity_type: MyApp.User, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
          %{
            op: :add_relationship,
            entity_type: MyApp.Task,
            name: :author,
            type: MyApp.User,
            opts: [],
            line: 5
          }
        ])

      # The order the generator emits - what a file leaves behind is what counts, not the
      # order its ops take to get there.
      ops = [
        %{op: :delete_entity_type, entity_type: MyApp.User, line: 3},
        %{op: :delete_relationship, entity_type: MyApp.Task, name: :author, line: 4}
      ]

      assert %{entity_types: entity_types} = fold(model, ops)
      assert Map.keys(entity_types) == [MyApp.Task]
      assert entity_types[MyApp.Task].relationships == []
    end

    test "allows a migration deleting and recreating an entity type a relationship targets" do
      model =
        fold(empty(), [
          %{op: :create_entity_type, entity_type: MyApp.User, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
          %{
            op: :add_relationship,
            entity_type: MyApp.Task,
            name: :author,
            type: MyApp.User,
            opts: [],
            line: 5
          }
        ])

      ops = [
        %{op: :delete_entity_type, entity_type: MyApp.User, line: 3},
        %{op: :create_entity_type, entity_type: MyApp.User, line: 4}
      ]

      assert %{entity_types: entity_types} = fold(model, ops)

      names =
        entity_types
        |> Map.keys()
        |> Enum.sort()

      assert names == [MyApp.Task, MyApp.User]
      assert entity_types[MyApp.Task].relationships == [{:author, MyApp.User, []}]
    end

    test "raises when adding an :enum attribute without values" do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :status,
          type: :enum,
          opts: [],
          line: 3
        }
      ]

      expected_msg = "adding attribute :status to MyApp.Task as :enum requires values:"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(task_model(%{}), ops) end
    end

    test "raises when changing an attribute to :enum without values" do
      model = task_model(%{attributes: [{:status, :string, []}]})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :status,
          changes: [type: :enum],
          line: 3
        }
      ]

      expected_msg = "changing attribute :status on MyApp.Task to :enum requires values:"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when a change carries values for an enum attribute" do
      model = task_model(%{attributes: [{:status, :enum, [values: [:todo, :done]]}]})

      ops = [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :status,
          changes: [values: [:todo, :completed]],
          line: 3
        }
      ]

      expected_msg =
        "enum values change through add_enum_value, rename_enum_value, " <>
          "delete_enum_value, or reorder_enum_values - update_attribute never " <>
          "carries values:"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when deleting a member that does not exist" do
      ops = [%{op: :delete_role, entity_type: MyApp.Task, name: :viewer, line: 3}]

      expected_msg = "no such role :viewer on MyApp.Task at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn ->
        fold(task_model(%{}), ops)
      end
    end

    test "raises when deleting a role of an entity type that other roles extend" do
      model =
        task_model(%{
          roles: [{:admin, [extends: [:viewer]]}, {:owner, [extends: [:viewer]]}, {:viewer, []}]
        })

      ops = [%{op: :delete_role, entity_type: MyApp.Task, name: :viewer, line: 3}]

      expected_msg =
        "role :viewer on MyApp.Task is extended by :admin, :owner - " <>
          "delete or change the extending roles first"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when renaming a member that does not exist" do
      ops = [
        %{op: :rename_relationship, entity_type: MyApp.Task, from: :author, to: :creator, line: 3}
      ]

      expected_msg =
        "no such relationship :author on MyApp.Task at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn ->
        fold(task_model(%{}), ops)
      end
    end

    test "raises when renaming a member to a name that already exists" do
      model = task_model(%{attributes: [{:name, :string, []}, {:title, :string, []}]})

      ops = [%{op: :rename_attribute, entity_type: MyApp.Task, from: :name, to: :title, line: 3}]

      expected_msg =
        "attribute :title already exists on MyApp.Task at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when an enum op targets a non-enum attribute" do
      model = task_model(%{attributes: [{:status, :string, []}]})

      ops = [
        %{
          op: :delete_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          value: :done,
          line: 3
        }
      ]

      expected_msg = "attribute :status on MyApp.Task is not an :enum attribute"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when adding an enum value that already exists" do
      model = task_model(%{attributes: [{:status, :enum, [values: [:todo, :done]]}]})

      ops = [
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          value: :done,
          opts: [],
          line: 3
        }
      ]

      expected_msg =
        "enum value :done already exists on attribute :status " <>
          "of MyApp.Task at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when adding an enum value with both position options" do
      model = task_model(%{attributes: [{:status, :enum, [values: [:todo, :done]]}]})

      ops = [
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          value: :doing,
          opts: [before: :done, after: :todo],
          line: 3
        }
      ]

      expected_msg = "add_enum_value takes at most one of before: and after:"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when renaming an enum value that does not exist" do
      model = task_model(%{attributes: [{:status, :enum, [values: [:todo, :done]]}]})

      ops = [
        %{
          op: :rename_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          from: :doing,
          to: :in_progress,
          line: 3
        }
      ]

      expected_msg =
        "no such enum value :doing on attribute :status " <>
          "of MyApp.Task at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when deleting an enum value that is the default" do
      model =
        task_model(%{attributes: [{:status, :enum, [default: :done, values: [:todo, :done]]}]})

      ops = [
        %{
          op: :delete_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          value: :done,
          line: 3
        }
      ]

      expected_msg =
        "enum value :done is the default of attribute :status on MyApp.Task - " <>
          "change the default before deleting the value"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when a reorder is not a permutation of the current values" do
      model = task_model(%{attributes: [{:status, :enum, [values: [:todo, :done]]}]})

      ops = [
        %{
          op: :reorder_enum_values,
          entity_type: MyApp.Task,
          attribute: :status,
          values: [:todo, :completed],
          line: 3
        }
      ]

      expected_msg =
        "reorder_enum_values changes order only - :done is missing and :completed is new - " <>
          "a rename is rename_enum_value, a removal is delete_enum_value, " <>
          "an addition is add_enum_value"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when adding a global role that already exists" do
      model = fold(empty(), [%{op: :create_role, role: MyApp.Roles.Admin, opts: [], line: 3}])
      ops = [%{op: :create_role, role: MyApp.Roles.Admin, opts: [], line: 4}]

      expected_msg = "role MyApp.Roles.Admin already exists at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when deleting a global role that does not exist" do
      ops = [%{op: :delete_role, role: MyApp.Roles.Admin, line: 3}]

      expected_msg = "no such role MyApp.Roles.Admin at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(empty(), ops) end
    end

    test "raises when deleting a global role that other roles extend" do
      model =
        fold(empty(), [
          %{op: :create_role, role: MyApp.Roles.Admin, opts: [], line: 3},
          %{
            op: :create_role,
            role: MyApp.Roles.Owner,
            opts: [extends: MyApp.Roles.Admin],
            line: 4
          }
        ])

      ops = [%{op: :delete_role, role: MyApp.Roles.Admin, line: 5}]

      expected_msg =
        "role MyApp.Roles.Admin is extended by MyApp.Roles.Owner - " <>
          "delete or change the extending roles first"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when setting a user entity type that does not exist" do
      ops = [%{op: :set_user_entity_type, entity_type: MyApp.Ghost, line: 3}]

      expected_msg = "no such entity type MyApp.Ghost at this point in migration history"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(empty(), ops) end
    end

    test "raises when the user entity type changes without deleting the grants" do
      model =
        empty()
        |> fold([
          %{op: :create_entity_type, entity_type: MyApp.Account, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.User, line: 4}
        ])
        |> Map.put(:user_entity_type, MyApp.User)

      ops = [%{op: :set_user_entity_type, entity_type: MyApp.Account, line: 5}]

      expected_msg =
        "the user entity type changes from MyApp.User to MyApp.Account, and role " <>
          "grants reference MyApp.User rows - add `delete_role_grants()` above it, which " <>
          "empties the role grant store in the same migration"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "accepts a user entity type change whose grants an earlier piece deleted" do
      model =
        empty()
        |> fold([
          %{op: :create_entity_type, entity_type: MyApp.Account, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.User, line: 4}
        ])
        |> Map.put(:user_entity_type, MyApp.User)

      ops = [%{op: :set_user_entity_type, entity_type: MyApp.Account, line: 5}]

      assert fold(model, ops, grants_deleted: true).user_entity_type == MyApp.Account
    end

    test "raises when the user entity type is removed without deleting the grants" do
      model =
        empty()
        |> fold([%{op: :create_entity_type, entity_type: MyApp.User, line: 3}])
        |> Map.put(:user_entity_type, MyApp.User)

      ops = [%{op: :set_user_entity_type, entity_type: nil, line: 4}]

      expected_msg =
        "the user entity type is removed, and role grants reference MyApp.User " <>
          "rows - add `delete_role_grants()` above it, which empties the role grant " <>
          "store in the same migration"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when the user entity type is deleted without deleting the grants" do
      model =
        empty()
        |> fold([%{op: :create_entity_type, entity_type: MyApp.User, line: 3}])
        |> Map.put(:user_entity_type, MyApp.User)

      ops = [%{op: :delete_entity_type, entity_type: MyApp.User, line: 4}]

      expected_msg =
        "the designated user entity type MyApp.User is deleted, and role grants " <>
          "reference MyApp.User rows - add `delete_role_grants()` above it, which " <>
          "empties the role grant store in the same migration"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when the user entity type is deleted and another one set" do
      model =
        empty()
        |> fold([
          %{op: :create_entity_type, entity_type: MyApp.Account, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.User, line: 4}
        ])
        |> Map.put(:user_entity_type, MyApp.User)

      # The user entity type the later op names is beside the point - the grants describe rows
      # the deletion takes away, so the delete is where this stops.
      ops = [
        %{op: :delete_entity_type, entity_type: MyApp.User, line: 5},
        %{op: :set_user_entity_type, entity_type: MyApp.Account, line: 6}
      ]

      expected_msg =
        "the designated user entity type MyApp.User is deleted, and role grants " <>
          "reference MyApp.User rows - add `delete_role_grants()` above it, which " <>
          "empties the role grant store in the same migration"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end

    test "raises when the user entity type is renamed and then deleted" do
      model =
        empty()
        |> fold([%{op: :create_entity_type, entity_type: MyApp.User, line: 3}])
        |> Map.put(:user_entity_type, MyApp.User)

      ops = [
        %{op: :rename_entity_type, from: MyApp.User, to: MyApp.Account, line: 4},
        %{op: :delete_entity_type, entity_type: MyApp.Account, line: 5}
      ]

      expected_msg =
        "the designated user entity type MyApp.Account is deleted, and role grants " <>
          "reference MyApp.Account rows - add `delete_role_grants()` above it, which " <>
          "empties the role grant store in the same migration"

      assert_error Hologram.CompileError, expected_msg, fn -> fold(model, ops) end
    end
  end

  describe "fold/2, backfills" do
    test "leaves the backfill out of the model" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 1},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :code,
          type: :string,
          opts: [backfill: "ok"],
          line: 2
        }
      ]

      assert fold(empty(), ops).entity_types[MyApp.Task].attributes == [{:code, :string, []}]
    end

    test "doesn't judge a backfill, so an applied file replays whatever the rules are now" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 1},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :code,
          type: :string,
          opts: [max_length: 2, backfill: "long"],
          line: 2
        }
      ]

      assert fold(empty(), ops).entity_types[MyApp.Task].attributes ==
               [{:code, :string, [max_length: 2]}]
    end
  end

  describe "fold/2, old_clients_get" do
    test "doesn't judge one, so an applied file replays whatever the rules are now" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 1},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :code,
          type: :string,
          opts: [],
          line: 2
        },
        %{
          op: :delete_attribute,
          entity_type: MyApp.Task,
          name: :code,
          opts: [old_clients_get: 5],
          line: 3
        }
      ]

      assert fold(empty(), ops).entity_types[MyApp.Task].attributes == []
    end

    test "gives the model the ops give without it" do
      task_model =
        task_model(%{
          attributes: [
            {:notes, :string, []},
            {:status, :enum, [values: [:done, :todo]]},
            {:title, :string, []}
          ],
          relationships: [{:creator, MyApp.Task, []}, {:owner, MyApp.Task, []}]
        })

      pre_model =
        put_in(task_model.entity_types[MyApp.Comment], task_model.entity_types[MyApp.Task])

      ops = fn options ->
        deletes = [
          %{op: :delete_attribute, entity_type: MyApp.Task, name: :title, line: 6},
          %{op: :delete_relationship, entity_type: MyApp.Task, name: :owner, line: 7},
          %{op: :delete_entity_type, entity_type: MyApp.Comment, line: 8}
        ]

        [
          %{
            op: :add_enum_value,
            entity_type: MyApp.Task,
            attribute: :status,
            value: :in_review,
            opts: [before: :todo] ++ options,
            line: 3
          },
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :notes,
            changes: [optional: true] ++ options,
            line: 4
          },
          %{
            op: :update_relationship,
            entity_type: MyApp.Task,
            name: :creator,
            changes: [optional: true] ++ options,
            line: 5
          }
          | if(options == [], do: deletes, else: Enum.map(deletes, &Map.put(&1, :opts, options)))
        ]
      end

      bare = fold(pre_model, ops.([]))

      assert bare != pre_model
      assert fold(pre_model, ops.(old_clients_get: nil)) == bare
      assert fold(pre_model, ops.(old_clients_get: %Value{term: {:name, [:id]}})) == bare
    end
  end

  describe "fold_op/2" do
    test "applies the op" do
      model = fold(empty(), [%{op: :create_entity_type, entity_type: MyApp.Task, line: 1}])

      op = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :title,
        type: :string,
        opts: [],
        line: 2
      }

      assert fold_op(model, op).entity_types[MyApp.Task].attributes == [{:title, :string, []}]
    end

    test "leaves out the checks over a whole list of ops" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 1},
        %{op: :create_entity_type, entity_type: MyApp.User, line: 2},
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          type: MyApp.User,
          opts: [optional: true],
          line: 3
        }
      ]

      model = fold(empty(), ops)
      delete_op = %{op: :delete_entity_type, entity_type: MyApp.User, line: 4}

      refute Map.has_key?(fold_op(model, delete_op).entity_types, MyApp.User)
    end
  end

  describe "fold/3" do
    test "skips the filled-adds check when told to" do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :title,
          type: :string,
          opts: [],
          line: 3
        }
      ]

      assert %{entity_types: entity_types} =
               fold(task_model(%{}), ops, validate_filled_adds: false)

      assert entity_types[MyApp.Task].attributes == [{:title, :string, []}]
    end

    test "keeps the other file checks when told to skip the filled-adds check" do
      model =
        fold(empty(), [
          %{op: :create_entity_type, entity_type: MyApp.User, line: 3},
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
          %{
            op: :add_relationship,
            entity_type: MyApp.Task,
            name: :author,
            type: MyApp.User,
            opts: [],
            line: 5
          }
        ])

      ops = [%{op: :delete_entity_type, entity_type: MyApp.User, line: 3}]

      expected_msg =
        "relationship targets deleted at this point in migration history - " <>
          ":author on MyApp.Task targets MyApp.User - delete the relationship in the " <>
          "migration that deletes its target, or an earlier one"

      assert_error Hologram.CompileError, expected_msg, fn ->
        fold(model, ops, validate_filled_adds: false)
      end
    end
  end

  describe "from_modules/2" do
    test "carries the role grant store's fixed shape" do
      assert from_modules([Module1]).role_grant == RoleGrant.fixed_shape()
    end

    test "carries the role grant store's fixed shape when no entity type is given" do
      assert from_modules([]).role_grant == RoleGrant.fixed_shape()
    end

    test "carries the system attributes" do
      assert from_modules([Module1]).system_attributes == Entity.system_attributes()
    end

    test "carries the system attributes when no entity type is given" do
      assert from_modules([]).system_attributes == Entity.system_attributes()
    end

    test "records the designated user entity type" do
      assert from_modules([Module1, Module14]).user_entity_type == Module14
    end

    test "records no user entity type when none of the given ones is declared so" do
      assert from_modules([Module1, Module2]).user_entity_type == nil
    end

    test "derives an entry for an entity type without declarations" do
      assert from_modules([Module1]) == %{
               empty()
               | entity_types: %{
                   Module1 => %{attributes: [], relationships: [], roles: [], uniques: []}
                 },
                 roles: [],
                 user_entity_type: nil
             }
    end

    test "leaves derived fields out" do
      assert from_modules([Module32]).entity_types[Module32] == %{
               attributes: [{:name, :string, []}],
               relationships: [],
               roles: [],
               uniques: []
             }
    end

    test "records the keys declared with unique, sorted, each in its declared order" do
      assert from_modules([Module52]).entity_types[Module52].uniques == [
               {[:position, :workspace], []},
               {[:workspace, :slug], []}
             ]
    end

    test "derives attributes sorted by name" do
      assert from_modules([Module2]) == %{
               empty()
               | entity_types: %{
                   Module2 => %{
                     attributes: [
                       {:a, :boolean, [default: false]},
                       {:b, :integer, [optional: true]},
                       {:c, :string, []}
                     ],
                     relationships: [],
                     roles: [],
                     uniques: []
                   }
                 },
                 roles: [],
                 user_entity_type: nil
             }
    end

    test "gives one term for a text attribute with no min_length and with min_length: 1" do
      defmodule InlineTextLengthFixture do
        use Hologram.Entity

        attribute :a, :string
        attribute :b, :string, min_length: 1
        attribute :c, :string, min_length: 0
        attribute :d, :string, min_length: 2
      end

      assert from_modules([InlineTextLengthFixture]).entity_types[InlineTextLengthFixture].attributes ==
               [
                 {:a, :string, []},
                 {:b, :string, []},
                 {:c, :string, [min_length: 0]},
                 {:d, :string, [min_length: 2]}
               ]
    end

    test "derives relationships and roles with opts sorted by key" do
      assert from_modules([Module13]) == %{
               empty()
               | entity_types: %{
                   Module13 => %{
                     attributes: [
                       {:priority, :integer, [optional: true]},
                       {:public, :boolean, [default: false]},
                       {:title, :string, []}
                     ],
                     relationships: [{:parent, Module1, [optional: true]}],
                     roles: [{:editor, []}, {:owner, [extends: [:editor], granted_to: :creator]}],
                     uniques: []
                   }
                 },
                 roles: [],
                 user_entity_type: nil
             }
    end

    test "points a job type's actor at the user entity type among the given ones" do
      assert from_modules([JobModule1, Module14]).entity_types[JobModule1].relationships ==
               [{:actor, Module14, [optional: true]}]
    end

    test "points a job type's actor at the given user entity type, whichever the project's is" do
      defmodule InlineUserEntityFixture do
        use Hologram.Entity, user: true
      end

      assert from_modules([JobModule1, InlineUserEntityFixture]).entity_types[JobModule1].relationships ==
               [{:actor, InlineUserEntityFixture, [optional: true]}]
    end

    test "leaves out a job type's actor when none of the given entity types is the user entity type" do
      entry = from_modules([JobModule1, Module1]).entity_types[JobModule1]

      assert entry.relationships == []
      refute List.keymember?(entry.attributes, :actor_id, 0)
    end

    test "keeps a relationship's unique option and drops a disabled one" do
      defmodule InlineUniqueRelationshipFixture do
        use Hologram.Entity

        relationship :owner, Module1, unique: true
        relationship :reviewer, Module1, unique: false
      end

      assert from_modules([InlineUniqueRelationshipFixture]).entity_types[
               InlineUniqueRelationshipFixture
             ].relationships == [{:owner, Module1, [unique: true]}, {:reviewer, Module1, []}]
    end

    # An inverse stores nothing, so declaring or removing one is no change to the model term - no
    # migration, and no new digest to reload the clients over.
    test "leaves out inverse relationships" do
      model = from_modules([Module26, Module27, Module28, Module29])

      assert model.entity_types[Module26] == %{
               attributes: [{:name, :string, []}],
               relationships: [],
               roles: [],
               uniques: []
             }

      assert model.entity_types[Module29].relationships == []
    end

    # An order shapes reads only, so declaring or changing one is no change to the model term - no
    # migration, and no new digest to reload the clients over.
    test "leaves out a to-many's sort option" do
      defmodule InlineSortedToManyFixture do
        use Hologram.Entity

        relationship :items, [Module2], sort: [c, created_at: :desc]
      end

      model = from_modules([InlineSortedToManyFixture])

      assert model.entity_types[InlineSortedToManyFixture].relationships == [
               {:items, [Module2], []}
             ]
    end

    test "derives global role entries from the given role modules" do
      assert from_modules([], [RoleModule1, RoleModule2]) == %{
               empty()
               | entity_types: %{},
                 roles: [{RoleModule1, []}, {RoleModule2, [extends: [RoleModule1]]}],
                 user_entity_type: nil
             }
    end

    test "sorts the global roles and their extends, without repeats" do
      defmodule InlineRepeatedExtendsRoleFixture do
        use Hologram.Role, extends: [RoleModule2, RoleModule1, RoleModule2]
      end

      model = from_modules([], [InlineRepeatedExtendsRoleFixture, RoleModule2, RoleModule1])

      assert model.roles ==
               Enum.sort([
                 {InlineRepeatedExtendsRoleFixture, [extends: [RoleModule1, RoleModule2]]},
                 {RoleModule1, []},
                 {RoleModule2, [extends: [RoleModule1]]}
               ])
    end

    test "leaves out the role grant store, which is derived rather than declared" do
      assert from_modules([Module1, RoleGrant]) == from_modules([Module1])
    end

    test "stores a role's extends as a sorted list of its targets" do
      defmodule InlineExtendsListFixture do
        use Hologram.Entity

        role :editor
        role :viewer
        role :owner, extends: [:viewer, :editor]
      end

      assert from_modules([InlineExtendsListFixture]) == %{
               empty()
               | entity_types: %{
                   InlineExtendsListFixture => %{
                     attributes: [],
                     relationships: [],
                     roles: [
                       {:editor, []},
                       {:owner, [extends: [:editor, :viewer]]},
                       {:viewer, []}
                     ],
                     uniques: []
                   }
                 },
                 roles: [],
                 user_entity_type: nil
             }
    end

    test "returns one entry for a role declared once and a role declared in a policy and the entity" do
      defmodule InlineRoleOncePolicyFixture do
        use Hologram.Policy

        role :editor
        role :owner, extends: :editor
      end

      defmodule InlineRoleOnceFixture do
        use Hologram.Entity

        attribute :title, :string

        role :editor
        role :owner, extends: :editor, granted_to: :creator
      end

      defmodule InlineRoleTwiceFixture do
        use Hologram.Entity

        attribute :title, :string

        policy InlineRoleOncePolicyFixture

        role :owner, granted_to: :creator
      end

      once_entry = from_modules([InlineRoleOnceFixture]).entity_types[InlineRoleOnceFixture]
      twice_entry = from_modules([InlineRoleTwiceFixture]).entity_types[InlineRoleTwiceFixture]

      assert once_entry.roles == [
               {:editor, []},
               {:owner, [extends: [:editor], granted_to: :creator]}
             ]

      assert twice_entry == once_entry
    end

    test "normalizes neutral option values to absence" do
      defmodule InlineNeutralOptsFixture do
        use Hologram.Entity

        attribute :a, :integer, optional: false
        attribute :b, :boolean, default: false
        attribute :c, :string, unique: false
      end

      assert from_modules([InlineNeutralOptsFixture]) == %{
               empty()
               | entity_types: %{
                   InlineNeutralOptsFixture => %{
                     attributes: [
                       {:a, :integer, []},
                       {:b, :boolean, [default: false]},
                       {:c, :string, []}
                     ],
                     relationships: [],
                     roles: [],
                     uniques: []
                   }
                 },
                 roles: [],
                 user_entity_type: nil
             }
    end

    test "keeps an option's regex as its pattern and flags" do
      defmodule InlineRegexOptsFixture do
        use Hologram.Entity

        attribute :email, :string, format: ~r/@/i
      end

      assert from_modules([InlineRegexOptsFixture]) == %{
               empty()
               | entity_types: %{
                   InlineRegexOptsFixture => %{
                     attributes: [{:email, :string, [format: {:regex, "@", [:caseless]}]}],
                     relationships: [],
                     roles: [],
                     uniques: []
                   }
                 },
                 roles: [],
                 user_entity_type: nil
             }
    end

    test "returns equal terms for two reads of a declaration holding a regex" do
      defmodule InlineRegexEqualityFixture do
        use Hologram.Entity

        attribute :email, :string, format: ~r/@/
      end

      assert from_modules([InlineRegexEqualityFixture]) ==
               from_modules([InlineRegexEqualityFixture])
    end

    test "returns equal terms regardless of the given module order" do
      assert from_modules([Module13, Module2]) == from_modules([Module2, Module13])
    end

    test "leaves the sync mode out" do
      eager_model = sync_mode_model("")

      assert sync_mode_model(", sync_mode: :lazy") == eager_model
      assert sync_mode_model(", sync_mode: :eager") == eager_model
    end
  end

  describe "held?/0" do
    setup do
      on_exit(&release/0)
    end

    test "false when the model is under no hold" do
      release()

      assert held?() == false
    end

    test "true when the model is under a hold" do
      hold()

      assert held?() == true
    end

    test "false for the compile when the model is under a hold" do
      hold()

      assert compiling(&held?/0) == false
    end
  end

  describe "hold/0" do
    setup do
      on_exit(&release/0)
    end

    test "puts the model under a hold" do
      release()

      assert hold() == :ok
      assert held?() == true
    end
  end

  describe "identified/0" do
    setup do
      on_exit(&reset_model_caches/0)

      reset_caches()
    end

    test "returns the digest of the project's compiled data model with its term" do
      model = from_modules(Reflection.list_entities(), Reflection.list_roles())

      assert identified() == {digest(model), model}
    end

    test "keeps the derived pair for the calls after it" do
      assert :persistent_term.get(@digest_key, nil) == nil

      derived = identified()

      assert :persistent_term.get(@digest_key, nil) == derived
    end

    test "answers from the cache once it has been derived" do
      :persistent_term.put(@digest_key, {"cached", empty()})

      assert identified() == {"cached", empty()}
    end

    test "derives the pair again from the facts put since" do
      identified()
      put_facts([Module1], [RoleModule1], nil)

      model = from_modules([Module1], [RoleModule1])

      assert identified() == {digest(model), model}
    end

    test "derives the pair again once the caches are reset" do
      put_facts([Module1], [RoleModule1], nil)
      identified()
      reset_caches()

      model = from_modules(Reflection.list_entities(), Reflection.list_roles())

      assert identified() == {digest(model), model}
    end

    test "raises when the model is under a hold, even when cached" do
      on_exit(&release/0)

      identified()
      hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn -> identified() end
    end
  end

  describe "put_facts/3" do
    setup do
      on_exit(&reset_model_caches/0)

      reset_caches()
    end

    test "drops the digest derived from the previous facts" do
      digest()

      assert put_facts([Module1], [RoleModule1], Module1) == :ok
      assert :persistent_term.get(@digest_key, nil) == nil
    end

    test "stores the given entity types, roles and user entity type" do
      assert put_facts([Module1], [RoleModule1], Module1) == :ok

      assert entity_types() == [Module1]
      assert roles() == [RoleModule1]
      assert user_entity() == Module1
    end

    test "the digest is derived from the stored entity types and roles" do
      put_facts([Module1], [RoleModule1], nil)

      expected =
        [Module1]
        |> from_modules([RoleModule1])
        |> digest()

      assert digest() == expected
    end
  end

  describe "release/0" do
    test "releases the model from the hold it is under" do
      hold()

      assert release() == :ok
      assert current_hold() == nil
    end

    test "does nothing when the model is under no hold" do
      release()

      assert release() == :ok
      assert current_hold() == nil
    end
  end

  describe "reset_caches/0" do
    test "drops the derived digest" do
      digest()

      assert reset_caches() == :ok
      assert :persistent_term.get(@digest_key, nil) == nil
    end

    # Both, or a recompiled model would be picked up by one answer and not the others.
    test "drops the remembered entity types, roles and user entity type" do
      entity_types()

      assert reset_caches() == :ok
      assert :persistent_term.get(@facts_key, nil) == nil
    end
  end

  describe "roles/0" do
    setup do
      on_exit(&reset_caches/0)

      reset_caches()
    end

    test "lists the global roles of the project's compiled data model" do
      assert roles() == Reflection.list_roles()
    end

    test "remembers the list rather than reading the dump again" do
      assert :persistent_term.get(@facts_key, nil) == nil

      roles()

      assert :persistent_term.get(@facts_key).roles == Reflection.list_roles()
    end

    test "raises when the model is under a hold" do
      on_exit(&release/0)

      hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn -> roles() end
    end
  end

  describe "user_entity/0" do
    setup do
      on_exit(&reset_caches/0)

      reset_caches()
    end

    test "returns the user entity type of the project's compiled data model" do
      assert user_entity() == Module14
    end

    test "remembers the answer rather than reading the dump again" do
      assert :persistent_term.get(@facts_key, nil) == nil

      user_entity()

      assert :persistent_term.get(@facts_key).user_entity == Module14
    end

    test "raises when the model is under a hold" do
      on_exit(&release/0)

      hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn -> user_entity() end
    end
  end

  describe "a read in a module body" do
    setup do
      on_exit(&reset_caches/0)
      on_exit(&RoleGrant.reset_resolution_cache/0)

      reset_caches()
      RoleGrant.reset_resolution_cache()

      :ok
    end

    test "answers when the dump is there" do
      assert compile_module_body("filter(#{inspect(JobModule2)}, label: \"x\")") == []
    end

    test "says to move a job's construction into a function when the dump is missing" do
      move_dump_away()

      assert [message] = compile_module_body("#{inspect(JobModule2)}.new(label: \"x\")")
      assert message =~ "(Hologram.CompileError) #{@first_build_msg}"
    end

    test "says to move a query over a job into a function when the dump is missing" do
      move_dump_away()

      assert [message] = compile_module_body("filter(#{inspect(JobModule2)}, label: \"x\")")
      assert message =~ "(Hologram.CompileError) #{@first_build_msg}"
    end

    test "says to move a query over the role grants into a function when the dump is missing" do
      move_dump_away()

      assert [message] = compile_module_body("filter(#{inspect(RoleGrant)}, role: :x)")
      assert message =~ "(Hologram.CompileError) #{@first_build_msg}"
    end

    test "leaves another read error as it is" do
      dump_path = move_dump_away()

      File.mkdir!(dump_path)
      on_exit(fn -> File.rmdir!(dump_path) end)

      assert [message] = compile_module_body("filter(#{inspect(JobModule2)}, label: \"x\")")
      assert message =~ "(File.Error) could not read file"
    end
  end

  describe "a read outside a module body" do
    setup do
      on_exit(&reset_caches/0)

      reset_caches()
    end

    test "leaves a missing dump's error as it is" do
      dump_path = move_dump_away()

      assert_raise File.Error, ~r/could not read file "#{Regex.escape(dump_path)}"/, fn ->
        user_entity()
      end
    end
  end

  describe "exists?/0" do
    test "says a build declaring entity types has a data model" do
      refute Hologram.Reflection.list_entities() == []

      assert exists?() == true
    end

    # This runs on every client handshake, so the cache is the point rather than a nicety.
    # Asserted through the store rather than by timing.
    test "answers from the remembered entity types rather than reading the dump again" do
      reset_caches()

      assert :persistent_term.get(@facts_key, nil) == nil

      exists?()

      assert :persistent_term.get(@facts_key).entity_types == Reflection.list_entities()
    end

    test "says a build declaring no entity type has no data model" do
      on_exit(&reset_model_caches/0)

      put_facts([], [], nil)

      assert exists?() == false
    end

    test "raises when the model is under a hold" do
      on_exit(&release/0)

      hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn -> exists?() end
    end
  end

  describe "neutral_value/1" do
    test "returns false for a flag option" do
      assert neutral_value(:optional) == false
    end

    test "returns nil for a value option" do
      assert neutral_value(:default) == nil
    end
  end
end
