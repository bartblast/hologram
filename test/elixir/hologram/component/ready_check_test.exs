defmodule Hologram.Component.ReadyCheckTest do
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO

  alias Hologram.Component.ReadyCheck
  alias Hologram.Entity.Model
  alias Hologram.Test.Fixtures.Component.Module1

  defmodule Owner do
    use Hologram.Entity

    attribute :label, :string, optional: true

    relationship :lazy, Hologram.Test.Fixtures.Entity.Module62, optional: true

    allow :read
  end

  defmodule Grandowner do
    use Hologram.Entity

    relationship :owner, Hologram.Component.ReadyCheckTest.Owner

    allow :read
  end

  defmodule GrantedUser do
    use Hologram.Entity, user: true

    relationship :grants, [Hologram.Auth.RoleGrant], inverse: user

    allow :read
  end

  defmodule WorkingUser do
    use Hologram.Entity, user: true

    relationship :jobs, [Hologram.Test.Fixtures.Job.Module1], inverse: actor

    allow :read
  end

  # The walk meets the user entity type, and the grants it leads to, before the lazy type.
  defmodule Draft do
    use Hologram.Entity

    relationship :author, Hologram.Component.ReadyCheckTest.GrantedUser
    relationship :source, Hologram.Test.Fixtures.Entity.Module62, optional: true

    allow :read
  end

  # The walk meets the job type, and the placeholder its actor is declared with, before the user
  # entity type.
  defmodule Report do
    use Hologram.Entity

    relationship :job, Hologram.Test.Fixtures.Job.Module1
    relationship :owner, Hologram.Component.ReadyCheckTest.WorkingUser

    allow :read
  end

  # The warnings of a component with the given declarations and template.
  defp warnings(declarations, template, use \\ "Hologram.Component", extra \\ "") do
    name = "Hologram.Component.ReadyCheckTest.Compiled#{System.unique_integer([:positive])}"

    code = """
    defmodule #{name} do
      use #{use}
      use Hologram.DB

      alias Hologram.Auth.RoleGrant
      alias Hologram.Component.ReadyCheckTest.Draft
      alias Hologram.Component.ReadyCheckTest.Grandowner
      alias Hologram.Component.ReadyCheckTest.GrantedUser
      alias Hologram.Component.ReadyCheckTest.Owner
      alias Hologram.Component.ReadyCheckTest.Report
      alias Hologram.Component.ReadyCheckTest.WorkingUser
      alias Hologram.Test.Fixtures.Entity.Module2
      alias Hologram.Test.Fixtures.Entity.Module62
      alias Hologram.Test.Fixtures.Job.Module1, as: JobModule1

      #{extra}
      #{declarations}

      def template do
        ~HOLO"#{template}"
      end
    end
    """

    stderr = capture_io(:stderr, fn -> Code.compile_string(code, "my_component.ex") end)

    {name, stderr}
  end

  defp assert_warned(declarations, field \\ "items") do
    {name, stderr} = warnings(declarations, "{%if ready?(:#{field})}ready{/if}")

    assert stderr =~
             "warning: ready?(:#{field}) is always true, because derived field :#{field} in #{name} reads no lazy entity type (sync_mode: :lazy)"
  end

  defp refute_warned(declarations, field \\ "items") do
    {_name, stderr} = warnings(declarations, "{%if ready?(:#{field})}ready{/if}")

    refute stderr =~ "is always true"
  end

  describe "record/2" do
    test "records nothing for a field that isn't written as an atom" do
      assert ReadyCheck.record({:field, [], nil}, __ENV__) == :ok
    end

    test "records nothing outside a module" do
      assert ReadyCheck.record(:items, %{__ENV__ | module: nil}) == :ok
    end
  end

  describe "verify/1" do
    test "warns about nothing for a module asking about no field" do
      assert capture_io(:stderr, fn -> ReadyCheck.verify(Module1) end) == ""
    end

    test "passes a module that is neither a component nor a page" do
      code = """
      defmodule Hologram.Component.ReadyCheckTest.Helper do
        import Hologram.Component, only: [ready?: 1]
        import Hologram.Template, only: [sigil_HOLO: 2]

        def fragment do
          ~HOLO"{%if ready?(:items)}ready{/if}"
        end
      end
      """

      stderr = capture_io(:stderr, fn -> Code.compile_string(code, "my_helper.ex") end)

      assert stderr == ""
    end

    test "passes an entity type" do
      code = """
      defmodule Hologram.Component.ReadyCheckTest.TemplatedEntity do
        use Hologram.Entity

        import Hologram.Component, only: [ready?: 1]
        import Hologram.Template, only: [sigil_HOLO: 2]

        alias Hologram.Test.Fixtures.Entity.Module2

        relationship :parts, [Module2]

        derived :items, [Module2], fn parts -> filter(parts, a == true) end

        allow :read

        def fragment do
          ~HOLO"{%if ready?(:items)}ready{/if}"
        end
      end
      """

      stderr = capture_io(:stderr, fn -> Code.compile_string(code, "my_entity.ex") end)

      assert stderr == ""
    end

    test "warns with the file as the compiler spells it" do
      file = Path.expand("my_component.ex")

      code = """
      defmodule Hologram.Component.ReadyCheckTest.AbsoluteFile do
        use Hologram.Component

        derived :label, :string, fn -> "a" end

        def template do
          ~HOLO"{%if ready?(:label)}ready{/if}"
        end
      end
      """

      {{_modules, diagnostics}, _stderr} =
        with_io(:stderr, fn ->
          Code.with_diagnostics(fn -> Code.compile_string(code, file) end)
        end)

      assert [%{file: ^file}] = Enum.filter(diagnostics, &(&1.message =~ "is always true"))
    end

    test "warns about a field of a type that isn't lazy" do
      assert_warned("derived :items, [Module2], fn -> Module2 end")
      assert_warned("derived :items, Module2, fn -> one(Module2) end")
    end

    test "warns about a field of a plain type" do
      assert_warned("derived :label, :string, fn -> \"a\" end", "label")
    end

    test "warns about a field reading state" do
      assert_warned("""
      state :a, :boolean, default: true
      derived :items, [Module2], fn a -> filter(Module2, a == ^a) end
      """)
    end

    test "warns about a field computed from fields that are always ready" do
      assert_warned(
        """
        derived :items, [Module2], fn -> Module2 end
        derived :label, :string, fn items -> inspect(items) end
        """,
        "label"
      )
    end

    # Following each field's reads anew would take over a trillion steps.
    @tag timeout: 20_000
    test "warns about a field computed from fields that share the ones they read" do
      declarations =
        Enum.map_join(3..60, "\n", fn n ->
          "derived :f#{n}, :string, fn f#{n - 1}, f#{n - 2} -> max(f#{n - 1}, f#{n - 2}) end"
        end)

      assert_warned(
        """
        derived :f1, :string, fn -> "a" end
        derived :f2, :string, fn -> "b" end
        #{declarations}
        """,
        "f60"
      )
    end

    test "warns about a field asked about twice once, at the file" do
      {_name, stderr} =
        warnings(
          "derived :items, [Module2], fn -> Module2 end",
          "{%if ready?(:items)}a{/if}{%if not ready?(:items)}b{/if}"
        )

      assert length(String.split(stderr, "is always true")) == 2
      assert stderr =~ "my_component.ex: Hologram.Component.ReadyCheckTest.Compiled"
    end

    test "warns about a page's field" do
      {name, stderr} =
        warnings(
          """
          param :a, :boolean
          derived :items, [Module2], fn -> Module2 end
          """,
          "{%if ready?(:items)}ready{/if}",
          "Hologram.Page",
          """
          route "/hologram-component-readychecktest"
          layout Hologram.Test.Fixtures.LayoutFixture
          """
        )

      assert stderr =~ "derived field :items in #{name} reads no lazy entity type"
    end

    test "passes a field of a lazy type" do
      refute_warned("derived :items, [Module62], fn -> Module62 end")
      refute_warned("derived :items, Module62, fn -> one(Module62) end")
    end

    test "passes a field computed from a field of a lazy type" do
      refute_warned(
        """
        derived :items, [Module62], fn -> Module62 end
        derived :label, :string, fn items -> inspect(items) end
        """,
        "label"
      )
    end

    test "passes a field of a type leading to a lazy type" do
      refute_warned("derived :items, [Owner], fn -> include(Owner, lazy) end")
      refute_warned("derived :items, [Grandowner], fn -> Grandowner end")
    end

    test "passes a field that could count rows of a lazy type" do
      refute_warned("derived :total, :integer, fn -> count(Module62) end", "total")
    end

    test "passes a field reading a prop, directly or through another field" do
      declarations = """
      prop :a, :boolean
      derived :items, [Module2], fn a -> filter(Module2, a == ^a) end
      derived :label, :string, fn items -> inspect(items) end
      """

      refute_warned(declarations)
      refute_warned(declarations, "label")
    end

    test "passes a prop" do
      refute_warned("prop :items, :any")
    end
  end

  # A read of the data model raises while it's under a hold, whatever the VM has cached or on disk.
  describe "verify/1, with the data model held" do
    setup do
      on_exit(&Model.release/0)

      Model.hold()
    end

    test "warns about a field of a user entity type leading to role grants" do
      assert_warned("derived :items, [GrantedUser], fn -> GrantedUser end")
    end

    test "warns about a field of a user entity type leading to a job type" do
      assert_warned("derived :items, [WorkingUser], fn -> WorkingUser end")
    end

    test "warns about a field of a type leading to a job type before the user entity type" do
      assert_warned("derived :items, [Report], fn -> Report end")
    end

    test "passes a field of a type leading to role grants before a lazy type" do
      refute_warned("derived :items, [Draft], fn -> Draft end")
    end

    test "passes a field of role grants, whose user entity type isn't known" do
      refute_warned("derived :items, [RoleGrant], fn -> RoleGrant end")
    end

    test "passes a field of a job type, whose user entity type isn't known" do
      refute_warned("derived :items, [JobModule1], fn -> JobModule1 end")
    end
  end
end
