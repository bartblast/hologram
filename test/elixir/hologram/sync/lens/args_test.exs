defmodule Hologram.Sync.Lens.ArgsTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Sync.Lens.Args

  alias Hologram.Auth.RoleGrant
  alias Hologram.Entity
  alias Hologram.Entity.Metadata
  alias Hologram.Entity.Model
  alias Hologram.Entity.NotIncluded
  alias Hologram.Entity.ServerOnly
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Lens.ArgsTest.Choice
  alias Hologram.Sync.Lens.ArgsTest.Project
  alias Hologram.Sync.Lens.ArgsTest.Task

  defmodule Choice do
    defstruct [:state, :value]
  end

  defmodule Project do
    use Hologram.Entity

    attribute :title, :string

    relationship :tasks, [Task], inverse: project

    role :maintainer

    allow :read
  end

  defmodule Task do
    use Hologram.Entity

    attribute :priority, :enum, values: [:high, :open], default: :high
    attribute :secret, :string, server_only: true, default: "s3cret"
    attribute :status, :enum, values: [:active, :done], optional: true
    attribute :title, :string

    relationship :blockers, [Task]
    relationship :project, Project

    derived :heading, :string, fn title -> query(title <> "!") end
    derived :stage, :enum, [values: [:active, :done]], fn status -> status end

    allow :read
  end

  # What the tab calls things the tests rename. Only names are read, so the modules need not exist.
  @board MyApp.Board
  @card MyApp.Card

  @rename_project %{op: :rename_relationship, entity_type: Task, from: :board, to: :project}
  @rename_project_type %{op: :rename_entity_type, from: @board, to: Project}
  @rename_status %{op: :rename_attribute, entity_type: Task, from: :state, to: :status}
  @rename_task %{op: :rename_entity_type, from: @card, to: Task}
  @rename_title %{op: :rename_attribute, entity_type: Task, from: :name, to: :title}

  @rename_open %{
    op: :rename_enum_value,
    entity_type: Task,
    attribute: :status,
    from: :open,
    to: :active
  }

  defp lens!(ops) do
    {:ok, lens} = Lens.build(Model.empty(), ops)

    Lens.resolve(lens, [Project, RoleGrant, Task])
  end

  defp candidates_for(args, ops) do
    ops
    |> lens!()
    |> candidates(args)
    |> Enum.to_list()
  end

  # The one candidate of a single argument.
  defp current!(arg, ops) do
    assert [[current]] = candidates_for([arg], ops)

    current
  end

  # A struct as the tab sends it: the given fields under the given type's name.
  defp old_struct(entity_type, fields) do
    Map.merge(%{__meta__: %Metadata{}, __struct__: entity_type}, Map.new(fields))
  end

  defp rename_values(old_names, names) do
    for {from, to} <- Enum.zip(old_names, names) do
      %{op: :rename_enum_value, entity_type: Task, attribute: :status, from: from, to: to}
    end
  end

  # A task as a browser holds it.
  defp task(fields) do
    Task
    |> struct(fields)
    |> Entity.strip_server_only()
  end

  describe "candidates/2 - values" do
    test "keeps arguments naming nothing the lens changes" do
      args = [1, 1.5, "open", nil, true, :done, ~D[2026-01-02], {:a, [%{b: "c"}]}, 1..3]

      assert candidates_for(args, []) == [args]
      assert candidates_for(args, [@rename_open, @rename_task, @rename_title]) == [args]
      assert candidates_for([], [@rename_open]) == [[]]
    end

    test "reads a bare atom as each thing renamed from it, then as itself" do
      for {op, old_name, name} <- [
            {@rename_open, :open, :active},
            {@rename_title, :name, :title},
            {@rename_project, :board, :project},
            {@rename_project, :board_id, :project_id},
            {@rename_task, @card, Task},
            {%{op: :rename_role, entity_type: Project, from: :keeper, to: :maintainer}, :keeper,
             :maintainer},
            {%{op: :rename_role, from: MyApp.Staff, to: MyApp.Admin}, MyApp.Staff, MyApp.Admin}
          ] do
        assert candidates_for([old_name], [op]) == [[name], [old_name]]
      end
    end

    test "reads an atom renamed to several names as each of them, then as itself" do
      ops = [
        @rename_open,
        %{
          op: :rename_enum_value,
          entity_type: Project,
          attribute: :phase,
          from: :open,
          to: :begun
        }
      ]

      assert candidates_for([:open], ops) == [[:active], [:begun], [:open]]
    end

    test "reads atoms inside lists, tuples, maps and structs that are no entities" do
      args = [[:open, 1], {:open}, %{:open => "a", "b" => :open}, %Choice{value: :open}]

      assert candidates_for(args, [@rename_open]) == [
               [
                 [:active, 1],
                 {:active},
                 %{:active => "a", "b" => :active},
                 %Choice{value: :active}
               ],
               args
             ]
    end

    test "keeps the fields of a struct that is no entity" do
      assert candidates_for([%Choice{state: 1}], [@rename_status]) == [[%Choice{state: 1}]]
    end

    test "combines what several atoms can stand for, the arguments as they came last" do
      assert candidates_for([:open, :name], [@rename_open, @rename_title]) == [
               [:active, :title],
               [:active, :name],
               [:open, :title],
               [:open, :name]
             ]
    end

    test "reads an atom that repeats as the same thing everywhere" do
      assert candidates_for([:open, [:open]], [@rename_open]) == [
               [:active, [:active]],
               [:open, [:open]]
             ]
    end

    test "returns every combination up to the limit" do
      args = [:a, :b, :c, :d]
      candidates = candidates_for(args, rename_values(args, [:aa, :bb, :cc, :dd]))

      assert length(Enum.uniq(candidates)) == 16
      assert hd(candidates) == [:aa, :bb, :cc, :dd]
      assert List.last(candidates) == args
    end

    test "keeps the first combinations past the limit, and the arguments as they came" do
      args = ~w(a b c d e f g h i j k l m n o p q r s t u v w x y z)a
      names = ~w(aa bb cc dd ee ff gg hh ii jj kk ll mm nn oo pp qq rr ss tt uu vv ww xx yy zz)a

      candidates = candidates_for(args, rename_values(args, names))

      assert length(candidates) == 16
      assert Enum.uniq(candidates) == candidates
      assert hd(candidates) == names
      assert Enum.at(candidates, 14) == Enum.take(names, 22) ++ [:w, :x, :y, :zz]
      assert List.last(candidates) == args
    end
  end

  describe "candidates/2 - entity structs" do
    test "makes a struct of a renamed type one of the current type" do
      meta = %Metadata{revisions: %{name: 3}}

      card =
        old_struct(@card,
          __meta__: meta,
          board_id: "p1",
          id: "t1",
          name: "Buy milk",
          state: :open
        )

      assert current!(card, [
               @rename_task,
               @rename_project,
               @rename_status,
               @rename_open,
               @rename_title
             ]) ==
               task(
                 __meta__: meta,
                 id: "t1",
                 project_id: "p1",
                 status: :active,
                 title: "Buy milk"
               )
    end

    test "gives a field new since the current struct's default" do
      ops = [
        %{op: :add_attribute, entity_type: Task, name: :priority, type: :enum, opts: []},
        %{op: :add_relationship, entity_type: Task, name: :project, type: Project, opts: []}
      ]

      assert current!(old_struct(Task, id: "t1", title: "a"), ops) == task(id: "t1", title: "a")
    end

    test "gives a server-only attribute new since its placeholder, not its default" do
      ops = [%{op: :add_attribute, entity_type: Task, name: :secret, type: :string, opts: []}]

      assert current!(old_struct(Task, title: "a"), ops).secret ==
               %ServerOnly{__meta__: %{field: :secret}}
    end

    test "gives each of two attributes that swapped names its own value" do
      ops = [
        %{op: :rename_attribute, entity_type: Task, from: :title, to: :temporary},
        %{op: :rename_attribute, entity_type: Task, from: :secret, to: :title},
        %{op: :rename_attribute, entity_type: Task, from: :temporary, to: :secret}
      ]

      assert %Task{secret: "a", title: "b"} =
               current!(old_struct(Task, secret: "b", title: "a"), ops)
    end

    test "leaves a renamed relationship that wasn't included as the current struct has it" do
      card = old_struct(Task, board: %NotIncluded{__meta__: %{field: :board}})

      assert current!(card, [@rename_project]).project ==
               %NotIncluded{__meta__: %{field: :project}}
    end

    test "names a renamed attribute in its server-only placeholder" do
      card = old_struct(Task, token: %ServerOnly{__meta__: %{field: :token}})
      ops = [%{op: :rename_attribute, entity_type: Task, from: :token, to: :secret}]

      assert current!(card, ops).secret == %ServerOnly{__meta__: %{field: :secret}}
    end

    test "reads the structs a struct holds" do
      ops = [@rename_project_type, @rename_task, @rename_project, @rename_title]

      card =
        old_struct(@card,
          blockers: [old_struct(@card, name: "b")],
          board: old_struct(@board, tasks: [old_struct(@card, name: "c")], title: "Home"),
          name: "a"
        )

      assert current!(card, ops) ==
               task(
                 blockers: [task(title: "b")],
                 project: %Project{tasks: [task(title: "c")], title: "Home"},
                 title: "a"
               )
    end

    test "reads structs inside lists, tuples, maps and structs that are no entities" do
      card = old_struct(@card, name: "a")
      task = task(title: "a")

      assert current!([card, {card}, %{"k" => card}, %Choice{value: card}], [
               @rename_task,
               @rename_title
             ]) == [task, {task}, %{"k" => task}, %Choice{value: task}]
    end

    test "reads a struct one way, whatever else its values are old names of" do
      ops = [@rename_open, @rename_title]
      card = old_struct(Task, name: "a", priority: :open, status: :open)
      task = task(priority: :open, status: :active, title: "a")

      assert candidates_for([card], ops) == [[task]]
      assert candidates_for([card, :open], ops) == [[task, :active], [task, :open]]
    end

    test "keeps derived fields, but not under a name the tab has for something renamed" do
      card = old_struct(Task, heading: "a!", stage: :open, title: "a")

      assert %Task{heading: "a!", stage: :open} = current!(card, [@rename_open])

      ops = [%{op: :rename_attribute, entity_type: Task, from: :heading, to: :title}]

      assert current!(old_struct(Task, heading: "a"), ops) == task(title: "a")
    end

    test "reads a value the tab has for an older one and one added since as the older one" do
      add_done = %{
        op: :add_enum_value,
        entity_type: Task,
        attribute: :status,
        value: :done,
        opts: [old_clients_get: :active]
      }

      card = old_struct(Task, status: :active, title: "a")
      assert current!(card, [add_done]) == task(status: :active, title: "a")
      assert candidates_for([:active], [add_done]) == [[:active]]

      renamed_card = old_struct(Task, status: :open, title: "a")
      ops = [@rename_open, add_done]
      assert current!(renamed_card, ops) == task(status: :active, title: "a")
      assert candidates_for([:open], ops) == [[:active], [:open]]
    end

    test "names the entity type and the role of a grant, a role by its entity type" do
      ops = [
        @rename_project_type,
        %{op: :rename_role, entity_type: Project, from: :keeper, to: :maintainer},
        %{op: :rename_role, entity_type: Task, from: :keeper, to: :watcher},
        %{op: :rename_role, from: MyApp.Staff, to: MyApp.Admin}
      ]

      for {{old_type, old_role}, {entity_type, role}} <- [
            {{@board, :keeper}, {Project, :maintainer}},
            {{Task, :keeper}, {Task, :watcher}},
            {{nil, MyApp.Staff}, {nil, MyApp.Admin}},
            {{@board, :owner}, {Project, :owner}}
          ] do
        grant = old_struct(RoleGrant, entity_type: old_type, role: old_role)

        assert current!(grant, ops) == %RoleGrant{entity_type: entity_type, role: role}
      end
    end

    test "keeps a struct of a type the tab doesn't have" do
      task = %Task{title: "a"}

      assert current!(task, [%{op: :create_entity_type, entity_type: Task}]) == task
    end
  end
end
