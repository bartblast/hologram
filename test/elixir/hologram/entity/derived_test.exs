defmodule Hologram.Entity.DerivedTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Entity.Derived

  alias Hologram.Entity.Derived.RowRef
  alias Hologram.MisuseError
  alias Hologram.Query
  alias Hologram.Query.RowField
  alias Hologram.Test.Fixtures.Entity.Derived.Module1, as: DerivedModule1
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module26
  alias Hologram.Test.Fixtures.Entity.Module28
  alias Hologram.Test.Fixtures.Entity.Module29
  alias Hologram.Test.Fixtures.Entity.Module32
  alias Hologram.Test.Fixtures.Entity.Module33
  alias Hologram.Test.Fixtures.Entity.Module34
  alias Hologram.Test.Fixtures.Entity.Module36
  alias Hologram.Test.Fixtures.Entity.Module37
  alias Hologram.Test.Fixtures.Entity.Module38
  alias Hologram.Test.Fixtures.Entity.Module40
  alias Hologram.Test.Fixtures.Entity.Module41

  describe "concat/1" do
    test "lowers each operand" do
      operands = [%RowField{owner: Module34, name: :nickname}, " (", "x", ")"]

      assert concat(operands) ==
               {:concat, [{:name, :nickname}, {:value, " ("}, {:value, "x"}, {:value, ")"}]}
    end
  end

  describe "condition/2" do
    test "returns the clauses the predicates hold for a row of the owning type" do
      assert condition(Module34, score: {:>, 0}) == {:condition, [{:score, :>, 0}]}
    end

    test "raises on a name the owning type does not declare" do
      expected_msg =
        "unknown attribute :nothing in Hologram.Test.Fixtures.Entity.Module34 - known attributes: :active, :badge, :channel_id, :channel_load, :created_at, :display_name, :featured, :id, :level, :named_after_channel, :nickname, :ranked, :recent_count, :score, :score_label, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :top_score, :updated_at"

      assert_error MisuseError, expected_msg, fn -> condition(Module34, nothing: 1) end
    end

    # A module attribute holding the actor leaf gets it into a written condition.
    test "raises on a predicate naming the acting user" do
      expected_msg =
        "a derived field's condition can't name the acting user - only a policy condition can, got: [channel_id: {:==, {:actor}}] - a derived value is the same whoever reads it"

      assert_error MisuseError, expected_msg, fn ->
        condition(Module34, channel_id: {:==, {:actor}})
      end
    end

    test "raises on logged_in()" do
      expected_msg =
        "a derived field's condition can't name the acting user - only a policy condition can, got: [{:logged_in}] - a derived value is the same whoever reads it"

      assert_error MisuseError, expected_msg, fn -> condition(Module34, [{:logged_in}]) end
    end
  end

  describe "deciding_sort_keys/1" do
    test "returns the keys before the id of a query taking, skipping or picking one of the rows" do
      sort = [a: :asc, b: :desc, id: :asc, c: :asc]

      for bounds <- [%{take: 2}, %{skip: 1}, %{cardinality: :one}] do
        term = Map.merge(%Query{entity: Module2, sort: sort}, bounds)

        assert deciding_sort_keys(term) == [:a, :b]
      end
    end

    test "returns none when the query gives all its rows" do
      term = %Query{entity: Module2, sort: [a: :asc, id: :asc]}

      assert deciding_sort_keys(term) == []
      assert deciding_sort_keys(%{term | skip: 0}) == []
    end
  end

  describe "definition/2" do
    test "returns the definition put for the field" do
      put_definitions(%{{Module33, :tier} => {:value, :low}})

      assert definition(Module33, :tier) == {:value, :low}
    end

    test "returns the definitions the shared helper resolves" do
      put_derived_definitions([Module32])

      assert definition(Module32, :message_count) ==
               {:query,
                %Query{
                  cardinality: :count,
                  entity: Module33,
                  source: {Module32, [:messages]}
                }}
    end

    test "raises on a field nothing put a definition for" do
      expected_msg =
        "no definition for Hologram.Test.Fixtures.Entity.Module33.unknown - the Hologram compile resolves derived fields"

      assert_error ArgumentError, expected_msg, fn -> definition(Module33, :unknown) end
    end
  end

  describe "expanded_references/2" do
    # A query builder runs only in the build, over stand-ins of its own.
    test "reads nothing through a derived value calling a query builder" do
      assert expanded_references(Module36, [{[], :unread_count}, {[], :last_read_at}]) == [
               {[], :last_read_at}
             ]
    end
  end

  describe "field/2" do
    test "stands for an attribute of the row" do
      assert field(Module28, [:position]) == %RowField{owner: Module28, name: :position}
    end

    test "stands for a reference field of the row" do
      assert field(Module28, [:channel_id]) == %RowField{owner: Module28, name: :channel_id}
    end

    test "stands for an attribute of a related row" do
      assert field(Module28, [:channel, :name]) == %RowField{
               owner: Module28,
               name: [:channel, :name]
             }
    end

    test "stands for a derived field holding a value" do
      assert field(Module32, [:message_count]) == %RowField{
               owner: Module32,
               name: :message_count
             }
    end

    test "stands for a related row" do
      assert field(Module28, [:channel]) == %RowRef{owner: Module28, path: [:channel]}
    end

    test "stands for a related row held by an inverse" do
      assert field(Module26, [:topic]) == %RowRef{owner: Module26, path: [:topic]}
    end

    test "reads a set of the row" do
      assert field(Module26, [:messages]) == %Query{
               entity: Module28,
               source: {Module26, [:messages]}
             }
    end

    test "reads a set of a related row" do
      assert field(Module28, [:channel, :messages]) == %Query{
               entity: Module28,
               source: {Module28, [:channel, :messages]}
             }
    end

    test "reads a set through a set" do
      assert field(Module26, [:messages, :labels]) == %Query{
               entity: Module29,
               source: {Module26, [:messages, :labels]}
             }
    end

    test "reads a derived set of a related row" do
      assert field(Module33, [:channel, :recent_messages]) == %Query{
               entity: Module33,
               source: {Module33, [:channel, :recent_messages]}
             }
    end

    test "raises on a derived field holding one row" do
      expected_msg =
        "first_message is a derived field holding one row - include it, or read the rows it is computed from"

      assert_error MisuseError, expected_msg, fn -> field(Module32, [:first_message]) end
    end

    test "raises on an attribute read through a set" do
      expected_msg =
        "messages.body reads through a set to one value per row of it - a derived field reads a set's rows with a query, or one value of the row through to-one relationships"

      assert_error MisuseError, expected_msg, fn -> field(Module26, [:messages, :body]) end
    end

    test "raises on an attribute read through an inverse relationship" do
      expected_msg =
        ":topic is an inverse relationship in Hologram.Test.Fixtures.Entity.Module26 - a derived field reads a related row's value through to-one relationships that hold their reference"

      assert_error MisuseError, expected_msg, fn -> field(Module26, [:topic, :summary]) end
    end

    test "raises on a name the row does not declare" do
      expected_msg =
        "nothing names :nothing, which is not a field of Hologram.Test.Fixtures.Entity.Module28"

      assert_error MisuseError, expected_msg, fn -> field(Module28, [:nothing]) end
    end

    test "raises on a path through what is no relationship" do
      expected_msg =
        "body.length names :body, which is not a relationship of Hologram.Test.Fixtures.Entity.Module28"

      assert_error MisuseError, expected_msg, fn -> field(Module28, [:body, :length]) end
    end
  end

  describe "handed_on_fields/2" do
    defmodule HandedProject do
      use Hologram.Entity

      attribute :status, :enum, values: [:open, :done]
    end

    defmodule HandedTask do
      use Hologram.Entity

      @statuses [:open, :done]

      attribute :status, :enum, values: @statuses
      attribute :title, :string
      attribute :urgent, :boolean

      relationship :project, HandedProject

      derived :label, :string, fn title -> query(title <> "!") end

      derived :late, :boolean, fn status -> query(status > :open) end

      derived :picked_status, :enum, [values: @statuses], fn urgent, shown_status, project ->
        query(if urgent == true, do: shown_status, else: project.status)
      end

      derived :project_status, :enum, [values: @statuses], fn project -> project.status end

      derived :safe_status, :enum, [values: @statuses], fn urgent, status ->
        query(if urgent == true, do: :open, else: status)
      end

      derived :same_status, :enum, [values: @statuses], fn urgent, status, shown_status ->
        query(if urgent == true, do: status, else: shown_status)
      end

      derived :shown_status, :enum, [values: @statuses], fn status -> status end

      derived :stage, :enum, [values: [:early, :late]], fn status ->
        query(if status > :open, do: :late, else: :early)
      end
    end

    setup do
      put_derived_definitions([HandedTask])
    end

    test "returns a stored field itself" do
      assert handed_on_fields(HandedTask, :status) == [{HandedTask, :status}]
    end

    test "returns the field a derived one passes on, a related row's on that row's type" do
      assert handed_on_fields(HandedTask, :shown_status) == [{HandedTask, :status}]
      assert handed_on_fields(HandedTask, :project_status) == [{HandedProject, :status}]
    end

    test "returns the fields in both branches of an if, through another derived field too" do
      assert handed_on_fields(HandedTask, :picked_status) == [
               {HandedTask, :status},
               {HandedProject, :status}
             ]
    end

    test "returns the field in one branch of an if when the other makes up its value" do
      assert handed_on_fields(HandedTask, :safe_status) == [{HandedTask, :status}]
    end

    test "returns each field once" do
      assert handed_on_fields(HandedTask, :same_status) == [{HandedTask, :status}]
    end

    test "returns none for a derived field making up its values" do
      for name <- [:label, :late, :stage] do
        assert handed_on_fields(HandedTask, name) == []
      end
    end
  end

  describe "if_value/3" do
    test "picks between the lowered expressions by the condition's clauses" do
      condition = {:condition, [{:score, :>, 0}]}

      assert if_value(condition, %RowField{owner: Module34, name: :nickname}, nil) ==
               {:if, [{:score, :>, 0}], {:name, :nickname}, {:value, nil}}
    end
  end

  describe "lower/1" do
    test "lowers a query over the row's set" do
      term = field(Module26, [:messages])

      assert lower(term) == {:query, term}
    end

    test "lowers a row field to the name it stands for" do
      assert lower(%RowField{owner: Module28, name: [:channel, :name]}) ==
               {:name, [:channel, :name]}
    end

    test "lowers a plain value" do
      assert lower(:low) == {:value, :low}
    end

    test "lowers nil" do
      assert lower(nil) == {:value, nil}
    end

    test "lowers a date" do
      assert lower(~D[2026-11-03]) == {:value, ~D[2026-11-03]}
    end

    test "raises on a query of every row of an entity type" do
      expected_msg =
        "a derived field's query starts from a relationship of the row, got a query of every Hologram.Test.Fixtures.Entity.Module28 - read the rows through an argument naming the relationship"

      assert_error MisuseError, expected_msg, fn -> lower(%Query{entity: Module28}) end
    end

    test "raises on a value of no derived field's type" do
      expected_msg =
        "a derived field computes a value of its type, a field of the row or a query over its rows, got: [1, 2]"

      assert_error MisuseError, expected_msg, fn -> lower(wrap_term([1, 2])) end
    end

    test "raises on a related row" do
      expected_msg =
        "channel is a related row - include the relationship, or derive one of its attributes: channel.<attribute>"

      assert_error MisuseError, expected_msg, fn ->
        lower(%RowRef{owner: Module28, path: [:channel]})
      end
    end
  end

  describe "ordered_reads/2" do
    defmodule OrderProject do
      use Hologram.Entity

      alias Hologram.Entity.DerivedTest.OrderTask

      @statuses [:open, :done]

      attribute :max_status, :enum, values: @statuses
      attribute :name, :string
      attribute :status, :enum, values: @statuses

      relationship :pinned_tasks, [OrderTask], sort: status
      relationship :tasks, [OrderTask], inverse: project

      derived :advanced_first_tasks, [OrderTask], fn tasks ->
        tasks
        |> sort(advanced)
        |> take(2)
      end

      derived :advanced_last_tasks, [OrderTask], fn tasks ->
        tasks
        |> sort([id, advanced])
        |> take(2)
      end

      derived :advanced_sorted_tasks, [OrderTask], fn tasks -> sort(tasks, advanced) end

      derived :capped_count, :integer, fn tasks ->
        tasks
        |> sort(status)
        |> take(2)
        |> count()
      end

      derived :done_count, :integer, fn tasks ->
        tasks
        |> filter(status == :done)
        |> count()
      end

      derived :few_staged_tasks, [OrderTask], fn tasks ->
        tasks
        |> sort(stage)
        |> take(2)
      end

      derived :first_pinned_tasks, [OrderTask], fn pinned_tasks -> take(pinned_tasks, 2) end

      derived :first_task, OrderTask, fn tasks ->
        tasks
        |> sort(status)
        |> one()
      end

      derived :first_tasks, [OrderTask], fn tasks ->
        tasks
        |> sort(status)
        |> take(2)
      end

      derived :held_tasks, [OrderTask], fn tasks ->
        filter(tasks, any(step <- steps, step.status > status))
      end

      derived :including_tasks, [OrderTask], fn tasks -> include(tasks, [late, first_steps]) end

      derived :late_count, :integer, fn tasks ->
        tasks
        |> filter(status > :open)
        |> count()
      end

      derived :late_pinned_count, :integer, fn first_pinned_tasks ->
        first_pinned_tasks
        |> filter(previous_status > :open)
        |> count()
      end

      derived :late_sorted_tasks, [OrderTask], fn tasks ->
        tasks
        |> filter(late == true)
        |> sort(late)
      end

      derived :late_tasks, [OrderTask], fn tasks, max_status ->
        filter(tasks, status > ^max_status)
      end

      derived :later_tasks, [OrderTask], fn tasks ->
        tasks
        |> sort(status)
        |> skip(1)
      end

      derived :open_tasks, [OrderTask], fn tasks ->
        filter(tasks, status in [:open] and previous_status == nil and status != :done)
      end

      derived :picked_tasks, [OrderTask], fn tasks, name, max_status ->
        query(
          if name == "late" do
            filter(tasks, previous_status > ^max_status)
          else
            tasks
            |> sort(status)
            |> take(2)
          end
        )
      end

      derived :shown_first_tasks, [OrderTask], fn tasks ->
        tasks
        |> sort(shown_status)
        |> take(2)
      end

      derived :shown_late_tasks, [OrderTask], fn tasks -> filter(tasks, shown_status > :open) end

      derived :sorted_tasks, [OrderTask], fn tasks -> sort(tasks, status) end

      derived :staged_tasks, [OrderTask], fn tasks -> filter(tasks, stage > :early) end

      derived :task_count, :integer, fn tasks -> count(tasks) end

      derived :twice_ordered_tasks, [OrderTask], fn tasks ->
        tasks
        |> filter(status > :open)
        |> sort(status)
        |> take(2)
      end

      derived :urgent_first_count, :integer, fn first_tasks ->
        first_tasks
        |> filter(urgent == true)
        |> count()
      end
    end

    defmodule OrderTask do
      use Hologram.Entity

      alias Hologram.Entity.DerivedTest.OrderStep

      @statuses [:open, :done]

      attribute :previous_status, :enum, values: @statuses, optional: true
      attribute :status, :enum, values: @statuses
      attribute :title, :string
      attribute :urgent, :boolean

      relationship :project, OrderProject
      relationship :steps, [OrderStep]

      derived :advanced, :boolean, fn status, previous_status ->
        query(status > previous_status)
      end

      derived :first_steps, [OrderStep], fn steps ->
        steps
        |> sort(status)
        |> take(1)
      end

      derived :label, :string, fn title, status ->
        query(title <> if(status >= :done, do: "!", else: "?"))
      end

      derived :late, :boolean, fn status -> query(status > :open) end

      derived :project_late, :boolean, fn project -> query(project.status > :open) end

      derived :shown_title, :string, fn title, status ->
        query(if status < :done, do: title, else: "")
      end

      derived :shown_status, :enum, [values: @statuses], fn urgent, status, project ->
        query(if urgent == true, do: status, else: project.status)
      end

      derived :stage, :enum, [values: [:early, :late]], fn previous_status ->
        query(if previous_status > :open, do: :late, else: :early)
      end
    end

    defmodule OrderStep do
      use Hologram.Entity

      attribute :status, :enum, values: [:open, :done]
    end

    setup do
      put_derived_definitions([OrderProject, OrderTask])
    end

    test "returns what a query taking, skipping or picking one of the rows is sorted by" do
      for name <- [:first_tasks, :later_tasks, :first_task] do
        assert ordered_reads(OrderProject, name) == [{OrderTask, :status}]
      end
    end

    test "returns the order the relationship declares when the query states none" do
      assert ordered_reads(OrderProject, :first_pinned_tasks) == [{OrderTask, :status}]
    end

    test "returns nothing a query giving all its rows, or their count, is sorted by" do
      assert ordered_reads(OrderProject, :sorted_tasks) == []
      assert ordered_reads(OrderProject, :capped_count) == []
    end

    test "returns what a query's filter compares by order, a field of the owning row among it" do
      assert ordered_reads(OrderProject, :late_tasks) == [
               {OrderTask, :status},
               {OrderProject, :max_status}
             ]
    end

    test "returns what a count's filter compares by order" do
      assert ordered_reads(OrderProject, :late_count) == [{OrderTask, :status}]
    end

    test "returns both sides of a condition" do
      assert ordered_reads(OrderTask, :advanced) == [
               {OrderTask, :status},
               {OrderTask, :previous_status}
             ]
    end

    test "returns what the condition of an if compares by order, also inside joined strings" do
      assert ordered_reads(OrderTask, :shown_title) == [{OrderTask, :status}]
      assert ordered_reads(OrderTask, :label) == [{OrderTask, :status}]
    end

    test "returns what a quantifier's condition compares by order, a field of the row above among it" do
      assert ordered_reads(OrderProject, :held_tasks) == [
               {OrderStep, :status},
               {OrderTask, :status}
             ]
    end

    test "returns what the queries in both branches of an if go by" do
      assert ordered_reads(OrderProject, :picked_tasks) == [
               {OrderTask, :previous_status},
               {OrderProject, :max_status},
               {OrderTask, :status}
             ]
    end

    test "returns a field compared on the rows of a derived set on those rows' type" do
      assert ordered_reads(OrderProject, :late_pinned_count) == [
               {OrderTask, :previous_status},
               {OrderTask, :status}
             ]
    end

    test "returns a related row's field on that row's type" do
      assert ordered_reads(OrderTask, :project_late) == [{OrderProject, :status}]
    end

    test "returns what the derived fields it reads go by" do
      assert ordered_reads(OrderProject, :urgent_first_count) == [{OrderTask, :status}]
    end

    test "returns what a derived field deciding which rows a query gives goes by" do
      assert ordered_reads(OrderProject, :advanced_first_tasks) == [
               {OrderTask, :status},
               {OrderTask, :previous_status}
             ]
    end

    test "returns nothing a derived field sorting a query that gives all its rows goes by" do
      assert ordered_reads(OrderProject, :advanced_sorted_tasks) == []
    end

    test "returns nothing a derived field sorting a query after the id goes by" do
      assert ordered_reads(OrderProject, :advanced_last_tasks) == []
    end

    test "returns what a derived field goes by when a query sorted by it is filtered by it too" do
      assert ordered_reads(OrderProject, :late_sorted_tasks) == [{OrderTask, :status}]
    end

    test "returns nothing the derived fields its rows include go by" do
      assert ordered_reads(OrderProject, :including_tasks) == []
    end

    test "returns nothing compared another way or only counted" do
      for name <- [:done_count, :open_tasks, :task_count] do
        assert ordered_reads(OrderProject, name) == []
      end
    end

    test "returns the stored fields a derived one compared or sorted by hands on" do
      for name <- [:shown_first_tasks, :shown_late_tasks] do
        assert ordered_reads(OrderProject, name) == [
                 {OrderTask, :status},
                 {OrderProject, :status}
               ]
      end
    end

    test "returns only what a derived field making up its values goes by itself" do
      for name <- [:few_staged_tasks, :staged_tasks] do
        assert ordered_reads(OrderProject, name) == [{OrderTask, :previous_status}]
      end
    end

    test "returns each field once" do
      assert ordered_reads(OrderProject, :twice_ordered_tasks) == [{OrderTask, :status}]
    end
  end

  describe "resolve/2" do
    test "resolves a count over a set of the row" do
      assert resolve(Module32, :message_count) ==
               {:query,
                %Query{
                  cardinality: :count,
                  entity: Module33,
                  source: {Module32, [:messages]}
                }}
    end

    test "resolves a count over a set of a related row compared with a field of the row" do
      assert resolve(Module33, :later_count) ==
               {:query,
                %Query{
                  cardinality: :count,
                  entity: Module33,
                  filter: [{:position, :>, {:attribute, {:outer, 1, :position}}}],
                  source: {Module33, [:channel, :messages]}
                }}
    end

    test "resolves a bounded set in the order it states" do
      assert resolve(Module32, :recent_messages) ==
               {:query,
                %Query{
                  entity: Module33,
                  sort: [{:position, :desc}, {:id, :asc}],
                  source: {Module32, [:messages]},
                  take: 2
                }}
    end

    test "resolves one row of a set" do
      assert resolve(Module32, :first_message) ==
               {:query,
                %Query{
                  cardinality: :one,
                  entity: Module33,
                  sort: [{:position, :asc}, {:id, :asc}],
                  source: {Module32, [:messages]}
                }}
    end

    test "resolves a set stating no order in its set's declared order" do
      assert resolve(Module32, :first_messages) ==
               {:query,
                %Query{
                  entity: Module33,
                  sort: [{:position, :asc}, {:id, :asc}],
                  source: {Module32, [:messages]},
                  take: 3
                }}
    end

    test "resolves an attribute of a related row" do
      assert resolve(Module33, :channel_name) == {:name, [:channel, :name]}
    end

    test "resolves strings joined with fields of the row" do
      assert resolve(Module34, :display_name) ==
               {:concat,
                [{:name, :nickname}, {:value, " ("}, {:name, [:channel, :name]}, {:value, ")"}]}
    end

    test "resolves a value picked by a condition on a derived field" do
      assert resolve(Module34, :level) ==
               {:if, [{:channel_load, :>, 3}], {:value, :busy}, {:value, :quiet}}
    end

    test "resolves if without else to nil when the condition does not hold" do
      assert resolve(Module34, :badge) ==
               {:if, [{:score, :>=, 3}], {:value, "top"}, {:value, nil}}
    end

    test "resolves a boolean field to its condition" do
      assert resolve(Module34, :active) == {:condition, [{:score, :>, 0}, {:score, :<, 3}]}
    end

    test "resolves a condition joined by or with a membership" do
      assert resolve(Module34, :featured) ==
               {:condition, [{:or, [[{:score, :not_in, [0]}], [{:nickname, :==, "lead"}]]}]}
    end

    test "resolves a derived field of a related row" do
      assert resolve(Module34, :channel_load) == {:name, [:channel, :message_count]}
    end

    test "resolves a field compared with a field of a related row" do
      assert resolve(Module34, :named_after_channel) ==
               {:condition, [{:nickname, :==, {:attribute, [:channel, :name]}}]}
    end

    test "resolves memberships in a module attribute and a list, with and inside or" do
      assert resolve(Module34, :ranked) ==
               {:condition,
                [
                  {:or,
                   [
                     [{:score, :in, [1, 2]}],
                     [{[:channel, :name], :in, ["general"]}, {:score, :>, -1}]
                   ]}
                ]}
    end

    test "resolves a pipe of stages over a set of a related row" do
      assert resolve(Module34, :recent_count) ==
               {:query,
                %Query{
                  cardinality: :count,
                  entity: Module33,
                  filter: [{:position, :>, 1}],
                  source: {Module34, [:channel, :messages]}
                }}
    end

    test "resolves if written with a do-block" do
      assert resolve(Module34, :score_label) ==
               {:if, [{:score, :>, 5}], {:value, "high"}, {:value, "low"}}
    end

    test "resolves a module attribute to its value at the declaration's line" do
      assert resolve(Module34, :top_score) == {:value, 10}
    end

    test "resolves a module attribute to its value" do
      assert resolve(Module33, :tier) == {:value, :low}
    end

    test "names the argument a derived field's query forgot to pin" do
      defmodule InlineEntityFixture198 do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module33

        attribute :last_read_at, :integer

        relationship :messages, [Module33]

        derived :unread_count, :integer, fn messages, last_read_at ->
          messages
          |> filter(position > last_read_at)
          |> count()
        end
      end

      line = __ENV__.line - 7

      expected_msg =
        "#{Path.relative_to_cwd(__ENV__.file)}:#{line}: invalid derived field :unread_count in Hologram.Entity.DerivedTest.InlineEntityFixture198 - unknown attribute :last_read_at in Hologram.Test.Fixtures.Entity.Module33 - known attributes: :body, :channel_id, :channel_name, :created_at, :id, :later_count, :position, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :tier, :updated_at - last_read_at is an argument of the derived field's function, read pinned: ^last_read_at"

      assert_error Hologram.CompileError, expected_msg, fn ->
        resolve(InlineEntityFixture198, :unread_count)
      end
    end

    test "names the argument a derived field's query reads its own row's field through" do
      defmodule InlineEntityFixture199 do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module33

        attribute :last_read_at, :integer

        relationship :messages, [Module33]

        derived :unread_count, :integer, fn messages ->
          messages
          |> filter(position > last_read_at)
          |> count()
        end
      end

      line = __ENV__.line - 7

      expected_msg =
        "#{Path.relative_to_cwd(__ENV__.file)}:#{line}: invalid derived field :unread_count in Hologram.Entity.DerivedTest.InlineEntityFixture199 - unknown attribute :last_read_at in Hologram.Test.Fixtures.Entity.Module33 - known attributes: :body, :channel_id, :channel_name, :created_at, :id, :later_count, :position, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :tier, :updated_at - Hologram.Entity.DerivedTest.InlineEntityFixture199, the row the derived field is computed for, declares last_read_at - add it to the function's head and pin it: ^last_read_at"

      assert_error Hologram.CompileError, expected_msg, fn ->
        resolve(InlineEntityFixture199, :unread_count)
      end
    end

    test "names how a derived field's query reads its own row's field on the left side" do
      defmodule InlineEntityFixture200 do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module33

        attribute :last_read_at, :integer

        relationship :messages, [Module33]

        derived :unread_count, :integer, fn messages ->
          messages
          |> filter(last_read_at < position)
          |> count()
        end
      end

      line = __ENV__.line - 7

      expected_msg =
        "#{Path.relative_to_cwd(__ENV__.file)}:#{line}: invalid derived field :unread_count in Hologram.Entity.DerivedTest.InlineEntityFixture200 - unknown attribute :last_read_at in Hologram.Test.Fixtures.Entity.Module33 - known attributes: :body, :channel_id, :channel_name, :created_at, :id, :later_count, :position, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :tier, :updated_at - Hologram.Entity.DerivedTest.InlineEntityFixture200, the row the derived field is computed for, declares last_read_at - its fields are read through the function's arguments, pinned on the right side of a comparison"

      assert_error Hologram.CompileError, expected_msg, fn ->
        resolve(InlineEntityFixture200, :unread_count)
      end
    end

    test "raises at the field's declaration when its definition can't be built" do
      expected_msg =
        "lib/my_app/channel.ex:7: invalid derived field :broken in Hologram.Test.Fixtures.Entity.Derived.Module1 - unknown relationship :nothing"

      assert_error Hologram.CompileError, expected_msg, fn -> resolve(DerivedModule1, :broken) end
    end
  end

  describe "rows_term/3" do
    test "embeds what the definition includes beside what the field is included with" do
      put_derived_definitions([Module37])

      included_term = %Query{entity: Module38, include: %{channel: %Query{entity: Module37}}}

      assert rows_term(Module37, :authored_messages, included_term) == %Query{
               entity: Module38,
               include: %{
                 author: %Query{entity: Module1},
                 channel: %Query{entity: Module37}
               }
             }
    end

    test "embeds what every query an if may choose includes" do
      put_derived_definitions([Module40])

      assert rows_term(Module40, :picked_notes, %Query{entity: Module41}) == %Query{
               entity: Module41,
               include: %{
                 tags: %Query{entity: Module2, sort: [id: :asc]},
                 team: %Query{entity: Module40}
               }
             }
    end

    test "keeps the definition's include of a relationship both include, gaining what the other includes" do
      put_derived_definitions([Module40])

      included_term = %Query{
        entity: Module41,
        include: %{team: %Query{entity: Module40, include: %{mentors: %Query{entity: Module34}}}}
      }

      assert rows_term(Module40, :picked_notes, included_term).include.team == %Query{
               entity: Module40,
               include: %{mentors: %Query{entity: Module34}}
             }
    end

    test "returns the term a relationship is included with as it is" do
      included_term = %Query{entity: Module33, include: %{channel: %Query{entity: Module32}}}

      assert rows_term(Module32, :messages, included_term) == included_term
    end
  end

  describe "read_fields/2" do
    alias Hologram.Entity.DerivedTest.ReadBoard
    alias Hologram.Entity.DerivedTest.ReadCard

    setup do
      put_derived_definitions([ReadBoard, ReadCard])
    end

    test "returns a derived set a quantifier's source runs through" do
      assert read_fields(ReadBoard, [{:any, {[:top_cards], []}}]) == [{ReadBoard, :top_cards}]
    end

    test "returns a derived field a derived set's filter reads" do
      assert read_fields(ReadBoard, [{:any, {[:busy_cards], []}}]) == [
               {ReadBoard, :busy_cards},
               {ReadCard, :tag_count}
             ]
    end

    test "returns the derived set a derived set is built on" do
      assert read_fields(ReadBoard, [{:any, {[:low_top_cards], []}}]) == [
               {ReadBoard, :low_top_cards},
               {ReadBoard, :top_cards}
             ]
    end

    test "returns a derived field named outside any quantifier" do
      assert read_fields(ReadBoard, [{:label_count, :>, 1}]) == [{ReadBoard, :label_count}]
    end

    test "returns a field the clauses read twice once" do
      clauses = [{:any, {[:top_cards], []}}, {:none, {[:top_cards], [{:rank, :==, 1}]}}]

      assert read_fields(ReadBoard, clauses) == [{ReadBoard, :top_cards}]
    end
  end

  describe "set_reads/2" do
    defmodule ReadBoard do
      use Hologram.Entity

      attribute :min_rank, :integer
      attribute :name, :string

      relationship :cards, [Hologram.Entity.DerivedTest.ReadCard], inverse: board
      relationship :labels, [Hologram.Entity.DerivedTest.ReadTag]
      relationship :pinned_cards, [Hologram.Entity.DerivedTest.ReadCard]

      derived :busy_cards, [Hologram.Entity.DerivedTest.ReadCard], fn cards ->
        filter(cards, tag_count > 1)
      end

      derived :label_count, :integer, fn labels -> count(labels) end

      derived :low_top_cards, [Hologram.Entity.DerivedTest.ReadCard], fn top_cards ->
        filter(top_cards, rank < 3)
      end

      derived :named_cards, [Hologram.Entity.DerivedTest.ReadCard], fn cards, name ->
        filter(cards, any(tag <- tags, tag.name == ^name))
      end

      derived :picked_cards, [Hologram.Entity.DerivedTest.ReadCard], fn cards,
                                                                        label_count,
                                                                        pinned_cards ->
        query(if label_count > 1, do: take(cards, 1), else: pinned_cards)
      end

      derived :ranked_cards, [Hologram.Entity.DerivedTest.ReadCard], fn cards, min_rank ->
        filter(cards, rank >= ^min_rank)
      end

      derived :top_cards, [Hologram.Entity.DerivedTest.ReadCard], fn cards ->
        cards
        |> sort(rank: :desc)
        |> take(2)
      end
    end

    defmodule ReadCard do
      use Hologram.Entity

      attribute :rank, :integer
      attribute :title, :string

      relationship :board, ReadBoard, optional: true
      relationship :tags, [Hologram.Entity.DerivedTest.ReadTag]

      derived :shown_name, :string, fn board, rank, title ->
        query(if rank > 1, do: title, else: board.name)
      end

      derived :tag_count, :integer, fn tags -> count(tags) end

      derived :title_tag, :string, fn title -> query(title <> "!") end
    end

    defmodule ReadTag do
      use Hologram.Entity

      attribute :name, :string
    end

    setup do
      put_derived_definitions([ReadBoard, ReadCard])
    end

    defp any_rank(source), do: [{:any, {source, [{:rank, :==, 1}]}}]

    # A normalized query is ordered by its id last.
    test "reads a derived set through its query's chain, with its sort keys" do
      assert set_reads(ReadBoard, any_rank([:top_cards])) ==
               {[{[:cards], :rank}, {[:cards], :id}], [[:cards]]}
    end

    test "reads a derived set past the relationships before it, its filter's pin on its owner" do
      assert set_reads(ReadCard, any_rank([:board, :ranked_cards])) ==
               {[{[:board, :cards], :rank}, {[:board], :min_rank}, {[:board, :cards], :id}],
                [[:board, :cards], [:board]]}
    end

    test "reads the set a count in a derived set's filter counts" do
      assert set_reads(ReadBoard, any_rank([:busy_cards])) ==
               {[{[:cards], :id}, {[:cards], :rank}], [[:cards], [:cards, :tags]]}
    end

    test "reads the chain of each query a derived set's if picks from, and what its condition counts" do
      assert set_reads(ReadBoard, any_rank([:picked_cards])) ==
               {[
                  {[:cards], :id},
                  {[:pinned_cards], :id},
                  {[:cards], :rank},
                  {[:pinned_cards], :rank}
                ], [[:cards], [:pinned_cards], [:labels]]}
    end

    test "reads a derived set built on another one through the other one's reads" do
      assert set_reads(ReadBoard, any_rank([:low_top_cards])) ==
               {[{[:cards], :rank}, {[:cards], :id}], [[:cards]]}
    end

    # The tag's name is compared with the board's, two quantifiers out of the tag.
    test "reads a quantifier in a derived set's filter, its pin on the owner" do
      assert set_reads(ReadBoard, any_rank([:named_cards])) ==
               {[{[:cards, :tags], :name}, {[], :name}, {[:cards], :id}, {[:cards], :rank}],
                [[:cards], [:cards, :tags]]}
    end

    test "reads a derived value a quantifier's condition reads on the set's rows" do
      assert set_reads(ReadBoard, [{:any, {[:cards], [{:title_tag, :==, "x!"}]}}]) ==
               {[{[:cards], :title}], [[:cards]]}
    end

    # The second top_cards is read off every card's board, which is no cycle.
    test "reads a derived set met again further along a chain" do
      clauses = [
        {:any, {[:top_cards], [{:any, {[:board, :top_cards], [{:title, :==, "x"}]}}]}}
      ]

      assert set_reads(ReadBoard, clauses) ==
               {[
                  {[:cards], :rank},
                  {[:cards], :id},
                  {[:cards, :board, :cards], :rank},
                  {[:cards, :board, :cards], :id},
                  {[:cards, :board, :cards], :title}
                ], [[:cards], [:cards, :board, :cards]]}
    end

    test "reads the set a count on the row a quantifier's condition pins counts" do
      clauses = [{:none, {[:cards], [{:rank, :>, {:attribute, {:outer, 1, :label_count}}}]}}]

      assert set_reads(ReadBoard, clauses) == {[{[:cards], :rank}], [[:cards], [:labels]]}
    end

    test "keeps the names read outside any quantifier" do
      assert set_reads(ReadBoard, [{:min_rank, :==, 1}, {:label_count, :>, 1}]) ==
               {[{[], :min_rank}, {[], :label_count}], []}
    end
  end

  describe "stated_field?/2" do
    defmodule StatedRoom do
      use Hologram.Entity

      attribute :name, :string

      relationship :notes, [Hologram.Entity.DerivedTest.StatedNote], inverse: room
      relationship :pinned_posts, [Hologram.Entity.DerivedTest.StatedPost]
      relationship :poll, Hologram.Entity.DerivedTest.StatedPoll, inverse: room
      relationship :posts, [Hologram.Entity.DerivedTest.StatedPost], inverse: room

      derived :busy, :boolean, fn post_count -> query(post_count > 3) end

      derived :fill, :integer, fn notes, posts, name ->
        query(if name == "notes", do: count(notes), else: count(posts))
      end

      derived :label, :string, fn name, size -> query(name <> size) end

      derived :note_count, :integer, fn notes -> count(notes) end

      derived :pinned_count, :integer, fn pinned_posts -> count(pinned_posts) end

      derived :post_count, :integer, fn posts -> count(posts) end

      derived :post_note_count, :integer, fn posts -> count(posts.notes) end

      derived :recent_count, :integer, fn recent_posts -> count(recent_posts) end

      derived :recent_posts, [Hologram.Entity.DerivedTest.StatedPost], fn posts ->
        take(posts, 2)
      end

      derived :size, :string, fn post_count ->
        query(if post_count > 9, do: "big", else: "small")
      end

      derived :talked_note_count, :integer, fn notes ->
        notes
        |> filter(any(post <- room.posts, post.title == "a"))
        |> count()
      end

      derived :titled_note_count, :integer, fn notes ->
        notes
        |> filter(post.title == "a")
        |> count()
      end

      derived :vote_count, :integer, fn poll -> count(poll.votes) end
    end

    defmodule StatedPost do
      use Hologram.Entity, sync_mode: :lazy

      attribute :title, :string

      relationship :notes, [Hologram.Entity.DerivedTest.StatedNote], inverse: post
      relationship :room, StatedRoom, optional: true

      derived :note_count, :integer, fn notes -> count(notes) end
    end

    defmodule StatedNote do
      use Hologram.Entity

      relationship :post, StatedPost, optional: true
      relationship :room, StatedRoom, optional: true

      derived :post_title, :string, fn post -> post.title end

      derived :room_name, :string, fn room -> room.name end

      derived :room_post_count, :integer, fn room -> room.post_count end
    end

    defmodule StatedPoll do
      use Hologram.Entity, sync_mode: :lazy

      relationship :room, StatedRoom, unique: true
      relationship :votes, [Hologram.Entity.DerivedTest.StatedVote]
    end

    defmodule StatedVote do
      use Hologram.Entity
    end

    setup do
      put_derived_definitions([StatedNote, StatedPost, StatedRoom])
    end

    test "is true for a count of an inverse of a lazy type" do
      assert stated_field?(StatedRoom, :post_count)
    end

    test "is true for a count of a to-many of a lazy type" do
      assert stated_field?(StatedRoom, :pinned_count)
    end

    test "is false for a count of an eager type" do
      refute stated_field?(StatedRoom, :note_count)
    end

    test "is false for a count of an eager type on a lazy type's row" do
      refute stated_field?(StatedPost, :note_count)
    end

    test "is true for a count of eager rows read through a set of a lazy type" do
      assert stated_field?(StatedRoom, :post_note_count)
    end

    test "is true for a count of eager rows whose filter reads a lazy type" do
      assert stated_field?(StatedRoom, :titled_note_count)
    end

    # The client finds the one row among the rows of its type, as it finds a set's.
    test "is true for a count read through an inverse holding one row of a lazy type" do
      assert stated_field?(StatedRoom, :vote_count)
    end

    test "is true for a count of a derived set of a lazy type" do
      assert stated_field?(StatedRoom, :recent_count)
    end

    test "is true for a field reading a stated one on its row" do
      assert stated_field?(StatedRoom, :busy)
    end

    test "is true for a field reading a stated one through a path" do
      assert stated_field?(StatedNote, :room_post_count)
    end

    test "is true for a count of eager rows whose filter quantifies over a lazy type" do
      assert stated_field?(StatedRoom, :talked_note_count)
    end

    test "is true for an if whose condition reads a set of a lazy type" do
      assert stated_field?(StatedRoom, :size)
    end

    test "is true for an if with one branch reading a set of a lazy type" do
      assert stated_field?(StatedRoom, :fill)
    end

    test "is true for strings joined with a stated field" do
      assert stated_field?(StatedRoom, :label)
    end

    test "is false for a value of a lazy type read along to-one relationships" do
      refute stated_field?(StatedNote, :post_title)
    end

    test "is false for a value of an eager type read along to-one relationships" do
      refute stated_field?(StatedNote, :room_name)
    end

    test "is false for a field holding rows of a lazy type" do
      refute stated_field?(StatedRoom, :recent_posts)
    end

    test "is false for an attribute" do
      refute stated_field?(StatedRoom, :name)
    end
  end

  describe "stored_reads/3" do
    alias Hologram.Entity.DerivedTest.ReadBoard
    alias Hologram.Entity.DerivedTest.ReadCard
    alias Hologram.Entity.DerivedTest.ReadTag

    defmodule IncludeBoard do
      use Hologram.Entity

      relationship :cards, [Hologram.Entity.DerivedTest.IncludeCard], inverse: board

      derived :kind, :string, fn id -> query(if id == nil, do: "none", else: "board") end

      derived :few_titled_cards, [Hologram.Entity.DerivedTest.IncludeCard], fn titled_cards ->
        take(titled_cards, 2)
      end

      derived :nested_cards, [Hologram.Entity.DerivedTest.IncludeCard], fn cards ->
        include(cards, notes.text_tag)
      end

      derived :picked_cards, [Hologram.Entity.DerivedTest.IncludeCard], fn cards, id ->
        query(if id == nil, do: cards, else: include(cards, title_tag))
      end

      derived :plain_cards, [Hologram.Entity.DerivedTest.IncludeCard], fn cards ->
        include(cards, links)
      end

      derived :titled_cards, [Hologram.Entity.DerivedTest.IncludeCard], fn cards ->
        include(cards, title_tag)
      end

      derived :titled_count, :integer, fn titled_cards -> count(titled_cards) end

      derived :titling_count, :integer, fn cards -> count(include(cards, title_tag)) end
    end

    defmodule IncludeCard do
      use Hologram.Entity

      attribute :title, :string

      relationship :board, IncludeBoard
      relationship :links, [Hologram.Entity.DerivedTest.IncludeCard]
      relationship :notes, [Hologram.Entity.DerivedTest.IncludeNote]
      relationship :owners, [IncludeBoard]

      derived :board_kind, :string, fn board -> board.kind end

      derived :boards, [IncludeBoard], fn owners -> include(owners, titled_cards) end

      derived :linked_cards, [Hologram.Entity.DerivedTest.IncludeCard], fn links ->
        include(links, board)
      end

      derived :title_tag, :string, fn title -> query(title <> "!") end
    end

    defmodule IncludeNote do
      use Hologram.Entity

      attribute :text, :string

      derived :text_tag, :string, fn text -> query(text <> "!") end
    end

    setup do
      put_derived_definitions([IncludeBoard, IncludeCard, IncludeNote, ReadBoard, ReadCard])
    end

    test "returns the attribute a value is computed from" do
      assert stored_reads(ReadCard, :title_tag) == [{ReadCard, :title}]
    end

    test "returns what a derived set is filtered and sorted by, on the rows it's on" do
      reads = stored_reads(ReadBoard, :named_cards)

      assert Enum.sort(reads) == [
               {ReadBoard, :name},
               {ReadCard, :board_id},
               {ReadCard, :id},
               {ReadCard, :tags},
               {ReadTag, :name}
             ]
    end

    test "returns what the derived fields it reads are computed from, not those fields" do
      reads = stored_reads(ReadBoard, :low_top_cards)

      assert Enum.sort(reads) == [{ReadCard, :board_id}, {ReadCard, :id}, {ReadCard, :rank}]
    end

    test "returns what picks one of two values, and both, a related row's one among them" do
      reads = stored_reads(ReadCard, :shown_name)

      assert Enum.sort(reads) == [
               {ReadBoard, :name},
               {ReadCard, :board_id},
               {ReadCard, :rank},
               {ReadCard, :title}
             ]
    end

    test "returns what an included derived field is computed from" do
      reads = stored_reads(IncludeBoard, :titled_cards)

      assert Enum.sort(reads) == [
               {IncludeCard, :board_id},
               {IncludeCard, :id},
               {IncludeCard, :title}
             ]
    end

    test "returns what is included under another include, and in a branch of an if" do
      assert {IncludeNote, :text} in stored_reads(IncludeBoard, :nested_cards)
      assert {IncludeCard, :title} in stored_reads(IncludeBoard, :picked_cards)

      refute {IncludeCard, :title} in stored_reads(IncludeBoard, :plain_cards)
    end

    test "returns what the derived fields it includes include, not what those it reads do" do
      assert {IncludeCard, :title} in stored_reads(IncludeCard, :boards)

      for name <- [:few_titled_cards, :titled_count] do
        refute {IncludeCard, :title} in stored_reads(IncludeBoard, name)
      end
    end

    test "returns nothing a count includes" do
      assert stored_reads(IncludeBoard, :titling_count) == [{IncludeCard, :board_id}]
    end

    test "returns nothing the given field includes when it's only read" do
      reads = stored_reads(IncludeBoard, :titled_cards, :read)

      assert Enum.sort(reads) == [{IncludeCard, :board_id}, {IncludeCard, :id}]
    end

    test "returns the reference field followed to a related row's derived field" do
      reads = stored_reads(IncludeCard, :board_kind)

      assert Enum.sort(reads) == [{IncludeBoard, :id}, {IncludeCard, :board_id}]
    end

    test "returns the reference field an included relationship is read from" do
      reads = stored_reads(IncludeCard, :linked_cards)

      assert Enum.sort(reads) == [
               {IncludeCard, :board_id},
               {IncludeCard, :id},
               {IncludeCard, :links}
             ]
    end

    # A build refuses them, so only their definitions are put.
    test "ends at derived fields including each other" do
      defmodule CircleCard do
        use Hologram.Entity

        attribute :title, :string

        relationship :boards, [Hologram.Entity.DerivedTest.CircleBoard]

        derived :full_boards, [Hologram.Entity.DerivedTest.CircleBoard], fn boards ->
          include(boards, full_cards)
        end
      end

      defmodule CircleBoard do
        use Hologram.Entity

        relationship :cards, [CircleCard]

        derived :full_cards, [CircleCard], fn cards ->
          cards
          |> filter(title != nil)
          |> include(full_boards)
        end
      end

      put_derived_definitions([CircleBoard, CircleCard])

      reads = stored_reads(CircleBoard, :full_cards)

      assert Enum.sort(reads) == [
               {CircleBoard, :cards},
               {CircleBoard, :id},
               {CircleCard, :boards},
               {CircleCard, :id},
               {CircleCard, :title}
             ]
    end

    test "returns a to-many by its own name, from either side" do
      defmodule LinkCard do
        use Hologram.Entity

        relationship :labels, [Hologram.Entity.DerivedTest.LinkLabel]

        derived :label_count, :integer, fn labels -> count(labels) end
      end

      defmodule LinkLabel do
        use Hologram.Entity

        relationship :cards, [LinkCard], inverse: labels

        derived :card_count, :integer, fn cards -> count(cards) end
      end

      put_derived_definitions([LinkCard, LinkLabel])

      assert stored_reads(LinkCard, :label_count) == [{LinkCard, :labels}]
      assert stored_reads(LinkLabel, :card_count) == [{LinkCard, :labels}]
    end
  end
end
