defmodule Hologram.Query.StageTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Query.Stage

  alias Hologram.Entity
  alias Hologram.Entity.Metadata
  alias Hologram.Job
  alias Hologram.MisuseError
  alias Hologram.Query
  alias Hologram.Query.Placeholder
  alias Hologram.Query.RowField
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module10
  alias Hologram.Test.Fixtures.Entity.Module16
  alias Hologram.Test.Fixtures.Entity.Module17
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module21
  alias Hologram.Test.Fixtures.Entity.Module22
  alias Hologram.Test.Fixtures.Entity.Module23
  alias Hologram.Test.Fixtures.Entity.Module24
  alias Hologram.Test.Fixtures.Entity.Module25
  alias Hologram.Test.Fixtures.Entity.Module26
  alias Hologram.Test.Fixtures.Entity.Module27
  alias Hologram.Test.Fixtures.Entity.Module28
  alias Hologram.Test.Fixtures.Entity.Module29
  alias Hologram.Test.Fixtures.Entity.Module3
  alias Hologram.Test.Fixtures.Entity.Module31
  alias Hologram.Test.Fixtures.Entity.Module32
  alias Hologram.Test.Fixtures.Entity.Module33
  alias Hologram.Test.Fixtures.Entity.Module4
  alias Hologram.Test.Fixtures.Entity.Module5
  alias Hologram.Test.Fixtures.Entity.Module58
  alias Hologram.Test.Fixtures.Job.Module1, as: JobModule1

  defp assert_actor_refused(predicates) do
    expected_msg =
      "a filter can't name the acting user - only a policy condition can, got: #{inspect(predicates)} - to filter by a user's id, pin a variable holding it: ^user_id"

    assert_error MisuseError, expected_msg, fn -> filter(Module3, predicates) end
  end

  defp base_term(entity_type) do
    %Query{entity: entity_type}
  end

  describe "add_relationship/3" do
    test "keeps the rest of the metadata" do
      metadata = %Metadata{attribute_ops: %{c_id: {:put, "x"}}, claim: :trust}
      entity = %{Module3.new() | __meta__: metadata}
      target_id = Entity.generate_id()

      result = add_relationship(entity, :a, target_id)

      assert result.__meta__.attribute_ops == %{c_id: {:put, "x"}}
      assert result.__meta__.claim == :trust
      assert result.__meta__.relationship_ops == %{{:a, target_id} => :add}
    end

    test "leaves the relationship's own field as it is" do
      entity = Module3.new()

      result = add_relationship(entity, :a, Entity.generate_id())

      assert result.a == entity.a
    end

    test "records an add operation for the edge" do
      entity = Module3.new()
      target_id = Entity.generate_id()

      result = add_relationship(entity, :a, target_id)

      assert result.__meta__ == %Metadata{relationship_ops: %{{:a, target_id} => :add}}
    end

    test "records one operation per edge, several edges coexisting" do
      target_id_1 = Entity.generate_id()
      target_id_2 = Entity.generate_id()
      entity = Module3.new()

      result =
        entity
        |> add_relationship(:a, target_id_1)
        |> add_relationship(:a, target_id_2)

      assert result.__meta__.relationship_ops == %{
               {:a, target_id_1} => :add,
               {:a, target_id_2} => :add
             }
    end

    test "records the id of an entity" do
      entity = Module3.new()
      target = Module2.new()

      result = add_relationship(entity, :a, target)

      assert result.__meta__ == %Metadata{relationship_ops: %{{:a, target.id} => :add}}
    end

    test "records one operation for an entity and its id" do
      entity = Module3.new()
      target = Module2.new()

      result =
        entity
        |> delete_relationship(:a, target)
        |> add_relationship(:a, target.id)

      assert result.__meta__.relationship_ops == %{{:a, target.id} => :add}
    end

    test "replaces a delete operation recorded for the same edge" do
      target_id = Entity.generate_id()
      entity = Module3.new()

      result =
        entity
        |> delete_relationship(:a, target_id)
        |> add_relationship(:a, target_id)

      assert result.__meta__.relationship_ops == %{{:a, target_id} => :add}
    end

    test "raises on an inverse of a to-one" do
      entity = Module26.new()

      expected_msg =
        ":messages is an inverse relationship in Hologram.Test.Fixtures.Entity.Module26 - it reads the channel_id reference of Hologram.Test.Fixtures.Entity.Module28, so set that reference on the Hologram.Test.Fixtures.Entity.Module28 row via put_attribute(:channel_id, id)"

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(entity, :messages, Entity.generate_id())
      end
    end

    test "raises on a single inverse" do
      entity = Module26.new()

      expected_msg =
        ":topic is an inverse relationship in Hologram.Test.Fixtures.Entity.Module26 - it reads the channel_id reference of Hologram.Test.Fixtures.Entity.Module27, so set that reference on the Hologram.Test.Fixtures.Entity.Module27 row via put_attribute(:channel_id, id)"

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(entity, :topic, Entity.generate_id())
      end
    end

    test "raises on an inverse of a to-many" do
      entity = Module29.new()

      expected_msg =
        ":messages is an inverse relationship in Hologram.Test.Fixtures.Entity.Module29 - it reads the labels relationship of Hologram.Test.Fixtures.Entity.Module28, so record the edge on the Hologram.Test.Fixtures.Entity.Module28 row via add_relationship(:labels, id)"

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(entity, :messages, Entity.generate_id())
      end
    end

    test "raises the update refusal on a name the framework sets on a job" do
      job = JobModule1.new()

      for name <- Job.framework_field_names() do
        assert_error MisuseError, Job.framework_field_update_message(JobModule1, name), fn ->
          add_relationship(job, name, Entity.generate_id())
        end
      end

      assert_error MisuseError,
                   ":actor of Hologram.Test.Fixtures.Job.Module1 is set by the framework - an update can't change it",
                   fn -> add_relationship(job, :actor, Entity.generate_id()) end
    end

    test "raises on a to-one relationship name" do
      entity = Module3.new()

      expected_msg =
        ":c is a to-one relationship in Hologram.Test.Fixtures.Entity.Module3 - only to-many relationships hold edges - set its reference via put_attribute(:c_id, id)"

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(entity, :c, Entity.generate_id())
      end
    end

    test "raises on an attribute name" do
      entity = Module16.new()

      expected_msg =
        ":name is an attribute in Hologram.Test.Fixtures.Entity.Module16 - only to-many relationships hold edges - put it via put_attribute"

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(entity, :name, Entity.generate_id())
      end
    end

    test "raises on an unknown relationship name" do
      entity = Module3.new()

      expected_msg =
        "unknown relationship :nope in Hologram.Test.Fixtures.Entity.Module3 - known to-many relationships: :a"

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(entity, :nope, Entity.generate_id())
      end
    end

    test "raises when the entity is not an entity struct" do
      assert_error MisuseError, ~s(add_relationship takes an entity struct, got: "x"), fn ->
        add_relationship(wrap_term("x"), :a, Entity.generate_id())
      end
    end

    test "raises on an entity of another type" do
      entity = Module3.new()

      expected_msg =
        "add_relationship takes a Hologram.Test.Fixtures.Entity.Module2 for :a of Hologram.Test.Fixtures.Entity.Module3, got a Hologram.Test.Fixtures.Entity.Module16"

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(entity, :a, Module16.new())
      end
    end

    test "raises on an entity without an id" do
      entity = Module3.new()

      expected_msg =
        "add_relationship takes an entity with an id, got a Hologram.Test.Fixtures.Entity.Module2 without one"

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(entity, :a, %Module2{})
      end
    end

    test "raises on an entity whose id is not a string" do
      entity = Module3.new()
      target = %Module2{id: wrap_term(123)}

      expected_msg = "add_relationship takes an entity or an id, got: #{inspect(target)}"

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(entity, :a, target)
      end
    end

    test "raises on a struct that is not an entity" do
      entity = Module3.new()
      expected_msg = "add_relationship takes an entity or an id, got: ~D[2026-01-02]"

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(entity, :a, wrap_term(~D[2026-01-02]))
      end
    end

    test "raises when the target is neither an entity nor an id" do
      entity = Module3.new()
      expected_msg = "add_relationship takes an entity or an id, got: 123"

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(entity, :a, wrap_term(123))
      end
    end

    test "raises on a derived field" do
      expected_msg =
        ":recent_messages is a derived field of Hologram.Test.Fixtures.Entity.Module32 - it's computed from its definition, so it's read-only"

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(Module32.new(), :recent_messages, Entity.generate_id())
      end
    end
  end

  describe "condition_polarity/2" do
    test "turns the polarity around inside a none" do
      assert condition_polarity(:none, :positive) == :negative
      assert condition_polarity(:none, :negative) == :positive
    end

    test "keeps the polarity inside an any and an all" do
      assert condition_polarity(:any, :negative) == :negative
      assert condition_polarity(:all, :positive) == :positive
    end

    test "keeps a polarity that may go either way inside every quantifier" do
      assert condition_polarity(:none, :both) == :both
      assert condition_polarity(:any, :both) == :both
      assert condition_polarity(:all, :both) == :both
    end
  end

  describe "count/1" do
    test "composes with other stages" do
      query =
        Module2
        |> filter(a: true)
        |> count()

      assert query.cardinality == :count
      assert query.filter == [{:a, :==, true}]
    end

    test "marks the query as counting" do
      assert count(Module2) == %Query{cardinality: :count, entity: Module2}
    end

    test "raises when cardinality is already marked" do
      expected_msg = "cardinality is already set to :one"

      assert_error MisuseError, expected_msg, fn ->
        Module2
        |> one()
        |> count()
      end
    end
  end

  describe "decrement/3" do
    test "records a positive amount as a negative delta" do
      entity = Module10.new(count: 5)

      result = decrement(entity, :count, 2)

      assert result.__meta__ == %Metadata{attribute_ops: %{count: {:increment, -2}}}
    end

    test "subtracts from a recorded increment" do
      result =
        %{count: 5}
        |> Module10.new()
        |> increment(:count, 5)
        |> decrement(:count, 2)

      assert result.__meta__ == %Metadata{attribute_ops: %{count: {:increment, 3}}}
    end

    test "drops a delta that nets to zero" do
      result =
        %{count: 5}
        |> Module10.new()
        |> increment(:count, 2)
        |> decrement(:count, 2)

      assert result.__meta__ == %Metadata{}
    end

    test "raises on an amount that is not a positive integer" do
      entity = Module10.new(count: 5)

      assert_error MisuseError, "decrement takes a positive integer amount, got: -1", fn ->
        decrement(entity, :count, -1)
      end

      assert_error MisuseError, "decrement takes a positive integer amount, got: 0", fn ->
        decrement(entity, :count, 0)
      end

      assert_error MisuseError, "decrement takes a positive integer amount, got: 1.5", fn ->
        decrement(entity, :count, 1.5)
      end
    end

    test "raises on a non-integer attribute" do
      entity = Module10.new(count: 5)

      expected_msg =
        ":bio is a :string attribute of Hologram.Test.Fixtures.Entity.Module10 - decrement moves integer attributes only"

      assert_error MisuseError, expected_msg, fn ->
        decrement(entity, :bio, 1)
      end
    end

    test "raises on a derived field" do
      expected_msg =
        ":message_count is a derived field of Hologram.Test.Fixtures.Entity.Module32 - it's computed from its definition, so it's read-only"

      assert_error MisuseError, expected_msg, fn ->
        decrement(Module32.new(), :message_count, 1)
      end
    end

    test "raises when the struct's field holds the server-only placeholder" do
      entity =
        [balance: 5, label: "x"]
        |> Module21.new()
        |> Entity.strip_server_only()

      expected_msg =
        ":balance in Hologram.Test.Fixtures.Entity.Module21 holds %Hologram.Entity.ServerOnly{}, not a number - read the row first"

      assert_error MisuseError, expected_msg, fn ->
        decrement(entity, :balance, 1)
      end
    end
  end

  describe "delete_relationship/3" do
    test "keeps the rest of the metadata" do
      metadata = %Metadata{attribute_ops: %{c_id: {:put, "x"}}, claim: :trust}
      entity = %{Module3.new() | __meta__: metadata}
      target_id = Entity.generate_id()

      result = delete_relationship(entity, :a, target_id)

      assert result.__meta__.attribute_ops == %{c_id: {:put, "x"}}
      assert result.__meta__.claim == :trust
      assert result.__meta__.relationship_ops == %{{:a, target_id} => :delete}
    end

    test "records a delete operation for the edge" do
      entity = Module3.new()
      target_id = Entity.generate_id()

      result = delete_relationship(entity, :a, target_id)

      assert result.__meta__ == %Metadata{relationship_ops: %{{:a, target_id} => :delete}}
    end

    test "records the id of an entity" do
      entity = Module3.new()
      target = Module2.new()

      result = delete_relationship(entity, :a, target)

      assert result.__meta__ == %Metadata{relationship_ops: %{{:a, target.id} => :delete}}
    end

    test "records one operation for an entity and its id" do
      entity = Module3.new()
      target = Module2.new()

      result =
        entity
        |> add_relationship(:a, target)
        |> delete_relationship(:a, target.id)

      assert result.__meta__.relationship_ops == %{{:a, target.id} => :delete}
    end

    test "replaces an add operation recorded for the same edge" do
      target_id = Entity.generate_id()
      entity = Module3.new()

      result =
        entity
        |> add_relationship(:a, target_id)
        |> delete_relationship(:a, target_id)

      assert result.__meta__.relationship_ops == %{{:a, target_id} => :delete}
    end

    test "raises on an inverse of a to-many in its own stage's words" do
      entity = Module29.new()

      expected_msg =
        ":messages is an inverse relationship in Hologram.Test.Fixtures.Entity.Module29 - it reads the labels relationship of Hologram.Test.Fixtures.Entity.Module28, so record the edge on the Hologram.Test.Fixtures.Entity.Module28 row via delete_relationship(:labels, id)"

      assert_error MisuseError, expected_msg, fn ->
        delete_relationship(entity, :messages, Entity.generate_id())
      end
    end

    test "raises the update refusal on a name the framework sets on a job" do
      job = JobModule1.new()

      for name <- Job.framework_field_names() do
        assert_error MisuseError, Job.framework_field_update_message(JobModule1, name), fn ->
          delete_relationship(job, name, Entity.generate_id())
        end
      end

      assert_error MisuseError,
                   ":actor of Hologram.Test.Fixtures.Job.Module1 is set by the framework - an update can't change it",
                   fn -> delete_relationship(job, :actor, Entity.generate_id()) end
    end

    test "raises on a to-one relationship name" do
      entity = Module3.new()

      expected_msg =
        ":c is a to-one relationship in Hologram.Test.Fixtures.Entity.Module3 - only to-many relationships hold edges - set its reference via put_attribute(:c_id, id)"

      assert_error MisuseError, expected_msg, fn ->
        delete_relationship(entity, :c, Entity.generate_id())
      end
    end

    test "raises when the entity is not an entity struct" do
      assert_error MisuseError, ~s(delete_relationship takes an entity struct, got: "x"), fn ->
        delete_relationship(wrap_term("x"), :a, Entity.generate_id())
      end
    end

    test "raises on an entity of another type" do
      entity = Module3.new()

      expected_msg =
        "delete_relationship takes a Hologram.Test.Fixtures.Entity.Module2 for :a of Hologram.Test.Fixtures.Entity.Module3, got a Hologram.Test.Fixtures.Entity.Module16"

      assert_error MisuseError, expected_msg, fn ->
        delete_relationship(entity, :a, Module16.new())
      end
    end

    test "raises on an entity without an id" do
      entity = Module3.new()

      expected_msg =
        "delete_relationship takes an entity with an id, got a Hologram.Test.Fixtures.Entity.Module2 without one"

      assert_error MisuseError, expected_msg, fn ->
        delete_relationship(entity, :a, %Module2{})
      end
    end

    test "raises on an entity whose id is not a string" do
      entity = Module3.new()
      target = %Module2{id: wrap_term(123)}

      expected_msg = "delete_relationship takes an entity or an id, got: #{inspect(target)}"

      assert_error MisuseError, expected_msg, fn ->
        delete_relationship(entity, :a, target)
      end
    end

    test "raises on a struct that is not an entity" do
      entity = Module3.new()
      expected_msg = "delete_relationship takes an entity or an id, got: ~D[2026-01-02]"

      assert_error MisuseError, expected_msg, fn ->
        delete_relationship(entity, :a, wrap_term(~D[2026-01-02]))
      end
    end

    test "raises when the target is neither an entity nor an id" do
      entity = Module3.new()
      expected_msg = "delete_relationship takes an entity or an id, got: 123"

      assert_error MisuseError, expected_msg, fn ->
        delete_relationship(entity, :a, wrap_term(123))
      end
    end

    test "raises on a derived field" do
      expected_msg =
        ":recent_messages is a derived field of Hologram.Test.Fixtures.Entity.Module32 - it's computed from its definition, so it's read-only"

      assert_error MisuseError, expected_msg, fn ->
        delete_relationship(Module32.new(), :recent_messages, Entity.generate_id())
      end
    end
  end

  describe "filter/2" do
    test "accepts a placeholder sentinel as a bare equality value" do
      query = filter(Module2, b: %Placeholder{name: :bound})

      assert query.filter == [{:b, :==, {:placeholder, :bound}}]
    end

    test "accepts a placeholder sentinel as a membership list element" do
      query = filter(Module2, b: [%Placeholder{name: :bound}, 1])

      assert query.filter == [{:b, :in, [{:placeholder, :bound}, 1]}]
    end

    test "accepts a placeholder sentinel as a membership operand" do
      query = filter(Module2, b: {:in, %Placeholder{name: :ids}})

      assert query.filter == [{:b, :in, {:placeholder, :ids}}]
    end

    test "accepts a placeholder sentinel as a membership operator element" do
      query = filter(Module2, b: {:in, [%Placeholder{name: :bound}, 1]})

      assert query.filter == [{:b, :in, [{:placeholder, :bound}, 1]}]
    end

    test "accepts a placeholder sentinel as an end of a range" do
      placeholder = %Placeholder{name: :bound}

      pinned_first = filter(Module2, b: {:in, %Range{first: placeholder, last: 5, step: 1}})
      assert pinned_first.filter == [{:b, :>=, {:placeholder, :bound}}, {:b, :<=, 5}]

      pinned_last = filter(Module2, b: %Range{first: 1, last: placeholder, step: 1})
      assert pinned_last.filter == [{:b, :>=, 1}, {:b, :<=, {:placeholder, :bound}}]
    end

    test "accepts a placeholder sentinel as an attribute name" do
      query = filter(Module2, [{%Placeholder{name: :field}, 5}])

      assert query.filter == [{{:placeholder, :field}, :==, 5}]
    end

    test "accepts a placeholder sentinel as an attribute name with an operator" do
      query = filter(Module2, [{%Placeholder{name: :field}, {:>=, 5}}])

      assert query.filter == [{{:placeholder, :field}, :>=, 5}]
    end

    test "accepts a placeholder sentinel as an attribute name with a placeholder value" do
      query = filter(Module2, [{%Placeholder{name: :field}, %Placeholder{name: :value}}])

      assert query.filter == [{{:placeholder, :field}, :==, {:placeholder, :value}}]
    end

    # The attribute is unknown, so nothing can say whether the other one compares with it - the
    # triple records what was written, as for any placeholder-keyed predicate.
    test "accepts a placeholder sentinel as an attribute name with a bare attribute operand" do
      query = filter(Module2, [{%Placeholder{name: :field}, {:attribute, :b}}])

      assert query.filter == [{{:placeholder, :field}, :==, {:attribute, :b}}]
    end

    test "accepts a placeholder sentinel as an attribute name with an attribute operand" do
      query = filter(Module2, [{%Placeholder{name: :field}, {:<, {:attribute, :b}}}])

      assert query.filter == [{{:placeholder, :field}, :<, {:attribute, :b}}]
    end

    test "accepts a placeholder sentinel in an inequality operator tuple" do
      query = filter(Module2, c: {:!=, %Placeholder{name: :search}})

      assert query.filter == [{:c, :!=, {:placeholder, :search}}]
    end

    test "accepts a placeholder sentinel in an ordering operator tuple" do
      query = filter(Module2, b: {:>=, %Placeholder{name: :min}})

      assert query.filter == [{:b, :>=, {:placeholder, :min}}]
    end

    test "accepts a placeholder sentinel in an ordering operator tuple on a string attribute" do
      query = filter(Module2, c: {:>=, %Placeholder{name: :min}})

      assert query.filter == [{:c, :>=, {:placeholder, :min}}]
    end

    test "accepts a placeholder sentinel inside an alternative" do
      query = filter(Module2, or: [[b: %Placeholder{name: :min}], [a: true]])

      assert query.filter == [{:or, [[{:b, :==, {:placeholder, :min}}], [{:a, :==, true}]]}]
    end

    test "accepts an explicit equality operator tuple" do
      query = filter(Module2, a: {:==, true})

      assert query.filter == [{:a, :==, true}]
    end

    test "accepts nil as an inequality operand" do
      query = filter(Module2, b: {:!=, nil})

      assert query.filter == [{:b, :!=, nil}]
    end

    test "accepts nil in membership lists" do
      query = filter(Module2, b: [nil, 1])

      assert query.filter == [{:b, :in, [nil, 1]}]
    end

    test "accepts system attribute names" do
      query = filter(Module2, id: "02wSyz8E9khZO82QLJOgGt")

      assert query.filter == [{:id, :==, "02wSyz8E9khZO82QLJOgGt"}]
    end

    test "accepts to-one reference field names" do
      query = filter(Module3, c_id: "02wSyz8E9khZO82QLJOgGt")

      assert query.filter == [{:c_id, :==, "02wSyz8E9khZO82QLJOgGt"}]
    end

    test "accepts a membership list on a to-one reference field" do
      query = filter(Module3, b_id: [nil, "02wSyz8E9khZO82QLJOgGt"])

      assert query.filter == [{:b_id, :in, [nil, "02wSyz8E9khZO82QLJOgGt"]}]
    end

    test "accepts a placeholder sentinel on a to-one reference field" do
      query = filter(Module3, c_id: %Placeholder{name: :owner})

      assert query.filter == [{:c_id, :==, {:placeholder, :owner}}]
    end

    test "accumulates repeated filters on the same attribute" do
      query =
        Module2
        |> filter(b: {:>=, 3})
        |> filter(b: {:<, 10})

      assert query.filter == [{:b, :>=, 3}, {:b, :<, 10}]
    end

    test "appends a disjunction after prior predicates" do
      query =
        Module2
        |> filter(a: true)
        |> filter(or: [[b: 1], [c: "x"]])

      assert query.filter == [{:a, :==, true}, {:or, [[{:b, :==, 1}], [{:c, :==, "x"}]]}]
    end

    test "appends to an already built query term" do
      query =
        Module2
        |> filter(a: true)
        |> filter(b: 123)

      assert query == %Query{entity: Module2, filter: [{:a, :==, true}, {:b, :==, 123}]}
    end

    test "builds a membership triple for a path" do
      query = filter(Module3, [{[:b, :c], {:in, ["x", "y"]}}])

      assert query.filter == [{[:b, :c], :in, ["x", "y"]}]
    end

    test "builds a membership triple from a bare list" do
      query = filter(Module2, c: ["x", "y"])

      assert query.filter == [{:c, :in, ["x", "y"]}]
    end

    test "builds a membership triple from an operator tuple" do
      query = filter(Module2, b: {:in, [1, 2]})

      assert query.filter == [{:b, :in, [1, 2]}]
    end

    test "builds a negated membership triple" do
      query = filter(Module2, b: {:not_in, [1, 2]})

      assert query.filter == [{:b, :not_in, [1, 2]}]
    end

    test "builds a triple for a one-hop path" do
      query = filter(Module3, [{[:b, :a], true}])

      assert query.filter == [{[:b, :a], :==, true}]
    end

    test "builds a triple for a two-hop path" do
      query = filter(Module5, [{[:a, :b, :c], "x"}])

      assert query.filter == [{[:a, :b, :c], :==, "x"}]
    end

    test "builds an attribute equality triple from a bare attribute operand" do
      query = filter(Module10, count: {:attribute, :priority})

      assert query.filter == [{:count, :==, {:attribute, :priority}}]
    end

    test "builds an attribute triple between two paths" do
      query = filter(Module25, [{[:e, :ends_on], {:<, {:attribute, [:e, :starts_on]}}}])

      assert query.filter == [{[:e, :ends_on], :<, {:attribute, [:e, :starts_on]}}]
    end

    test "builds an attribute triple for a date pair" do
      query = filter(Module24, ends_on: {:<, {:attribute, :starts_on}})

      assert query.filter == [{:ends_on, :<, {:attribute, :starts_on}}]
    end

    test "builds an attribute triple for a float compared with an integer" do
      query = filter(Module10, rating: {:>, {:attribute, :count}})

      assert query.filter == [{:rating, :>, {:attribute, :count}}]
    end

    test "builds an attribute triple for a string pair" do
      query = filter(Module10, username: {:<, {:attribute, :bio}})

      assert query.filter == [{:username, :<, {:attribute, :bio}}]
    end

    test "builds an attribute triple for a system attribute operand" do
      query = filter(Module2, updated_at: {:>, {:attribute, :created_at}})

      assert query.filter == [{:updated_at, :>, {:attribute, :created_at}}]
    end

    test "builds an attribute triple for an enum pair" do
      query = filter(Module24, level: {:<, {:attribute, :priority}})

      assert query.filter == [{:level, :<, {:attribute, :priority}}]
    end

    test "builds an attribute triple for a path operand" do
      query = filter(Module3, c_id: {:attribute, [:b, :id]})

      assert query.filter == [{:c_id, :==, {:attribute, [:b, :id]}}]
    end

    test "builds an attribute triple for an integer compared with a float" do
      query = filter(Module10, count: {:<, {:attribute, :rating}})

      assert query.filter == [{:count, :<, {:attribute, :rating}}]
    end

    test "builds an attribute triple for two reference fields" do
      query = filter(Module5, a_id: {:==, {:attribute, :b_id}})

      assert query.filter == [{:a_id, :==, {:attribute, :b_id}}]
    end

    test "builds an attribute triple under each comparison operator" do
      for operator <- [:!=, :<, :<=, :==, :>, :>=] do
        query = filter(Module10, count: {operator, {:attribute, :priority}})

        assert query.filter == [{:count, operator, {:attribute, :priority}}]
      end
    end

    test "builds an inequality triple" do
      query = filter(Module2, c: {:!=, "x"})

      assert query.filter == [{:c, :!=, "x"}]
    end

    test "builds an ordering triple for a date attribute" do
      query = filter(Module4, a: {:>, ~D[2026-01-01]})

      assert query.filter == [{:a, :>, ~D[2026-01-01]}]
    end

    test "builds an ordering triple for a datetime attribute" do
      query = filter(Module4, b: {:<=, ~U[2026-01-01 12:00:00Z]})

      assert query.filter == [{:b, :<=, ~U[2026-01-01 12:00:00Z]}]
    end

    test "builds an ordering triple for a float attribute" do
      query = filter(Module4, d: {:<, 8.5})

      assert query.filter == [{:d, :<, 8.5}]
    end

    test "builds an ordering triple for a system timestamp" do
      query = filter(Module2, created_at: {:>, ~U[2026-01-01 12:00:00Z]})

      assert query.filter == [{:created_at, :>, ~U[2026-01-01 12:00:00Z]}]
    end

    # The declared `values:` list is the order, so a comparison reads it - `{:>, :x}` means every
    # value declared after :x.
    test "builds an ordering triple for an enum attribute" do
      query = filter(Module4, c: {:>, :x})

      assert query.filter == [{:c, :>, :x}]
    end

    test "builds an ordering triple for a path to an enum attribute" do
      query = filter(Module25, [{[:e, :priority], {:>=, :medium}}])

      assert query.filter == [{[:e, :priority], :>=, :medium}]
    end

    test "builds an ordering triple for a path to an integer attribute" do
      query = filter(Module3, [{[:b, :b], {:>=, 3}}])

      assert query.filter == [{[:b, :b], :>=, 3}]
    end

    test "builds an ordering triple for an integer attribute" do
      query = filter(Module2, b: {:>=, 3})

      assert query.filter == [{:b, :>=, 3}]
    end

    # The derived sort key is the order, so a comparison reads it the way `sort` does - a
    # bound names a position in the list the attribute sorts into.
    test "builds an ordering triple for a string attribute" do
      query = filter(Module2, c: {:>=, "x"})

      assert query.filter == [{:c, :>=, "x"}]
    end

    test "builds an ordering triple for a time attribute" do
      query = filter(Module22, opens_at: {:>, ~T[11:00:00]})

      assert query.filter == [{:opens_at, :>, ~T[11:00:00]}]
    end

    test "builds conjunction triples from a list of operator tuples" do
      query = filter(Module2, b: [{:>=, 3}, {:<, 10}])

      assert query.filter == [{:b, :>=, 3}, {:b, :<, 10}]
    end

    test "expands a range inside an alternative into its two bounds" do
      query = filter(Module2, or: [[b: 1..3], [a: true]])

      assert query.filter == [{:or, [[{:b, :>=, 1}, {:b, :<=, 3}], [{:a, :==, true}]]}]
    end

    test "expands a range on a path into its two bounds" do
      query = filter(Module3, [{[:b, :b], 1..3}])

      assert query.filter == [{[:b, :b], :>=, 1}, {[:b, :b], :<=, 3}]
    end

    test "expands a range passed to the membership operator" do
      query = filter(Module2, b: {:in, 3..10})

      assert query.filter == [{:b, :>=, 3}, {:b, :<=, 10}]
    end

    test "expands an integer range into inclusive bound triples" do
      query = filter(Module2, b: 3..10)

      assert query.filter == [{:b, :>=, 3}, {:b, :<=, 10}]
    end

    test "keeps predicates in the given order" do
      query = filter(Module2, c: "abc", a: false)

      assert query.filter == [{:c, :==, "abc"}, {:a, :==, false}]
    end

    test "nests a disjunction inside an alternative" do
      query = filter(Module2, or: [[a: true, or: [[b: 1], [b: 2]]], [c: "x"]])

      assert query.filter == [
               {:or,
                [
                  [{:a, :==, true}, {:or, [[{:b, :==, 1}], [{:b, :==, 2}]]}],
                  [{:c, :==, "x"}]
                ]}
             ]
    end

    test "reads an or entry as a disjunction of its alternatives" do
      query = filter(Module2, or: [[a: true], [b: {:>=, 3}, c: "x"]])

      assert query.filter == [{:or, [[{:a, :==, true}], [{:b, :>=, 3}, {:c, :==, "x"}]]}]
    end

    test "starts a query term from an entity type module" do
      assert filter(Module2, a: true) == %Query{entity: Module2, filter: [{:a, :==, true}]}
    end

    test "treats nil as a regular equality value" do
      query = filter(Module2, b: nil)

      assert query.filter == [{:b, :==, nil}]
    end

    test "raises on a comparison against a value the enum does not declare" do
      expected_msg =
        ":z is not a value of attribute :c in Hologram.Test.Fixtures.Entity.Module4 - the values are [:x, :y]"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module4, c: {:>, :z})
      end
    end

    test "raises on a comparison against a value the enum a path ends at does not declare" do
      expected_msg =
        ":urgent is not a value of attribute e.priority in Hologram.Test.Fixtures.Entity.Module25 - the values are [:low, :medium, :high]"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module25, [{[:e, :priority], {:>=, :urgent}}])
      end
    end

    test "raises on a descending range" do
      expected_msg =
        "stepped range 10..3//-1 for attribute :b is not supported - membership ranges use step 1"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: 10..3//-1)
      end
    end

    test "raises on a disjunction with no alternatives" do
      expected_msg = "a disjunction takes a list of at least two predicate lists, got: []"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, or: [])
      end
    end

    test "raises on a disjunction with one alternative" do
      expected_msg =
        "a disjunction takes a list of at least two predicate lists, got: [[a: true]]"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, or: [[a: true]])
      end
    end

    test "raises on a list operand for an equality operator" do
      expected_msg = "invalid operand [1, 2] for operator :== on attribute :b"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:==, [1, 2]})
      end
    end

    test "raises on a membership list holding an operator tuple" do
      expected_msg =
        "invalid membership list element {:>=, 3} for attribute :b - membership lists hold plain values"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:in, [1, {:>=, 3}]})
      end
    end

    test "raises on a mixed filter list" do
      expected_msg =
        "invalid filter list [1, {:>=, 3}] for attribute :b - use either a membership list of plain values or a list of operator tuples"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: [1, {:>=, 3}])
      end
    end

    test "raises on a nil ordering operand" do
      expected_msg = "invalid operand nil for operator :>= on attribute :b"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:>=, nil})
      end
    end

    test "raises on a map shaped like a query term" do
      term = Map.from_struct(%Query{entity: Module2})

      expected_msg =
        ~s(#{inspect(term)} is not an entity type module or a query term - a query starts from a module with the "use Hologram.Entity" directive)

      assert_error MisuseError, expected_msg, fn ->
        filter(term, a: true)
      end
    end

    test "raises on a non-entity module query" do
      expected_msg =
        ~s(String is not an entity type module or a query term - a query starts from a module with the "use Hologram.Entity" directive)

      assert_error MisuseError, expected_msg, fn ->
        filter(String, a: true)
      end
    end

    test "raises on a non-list membership operand" do
      expected_msg = "operator :in on attribute :b requires a list operand, got: 5"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:in, 5})
      end
    end

    test "raises on a non-module query" do
      expected_msg =
        ~s(123 is not an entity type module or a query term - a query starts from a module with the "use Hologram.Entity" directive)

      assert_error MisuseError, expected_msg, fn ->
        filter(123, a: true)
      end
    end

    test "raises on a one-element list as a predicate name" do
      expected_msg =
        "filter predicates must be a list of name and value pairs - a name being an attribute or a path - got: [{[:a], true}]"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [{[:a], true}])
      end
    end

    test "raises on a one-element list as an attribute operand" do
      expected_msg =
        "invalid attribute operand {:attribute, [:b]} - an attribute is named by an atom, and a path by a list of two or more atoms"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, c: {:attribute, [:b]})
      end
    end

    test "raises on a path and an attribute of different types" do
      expected_msg =
        "operator :== compares attribute :c_id with attribute b.c in Hologram.Test.Fixtures.Entity.Module3, which have different types (:id and :string) - two attributes compare when they have the same type, or when one widens to the other (:integer to :float)"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, c_id: {:attribute, [:b, :c]})
      end
    end

    test "raises on a path compared with itself" do
      expected_msg =
        "operator :< compares attribute b.b in Hologram.Test.Fixtures.Entity.Module3 with itself"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [{[:b, :b], {:<, {:attribute, [:b, :b]}}}])
      end
    end

    test "raises on a path through an inverse relationship" do
      expected_msg =
        ":messages is an inverse relationship in Hologram.Test.Fixtures.Entity.Module26 - a path in a condition goes through to-one relationships that hold their reference"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, [{[:messages, :body], "x"}])
      end
    end

    test "raises on a path reaching an inverse relationship on a later hop" do
      expected_msg =
        ":messages is an inverse relationship in Hologram.Test.Fixtures.Entity.Module26 - a path in a condition goes through to-one relationships that hold their reference"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module28, [{[:channel, :messages, :body], "x"}])
      end
    end

    test "raises on an attribute operand reading a path through an inverse relationship" do
      expected_msg =
        ":messages is an inverse relationship in Hologram.Test.Fixtures.Entity.Module26 - a path in a condition goes through to-one relationships that hold their reference"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, [{:name, {:==, {:attribute, [:messages, :body]}}}])
      end
    end

    test "raises on a path through a single inverse" do
      expected_msg =
        ":topic is an inverse relationship in Hologram.Test.Fixtures.Entity.Module26 - a path in a condition goes through to-one relationships that hold their reference"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, [{[:topic, :summary], "x"}])
      end
    end

    test "raises on a path through a to-many relationship" do
      expected_msg =
        ":a is a to-many relationship in Hologram.Test.Fixtures.Entity.Module3 - a path in a condition goes through to-one relationships only"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [{[:a, :c], "x"}])
      end
    end

    test "raises on a path through an attribute" do
      expected_msg =
        ":c is an attribute in Hologram.Test.Fixtures.Entity.Module2 - a path goes through relationships, and only its last name is an attribute"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [{[:c, :x], 1}])
      end
    end

    test "raises on a path through an unknown relationship" do
      expected_msg =
        "unknown relationship :x in Hologram.Test.Fixtures.Entity.Module3 - known relationships: :a, :b, :c"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [{[:x, :a], true}])
      end
    end

    test "raises on a path through an unknown relationship on a later hop" do
      expected_msg =
        "unknown relationship :x in Hologram.Test.Fixtures.Entity.Module3 - known relationships: :a, :b, :c"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module5, [{[:a, :x, :c], "x"}])
      end
    end

    test "raises on a path to a relationship" do
      expected_msg =
        ":b is a relationship in Hologram.Test.Fixtures.Entity.Module3 - only attributes can be filtered - filter its reference via :b_id"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module5, [{[:a, :b], nil}])
      end
    end

    test "raises on a path to an unknown attribute" do
      expected_msg =
        "unknown attribute :x in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [{[:b, :x], 1}])
      end
    end

    test "raises on a predicate naming a to-one relationship" do
      expected_msg =
        ":c is a relationship in Hologram.Test.Fixtures.Entity.Module3 - only attributes can be filtered - filter its reference via :c_id"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, c: "02wSyz8E9khZO82QLJOgGt")
      end
    end

    test "raises on a predicate naming an inverse relationship" do
      expected_msg =
        ":messages is a relationship in Hologram.Test.Fixtures.Entity.Module26 - only attributes can be filtered"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, messages: "02wSyz8E9khZO82QLJOgGt")
      end
    end

    test "raises on a predicate naming a to-many relationship" do
      expected_msg =
        ":a is a relationship in Hologram.Test.Fixtures.Entity.Module3 - only attributes can be filtered"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, a: "02wSyz8E9khZO82QLJOgGt")
      end
    end

    test "raises on an ordering comparison on a to-one reference field" do
      expected_msg =
        "operator :>= requires an orderable attribute - attribute :c_id in Hologram.Test.Fixtures.Entity.Module3 has type :id, and boolean, id and uuid attributes have no order to compare by"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, c_id: {:>=, "02wSyz8E9khZO82QLJOgGt"})
      end
    end

    test "raises on a predicate naming an unknown attribute" do
      expected_msg =
        "unknown attribute :x in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, x: 1)
      end
    end

    test "raises on an unknown attribute listing to-one reference fields among the known names" do
      expected_msg =
        "unknown attribute :x in Hologram.Test.Fixtures.Entity.Module3 - known attributes: :b_id, :c_id, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, x: 1)
      end
    end

    test "raises on a range inside a membership operand" do
      expected_msg =
        "invalid membership list element 1..3 for attribute :b - membership lists hold plain values"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:in, [1..3, 5]})
      end
    end

    test "raises on a range with a placeholder end on a non-integer attribute" do
      expected_msg =
        "range ^first..^(...) requires an integer attribute - attribute :d in Hologram.Test.Fixtures.Entity.Module4 has type :float"

      range = %Range{
        first: %Placeholder{name: :first},
        last: %Placeholder{name: :pinned},
        step: 1
      }

      assert_error MisuseError, expected_msg, fn -> filter(Module4, d: {:in, range}) end
    end

    test "raises on a range on a non-integer attribute" do
      expected_msg =
        "range 3..10 requires an integer attribute - attribute :d in Hologram.Test.Fixtures.Entity.Module4 has type :float"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module4, d: 3..10)
      end
    end

    test "raises on a range operand for an equality operator" do
      expected_msg = "invalid operand 1..5 for operator :== on attribute :b"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:==, 1..5})
      end
    end

    test "raises on a range operand for an ordering comparison" do
      expected_msg = "invalid operand 1..5 for operator :> on attribute :b"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:>, 1..5})
      end
    end

    test "raises on a relationship as an attribute operand" do
      expected_msg =
        ":c is a relationship in Hologram.Test.Fixtures.Entity.Module3 - only attributes can be filtered - filter its reference via :c_id"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, b_id: {:==, {:attribute, :c}})
      end
    end

    test "raises on a stepped range" do
      expected_msg =
        "stepped range 3..10//2 for attribute :b is not supported - membership ranges use step 1"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: 3..10//2)
      end
    end

    test "raises on an alternative that is not a list of name and value pairs" do
      expected_msg =
        "an alternative of a disjunction is a non-empty list of name and value pairs, got: [1]"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, or: [[a: true], [1]])
      end
    end

    test "raises on an attribute compared with itself" do
      expected_msg =
        "operator :< compares attribute :count in Hologram.Test.Fixtures.Entity.Module10 with itself"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module10, count: {:<, {:attribute, :count}})
      end
    end

    test "raises on an attribute operand for a membership operator" do
      expected_msg =
        "operator :in on attribute :count requires a list operand, got: {:attribute, :priority}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module10, count: {:in, {:attribute, :priority}})
      end
    end

    test "raises on an attribute pair of different types" do
      expected_msg =
        "operator :< compares attribute :released_on with attribute :held_at in Hologram.Test.Fixtures.Entity.Module10, which have different types (:date and :datetime) - two attributes compare when they have the same type, or when one widens to the other (:integer to :float)"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module10, released_on: {:<, {:attribute, :held_at}})
      end
    end

    test "raises on an empty alternative" do
      expected_msg =
        "an alternative of a disjunction is a non-empty list of name and value pairs, got: []"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, or: [[a: true], []])
      end
    end

    test "raises on an empty filter list" do
      expected_msg = "filter list for attribute :b must not be empty"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: [])
      end
    end

    test "raises on an empty membership list" do
      expected_msg = "membership list for attribute :b must not be empty"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:in, []})
      end
    end

    test "raises on an empty range" do
      expected_msg = "range 5..3//1 for attribute :b is empty - it would match nothing"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: 5..3//1)
      end
    end

    test "raises on an enum pair declaring different values" do
      expected_msg =
        "operator :== compares attribute :level with attribute :tier in Hologram.Test.Fixtures.Entity.Module24, which declare different values ([:low, :medium, :high] and [:low, :high]) - two enum attributes compare only when they declare the same values in the same order"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module24, level: {:==, {:attribute, :tier}})
      end
    end

    test "raises on an invalid tuple filter value" do
      expected_msg = "invalid filter value {1, 2, 3} for attribute :b"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {1, 2, 3})
      end
    end

    # The shape decides, not the name, so an or entry holding anything but predicate lists is read
    # as an attribute named or - which this entity type does not declare.
    test "raises on an or entry whose value is not a list of lists as an unknown attribute" do
      expected_msg =
        "unknown attribute :or in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, or: true)
      end
    end

    test "raises on an ordering comparison between reference fields" do
      expected_msg =
        "operator :< requires an orderable attribute - attribute :a_id in Hologram.Test.Fixtures.Entity.Module5 has type :id, and boolean, id and uuid attributes have no order to compare by"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module5, a_id: {:<, {:attribute, :b_id}})
      end
    end

    test "raises on an ordering comparison on a path to a boolean attribute" do
      expected_msg =
        "operator :> requires an orderable attribute - attribute b.a in Hologram.Test.Fixtures.Entity.Module3 has type :boolean, and boolean, id and uuid attributes have no order to compare by"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [{[:b, :a], {:>, true}}])
      end
    end

    test "raises on an ordering comparison on the id attribute" do
      expected_msg =
        "operator :< requires an orderable attribute - attribute :id in Hologram.Test.Fixtures.Entity.Module2 has type :id, and boolean, id and uuid attributes have no order to compare by"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, id: {:<, "02wSyz8E9khZO82QLJOgGt"})
      end
    end

    test "raises on an unknown attribute inside an alternative" do
      expected_msg =
        "unknown attribute :x in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, or: [[x: 1], [a: true]])
      end
    end

    test "raises on an unknown attribute operand" do
      expected_msg =
        "unknown attribute :x in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:==, {:attribute, :x}})
      end
    end

    test "raises on an unknown operator" do
      expected_msg =
        "unknown operator :like in the filter predicate for attribute :b - supported operators: :!=, :<, :<=, :==, :>, :>=, :contains, :in, :not_in, :starts_with"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:like, "x"})
      end
    end

    test "raises on an unknown operator with a placeholder operand" do
      expected_msg =
        "unknown operator :like in the filter predicate for attribute :b - supported operators: :!=, :<, :<=, :==, :>, :>=, :contains, :in, :not_in, :starts_with"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:like, %Placeholder{name: :x}})
      end
    end

    test "raises on predicates that are not a list of name and value pairs" do
      expected_msg =
        "filter predicates must be a list of name and value pairs - a name being an attribute or a path - got: [:a]"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [:a])
      end
    end
  end

  # The acting user is a value only a policy condition names, so a filter refuses the actor leaf
  # user_id() lowers to wherever it sits - pinned in, since a written user_id() never lowers in a
  # filter.
  describe "filter/2 - the acting user" do
    test "raises on the actor as a value" do
      assert_actor_refused(c_id: {:actor})
    end

    test "raises on the actor under an equality operator" do
      assert_actor_refused(c_id: {:==, {:actor}})
      assert_actor_refused(c_id: {:!=, {:actor}})
    end

    test "raises on the actor compared with a path" do
      assert_actor_refused([{[:b, :id], {:actor}}])
    end

    test "raises on the actor in an alternative" do
      assert_actor_refused(or: [[c_id: {:actor}], [b_id: nil]])
    end

    test "raises on the actor in a quantifier's condition" do
      assert_actor_refused(any: {[:a], [id: {:actor}]})
    end

    # The refusal comes before the check of what the actor is compared with.
    test "raises on the actor compared with an attribute that isn't a uuid" do
      assert_actor_refused([{[:b, :c], {:actor}}])
    end

    test "raises on the actor in a membership list" do
      assert_actor_refused(c_id: {:in, [{:actor}]})
    end

    test "raises on the actor under a placeholder name" do
      assert_actor_refused([{%Placeholder{name: :name}, {:actor}}])
    end

    # A derived field's query can't pin the acting user's id, so the fix a filter's refusal gives
    # would be refused too.
    test "raises on the actor in a derived field's query" do
      expected_msg =
        "a derived field's query can't name the acting user - only a policy condition can, got: [position: {:actor}] - a derived value is the same whoever reads it"

      assert_error MisuseError, expected_msg, fn ->
        Module28
        |> sourced([:channel, :messages])
        |> filter(position: {:actor})
      end
    end

    # logged_in() never lowers in a filter, and filterable_predicates? refuses its entry first.
    test "raises on logged_in() as predicates that are not name and value pairs" do
      expected_msg =
        "filter predicates must be a list of name and value pairs - a name being an attribute or a path - got: [{:logged_in}]"

      assert_error MisuseError, expected_msg, fn -> filter(Module3, [{:logged_in}]) end
    end
  end

  describe "filter/2 - derived fields" do
    test "compares a derived value" do
      query = filter(Module32, message_count: {:>, 3})

      assert query.filter == [{:message_count, :>, 3}]
    end

    test "compares an attribute with a derived value" do
      query = filter(Module33, position: {:<, {:attribute, :later_count}})

      assert query.filter == [{:position, :<, {:attribute, :later_count}}]
    end

    test "compares a derived value at the end of a path" do
      query = filter(Module33, [{[:channel, :message_count], {:>, 3}}])

      assert query.filter == [{[:channel, :message_count], :>, 3}]
    end

    test "compares a derived enum by its declared values" do
      query = filter(Module33, tier: {:>, :low})

      assert query.filter == [{:tier, :>, :low}]
    end

    test "raises on a value a derived enum does not declare" do
      expected_msg =
        ":mid is not a value of attribute :tier in Hologram.Test.Fixtures.Entity.Module33 - the values are [:low, :high]"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module33, tier: {:>, :mid})
      end
    end

    test "compares a derived string for equality" do
      query = filter(Module33, channel_name: "general")

      assert query.filter == [{:channel_name, :==, "general"}]
    end

    test "raises on an ordering comparison of a derived string" do
      expected_msg =
        "operator :> requires an orderable attribute - :channel_name in Hologram.Test.Fixtures.Entity.Module33 is a derived string, and a string compares by the sort key stored with it, which a computed string has none of"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module33, channel_name: {:>, "a"})
      end
    end

    test "raises on an ordering comparison with a derived string" do
      expected_msg =
        "operator :> requires an orderable attribute - :channel_name in Hologram.Test.Fixtures.Entity.Module33 is a derived string, and a string compares by the sort key stored with it, which a computed string has none of"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module33, body: {:>, {:attribute, :channel_name}})
      end
    end

    test "raises on a search of a derived string" do
      expected_msg =
        "operator :contains requires a stored string - :channel_name in Hologram.Test.Fixtures.Entity.Module33 is a derived string, and a search reads the forms stored with a string"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module33, channel_name: {:contains, "gen"})
      end
    end

    test "raises on a search for a derived string" do
      expected_msg =
        "operator :contains requires a stored string - :channel_name in Hologram.Test.Fixtures.Entity.Module33 is a derived string, and a search reads the forms stored with a string"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module33, body: {:contains, {:attribute, :channel_name}})
      end
    end

    test "raises on a derived field holding one row" do
      expected_msg =
        ":first_message is a derived field holding one row in Hologram.Test.Fixtures.Entity.Module32 - only attributes can be filtered"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module32, first_message: nil)
      end
    end

    test "raises on a derived field holding a set" do
      expected_msg =
        ":recent_messages is a derived field holding a set of rows in Hologram.Test.Fixtures.Entity.Module32 - only attributes can be filtered"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module32, recent_messages: nil)
      end
    end

    test "raises on a path through a derived field" do
      expected_msg =
        ":first_message is a derived field in Hologram.Test.Fixtures.Entity.Module32 - a path in a condition goes through to-one relationships that hold their reference"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module32, [{[:first_message, :body], "hi"}])
      end
    end

    test "compares a derived value inside a quantifier's condition" do
      query = filter(Module32, any: {[:messages], [later_count: {:>, 2}]})

      assert query.filter == [{:any, {[:messages], [{:later_count, :>, 2}]}}]
    end

    test "compares with a derived value of the row above inside a quantifier's condition" do
      query =
        filter(Module32,
          any: {[:messages], [later_count: {:<, {:attribute, {:outer, 1, :message_count}}}]}
        )

      assert query.filter == [
               {:any,
                {[:messages], [{:later_count, :<, {:attribute, {:outer, 1, :message_count}}}]}}
             ]
    end

    test "quantifies over a derived set" do
      query = filter(Module32, any: {[:recent_messages], [body: "hi"]})

      assert query.filter == [{:any, {[:recent_messages], [{:body, :==, "hi"}]}}]
    end

    test "quantifies over a derived set through a to-one" do
      query = filter(Module33, none: {[:channel, :recent_messages], []})

      assert query.filter == [{:none, {[:channel, :recent_messages], []}}]
    end

    test "raises on a quantifier over a derived field holding one row" do
      expected_msg =
        ":first_message is a derived field holding one row in Hologram.Test.Fixtures.Entity.Module32 - any, none and all ask about the rows of a set"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module32, any: {[:first_message], []})
      end
    end

    test "raises on a quantifier over a derived value" do
      expected_msg =
        ":message_count is a derived field holding a :integer value in Hologram.Test.Fixtures.Entity.Module32 - any, none and all ask about the rows of a set"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module32, any: {[:message_count], []})
      end
    end

    test "raises on a quantifier's source through a derived field" do
      expected_msg =
        ":first_message is a derived field in Hologram.Test.Fixtures.Entity.Module32 - a quantifier's source goes through relationships, with a derived set only at its end"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module32, any: {[:first_message, :channel], []})
      end
    end
  end

  describe "filter/2 - quantifiers" do
    test "quantifies over an inverse of a to-one" do
      query = filter(Module26, any: {[:messages], [body: "hi"]})

      assert query.filter == [{:any, {[:messages], [{:body, :==, "hi"}]}}]
    end

    test "quantifies over a stored to-many" do
      query = filter(Module28, any: {[:labels], [name: "urgent"]})

      assert query.filter == [{:any, {[:labels], [{:name, :==, "urgent"}]}}]
    end

    test "quantifies over an inverse of a to-many" do
      query = filter(Module29, any: {[:messages], [body: "hi"]})

      assert query.filter == [{:any, {[:messages], [{:body, :==, "hi"}]}}]
    end

    test "quantifies with no condition" do
      query = filter(Module26, any: {[:messages], []})

      assert query.filter == [{:any, {[:messages], []}}]
    end

    test "quantifies with none" do
      query = filter(Module26, none: {[:messages], [body: "hi"]})

      assert query.filter == [{:none, {[:messages], [{:body, :==, "hi"}]}}]
    end

    test "quantifies with all" do
      query = filter(Module26, all: {[:messages], [position: {:>, 1}]})

      assert query.filter == [{:all, {[:messages], [{:position, :>, 1}]}}]
    end

    test "quantifies over a set reached through a to-one" do
      query = filter(Module28, any: {[:channel, :messages], [body: "hi"]})

      assert query.filter == [{:any, {[:channel, :messages], [{:body, :==, "hi"}]}}]
    end

    test "quantifies inside a quantifier's condition, over the related row's set" do
      query = filter(Module26, any: {[:messages], [any: {[:labels], [name: "urgent"]}]})

      assert query.filter == [
               {:any, {[:messages], [{:any, {[:labels], [{:name, :==, "urgent"}]}}]}}
             ]
    end

    test "reads a path of the related row" do
      query = filter(Module26, any: {[:messages], [{[:channel, :name], "general"}]})

      assert query.filter == [{:any, {[:messages], [{[:channel, :name], :==, "general"}]}}]
    end

    test "reads an attribute of the row above on the left" do
      query = filter(Module26, any: {[:messages], [{{:outer, 1, :name}, "general"}]})

      assert query.filter == [{:any, {[:messages], [{{:outer, 1, :name}, :==, "general"}]}}]
    end

    test "reads a path of the row above" do
      query = filter(Module28, any: {[:labels], [{{:outer, 1, [:channel, :name]}, "general"}]})

      assert query.filter == [
               {:any, {[:labels], [{{:outer, 1, [:channel, :name]}, :==, "general"}]}}
             ]
    end

    test "compares an attribute with the same attribute of the row above" do
      query =
        filter(Module28,
          any: {[:channel, :messages], [position: {:>, {:attribute, {:outer, 1, :position}}}]}
        )

      assert query.filter == [
               {:any,
                {[:channel, :messages], [{:position, :>, {:attribute, {:outer, 1, :position}}}]}}
             ]
    end

    test "compares two enums of two rows declaring the same values" do
      query =
        filter(Module31, any: {[:items], [priority: {:>=, {:attribute, {:outer, 1, :floor}}}]})

      assert query.filter == [
               {:any, {[:items], [{:priority, :>=, {:attribute, {:outer, 1, :floor}}}]}}
             ]
    end

    test "reads a set of the row above, counting levels by nesting inside it" do
      query =
        filter(Module28,
          any: {[:labels], [any: {{:outer, 1, [:labels]}, [{{:outer, 2, :body}, "x"}]}]}
        )

      assert query.filter == [
               {:any,
                {[:labels], [{:any, {{:outer, 1, [:labels]}, [{{:outer, 2, :body}, :==, "x"}]}}]}}
             ]
    end

    test "reads the queried row two quantifiers out" do
      query =
        filter(Module26,
          any: {[:messages], [any: {[:labels], [name: {:attribute, {:outer, 2, :name}}]}]}
        )

      assert query.filter == [
               {:any,
                {[:messages],
                 [{:any, {[:labels], [{:name, :==, {:attribute, {:outer, 2, :name}}}]}}]}}
             ]
    end

    test "takes a quantifier as an alternative of a disjunction" do
      query = filter(Module26, or: [[name: "general"], [any: {[:messages], []}]])

      assert query.filter == [{:or, [[{:name, :==, "general"}], [{:any, {[:messages], []}}]]}]
    end

    test "keeps an attribute named like a quantifier an attribute" do
      defmodule AnyAttributeFixture do
        use Hologram.Entity

        attribute :any, :boolean, default: false
      end

      query = filter(AnyAttributeFixture, any: true, any: {:!=, false})

      assert query.filter == [{:any, :==, true}, {:any, :!=, false}]
    end

    test "raises on a source ending at a to-one relationship" do
      expected_msg =
        ":channel is a to-one relationship in Hologram.Test.Fixtures.Entity.Module28 - any, none and all ask about the rows of a to-many relationship - compare the related row through a path: channel.<attribute>"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module28, any: {[:channel], []})
      end
    end

    test "raises on a source ending at a single inverse" do
      expected_msg =
        ":topic is an inverse relationship holding one row in Hologram.Test.Fixtures.Entity.Module26 - any, none and all ask about the rows of a to-many relationship"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[:topic], []})
      end
    end

    test "takes a source going through a to-many relationship" do
      query = filter(Module28, any: {[:labels, :messages], [body: "hi"]})

      assert query.filter == [any: {[:labels, :messages], [{:body, :==, "hi"}]}]
    end

    test "takes a source going through an inverse relationship holding one row" do
      query = filter(Module26, any: {[:topic, :channel, :messages], [body: "hi"]})

      assert query.filter == [any: {[:topic, :channel, :messages], [{:body, :==, "hi"}]}]
    end

    test "takes a source through a set read on the row above" do
      query =
        filter(Module26,
          any: {[:messages], [any: {{:outer, 1, [:messages, :labels]}, [name: "u"]}]}
        )

      assert query.filter == [
               any: {[:messages], [any: {{:outer, 1, [:messages, :labels]}, [{:name, :==, "u"}]}]}
             ]
    end

    test "takes a source going through an inverse relationship" do
      query = filter(Module26, any: {[:messages, :labels], [name: "urgent"]})

      assert query.filter == [any: {[:messages, :labels], [{:name, :==, "urgent"}]}]
    end

    test "raises on a source going through an attribute" do
      expected_msg =
        ":body is an attribute in Hologram.Test.Fixtures.Entity.Module28 - a quantifier's source names relationships"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module28, any: {[:body, :messages], []})
      end
    end

    test "raises on a source going through an unknown relationship" do
      expected_msg =
        "unknown relationship :thread in Hologram.Test.Fixtures.Entity.Module28 - known relationships: :channel, :labels"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module28, any: {[:thread, :messages], []})
      end
    end

    test "raises on a source naming an attribute" do
      expected_msg =
        ":name is an attribute in Hologram.Test.Fixtures.Entity.Module26 - a quantifier's source names relationships"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[:name], []})
      end
    end

    test "raises on a source naming an unknown relationship" do
      expected_msg =
        "unknown relationship :posts in Hologram.Test.Fixtures.Entity.Module26 - known relationships: :messages, :topic"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[:posts], []})
      end
    end

    test "raises on an empty source" do
      expected_msg =
        "a quantifier's source is a list of relationship names, or {:outer, levels, list}, got: []"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[], []})
      end
    end

    test "raises on a source holding something other than relationship names" do
      expected_msg =
        ~s(a quantifier's source is a list of relationship names, or {:outer, levels, list}, got: ["messages"])

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {["messages"], []})
      end
    end

    test "raises on a source the related row does not declare, naming the related type" do
      expected_msg =
        "unknown relationship :topic in Hologram.Test.Fixtures.Entity.Module28 - known relationships: :channel, :labels"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[:messages], [any: {[:topic], []}]})
      end
    end

    test "raises on all with no condition" do
      expected_msg =
        "all takes a condition - all over no condition says nothing, got: {[:messages], []}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, all: {[:messages], []})
      end
    end

    test "raises on a condition that is not a list of name and value pairs" do
      expected_msg = "a quantifier's condition is a list of name and value pairs, got: [:body]"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[:messages], [:body]})
      end
    end

    test "raises on an unknown attribute of the related row" do
      expected_msg =
        "unknown attribute :title in Hologram.Test.Fixtures.Entity.Module28 - known attributes: :body, :channel_id, :created_at, :id, :position, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[:messages], [title: "x"]})
      end
    end

    test "raises on an attribute of the related row compared with itself" do
      expected_msg =
        "operator :== compares attribute :name in Hologram.Test.Fixtures.Entity.Module29 with itself"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module28, any: {[:labels], [name: {:attribute, :name}]})
      end
    end

    test "raises on an attribute of the row above compared with itself" do
      expected_msg =
        "operator :== compares attribute :name in Hologram.Test.Fixtures.Entity.Module26 with itself"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26,
          any: {[:messages], [{{:outer, 1, :name}, {:attribute, {:outer, 1, :name}}}]}
        )
      end
    end

    test "raises on attributes of two rows having different types" do
      expected_msg =
        "operator :== compares attribute :name in Hologram.Test.Fixtures.Entity.Module29 with attribute :position in Hologram.Test.Fixtures.Entity.Module28, which have different types (:string and :integer) - two attributes compare when they have the same type, or when one widens to the other (:integer to :float)"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module28, any: {[:labels], [name: {:attribute, {:outer, 1, :position}}]})
      end
    end

    test "raises on enums of two rows declaring different values" do
      expected_msg =
        "operator :>= compares attribute :priority in Hologram.Test.Fixtures.Entity.Module17 with attribute :tier in Hologram.Test.Fixtures.Entity.Module31, which declare different values ([:low, :medium, :high] and [:low, :high]) - two enum attributes compare only when they declare the same values in the same order"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module31, any: {[:items], [priority: {:>=, {:attribute, {:outer, 1, :tier}}}]})
      end
    end

    test "raises on an unknown attribute of the row above" do
      expected_msg =
        "unknown attribute :title in Hologram.Test.Fixtures.Entity.Module26 - known attributes: :created_at, :id, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[:messages], [{{:outer, 1, :title}, "x"}]})
      end
    end

    test "raises on a name of a row above outside any quantifier" do
      expected_msg =
        "{:outer, 1, :name} names no row above the condition it stands in, which has no row above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, [{{:outer, 1, :name}, "general"}])
      end
    end

    test "raises on a name of a row above reaching past the queried row" do
      expected_msg =
        "{:outer, 2, :name} names no row above the condition it stands in, which has 1 row above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[:messages], [{{:outer, 2, :name}, "general"}]})
      end
    end

    test "raises on a key naming a row zero levels out" do
      expected_msg =
        "{:outer, 0, :name} names no row above the condition it stands in, which has 1 row above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[:messages], [{{:outer, 0, :name}, "x"}]})
      end
    end

    test "raises on a malformed attribute operand of a row above, quoting it as written" do
      expected_msg =
        ~s(invalid attribute operand {:attribute, {:outer, 1, "name"}} - an attribute is named by an atom, and a path by a list of two or more atoms)

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[:messages], [body: {:attribute, {:outer, 1, "name"}}]})
      end
    end

    test "raises on a source of a row above naming no relationship" do
      expected_msg =
        "a quantifier's source is a list of relationship names, or {:outer, levels, list}, got: {:outer, 1, []}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[:messages], [any: {{:outer, 1, []}, []}]})
      end
    end

    test "raises on a name of a row zero levels out" do
      expected_msg =
        "{:outer, 0, :name} names no row above the condition it stands in, which has 1 row above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[:messages], [body: {:attribute, {:outer, 0, :name}}]})
      end
    end

    test "raises on a source of a row above reaching past the queried row" do
      expected_msg =
        "{:outer, 2, [:messages]} names no row above the condition it stands in, which has 1 row above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module26, any: {[:messages], [any: {{:outer, 2, [:messages]}, []}]})
      end
    end
  end

  describe "filter/2 - row fields" do
    test "compares with a field of the owning row as a bare equality" do
      query =
        Module28
        |> sourced([:channel, :messages])
        |> filter(position: %RowField{owner: Module28, name: :position})

      assert query.filter == [{:position, :==, {:attribute, {:outer, 1, :position}}}]
    end

    test "compares with a field of the owning row under an operator" do
      query =
        Module28
        |> sourced([:channel, :messages])
        |> filter(position: {:>, %RowField{owner: Module28, name: :position}})

      assert query.filter == [{:position, :>, {:attribute, {:outer, 1, :position}}}]
    end

    test "compares with a path of the owning row" do
      query =
        Module28
        |> sourced([:channel, :messages])
        |> filter(body: %RowField{owner: Module28, name: [:channel, :name]})

      assert query.filter == [{:body, :==, {:attribute, {:outer, 1, [:channel, :name]}}}]
    end

    test "searches for a field of the owning row" do
      query =
        Module26
        |> sourced([:messages])
        |> filter(body: {:starts_with, %RowField{owner: Module26, name: :name}})

      assert query.filter == [{:body, :starts_with, {:attribute, {:outer, 1, :name}}}]
    end

    test "searches exactly for a field of the owning row" do
      query =
        Module26
        |> sourced([:messages])
        |> filter(body: {:starts_with, %RowField{owner: Module26, name: :name}, mode: :exact})

      assert query.filter == [{:body, :starts_with_exact, {:attribute, {:outer, 1, :name}}}]
    end

    test "reads the owning row at the same level inside a disjunction" do
      row_field = %RowField{owner: Module26, name: :name}

      query =
        Module26
        |> sourced([:messages])
        |> filter(or: [[body: row_field], [position: 1]])

      assert query.filter == [
               {:or,
                [
                  [{:body, :==, {:attribute, {:outer, 1, :name}}}],
                  [{:position, :==, 1}]
                ]}
             ]
    end

    test "converts a row field under a placeholder key" do
      query =
        Module26
        |> sourced([:messages])
        |> filter([{%Placeholder{name: :key}, {:>, %RowField{owner: Module26, name: :name}}}])

      assert query.filter == [
               {{:placeholder, :key}, :>, {:attribute, {:outer, 1, :name}}}
             ]
    end

    test "converts a row field searched for exactly under a placeholder key" do
      row_field = %RowField{owner: Module26, name: :name}

      query =
        Module26
        |> sourced([:messages])
        |> filter([{%Placeholder{name: :key}, {:contains, row_field, mode: :exact}}])

      assert query.filter == [
               {{:placeholder, :key}, :contains_exact, {:attribute, {:outer, 1, :name}}}
             ]
    end

    test "quantifies over a set of the owning row" do
      query =
        Module26
        |> sourced([:messages])
        |> filter(any: {{:outer, 1, [:messages]}, [position: 1]})

      assert query.filter == [{:any, {{:outer, 1, [:messages]}, [{:position, :==, 1}]}}]
    end

    test "reads the owning row one level further out inside a quantifier" do
      query =
        Module26
        |> sourced([:messages])
        |> filter(any: {[:labels], [name: %RowField{owner: Module26, name: :name}]})

      assert query.filter == [
               {:any, {[:labels], [{:name, :==, {:attribute, {:outer, 2, :name}}}]}}
             ]
    end

    test "raises on a row field in a query that belongs to no derived field" do
      row_field = %RowField{owner: Module28, name: :position}

      expected_msg =
        "a row field stands for a field of the row a derived field is computed for, so only a derived field's query compares with one, got: #{inspect(position: row_field)}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module28, position: row_field)
      end
    end

    test "raises on a row field of another entity type than the owning one" do
      row_field = %RowField{owner: Module26, name: :name}

      expected_msg =
        "#{inspect(row_field)} reads a field of a Hologram.Test.Fixtures.Entity.Module26 row, but this query belongs to a derived field of Hologram.Test.Fixtures.Entity.Module28"

      assert_error MisuseError, expected_msg, fn ->
        Module28
        |> sourced([:channel, :messages])
        |> filter(body: row_field)
      end
    end

    test "raises on a row field that does not compare with the attribute" do
      expected_msg =
        "operator :== compares attribute :position in Hologram.Test.Fixtures.Entity.Module28 with attribute :name in Hologram.Test.Fixtures.Entity.Module26, which have different types (:integer and :string) - two attributes compare when they have the same type, or when one widens to the other (:integer to :float)"

      assert_error MisuseError, expected_msg, fn ->
        Module26
        |> sourced([:messages])
        |> filter(position: %RowField{owner: Module26, name: :name})
      end
    end

    test "raises on a row field naming a to-one relationship" do
      row_field = %RowField{owner: Module28, name: :channel}

      expected_msg =
        "#{inspect(row_field)} names the :channel relationship of Hologram.Test.Fixtures.Entity.Module28 - a row field names an attribute: channel.<attribute>"

      assert_error MisuseError, expected_msg, fn ->
        Module28
        |> sourced([:channel, :messages])
        |> filter(channel_id: row_field)
      end
    end

    test "raises on a row field naming an inverse holding one row" do
      row_field = %RowField{owner: Module26, name: :topic}

      expected_msg =
        "#{inspect(row_field)} names the :topic relationship of Hologram.Test.Fixtures.Entity.Module26 - a row field names an attribute: topic.<attribute>"

      assert_error MisuseError, expected_msg, fn ->
        Module26
        |> sourced([:messages])
        |> filter(body: row_field)
      end
    end

    test "raises on a row field naming no field" do
      row_field = %RowField{owner: Module26, name: "name"}

      expected_msg =
        "#{inspect(row_field)} names no field - a row field names an attribute by an atom, and a path by a list of two or more atoms"

      assert_error MisuseError, expected_msg, fn ->
        Module26
        |> sourced([:messages])
        |> filter(body: row_field)
      end
    end

    test "raises on a row field as a membership list element" do
      row_field = %RowField{owner: Module28, name: :position}

      expected_msg =
        "invalid membership list element #{inspect(row_field)} for attribute :position - membership lists hold plain values"

      assert_error MisuseError, expected_msg, fn ->
        Module28
        |> sourced([:channel, :messages])
        |> filter(position: {:in, [1, row_field]})
      end
    end

    test "compares with a row field naming a derived value" do
      query =
        Module32
        |> sourced([:messages])
        |> filter(position: {:<, %RowField{owner: Module32, name: :message_count}})

      assert query.filter == [{:position, :<, {:attribute, {:outer, 1, :message_count}}}]
    end

    test "raises on an ordering comparison with a row field naming a derived string" do
      expected_msg =
        "operator :> requires an orderable attribute - :channel_name in Hologram.Test.Fixtures.Entity.Module33 is a derived string, and a string compares by the sort key stored with it, which a computed string has none of"

      assert_error MisuseError, expected_msg, fn ->
        Module33
        |> sourced([:channel, :messages])
        |> filter(body: {:>, %RowField{owner: Module33, name: :channel_name}})
      end
    end
  end

  describe "filter/2 - value types" do
    defp assert_value_refused(entity_type, predicates, expected_msg) do
      assert_error MisuseError, expected_msg, fn -> filter(entity_type, predicates) end
    end

    test "refuses a value that isn't a string for a string attribute" do
      assert_value_refused(
        Module2,
        [c: 5],
        "5 is not a value of attribute :c in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :string, which takes a UTF-8 string with no NUL byte"
      )
    end

    test "refuses a binary that isn't valid UTF-8 for a string attribute" do
      assert_value_refused(
        Module2,
        [c: <<0xFF>>],
        ~s(<<255>> is not a value of attribute :c in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :string, which takes a UTF-8 string with no NUL byte)
      )
    end

    test "refuses a value that isn't a boolean for a boolean attribute" do
      assert_value_refused(
        Module2,
        [a: "yes"],
        ~s("yes" is not a value of attribute :a in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :boolean, which takes true or false)
      )
    end

    test "refuses a value that isn't an integer for an integer attribute" do
      assert_value_refused(
        Module2,
        [b: "3"],
        ~s("3" is not a value of attribute :b in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :integer, which takes an integer that fits in 64 bits)
      )
    end

    test "refuses an integer past 64 bits for an integer attribute" do
      assert_value_refused(
        Module2,
        [b: 9_223_372_036_854_775_808],
        "9223372036854775808 is not a value of attribute :b in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :integer, which takes an integer that fits in 64 bits"
      )
    end

    test "refuses a value that isn't a number for a float attribute" do
      assert_value_refused(
        Module4,
        [d: "1.5"],
        ~s("1.5" is not a value of attribute :d in Hologram.Test.Fixtures.Entity.Module4 - the attribute has type :float, which takes a float, or an integer that fits in 64 bits)
      )
    end

    test "refuses an integer past 64 bits for a float attribute" do
      assert_value_refused(
        Module4,
        [d: 9_223_372_036_854_775_808],
        "9223372036854775808 is not a value of attribute :d in Hologram.Test.Fixtures.Entity.Module4 - the attribute has type :float, which takes a float, or an integer that fits in 64 bits"
      )
    end

    test "refuses a value that isn't a date for a date attribute" do
      assert_value_refused(
        Module4,
        [a: "2026-01-01"],
        ~s("2026-01-01" is not a value of attribute :a in Hologram.Test.Fixtures.Entity.Module4 - the attribute has type :date, which takes an ISO Date from -4713-11-24 to 5874897-12-31)
      )
    end

    test "refuses a value that isn't a datetime for a datetime attribute" do
      assert_value_refused(
        Module4,
        [b: ~D[2026-01-01]],
        "~D[2026-01-01] is not a value of attribute :b in Hologram.Test.Fixtures.Entity.Module4 - the attribute has type :datetime, which takes a DateTime from -4713-11-24T00:00:00Z to 9999-12-31T23:59:59.999999Z"
      )
    end

    test "refuses a value that isn't a time for a time attribute" do
      assert_value_refused(
        Module22,
        [opens_at: "09:00"],
        ~s("09:00" is not a value of attribute :opens_at in Hologram.Test.Fixtures.Entity.Module22 - the attribute has type :time, which takes an ISO Time)
      )
    end

    test "refuses a value that isn't an id for a reference field" do
      assert_value_refused(
        Module3,
        [c_id: 5],
        ~s(5 is not a value of attribute :c_id in Hologram.Test.Fixtures.Entity.Module3 - the attribute has type :id, which takes an entity id, 22 base62 characters like "02wLIRxqmq3AUo6vl2OW37")
      )
    end

    test "refuses a value that isn't an id for an :id attribute" do
      assert_value_refused(
        Module58,
        [a: "018f0000-0000-7000-8000-000000000001"],
        ~s("018f0000-0000-7000-8000-000000000001" is not a value of attribute :a in Hologram.Test.Fixtures.Entity.Module58 - the attribute has type :id, which takes an entity id, 22 base62 characters like "02wLIRxqmq3AUo6vl2OW37")
      )
    end

    test "refuses the 36-character form of an entity id" do
      assert_value_refused(
        Module3,
        [id: "018f0000-0000-7000-8000-000000000001"],
        ~s("018f0000-0000-7000-8000-000000000001" is not a value of attribute :id in Hologram.Test.Fixtures.Entity.Module3 - the attribute has type :id, which takes an entity id, 22 base62 characters like "02wLIRxqmq3AUo6vl2OW37")
      )
    end

    test "refuses an id followed by a newline" do
      assert_value_refused(
        Module3,
        [id: "02wLIRxqmq3AUo6vl2OW37\n"],
        ~s("02wLIRxqmq3AUo6vl2OW37\\n" is not a value of attribute :id in Hologram.Test.Fixtures.Entity.Module3 - the attribute has type :id, which takes an entity id, 22 base62 characters like "02wLIRxqmq3AUo6vl2OW37")
      )
    end

    test "refuses an id past the largest 128-bit number" do
      assert_value_refused(
        Module3,
        [id: "7n42DGM5Tflk9n8mt7Fhc8"],
        ~s("7n42DGM5Tflk9n8mt7Fhc8" is not a value of attribute :id in Hologram.Test.Fixtures.Entity.Module3 - the attribute has type :id, which takes an entity id, 22 base62 characters like "02wLIRxqmq3AUo6vl2OW37")
      )
    end

    test "refuses an uppercase uuid" do
      assert_value_refused(
        Module58,
        [b: "018F0000-0000-7000-8000-000000000001"],
        ~s("018F0000-0000-7000-8000-000000000001" is not a value of attribute :b in Hologram.Test.Fixtures.Entity.Module58 - the attribute has type :uuid, which takes a UUID string in lowercase, like "018f0000-0000-7000-8000-000000000001")
      )
    end

    test "refuses a uuid without hyphens" do
      assert_value_refused(
        Module58,
        [b: "018f0000000070008000000000000001"],
        ~s("018f0000000070008000000000000001" is not a value of attribute :b in Hologram.Test.Fixtures.Entity.Module58 - the attribute has type :uuid, which takes a UUID string in lowercase, like "018f0000-0000-7000-8000-000000000001")
      )
    end

    test "refuses an undeclared value for an enum attribute" do
      assert_value_refused(
        Module4,
        [c: :z],
        ":z is not a value of attribute :c in Hologram.Test.Fixtures.Entity.Module4 - the values are [:x, :y]"
      )
    end

    test "refuses a value that doesn't fit a derived field's type" do
      assert_value_refused(
        Module32,
        [message_count: "3"],
        ~s("3" is not a value of attribute :message_count in Hologram.Test.Fixtures.Entity.Module32 - the attribute has type :integer, which takes an integer that fits in 64 bits)
      )
    end

    test "refuses a value that doesn't fit the attribute a path ends at" do
      assert_value_refused(
        Module23,
        [{[:a, :opens_at], "09:00"}],
        ~s("09:00" is not a value of attribute a.opens_at in Hologram.Test.Fixtures.Entity.Module23 - the attribute has type :time, which takes an ISO Time)
      )
    end

    test "refuses a mistyped value in an equality operator tuple" do
      assert_value_refused(
        Module2,
        [c: {:!=, 5}],
        "5 is not a value of attribute :c in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :string, which takes a UTF-8 string with no NUL byte"
      )
    end

    test "refuses a mistyped value in an ordering operator tuple" do
      assert_value_refused(
        Module2,
        [b: {:>, "3"}],
        ~s("3" is not a value of attribute :b in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :integer, which takes an integer that fits in 64 bits)
      )
    end

    test "refuses a mistyped element of a membership list" do
      assert_value_refused(
        Module2,
        [c: ["a", 5]],
        "5 is not a value of attribute :c in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :string, which takes a UTF-8 string with no NUL byte"
      )
    end

    test "refuses a mistyped element of an :in operand" do
      assert_value_refused(
        Module2,
        [c: {:in, ["a", 5]}],
        "5 is not a value of attribute :c in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :string, which takes a UTF-8 string with no NUL byte"
      )
    end

    test "refuses a mistyped element of a :not_in operand" do
      assert_value_refused(
        Module2,
        [c: {:not_in, ["a", 5]}],
        "5 is not a value of attribute :c in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :string, which takes a UTF-8 string with no NUL byte"
      )
    end

    test "refuses an undeclared enum value in a membership list" do
      assert_value_refused(
        Module4,
        [c: [:x, :z]],
        ":z is not a value of attribute :c in Hologram.Test.Fixtures.Entity.Module4 - the values are [:x, :y]"
      )
    end

    test "refuses a range bound past 64 bits" do
      assert_value_refused(
        Module2,
        [b: 1..9_223_372_036_854_775_808],
        "9223372036854775808 is not a value of attribute :b in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :integer, which takes an integer that fits in 64 bits"
      )
    end

    test "accepts nil as an equality value" do
      assert filter(Module2, c: nil).filter == [{:c, :==, nil}]
    end

    test "accepts nil in a membership list" do
      assert filter(Module2, c: ["a", nil]).filter == [{:c, :in, ["a", nil]}]
    end

    test "accepts an integer for a float attribute" do
      assert filter(Module4, d: {:>, 0}).filter == [{:d, :>, 0}]
    end

    test "accepts a placeholder whatever the attribute's type" do
      assert filter(Module2, c: %Placeholder{name: :title}).filter == [
               {:c, :==, {:placeholder, :title}}
             ]
    end
  end

  describe "filter/2 - searches" do
    test "builds a search triple" do
      query = filter(Module2, c: {:starts_with, "ab"})

      assert query.filter == [{:c, :starts_with, "ab"}]
    end

    test "builds a search triple for a path" do
      query = filter(Module3, [{[:b, :c], {:contains, "ab"}}])

      assert query.filter == [{[:b, :c], :contains, "ab"}]
    end

    test "builds a search triple inside a quantifier, searching for a row above's attribute" do
      query =
        filter(Module26,
          any: {[:messages], [body: {:contains, {:attribute, {:outer, 1, :name}}}]}
        )

      assert query.filter == [
               {:any, {[:messages], [{:body, :contains, {:attribute, {:outer, 1, :name}}}]}}
             ]
    end

    test "builds a search triple searching for another string attribute" do
      query = filter(Module28, body: {:contains, {:attribute, [:channel, :name]}})

      assert query.filter == [{:body, :contains, {:attribute, [:channel, :name]}}]
    end

    test "builds a search triple under each search operator and mode" do
      for {operator, exact_operator} <- [
            contains: :contains_exact,
            starts_with: :starts_with_exact
          ] do
        assert filter(Module2, c: {operator, "ab"}).filter == [{:c, operator, "ab"}]
        assert filter(Module2, c: {operator, "ab", mode: :loose}).filter == [{:c, operator, "ab"}]

        assert filter(Module2, c: {operator, "ab", mode: :exact}).filter == [
                 {:c, exact_operator, "ab"}
               ]
      end
    end

    test "builds an exact search triple for a path" do
      query = filter(Module3, [{[:b, :c], {:contains, "ab", mode: :exact}}])

      assert query.filter == [{[:b, :c], :contains_exact, "ab"}]
    end

    test "builds an exact search triple inside a quantifier, searching for a row above's attribute" do
      query =
        filter(Module26,
          any: {[:messages], [body: {:contains, {:attribute, {:outer, 1, :name}}, mode: :exact}]}
        )

      assert query.filter == [
               {:any, {[:messages], [{:body, :contains_exact, {:attribute, {:outer, 1, :name}}}]}}
             ]
    end

    test "builds an exact search triple searching for another string attribute" do
      query = filter(Module28, body: {:contains, {:attribute, [:channel, :name]}, mode: :exact})

      assert query.filter == [{:body, :contains_exact, {:attribute, [:channel, :name]}}]
    end

    test "builds an exact search triple with a placeholder term" do
      query = filter(Module2, c: {:starts_with, %Placeholder{name: :query}, mode: :exact})

      assert query.filter == [{:c, :starts_with_exact, {:placeholder, :query}}]
    end

    test "builds search triples from a list of operator tuples, each in its mode" do
      query =
        filter(Module2,
          c: [{:starts_with, "ab", mode: :exact}, {:contains, "cd", mode: :loose}, {:!=, "abcd"}]
        )

      assert query.filter == [
               {:c, :starts_with_exact, "ab"},
               {:c, :contains, "cd"},
               {:c, :!=, "abcd"}
             ]
    end

    test "builds an exact search triple under a placeholder key" do
      query =
        filter(Module2, [
          {%Placeholder{name: :field}, {:contains, "ab", mode: :exact}},
          {%Placeholder{name: :field}, {:contains, "ab", mode: :loose}},
          {%Placeholder{name: :field}, {:starts_with, %Placeholder{name: :query}, mode: :exact}},
          {%Placeholder{name: :field}, {:starts_with, {:attribute, :c}, mode: :exact}}
        ])

      assert query.filter == [
               {{:placeholder, :field}, :contains_exact, "ab"},
               {{:placeholder, :field}, :contains, "ab"},
               {{:placeholder, :field}, :starts_with_exact, {:placeholder, :query}},
               {{:placeholder, :field}, :starts_with_exact, {:attribute, :c}}
             ]
    end

    test "raises on options a search doesn't take" do
      for opts <- [
            [],
            [mode: :fuzzy],
            [case: :exact],
            [mode: :exact, case: :exact],
            [mode: :exact, mode: :exact],
            :exact,
            %{mode: :exact}
          ] do
        expected_msg =
          "operator :starts_with on attribute :c takes one option, mode: :loose (the default) or mode: :exact, got: #{inspect(opts)}"

        assert_error MisuseError, expected_msg, fn ->
          filter(Module2, c: {:starts_with, "ab", opts})
        end

        assert_error MisuseError, expected_msg, fn ->
          filter(Module2, c: [{:starts_with, "ab", opts}, {:contains, "cd"}])
        end
      end
    end

    test "raises on options a search doesn't take under a placeholder key" do
      expected_msg =
        "operator :contains on attribute {:placeholder, :field} takes one option, mode: :loose (the default) or mode: :exact, got: [mode: :fuzzy]"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [{%Placeholder{name: :field}, {:contains, "ab", mode: :fuzzy}}])
      end
    end

    test "raises on options a search doesn't take before the attribute's type and the term" do
      expected_msg =
        "operator :contains on attribute :b takes one option, mode: :loose (the default) or mode: :exact, got: []"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:contains, nil, []})
      end

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:contains, {:attribute, :x}, []})
      end
    end

    test "raises on an unknown attribute before options a search doesn't take" do
      expected_msg =
        "unknown attribute :x in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, x: {:contains, "ab", []})
      end
    end

    test "raises on options of an operator that takes none" do
      expected_msg = ~s(invalid filter value {:==, "ab", [mode: :exact]} for attribute :c)

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, c: {:==, "ab", mode: :exact})
      end
    end

    test "stores a tuple with options of an operator that takes none as an equality operand under a placeholder key" do
      query = filter(Module2, [{%Placeholder{name: :field}, {:==, "ab", mode: :exact}}])

      assert query.filter == [{{:placeholder, :field}, :==, {:==, "ab", [mode: :exact]}}]
    end

    test "raises on an operator a triple holds for an exact search" do
      for operator <- [:contains_exact, :starts_with_exact] do
        expected_msg =
          "unknown operator #{inspect(operator)} in the filter predicate for attribute :c - supported operators: :!=, :<, :<=, :==, :>, :>=, :contains, :in, :not_in, :starts_with"

        assert_error MisuseError, expected_msg, fn ->
          filter(Module2, c: {operator, "ab"})
        end
      end
    end

    test "names the operator as written when it refuses an exact search's term" do
      expected_msg =
        "invalid operand nil for operator :starts_with on attribute :c - a search term is a string"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, c: {:starts_with, nil, mode: :exact})
      end
    end

    test "names the operator as written when it refuses an exact search on an attribute that is not a string" do
      expected_msg =
        "operator :contains requires a string attribute - attribute :b in Hologram.Test.Fixtures.Entity.Module2 has type :integer"

      for operand <- ["1", %Placeholder{name: :query}, {:attribute, :c}] do
        assert_error MisuseError, expected_msg, fn ->
          filter(Module2, b: {:contains, operand, mode: :exact})
        end
      end
    end

    test "names the operator as written when it refuses an exact search for the attribute itself" do
      expected_msg =
        "operator :starts_with compares attribute :c in Hologram.Test.Fixtures.Entity.Module2 with itself"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, c: {:starts_with, {:attribute, :c}, mode: :exact})
      end
    end

    test "builds a search triple with a placeholder term" do
      query = filter(Module2, c: {:starts_with, %Placeholder{name: :query}})

      assert query.filter == [{:c, :starts_with, {:placeholder, :query}}]
    end

    test "builds a search triple with an empty term" do
      query = filter(Module2, c: {:contains, ""})

      assert query.filter == [{:c, :contains, ""}]
    end

    test "raises on a list as a search term" do
      expected_msg =
        ~s(invalid operand ["ab"] for operator :contains on attribute :c - a search term is a string)

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, c: {:contains, ["ab"]})
      end
    end

    test "raises on a nil search term" do
      expected_msg =
        "invalid operand nil for operator :starts_with on attribute :c - a search term is a string"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, c: {:starts_with, nil})
      end
    end

    test "raises on a search term that isn't valid UTF-8" do
      expected_msg =
        "invalid operand <<255>> for operator :contains on attribute :c - a search term is a string"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, c: {:contains, <<0xFF>>})
      end
    end

    test "raises on a search term holding a NUL" do
      expected_msg =
        ~s(invalid operand <<97, 0, 98>> for operator :contains on attribute :c - a search term can't hold a NUL byte)

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, c: {:contains, "a\0b"})
      end
    end

    test "raises on a filter value holding a NUL" do
      expected_msg =
        "<<97, 0, 98>> is not a value of attribute :c in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :string, which takes a UTF-8 string with no NUL byte"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, c: "a\0b")
      end
    end

    test "raises on a filter date no date column holds" do
      expected_msg =
        "~D[-5000-01-01] is not a value of attribute :a in Hologram.Test.Fixtures.Entity.Module4 - the attribute has type :date, which takes an ISO Date from -4713-11-24 to 5874897-12-31"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module4, a: ~D[-5000-01-01])
      end
    end

    test "raises on a range as a search term" do
      expected_msg =
        "invalid operand 1..2 for operator :contains on attribute :c - a search term is a string"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, c: {:contains, 1..2})
      end
    end

    test "raises on a search for an attribute of another type" do
      expected_msg =
        "operator :contains compares attribute :c with attribute :b in Hologram.Test.Fixtures.Entity.Module2, which have different types (:string and :integer) - two attributes compare when they have the same type, or when one widens to the other (:integer to :float)"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, c: {:contains, {:attribute, :b}})
      end
    end

    test "raises on a search for the attribute itself" do
      expected_msg =
        "operator :starts_with compares attribute :c in Hologram.Test.Fixtures.Entity.Module2 with itself"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, c: {:starts_with, {:attribute, :c}})
      end
    end

    test "raises on a search on an attribute that is not a string" do
      expected_msg =
        "operator :starts_with requires a string attribute - attribute :b in Hologram.Test.Fixtures.Entity.Module2 has type :integer"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:starts_with, "1"})
      end
    end

    test "raises on a search with a placeholder term on an attribute that is not a string" do
      expected_msg =
        "operator :contains requires a string attribute - attribute :b in Hologram.Test.Fixtures.Entity.Module2 has type :integer"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, b: {:contains, %Placeholder{name: :query}})
      end
    end

    test "raises on a tuple as a search term" do
      expected_msg =
        "invalid operand {:a, :b} for operator :starts_with on attribute :c - a search term is a string"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, c: {:starts_with, {:a, :b}})
      end
    end
  end

  describe "filter/3" do
    @fix "a value from the surrounding code is pinned: ^search"

    test "builds the term filter/2 builds" do
      assert filter(Module2, [b: {:>, 1}], [{:key, 0, :b, @fix, []}]) ==
               filter(Module2, b: {:>, 1})
    end

    test "names the fix a hint gives when it refuses an unknown attribute on the right side" do
      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [c: {:==, {:attribute, :search}}], [{:operand, 0, :search, @fix, []}])
      end
    end

    test "names the fix a hint gives when it refuses an unknown attribute on the left side" do
      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [search: {:==, {:attribute, :c}}], [{:key, 0, :search, @fix, []}])
      end
    end

    test "names the fix a hint gives when it refuses a relationship" do
      expected_msg =
        ":b is a relationship in Hologram.Test.Fixtures.Entity.Module3 - only attributes can be filtered - filter its reference via :b_id - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [c_id: {:==, {:attribute, :b}}], [{:operand, 0, :b, @fix, []}])
      end
    end

    test "names the fix a hint gives when it refuses a path's first relationship" do
      expected_msg =
        "unknown relationship :user in Hologram.Test.Fixtures.Entity.Module3 - known relationships: :a, :b, :c - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [c_id: {:==, {:attribute, [:user, :id]}}], [
          {:operand, 0, [:user, :id], @fix, []}
        ])
      end
    end

    test "names the fix a hint gives inside a quantifier, at the hint's depth" do
      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module32 - known attributes: :created_at, :id, :message_count, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(
          Module32,
          [any: {[:messages], [body: {:==, {:attribute, {:outer, 1, :search}}}]}],
          [{:operand, 1, {:outer, 1, :search}, @fix, []}]
        )
      end
    end

    test "names the fix a hint gives when it refuses an unknown attribute in a disjunction" do
      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [or: [[c: {:==, {:attribute, :search}}], [b: 1]]], [
          {:operand, 0, :search, @fix, []}
        ])
      end
    end

    test "names the fix a hint gives when it refuses a to-many relationship" do
      expected_msg =
        ":a is a relationship in Hologram.Test.Fixtures.Entity.Module3 - only attributes can be filtered - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [c_id: {:==, {:attribute, :a}}], [{:operand, 0, :a, @fix, []}])
      end
    end

    test "names the fix a hint gives when it refuses the first relationship of a path on the left side" do
      expected_msg =
        "unknown relationship :user in Hologram.Test.Fixtures.Entity.Module3 - known relationships: :a, :b, :c - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [{[:user, :id], {:==, {:attribute, :c_id}}}], [
          {:key, 0, [:user, :id], @fix, []}
        ])
      end
    end

    test "names the fix a hint gives on the left side inside a quantifier" do
      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module32 - known attributes: :created_at, :id, :message_count, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(
          Module32,
          [any: {[:messages], [{{:outer, 1, :search}, {:==, {:attribute, :body}}}]}],
          [{:key, 1, {:outer, 1, :search}, @fix, []}]
        )
      end
    end

    # A derived field's query reads the owning row too, which lies outside its clauses - a hint's
    # depth counts the quantifiers only.
    test "names the fix a hint gives in a derived field's query" do
      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module29 - known attributes: :created_at, :id, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        Module28
        |> sourced([:labels])
        |> filter([name: {:==, {:attribute, :search}}], [{:operand, 0, :search, @fix, []}])
      end
    end

    test "names the fix a hint gives inside a quantifier in a derived field's query" do
      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module29 - known attributes: :created_at, :id, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        Module28
        |> sourced([:labels])
        |> filter(
          [any: {[:messages], [body: {:==, {:attribute, {:outer, 1, :search}}}]}],
          [{:operand, 1, {:outer, 1, :search}, @fix, []}]
        )
      end
    end

    test "skips an entry that is no hint" do
      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [c: {:==, {:attribute, :search}}], [
          :operand,
          {:operand, 0, :search, @fix},
          {:operand, 0, :search, @fix, []}
        ])
      end
    end

    # An unknown right side reading a variable stays unknown whichever way the two are swapped, so
    # its fix comes ahead of the left side's.
    test "names the fix a right side's hint gives ahead of refusing the left side" do
      expected_msg =
        "unknown attribute :term in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - a value from the surrounding code is pinned: ^term"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [search: {:==, {:attribute, :term}}], [
          {:operand, 0, :term, "a value from the surrounding code is pinned: ^term", []},
          {:key, 0, :search,
           "a value from the surrounding code is pinned, on the right side: term == ^search", []}
        ])
      end
    end

    # The fix is about the name the right side starts at, which a relationship of the row can be too.
    test "refuses the left side ahead of a right side's later hop" do
      expected_msg =
        "unknown attribute :nope in Hologram.Test.Fixtures.Entity.Module3 - known attributes: :b_id, :c_id, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [nope: {:==, {:attribute, [:b, :missing, :id]}}], [
          {:operand, 0, [:b, :missing, :id],
           "a value from the surrounding code is pinned: ^b.missing.id", []}
        ])
      end
    end

    test "names the fix a right side's hint gives where its first hop is an attribute" do
      fix = "a value from the surrounding code is pinned: ^b.name"

      expected_msg =
        ":b is an attribute in Hologram.Test.Fixtures.Entity.Module2 - a path goes through relationships, and only its last name is an attribute - #{fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [c: {:==, {:attribute, [:b, :name]}}], [
          {:operand, 0, [:b, :name], fix, []}
        ])
      end
    end

    test "names the fix a right side's hint gives where its first hop is a to-many relationship" do
      fix = "a value from the surrounding code is pinned: ^a.count"

      expected_msg =
        ":a is a to-many relationship in Hologram.Test.Fixtures.Entity.Module3 - a path in a condition goes through to-one relationships only - #{fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [c_id: {:==, {:attribute, [:a, :count]}}], [
          {:operand, 0, [:a, :count], fix, []}
        ])
      end
    end

    test "names the fix a right side's hint gives where its first hop is an inverse relationship" do
      fix = "a value from the surrounding code is pinned: ^messages.count"

      expected_msg =
        ":messages is an inverse relationship in Hologram.Test.Fixtures.Entity.Module29 - a path in a condition goes through to-one relationships that hold their reference - #{fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module29, [name: {:==, {:attribute, [:messages, :count]}}], [
          {:operand, 0, [:messages, :count], fix, []}
        ])
      end
    end

    test "names the fix a right side's hint gives where its first hop is a derived field" do
      fix = "a value from the surrounding code is pinned: ^first_message.body"

      expected_msg =
        ":first_message is a derived field in Hologram.Test.Fixtures.Entity.Module32 - a path in a condition goes through to-one relationships that hold their reference - #{fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module32, [name: {:==, {:attribute, [:first_message, :body]}}], [
          {:operand, 0, [:first_message, :body], fix, []}
        ])
      end
    end

    test "names the fix a left side's hint gives where its first hop is an attribute" do
      fix = "a value from the surrounding code is pinned, on the right side: c == ^b.name"

      expected_msg =
        ":b is an attribute in Hologram.Test.Fixtures.Entity.Module2 - a path goes through relationships, and only its last name is an attribute - #{fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [{[:b, :name], {:==, {:attribute, :c}}}], [
          {:key, 0, [:b, :name], fix, []}
        ])
      end
    end

    test "refuses a right side's later hop where the triple checks it" do
      expected_msg =
        "unknown relationship :missing in Hologram.Test.Fixtures.Entity.Module2 - known relationships: "

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [c_id: {:==, {:attribute, [:b, :missing, :id]}}], [
          {:operand, 0, [:b, :missing, :id],
           "a value from the surrounding code is pinned: ^b.missing.id", []}
        ])
      end
    end

    test "names the fix a left side's hint gives beside a right side that is an attribute" do
      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - a value from the surrounding code is pinned, on the right side: c == ^search"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [search: {:==, {:attribute, :c}}], [
          {:operand, 0, :c, "a value from the surrounding code is pinned: ^c", []},
          {:key, 0, :search,
           "a value from the surrounding code is pinned, on the right side: c == ^search", []}
        ])
      end
    end

    test "names the spelling that reads a field only the bound row declares" do
      expected_msg =
        "unknown attribute :position in Hologram.Test.Fixtures.Entity.Module32 - known attributes: :created_at, :id, :message_count, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - Hologram.Test.Fixtures.Entity.Module33 declares position, read as message.position"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module32, [any: {[:messages], [{{:outer, 1, :position}, {:>, 1}}]}], [
          {:key, 1, {:outer, 1, :position}, nil, ["message.position", "position"]}
        ])
      end
    end

    test "names the spelling that reads a field only the queried row declares" do
      expected_msg =
        "unknown attribute :name in Hologram.Test.Fixtures.Entity.Module33 - known attributes: :body, :channel_id, :channel_name, :created_at, :id, :later_count, :position, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :tier, :updated_at - Hologram.Test.Fixtures.Entity.Module32 declares name, read as name"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module32, [any: {[:messages], [name: {:==, "x"}]}], [
          {:key, 1, :name, nil, ["message.name", "name"]}
        ])
      end
    end

    # Where a quantifier binds the name itself, the macros leave no spelling for the queried row.
    test "names no spelling for a row the macros left none for" do
      expected_msg =
        "unknown attribute :name in Hologram.Test.Fixtures.Entity.Module33 - known attributes: :body, :channel_id, :channel_name, :created_at, :id, :later_count, :position, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :tier, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module32, [any: {[:messages], [name: {:==, "x"}]}], [
          {:key, 1, :name, nil, ["name.name"]}
        ])
      end
    end

    # The name is refused ahead of the options, which a search doesn't take here.
    test "names the spelling that reads a search's operand only the bound row declares" do
      expected_msg =
        "unknown attribute :body in Hologram.Test.Fixtures.Entity.Module32 - known attributes: :created_at, :id, :message_count, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - Hologram.Test.Fixtures.Entity.Module33 declares body, read as message.body"

      for opts <- [[mode: :exact], []] do
        assert_error MisuseError, expected_msg, fn ->
          filter(
            Module32,
            [any: {[:messages], [body: {:contains, {:attribute, {:outer, 1, :body}}, opts}]}],
            [{:operand, 1, {:outer, 1, :body}, nil, ["message.body", "body"]}]
          )
        end
      end
    end

    test "names the spelling that reads an operand only the bound row declares" do
      expected_msg =
        "unknown attribute :position in Hologram.Test.Fixtures.Entity.Module32 - known attributes: :created_at, :id, :message_count, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - Hologram.Test.Fixtures.Entity.Module33 declares position, read as message.position"

      assert_error MisuseError, expected_msg, fn ->
        filter(
          Module32,
          [any: {[:messages], [position: {:>, {:attribute, {:outer, 1, :position}}}]}],
          [{:operand, 1, {:outer, 1, :position}, nil, ["message.position", "position"]}]
        )
      end
    end

    test "names the nearest row declaring a field inside nested quantifiers" do
      expected_msg =
        "unknown attribute :body in Hologram.Test.Fixtures.Entity.Module29 - known attributes: :created_at, :id, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - Hologram.Test.Fixtures.Entity.Module28 declares body, read as message.body"

      assert_error MisuseError, expected_msg, fn ->
        filter(
          Module29,
          [any: {[:messages], [any: {[:labels], [{{:outer, 2, :body}, {:==, "x"}}]}]}],
          [{:key, 2, {:outer, 2, :body}, nil, ["label.body", "message.body", "body"]}]
        )
      end
    end

    # Sibling quantifiers can leave hints under one place, depth and name.
    test "names the spelling the hints of sibling quantifiers agree on" do
      expected_msg =
        "unknown attribute :body in Hologram.Test.Fixtures.Entity.Module29 - known attributes: :created_at, :id, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - Hologram.Test.Fixtures.Entity.Module28 declares body, read as message.body"

      assert_error MisuseError, expected_msg, fn ->
        filter(
          Module29,
          [any: {[:messages], [any: {[:labels], [{{:outer, 2, :body}, {:==, "x"}}]}]}],
          [
            {:key, 2, {:outer, 2, :body}, nil, ["tag.body", "message.body", "body"]},
            {:key, 2, {:outer, 2, :body}, nil, ["label.body", "message.body", "body"]}
          ]
        )
      end
    end

    test "names no spelling for a row the hints of sibling quantifiers spell differently" do
      expected_msg =
        "unknown attribute :body in Hologram.Test.Fixtures.Entity.Module29 - known attributes: :created_at, :id, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(
          Module29,
          [any: {[:messages], [any: {[:labels], [{{:outer, 2, :body}, {:==, "x"}}]}]}],
          [
            {:key, 2, {:outer, 2, :body}, nil, ["tag.body", "task.body", "body"]},
            {:key, 2, {:outer, 2, :body}, nil, ["label.body", "message.body", "body"]}
          ]
        )
      end
    end

    test "names no spelling for a row one hint of sibling quantifiers leaves unspelled" do
      expected_msg =
        "unknown attribute :name in Hologram.Test.Fixtures.Entity.Module33 - known attributes: :body, :channel_id, :channel_name, :created_at, :id, :later_count, :position, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :tier, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module32, [any: {[:messages], [name: {:==, "x"}]}], [
          {:key, 1, :name, nil, ["message.name", "name"]},
          {:key, 1, :name, nil, ["name.name"]}
        ])
      end
    end

    test "names the fix ahead of the spelling a row gives" do
      expected_msg =
        "unknown attribute :position in Hologram.Test.Fixtures.Entity.Module32 - known attributes: :created_at, :id, :message_count, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        filter(
          Module32,
          [any: {[:messages], [body: {:==, {:attribute, {:outer, 1, :position}}}]}],
          [{:operand, 1, {:outer, 1, :position}, @fix, ["message.position", "position"]}]
        )
      end
    end

    test "leaves out a spelling when no row in scope declares the field" do
      expected_msg =
        "unknown attribute :nope in Hologram.Test.Fixtures.Entity.Module32 - known attributes: :created_at, :id, :message_count, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module32, [any: {[:messages], [{{:outer, 1, :nope}, {:>, 1}}]}], [
          {:key, 1, {:outer, 1, :nope}, nil, ["message.nope", "nope"]}
        ])
      end
    end

    # A derived field's query reads the row it is computed for only through the function's
    # arguments, which needs no hint to name.
    test "names how a derived field's query reads a field only its owning row declares, on the left side" do
      expected_msg =
        "unknown attribute :position in Hologram.Test.Fixtures.Entity.Module29 - known attributes: :created_at, :id, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - Hologram.Test.Fixtures.Entity.Module28, the row the derived field is computed for, declares position - its fields are read through the function's arguments, pinned on the right side of a comparison"

      assert_error MisuseError, expected_msg, fn ->
        Module28
        |> sourced([:labels])
        |> filter(position: 1)
      end
    end

    test "names how a derived field's query reads its owning row's field inside a quantifier" do
      expected_msg =
        "unknown attribute :position in Hologram.Test.Fixtures.Entity.Module29 - known attributes: :created_at, :id, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - Hologram.Test.Fixtures.Entity.Module28, the row the derived field is computed for, declares position - its fields are read through the function's arguments, pinned on the right side of a comparison"

      assert_error MisuseError, expected_msg, fn ->
        Module28
        |> sourced([:labels])
        |> filter(any: {[:messages], [{{:outer, 1, :position}, {:==, 1}}]})
      end
    end

    # The nearest row declaring the field is the bound one, which the hints spell differently.
    test "names no owning row ahead of a nearer row the hints of sibling quantifiers spell differently" do
      expected_msg =
        "unknown attribute :position in Hologram.Test.Fixtures.Entity.Module29 - known attributes: :created_at, :id, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        Module28
        |> sourced([:labels])
        |> filter([any: {[:messages], [{{:outer, 1, :position}, {:==, 1}}]}], [
          {:key, 1, {:outer, 1, :position}, nil, ["message.position", "position"]},
          {:key, 1, {:outer, 1, :position}, nil, ["post.position", "position"]}
        ])
      end
    end

    test "names the argument that reads a field only the derived field's owning row declares, on the right side" do
      expected_msg =
        "unknown attribute :position in Hologram.Test.Fixtures.Entity.Module29 - known attributes: :created_at, :id, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - Hologram.Test.Fixtures.Entity.Module28, the row the derived field is computed for, declares position - add it to the function's head and pin it: ^position"

      assert_error MisuseError, expected_msg, fn ->
        Module28
        |> sourced([:labels])
        |> filter(name: {:==, {:attribute, :position}})
      end
    end

    test "names the spelling a row gives when it refuses a relationship" do
      expected_msg =
        ":b is a relationship in Hologram.Test.Fixtures.Entity.Module3 - only attributes can be filtered - filter its reference via :b_id - Hologram.Test.Fixtures.Entity.Module2 declares b, read as row.b"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [any: {[:a], [{{:outer, 1, :b}, {:==, 1}}]}], [
          {:key, 1, {:outer, 1, :b}, nil, ["row.b", "b"]}
        ])
      end
    end

    test "refuses an unknown left side ahead of an operand another row declares" do
      expected_msg =
        "unknown attribute :nope in Hologram.Test.Fixtures.Entity.Module29 - known attributes: :created_at, :id, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        Module28
        |> sourced([:labels])
        |> filter(nope: {:==, {:attribute, :position}})
      end
    end

    test "refuses a left side that can't be ordered ahead of an operand another row declares" do
      expected_msg =
        "operator :> requires an orderable attribute - :channel_name in Hologram.Test.Fixtures.Entity.Module33 is a derived string, and a string compares by the sort key stored with it, which a computed string has none of"

      assert_error MisuseError, expected_msg, fn ->
        filter(
          Module32,
          [any: {[:messages], [channel_name: {:>, {:attribute, {:outer, 1, :position}}}]}],
          [{:operand, 1, {:outer, 1, :position}, nil, ["message.position", "position"]}]
        )
      end
    end

    # An operand read on a row out of the scope's reach is refused where the triple is built, after
    # the predicate's own name.
    test "refuses an unknown left side ahead of an operand on a row out of reach" do
      expected_msg =
        "unknown attribute :nope in Hologram.Test.Fixtures.Entity.Module32 - known attributes: :created_at, :id, :message_count, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module32, nope: {:==, {:attribute, {:outer, 1, :name}}})
      end
    end

    test "leaves out a hint of another depth" do
      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module32 - known attributes: :created_at, :id, :message_count, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(
          Module32,
          [any: {[:messages], [body: {:==, {:attribute, {:outer, 1, :search}}}]}],
          [{:operand, 0, {:outer, 1, :search}, @fix, []}]
        )
      end
    end

    test "leaves out a hint of another position" do
      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [c: {:==, {:attribute, :search}}], [{:key, 0, :search, @fix, []}])
      end
    end

    test "leaves out a hint with no fix" do
      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [c: {:==, {:attribute, :search}}], [{:operand, 0, :search, nil, []}])
      end
    end

    test "leaves out a hint about a path's first relationship when it refuses a later one" do
      expected_msg =
        "unknown relationship :nope in Hologram.Test.Fixtures.Entity.Module2 - known relationships: "

      assert_error MisuseError, expected_msg, fn ->
        filter(Module3, [c_id: {:==, {:attribute, [:b, :nope, :x]}}], [
          {:operand, 0, [:b, :nope, :x], @fix, []}
        ])
      end
    end

    test "leaves a left side's hint out of a membership of the same name" do
      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [search: {:in, [1]}], [{:key, 0, :search, @fix, []}])
      end
    end

    test "leaves out a hint when it refuses an attribute for another reason" do
      expected_msg =
        "operator :== compares attribute :b with attribute :c in Hologram.Test.Fixtures.Entity.Module2, which have different types (:integer and :string) - two attributes compare when they have the same type, or when one widens to the other (:integer to :float)"

      assert_error MisuseError, expected_msg, fn ->
        filter(Module2, [b: {:==, {:attribute, :c}}], [{:operand, 0, :c, @fix, []}])
      end
    end
  end

  describe "include/2" do
    test "includes an inverse set" do
      query = include(Module26, :messages)

      assert query.include == %{messages: base_term(Module28)}
    end

    test "includes a single inverse" do
      query = include(Module26, :topic)

      assert query.include == %{topic: base_term(Module27)}
    end

    test "includes an inverse of a to-many" do
      query = include(Module29, :messages)

      assert query.include == %{messages: base_term(Module28)}
    end

    test "merges two includes of one inverse" do
      query =
        Module26
        |> include(:messages)
        |> include(:messages)

      assert query.include == %{messages: base_term(Module28)}
    end

    test "raises on a function as a spec value" do
      expected_msg =
        "invalid include spec entry {:a, &Function.identity/1} - include takes names and paths - a narrowed, ordered or bounded set is a derived field: derived :open_tasks, [Task], fn tasks -> filter(tasks, ...) end"

      assert_error MisuseError, expected_msg, fn ->
        include(Module3, a: &Function.identity/1)
      end
    end

    test "accumulates multiple includes" do
      query =
        Module3
        |> include(:a)
        |> include(:b)

      assert query.include == %{a: base_term(Module2), b: base_term(Module2)}
    end

    test "embeds a to-many relationship" do
      assert include(Module3, :a) == %Query{entity: Module3, include: %{a: base_term(Module2)}}
    end

    test "embeds a to-one relationship" do
      query = include(Module3, :c)

      assert query.include == %{c: base_term(Module1)}
    end

    test "includes several relationships from a list spec" do
      query = include(Module3, [:a, :b])

      assert query.include == %{a: base_term(Module2), b: base_term(Module2)}
    end

    test "includes three levels deep" do
      query = include(Module5, b: [b: :b])

      assert query.include == %{
               b: %Query{
                 entity: Module5,
                 include: %{b: %Query{entity: Module5, include: %{b: base_term(Module5)}}}
               }
             }
    end

    test "merges a repeated include at the second level" do
      query =
        Module5
        |> include(a: :a)
        |> include(a: :a)

      assert query.include == %{a: %{base_term(Module3) | include: %{a: base_term(Module2)}}}
    end

    test "merges a repeated include of a relationship" do
      query =
        Module3
        |> include(:a)
        |> include(:a)

      assert query == %Query{entity: Module3, include: %{a: base_term(Module2)}}
    end

    test "merges includes repeated in one list spec" do
      query = include(Module5, a: :a, a: :b)

      assert query.include == %{
               a: %{base_term(Module3) | include: %{a: base_term(Module2), b: base_term(Module2)}}
             }
    end

    test "merges what two includes of a relationship include" do
      query =
        Module5
        |> include(a: :a)
        |> include(a: :b)

      assert query.include == %{
               a: %{base_term(Module3) | include: %{a: base_term(Module2), b: base_term(Module2)}}
             }
    end

    test "mixes flat and nested entries" do
      query = include(Module5, [:b, a: :a])

      assert query.include == %{
               a: %{base_term(Module3) | include: %{a: base_term(Module2)}},
               b: base_term(Module5)
             }
    end

    test "nests a list spec" do
      query = include(Module5, a: [:a, :b])

      assert query.include == %{
               a: %{base_term(Module3) | include: %{a: base_term(Module2), b: base_term(Module2)}}
             }
    end

    test "nests traversal from a keyword spec" do
      query = include(Module5, a: :a)

      assert query.include == %{a: %{base_term(Module3) | include: %{a: base_term(Module2)}}}
    end

    test "raises on an attribute name" do
      expected_msg =
        ":a is an attribute in Hologram.Test.Fixtures.Entity.Module2 - only relationships and derived fields can be included"

      assert_error MisuseError, expected_msg, fn ->
        include(Module2, :a)
      end
    end

    test "raises on an empty include spec" do
      expected_msg = "include spec must not be empty"

      assert_error MisuseError, expected_msg, fn ->
        include(Module3, wrap_term([]))
      end
    end

    test "raises on an invalid include spec" do
      expected_msg = "include spec must be a relationship name or a shape list, got: 123"

      assert_error MisuseError, expected_msg, fn ->
        include(Module3, wrap_term(123))
      end
    end

    test "raises on an invalid include spec entry" do
      expected_msg =
        "invalid include spec entry 123 - use a relationship name or a {name, spec} pair"

      assert_error MisuseError, expected_msg, fn ->
        include(Module3, [123])
      end
    end

    test "raises on a nil nested spec" do
      expected_msg =
        "unknown relationship nil in Hologram.Test.Fixtures.Entity.Module3 - known relationships and derived fields: :a, :b, :c"

      assert_error MisuseError, expected_msg, fn ->
        include(Module5, a: nil)
      end
    end

    test "raises on an unknown relationship, naming the inverses among the known ones" do
      defmodule KnownRelationshipsFixture do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module28

        relationship :a, Module1
        relationship :b, [Module28], inverse: channel
        relationship :c, Module1
      end

      expected_msg =
        "unknown relationship :x in Hologram.Query.StageTest.KnownRelationshipsFixture - known relationships and derived fields: :a, :b, :c"

      assert_error MisuseError, expected_msg, fn ->
        include(KnownRelationshipsFixture, :x)
      end
    end

    test "raises on an unknown relationship" do
      expected_msg =
        "unknown relationship :x in Hologram.Test.Fixtures.Entity.Module3 - known relationships and derived fields: :a, :b, :c"

      assert_error MisuseError, expected_msg, fn ->
        include(Module3, :x)
      end
    end
  end

  describe "include/2 - derived fields" do
    test "includes a derived value" do
      query = include(Module32, :message_count)

      assert query.include == %{message_count: nil}
    end

    test "merges two includes of one derived value" do
      query =
        Module32
        |> include(:message_count)
        |> include(:message_count)

      assert query.include == %{message_count: nil}
    end

    test "merges two includes of one derived set" do
      query =
        Module32
        |> include(recent_messages: :channel)
        |> include(:recent_messages)

      assert query.include == %{
               recent_messages: %{base_term(Module33) | include: %{channel: base_term(Module32)}}
             }
    end

    test "includes a derived set" do
      query = include(Module32, :recent_messages)

      assert query.include == %{recent_messages: base_term(Module33)}
    end

    test "includes a derived field holding one row" do
      query = include(Module32, :first_message)

      assert query.include == %{first_message: base_term(Module33)}
    end

    test "nests an include under a derived set" do
      query = include(Module32, recent_messages: :channel)

      assert query.include == %{
               recent_messages: %{base_term(Module33) | include: %{channel: base_term(Module32)}}
             }
    end

    test "raises on an include under a derived value" do
      expected_msg =
        ":message_count is a :integer derived field in Hologram.Test.Fixtures.Entity.Module32 - nothing is included under it"

      assert_error MisuseError, expected_msg, fn ->
        include(Module32, message_count: :name)
      end
    end

    test "raises on a nil nested spec under a derived value" do
      expected_msg =
        ":message_count is a :integer derived field in Hologram.Test.Fixtures.Entity.Module32 - nothing is included under it"

      assert_error MisuseError, expected_msg, fn ->
        include(Module32, message_count: nil)
      end
    end
  end

  describe "include/3" do
    @fix "a value from the surrounding code is pinned: ^rel"

    test "builds the term include/2 builds" do
      assert include(Module3, [:a], [{:include, 0, :a, @fix, []}]) ==
               include(Module3, [:a])
    end

    test "names the fix a hint gives when it refuses an unknown relationship" do
      expected_msg =
        "unknown relationship :rel in Hologram.Test.Fixtures.Entity.Module3 - known relationships and derived fields: :a, :b, :c - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        include(Module3, :rel, [{:include, 0, :rel, @fix, []}])
      end
    end

    test "names the fix a hint gives when it refuses an unknown relationship in a list" do
      expected_msg =
        "unknown relationship :rel in Hologram.Test.Fixtures.Entity.Module3 - known relationships and derived fields: :a, :b, :c - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        include(Module3, [:a, :rel], [{:include, 0, :rel, @fix, []}])
      end
    end

    test "leaves out a hint for a name paired with a nested spec" do
      expected_msg =
        "unknown relationship :rel in Hologram.Test.Fixtures.Entity.Module3 - known relationships and derived fields: :a, :b, :c"

      assert_error MisuseError, expected_msg, fn ->
        include(Module3, [rel: [:x]], [{:include, 0, :rel, @fix, []}])
      end
    end

    test "names the fix a hint gives when it refuses an attribute" do
      expected_msg =
        ":c is an attribute in Hologram.Test.Fixtures.Entity.Module2 - only relationships and derived fields can be included - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        include(Module2, :c, [{:include, 0, :c, @fix, []}])
      end
    end

    # A nested spec is pinned whole or built from paths, neither of which the macros leave hints for.
    test "leaves out a hint for a name inside a nested spec" do
      expected_msg =
        "unknown relationship :rel in Hologram.Test.Fixtures.Entity.Module2 - known relationships and derived fields: "

      assert_error MisuseError, expected_msg, fn ->
        include(Module3, [a: [:rel]], [{:include, 0, :rel, @fix, []}])
      end
    end

    test "leaves out a hint for another name" do
      expected_msg =
        "unknown relationship :rel in Hologram.Test.Fixtures.Entity.Module3 - known relationships and derived fields: :a, :b, :c"

      assert_error MisuseError, expected_msg, fn ->
        include(Module3, :rel, [{:include, 0, :other, @fix, []}])
      end
    end
  end

  describe "increment/3" do
    test "records a positive amount as a delta" do
      entity = Module10.new(count: 5)

      result = increment(entity, :count, 2)

      assert result.__meta__ == %Metadata{attribute_ops: %{count: {:increment, 2}}}
    end

    test "previews the result on the struct's field" do
      entity = Module10.new(count: 5)

      result = increment(entity, :count, 2)

      assert result.count == 7
    end

    test "previews a second move on top of the first" do
      result =
        %{count: 5}
        |> Module10.new()
        |> increment(:count, 2)
        |> decrement(:count, 1)

      assert result.count == 6
    end

    test "moves down by a negative amount" do
      entity = Module10.new(count: 5)

      result = increment(entity, :count, -2)

      assert result.__meta__ == %Metadata{attribute_ops: %{count: {:increment, -2}}}
    end

    test "records nothing for a zero amount" do
      entity = Module10.new(count: 5)

      result = increment(entity, :count, 0)

      assert result.__meta__ == %Metadata{}
    end

    test "adds a second increment to the first" do
      result =
        %{count: 5}
        |> Module10.new()
        |> increment(:count, 2)
        |> increment(:count, 3)

      assert result.__meta__ == %Metadata{attribute_ops: %{count: {:increment, 5}}}
    end

    test "keeps the rest of the metadata" do
      result =
        %{count: 5}
        |> Module10.new()
        |> put_attribute(bio: "x")
        |> increment(:count, 1)

      assert result.__meta__.attribute_ops == %{bio: {:put, "x"}, count: {:increment, 1}}
    end

    test "folds into a put value recorded before it" do
      result =
        %{count: 5}
        |> Module10.new()
        |> put_attribute(count: 10)
        |> increment(:count, 1)

      assert result.__meta__ == %Metadata{attribute_ops: %{count: {:put, 11}}}
      assert result.count == 11
    end

    test "raises on an amount that is not an integer" do
      entity = Module10.new(count: 5)

      assert_error MisuseError, "increment takes an integer amount, got: 1.5", fn ->
        increment(entity, :count, 1.5)
      end

      assert_error MisuseError, ~s(increment takes an integer amount, got: "1"), fn ->
        increment(entity, :count, "1")
      end
    end

    test "raises on an optional integer attribute" do
      entity = Module10.new(count: 5)

      expected_msg =
        ":priority in Hologram.Test.Fixtures.Entity.Module10 is optional and can hold nil - increment moves attributes that always hold a number - declare it without optional: true, with a default"

      assert_error MisuseError, expected_msg, fn ->
        increment(entity, :priority, 1)
      end
    end

    test "raises on a non-integer attribute" do
      entity = Module10.new(count: 5)

      expected_msg =
        ":bio is a :string attribute of Hologram.Test.Fixtures.Entity.Module10 - increment moves integer attributes only"

      assert_error MisuseError, expected_msg, fn ->
        increment(entity, :bio, 1)
      end
    end

    test "raises on a relationship" do
      entity = Module3.new()

      expected_msg =
        ":b is a relationship in Hologram.Test.Fixtures.Entity.Module3 - increment moves integer attributes only"

      assert_error MisuseError, expected_msg, fn ->
        increment(entity, :b, 1)
      end
    end

    test "raises on a system attribute" do
      entity = Module10.new(count: 5)

      expected_msg =
        ":id is a system attribute of Hologram.Test.Fixtures.Entity.Module10 - it is managed automatically and can't be moved"

      assert_error MisuseError, expected_msg, fn ->
        increment(entity, :id, 1)
      end
    end

    test "raises on an unknown name" do
      entity = Module10.new(count: 5)

      expected_msg =
        "unknown attribute :nope in Hologram.Test.Fixtures.Entity.Module10 - known counters: :count"

      assert_error MisuseError, expected_msg, fn ->
        increment(entity, :nope, 1)
      end
    end

    test "raises when the entity is not an entity struct" do
      assert_error MisuseError, ~s(increment takes an entity struct, got: "x"), fn ->
        increment(wrap_term("x"), :count, 1)
      end
    end

    test "prints a query term passed where an entity struct goes" do
      term = wrap_term(take(Module10, 10))

      assert_error MisuseError,
                   "increment takes an entity struct, got: #{inspect(term)}",
                   fn -> increment(term, :count, 1) end
    end

    test "raises when the struct's field holds nil" do
      entity = Module10.new()

      expected_msg =
        ":count in Hologram.Test.Fixtures.Entity.Module10 holds nil - a counter always holds a number, so there is nothing for increment to move - read the row first, or give the attribute a default"

      assert_error MisuseError, expected_msg, fn ->
        increment(entity, :count, 1)
      end
    end

    test "raises when the struct's field holds the server-only placeholder" do
      entity =
        [balance: 5, label: "x"]
        |> Module21.new()
        |> Entity.strip_server_only()

      expected_msg =
        ":balance in Hologram.Test.Fixtures.Entity.Module21 holds %Hologram.Entity.ServerOnly{}, not a number - read the row first"

      assert_error MisuseError, expected_msg, fn ->
        increment(entity, :balance, 1)
      end
    end

    test "raises when the put value it would fold into is not an integer" do
      entity = Module10.new(count: 5)

      expected_msg =
        ":count in Hologram.Test.Fixtures.Entity.Module10 carries a put value that is not an integer (nil) - increment cannot move it"

      assert_error MisuseError, expected_msg, fn ->
        entity
        |> put_attribute(count: nil)
        |> increment(:count, 1)
      end
    end

    test "raises on a derived field" do
      expected_msg =
        ":message_count is a derived field of Hologram.Test.Fixtures.Entity.Module32 - it's computed from its definition, so it's read-only"

      assert_error MisuseError, expected_msg, fn ->
        increment(Module32.new(), :message_count, 1)
      end
    end
  end

  describe "inspect_name/1" do
    test "spells an attribute as inspect does" do
      assert inspect_name(:archived) == ":archived"
    end

    test "spells a path as it is written" do
      assert inspect_name([:channel, :org, :name]) == "channel.org.name"
    end

    test "spells a name of a row above as the name it carries" do
      assert inspect_name({:outer, 1, :archived}) == ":archived"
      assert inspect_name({:outer, 2, [:channel, :name]}) == "channel.name"
    end
  end

  describe "joining_row_refuses?/2" do
    test "holds for a none and an all whose truth helps" do
      assert joining_row_refuses?(:none, :positive)
      assert joining_row_refuses?(:all, :positive)
    end

    test "holds for an any whose truth hurts" do
      assert joining_row_refuses?(:any, :negative)
    end

    test "holds for every quantifier at a polarity that may go either way" do
      assert joining_row_refuses?(:any, :both)
      assert joining_row_refuses?(:none, :both)
      assert joining_row_refuses?(:all, :both)
    end

    test "fails for an any whose truth helps, and a none or an all whose truth hurts" do
      refute joining_row_refuses?(:any, :positive)
      refute joining_row_refuses?(:none, :negative)
      refute joining_row_refuses?(:all, :negative)
    end
  end

  describe "names_actor?/1" do
    test "holds for a predicate compared with the actor" do
      assert names_actor?([{:a, :==, 1}, {:owner_id, :!=, {:actor}}])
    end

    test "holds for the actor in an alternative and in a quantifier's condition" do
      assert names_actor?([{:or, [[{:a, :==, 1}], [{:owner_id, :==, {:actor}}]]}])
      assert names_actor?([{:any, {[:messages], [{:author_id, :==, {:actor}}]}}])
    end

    test "holds for logged_in() alone and in an alternative" do
      assert names_actor?([{:logged_in}])
      assert names_actor?([{:or, [[{:a, :==, 1}], [{:logged_in}]]}])
    end

    test "fails for clauses naming no actor" do
      refute names_actor?([{:a, :==, 1}, {:any, {[:messages], [{:b, :==, 2}]}}])
    end
  end

  describe "normalize/1" do
    test "keeps a sourced term's source and orders it by id" do
      query =
        Module28
        |> sourced([:labels])
        |> normalize()

      assert query == %Query{
               entity: Module29,
               sort: [{:id, :asc}],
               source: {Module28, [:labels]}
             }
    end

    test "orders a sourced term stating no order by its set's declared order, then by id" do
      query =
        Module28
        |> sourced([:channel, :messages])
        |> normalize()

      assert query.sort == [{:position, :asc}, {:id, :asc}]
    end

    test "orders a sourced term over a stored to-many by its declared order, then by id" do
      defmodule DeclaredStoredSourceOrderFixture do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module29

        relationship :labels, [Module29], sort: [name: :desc]
      end

      query =
        DeclaredStoredSourceOrderFixture
        |> sourced([:labels])
        |> normalize()

      assert query.sort == [{:name, :desc}, {:id, :asc}]
    end

    test "orders a sourced term by its own order over its set's declared one" do
      query =
        Module26
        |> sourced([:messages])
        |> sort(:body)
        |> normalize()

      assert query.sort == [{:body, :asc}, {:id, :asc}]
    end

    test "orders an included inverse set by its declared order, then by id" do
      query =
        Module26
        |> include(:messages)
        |> normalize()

      assert query.include.messages.sort == [{:position, :asc}, {:id, :asc}]
    end

    test "orders an included inverse set by a declared list, directions kept, then by id" do
      defmodule DeclaredListOrderFixture do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module28

        relationship :messages, [Module28], inverse: channel, sort: [position: :desc, body: :asc]
      end

      query =
        DeclaredListOrderFixture
        |> include(:messages)
        |> normalize()

      assert query.include.messages.sort == [{:position, :desc}, {:body, :asc}, {:id, :asc}]
    end

    test "orders an included stored to-many by its declared order, then by id" do
      defmodule DeclaredStoredOrderFixture do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module29

        relationship :labels, [Module29], sort: [name: :desc]
      end

      query =
        DeclaredStoredOrderFixture
        |> include(:labels)
        |> normalize()

      assert query.include.labels.sort == [{:name, :desc}, {:id, :asc}]
    end

    test "normalizes a term including an inverse the same way twice" do
      query =
        Module26
        |> include(:messages)
        |> normalize()

      assert normalize(query) == query
    end

    test "orders an included inverse set declaring no order by id" do
      query =
        Module29
        |> include(:messages)
        |> normalize()

      assert query.include.messages.sort == [{:id, :asc}]
    end

    test "gives an included single inverse no order" do
      query =
        Module26
        |> include(:topic)
        |> normalize()

      assert query.include.topic.sort == []
    end

    test "appends an ascending id tiebreaker after a placeholder ordering key" do
      query =
        Module2
        |> sort(%Placeholder{name: :sort})
        |> normalize()

      assert query.sort == [{{:placeholder, :sort}, :asc}, {:id, :asc}]
    end

    test "appends an ascending id tiebreaker to orderings" do
      query =
        Module2
        |> sort(:c)
        |> normalize()

      assert query.sort == [{:c, :asc}, {:id, :asc}]
    end

    test "defaults an empty ordering to the id order" do
      assert normalize(Module2) == %Query{entity: Module2, sort: [{:id, :asc}]}
    end

    test "drops the ordering from counting queries" do
      query =
        Module2
        |> sort(:c)
        |> count()
        |> normalize()

      assert query.sort == []
    end

    test "is idempotent" do
      normalized =
        Module3
        |> filter(id: "02wSyz8E9khZO82QLJOgGt")
        |> filter(
          or: [
            [c_id: "02wSyz8E9khZO82QLJOgH9"],
            [b_id: "02wSyz8E9khZO82QLJOgHP"]
          ]
        )
        |> include(:a)
        |> sort(:created_at)
        |> normalize()

      assert normalize(normalized) == normalized
    end

    test "keeps a trust mark" do
      query =
        Module2
        |> trust()
        |> normalize()

      assert query.trust == true
    end

    test "leaves orderings already keyed by id untouched" do
      query =
        Module2
        |> sort(id: :desc)
        |> normalize()

      assert query.sort == [{:id, :desc}]
    end

    test "normalizes includes nested under a to-one include" do
      query =
        Module5
        |> include(a: :a)
        |> normalize()

      nested_sub_term = query.include.a.include.a

      assert query.include.a.sort == []
      assert nested_sub_term.sort == [{:id, :asc}]
    end

    test "normalizes to-many sub-terms" do
      query =
        Module3
        |> narrowed_include(:a, &filter(&1, c: "x", a: true))
        |> normalize()

      assert query.include.a.filter == [{:a, :==, true}, {:c, :==, "x"}]
      assert query.include.a.sort == [{:id, :asc}]
    end

    test "skips ordering for to-one includes" do
      query =
        Module3
        |> include(:c)
        |> normalize()

      assert query.include.c.sort == []
    end

    test "sorts a disjunction before the predicates beside it" do
      query =
        Module2
        |> filter(a: true)
        |> filter(or: [[c: "x"], [b: 1]])
        |> normalize()

      assert query.filter == [{:or, [[{:b, :==, 1}], [{:c, :==, "x"}]]}, {:a, :==, true}]
    end

    test "sorts filter predicates canonically" do
      query =
        Module2
        |> filter(c: "x", a: true)
        |> normalize()

      assert query.filter == [{:a, :==, true}, {:c, :==, "x"}]
    end

    test "sorts the alternatives of a disjunction and the predicates inside them" do
      query =
        Module2
        |> filter(or: [[c: "x"], [b: 1, a: true]])
        |> normalize()

      assert query.filter == [{:or, [[{:a, :==, true}, {:b, :==, 1}], [{:c, :==, "x"}]]}]
    end

    test "sorts quantifiers among disjunctions, before the predicates beside them" do
      query =
        Module26
        |> filter(name: "general")
        |> filter(or: [[name: "b"], [name: "a"]])
        |> filter(none: {[:messages], [position: 2, body: "b"]}, any: {[:messages], []})
        |> normalize()

      assert query.filter == [
               {:any, {[:messages], []}},
               {:none, {[:messages], [{:body, :==, "b"}, {:position, :==, 2}]}},
               {:or, [[{:name, :==, "a"}], [{:name, :==, "b"}]]},
               {:name, :==, "general"}
             ]

      assert normalize(query) == query
    end

    test "sorts a nested quantifier's predicates" do
      query =
        Module26
        |> filter(
          any: {[:messages], [any: {[:labels], [name: "b", id: "02wLIRxqmq3AUo6vl2OW37"]}]}
        )
        |> normalize()

      assert query.filter == [
               {:any,
                {[:messages],
                 [
                   {:any, {[:labels], [{:id, :==, "02wLIRxqmq3AUo6vl2OW37"}, {:name, :==, "b"}]}}
                 ]}}
             ]

      assert normalize(query) == query
    end

    test "keeps a ranked ordering and appends the id tiebreaker, also in an included set" do
      ranked_entry = {{:ranked, :priority, [[:high], [:low, :medium]]}, :desc}
      items_term = %{base_term(Module17) | sort: [ranked_entry]}

      query = normalize(%{base_term(Module31) | include: %{items: items_term}})

      assert query.include.items.sort == [ranked_entry, {:id, :asc}]
      assert normalize(query) == query
    end

    test "normalizes what a derived set includes without ordering its rows" do
      query =
        Module32
        |> include([:message_count, recent_messages: :channel])
        |> normalize()

      assert query == %Query{
               entity: Module32,
               include: %{
                 message_count: nil,
                 recent_messages: %{
                   base_term(Module33)
                   | include: %{channel: base_term(Module32)}
                 }
               },
               sort: [{:id, :asc}]
             }
    end
  end

  describe "normalized_filter/1" do
    test "leaves a sorted filter as it is" do
      filter = [{:or, [[{:a, :==, true}], [{:b, :==, 1}]]}, {:c, :==, "x"}]

      assert normalized_filter(filter) == filter
    end

    test "sorts nested disjunctions recursively" do
      filter = [
        {:c, :==, 1},
        {:or, [[{:b, :==, 2}, {:or, [[{:z, :==, 1}], [{:y, :==, 1}]]}], [{:a, :==, 3}]]}
      ]

      assert normalized_filter(filter) == [
               {:or, [[{:or, [[{:y, :==, 1}], [{:z, :==, 1}]]}, {:b, :==, 2}], [{:a, :==, 3}]]},
               {:c, :==, 1}
             ]
    end
  end

  describe "one/1" do
    test "composes with other stages" do
      query =
        Module2
        |> filter(a: true)
        |> one()

      assert query.cardinality == :one
      assert query.filter == [{:a, :==, true}]
    end

    test "marks the query as single-result" do
      assert one(Module2) == %Query{cardinality: :one, entity: Module2}
    end

    test "raises when cardinality is already marked" do
      expected_msg = "cardinality is already set to :one"

      assert_error MisuseError, expected_msg, fn ->
        Module2
        |> one()
        |> one()
      end
    end
  end

  describe "ordered_references/2" do
    test "returns the names compared with each ordering operator" do
      filter = [{:a, :<, 1}, {:b, :<=, 2}, {:c, :>, 3}, {:d, :>=, 4}]

      assert ordered_references(filter, [[]]) == [{[], :a}, {[], :b}, {[], :c}, {[], :d}]
    end

    test "returns both sides of a comparison" do
      assert ordered_references([{:b, :<, {:attribute, [:c, :d]}}], [[]]) ==
               [{[], :b}, {[:c], :d}]
    end

    test "walks the alternatives of a disjunction" do
      filter = [{:or, [[{:a, :==, true}], [{:b, :>=, 1}]]}]

      assert ordered_references(filter, [[]]) == [{[], :b}]
    end

    test "returns a quantifier's names with the relationships to the row each is read on" do
      filter = [{:any, {[:messages], [{:a, :==, 1}, {:b, :>, {:attribute, {:outer, 1, :c}}}]}}]

      assert ordered_references(filter, [[:channel], []]) == [
               {[:channel, :messages], :b},
               {[:channel], :c}
             ]
    end

    test "resolves a name of an outer row through its prefix" do
      filter = [{:a, :<, {:attribute, {:outer, 1, :b}}}]

      assert ordered_references(filter, [[:messages], [:channel]]) == [
               {[:messages], :a},
               {[:channel], :b}
             ]
    end

    test "returns nothing compared another way" do
      filter = [
        {:a, :==, 1},
        {:b, :!=, {:attribute, :c}},
        {:d, :in, [1, 2]},
        {:e, :not_in, [1, 2]},
        {:f, :contains, "x"},
        {:g, :contains_exact, "x"},
        {:h, :starts_with, "x"},
        {:i, :starts_with_exact, "x"}
      ]

      assert ordered_references(filter, [[]]) == []
    end
  end

  describe "paginate/2" do
    test "accepts a placeholder page" do
      query = paginate(Module2, page: %Placeholder{name: :page}, size: 20)

      assert query.skip == {:placeholder, :page}
      assert query.take == 20
    end

    test "accepts a placeholder size" do
      query = paginate(Module2, page: 3, size: %Placeholder{name: :size})

      assert query.skip == {:placeholder, :size}
      assert query.take == {:placeholder, :size}
    end

    test "computes a zero skip for the first page" do
      query = paginate(Module2, page: 1, size: 20)

      assert query.take == 20
      assert query.skip == 0
    end

    test "replaces prior view bounds" do
      query =
        Module2
        |> take(10)
        |> paginate(page: 3, size: 20)

      assert query.take == 20
      assert query.skip == 40
    end

    test "sets the view bounds from page and size" do
      assert paginate(Module2, page: 3, size: 20) == %Query{
               entity: Module2,
               skip: 40,
               take: 20
             }
    end

    test "raises on a non-integer page" do
      expected_msg = ~s(page must be a positive integer, got: "2")

      assert_error MisuseError, expected_msg, fn ->
        paginate(Module2, page: "2", size: 20)
      end
    end

    test "raises on a non-positive page" do
      expected_msg = "page must be a positive integer, got: 0"

      assert_error MisuseError, expected_msg, fn ->
        paginate(Module2, page: 0, size: 20)
      end
    end

    test "raises on a non-positive size" do
      expected_msg = "size must be a positive integer, got: 0"

      assert_error MisuseError, expected_msg, fn ->
        paginate(Module2, page: 1, size: 0)
      end
    end

    test "raises on an unknown option" do
      expected_msg = "unknown paginate option :foo - supported options: :page, :size"

      assert_error MisuseError, expected_msg, fn ->
        paginate(Module2, page: 1, size: 20, foo: 1)
      end
    end

    test "raises on non-keyword options" do
      expected_msg = "paginate options must be a keyword list, got: 5"

      assert_error MisuseError, expected_msg, fn ->
        paginate(Module2, wrap_term(5))
      end
    end

    test "raises when the page option is missing" do
      expected_msg = "paginate requires the :page option"

      assert_error MisuseError, expected_msg, fn ->
        paginate(Module2, size: 20)
      end
    end
  end

  # The guard both executors pass a term through, for every position a placeholder can sit in.
  describe "assert_no_placeholders!/1" do
    test "passes a term holding no placeholder" do
      query =
        Module2
        |> filter(b: {:>=, 1})
        |> normalize()

      assert assert_no_placeholders!(query) == :ok
    end

    test "refuses a term holding a placeholder in any position" do
      for query <- [
            filter(Module2, b: {:>=, %Placeholder{name: :min_b}}),
            filter(Module2, [{%Placeholder{name: :min_b}, 5}]),
            take(Module2, %Placeholder{name: :min_b}),
            skip(Module2, %Placeholder{name: :min_b}),
            sort(Module2, [{%Placeholder{name: :min_b}, :asc}]),
            narrowed_include(Module3, :a, &filter(&1, c: %Placeholder{name: :min_b}))
          ] do
        assert_raise Hologram.MisuseError, ~r/holding the placeholder :min_b/, fn ->
          query
          |> normalize()
          |> assert_no_placeholders!()
        end
      end
    end
  end

  describe "placeholder_names/1" do
    test "collects placeholders from every position of a term" do
      query =
        Module2
        |> filter(b: {:>=, %Placeholder{name: :min_b}})
        |> filter([{%Placeholder{name: :field}, 5}])
        |> take(%Placeholder{name: :size})
        |> skip(%Placeholder{name: :start})
        |> sort([{%Placeholder{name: :sort}, %Placeholder{name: :dir}}])

      assert placeholder_names(query) == [:min_b, :field, :size, :start, :sort, :dir]
    end

    test "collects placeholders from include sub-terms" do
      query = narrowed_include(Module3, :a, &filter(&1, c: %Placeholder{name: :owner}))

      assert placeholder_names(query) == [:owner]
    end

    test "collects placeholders inside a quantifier's condition" do
      query =
        filter(Module26,
          any:
            {[:messages],
             [body: %Placeholder{name: :body}, position: {:>, %Placeholder{name: :min}}]}
        )

      assert placeholder_names(query) == [:body, :min]
    end

    test "collects placeholders inside a disjunction" do
      query =
        filter(Module2,
          or: [[b: %Placeholder{name: :min}], [c: %Placeholder{name: :search}]]
        )

      assert placeholder_names(query) == [:min, :search]
    end

    test "yields an empty list for a concrete term" do
      assert placeholder_names(filter(Module2, a: true)) == []
    end

    test "passes over an included derived value" do
      query = include(Module32, :message_count)

      assert placeholder_names(query) == []
    end
  end

  describe "predicate_references/1" do
    test "returns the compared attribute of every triple" do
      assert predicate_references([{:a, :==, true}, {:b, :>=, 3}]) == [{[], :a}, {[], :b}]
    end

    test "adds the attribute an operand names" do
      assert predicate_references([{:b, :<, {:attribute, :c}}, {:a, :==, true}]) ==
               [{[], :b}, {[], :c}, {[], :a}]
    end

    test "returns a path with the relationships it follows" do
      assert predicate_references([{[:a, :b, :c], :==, "x"}]) == [{[:a, :b], :c}]
    end

    test "returns the path an operand names" do
      assert predicate_references([{:c_id, :==, {:attribute, [:b, :id]}}]) ==
               [{[], :c_id}, {[:b], :id}]
    end

    test "walks the alternatives of a disjunction" do
      filter = [{:or, [[{:a, :==, true}], [{:b, :>=, {:attribute, :c}}]]}]

      assert predicate_references(filter) == [{[], :a}, {[], :b}, {[], :c}]
    end

    test "returns a quantifier's names with the relationships to the row each is read on" do
      filter = [
        {:any,
         {[:channel, :messages], [{:created_at, :>, {:attribute, {:outer, 1, :last_read_at}}}]}}
      ]

      assert predicate_references(filter) == [
               {[:channel, :messages], :created_at},
               {[], :last_read_at}
             ]
    end
  end

  describe "new_row_triples!/3" do
    test "builds a triple reading the row one level above" do
      assert new_row_triples!(Module2, [{{:outer, 1, :c}, {:==, "x"}}], []) ==
               [{{:outer, 1, :c}, :==, "x"}]
    end

    test "builds a triple of the row itself" do
      assert new_row_triples!(Module2, [c: {:==, "x"}], []) == [{:c, :==, "x"}]
    end

    test "builds a comparison of the row with the row above" do
      assert new_row_triples!(Module2, [c: {:!=, {:attribute, {:outer, 1, :c}}}], []) ==
               [{:c, :!=, {:attribute, {:outer, 1, :c}}}]
    end

    test "refuses a mistyped value for a name of the row above" do
      assert_error MisuseError,
                   "5 is not a value of attribute :c in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :string, which takes a UTF-8 string with no NUL byte",
                   fn -> new_row_triples!(Module2, [{{:outer, 1, :c}, {:==, 5}}], []) end
    end

    test "reads a hint at the depth of the clause, leaving the row above out" do
      hints = [{:key, 0, :nope, "a value from the surrounding code is pinned", []}]

      assert_error MisuseError,
                   "unknown attribute :nope in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - a value from the surrounding code is pinned",
                   fn -> new_row_triples!(Module2, [nope: {:==, {:attribute, :c}}], hints) end
    end

    test "reads a row field inside a quantifier on the rule's own row, not the new one" do
      row_field = %RowField{owner: Module32, name: :name}

      assert new_row_triples!(Module32, [any: {[:messages], [body: row_field]}], []) == [
               {:any, {[:messages], [{:body, :==, {:attribute, {:outer, 1, :name}}}]}}
             ]
    end

    test "builds a role and an operation check, alone and in an alternative" do
      predicates = [
        {{:has_role, :member}, [:b]},
        or: [[{{:can, :update}, [:b]}], [c: {:==, "x"}]]
      ]

      assert new_row_triples!(Module2, predicates, []) == [
               {:has_role, {:member, [:b]}},
               {:or, [[{:can, {:update, [:b]}}], [{:c, :==, "x"}]]}
             ]
    end

    test "refuses a role check whose chain names no relationships in an alternative" do
      alternative = [{{:has_role, :member}, [{:a}]}]

      assert_error MisuseError,
                   "an alternative of a disjunction is a non-empty list of name and value pairs, got: [{{:has_role, :member}, [{:a}]}]",
                   fn ->
                     new_row_triples!(Module3, [or: [alternative, [c: {:==, "x"}]]], [])
                   end
    end

    test "refuses a role check in an alternative outside an update line" do
      alternative = [{{:has_role, :member}, [:b]}]

      assert_error MisuseError,
                   "an alternative of a disjunction is a non-empty list of name and value pairs, got: [{{:has_role, :member}, [:b]}]",
                   fn ->
                     predicate_triples!(Module3, or: [alternative, [c: {:==, "x"}]])
                   end
    end

    test "refuses a row field at the top of the condition" do
      row_field = %RowField{owner: Module2, name: :c}

      assert_error MisuseError,
                   "{:outer, 0, :c} names no row above the condition it stands in, which has no row above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row",
                   fn -> new_row_triples!(Module2, [c: row_field], []) end
    end

    test "counts only the written rows when refusing a level past the new row" do
      assert_error MisuseError,
                   "{:outer, 2, :c} names no row above the condition it stands in, which has no row above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row",
                   fn ->
                     new_row_triples!(Module2, [c: {:==, {:attribute, {:outer, 2, :c}}}], [])
                   end
    end
  end

  # Guards rather than bug tests: a policy condition builds its clauses here, and names the acting
  # user with the actor leaf a filter refuses.
  describe "predicate_triples!/2" do
    # A bug test, unlike the guards below: a policy condition is refused a mistyped value as a
    # filter is.
    test "refuses a mistyped value in a policy condition" do
      assert_error MisuseError,
                   "5 is not a value of attribute :c in Hologram.Test.Fixtures.Entity.Module2 - the attribute has type :string, which takes a UTF-8 string with no NUL byte",
                   fn -> predicate_triples!(Module2, c: 5) end
    end

    test "builds an actor triple" do
      assert predicate_triples!(Module3, c_id: {:!=, {:actor}}) == [{:c_id, :!=, {:actor}}]
    end

    test "builds an actor triple for a path to a uuid attribute" do
      assert predicate_triples!(Module3, [{[:b, :id], {:actor}}]) == [{[:b, :id], :==, {:actor}}]
    end

    test "builds a logged_in() triple" do
      assert predicate_triples!(Module3, [{:logged_in}, {:c_id, {:!=, nil}}]) == [
               {:logged_in},
               {:c_id, :!=, nil}
             ]
    end

    test "raises on the actor compared with an attribute that isn't a uuid" do
      expected_msg =
        "user_id() requires an id attribute - attribute b.c in Hologram.Test.Fixtures.Entity.Module3 has type :string"

      assert_error MisuseError, expected_msg, fn ->
        predicate_triples!(Module3, [{[:b, :c], {:actor}}])
      end
    end
  end

  describe "pinned_value/1" do
    test "returns a value that is no tuple" do
      for value <- [nil, "my_value", 7, :my_value, ~D[2026-01-02], [1, 2], %{a: 1}] do
        assert pinned_value(value) == value
      end
    end

    test "raises on a tuple" do
      assert_error Hologram.MisuseError,
                   "a pinned value can't be a tuple, got: {:attribute, :title} - to compare with another attribute, write its name without the pin",
                   fn -> pinned_value({:attribute, :title}) end
    end
  end

  describe "put_attribute/2" do
    test "accepts a map of values" do
      entity = Module2.new(c: "x")

      result = put_attribute(entity, %{b: 7})

      assert result.b == 7
      assert result.__meta__ == %Metadata{attribute_ops: %{b: {:put, 7}}}
    end

    test "keeps the rest of the metadata" do
      metadata = %Metadata{claim: :trust, relationship_ops: %{{:a, "x"} => :add}}
      entity = %{Module3.new() | __meta__: metadata}

      result = put_attribute(entity, b_id: Entity.generate_id())

      assert result.__meta__.claim == :trust
      assert result.__meta__.relationship_ops == %{{:a, "x"} => :add}
    end

    test "merges into the changes already recorded, the later value replacing the earlier" do
      result =
        %{c: "x"}
        |> Module2.new()
        |> put_attribute(a: true, c: "y")
        |> put_attribute(c: "z")

      assert result.c == "z"
      assert result.__meta__ == %Metadata{attribute_ops: %{a: {:put, true}, c: {:put, "z"}}}
    end

    test "sets a to-one reference field" do
      target_id = Entity.generate_id()
      entity = Module3.new()

      result = put_attribute(entity, b_id: target_id)

      assert result.b_id == target_id
      assert result.__meta__ == %Metadata{attribute_ops: %{b_id: {:put, target_id}}}
    end

    test "sets the values on the struct and records them as changes" do
      entity = Module2.new(c: "x")

      result = put_attribute(entity, a: true, c: "y")

      assert result.a == true
      assert result.c == "y"
      assert result.__meta__ == %Metadata{attribute_ops: %{a: {:put, true}, c: {:put, "y"}}}
    end

    test "replaces a delta recorded before it" do
      result =
        %{count: 5}
        |> Module10.new()
        |> increment(:count, 1)
        |> put_attribute(count: 10)

      assert result.__meta__ == %Metadata{attribute_ops: %{count: {:put, 10}}}
    end

    test "raises on a system attribute name" do
      entity = Module2.new(c: "x")

      expected_msg =
        ":id is a system attribute of Hologram.Test.Fixtures.Entity.Module2 - it is managed automatically and can't be put"

      assert_error MisuseError, expected_msg, fn ->
        put_attribute(entity, id: Entity.generate_id())
      end
    end

    test "raises on a to-many relationship name" do
      entity = Module3.new()

      expected_msg =
        ":a is a relationship in Hologram.Test.Fixtures.Entity.Module3 - only attributes can be put - add its edges via add_relationship"

      assert_error MisuseError, expected_msg, fn ->
        put_attribute(entity, a: [])
      end
    end

    test "raises on an inverse relationship name" do
      entity = Module26.new()

      expected_msg =
        ":messages is an inverse relationship in Hologram.Test.Fixtures.Entity.Module26 - only attributes can be put - it reads the channel_id reference of Hologram.Test.Fixtures.Entity.Module28, so write that instead"

      assert_error MisuseError, expected_msg, fn ->
        put_attribute(entity, messages: [])
      end
    end

    test "raises the update refusal on a job's actor" do
      job = JobModule1.new()

      expected_msg =
        ":actor of Hologram.Test.Fixtures.Job.Module1 is set by the framework - an update can't change it"

      assert_error MisuseError, expected_msg, fn -> put_attribute(job, :actor, nil) end
      assert_error MisuseError, expected_msg, fn -> put_attribute(job, actor: nil) end
    end

    test "leaves a job's framework field the struct holds in its columns for the update to refuse" do
      assert put_attribute(JobModule1.new(), :actor_id, nil).__meta__.attribute_ops == %{
               actor_id: {:put, nil}
             }
    end

    test "raises on a to-one relationship name" do
      entity = Module3.new()

      expected_msg =
        ":c is a relationship in Hologram.Test.Fixtures.Entity.Module3 - only attributes can be put - set its reference via :c_id"

      assert_error MisuseError, expected_msg, fn ->
        put_attribute(entity, c: Module1.new())
      end
    end

    test "raises on an unknown name" do
      entity = Module3.new()

      expected_msg =
        "unknown attribute :nope in Hologram.Test.Fixtures.Entity.Module3 - known attributes: :b_id, :c_id"

      assert_error MisuseError, expected_msg, fn ->
        put_attribute(entity, nope: 1)
      end
    end

    test "raises when the entity is not an entity struct" do
      assert_error MisuseError, ~s(put_attribute takes an entity struct, got: "x"), fn ->
        put_attribute(wrap_term("x"), a: true)
      end

      assert_error MisuseError,
                   "put_attribute takes an entity struct, got: Hologram.Test.Fixtures.Entity.Module2",
                   fn -> put_attribute(wrap_term(Module2), a: true) end
    end

    test "prints a query term passed where an entity struct goes" do
      term = wrap_term(take(Module2, 10))

      assert_error MisuseError,
                   "put_attribute takes an entity struct, got: #{inspect(term)}",
                   fn -> put_attribute(term, a: true) end
    end

    test "prints a struct of another kind as the struct" do
      assert_error MisuseError,
                   "put_attribute takes an entity struct, got: ~D[2026-11-15]",
                   fn -> put_attribute(wrap_term(~D[2026-11-15]), a: true) end
    end

    test "raises when the values are neither a keyword list nor a map" do
      entity = Module2.new(c: "x")

      assert_error MisuseError,
                   "put_attribute takes a keyword list or a map of attribute values, got: [1, 2]",
                   fn -> put_attribute(entity, [1, 2]) end

      assert_error MisuseError,
                   ~s(put_attribute takes a keyword list or a map of attribute values, got: "a"),
                   fn -> put_attribute(entity, wrap_term("a")) end
    end

    test "raises on a derived field" do
      expected_msg =
        ":message_count is a derived field of Hologram.Test.Fixtures.Entity.Module32 - it's computed from its definition, so it's read-only"

      assert_error MisuseError, expected_msg, fn ->
        put_attribute(Module32.new(), message_count: 3)
      end
    end
  end

  describe "put_attribute/3" do
    test "sets the value on the struct and records it as a change" do
      entity = Module2.new(c: "x")

      result = put_attribute(entity, :a, true)

      assert result.a == true
      assert result.__meta__ == %Metadata{attribute_ops: %{a: {:put, true}}}
    end

    test "raises on an unknown name" do
      entity = Module2.new(c: "x")

      expected_msg =
        "unknown attribute :nope in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c"

      assert_error MisuseError, expected_msg, fn ->
        put_attribute(entity, :nope, 1)
      end
    end

    test "raises on a derived field" do
      expected_msg =
        ":message_count is a derived field of Hologram.Test.Fixtures.Entity.Module32 - it's computed from its definition, so it's read-only"

      assert_error MisuseError, expected_msg, fn ->
        put_attribute(Module32.new(), :message_count, 3)
      end
    end
  end

  describe "relationship_chains/1" do
    test "returns a quantifier's relationship" do
      assert relationship_chains([{:any, {[:messages], []}}]) == [[:messages]]
    end

    test "returns a quantifier's path and what its condition follows behind it" do
      filter = [
        {:any, {[:channel, :messages], [{[:author, :name], :==, "ada"}]}}
      ]

      assert relationship_chains(filter) == [
               [:channel, :messages],
               [:channel, :messages, :author]
             ]
    end

    test "returns nested quantifiers' relationships behind their parents'" do
      filter = [{:any, {[:channels], [{:none, {[:messages], []}}]}}]

      assert relationship_chains(filter) == [[:channels], [:channels, :messages]]
    end

    test "returns a source read on a row above behind that row's relationships" do
      filter = [{:any, {[:follows], [{:any, {{:outer, 1, [:replies]}, []}}]}}]

      assert relationship_chains(filter) == [[:follows], [:replies]]
    end

    test "returns the relationships of paths, operands and alternatives, each once" do
      filter = [
        {[:trip, :name], :==, "a"},
        {:or, [[{:a, :==, {:attribute, [:trip, :leg, :b]}}], [{[:trip, :name], :==, "b"}]]}
      ]

      assert relationship_chains(filter) == [[:trip], [:trip, :leg]]
    end

    test "returns nothing for attributes of the queried row" do
      filter = [{:a, :==, {:attribute, :b}}, {{:placeholder, :k}, :==, 1}]

      assert relationship_chains(filter) == []
    end

    test "returns a source read on a row above behind the relationships to that row" do
      filter = [
        {:any,
         {[:channels],
          [{:any, {[:messages], [{:any, {{:outer, 1, [:labels]}, [{:name, :==, "x"}]}}]}}]}}
      ]

      assert relationship_chains(filter) == [
               [:channels],
               [:channels, :messages],
               [:channels, :labels]
             ]
    end

    test "returns the relationships of a path a name of a row above follows" do
      filter = [{:any, {[:messages], [{:body, :==, {:attribute, {:outer, 1, [:org, :name]}}}]}}]

      assert relationship_chains(filter) == [[:messages], [:org]]
    end
  end

  describe "skip/2" do
    test "accepts a placeholder" do
      query = skip(Module2, %Placeholder{name: :start})

      assert query.skip == {:placeholder, :start}
    end

    test "replaces a prior skip" do
      query =
        Module2
        |> skip(20)
        |> skip(40)

      assert query.skip == 40
    end

    test "sets how many results it skips" do
      assert skip(Module2, 20) == %Query{entity: Module2, skip: 20}
    end

    test "raises on a negative count" do
      expected_msg = "skip must be a non-negative integer, got: -5"

      assert_error MisuseError, expected_msg, fn ->
        skip(Module2, -5)
      end
    end

    test "raises on a row field" do
      row_field = %RowField{owner: Module26, name: :name}

      expected_msg =
        "skip must be a non-negative integer, got: #{inspect(row_field)} - a bound is known when the query is built, and a row field has no value then"

      assert_error MisuseError, expected_msg, fn ->
        Module26
        |> sourced([:messages])
        |> skip(row_field)
      end
    end
  end

  describe "sort/2" do
    test "accepts a keyword spec with directions" do
      query = sort(Module2, b: :desc, c: :asc)

      assert query.sort == [{:b, :desc}, {:c, :asc}]
    end

    test "accepts a mixed list of names and direction tuples" do
      query = sort(Module2, [:c, {:b, :desc}])

      assert query.sort == [{:c, :asc}, {:b, :desc}]
    end

    test "accepts a placeholder as a bare spec" do
      query = sort(Module2, %Placeholder{name: :sort})

      assert query.sort == [{{:placeholder, :sort}, :asc}]
    end

    test "accepts a placeholder as a direction" do
      query = sort(Module2, c: %Placeholder{name: :dir})

      assert query.sort == [{:c, {:placeholder, :dir}}]
    end

    test "accepts a placeholder as an ordering key" do
      query = sort(Module2, [{%Placeholder{name: :sort}, :desc}])

      assert query.sort == [{{:placeholder, :sort}, :desc}]
    end

    test "composes with filtering" do
      query =
        Module2
        |> filter(a: true)
        |> sort(:c)

      assert query.filter == [{:a, :==, true}]
      assert query.sort == [{:c, :asc}]
    end

    test "defaults a bare attribute name to ascending" do
      assert sort(Module2, :c) == %Query{entity: Module2, sort: [{:c, :asc}]}
    end

    test "defaults list entries to ascending" do
      query = sort(Module2, [:c, :a])

      assert query.sort == [{:c, :asc}, {:a, :asc}]
    end

    test "replaces a prior sort" do
      query =
        Module2
        |> sort(:c)
        |> sort(b: :desc)

      assert query.sort == [{:b, :desc}]
    end

    test "sorts by a system attribute" do
      query = sort(Module2, :created_at)

      assert query.sort == [{:created_at, :asc}]
    end

    # The declared `values:` list is the order, so nothing about an enum keeps it from being an
    # ordering key - both executors sort by a value's position in that list.
    test "sorts by an enum attribute" do
      query = sort(Module4, :c)

      assert query.sort == [{:c, :asc}]
    end

    test "raises on a non-atom spec" do
      expected_msg = "sort spec must be an attribute name or a list, got: 123"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module2, 123)
      end
    end

    test "raises on a relationship name" do
      expected_msg =
        ":c is a relationship in Hologram.Test.Fixtures.Entity.Module3 - only attributes can be ordered"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module3, :c)
      end
    end

    test "raises on an invalid direction" do
      expected_msg = "invalid direction :down for attribute :b - use :asc or :desc"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module2, b: :down)
      end
    end

    test "raises on an invalid entry" do
      expected_msg =
        "invalid sort entry 123 - use an attribute name or an {attribute, :asc | :desc} tuple"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module2, [123])
      end
    end

    test "raises on a to-one reference field" do
      expected_msg =
        "unknown attribute :c_id in Hologram.Test.Fixtures.Entity.Module3 - known attributes: :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module3, :c_id)
      end
    end

    test "raises on an unknown attribute" do
      expected_msg =
        "unknown attribute :x in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module2, :x)
      end
    end
  end

  describe "sort/2 - derived fields" do
    test "sorts by a derived value" do
      query = sort(Module32, message_count: :desc)

      assert query.sort == [{:message_count, :desc}]
    end

    test "sorts by a derived enum" do
      query = sort(Module33, :tier)

      assert query.sort == [{:tier, :asc}]
    end

    test "raises on a derived string" do
      expected_msg =
        ":channel_name is a derived string in Hologram.Test.Fixtures.Entity.Module33 - a string is ordered by the sort key stored with it, which a computed string has none of"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module33, :channel_name)
      end
    end

    test "raises on a derived field holding a set" do
      expected_msg =
        ":recent_messages is a derived field holding a set of rows in Hologram.Test.Fixtures.Entity.Module32 - only attributes can be ordered"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module32, :recent_messages)
      end
    end

    test "raises on a derived field holding one row" do
      expected_msg =
        ":first_message is a derived field holding one row in Hologram.Test.Fixtures.Entity.Module32 - only attributes can be ordered"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module32, :first_message)
      end
    end

    test "raises on an unknown name, listing the derived values it can sort by" do
      expected_msg =
        "unknown attribute :nope in Hologram.Test.Fixtures.Entity.Module33 - known attributes: :body, :created_at, :id, :later_count, :position, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :tier, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module33, :nope)
      end
    end
  end

  describe "sourced/2" do
    test "reads an inverse set of the owning row" do
      assert sourced(Module26, [:messages]) == %Query{
               entity: Module28,
               source: {Module26, [:messages]}
             }
    end

    test "reads a stored to-many of the owning row" do
      assert sourced(Module28, [:labels]) == %Query{
               entity: Module29,
               source: {Module28, [:labels]}
             }
    end

    test "reads a set through a to-one" do
      assert sourced(Module28, [:channel, :messages]) == %Query{
               entity: Module28,
               source: {Module28, [:channel, :messages]}
             }
    end

    test "reads a set through a set" do
      assert sourced(Module26, [:messages, :labels]) == %Query{
               entity: Module29,
               source: {Module26, [:messages, :labels]}
             }
    end

    test "takes the stages of the queried type" do
      query =
        Module26
        |> sourced([:messages])
        |> filter(body: "hi")
        |> sort(:position)
        |> take(5)
        |> count()

      assert query == %Query{
               cardinality: :count,
               entity: Module28,
               filter: [{:body, :==, "hi"}],
               sort: [{:position, :asc}],
               source: {Module26, [:messages]},
               take: 5
             }
    end

    test "marks a sourced term as single-result" do
      query =
        Module28
        |> sourced([:channel, :messages])
        |> one()

      assert query == %Query{
               cardinality: :one,
               entity: Module28,
               source: {Module28, [:channel, :messages]}
             }
    end

    test "raises on an owner that is no entity type" do
      expected_msg =
        ":not_an_entity is not an entity type module - a derived field's query starts from a row of the entity type declaring it"

      assert_error MisuseError, expected_msg, fn ->
        sourced(wrap_term(:not_an_entity), [:messages])
      end
    end

    test "raises on an empty chain" do
      assert_error MisuseError,
                   "a derived field's query is sourced by a list of relationship names, got: []",
                   fn -> sourced(Module26, wrap_term([])) end
    end

    test "raises on a chain ending at a to-one" do
      expected_msg =
        ":channel is a to-one relationship in Hologram.Test.Fixtures.Entity.Module28 - a derived field's query reads a set - read the related row's attributes through a path: channel.<attribute>"

      assert_error MisuseError, expected_msg, fn -> sourced(Module28, [:channel]) end
    end

    test "raises on a chain ending at an inverse holding one row" do
      expected_msg =
        ":topic is an inverse relationship holding one row in Hologram.Test.Fixtures.Entity.Module26 - a derived field's query reads a set - read the related row's attributes through a path: topic.<attribute>"

      assert_error MisuseError, expected_msg, fn -> sourced(Module26, [:topic]) end
    end

    test "raises on a chain ending at an attribute" do
      expected_msg =
        ":name is an attribute in Hologram.Test.Fixtures.Entity.Module26 - a derived field's query names relationships"

      assert_error MisuseError, expected_msg, fn -> sourced(Module28, [:channel, :name]) end
    end

    test "raises on an unknown relationship" do
      expected_msg =
        "unknown relationship :replies in Hologram.Test.Fixtures.Entity.Module28 - known relationships: :channel, :labels"

      assert_error MisuseError, expected_msg, fn -> sourced(Module28, [:replies, :labels]) end
    end

    test "reads a derived set of the owning row" do
      assert sourced(Module32, [:recent_messages]) == %Query{
               entity: Module33,
               source: {Module32, [:recent_messages]}
             }
    end

    test "reads a derived set through a to-one" do
      assert sourced(Module33, [:channel, :recent_messages]) == %Query{
               entity: Module33,
               source: {Module33, [:channel, :recent_messages]}
             }
    end

    test "raises on a derived field holding one row" do
      expected_msg =
        ":first_message is a derived field holding one row in Hologram.Test.Fixtures.Entity.Module32 - a derived field's query reads a set"

      assert_error MisuseError, expected_msg, fn ->
        sourced(Module32, [:first_message])
      end
    end

    test "raises on a chain through a derived field" do
      expected_msg =
        ":recent_messages is a derived field in Hologram.Test.Fixtures.Entity.Module32 - a derived field's query goes through relationships, with a derived set only at its end"

      assert_error MisuseError, expected_msg, fn ->
        sourced(Module32, [:recent_messages, :channel])
      end
    end
  end

  describe "sort/3" do
    @fix "a value from the surrounding code is pinned: ^sort_field"

    test "builds the term sort/2 builds" do
      assert sort(Module2, [b: :desc], [{:sort, 0, :b, @fix, []}]) == sort(Module2, b: :desc)
    end

    test "names the fix a hint gives when it refuses an unknown attribute" do
      expected_msg =
        "unknown attribute :sort_field in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module2, :sort_field, [{:sort, 0, :sort_field, @fix, []}])
      end
    end

    test "names the fix a hint gives when it refuses an unknown attribute paired with a direction" do
      expected_msg =
        "unknown attribute :sort_field in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module2, [sort_field: :desc], [{:sort, 0, :sort_field, @fix, []}])
      end
    end

    test "names the fix a hint gives when it refuses a relationship" do
      expected_msg =
        ":b is a relationship in Hologram.Test.Fixtures.Entity.Module3 - only attributes can be ordered - #{@fix}"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module3, :b, [{:sort, 0, :b, @fix, []}])
      end
    end

    test "leaves out a hint with no fix" do
      expected_msg =
        "unknown attribute :sort_field in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module2, :sort_field, [{:sort, 0, :sort_field, nil, []}])
      end
    end

    test "leaves out a hint for another name" do
      expected_msg =
        "unknown attribute :sort_field in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error MisuseError, expected_msg, fn ->
        sort(Module2, :sort_field, [{:sort, 0, :other, @fix, []}])
      end
    end
  end

  describe "take/2" do
    test "accepts a placeholder" do
      query = take(Module2, %Placeholder{name: :size})

      assert query.take == {:placeholder, :size}
    end

    test "accepts zero" do
      query = take(Module2, 0)

      assert query.take == 0
    end

    test "composes with other stages" do
      query =
        Module2
        |> filter(a: true)
        |> take(50)

      assert query.filter == [{:a, :==, true}]
      assert query.take == 50
    end

    test "replaces a prior take" do
      query =
        Module2
        |> take(50)
        |> take(100)

      assert query.take == 100
    end

    test "sets how many results it takes" do
      assert take(Module2, 50) == %Query{entity: Module2, take: 50}
    end

    test "raises on a negative count" do
      expected_msg = "take must be a non-negative integer, got: -5"

      assert_error MisuseError, expected_msg, fn ->
        take(Module2, -5)
      end
    end

    test "raises on a non-integer count" do
      expected_msg = "take must be a non-negative integer, got: 5.0"

      assert_error MisuseError, expected_msg, fn ->
        take(Module2, wrap_term(5.0))
      end
    end

    test "raises on a row field" do
      row_field = %RowField{owner: Module26, name: :name}

      expected_msg =
        "take must be a non-negative integer, got: #{inspect(row_field)} - a bound is known when the query is built, and a row field has no value then"

      assert_error MisuseError, expected_msg, fn ->
        Module26
        |> sourced([:messages])
        |> take(row_field)
      end
    end
  end

  describe "triples/1" do
    test "returns the predicates of a flat filter unchanged" do
      filter = [{:a, :==, true}, {:b, :>=, 3}]

      assert triples(filter) == filter
    end

    test "walks nested disjunctions" do
      filter = [
        {:or, [[{:a, :==, true}, {:or, [[{:b, :==, 1}], [{:b, :==, 2}]]}], [{:c, :==, "x"}]]}
      ]

      assert triples(filter) == [{:a, :==, true}, {:b, :==, 1}, {:b, :==, 2}, {:c, :==, "x"}]
    end

    test "walks the alternatives of a disjunction in order" do
      filter = [{:or, [[{:a, :==, true}], [{:b, :>=, 3}, {:c, :==, "x"}]]}, {:d, :==, 1}]

      assert triples(filter) == [{:a, :==, true}, {:b, :>=, 3}, {:c, :==, "x"}, {:d, :==, 1}]
    end

    test "resolves a quantifier's names against the queried row" do
      filter = [
        {:any,
         {[:channel, :messages], [{:created_at, :>, {:attribute, {:outer, 1, :last_read_at}}}]}}
      ]

      assert triples(filter) == [
               {[:channel, :messages, :created_at], :>, {:attribute, :last_read_at}}
             ]
    end

    test "resolves a path a quantifier's condition reads and a name of the row above on the left" do
      filter = [
        {:any,
         {[:messages],
          [{[:author, :name], :==, "ada"}, {{:outer, 1, [:org, :name]}, :==, "acme"}]}}
      ]

      assert triples(filter) == [
               {[:messages, :author, :name], :==, "ada"},
               {[:org, :name], :==, "acme"}
             ]
    end

    test "resolves the names of nested quantifiers against the rows they reach" do
      filter = [
        {:any,
         {[:channels],
          [
            {:any,
             {[:messages],
              [
                {:created_at, :>, {:attribute, {:outer, 1, :archived_at}}},
                {:body, :==, {:attribute, {:outer, 2, :name}}}
              ]}}
          ]}}
      ]

      assert triples(filter) == [
               {[:channels, :messages, :created_at], :>, {:attribute, [:channels, :archived_at]}},
               {[:channels, :messages, :body], :==, {:attribute, :name}}
             ]
    end

    test "resolves the names under a source read on a row above" do
      filter = [
        {:any, {[:follows], [{:any, {{:outer, 1, [:replies]}, [{:body, :==, "x"}]}}]}}
      ]

      assert triples(filter) == [{[:replies, :body], :==, "x"}]
    end

    test "resolves the names under a source read on a row above that lies below the queried row" do
      filter = [
        {:any,
         {[:channels],
          [{:any, {[:messages], [{:any, {{:outer, 1, [:labels]}, [{:name, :==, "x"}]}}]}}]}}
      ]

      assert triples(filter) == [{[:channels, :labels, :name], :==, "x"}]
    end

    test "keeps a placeholder key inside a quantifier's condition" do
      filter = [{:any, {[:messages], [{{:placeholder, :field}, :==, 1}]}}]

      assert triples(filter) == [{{:placeholder, :field}, :==, 1}]
    end
  end

  describe "trust/1" do
    test "keeps the rest of the metadata" do
      result =
        %{c: "x"}
        |> Module2.new()
        |> put_attribute(a: true)
        |> trust()

      assert result.__meta__.attribute_ops == %{a: {:put, true}}
      assert result.__meta__.claim == :trust
    end

    test "records the claim" do
      entity = Module2.new(c: "x")

      result = trust(entity)

      assert result.__meta__ == %Metadata{claim: :trust}
    end

    test "marks a query term as trusted, keeping its stages" do
      result =
        Module2
        |> filter(a: true)
        |> trust()

      assert result.filter == [{:a, :==, true}]
      assert result.trust == true
    end

    test "marks an entity type's query as trusted" do
      assert trust(Module2) == %Query{entity: Module2, trust: true}
    end

    test "raises when the subject is neither an entity struct, an entity type nor a query term" do
      expected_msg =
        ~s("x" is not an entity type module or a query term - a query starts from a module with the "use Hologram.Entity" directive)

      assert_error MisuseError, expected_msg, fn ->
        trust(wrap_term("x"))
      end
    end

    test "raises when the struct already carries a trust claim" do
      entity = Module2.new(c: "x")

      expected_msg =
        "Hologram.Test.Fixtures.Entity.Module2 already carries a claim (:trust) - a write claims exactly one authority"

      assert_error MisuseError, expected_msg, fn ->
        entity
        |> trust()
        |> trust()
      end
    end
  end

  describe "written_names/1" do
    test "returns the keys of a predicate list" do
      assert written_names(a: true, b: {:>=, 3}) == [:a, :b]
    end

    test "adds the name an operand carries, bare or under an operator" do
      assert written_names(a: {:attribute, :b}, c: {:<, {:attribute, :d}}) == [:a, :b, :c, :d]
    end

    test "adds the name the operand of a search with options carries" do
      assert written_names(a: {:contains, {:attribute, :b}, mode: :exact}) == [:a, :b]
    end

    test "adds the names the operands of an operator list carry" do
      assert written_names(a: [{:>, {:attribute, :b}}, {:<, 3}, {:!=, {:attribute, :c}}]) ==
               [:a, :b, :c]
    end

    test "walks the lists of an or entry" do
      assert written_names(a: 1, or: [[b: 2], [c: {:attribute, :d}]]) == [:a, :b, :c, :d]
    end

    test "returns a path as its list" do
      assert written_names([{[:a, :b], {:==, {:attribute, [:c, :d]}}}]) == [[:a, :b], [:c, :d]]
    end

    test "returns or for an or entry that is not a list of lists" do
      assert written_names(or: [1, 2]) == [:or]
    end

    test "passes over a list that is not a path" do
      assert written_names([{[%Placeholder{name: :field}, :x], {:attribute, [:y]}}, a: 1]) == [:a]
    end

    test "passes over a placeholder key" do
      assert written_names([{%Placeholder{name: :field}, 1}]) == []
    end

    test "returns a quantifier's relationship, not the names of its condition" do
      assert written_names(any: {[:messages], [body: "x"]}) == [:messages]
    end

    test "returns a quantifier's path as its list" do
      assert written_names(none: {[:channel, :messages], []}) == [[:channel, :messages]]
    end

    test "passes over a quantifier read on a row above" do
      assert written_names(any: {{:outer, 1, [:messages]}, []}) == []
    end

    test "passes over a quantifier with no relationship" do
      assert written_names(any: {[], []}) == []
    end

    test "returns an attribute named like a quantifier holding an operator tuple" do
      assert written_names(any: {:in, [1, 2]}) == [:any]
    end
  end
end
