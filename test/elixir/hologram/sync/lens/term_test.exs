defmodule Hologram.Sync.Lens.TermTest do
  use Hologram.Test.BasicCase, async: true
  use Hologram.DB

  import Hologram.Sync.Lens.Term

  alias Hologram.Auth.RoleGrant
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Sync.Carry
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Lens.TermTest.Label
  alias Hologram.Sync.Lens.TermTest.Member
  alias Hologram.Sync.Lens.TermTest.Project
  alias Hologram.Sync.Lens.TermTest.Subtask
  alias Hologram.Sync.Lens.TermTest.Task
  alias Hologram.Test.Fixtures.Entity.Module11
  alias Hologram.Test.Fixtures.Entity.Module12
  alias Hologram.Test.Fixtures.Entity.Module39
  alias Hologram.Test.Fixtures.Role.Module1, as: GlobalRole

  defmodule Label do
    use Hologram.Entity

    attribute :color, :string
    attribute :text, :string

    relationship :tasks, [Task], inverse: labels

    derived :task_count, :integer, fn tasks -> count(tasks) end

    allow :read
  end

  defmodule Member do
    use Hologram.Entity

    attribute :level, :enum, values: [:editor, :owner]

    relationship :grants, [RoleGrant], inverse: user

    derived :first_grants, [RoleGrant], fn grants -> take(sort(grants, role), 1) end
    derived :late_grants, [RoleGrant], fn grants -> filter(grants, role > :editor) end
    derived :offered, :enum, [values: [:editor, :owner]], fn level -> level end

    allow :read
  end

  defmodule Project do
    use Hologram.Entity

    attribute :title, :string

    relationship :pinned_tasks, [Task]
    relationship :tasks, [Task], inverse: project

    derived :badged_tasks, [Task], fn tasks -> include(tasks, [noted?, open?]) end
    derived :by_late, [Task], fn tasks -> sort(tasks, late?) end
    derived :done_tasks, [Task], fn tasks -> filter(tasks, status == :done) end
    derived :first_tasks, [Task], fn tasks -> take(sort(tasks, title), 2) end
    derived :late_count, :integer, fn tasks -> count(filter(tasks, status > :done)) end

    derived :late_pinned_tasks, [Task], fn pinned_tasks ->
      filter(pinned_tasks, status > :done)
    end

    derived :late_tasks, [Task], fn tasks -> filter(tasks, status > :done) end
    derived :next_staged_tasks, [Task], fn tasks -> take(sort(tasks, stage), 1) end
    derived :next_tasks, [Task], fn tasks -> take(sort(tasks, status), 1) end

    derived :noted_next_count, :integer, fn next_tasks ->
      count(filter(next_tasks, noted? == true))
    end

    derived :open_count, :integer, fn tasks -> count(filter(tasks, open? == true)) end
    derived :related_tasks, [Task], fn tasks -> include(tasks, late_siblings) end
    derived :sorted_tasks, [Task], fn tasks -> sort(tasks, status) end
    derived :task_count, :integer, fn tasks -> count(tasks) end

    allow :read
  end

  defmodule Subtask do
    use Hologram.Entity

    attribute :size, :enum, values: [:big, :small]

    relationship :task, Task

    allow :read
  end

  defmodule Task do
    use Hologram.Entity

    attribute :notes, :string, optional: true

    attribute :phase, :enum,
      values: [:todo, :in_progress, :in_review, :done],
      optional: true

    attribute :position, :integer
    attribute :previous_status, :enum, values: [:done, :open], optional: true
    attribute :status, :enum, values: [:done, :open], optional: true
    attribute :title, :string

    relationship :labels, [Label]
    relationship :project, Project
    relationship :subtask, Subtask, inverse: task

    derived :heading, :string, fn title -> query(title <> "!") end
    derived :label_count, :integer, fn labels -> count(labels) end
    derived :late?, :boolean, fn status -> query(status > :done) end

    derived :late_sibling_count, :integer, fn project ->
      count(filter(project.tasks, status > :done))
    end

    derived :late_siblings, [Task], fn project -> filter(project.tasks, status > :done) end
    derived :noted?, :boolean, fn notes -> query(notes != nil) end
    derived :open?, :boolean, fn status -> query(status == :open) end

    derived :pace, :enum, [values: [:slow, :fast]], fn status ->
      query(if status == :open, do: :slow, else: :fast)
    end

    derived :project_title, :string, fn project -> project.title end
    derived :stage, :enum, [values: [:done, :open]], fn status -> status end
    derived :started?, :boolean, fn phase -> query(phase > :todo) end

    allow :read
  end

  # What the tab calls things the tests rename. Only names are read, so the modules need not exist.
  @board MyApp.Board
  @card MyApp.Card

  @add_in_review %{
    op: :add_enum_value,
    entity_type: Task,
    attribute: :phase,
    value: :in_review,
    opts: [after: :in_progress, old_clients_get: :in_progress]
  }

  @rename_label_text %{op: :rename_attribute, entity_type: Label, from: :name, to: :text}
  @rename_labels %{op: :rename_relationship, entity_type: Task, from: :tags, to: :labels}
  @rename_position %{op: :rename_attribute, entity_type: Task, from: :rank, to: :position}
  @rename_project %{op: :rename_relationship, entity_type: Task, from: :board, to: :project}
  @rename_project_title %{op: :rename_attribute, entity_type: Project, from: :name, to: :title}
  @rename_status %{op: :rename_attribute, entity_type: Task, from: :state, to: :status}
  @rename_title %{op: :rename_attribute, entity_type: Task, from: :name, to: :title}

  @rename_done %{
    op: :rename_enum_value,
    entity_type: Task,
    attribute: :status,
    from: :closed,
    to: :done
  }

  @reorder_phase %{
    op: :reorder_enum_values,
    entity_type: Task,
    attribute: :phase,
    values: [:todo, :in_progress, :in_review, :done]
  }

  @reorder_status %{
    op: :reorder_enum_values,
    entity_type: Task,
    attribute: :status,
    values: [:done, :open]
  }

  setup do
    put_derived_definitions([Label, Member, Project, Task])
  end

  # The enums the tests reorder, under the names the tab has for them.
  defp old_model do
    enum_opts = [values: [:open, :done]]

    definitions = %{
      attributes: [
        {:phase, :enum, [values: [:done, :in_review, :todo, :in_progress]]},
        {:previous_status, :enum, enum_opts},
        {:state, :enum, enum_opts},
        {:status, :enum, enum_opts}
      ],
      relationships: [],
      roles: [],
      uniques: []
    }

    %{Model.empty() | entity_types: %{Project => definitions, Task => definitions}}
  end

  defp lens!(ops) do
    {:ok, lens} = Lens.build(old_model(), ops)

    lens
  end

  # The entity types of the compiled model declaring the given role.
  defp role_owners(role) do
    Enum.filter(Model.entity_types(), &List.keymember?(&1.__roles__(), role, 0))
  end

  # Renames the given role on every entity type declaring it.
  defp rename_role(from, to) do
    for owner <- role_owners(to), do: %{op: :rename_role, entity_type: owner, from: from, to: to}
  end

  defp old!(query, ops) do
    {:ok, old_term} =
      ops
      |> lens!()
      |> to_old(Stage.normalize(query))

    old_term
  end

  # The clause the tab has for the given one of its tasks, whose ones in review it has as in progress.
  defp old_phase_clause(clause) do
    {:ok, %Query{filter: [old_clause]}} =
      to_old(shared_lens!(), %Query{entity: Task, filter: [clause]})

    old_clause
  end

  # Labels with two tasks whose statuses compare by the given operator.
  defp status_of_two_rows(operator) do
    inner = {:status, operator, {:attribute, {:outer, 1, :status}}}

    %Query{
      entity: Label,
      filter: [{:any, {[:tasks], [{:any, {{:outer, 1, [:tasks]}, [inner]}}]}}]
    }
  end

  defp refused?(query, ops) do
    ops
    |> lens!()
    |> to_old(Stage.normalize(query)) == :error
  end

  describe "to_old/2 - old names" do
    test "returns a term reading nothing the lens changes as it is" do
      term =
        Task
        |> filter(status == :open and project.title == "Home" and any(labels))
        |> include([labels, project])
        |> sort(position: :desc)
        |> take(5)
        |> Stage.normalize()

      assert to_old(lens!([]), term) == {:ok, term}
    end

    test "names a renamed entity type" do
      ops = [%{op: :rename_entity_type, from: @card, to: Task}]

      assert old!(Task, ops) == %Query{entity: @card, sort: [id: :asc]}
    end

    test "names a renamed attribute" do
      query = filter(Task, title == "Buy milk")

      assert old!(query, [@rename_title]).filter == [{:name, :==, "Buy milk"}]
    end

    test "names the reference field of a renamed relationship" do
      query = filter(Task, project_id == "02wLIRxqmq3AUo6vl2OW37")

      assert old!(query, [@rename_project]).filter ==
               [{:board_id, :==, "02wLIRxqmq3AUo6vl2OW37"}]
    end

    test "names every hop of a path and the attribute it ends at" do
      query = filter(Task, project.title == "Home")

      assert old!(query, [@rename_project, @rename_project_title]).filter ==
               [{[:board, :name], :==, "Home"}]
    end

    test "names an attribute compared with" do
      query = filter(Task, title == project.title)

      assert old!(query, [@rename_project, @rename_project_title, @rename_title]).filter ==
               [{:name, :==, {:attribute, [:board, :name]}}]
    end

    test "names a renamed enum value" do
      query = filter(Task, status == :done)

      assert old!(query, [@rename_status, @rename_done]).filter == [{:state, :==, :closed}]
    end

    test "names the renamed values of a list in place and keeps nil" do
      query = filter(Task, status in [:open, nil, :done])

      assert old!(query, [@rename_done]).filter == [{:status, :in, [:open, nil, :closed]}]
    end

    test "names a renamed enum value an attribute a path ends at is compared with" do
      term = %Query{
        entity: Subtask,
        filter: [{[:task, :status], :==, :done}]
      }

      assert to_old(lens!([@rename_status, @rename_done]), term) ==
               {:ok, %{term | filter: [{[:task, :state], :==, :closed}]}}
    end

    test "names a renamed enum value of a row above" do
      query = filter(Label, any(task <- tasks, any(label <- task.labels, task.status == :done)))

      assert old!(query, [@rename_labels, @rename_status, @rename_done]).filter == [
               {:any, {[:tasks], [{:any, {[:tags], [{{:outer, 1, :state}, :==, :closed}]}}]}}
             ]
    end

    test "names what every alternative of a disjunction reads" do
      query = filter(Task, title == "a" or (position > 1 and status == :done))

      assert %Query{filter: [{:or, alternatives}]} =
               old!(query, [@rename_done, @rename_position, @rename_title])

      sorted_alternatives =
        alternatives
        |> Enum.map(&Enum.sort/1)
        |> Enum.sort()

      assert sorted_alternatives == [
               [{:name, :==, "a"}],
               [{:rank, :>, 1}, {:status, :==, :closed}]
             ]
    end

    test "names a quantifier's source and what its condition reads on the related row" do
      ops = [@rename_label_text, @rename_labels]

      for {query, quantifier} <- [
            {filter(Task, all(label <- labels, label.text == "x")), :all},
            {filter(Task, any(label <- labels, label.text == "x")), :any},
            {filter(Task, none(label <- labels, label.text == "x")), :none}
          ] do
        assert old!(query, ops).filter == [{quantifier, {[:tags], [{:name, :==, "x"}]}}]
      end
    end

    test "names what a nested quantifier reads on the rows above it, each by its own type" do
      query =
        filter(
          Project,
          any(task <- tasks, any(label <- task.labels, label.text == task.title))
        )

      ops = [@rename_label_text, @rename_labels, @rename_position, @rename_title]

      assert old!(query, ops).filter == [
               {:any,
                {[:tasks], [{:any, {[:tags], [{:name, :==, {:attribute, {:outer, 1, :name}}}]}}]}}
             ]
    end

    test "names a quantifier's source starting at a row above" do
      term = %Query{
        entity: Task,
        filter: [
          {:any, {[:project, :tasks], [{:any, {{:outer, 1, [:labels]}, [{:text, :==, "x"}]}}]}}
        ]
      }

      ops = [@rename_label_text, @rename_labels, @rename_project]

      assert to_old(lens!(ops), term) ==
               {:ok,
                %Query{
                  entity: Task,
                  filter: [
                    {:any,
                     {[:board, :tasks], [{:any, {{:outer, 1, [:tags]}, [{:name, :==, "x"}]}}]}}
                  ]
                }}
    end

    test "names the attributes a query is sorted by" do
      query = sort(Task, position: :desc, title: :asc)

      assert old!(query, [@rename_position, @rename_title]).sort ==
               [rank: :desc, name: :asc, id: :asc]
    end

    test "names an include with everything in its own term" do
      query = include(Task, project.tasks)

      ops = [@rename_project, %{op: :rename_entity_type, from: @board, to: Project}]

      assert old!(query, ops).include == %{
               board: %Query{
                 entity: @board,
                 include: %{tasks: %Query{entity: Task, sort: [id: :asc]}}
               }
             }
    end

    test "keeps the names of system attributes, derived fields and inverses" do
      query =
        Task
        |> filter(created_at != nil and heading == "a!")
        |> include(heading)
        |> sort(updated_at)

      ops = [@rename_position, @rename_title]

      assert old!(query, ops) == Stage.normalize(query)

      rows_query =
        Project
        |> filter(any(task <- done_tasks, task.title == "a"))
        |> include([done_tasks, tasks])

      assert %Query{
               filter: [{:any, {[:done_tasks], [{:name, :==, "a"}]}}],
               include: %{done_tasks: %Query{entity: Task}, tasks: %Query{entity: Task}}
             } = old!(rows_query, ops)
    end

    test "gives the term the key the tab spells its own with" do
      query =
        Task
        |> filter(
          title == "a" and status == :done and project.title == "Home" and
            (position > 1 or any(label <- labels, label.text == "x"))
        )
        |> include(project)
        |> sort(position)
        |> take(10)

      ops = [
        %{op: :rename_entity_type, from: @board, to: Project},
        %{op: :rename_entity_type, from: @card, to: Task},
        @rename_label_text,
        @rename_labels,
        @rename_position,
        @rename_project,
        @rename_project_title,
        @rename_status,
        @rename_title,
        @rename_done
      ]

      tab_term = %Query{
        entity: @card,
        filter: [
          {:name, :==, "a"},
          {:or, [[{:any, {[:tags], [{:name, :==, "x"}]}}], [{:rank, :>, 1}]]},
          {:state, :==, :closed},
          {[:board, :name], :==, "Home"}
        ],
        include: %{board: %Query{entity: @board}},
        sort: [rank: :asc, id: :asc],
        take: 10
      }

      old_term = old!(query, ops)

      assert Carry.spell_query(old_term) == Carry.spell_query(tab_term)
    end
  end

  describe "to_old/2 - names new since" do
    test "refuses an entity type" do
      ops = [%{op: :create_entity_type, entity_type: Label}]

      assert refused?(Label, ops)
      refute refused?(Task, ops)
    end

    test "refuses an attribute wherever the term reads it" do
      ops = [%{op: :add_attribute, entity_type: Task, name: :notes, type: :string, opts: []}]

      assert refused?(filter(Task, notes == "a"), ops)
      assert refused?(filter(Task, title == notes), ops)
      assert refused?(filter(Task, title == "a" or notes == "a"), ops)
      assert refused?(filter(Project, any(task <- tasks, task.notes == "a")), ops)
      assert refused?(sort(Task, notes), ops)
      refute refused?(filter(Task, title == "a"), ops)
    end

    test "refuses an attribute an include is sorted by" do
      ops = [%{op: :add_attribute, entity_type: Task, name: :notes, type: :string, opts: []}]

      term = %Query{
        entity: Project,
        include: %{tasks: %Query{entity: Task, sort: [notes: :asc, id: :asc]}}
      }

      assert to_old(lens!(ops), term) == :error
      assert to_old(lens!([]), term) == {:ok, term}
    end

    test "refuses a to-one relationship wherever the term reads it" do
      ops = [%{op: :add_relationship, entity_type: Task, name: :project, type: Project, opts: []}]

      assert refused?(filter(Task, project_id == "02wLIRxqmq3AUo6vl2OW37"), ops)
      assert refused?(filter(Task, project.title == "a"), ops)
      assert refused?(include(Task, project), ops)
      refute refused?(include(Task, labels), ops)
    end

    test "refuses a to-many relationship a quantifier reads" do
      ops = [%{op: :add_relationship, entity_type: Task, name: :labels, type: [Label], opts: []}]

      assert refused?(filter(Task, any(labels)), ops)
    end

    test "refuses an inverse of a relationship or of an entity type" do
      for op <- [
            %{op: :add_relationship, entity_type: Task, name: :project, type: Project, opts: []},
            %{op: :create_entity_type, entity_type: Task}
          ] do
        assert refused?(include(Project, tasks), [op])
        assert refused?(filter(Project, any(tasks)), [op])
        refute refused?(Project, [op])
      end
    end

    test "refuses an enum value, alone and in a list" do
      ops = [%{op: :add_enum_value, entity_type: Task, attribute: :status, value: :done}]

      assert refused?(filter(Task, status == :done), ops)
      assert refused?(filter(Task, status in [:open, :done]), ops)
      refute refused?(filter(Task, status == :open), ops)
    end

    test "refuses a derived field holding rows of an entity type new since" do
      ops = [%{op: :create_entity_type, entity_type: Task}]

      assert refused?(include(Project, done_tasks), ops)
      assert refused?(filter(Project, any(done_tasks)), ops)
    end

    test "refuses a derived field compared with a value name the tab has for another value" do
      ops = [
        %{op: :rename_enum_value, entity_type: Task, attribute: :status, from: :open, to: :done},
        %{op: :add_enum_value, entity_type: Task, attribute: :status, value: :open}
      ]

      assert refused?(filter(Task, stage == :open), ops)
      assert refused?(filter(Task, stage in [nil, :open]), ops)
      assert refused?(filter(Project, any(task <- tasks, task.stage == :open)), ops)
      assert refused?(filter(Task, stage == :open), Enum.take(ops, 1))
      refute refused?(filter(Task, stage == :open), [@rename_done])
      refute refused?(filter(Task, stage == nil), ops)
    end

    test "refuses two enum attributes compared when a value has another old name on each side" do
      ops = [
        %{op: :rename_enum_value, entity_type: Task, attribute: :status, from: :open, to: :done},
        %{op: :add_enum_value, entity_type: Task, attribute: :status, value: :open}
      ]

      same_ops = Enum.map(ops, &%{&1 | attribute: :previous_status})

      same_row = filter(Task, status == previous_status)

      two_rows =
        filter(Task, any(other <- project.tasks, other.status == previous_status))

      for query <- [same_row, two_rows] do
        assert refused?(query, ops)
        assert refused?(query, same_ops)
        refute refused?(query, ops ++ same_ops)
        refute refused?(query, [])
      end
    end

    test "refuses a derived enum field compared with another field when an enum changed a value" do
      renames = [@rename_done, %{@rename_done | attribute: :previous_status}]
      unrelated = %{op: :add_enum_value, entity_type: Label, attribute: :kind, value: :bug}

      for query <- [
            filter(Task, stage == previous_status),
            filter(Task, previous_status == stage)
          ] do
        assert refused?(query, renames)
        refute refused?(query, [unrelated])
      end
    end

    test "refuses a derived field or an inverse under a name the tab has for something else" do
      assert refused?(filter(Task, heading == "a!"), [
               %{op: :rename_attribute, entity_type: Task, from: :heading, to: :title}
             ])

      assert refused?(include(Label, tasks), [
               %{op: :rename_relationship, entity_type: Label, from: :tasks, to: :entries}
             ])
    end
  end

  describe "to_old/2 - reordered enums" do
    test "names a reordered enum a query is sorted by" do
      for query <- [sort(Task, status), sort(Task, position: :asc, status: :desc)] do
        assert old!(query, [@reorder_status]) == Stage.normalize(query)
      end
    end

    test "names a reordered enum compared with a value by its order" do
      for query <- [
            filter(Task, status < :open),
            filter(Task, status <= :open),
            filter(Task, status > :done),
            filter(Task, status >= :done),
            filter(Task, title == "a" or status > :done)
          ] do
        assert old!(query, [@reorder_status]) == Stage.normalize(query)
      end
    end

    test "refuses a range comparison with a reordered enum on either side" do
      query = filter(Task, previous_status < status)

      assert refused?(query, [@reorder_status])
      assert refused?(query, [%{@reorder_status | attribute: :previous_status}])
      refute refused?(query, [@reorder_phase])
    end

    test "refuses a reordered enum compared by order with the same one of a row above" do
      for operator <- [:<, :<=, :>, :>=] do
        term = status_of_two_rows(operator)

        assert to_old(lens!([@reorder_status]), term) == :error
        assert to_old(lens!([]), term) == {:ok, term}
      end
    end

    test "names one inside a quantifier and a path" do
      terms = [
        %Query{entity: Project, filter: [{:any, {[:tasks], [{:status, :>, :done}]}}]},
        %Query{entity: Subtask, filter: [{[:task, :status], :>, :done}]}
      ]

      for term <- terms do
        assert to_old(lens!([@reorder_status]), term) == {:ok, term}
      end
    end

    test "names one renamed since the reorder, and its values" do
      ops = [%{@reorder_status | attribute: :state}, @rename_status, @rename_done]

      assert %Query{filter: [{:state, :<=, :closed}], sort: [state: :asc, id: :asc]} =
               Task
               |> filter(status <= :done)
               |> sort(status)
               |> old!(ops)
    end

    test "keeps the list a reordered enum is compared with as it's written" do
      for query <- [
            filter(Task, status in [:done, :done]),
            filter(Task, status not in [:open, :done, :open])
          ] do
        assert old!(query, [@reorder_status]) == Stage.normalize(query)
      end
    end

    test "names a derived field computed from an enum whose order was taken back" do
      ops = [%{@reorder_phase | values: [:done, :in_review, :in_progress, :todo]}, @reorder_phase]
      lens = phase_lens!([:todo, :in_progress, :in_review, :done], ops)

      term =
        Task
        |> filter(started? == true)
        |> Stage.normalize()

      assert to_old(lens, term) == {:ok, term}
    end

    test "goes by no order that was taken back" do
      ops = [%{@reorder_status | values: [:open, :done]}, @reorder_status]
      enum = {:status, :enum, [optional: true, values: [:done, :open]]}
      definitions = %{attributes: [enum], relationships: [], roles: [], uniques: []}
      {:ok, lens} = Lens.build(%{Model.empty() | entity_types: %{Task => definitions}}, ops)

      for query <- [
            filter(Task, stage > :done),
            filter(Task, status > previous_status),
            include(Project, late_tasks),
            sort(Task, stage)
          ] do
        term = Stage.normalize(query)

        assert to_old(lens, term) == {:ok, term}
        assert refused?(query, [@reorder_status])
      end
    end

    test "names a derived field computed from an enum by where an added value took a deleted one's place" do
      add_in_review = %{
        @add_in_review
        | opts: [after: :in_progress, old_clients_get: :paused]
      }

      ops = [
        add_in_review,
        %{op: :delete_enum_value, entity_type: Task, attribute: :phase, value: :paused}
      ]

      term =
        Task
        |> filter(started? == true)
        |> Stage.normalize()

      same_place_lens = phase_lens!([:todo, :in_progress, :paused, :done], ops)
      assert to_old(same_place_lens, term) == {:ok, term}

      other_place_lens = phase_lens!([:paused, :todo, :in_progress, :done], ops)
      assert to_old(other_place_lens, term) == :error
    end

    # The tab orders the rows of an include itself.
    test "names one an include is sorted by, at any level" do
      tasks_term = %Query{entity: Task, sort: [status: :desc, id: :asc]}
      old_tasks_term = %{tasks_term | sort: [state: :desc, id: :asc]}

      ops = [%{@reorder_status | attribute: :state}, @rename_status]

      assert to_old(lens!(ops), %Query{entity: Project, include: %{tasks: tasks_term}}) ==
               {:ok, %Query{entity: Project, include: %{tasks: old_tasks_term}}}

      project_term = %Query{entity: Project, include: %{tasks: tasks_term}}
      old_project_term = %{project_term | include: %{tasks: old_tasks_term}}

      assert to_old(lens!(ops), %Query{entity: Task, include: %{project: project_term}}) ==
               {:ok, %Query{entity: Task, include: %{project: old_project_term}}}
    end

    test "names a reordered enum a query only tests for equality" do
      for query <- [
            filter(Task, status == :done),
            filter(Task, status != :done),
            filter(Task, status in [:done, nil]),
            filter(Task, status == previous_status)
          ] do
        assert old!(query, [@reorder_status]) == Stage.normalize(query)
      end
    end

    test "names an enum with a value added among the others" do
      ops = [
        %{
          op: :add_enum_value,
          entity_type: Task,
          attribute: :status,
          value: :paused,
          opts: [after: :done]
        }
      ]

      for query <- [sort(Task, status), filter(Task, status > :done)] do
        assert old!(query, ops) == Stage.normalize(query)
      end
    end
  end

  describe "to_old/2 - derived fields going by a reordered enum" do
    @reorder_previous_status %{@reorder_status | attribute: :previous_status}

    test "refuses a query reading a set sorted by the enum and cut" do
      for query <- [
            filter(Project, any(next_tasks)),
            filter(Project, any(task <- next_tasks, task.title == "a")),
            filter(
              Project,
              any(task <- next_tasks, any(label <- task.labels, label.text == "x"))
            ),
            filter(Task, none(task <- project.next_tasks, task.title == "a"))
          ] do
        assert refused?(query, [@reorder_status])
        refute refused?(query, [@reorder_previous_status])
      end
    end

    test "refuses a query filtered or sorted by a field comparing by the enum's order" do
      for query <- [
            filter(Project, late_count > 1),
            filter(Task, late? == true),
            filter(Task, title == "a" or project.late_count == 0),
            sort(Project, late_count),
            sort(Task, late?)
          ] do
        assert refused?(query, [@reorder_status])
        refute refused?(query, [@reorder_previous_status])
      end
    end

    test "refuses a field going by the enum's order through another derived field" do
      for query <- [
            filter(Project, noted_next_count > 0),
            filter(Project, any(next_staged_tasks))
          ] do
        assert refused?(query, [@reorder_status])
        refute refused?(query, [@reorder_previous_status])
      end
    end

    test "refuses a query ordered by a derived enum handing on the enum" do
      for query <- [
            filter(Project, any(task <- tasks, task.stage > :done)),
            filter(Subtask, task.stage > :done),
            filter(Task, previous_status < stage),
            filter(Task, stage > :done),
            sort(Task, stage)
          ] do
        assert refused?(query, [@reorder_status])
        refute refused?(query, [@reorder_phase])
      end
    end

    # The server sends only the tasks the filter matches.
    test "refuses an included field filtering an inverse by the enum's order, at any level" do
      for query <- [
            include(Project, late_count),
            include(Project, late_tasks),
            include(Project, related_tasks),
            include(Task, project.late_tasks)
          ] do
        assert refused?(query, [@reorder_status])
        refute refused?(query, [@reorder_previous_status])
      end
    end

    test "refuses an included field's filter joined with what the query reads of the same set" do
      query =
        Project
        |> filter(any(task <- tasks, task.title == "a"))
        |> include(late_tasks)

      assert refused?(query, [@reorder_status])
      refute refused?(query, [@reorder_previous_status])
    end

    test "refuses an include sorted by a field filtering an inverse by the enum's order" do
      term = %Query{
        entity: Project,
        include: %{tasks: %Query{entity: Task, sort: [late_sibling_count: :asc, id: :asc]}}
      }

      assert to_old(lens!([@reorder_status]), term) == :error
      assert to_old(lens!([@reorder_previous_status]), term) == {:ok, term}
    end

    test "refuses the enum once a newer value placed elsewhere has taken a deleted one's name" do
      ops = [
        %{
          op: :add_enum_value,
          entity_type: Task,
          attribute: :status,
          value: :open,
          opts: [old_clients_get: :todo]
        },
        %{op: :delete_enum_value, entity_type: Task, attribute: :status, value: :todo}
      ]

      moved_lens = phase_lens!([:todo, :done], ops, :status)
      kept_lens = phase_lens!([:done, :todo], ops, :status)

      for query <- [filter(Project, any(next_tasks)), include(Project, late_tasks)] do
        term = Stage.normalize(query)

        assert to_old(moved_lens, term) == :error
        assert to_old(kept_lens, term) == {:ok, term}
      end

      unordered_term =
        Project
        |> filter(any(done_tasks))
        |> Stage.normalize()

      assert to_old(moved_lens, unordered_term) == {:ok, unordered_term}
    end

    test "names a field the enum's order has no say in" do
      for query <- [
            filter(Project, any(done_tasks)),
            filter(Project, any(first_tasks)),
            filter(Project, any(task <- by_late, task.title == "a")),
            filter(Project, any(sorted_tasks)),
            filter(Project, open_count > 1),
            filter(Project, task_count > 1),
            filter(Task, open? == true),
            filter(Task, pace > :slow),
            filter(Task, stage == :open),
            filter(Task, stage in [:done, nil]),
            sort(Task, pace)
          ] do
        assert old!(query, [@reorder_status]) == Stage.normalize(query)
      end
    end

    # The tab computes them in its own order, from rows sent whatever the order is.
    test "names an included field computed from rows the enum's order doesn't pick" do
      for query <- [
            include(Project, late_pinned_tasks),
            include(Project, next_tasks),
            include(Project, noted_next_count),
            include(Project, sorted_tasks),
            include(Project, tasks.late?),
            include(Task, [late?, stage])
          ] do
        assert old!(query, [@reorder_status]) == Stage.normalize(query)
      end
    end

    test "names an included field whose rows the query has sent whole" do
      query = include(Project, [late_tasks, tasks])

      assert old!(query, [@reorder_status]) == Stage.normalize(query)

      read_whole = include(filter(Project, all(task <- tasks, task.title == "a")), late_tasks)

      assert old!(read_whole, [@reorder_status]) == Stage.normalize(read_whole)

      # What the rows of the read field include is filtered by the same enum, one level down.
      read_deeper = include(filter(Project, any(related_tasks)), late_tasks)

      assert old!(read_deeper, [@reorder_status]) == Stage.normalize(read_deeper)
    end

    test "names a count including a field going by the enum's order" do
      query = count(include(Project, late_tasks))

      assert old!(query, [@reorder_status]) == Stage.normalize(query)
    end

    test "names a set whose rows include a field going by the enum's order when only reading it" do
      query = filter(Project, any(related_tasks))

      assert old!(query, [@reorder_status]) == Stage.normalize(query)
    end

    test "names an include sorted by a derived enum handing on the enum" do
      term = %Query{
        entity: Project,
        include: %{tasks: %Query{entity: Task, sort: [stage: :asc, id: :asc]}}
      }

      assert to_old(lens!([@reorder_status]), term) == {:ok, term}
    end
  end

  describe "to_old/2 - enum values old clients get as an older one" do
    @add_done_as_open %{
      op: :add_enum_value,
      entity_type: Task,
      attribute: :status,
      value: :done,
      opts: [old_clients_get: :open]
    }

    test "names the older value for either one the enum is compared with" do
      for value <- [:done, :open], operator <- [:==, :!=, :<, :<=, :>, :>=] do
        for {entity_type, clause_with} <- [
              {Task, & &1},
              {Task, &{:or, [[&1], [{:title, :==, "a"}]]}},
              {Project, &{:any, {[:tasks], [&1]}}},
              {Label,
               &{:any,
                {[:tasks], [{:none, {[:labels], [put_elem(&1, 0, {:outer, 1, :status})]}}]}}},
              {Subtask, &put_elem(&1, 0, [:task, :status])}
            ] do
          term = %Query{entity: entity_type, filter: [clause_with.({:status, operator, value})]}
          old = %{term | filter: [clause_with.({:status, operator, :open})]}

          assert to_old(lens!([@add_done_as_open]), term) == {:ok, old}
        end
      end
    end

    test "names each older value of a list once, in its first place" do
      for {values, old_values} <- [
            {[:done, :in_review, :in_progress], [:done, :in_progress]},
            {[:in_review, :todo, :in_progress], [:in_progress, :todo]},
            {[:in_progress, nil, :in_review], [:in_progress, nil]},
            {[nil, :in_review], [nil, :in_progress]},
            {[:in_review], [:in_progress]},
            {[nil], [nil]}
          ],
          operator <- [:in, :not_in] do
        assert old_phase_clause({:phase, operator, values}) == {:phase, operator, old_values}
      end
    end

    test "names a comparison for a list of several values the tab has as one" do
      values = [:in_review, :in_progress]

      assert old_phase_clause({:phase, :in, values}) == {:phase, :==, :in_progress}
      assert old_phase_clause({:phase, :not_in, values}) == {:phase, :!=, :in_progress}
    end

    test "names every value of a list repeating one" do
      for {values, old_values} <- [
            {[:in_progress, :in_progress], [:in_progress, :in_progress]},
            {[:in_review, :todo, :in_review], [:in_progress, :todo, :in_progress]},
            {[:todo, :todo], [:todo, :todo]},
            {[nil, nil], [nil, nil]}
          ],
          operator <- [:in, :not_in] do
        assert old_phase_clause({:phase, operator, values}) == {:phase, operator, old_values}
      end
    end

    test "keeps the lists other fields are compared with as they're written" do
      for clause <- [
            {:position, :in, [1, 1]},
            {:previous_status, :in, [:open, :open]},
            {:status, :not_in, [:done, :open, :done]},
            {:title, :in, ["a", "b", "a"]}
          ] do
        assert old_phase_clause(clause) == clause
      end
    end

    test "refuses a value new since that goes out as no other" do
      ops = [@add_in_review, %{@add_in_review | opts: [], value: :done}]
      lens = phase_lens!([:todo, :in_progress], ops)

      for query <- [
            filter(Task, phase == :done),
            filter(Task, phase < :done),
            filter(Task, phase in [:todo, :done])
          ] do
        assert to_old(lens, Stage.normalize(query)) == :error
      end
    end

    test "refuses the enum compared with another field, on either side" do
      for query <- [
            filter(Task, status == previous_status),
            filter(Task, previous_status == status),
            filter(Task, previous_status < status),
            filter(Task, stage == previous_status)
          ] do
        assert refused?(query, [@add_done_as_open])
        refute refused?(query, [])
      end
    end

    test "refuses two enums of the same changes compared" do
      ops = [@add_done_as_open, %{@add_done_as_open | attribute: :previous_status}]

      assert refused?(filter(Task, status == previous_status), ops)
    end

    # Two rows can have equal names and other values.
    test "refuses the enum compared with the same one of a row above" do
      for operator <- [:==, :!=, :<, :<=, :>, :>=] do
        term = status_of_two_rows(operator)

        assert to_old(lens!([@add_done_as_open]), term) == :error
        assert to_old(lens!([]), term) == {:ok, term}
      end
    end

    test "names the enum a query is sorted by" do
      for query <- [sort(Task, status), sort(Task, position: :asc, status: :desc)] do
        assert old!(query, [@add_done_as_open]) == Stage.normalize(query)
      end
    end

    # The tab orders the rows of an include itself, by the values it has.
    test "names an include sorted by the enum" do
      term = %Query{
        entity: Project,
        include: %{tasks: %Query{entity: Task, sort: [status: :asc, id: :asc]}}
      }

      assert to_old(lens!([@add_done_as_open]), term) == {:ok, term}
    end

    test "leaves a derived boolean compared with a value name of an enum it isn't computed from" do
      ops = [%{@add_done_as_open | value: false}]

      for value <- [true, false] do
        refute refused?(filter(Task, noted? == ^value), ops)
        assert refused?(filter(Task, open? == ^value), ops)
      end
    end

    test "refuses a derived field compared with either value" do
      assert refused?(filter(Task, stage == :done), [@add_done_as_open])
      assert refused?(filter(Task, stage == :open), [@add_done_as_open])
    end

    # The tab has every done task as an open one.
    test "refuses a derived field computed from the enum" do
      for query <- [
            filter(Task, open? == true),
            filter(Task, project.open_count > 1),
            filter(Project, any(done_tasks)),
            filter(Project, open_count > 1),
            include(Project, badged_tasks),
            include(Project, done_tasks),
            sort(Project, open_count)
          ] do
        assert refused?(query, [@add_done_as_open])
        refute refused?(query, [])
      end
    end

    test "names a derived field computed from other fields, or only including the enum's" do
      for query <- [
            filter(Task, heading == "a!"),
            filter(Project, any(badged_tasks)),
            include(Project, first_tasks)
          ] do
        assert old!(query, [@add_done_as_open]) == Stage.normalize(query)
      end
    end

    test "names a query testing the enum for nil, or reading other fields" do
      for query <- [
            Task,
            count(Task),
            filter(Task, status == nil),
            filter(Task, status != nil),
            filter(Task, previous_status == :open),
            sort(Task, previous_status),
            include(Project, tasks)
          ] do
        assert old!(query, [@add_done_as_open]) == Stage.normalize(query)
      end
    end
  end

  describe "to_old/2 - derived fields and members given to the tab" do
    @update_notes %{
      op: :update_attribute,
      entity_type: Task,
      name: :notes,
      line: 1,
      changes: [optional: true, old_clients_get: "none"]
    }

    @project_id "02wLIRxqmq3AUo6vl2OW37"

    # A lens of a tab whose tasks have the given attributes and a project.
    defp task_lens!(attributes, ops) do
      entry = task_entry(attributes, [{:project, Project, []}])
      model = put_in(Model.empty().entity_types[Task], entry)
      {:ok, lens} = Lens.build(model, ops)

      lens
    end

    defp task_entry(attributes, relationships),
      do: %{attributes: attributes, relationships: relationships, roles: [], uniques: []}

    # The tab has "none" where the current rows have nil.
    test "refuses a derived field computed from a field the tab has another value for" do
      lens = task_lens!([{:notes, :string, []}], [@update_notes])

      for query <- [
            filter(Task, noted? == true),
            filter(Project, any(task <- badged_tasks, task.noted? == true)),
            filter(Subtask, task.noted? == true),
            include(Project, badged_tasks),
            include(Task, noted?)
          ] do
        assert to_old(lens, Stage.normalize(query)) == :error
        refute refused?(query, [])
      end
    end

    test "refuses one computed from a retyped field, whatever the tab's value is computed from" do
      for value <- [1, %Value{term: {:name, [:position]}}] do
        op = %{@update_notes | changes: [old_clients_get: value, type: :string]}
        lens = task_lens!([{:notes, :integer, []}, {:position, :integer, []}], [op])
        query = filter(Task, noted? == true)

        assert to_old(lens, Stage.normalize(query)) == :error
      end
    end

    test "refuses one following a to-one the tab has another row for, from either side" do
      op = %{
        op: :update_relationship,
        entity_type: Task,
        name: :project,
        line: 1,
        changes: [optional: true, old_clients_get: @project_id]
      }

      lens = task_lens!([{:title, :string, []}], [op])

      for query <- [filter(Task, project_title == "a"), sort(Project, open_count)] do
        assert to_old(lens, Stage.normalize(query)) == :error
        refute refused?(query, [])
      end
    end

    test "refuses one following a to-many that was a to-one for the tab, from either side" do
      op = %{
        op: :update_relationship,
        entity_type: Task,
        name: :labels,
        line: 1,
        changes: [type: [Label]]
      }

      model = put_in(Model.empty().entity_types[Task], task_entry([], [{:labels, Label, []}]))
      {:ok, lens} = Lens.build(model, [op])

      for query <- [filter(Task, label_count > 1), sort(Label, task_count)] do
        term = Stage.normalize(query)

        assert to_old(lens, term) == :error
        assert to_old(task_lens!([], []), term) == {:ok, term}
      end
    end

    test "names a derived field computed only from fields the tab gets as they are" do
      lens = task_lens!([{:notes, :string, []}, {:title, :string, []}], [@update_notes])

      for query <- [
            filter(Task, heading == "a!"),
            filter(Task, open? == true),
            filter(Task, any(task <- project.badged_tasks, task.title == "a")),
            filter(Project, any(badged_tasks)),
            include(Project, first_tasks)
          ] do
        term = Stage.normalize(query)

        assert to_old(lens, term) == {:ok, term}
      end
    end

    test "names one computed from a field the tab gets as it is and for another member too" do
      op = %{
        op: :delete_attribute,
        entity_type: Task,
        name: :label,
        line: 1,
        opts: [old_clients_get: %Value{term: {:name, [:title]}}]
      }

      lens = task_lens!([{:label, :string, []}, {:title, :string, []}], [op])
      query = filter(Task, heading == "a!")
      term = Stage.normalize(query)

      assert %{label: _given} = lens.types[Task].given
      assert to_old(lens, term) == {:ok, term}
    end
  end

  describe "to_old/2 - role grants" do
    test "names a renamed entity type, alone and in a list" do
      ops = [%{op: :rename_entity_type, from: @card, to: Module39}]

      assert old!(filter(RoleGrant, entity_type == Module39), ops).filter ==
               [{:entity_type, :==, @card}]

      assert %Query{filter: [{:entity_type, :in, values}]} =
               old!(filter(RoleGrant, entity_type in [nil, Module11, Module39]), ops)

      assert Enum.sort(values) == Enum.sort([nil, Module11, @card])
    end

    test "names a role every entity type declaring it has under one old name" do
      ops = rename_role(:keeper, :maintainer)

      assert old!(filter(RoleGrant, role == :maintainer), ops).filter == [{:role, :==, :keeper}]
      assert old!(filter(RoleGrant, role != :maintainer), ops).filter == [{:role, :!=, :keeper}]
    end

    test "keeps a role no entity type has renamed" do
      ops = rename_role(:keeper, :maintainer)

      assert old!(filter(RoleGrant, role == :owner), ops).filter == [{:role, :==, :owner}]
    end

    test "names a renamed global role" do
      ops = [%{op: :rename_role, from: MyApp.Roles.Admin, to: GlobalRole}]

      assert old!(filter(RoleGrant, role == GlobalRole), ops).filter ==
               [{:role, :==, MyApp.Roles.Admin}]
    end

    test "refuses a role with another old name on some entity type" do
      ops = [%{op: :rename_role, entity_type: Module12, from: :boss, to: :owner}]

      assert refused?(filter(RoleGrant, role == :owner), ops)
      assert refused?(filter(RoleGrant, role in [:editor, :owner]), ops)
      refute refused?(filter(RoleGrant, role == :editor), ops)
    end

    test "refuses a role an entity type has had added since, though others had it" do
      for op <- [
            %{op: :create_entity_type, entity_type: Module11},
            %{op: :add_role, entity_type: Module11, name: :owner, opts: []}
          ] do
        assert refused?(filter(RoleGrant, role == :owner), [op])
        refute refused?(filter(RoleGrant, role == :viewer), [op])
      end
    end

    test "refuses a role whose old name some entity type has renamed to another" do
      ops = [%{op: :rename_role, entity_type: Module12, from: :owner, to: :admin}]

      assert refused?(filter(RoleGrant, role == :owner), ops)
      refute refused?(filter(RoleGrant, role == :editor), ops)
    end

    test "refuses an entity type and a role new since" do
      added =
        for owner <- role_owners(:maintainer),
            do: %{op: :add_role, entity_type: owner, name: :maintainer, opts: []}

      assert refused?(filter(RoleGrant, entity_type == Module39), [
               %{op: :create_entity_type, entity_type: Module39}
             ])

      assert refused?(filter(RoleGrant, role == :maintainer), added)

      assert refused?(filter(RoleGrant, role == GlobalRole), [
               %{op: :create_role, role: GlobalRole, opts: []}
             ])
    end

    test "refuses a role compared with another field when the role has changed on some entity type" do
      ops = [%{op: :rename_role, entity_type: Module12, from: :owner, to: :editor}]

      for name <- [:level, :offered] do
        term = %Query{
          entity: Member,
          filter: [{:any, {[:grants], [{{:outer, 1, name}, :==, {:attribute, :role}}]}}]
        }

        assert to_old(lens!(ops), term) == :error
        assert to_old(lens!([]), term) == {:ok, term}
      end
    end

    test "refuses a query ordered by a role a rename has moved among the others" do
      moved = rename_role(:zookeeper, :maintainer)
      in_place = rename_role(:keeper, :maintainer)

      for query <- [sort(RoleGrant, role), filter(RoleGrant, role > :editor)] do
        assert refused?(query, moved)
        refute refused?(query, in_place)
      end

      refute refused?(filter(RoleGrant, role == :maintainer), moved)
    end

    test "names an include ordered by a role a rename has moved among the others" do
      term = %Query{
        entity: Member,
        include: %{grants: %Query{entity: RoleGrant, sort: [role: :asc, id: :asc]}}
      }

      assert to_old(lens!(rename_role(:zookeeper, :maintainer)), term) == {:ok, term}
    end

    test "refuses a derived field taking the first grants by a role a rename has moved" do
      query = filter(Member, any(grant <- first_grants, grant.entity_type == Module39))

      assert refused?(query, rename_role(:zookeeper, :maintainer))
      refute refused?(query, rename_role(:keeper, :maintainer))
    end

    test "refuses an included derived field filtering grants by a role a rename has moved" do
      query = include(Member, late_grants)

      assert refused?(query, rename_role(:zookeeper, :maintainer))
      refute refused?(query, rename_role(:keeper, :maintainer))
    end

    test "refuses a query ordered by an entity type a rename has moved among the others" do
      query = sort(RoleGrant, entity_type)

      assert refused?(query, [%{op: :rename_entity_type, from: AAA, to: Module39}])

      refute refused?(query, [
               %{
                 op: :rename_entity_type,
                 from: Hologram.Test.Fixtures.Entity.Module39Old,
                 to: Module39
               }
             ])

      refute refused?(query, [%{op: :create_entity_type, entity_type: Module39}])
    end
  end

  describe "widen/2" do
    # A lens of a tab whose tasks have the given phases, in its order.
    defp phase_lens!(old_values, ops, name \\ :phase) do
      definitions = %{
        attributes: [{name, :enum, [optional: true, values: old_values]}],
        relationships: [],
        roles: [],
        uniques: []
      }

      {:ok, lens} = Lens.build(%{Model.empty() | entity_types: %{Task => definitions}}, ops)

      lens
    end

    # The tab has the tasks in review as ones in progress.
    defp shared_lens!, do: phase_lens!([:todo, :in_progress, :done], [@add_in_review])

    defp reordered_lens!,
      do: phase_lens!([:done, :in_review, :todo, :in_progress], [@reorder_phase])

    defp widened(query, lens), do: widen(lens, Stage.normalize(query))

    defp widened_filter(query, lens), do: widened(query, lens).filter

    test "returns a term comparing and sorting by nothing the tab has otherwise as it is" do
      query =
        Task
        |> filter(
          status in [:open, :done] and previous_status > :done and stage == :open and
            status != previous_status and project.title == "Home" and
            (position > 1 or any(label <- labels, label.text == title))
        )
        |> include([heading, labels, project.done_tasks])
        |> sort(status: :desc, title: :asc)
        |> take(5)

      for lens <- [lens!([]), reordered_lens!(), shared_lens!()] do
        assert widened(query, lens) == Stage.normalize(query)
      end
    end

    test "leaves an enum with a value added that goes out as no other" do
      op = %{@add_in_review | opts: [after: :in_progress]}
      lens = phase_lens!([:todo, :in_progress, :done], [op])

      query =
        Task
        |> filter(phase > :todo and phase != :done)
        |> sort(phase)

      assert widened(query, lens) == Stage.normalize(query)
    end

    test "leaves role grants" do
      query =
        RoleGrant
        |> filter(role in [:editor, :owner] and role > :editor)
        |> sort(role)

      assert widened(query, shared_lens!()) == Stage.normalize(query)
    end

    test "takes a value of a shared enum for every one with its name" do
      lens = shared_lens!()

      for {query, operator, values} <- [
            {filter(Task, phase == :in_progress), :in, [:in_progress, :in_review]},
            {filter(Task, phase == :todo), :in, [:todo]},
            {filter(Task, phase != :in_progress), :not_in, [:in_progress, :in_review]},
            {filter(Task, phase in [:in_progress, :todo]), :in,
             [:todo, :in_progress, :in_review]},
            {filter(Task, phase not in [:done, :in_review]), :not_in,
             [:in_progress, :in_review, :done]}
          ] do
        assert widened_filter(query, lens) == [{:phase, operator, values}]
      end
    end

    test "compares a shared enum in the tab's order" do
      lens = shared_lens!()

      for {query, values} <- [
            {filter(Task, phase < :in_review), [:todo]},
            {filter(Task, phase <= :in_progress), [:todo, :in_progress, :in_review]},
            {filter(Task, phase > :in_progress), [:done]},
            {filter(Task, phase >= :in_review), [:in_progress, :in_review, :done]},
            {filter(Task, phase > :done), []}
          ] do
        assert widened_filter(query, lens) == [{:phase, :in, values}]
      end
    end

    test "compares a reordered enum in the tab's order" do
      lens = reordered_lens!()

      for {query, values} <- [
            {filter(Task, phase < :todo), [:in_review, :done]},
            {filter(Task, phase <= :todo), [:todo, :in_review, :done]},
            {filter(Task, phase > :todo), [:in_progress]},
            {filter(Task, phase >= :todo), [:todo, :in_progress]},
            {filter(Task, phase < :done), []}
          ] do
        assert widened_filter(query, lens) == [{:phase, :in, values}]
      end
    end

    test "leaves a reordered enum a query only tests for equality" do
      for query <- [
            filter(Task, phase == :done),
            filter(Task, phase != :done),
            filter(Task, phase in [:in_review, nil, :done]),
            filter(Task, phase not in [:in_review, :done])
          ] do
        assert widened(query, reordered_lens!()) == Stage.normalize(query)
      end
    end

    test "leaves a test for nil, and keeps nil in a list" do
      lens = shared_lens!()

      for query <- [
            filter(Task, phase == nil),
            filter(Task, phase != nil),
            filter(Task, phase in [nil])
          ],
          tested_lens <- [lens, reordered_lens!()] do
        assert widened(query, tested_lens) == Stage.normalize(query)
      end

      assert widened_filter(filter(Task, phase in [:in_review, nil]), lens) == [
               {:phase, :in, [nil, :in_progress, :in_review]}
             ]

      assert widened_filter(filter(Task, phase not in [nil, :todo]), lens) == [
               {:phase, :not_in, [nil, :todo]}
             ]
    end

    defp old_key(query, lens) do
      {:ok, old_term} = to_old(lens, Stage.normalize(query))

      Carry.spell_query(old_term)
    end

    test "widens terms with one key to the same term" do
      lens = shared_lens!()

      for {query, other_query} <- [
            {filter(Task, phase == :in_progress), filter(Task, phase == :in_review)},
            {filter(Task, phase != :in_progress), filter(Task, phase != :in_review)},
            {filter(Task, phase in [:in_review, :in_progress]),
             filter(Task, phase == :in_progress)},
            {filter(Task, phase not in [:in_progress, :in_review]),
             filter(Task, phase != :in_review)},
            {filter(Task, phase in [:in_review, nil]),
             filter(Task, phase in [:in_progress, nil])},
            {filter(Task, phase >= :in_review), filter(Task, phase >= :in_progress)},
            {filter(Task, phase < :in_review), filter(Task, phase < :in_progress)},
            {filter(Task, phase == :in_progress or phase == :done),
             filter(Task, phase == :in_review or phase == :done)}
          ] do
        assert old_key(query, lens) == old_key(other_query, lens)
        assert widened(query, lens) == widened(other_query, lens)
      end
    end

    test "widens a clause at any depth" do
      for {lens, operator, values} <- [
            {shared_lens!(), :==, [:in_progress, :in_review]},
            {reordered_lens!(), :>=, [:in_progress, :in_review, :todo]}
          ] do
        clause = {:phase, operator, :in_review}
        widened_values = Enum.filter([:todo, :in_progress, :in_review, :done], &(&1 in values))
        widened_clause = {:phase, :in, widened_values}

        for {entity_type, deep_clause, widened_deep_clause} <- [
              {Subtask, {[:task, :phase], operator, :in_review},
               {[:task, :phase], :in, widened_values}},
              {Task, {:or, [[clause], [{:title, :==, "a"}]]},
               {:or, [[widened_clause], [{:title, :==, "a"}]]}},
              {Project, {:all, {[:tasks], [clause]}}, {:all, {[:tasks], [widened_clause]}}},
              {Project, {:any, {[:tasks], [{:any, {[:labels, :tasks], [clause]}}]}},
               {:any, {[:tasks], [{:any, {[:labels, :tasks], [widened_clause]}}]}}},
              {Task, {:none, {[:labels], [{{:outer, 1, :phase}, operator, :in_review}]}},
               {:none, {[:labels], [{{:outer, 1, :phase}, :in, widened_values}]}}},
              {Subtask,
               {:any, {[:task, :labels], [{{:outer, 1, [:task, :phase]}, operator, :in_review}]}},
               {:any, {[:task, :labels], [{{:outer, 1, [:task, :phase]}, :in, widened_values}]}}},
              {Task, {:any, {[:labels], [{:any, {{:outer, 1, [:project, :tasks]}, [clause]}}]}},
               {:any, {[:labels], [{:any, {{:outer, 1, [:project, :tasks]}, [widened_clause]}}]}}}
            ] do
          assert widened_filter(%Query{entity: entity_type, filter: [deep_clause]}, lens) ==
                   Stage.normalized_filter([widened_deep_clause])
        end
      end
    end

    test "sorts by the tab's order" do
      query =
        Task
        |> sort(title: :asc, phase: :desc)
        |> take(2)

      for {lens, ranks} <- [
            {shared_lens!(), [[:todo], [:in_progress, :in_review], [:done]]},
            {reordered_lens!(), [[:done], [:in_review], [:todo], [:in_progress]]}
          ] do
        sort = [{:title, :asc}, {{:ranked, :phase, ranks}, :desc}, {:id, :asc}]

        assert widened(query, lens) == %{Stage.normalize(query) | sort: sort}
      end
    end

    test "widens an include" do
      term = %Query{
        entity: Subtask,
        include: %{
          task: %Query{
            entity: Task,
            include: %{
              labels: %Query{
                entity: Label,
                include: %{
                  tasks: %Query{
                    entity: Task,
                    filter: [{:phase, :==, :in_review}],
                    sort: [phase: :asc]
                  }
                }
              }
            }
          }
        }
      }

      tasks = widened(term, shared_lens!()).include.task.include.labels.include.tasks

      assert tasks.filter == [{:phase, :in, [:in_progress, :in_review]}]

      assert tasks.sort == [
               {{:ranked, :phase, [[:todo], [:in_progress, :in_review], [:done]]}, :asc},
               {:id, :asc}
             ]
    end

    test "gives a value new since that goes out as no other no place in the tab's order" do
      ops = [
        %{@reorder_phase | values: [:todo, :in_progress, :done]},
        %{@add_in_review | opts: [after: :in_progress]}
      ]

      lens = phase_lens!([:done, :todo, :in_progress], ops)

      for {query, values} <- [
            {filter(Task, phase < :in_progress), [:todo, :done]},
            {filter(Task, phase <= :todo), [:todo, :done]},
            {filter(Task, phase > :todo), [:in_progress]},
            {filter(Task, phase >= :todo), [:todo, :in_progress]}
          ] do
        assert widened_filter(query, lens) == [{:phase, :in, values}]
      end

      assert [{{:ranked, :phase, ranks}, :asc}, {:id, :asc}] =
               widened(sort(Task, phase), lens).sort

      assert ranks == [[:done], [:todo], [:in_progress]]
    end

    test "goes by the place of a value deleted since, which no row has" do
      ops = [
        %{@reorder_phase | values: [:todo, :in_progress, :paused, :in_review, :done]},
        %{op: :delete_enum_value, entity_type: Task, attribute: :phase, value: :paused}
      ]

      lens = phase_lens!([:done, :paused, :in_review, :todo, :in_progress], ops)

      assert widened_filter(filter(Task, phase <= :in_review), lens) == [
               {:phase, :in, [:in_review, :done]}
             ]

      assert [{{:ranked, :phase, ranks}, :asc}, {:id, :asc}] =
               widened(sort(Task, phase), lens).sort

      assert ranks == [[:done], [], [:in_review], [:todo], [:in_progress]]
    end

    test "goes through two migrations in a row" do
      first_ops = [
        %{@reorder_phase | attribute: :step, values: [:todo, :started, :done]},
        %{
          op: :rename_enum_value,
          entity_type: Task,
          attribute: :step,
          from: :started,
          to: :in_progress
        }
      ]

      second_ops = [
        %{op: :rename_attribute, entity_type: Task, from: :step, to: :phase},
        @add_in_review
      ]

      lens = phase_lens!([:done, :started, :todo], first_ops ++ second_ops, :step)

      assert widened_filter(filter(Task, phase == :in_review), lens) == [
               {:phase, :in, [:in_progress, :in_review]}
             ]

      assert widened_filter(filter(Task, phase <= :in_review), lens) == [
               {:phase, :in, [:in_progress, :in_review, :done]}
             ]

      assert [{{:ranked, :phase, ranks}, :asc}, {:id, :asc}] =
               widened(sort(Task, phase), lens).sort

      assert ranks == [[:done], [:in_progress, :in_review], [:todo]]
    end
  end

  describe "withhold/2" do
    @add_done %{
      op: :add_enum_value,
      entity_type: Task,
      attribute: :status,
      value: :done,
      opts: []
    }

    defp withheld(query, ops) do
      ops
      |> lens!()
      |> withhold(Stage.normalize(query))
    end

    test "returns a term whose rows the tab is never kept from as it is" do
      query =
        Task
        |> filter(title == "a")
        |> include([project, labels.tasks])
        |> sort(position)

      assert withheld(query, [@rename_done, @rename_title]) == Stage.normalize(query)
    end

    test "leaves out the rows holding nil in a field read for a member the tab requires" do
      # `notes` is optional now and `title` never nil.
      given =
        Map.new([remark: :notes, heading: :title], fn {old, name} ->
          {old,
           %{
             kind: :attribute,
             opts: [],
             required?: true,
             stand_in: {:field, name},
             type: :string
           }}
        end)

      built = lens!([@add_done])
      lens = put_in(built.types[Task].given, given)
      query = filter(Task, title == "a")

      expected = Stage.filter(query, notes: {:!=, nil}, status: {:not_in, [:done]})

      assert withhold(lens, Stage.normalize(query)) == Stage.normalize(expected)
    end

    test "leaves out the values new since beside the term's own clauses" do
      add_previous = %{@add_done | attribute: :previous_status, value: :open}

      query =
        Task
        |> filter(title == "a")
        |> sort(position)
        |> take(2)

      expected =
        Stage.filter(query, previous_status: {:not_in, [:open]}, status: {:not_in, [:done]})

      assert withheld(query, [@add_done, add_previous]) == Stage.normalize(expected)
    end

    test "keeps the values old clients get as an older one" do
      query = filter(Task, title == "a")

      assert withheld(query, [@add_done_as_open]) == Stage.normalize(query)
    end

    test "leaves them out of a count" do
      query = count(Task)
      expected = Stage.filter(query, status: {:not_in, [:done]})

      assert withheld(query, [@add_done]) == Stage.normalize(expected)
    end

    test "leaves them out of an included set at any level, an inverse one among them" do
      term = withheld(include(Project, tasks.labels.tasks), [@add_done])

      assert term.filter == []
      assert term.include.tasks.filter == [{:status, :not_in, [:done]}]

      labels = term.include.tasks.include.labels

      assert labels.filter == []
      assert labels.include.tasks.filter == [{:status, :not_in, [:done]}]
    end

    test "leaves the grants new since out of an included set" do
      ops = [%{op: :add_role, entity_type: Module12, name: :viewer, opts: []}]
      term = withheld(include(Member, grants), ops)

      assert term.filter == []
      assert term.include.grants == withheld(RoleGrant, ops)
    end

    test "gives an inverse to one row no clause" do
      ops = [
        %{op: :add_enum_value, entity_type: Subtask, attribute: :size, value: :big, opts: []}
      ]

      assert withheld(include(Task, subtask), ops).include.subtask.filter == []
      assert withheld(Subtask, ops).filter == [{:size, :not_in, [:big]}]
    end

    test "gives a to-one include no clause, and still the sets under it" do
      term = withheld(include(Subtask, task.project.tasks), [@add_done])

      assert term.include.task.filter == []

      assert term.include.task.include.project.include.tasks.filter == [
               {:status, :not_in, [:done]}
             ]
    end

    test "leaves a derived field's rows and a derived value as they are" do
      query = include(Project, done_tasks.labels.tasks)

      assert withheld(query, [@add_done]) == Stage.normalize(query)
      assert withheld(include(Task, heading), [@add_done]).include == %{heading: nil}
    end

    test "leaves out the grants of an entity type and of a role new since" do
      ops = [
        %{op: :create_entity_type, entity_type: Module39},
        %{op: :add_role, entity_type: Module12, name: :viewer, opts: []},
        %{op: :create_role, role: GlobalRole, opts: []}
      ]

      expected =
        Stage.filter(RoleGrant,
          entity_type: {:not_in, [Module39]},
          or: [[entity_type: {:!=, nil}], [role: {:not_in, [GlobalRole]}]],
          or: [[entity_type: {:!=, Module12}], [role: {:not_in, [:viewer]}]]
        )

      assert withheld(RoleGrant, ops) == Stage.normalize(expected)
    end
  end
end
