defmodule Hologram.Sync.Lens.OldTermTest do
  use Hologram.Test.BasicCase, async: true
  use Hologram.DB

  import Hologram.Sync.Lens.OldTerm

  alias Hologram.Auth.RoleGrant
  alias Hologram.Entity.Model
  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Sync.Carry
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Lens.OldTermTest.Label
  alias Hologram.Sync.Lens.OldTermTest.Project
  alias Hologram.Sync.Lens.OldTermTest.Subtask
  alias Hologram.Sync.Lens.OldTermTest.Task
  alias Hologram.Test.Fixtures.Entity.Module39
  alias Hologram.Test.Fixtures.Role.Module1, as: GlobalRole

  defmodule Label do
    use Hologram.Entity

    attribute :text, :string

    relationship :tasks, [Task], inverse: labels

    allow :read
  end

  defmodule Project do
    use Hologram.Entity

    attribute :budget, :integer, server_only: true
    attribute :title, :string

    relationship :tasks, [Task], inverse: project

    derived :caption, :string, fn title -> title <> "!" end
    derived :done_tasks, [Task], fn tasks -> filter(tasks, status == :done) end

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

    attribute :due_on, :date, optional: true
    attribute :estimate, :float, optional: true
    attribute :position, :integer
    attribute :priority, :enum, values: [:low, :medium, :high, :urgent], optional: true
    attribute :remind_at, :time, optional: true
    attribute :starred, :boolean
    attribute :status, :enum, values: [:done, :open], optional: true
    attribute :title, :string

    relationship :labels, [Label]
    relationship :project, Project
    relationship :subtask, Subtask, inverse: task

    derived :heading, :string, fn title -> title <> "!" end
    derived :open?, :boolean, fn status -> status == :open end
    derived :stage, :enum, [values: [:done, :open]], fn status -> status end

    allow :read
  end

  # The tab has `:urgent` as `:high`.
  @add_urgent %{
    op: :add_enum_value,
    entity: Task,
    attribute: :priority,
    value: :urgent,
    opts: [old_clients_get: :high]
  }

  # What the tab calls things the tests rename. Only names are read, so the modules need not exist.
  @board MyApp.Board
  @card MyApp.Card

  @by_id [id: :asc]

  @project_id "02wLIRxqmq3AUo6vl2OW37"

  @renames [
    %{op: :rename_entity, from: @board, to: Project},
    %{op: :rename_entity, from: @card, to: Task},
    %{op: :rename_attribute, entity: Label, from: :name, to: :text},
    %{op: :rename_attribute, entity: Project, from: :name, to: :title},
    %{op: :rename_attribute, entity: Task, from: :name, to: :title},
    %{op: :rename_attribute, entity: Task, from: :rank, to: :position},
    %{op: :rename_attribute, entity: Task, from: :state, to: :status},
    %{op: :rename_enum_value, entity: Task, attribute: :status, from: :closed, to: :done},
    %{op: :rename_relationship, entity: Task, from: :board, to: :project},
    %{op: :rename_relationship, entity: Task, from: :tags, to: :labels}
  ]

  # Members only the tab has. Nothing here computes a value, so any stand-in does.
  @given_members %{
    Project => %{
      code: %{kind: :attribute, opts: [], required?: true, stand_in: {:value, "x"}, type: :string}
    },
    Task => %{
      category: %{
        kind: :attribute,
        opts: [values: [:bug, :chore]],
        required?: true,
        stand_in: {:value, :bug},
        type: :enum
      },
      done: %{
        kind: :attribute,
        opts: [],
        required?: true,
        stand_in: {:value, false},
        type: :boolean
      },
      kind: %{
        kind: :attribute,
        opts: [values: [:bug, :chore]],
        required?: true,
        stand_in: {:value, :bug},
        type: :enum
      },
      level: %{
        kind: :attribute,
        opts: [values: [:chore, :bug]],
        required?: true,
        stand_in: {:value, :bug},
        type: :enum
      },
      notes: %{
        kind: :attribute,
        opts: [optional: true],
        required?: false,
        stand_in: {:value, nil},
        type: :string
      },
      parent: %{
        kind: :relationship,
        opts: [],
        required?: true,
        stand_in: {:value, nil},
        type: @board
      },
      points: %{
        kind: :attribute,
        opts: [],
        required?: true,
        stand_in: {:value, 0},
        type: :integer
      },
      score: %{
        kind: :attribute,
        opts: [],
        required?: true,
        stand_in: {:value, 0.0},
        type: :float
      },
      watchers: %{
        kind: :relationship,
        opts: [],
        required?: false,
        stand_in: {:value, []},
        type: [Label]
      }
    }
  }

  defp answer(term, lens), do: read(lens, Carry.spell_query(term))

  defp card_term(clauses), do: %Query{entity: @card, filter: clauses, sort: @by_id}

  # The current clause for the given one on the tab's tasks, or `:error`.
  defp current_clause(clause, lens) do
    term = %Query{entity: Task, filter: [clause], sort: @by_id}

    with {:ok, ^term} <- answer(term, lens),
         {:ok, %Query{entity: Task, filter: [current_clause], sort: @by_id}} <-
           to_current(lens, term),
         do: current_clause
  end

  defp given_lens do
    lens = lens!(@renames)

    types =
      Enum.reduce(@given_members, lens.types, fn {type, given}, types ->
        put_in(types[type].given, given)
      end)

    Lens.resolve(%{lens | types: types}, [Label, Project, Subtask, Task])
  end

  defp lens!(ops, model \\ Model.empty()) do
    {:ok, lens} = Lens.build(model, ops)

    Lens.resolve(lens, [Label, Module39, Project, RoleGrant, Subtask, Task])
  end

  defp prioritized_model(values) do
    definitions = %{
      attributes: [{:priority, :enum, [optional: true, values: values]}],
      relationships: [],
      roles: [],
      uniques: []
    }

    %{Model.empty() | entities: %{Task => definitions}}
  end

  # Whether a query with the given clause on the tab's cards is read back as it is.
  defp reads_clause?(clause, lens) do
    term = card_term([clause])

    answer(term, lens) == {:ok, term}
  end

  # The lens of a tab with the order urgent, high, medium and low.
  defp reordered_lens(ops \\ []) do
    reorder = %{
      op: :reorder_enum_values,
      entity: Task,
      attribute: :priority,
      values: [:low, :medium, :high, :urgent]
    }

    lens!([reorder | ops], prioritized_model([:urgent, :high, :medium, :low]))
  end

  defp refuses_clause?(clause, lens) do
    [clause]
    |> card_term()
    |> answer(lens) == :error
  end

  # The order of the values in a list says nothing.
  defp sorted_operand({name, operator, operand}) when is_list(operand),
    do: {name, operator, Enum.sort(operand)}

  defp sorted_operand(clause), do: clause

  describe "read/2 - values" do
    test "reads a value of every type" do
      lens = lens!(@renames)

      for clause <- [
            {:board_id, :==, @project_id},
            {:created_at, :<, ~U[2026-01-02 03:04:05.123456Z]},
            {:due_on, :>=, ~D[2026-01-02]},
            {:estimate, :>, 1.5},
            {:estimate, :<, 1.0e300},
            {:id, :!=, @project_id},
            {:name, :==, "a"},
            {:rank, :==, -3},
            {:rank, :==, 9_223_372_036_854_775_807},
            {:rank, :==, -9_223_372_036_854_775_808},
            {:remind_at, :<=, ~T[03:04:05.000000]},
            {:starred, :==, true},
            {:starred, :!=, false},
            {:state, :==, :closed},
            {:state, :==, nil}
          ] do
        assert reads_clause?(clause, lens), inspect(clause)
      end
    end

    test "reads a string with any characters" do
      lens = lens!(@renames)

      for text <- ["", ~S(say "hi"), ~S(a\b), ~S(\"), "a\nb\tc", "zażółć 🎉", ~S(],"}), "null"] do
        assert reads_clause?({:name, :==, text}, lens), inspect(text)
      end
    end

    test "reads a whole float as the integer it's spelled as" do
      term = card_term([{:estimate, :==, 3.0}])

      assert {:ok, %Query{filter: [{:estimate, :==, 3}]}} = answer(term, lens!(@renames))
    end

    test "reads a string spelling another type's value as a string" do
      lens = lens!(@renames)

      for text <- ["true", "closed", "2026-01-02"] do
        assert reads_clause?({:name, :==, text}, lens)
      end
    end

    test "reads a list of values, with nil" do
      lens = lens!(@renames)

      assert reads_clause?({:state, :in, [nil, :closed, :open]}, lens)
      assert reads_clause?({:due_on, :not_in, [~D[2026-01-02]]}, lens)
    end

    test "leaves a value an enum no longer has a string" do
      lens = lens!(@renames)

      assert reads_clause?({:state, :==, "archived"}, lens)

      # What the tab calls closed.
      assert reads_clause?({:state, :==, "done"}, lens)
    end

    test "reads a derived enum's value by the declared ones" do
      assert reads_clause?({:stage, :==, :done}, lens!(@renames))
    end

    test "reads a grant's entity type and role by the tab's names" do
      lens =
        lens!([
          %{op: :rename_entity, from: @card, to: Module39},
          %{op: :rename_role, from: MyApp.Roles.Admin, to: GlobalRole}
        ])

      for clause <- [
            {:entity_type, :==, @card},
            {:role, :==, MyApp.Roles.Admin},
            {:role, :==, :owner},
            {:role, :==, "unknown"}
          ] do
        term = %Query{entity: RoleGrant, filter: [clause], sort: @by_id}

        assert answer(term, lens) == {:ok, term}
      end
    end
  end

  describe "read/2 - terms" do
    test "reads every operator" do
      lens = lens!(@renames)

      for operator <-
            [:!=, :<, :<=, :==, :>, :>=, :contains, :contains_exact] ++
              [:starts_with, :starts_with_exact] do
        assert reads_clause?({:name, operator, "a"}, lens)
      end
    end

    test "reads a path and an attribute compared with" do
      lens = lens!(@renames)

      assert reads_clause?({[:board, :name], :==, "a"}, lens)
      assert reads_clause?({:name, :==, {:attribute, [:board, :name]}}, lens)
      assert reads_clause?({:open?, :==, {:attribute, :starred}}, lens)
    end

    test "reads a disjunction" do
      clause = {:or, [[{:name, :==, "a"}], [{:rank, :>, 1}, {:state, :==, :closed}]]}

      assert reads_clause?(clause, lens!(@renames))
    end

    test "reads a quantifier over every kind of a set" do
      lens = lens!(@renames)

      for quantifier <- [:all, :any, :none] do
        assert reads_clause?({quantifier, {[:tags], [{:name, :==, "x"}]}}, lens)
      end

      assert reads_clause?({:any, {[:tags], []}}, lens)
      assert reads_clause?({:any, {[:board, :tasks], [{:rank, :==, 1}]}}, lens)
      assert reads_clause?({:any, {[:board, :done_tasks], [{:rank, :==, 1}]}}, lens)
    end

    test "reads names of rows above, each by its own type" do
      term = %Query{
        entity: @board,
        filter: [
          {:any,
           {[:tasks],
            [
              {:any,
               {[:tags],
                [
                  {:name, :!=, {:attribute, {:outer, 2, :name}}},
                  {:name, :==, {:attribute, {:outer, 1, [:board, :name]}}},
                  {{:outer, 1, :state}, :==, :closed}
                ]}},
              {:none, {{:outer, 1, [:tasks]}, [{:rank, :==, {:attribute, {:outer, 1, :rank}}}]}}
            ]}}
        ],
        sort: @by_id
      }

      assert answer(term, lens!(@renames)) == {:ok, term}
    end

    test "reads includes of every kind" do
      card = %Query{entity: @card}

      term = %Query{
        entity: @card,
        include: %{
          board: %Query{
            entity: @board,
            include: %{done_tasks: %{card | include: %{open?: nil}}}
          },
          heading: nil,
          subtask: %Query{entity: Subtask, include: %{task: card}},
          tags: %Query{entity: Label, sort: [name: :desc, id: :asc], take: 2}
        },
        sort: @by_id
      }

      assert answer(term, lens!(@renames)) == {:ok, term}
    end

    test "reads the order, the window and the cardinality" do
      lens = lens!(@renames)
      term = %Query{entity: @card, sort: [rank: :desc, state: :asc, id: :asc], skip: 20, take: 10}

      assert answer(term, lens) == {:ok, term}
      assert answer(%{term | cardinality: :one}, lens) == {:ok, %{term | cardinality: :one}}

      count = %{term | cardinality: :count, sort: []}
      assert answer(count, lens) == {:ok, count}
    end

    test "reads a term with the clauses in the order of their spelling" do
      term = card_term([{:rank, :>, 1}, {:name, :==, "a"}])

      assert {:ok, %Query{filter: [{:name, :==, "a"}, {:rank, :>, 1}]}} =
               answer(term, lens!(@renames))
    end

    test "reads the term of a query under a lens changing nothing it names" do
      term =
        Task
        |> filter(title == "a" and (position > 1 or project.title == "b"))
        |> include([labels, project])
        |> sort(position)
        |> Stage.normalize()

      assert {:ok, read_term} = answer(term, lens!([]))
      assert Stage.normalize(read_term) == term
    end
  end

  describe "read/2 - refused keys" do
    test "refuses an entity type the tab doesn't have" do
      lens = lens!([%{op: :create_entity, entity: Label} | @renames])

      for entity_type <- [Label, MyApp.Unknown, Project, Task, String] do
        assert answer(%Query{entity: entity_type, sort: @by_id}, lens) == :error
      end
    end

    test "refuses a name the tab doesn't have wherever the term has it" do
      lens = lens!(@renames)

      # The current names of what the tab has under others, and the mark of a name it has none for.
      for name <- [:title, :unknown, :project_id, :labels, :"$new"] do
        assert refuses_clause?({name, :==, "a"}, lens)
        assert refuses_clause?({:name, :==, {:attribute, name}}, lens)
        assert refuses_clause?({[:board, name], :==, "a"}, lens)
        assert answer(%{card_term([]) | sort: [{name, :asc}, {:id, :asc}]}, lens) == :error
      end

      for name <- [:labels, :project, :unknown] do
        assert refuses_clause?({[name, :name], :==, "a"}, lens)
        assert refuses_clause?({:any, {[name], []}}, lens)
        assert answer(%{card_term([]) | include: %{name => nil}}, lens) == :error

        include = %{name => %Query{entity: Label, sort: @by_id}}
        assert answer(%{card_term([]) | include: include}, lens) == :error
      end
    end

    test "refuses a member new since" do
      ops = [
        %{op: :add_attribute, entity: Task, name: :position, type: :integer, opts: []},
        %{op: :add_relationship, entity: Task, name: :project, type: Project, opts: []}
      ]

      lens = lens!(ops)

      for {entity_type, clause} <- [
            {Project, {:any, {[:tasks], []}}},
            {Task, {:position, :==, 1}},
            {Task, {:project_id, :==, @project_id}},
            {Task, {[:project, :title], :==, "a"}}
          ] do
        term = %Query{entity: entity_type, filter: [clause], sort: @by_id}

        assert answer(term, lens) == :error
        assert answer(term, lens!([])) == {:ok, term}
      end
    end

    test "refuses a derived field or an inverse under a name the tab has for something else" do
      ops = [
        %{op: :rename_attribute, entity: Task, from: :heading, to: :title},
        %{op: :rename_relationship, entity: Task, from: :subtask, to: :project}
      ]

      lens = lens!(ops)

      # The tab's heading is an attribute, which rows are sorted by, unlike the derived string.
      term = %Query{entity: Task, sort: [heading: :asc, id: :asc]}
      assert answer(term, lens) == {:ok, term}

      include = %{term | include: %{heading: nil}}
      assert answer(include, lens) == :error

      subtask = %{term | include: %{subtask: %Query{entity: Subtask}}}
      assert answer(subtask, lens) == :error
    end

    test "refuses an attribute that is server-only now or was for the tab" do
      lens = lens!([])

      assert answer(%Query{entity: Project, filter: [{:budget, :>, 1}], sort: @by_id}, lens) ==
               :error

      assert answer(%Query{entity: Project, sort: [budget: :asc, id: :asc]}, lens) == :error

      opened = %{
        op: :modify_attribute,
        entity: Task,
        name: :position,
        line: 1,
        changes: [server_only: false]
      }

      task = %{
        attributes: [{:position, :integer, [server_only: true]}],
        relationships: [],
        roles: [],
        uniques: []
      }

      old_model = put_in(Model.empty().entities[Task], task)
      {:ok, opened_lens} = Lens.build(old_model, [opened])
      term = %Query{entity: Task, filter: [{:position, :>, 1}], sort: @by_id}

      assert answer(term, Lens.resolve(opened_lens, [Project, Task])) == :error
      assert answer(term, lens) == {:ok, term}
    end

    test "refuses an unknown operator, quantifier, direction or cardinality" do
      lens = lens!(@renames)

      key =
        [{:any, {[:tags], [{:name, :==, "x"}]}}]
        |> card_term()
        |> Carry.spell_query()

      assert {:ok, _term} = read(lens, key)

      for {known, unknown} <- [
            {~s("=="), ~s("=~")},
            {~s("=="), ~s("any")},
            {~s("any"), ~s("some")},
            {~s("asc"), ~s("up")},
            {~s("set"), ~s("all")}
          ] do
        unknown_key = String.replace(key, known, unknown)

        assert read(lens, unknown_key) == :error
      end
    end

    test "refuses a shape the spelling marks as unknown" do
      lens = lens!(@renames)

      key =
        [{:rank, :==, 1}]
        |> card_term()
        |> Carry.spell_query()

      for mark <- ["?", "!"] do
        marked_key = String.replace(key, ",1]", "," <> mark <> "1]")

        assert read(lens, mark <> key) == :error
        assert read(lens, marked_key) == :error
      end

      assert answer(%{card_term([]) | trust: true}, lens) == :error
    end

    test "refuses a key cut off anywhere or with anything after it" do
      lens = lens!(@renames)

      key =
        [{:estimate, :==, 1.5}, {:name, :==, ~S(a\"b)}, {:rank, :in, [1, 2]}]
        |> card_term()
        |> Carry.spell_query()

      assert {:ok, _term} = read(lens, key)

      for length <- 0..(byte_size(key) - 1) do
        assert read(lens, binary_part(key, 0, length)) == :error
      end

      for trailing <- [" ", "}", key], do: assert(read(lens, key <> trailing) == :error)
    end

    test "refuses another spelling of a term" do
      lens = lens!(@renames)

      key =
        [{:name, :==, "a"}, {:rank, :==, 1}]
        |> card_term()
        |> Carry.spell_query()

      for {spelled, other} <- [
            {~s(["name","==","a"],["rank","==",1]), ~s(["rank","==",1],["name","==","a"])},
            {~s(,1]), ~s(, 1])},
            {~s(,1]), ~s(,1,])},
            {~s(,1]), ~s(,01])},
            {~s(,1]), ~s(,+1])},
            {~s(,1]), ~s(,1.0])},
            {~s(,1]), ~s(,float:3ff0000000000000])},
            {~s(,1]), ~s(,float:7ff0000000000000])},
            {~s(,1]), ~s(,float:3FF8000000000000])},
            {~s(,1]), ~s(,100000000000000000000000000000])},
            {~s("a"), ~s("\\a")},
            {~s("skip":null), ~s("skip":null,"skip":null)},
            {~s("skip":null), ~s("skip":null,"source":null)}
          ] do
        other_key = String.replace(key, spelled, other)

        assert other_key != key
        assert read(lens, other_key) == :error, other
      end
    end

    test "refuses a value its type can't be read from" do
      lens = lens!(@renames)

      for clause <- [
            {:due_on, :==, "2026-02-31"},
            {:created_at, :<, "2026-01-02"},
            {:created_at, :<, "-9999-01-01T00:00:00+14:00"},
            {:created_at, :<, "9999-12-31T23:59:59-14:00"},
            {:remind_at, :<, "noon"},
            {:starred, :==, "yes"},
            {:starred, :==, 1},
            {:rank, :==, [1]},
            {:rank, :in, 1},
            {:rank, :in, []},
            {:rank, :in, [[1]]},
            {:rank, :in, {:attribute, :rank}}
          ] do
        assert refuses_clause?(clause, lens), inspect(clause)
      end
    end

    test "refuses a term of another shape than a query's" do
      lens = lens!(@renames)
      board = %Query{entity: @board}
      tags = %Query{entity: Label, sort: @by_id}

      for clause <- [
            {:or, []},
            {:or, [[{:rank, :==, 1}]]},
            {:or, [[], [{:rank, :==, 1}]]},
            {:all, {[:tags], []}},
            {:any, {[], []}},
            {:any, {[:board], []}},
            {:any, {{:outer, 1, [:tags]}, []}},
            {:any, {[:tags], [{{:outer, 0, :name}, :==, "a"}]}},
            {:any, {[:tags], [{{:outer, 2, :name}, :==, "a"}]}},
            {:any, {[:tags], [{{:outer, -1, :name}, :==, "a"}]}},
            {[:name], :==, "a"},
            {[:tags, :name], :==, "a"},
            {[:subtask, :size], :==, "big"}
          ] do
        assert refuses_clause?(clause, lens), inspect(clause)
      end

      for term <- [
            %{card_term([]) | skip: -1},
            %{card_term([]) | take: "1"},
            %{card_term([]) | cardinality: :count},
            %{card_term([]) | sort: []},
            %{card_term([]) | sort: [rank: :asc]},
            %{card_term([]) | sort: [board_id: :asc, id: :asc]},
            %{card_term([]) | sort: [heading: :asc, id: :asc]},
            %{card_term([]) | sort: [{[:board, :name], :asc}, {:id, :asc}]},
            %{card_term([]) | include: %{board: nil}},
            %{card_term([]) | include: %{board: tags}},
            %{card_term([]) | include: %{board: %{board | take: 1}}},
            %{card_term([]) | include: %{board: %{board | filter: [{:name, :==, "a"}]}}},
            %{card_term([]) | include: %{heading: board}},
            %{card_term([]) | include: %{tags: %{tags | cardinality: :one}}},
            %{card_term([]) | include: %{tags: %{tags | sort: []}}}
          ] do
        assert answer(term, lens) == :error, inspect(term)
      end
    end

    test "refuses a term nested deeper than any app's" do
      lens = lens!(@renames)

      nested = fn levels ->
        Enum.reduce(1..levels//1, {:rank, :==, 1}, fn _level, clause ->
          {:or, [[{:rank, :==, 0}], [clause]]}
        end)
      end

      assert reads_clause?(nested.(30), lens)
      assert refuses_clause?(nested.(40), lens)
    end

    test "refuses any other text" do
      lens = lens!(@renames)

      for text <- ["", "null", "1", "[]", "{}", ~s("a"), "{", "[", <<255>>, "float:"] do
        assert read(lens, text) == :error
      end
    end

    test "makes no atom of an unknown name" do
      lens = lens!(@renames)

      key =
        [{:state, :==, :closed}]
        |> card_term()
        |> Carry.spell_query()

      for {known, index} <- Enum.with_index(["MyApp.Card", "state", "==", "closed", "asc"]) do
        # Built here, so that no atom of this file spells it.
        unknown = Enum.join(["unknown", "old", "term", "name", index], "_")

        unknown_key = String.replace(key, known, unknown)

        # Only the value is left a string, and the rest is refused.
        assert match?({:ok, _term}, read(lens, unknown_key)) == (known == "closed")

        for text <- [unknown, "Elixir." <> unknown] do
          assert_raise ArgumentError, fn -> String.to_existing_atom(text) end
        end
      end
    end
  end

  describe "read/2 - members given to the tab" do
    test "reads one in every place a term names it" do
      lens = given_lens()

      for clause <- [
            {:category, :==, :bug},
            {:category, :<, :chore},
            {:category, :in, [nil, :bug]},
            {:done, :!=, true},
            {:notes, :==, nil},
            {:notes, :contains, "a"},
            {:parent_id, :==, @project_id},
            {:points, :>, 3},
            {:score, :>, 1.5},
            {:score, :>, 1},
            {:any, {[:watchers], [{:name, :==, "x"}]}},
            {[:board, :code], :==, "a"},
            {[:parent, :caption], :==, "a"},
            {[:parent, :code], :==, "a"},
            {[:parent, :name], :starts_with, "a"}
          ] do
        assert reads_clause?(clause, lens), inspect(clause)
      end

      term = %Query{
        entity: @card,
        include: %{
          parent: %Query{entity: @board},
          watchers: %Query{entity: Label, sort: @by_id}
        },
        sort: [category: :desc, id: :asc]
      }

      assert answer(term, lens) == {:ok, term}
    end

    test "reads one compared with a field of its type or a wider one" do
      lens = given_lens()

      for clause <- [
            {:category, :==, {:attribute, :kind}},
            {:name, :==, {:attribute, :notes}},
            {:notes, :contains, {:attribute, :name}},
            {:parent_id, :==, {:attribute, :board_id}},
            {:points, :<, {:attribute, :rank}},
            {:rank, :<, {:attribute, :score}},
            {:state, :==, {:attribute, :category}}
          ] do
        assert reads_clause?(clause, lens), inspect(clause)
      end
    end

    test "refuses an operator its type isn't compared with" do
      lens = given_lens()

      for clause <- [
            {:category, :contains, "bug"},
            {:done, :<, true},
            {:parent_id, :<, @project_id},
            {:points, :starts_with, "1"},
            {[:parent, :caption], :contains, "a"},
            {[:parent, :id], :>, @project_id},
            {:done, :<, {:attribute, :starred}},
            {:notes, :<, {:attribute, :heading}},
            {:notes, :in, {:attribute, :name}}
          ] do
        assert refuses_clause?(clause, lens), inspect(clause)
      end
    end

    test "refuses a value its type doesn't have" do
      lens = given_lens()

      for clause <- [
            {:category, :==, "unknown"},
            {:category, :in, [:bug, "unknown"]},
            {:category, :<, nil},
            {:notes, :<, nil},
            {:done, :==, "a"},
            {:notes, :==, 1},
            {:notes, :==, <<0>>},
            {:notes, :contains, nil},
            {:parent_id, :==, "short"},
            {:points, :==, 1.5},
            {:points, :==, 9_223_372_036_854_775_808},
            {:points, :==, "1"},
            {:score, :==, 9_223_372_036_854_775_808},
            {[:parent, :name], :==, 1}
          ] do
        assert refuses_clause?(clause, lens), inspect(clause)
      end
    end

    test "refuses one compared with a field it doesn't compare with" do
      lens = given_lens()

      for clause <- [
            {:category, :==, {:attribute, :category}},
            {:category, :==, {:attribute, :level}},
            {:name, :==, {:attribute, :points}},
            {:notes, :==, {:attribute, :category}},
            {:points, :==, {:attribute, :done}}
          ] do
        assert refuses_clause?(clause, lens), inspect(clause)
      end
    end

    test "refuses a to-many compared, a to-one ranged over and a reference sorted by" do
      lens = given_lens()

      assert refuses_clause?({:watchers, :==, nil}, lens)
      assert refuses_clause?({:parent, :==, nil}, lens)
      assert refuses_clause?({:any, {[:parent], []}}, lens)
      assert refuses_clause?({[:watchers, :name], :==, "a"}, lens)
      assert answer(%{card_term([]) | sort: [parent_id: :asc, id: :asc]}, lens) == :error
    end
  end

  describe "to_current/2" do
    test "puts every name in the current ones" do
      lens = lens!(@renames)

      old_term = %Query{
        entity: @card,
        filter: [
          {:name, :==, "a"},
          {:board_id, :==, @project_id},
          {:state, :==, :closed},
          {:state, :in, [nil, :closed]},
          {:rank, :<, {:attribute, :estimate}},
          {[:board, :name], :contains, "b"},
          {:or, [[{:name, :==, "c"}], [{:rank, :>, 3}]]},
          {:any,
           {[:tags],
            [{:name, :==, "d"}, {:name, :!=, {:attribute, {:outer, 1, [:board, :name]}}}]}}
        ],
        include: %{
          board: %Query{entity: @board, include: %{caption: nil}},
          tags: %Query{entity: Label, sort: [name: :desc, id: :asc], take: 5}
        },
        skip: 2,
        sort: [state: :asc, name: :desc, id: :asc],
        take: 10
      }

      current_term =
        Stage.normalize(%Query{
          entity: Task,
          filter: [
            {:title, :==, "a"},
            {:project_id, :==, @project_id},
            {:status, :==, :done},
            {:status, :in, [nil, :done]},
            {:position, :<, {:attribute, :estimate}},
            {[:project, :title], :contains, "b"},
            {:or, [[{:title, :==, "c"}], [{:position, :>, 3}]]},
            {:any,
             {[:labels],
              [{:text, :==, "d"}, {:text, :!=, {:attribute, {:outer, 1, [:project, :title]}}}]}}
          ],
          include: %{
            labels: %Query{entity: Label, sort: [text: :desc, id: :asc], take: 5},
            project: %Query{entity: Project, include: %{caption: nil}}
          },
          skip: 2,
          sort: [status: :asc, title: :desc, id: :asc],
          take: 10
        })

      assert to_current(lens, old_term) == {:ok, current_term}
    end

    test "gives the term itself when nothing it names has changed" do
      for query <- [
            filter(Task, status == :open and starred == true),
            filter(Task, status in [:open, :done] and priority > :low),
            filter(Project, any(task <- tasks, task.stage == :open and task.title != title)),
            Task
            |> filter(any(label <- labels, any(task <- label.tasks, task.title == title)))
            |> include(project)
            |> sort(priority)
            |> take(3),
            count(RoleGrant)
          ] do
        term = Stage.normalize(query)

        assert to_current(lens!([]), term) == {:ok, term}
      end
    end

    test "puts a grant's type and role in the current names" do
      lens =
        lens!([
          %{op: :rename_entity, from: @card, to: Module39},
          %{op: :rename_role, from: MyApp.Roles.Admin, to: GlobalRole}
        ])

      old_term = %Query{
        entity: RoleGrant,
        filter: [{:entity_type, :==, @card}, {:role, :in, [nil, MyApp.Roles.Admin]}],
        sort: @by_id
      }

      assert {:ok, current_term} = to_current(lens, old_term)

      assert Enum.sort(current_term.filter) ==
               Enum.sort([{:entity_type, :==, Module39}, {:role, :in, [nil, GlobalRole]}])
    end

    test "matches no grant by a name the model no longer has" do
      old_term = %Query{entity: RoleGrant, filter: [{:role, :==, "gone"}], sort: @by_id}

      assert {:ok, %Query{filter: [{:role, :in, []}]}} = to_current(lens!([]), old_term)
    end
  end

  describe "to_current/2 - enum values" do
    test "takes a value for every one that goes out as it" do
      lens = lens!([@add_urgent])

      for {clause, current_clause} <- [
            {{:priority, :==, :high}, {:priority, :in, [:high, :urgent]}},
            {{:priority, :!=, :high}, {:priority, :not_in, [:high, :urgent]}},
            {{:priority, :==, :low}, {:priority, :in, [:low]}},
            {{:priority, :in, [:high, :low]}, {:priority, :in, [:high, :low, :urgent]}},
            {{:priority, :in, [nil, :high]}, {:priority, :in, [nil, :high, :urgent]}},
            {{:priority, :not_in, [nil, :low]}, {:priority, :not_in, [nil, :low]}},
            {{:priority, :==, nil}, {:priority, :==, nil}},
            {{:priority, :!=, nil}, {:priority, :!=, nil}},
            {{:priority, :<, :high}, {:priority, :in, [:low, :medium]}},
            {{:priority, :<=, :high}, {:priority, :in, [:high, :low, :medium, :urgent]}},
            {{:priority, :>, :medium}, {:priority, :in, [:high, :urgent]}},
            {{:priority, :>=, :medium}, {:priority, :in, [:high, :medium, :urgent]}},
            {{:priority, :>, :high}, {:priority, :in, []}}
          ] do
        assert sorted_operand(current_clause(clause, lens)) == sorted_operand(current_clause)
      end
    end

    test "compares values put in another order by the tab's" do
      lens = reordered_lens()

      for {clause, current_clause} <- [
            {{:priority, :==, :high}, {:priority, :==, :high}},
            {{:priority, :!=, :high}, {:priority, :!=, :high}},
            {{:priority, :not_in, [:high, :low]}, {:priority, :not_in, [:high, :low]}},
            {{:priority, :==, nil}, {:priority, :==, nil}},
            {{:priority, :<, :medium}, {:priority, :in, [:high, :urgent]}},
            {{:priority, :<=, :medium}, {:priority, :in, [:high, :medium, :urgent]}},
            {{:priority, :>, :medium}, {:priority, :in, [:low]}},
            {{:priority, :>=, :medium}, {:priority, :in, [:low, :medium]}}
          ] do
        assert sorted_operand(current_clause(clause, lens)) == sorted_operand(current_clause)
      end
    end

    test "takes a value repeated in a list once" do
      lens = lens!([])

      grants = %Query{
        entity: RoleGrant,
        filter: [{:role, :in, [:owner, :owner, nil, nil]}],
        sort: @by_id
      }

      assert {:ok, %Query{filter: [grant_clause]}} = to_current(lens, grants)
      assert sorted_operand(grant_clause) == {:role, :in, [nil, :owner]}

      clause = current_clause({:priority, :in, [:low, :low, nil, nil]}, lens)

      assert sorted_operand(clause) == {:priority, :in, [:low, nil]}
    end

    test "rewrites a clause at any depth" do
      lens = lens!([@add_urgent])
      old = {:priority, :==, :high}
      current = {:priority, :in, [:high, :urgent]}

      assert current_clause({:or, [[old], [{:title, :==, "a"}]]}, lens) ==
               {:or, [[current], [{:title, :==, "a"}]]}

      assert current_clause({:any, {[:labels, :tasks], [old]}}, lens) ==
               {:any, {[:labels, :tasks], [current]}}

      assert current_clause(
               {:none, {[:labels], [{{:outer, 1, :priority}, :==, :high}]}},
               lens
             ) == {:none, {[:labels], [{{:outer, 1, :priority}, :in, [:high, :urgent]}]}}

      old_term = %Query{entity: Subtask, filter: [{[:task, :priority], :==, :high}], sort: @by_id}

      assert to_current(lens, old_term) ==
               {:ok, %{old_term | filter: [{[:task, :priority], :in, [:high, :urgent]}]}}
    end

    test "sorts by the tab's order" do
      shared = lens!([@add_urgent])
      sort = [priority: :desc, title: :asc, id: :asc]
      term = %Query{entity: Task, sort: sort}

      assert {:ok, %Query{sort: shared_sort}} = to_current(shared, term)

      assert shared_sort == [
               {{:ranked, :priority, [[:low], [:medium], [:high, :urgent]]}, :desc},
               {:title, :asc},
               {:id, :asc}
             ]

      ranked = {:ranked, :priority, [[:urgent], [:high], [:medium], [:low]]}

      assert {:ok, %Query{sort: [{^ranked, :desc}, {:title, :asc}, {:id, :asc}]}} =
               to_current(reordered_lens(), term)

      including = %Query{
        entity: Label,
        include: %{tasks: term},
        sort: @by_id
      }

      assert {:ok, %Query{include: %{tasks: %Query{sort: [{^ranked, :desc} | _others]}}}} =
               to_current(reordered_lens(), including)
    end

    test "matches no row by a value deleted since" do
      delete = %{op: :delete_enum_value, entity: Task, attribute: :priority, value: :none}

      for lens <- [lens!([delete]), lens!([delete, @add_urgent])] do
        assert current_clause({:priority, :==, "none"}, lens) == {:priority, :in, []}
        assert current_clause({:priority, :!=, "none"}, lens) == {:priority, :not_in, []}
        assert current_clause({:priority, :in, [nil, "none"]}, lens) == {:priority, :in, [nil]}

        assert current_clause({:priority, :not_in, [:low, "none"]}, lens) ==
                 {:priority, :not_in, [:low]}

        assert current_clause({:priority, :<, "none"}, lens) == :error
      end
    end

    test "orders by a value deleted since when the values were put in another order too" do
      model = prioritized_model([:urgent, :high, :none, :medium, :low])

      ops = [
        %{
          op: :reorder_enum_values,
          entity: Task,
          attribute: :priority,
          values: [:none, :low, :medium, :high, :urgent]
        },
        %{op: :delete_enum_value, entity: Task, attribute: :priority, value: :none}
      ]

      lens = lens!(ops, model)

      assert sorted_operand(current_clause({:priority, :<, "none"}, lens)) ==
               {:priority, :in, [:high, :urgent]}

      assert current_clause({:priority, :<, "unknown"}, lens) == :error

      assert {:ok, %Query{sort: [{{:ranked, :priority, ranks}, :asc}, {:id, :asc}]}} =
               to_current(lens, %Query{entity: Task, sort: [priority: :asc, id: :asc]})

      assert ranks == [[:urgent], [:high], [], [:medium], [:low]]
    end

    test "goes through two migrations in a row" do
      first = [
        %{
          op: :reorder_enum_values,
          entity: Task,
          attribute: :level,
          values: [:low, :medium, :top]
        },
        %{op: :rename_enum_value, entity: Task, attribute: :level, from: :top, to: :high}
      ]

      second = [
        %{op: :rename_attribute, entity: Task, from: :level, to: :priority},
        @add_urgent
      ]

      definitions = %{
        attributes: [{:level, :enum, [optional: true, values: [:top, :medium, :low]]}],
        relationships: [],
        roles: [],
        uniques: []
      }

      lens = lens!(first ++ second, %{Model.empty() | entities: %{Task => definitions}})

      assert sorted_operand(current_clause({:level, :<=, :medium}, lens)) ==
               {:priority, :in, [:high, :medium, :urgent]}

      assert sorted_operand(current_clause({:level, :==, :top}, lens)) ==
               {:priority, :in, [:high, :urgent]}

      assert {:ok, %Query{sort: [{ranked, :asc}, {:id, :asc}]}} =
               to_current(lens, %Query{entity: Task, sort: [level: :asc, id: :asc]})

      assert ranked == {:ranked, :priority, [[:high, :urgent], [:medium], [:low]]}
    end

    test "refuses what an enum isn't compared with" do
      for lens <- [lens!([]), lens!([@add_urgent]), reordered_lens()],
          clause <- [
            {:priority, :<, nil},
            {:priority, :==, 5},
            {:priority, :in, [:low, 5]},
            {:priority, :contains, :low},
            {:priority, :contains, "unknown"}
          ] do
        assert current_clause(clause, lens) == :error, inspect(clause)
      end
    end
  end

  describe "to_current/2 - refused terms" do
    test "refuses a member given to the tab wherever it's named" do
      lens = given_lens()

      for clause <- [
            {:category, :==, :bug},
            {:rank, :<, {:attribute, :points}},
            {[:parent, :name], :==, "a"},
            {:any, {[:watchers], []}},
            {:or, [[{:done, :==, true}], [{:name, :==, "a"}]]},
            {:any, {[:tags], [{{:outer, 1, :done}, :==, true}]}}
          ] do
        assert to_current(lens, card_term([clause])) == :error, inspect(clause)
      end

      for changes <- [
            %{sort: [points: :asc, id: :asc]},
            %{include: %{parent: %Query{entity: @board}}}
          ] do
        term = struct!(%Query{entity: @card, sort: @by_id}, changes)

        assert to_current(lens, term) == :error
      end

      assert {:ok, %Query{entity: Task}} = to_current(lens, card_term([{:name, :==, "a"}]))
    end

    test "refuses what the tab and the current model may not mean the same by" do
      for {lens, clause} <- [
            {lens!([@add_urgent]), {:priority, :==, {:attribute, {:outer, 1, :priority}}}},
            {reordered_lens(), {:priority, :<, {:attribute, {:outer, 1, :priority}}}}
          ] do
        quantified = {:any, {[:labels, :tasks], [clause]}}

        assert current_clause(quantified, lens) == :error
        assert {:any, _source} = current_clause(quantified, lens!([]))
      end
    end

    test "refuses what no query of an app's can have" do
      for clause <- [
            {:starred, :<, true},
            {:title, :==, 5},
            {:title, :<, nil},
            {:position, :contains, 1},
            {:title, :==, {:attribute, :position}},
            {:title, :==, {:attribute, :title}}
          ] do
        assert current_clause(clause, lens!([])) == :error, inspect(clause)
      end
    end

    test "judges what an include has as it does the term" do
      for {filter, sort} <- [
            {[{:title, :==, 5}], @by_id},
            {[{:title, :<, nil}], @by_id}
          ] do
        term = %Query{
          entity: Label,
          include: %{tasks: %Query{entity: Task, filter: filter, sort: sort}},
          sort: @by_id
        }

        assert answer(term, lens!([])) == {:ok, term}
        assert to_current(lens!([]), term) == :error
      end
    end
  end
end
