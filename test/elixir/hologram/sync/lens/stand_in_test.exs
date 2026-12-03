defmodule Hologram.Sync.Lens.StandInTest do
  use Hologram.Test.BasicCase, async: true

  import ExUnit.CaptureLog
  import Hologram.Sync.Lens.StandIn

  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.Sync.Lens

  @trip_id "02wLIRxqmq3AUo6vl2OW36"
  @user_id "02wLIRxqmq3AUo6vl2OW37"
  @uuid "0b9e3c5a-4c8f-4a1e-9f3d-2b6a7c8d9e0f"

  # The functions a migration's fn values would be hoisted to.
  defmodule Functions do
    @spec fail(any) :: no_return
    def fail(_value), do: raise("boom")

    @spec report(any) :: no_return
    def report(value) do
      send(self(), {:called, value})

      raise "boom"
    end

    @spec shout(any) :: String.t()
    def shout(nil), do: "NONE"

    def shout(value), do: String.upcase(value)

    @spec throw_it(any) :: no_return
    def throw_it(value), do: throw(value)

    @spec unknown_status(any) :: atom
    def unknown_status(_value), do: :unknown

    @spec wrong_type(any) :: integer
    def wrong_type(_value), do: 1
  end

  defp model(attributes, relationships \\ []) do
    entry = %{attributes: attributes, relationships: relationships, roles: [], uniques: []}
    user = %{attributes: [], relationships: [], roles: [], uniques: []}

    %{Model.empty() | entities: %{MyApp.Trip => entry, MyApp.User => user}}
  end

  defp op(kind, fields), do: Enum.into(fields, %{op: kind, entity: MyApp.Trip, line: 3})

  defp add_value(value, opts \\ []),
    do: op(:add_enum_value, attribute: :status, value: value, opts: opts)

  defp delete(name), do: op(:delete_attribute, name: name)

  defp delete(name, value), do: op(:delete_attribute, name: name, opts: [old_clients_get: value])

  defp modify(name, changes), do: op(:modify_attribute, name: name, changes: changes)

  defp rename(from, to), do: op(:rename_attribute, from: from, to: to)

  defp rename_value(from, to),
    do: op(:rename_enum_value, attribute: :status, from: from, to: to)

  defp expression(term), do: %Value{term: term}

  defp name(name), do: expression({:name, [name]})

  defp function(function, args),
    do: %Value{args: args, term: {:function, Functions, function, args}}

  # A fn reading a constant alone, as after a delete of the field it read.
  defp constant_report do
    model = model([{:name, :string, []}, {:title, :string, []}])

    :title
    |> delete(function(:report, [:name]))
    |> option!(model)
    |> after_ops!([delete(:name, "none")], model([{:name, :string, []}]))
  end

  # The stand-in the first op gives, or the given one, rewritten by the ops in order.
  defp after_ops(stand_in, ops, model) do
    ops
    |> Enum.reduce_while({{:ok, stand_in}, model}, fn op, {{:ok, stand_in}, model} ->
      next_model = Model.fold_op(model, op)

      case rewrite(stand_in, op, MyApp.Trip, {model, next_model}) do
        {:ok, _rewritten} = result -> {:cont, {result, next_model}}
        :unservable -> {:halt, {:unservable, next_model}}
      end
    end)
    |> elem(0)
  end

  defp after_ops!(stand_in, ops, model) do
    {:ok, rewritten} = after_ops(stand_in, ops, model)

    rewritten
  end

  defp option(op, model), do: from_option(op, {model, Model.fold_op(model, op)})

  defp option!(op, model) do
    {:ok, stand_in} = option(op, model)

    stand_in
  end

  defp status(values, opts \\ []), do: {:status, :enum, [{:values, values} | opts]}

  describe "always_nil?/1" do
    test "is true for what reads no field and comes out as nil" do
      second = expression({:at, {:split, {:name, [:name]}, {:value, " - "}}, {:value, 1}})

      split =
        :title
        |> delete(second)
        |> option!(model([{:name, :string, []}, {:title, :string, []}]))

      assert always_nil?({:constant, nil})
      assert always_nil?({:labels, %{done: :closed}, {:constant, nil}})

      assert split
             |> after_ops!([delete(:name, "none")], model([{:name, :string, []}]))
             |> always_nil?()
    end

    test "is false for another constant, one with no value and a field" do
      refute always_nil?({:constant, "none"})
      refute always_nil?({:labels, %{stuck: Lens.new_since()}, {:constant, :stuck}})
      refute always_nil?({:field, :title})
    end

    test "is false for a fn, without calling it" do
      refute always_nil?(constant_report())
      refute_received {:called, _value}
    end
  end

  describe "cast_back/2" do
    test "tells the pairs whose values all cast back" do
      for {from_type, to_type} <- [float: :string, id: :uuid, integer: :string, uuid: :id] do
        assert cast_back(from_type, to_type) == :exact
      end
    end

    test "tells the pairs with values that don't" do
      for {from_type, to_type} <- [
            date: :datetime,
            datetime: :date,
            float: :integer,
            integer: :float,
            string: :float,
            string: :integer
          ] do
        assert cast_back(from_type, to_type) == :partial
      end
    end

    test "tells the pairs with no cast back" do
      for to_type <- [:boolean, :date, :datetime, :enum, :id, :time, :uuid] do
        assert cast_back(:string, to_type) == :none
      end

      assert cast_back(:enum, :string) == :none
      assert cast_back(:boolean, :integer) == :none
    end
  end

  describe "fields/1" do
    test "gives the fields read, each once and sorted" do
      model = model([{:a, :string, []}, {:b, :string, []}, {:title, :string, []}])

      value = expression({:concat, [{:name, [:b]}, {:value, "-"}, {:name, [:a]}, {:name, [:b]}]})

      assert fields(option!(delete(:title, value), model)) == [:a, :b]
    end

    test "gives the current names" do
      model = model([{:name, :string, []}, {:title, :string, []}])

      stand_in =
        :title
        |> delete(name(:name))
        |> option!(model)
        |> after_ops!([rename(:name, :label)], model([{:name, :string, []}]))

      assert fields(stand_in) == [:label]
    end

    test "gives the fields of every node" do
      assert fields({:labels, %{}, {:field, :a}}) == [:a]
      assert fields({:cast, :integer, :string, {:field, :a}}) == [:a]
      assert fields({:when_nil, {:field, :b}, {:field, :a}}) == [:a, :b]
      assert fields({:constant, 1}) == []
    end
  end

  describe "from_option/2" do
    test "gives a constant" do
      model = model([{:title, :string, []}])

      assert option(delete(:title, "none"), model) == {:ok, {:constant, "none"}}
    end

    test "gives a constant as its type stores it" do
      model = model([{:price, :float, []}])

      assert {:ok, {:constant, value}} = option(delete(:price, 2), model)
      assert value === 2.0
    end

    test "gives an enum constant" do
      model = model([status([:done, :open])])

      assert option(delete(:status, :open), model) == {:ok, {:constant, :open}}
    end

    test "gives nil and the empty set" do
      attribute_model = model([{:title, :string, optional: true}])

      assert option(delete(:title, nil), attribute_model) == {:ok, {:constant, nil}}

      op = op(:delete_relationship, name: :users, opts: [old_clients_get: []])

      assert option(op, model([], [{:users, [MyApp.User], []}])) == {:ok, {:constant, []}}
    end

    test "gives an expression reading the fields it names" do
      model = model([{:name, :string, []}, {:title, :string, []}])

      assert {:ok, {:term, {:name, [:name], :string}, %{name: {:field, :name}}, _origin}} =
               option(delete(:title, name(:name)), model)
    end

    test "resolves a type change's value for the type before it" do
      model = model([{:count, :integer, []}])
      op = modify(:count, type: :string, old_clients_get: 0)

      assert option(op, model) == {:ok, {:constant, 0}}
    end

    test "reads a to-one's reference" do
      model =
        model([], [{:creator, MyApp.User, []}, {:owner, MyApp.User, []}])

      op = op(:delete_relationship, name: :owner, opts: [old_clients_get: name(:creator_id)])
      stand_in = option!(op, model)

      assert fields(stand_in) == [:creator_id]
      assert value(stand_in, %{creator_id: @user_id}) == {:ok, @user_id}
    end

    test "reads an entity as its to-one's reference" do
      model =
        model([], [{:creator, MyApp.User, []}, {:owner, MyApp.User, []}])

      [entity, id] =
        for name <- [:creator, :creator_id] do
          op = op(:delete_relationship, name: :owner, opts: [old_clients_get: name(name)])

          option!(op, model)
        end

      assert entity == id
    end

    test "is unservable without the option" do
      assert option(delete(:title), model([{:title, :string, []}])) == :unservable
    end

    test "is unservable for a value reading related rows" do
      entry = %{
        attributes: [{:title, :string, []}],
        relationships: [{:owner, MyApp.User, []}],
        roles: [],
        uniques: []
      }

      user = %{attributes: [{:name, :string, []}], relationships: [], roles: [], uniques: []}
      model = %{Model.empty() | entities: %{MyApp.Trip => entry, MyApp.User => user}}

      op = delete(:title, expression({:name, [:owner, :name]}))

      assert option(op, model) == :unservable
    end
  end

  describe "labels/1" do
    test "gives the labels at every depth" do
      inner = {:labels, %{done: :closed}, {:field, :state}}
      other = {:labels, %{stuck: Lens.new_since()}, {:constant, :stuck}}
      term = {:term, {:name, [:state], :string}, %{state: inner}, %{}}

      assert labels({:labels, %{fin: :done}, term}) == [%{fin: :done}, %{done: :closed}]
      assert labels({:when_nil, inner, other}) == [%{done: :closed}, %{stuck: :"$new"}]
      assert labels({:cast, :integer, :string, inner}) == [%{done: :closed}]
    end

    test "gives none for a field and a constant" do
      assert labels({:field, :state}) == []
      assert labels({:reference, :owner_id}) == []
      assert labels({:constant, :open}) == []
    end
  end

  describe "may_give_none?/1" do
    test "judges labels and casts around a constant by its value" do
      labels = %{stuck: Lens.new_since()}

      refute may_give_none?({:labels, labels, {:constant, :open}})
      assert may_give_none?({:labels, labels, {:constant, :stuck}})

      refute may_give_none?({:cast, :float, :integer, {:constant, 7.0}})
      assert may_give_none?({:cast, :float, :integer, {:constant, 7.5}})
    end

    test "is false for a field, a constant and an expression over fields" do
      model = model([{:name, :string, []}, {:title, :string, []}])

      refute may_give_none?({:field, :title})
      refute may_give_none?({:constant, nil})
      refute may_give_none?(option!(delete(:title, name(:name)), model))
    end

    test "is true for an enum value new since" do
      refute may_give_none?({:labels, %{doing: :open}, {:field, :status}})
      assert may_give_none?({:labels, %{doing: :"$new"}, {:field, :status}})
    end

    test "is true for a cast back some values don't fit" do
      refute may_give_none?({:cast, :integer, :string, {:field, :count}})
      assert may_give_none?({:cast, :float, :integer, {:field, :count}})
    end

    test "is true for a fn" do
      model = model([{:name, :string, []}, {:title, :string, []}])

      assert may_give_none?(option!(delete(:title, function(:shout, [:name])), model))
    end

    test "asks what's inside" do
      none = {:cast, :float, :integer, {:field, :count}}

      assert may_give_none?({:labels, %{}, none})
      assert may_give_none?({:cast, :integer, :string, none})
      assert may_give_none?({:when_nil, none, {:constant, 1}})
      assert may_give_none?({:when_nil, {:field, :count}, none})
      assert may_give_none?({:term, {:name, [:count], :integer}, %{count: none}, %{}})
    end
  end

  describe "never_gives?/1" do
    setup do
      [none: {:labels, %{stuck: Lens.new_since()}, {:constant, :stuck}}]
    end

    test "is true for a constant the older model has no value for", %{none: none} do
      assert never_gives?(none)
      assert never_gives?({:cast, :float, :integer, {:constant, 7.5}})
    end

    test "is true for what needs one, whatever else it reads", %{none: none} do
      coalesce = {:coalesce, [{:name, [:state], :string}, {:name, [:title], :string}]}

      assert never_gives?({:labels, %{}, none})
      assert never_gives?({:cast, :integer, :string, none})
      assert never_gives?({:when_nil, none, {:constant, :open}})
      assert never_gives?({:term, coalesce, %{state: none, title: {:field, :title}}, %{}})
    end

    test "is false for a fn, without calling it" do
      stand_in = constant_report()

      refute never_gives?(stand_in)
      refute never_gives?({:labels, %{}, stand_in})
      refute never_gives?({:when_nil, stand_in, {:constant, "none"}})
      refute_received {:called, _value}

      capture_log(fn -> assert value(stand_in, %{}) == :none end)
      assert_received {:called, "none"}
    end

    test "is false for what some row may have a value for", %{none: none} do
      refute never_gives?({:constant, nil})
      refute never_gives?({:field, :status})
      refute never_gives?({:labels, %{stuck: :"$new"}, {:field, :status}})
      refute never_gives?({:labels, %{stuck: :"$new"}, {:constant, :open}})
      refute never_gives?({:when_nil, {:field, :status}, none})
    end
  end

  describe "nilable?/3" do
    setup do
      attributes = [{:maybe, :string, optional: true}, {:title, :string, []}]

      relationships = [
        {:creator, MyApp.User, []},
        {:owner, MyApp.User, optional: true}
      ]

      [model: model(attributes, relationships)]
    end

    defp term_nilable?(term, model) do
      reads = Map.new([:maybe, :title], &{&1, {:field, &1}})

      nilable?({:term, term, reads, %{}}, model, MyApp.Trip)
    end

    test "follows a field's optional option", %{model: model} do
      assert nilable?({:field, :maybe}, model, MyApp.Trip)
      refute nilable?({:field, :title}, model, MyApp.Trip)
      assert nilable?({:reference, :owner_id}, model, MyApp.Trip)
      refute nilable?({:reference, :creator_id}, model, MyApp.Trip)
    end

    test "is false for a system field", %{model: model} do
      refute nilable?({:field, :id}, model, MyApp.Trip)
      refute nilable?({:field, :created_at}, model, MyApp.Trip)
    end

    test "asks nothing of a to-many for an attribute named like its reference" do
      model =
        model([{:source_id, :string, []}], [{:source, [MyApp.User], optional: true}])

      refute nilable?({:field, :source_id}, model, MyApp.Trip)
    end

    test "follows a constant", %{model: model} do
      assert nilable?({:constant, nil}, model, MyApp.Trip)
      refute nilable?({:constant, false}, model, MyApp.Trip)
    end

    test "asks what's inside labels and a cast", %{model: model} do
      assert nilable?({:labels, %{}, {:field, :maybe}}, model, MyApp.Trip)
      refute nilable?({:labels, %{}, {:field, :title}}, model, MyApp.Trip)
      assert nilable?({:cast, :string, :integer, {:field, :maybe}}, model, MyApp.Trip)
      refute nilable?({:cast, :string, :integer, {:field, :title}}, model, MyApp.Trip)
    end

    test "is true for a value given for nil only when both can be", %{model: model} do
      refute nilable?({:when_nil, {:field, :maybe}, {:field, :title}}, model, MyApp.Trip)
      refute nilable?({:when_nil, {:field, :title}, {:field, :maybe}}, model, MyApp.Trip)
      assert nilable?({:when_nil, {:field, :maybe}, {:constant, nil}}, model, MyApp.Trip)
    end

    test "follows what an expression computes", %{model: model} do
      maybe = {:name, [:maybe], :string}
      title = {:name, [:title], :string}
      separator = {:value, " ", :string}

      assert term_nilable?(maybe, model)
      refute term_nilable?(title, model)
      assert term_nilable?({:concat, [title, separator, maybe]}, model)
      refute term_nilable?({:concat, [title, separator, title]}, model)
      refute term_nilable?({:coalesce, [maybe, title]}, model)
      assert term_nilable?({:coalesce, [maybe, maybe]}, model)

      refute term_nilable?({:at, {:split, title, separator}, {:value, 0, :integer}}, model)
      assert term_nilable?({:at, {:split, maybe, separator}, {:value, 0, :integer}}, model)
      assert term_nilable?({:at, {:split, title, separator}, {:value, 1, :integer}}, model)
    end

    test "is true for a fn", %{model: model} do
      assert term_nilable?({:function, Functions, :shout, [:title], :string}, model)
    end
  end

  describe "rewrite/4" do
    test "leaves a stand-in reading another field alone" do
      model = model([{:name, :string, []}, {:title, :string, []}])

      assert after_ops({:field, :title}, [delete(:name)], model) == {:ok, {:field, :title}}
    end

    test "leaves a stand-in of another entity type alone" do
      model = model([{:title, :string, []}])
      op = delete(:title)

      assert rewrite({:field, :title}, op, MyApp.User, {model, Model.fold_op(model, op)}) ==
               {:ok, {:field, :title}}
    end

    test "leaves a stand-in alone for an op changing no field" do
      model = model([{:title, :string, []}])
      ops = [op(:add_attribute, name: :name, type: :string, opts: [])]

      assert after_ops({:field, :title}, ops, model) == {:ok, {:field, :title}}

      rename = %{op: :rename_entity, from: MyApp.Trip, to: MyApp.Journey, line: 3}

      assert after_ops({:field, :title}, [rename], model) == {:ok, {:field, :title}}
    end

    test "follows a rename" do
      model = model([{:title, :string, []}])

      assert after_ops({:field, :title}, [rename(:title, :name)], model) == {:ok, {:field, :name}}
    end

    test "follows a to-one's rename" do
      model = model([], [{:owner, MyApp.User, []}])
      ops = [op(:rename_relationship, from: :owner, to: :creator)]

      assert after_ops({:reference, :owner_id}, ops, model) == {:ok, {:reference, :creator_id}}
    end

    test "puts a delete's value in the field's place" do
      model = model([{:name, :string, []}, {:title, :string, []}])
      stand_in = after_ops!({:field, :title}, [delete(:title, name(:name))], model)

      assert value(stand_in, %{name: "Rome"}) == {:ok, "Rome"}
    end

    test "puts a deleted to-one's value in its reference's place" do
      model = model([], [{:creator, MyApp.User, []}, {:owner, MyApp.User, []}])
      op = op(:delete_relationship, name: :owner, opts: [old_clients_get: name(:creator_id)])

      stand_in = after_ops!({:reference, :owner_id}, [op], model)

      assert value(stand_in, %{creator_id: @user_id}) == {:ok, @user_id}
    end

    test "is unservable for a delete with no value" do
      attribute_model = model([{:title, :string, []}])
      relationship_model = model([], [{:owner, MyApp.User, []}])
      op = op(:delete_relationship, name: :owner)

      assert after_ops({:field, :title}, [delete(:title)], attribute_model) == :unservable
      assert after_ops({:reference, :owner_id}, [op], relationship_model) == :unservable
    end

    test "casts back after a type change" do
      model = model([{:count, :integer, []}])

      assert after_ops({:field, :count}, [modify(:count, type: :float)], model) ==
               {:ok, {:cast, :float, :integer, {:field, :count}}}
    end

    test "puts a type change's value in the field's place" do
      model = model([{:count, :integer, []}, {:size, :integer, []}])
      op = modify(:count, type: :string, old_clients_get: name(:size))

      stand_in = after_ops!({:field, :count}, [op], model)

      assert value(stand_in, %{count: "many", size: 7}) == {:ok, 7}
    end

    test "is unservable for a type change with no cast back" do
      model = model([{:flag, :boolean, []}])

      assert after_ops({:field, :flag}, [modify(:flag, type: :string)], model) == :unservable
    end

    test "casts nothing for an op stating the type the attribute has" do
      model = model([{:count, :integer, []}])

      assert after_ops({:field, :count}, [modify(:count, type: :integer, min: 1)], model) ==
               {:ok, {:field, :count}}
    end

    test "gives a member turned optional its value for nil" do
      model = model([{:name, :string, []}, {:title, :string, []}])
      op = modify(:title, optional: true, old_clients_get: name(:name))

      stand_in = after_ops!({:field, :title}, [op], model)

      assert value(stand_in, %{name: "Rome", title: nil}) == {:ok, "Rome"}
      assert value(stand_in, %{name: "Rome", title: "Trip"}) == {:ok, "Trip"}
    end

    test "gives a to-one turned optional its value for nil" do
      model = model([], [{:creator, MyApp.User, []}, {:owner, MyApp.User, []}])

      op =
        op(:modify_relationship,
          name: :owner,
          changes: [optional: true, old_clients_get: name(:creator_id)]
        )

      stand_in = after_ops!({:reference, :owner_id}, [op], model)

      assert value(stand_in, %{creator_id: @user_id, owner_id: nil}) == {:ok, @user_id}
    end

    test "leaves a member turned optional with no value alone" do
      model = model([{:title, :string, []}])

      assert after_ops({:field, :title}, [modify(:title, optional: true)], model) ==
               {:ok, {:field, :title}}
    end

    test "leaves a member turned required alone, filled or not" do
      model = model([{:title, :string, optional: true}], [{:owner, MyApp.User, optional: true}])

      assert after_ops({:field, :title}, [modify(:title, optional: false)], model) ==
               {:ok, {:field, :title}}

      filled = modify(:title, optional: false, backfill: "none")

      assert after_ops({:field, :title}, [filled], model) == {:ok, {:field, :title}}

      relationship = op(:modify_relationship, name: :owner, changes: [optional: false])

      assert after_ops({:reference, :owner_id}, [relationship], model) ==
               {:ok, {:reference, :owner_id}}
    end

    test "is unservable for an attribute turned server_only" do
      model = model([{:title, :string, []}])

      assert after_ops({:field, :title}, [modify(:title, server_only: true)], model) ==
               :unservable
    end

    test "is unservable for a to-one pointing at another type, and for one turned to-many" do
      model = model([], [{:owner, MyApp.User, []}])

      for type <- [MyApp.Trip, [MyApp.User]] do
        op = op(:modify_relationship, name: :owner, changes: [type: type])

        assert after_ops({:reference, :owner_id}, [op], model) == :unservable
      end
    end

    # A to-many has no reference field, so an attribute may have the name it would have.
    test "leaves an attribute named like a to-many's reference alone" do
      model = model([{:source_id, :string, []}], [{:source, [MyApp.User], []}])

      for op <- [
            op(:delete_relationship, name: :source),
            op(:delete_relationship, name: :source, opts: [old_clients_get: []]),
            op(:modify_relationship, name: :source, changes: [type: [MyApp.Trip]]),
            op(:rename_relationship, from: :source, to: :origin)
          ] do
        assert after_ops({:field, :source_id}, [op], model) == {:ok, {:field, :source_id}}
      end
    end

    test "a type changed and changed back, with the attribute turned optional between" do
      model = model([{:rating, :float, []}])

      ops = [
        modify(:rating, type: :integer),
        modify(:rating, optional: true, old_clients_get: 3),
        modify(:rating, type: :float)
      ]

      stand_in = after_ops!({:field, :rating}, ops, model)

      assert value(stand_in, %{rating: 2.5}) == {:ok, 2.5}
      assert value(stand_in, %{rating: nil}) == {:ok, 3.0}
      refute may_give_none?(stand_in)
    end

    test "a type changed and the attribute turned optional, one after the other" do
      model = model([{:count, :integer, []}, {:other, :integer, []}])

      ops = [
        modify(:count, type: :float),
        modify(:count, optional: true, old_clients_get: 7.5),
        modify(:other, type: :float)
      ]

      stand_in = after_ops!({:field, :count}, ops, model)

      assert value(stand_in, %{count: 2.0}) == {:ok, 2}
      assert value(stand_in, %{count: nil}) == :none
    end

    # A file may give the name to an attribute first and delete the to-one below.
    test "tells an attribute from a to-one's reference of the same name" do
      model = model([{:code, :string, []}], [{:owner, MyApp.User, optional: true}])
      add = op(:add_attribute, name: :owner_id, type: :string, opts: [optional: true])
      delete_code = delete(:code, name(:owner_id))

      for opts <- [[], [old_clients_get: nil]] do
        ops = [add, delete_code, op(:delete_relationship, name: :owner, opts: opts)]
        stand_in = after_ops!({:field, :code}, ops, model)

        assert value(stand_in, %{owner_id: "A1"}) == {:ok, "A1"}
      end

      ops = [
        add,
        op(:delete_relationship, name: :owner, opts: [old_clients_get: nil]),
        rename(:owner_id, :owner_code)
      ]

      assert after_ops({:reference, :owner_id}, ops, model) == {:ok, {:constant, nil}}
      assert after_ops({:reference, :owner_id}, [add], model) == {:ok, {:reference, :owner_id}}
    end

    # The resolved entity goes by its reference's name, which the file may give to an attribute while
    # it renames the to-one below.
    test "tells an entity from an attribute named like its reference" do
      model = model([], [{:creator, MyApp.User, []}, {:owner, MyApp.User, []}])

      ops = [
        op(:add_attribute, name: :creator_id, type: :string, opts: [optional: true]),
        op(:delete_relationship, name: :owner, opts: [old_clients_get: name(:creator)]),
        op(:rename_relationship, from: :creator, to: :author)
      ]

      stand_in = after_ops!({:reference, :owner_id}, ops, model)

      assert fields(stand_in) == [:author_id]
      assert value(stand_in, %{author_id: @user_id, creator_id: "A1"}) == {:ok, @user_id}
    end

    test "casts a member turned optional back too, or gives its value for every row" do
      model = model([{:count, :integer, []}])

      assert after_ops({:field, :count}, [modify(:count, optional: true, type: :float)], model) ==
               {:ok, {:cast, :float, :integer, {:field, :count}}}

      op = modify(:count, optional: true, type: :float, old_clients_get: 0)

      assert after_ops({:field, :count}, [op], model) == {:ok, {:constant, 0}}
    end

    test "maps an enum value renamed, added and deleted" do
      model = model([status([:done, :open])])

      ops = [
        rename_value(:open, :todo),
        add_value(:doing, old_clients_get: :todo),
        add_value(:stuck),
        op(:delete_enum_value, attribute: :status, value: :done)
      ]

      assert after_ops({:field, :status}, ops, model) ==
               {:ok, {:labels, %{doing: :open, stuck: :"$new", todo: :open}, {:field, :status}}}
    end

    test "forgets a deleted enum value new since" do
      model = model([status([:open])])
      delete_stuck = op(:delete_enum_value, attribute: :status, value: :stuck)

      assert after_ops({:field, :status}, [add_value(:stuck), delete_stuck], model) ==
               {:ok, {:field, :status}}

      ops = [rename_value(:open, :todo), add_value(:stuck), delete_stuck]

      assert after_ops({:field, :status}, ops, model) ==
               {:ok, {:labels, %{todo: :open}, {:field, :status}}}
    end

    test "maps a value added for one new since to no value" do
      model = model([status([:open])])
      ops = [add_value(:doing), add_value(:stuck, old_clients_get: :doing)]

      stand_in = after_ops!({:field, :status}, ops, model)

      assert value(stand_in, %{status: :stuck}) == :none
    end

    test "maps values that swap names" do
      model = model([status([:a, :b])])
      ops = [rename_value(:a, :c), rename_value(:b, :a), rename_value(:c, :b)]

      stand_in = after_ops!({:field, :status}, ops, model)

      assert value(stand_in, %{status: :a}) == {:ok, :b}
      assert value(stand_in, %{status: :b}) == {:ok, :a}
    end

    test "maps a value added under the name of a deleted one to no value" do
      model = model([status([:done, :open])])

      ops = [op(:delete_enum_value, attribute: :status, value: :done), add_value(:done)]
      stand_in = after_ops!({:field, :status}, ops, model)

      assert value(stand_in, %{status: :done}) == :none
    end
  end

  describe "rewrite/4, ops chained" do
    test "a field renamed, then deleted, under an expression" do
      model = model([{:name, :string, []}, {:place, :string, []}, {:title, :string, []}])
      value = expression({:concat, [{:name, [:name]}, {:value, "!"}]})

      ops = [delete(:title, value), rename(:name, :label), delete(:label, name(:place))]
      stand_in = after_ops!({:field, :title}, ops, model)

      assert fields(stand_in) == [:place]
      assert value(stand_in, %{place: "Rome"}) == {:ok, "Rome!"}
    end

    test "a to-one renamed, then deleted, under an entity" do
      model = model([], [{:creator, MyApp.User, []}, {:owner, MyApp.User, []}])

      delete_owner =
        op(:delete_relationship, name: :owner, opts: [old_clients_get: name(:creator)])

      rename = op(:rename_relationship, from: :creator, to: :author)
      delete_author = op(:delete_relationship, name: :author, opts: [old_clients_get: @user_id])

      renamed = after_ops!({:reference, :owner_id}, [delete_owner, rename], model)

      assert fields(renamed) == [:author_id]
      assert value(renamed, %{author_id: @user_id}) == {:ok, @user_id}

      deleted =
        after_ops!({:reference, :owner_id}, [delete_owner, rename, delete_author], model)

      assert value(deleted, %{}) == {:ok, @user_id}
    end

    test "a field deleted with no value under an expression" do
      model = model([{:name, :string, []}, {:title, :string, []}])
      ops = [delete(:title, name(:name)), delete(:name)]

      assert after_ops({:field, :title}, ops, model) == :unservable
    end

    test "an enum value renamed and one added under an expression" do
      model = model([{:state, :enum, values: [:done, :open]}, status([:done, :open])])
      value = expression({:coalesce, [{:name, [:status]}, {:value, :open}]})

      ops = [delete(:state, value), rename_value(:done, :finished), add_value(:stuck)]
      stand_in = after_ops!({:field, :state}, ops, model)

      assert value(stand_in, %{status: :finished}) == {:ok, :done}
      assert value(stand_in, %{status: nil}) == {:ok, :open}
      assert value(stand_in, %{status: :stuck}) == :none
    end

    test "an attribute turned server_only under an expression" do
      model = model([{:name, :string, []}, {:title, :string, []}])
      ops = [delete(:title, name(:name)), modify(:name, server_only: true)]

      assert after_ops({:field, :title}, ops, model) == :unservable
    end

    test "a type change under an expression" do
      model = model([{:count, :integer, []}, {:size, :integer, []}])
      ops = [delete(:count, name(:size)), modify(:size, type: :float)]

      stand_in = after_ops!({:field, :count}, ops, model)

      assert value(stand_in, %{size: 7.0}) == {:ok, 7}
      assert value(stand_in, %{size: 7.5}) == :none
    end

    test "a type changed twice" do
      model = model([{:count, :integer, []}])
      ops = [modify(:count, type: :float), modify(:count, type: :string)]

      stand_in = after_ops!({:field, :count}, ops, model)

      assert value(stand_in, %{count: "7"}) == {:ok, 7}
      assert value(stand_in, %{count: "7.5"}) == :none
    end

    test "a type changed and changed back" do
      model = model([{:rating, :float, []}])
      ops = [modify(:rating, type: :integer), modify(:rating, type: :float)]

      assert after_ops({:field, :rating}, ops, model) == {:ok, {:field, :rating}}
    end

    test "a type changed twice, to one holding values the one between can't" do
      model = model([{:code, :string, []}])
      ops = [modify(:code, type: :integer), modify(:code, type: :float)]

      stand_in = after_ops!({:field, :code}, ops, model)

      assert value(stand_in, %{code: 7.5}) == {:ok, "7.5"}
      refute may_give_none?(stand_in)
    end

    test "a type changed back under an expression" do
      model = model([{:size, :float, []}, {:rating, :float, []}])

      ops = [
        delete(:rating, name(:size)),
        modify(:size, type: :integer),
        modify(:size, type: :float)
      ]

      stand_in = after_ops!({:field, :rating}, ops, model)

      assert value(stand_in, %{size: 2.5}) == {:ok, 2.5}
    end

    test "an enum value renamed and one added under a fn" do
      model = model([{:title, :string, []}, status([:done, :open])])

      value = %Value{
        args: [:status],
        term: {:function, Atom, :to_string, [:status]}
      }

      ops = [delete(:title, value), rename_value(:open, :todo), add_value(:stuck)]
      stand_in = after_ops!({:field, :title}, ops, model)

      assert value(stand_in, %{status: :todo}) == {:ok, "open"}
      assert value(stand_in, %{status: :stuck}) == :none
    end

    test "a type changed, then the attribute renamed and deleted" do
      model = model([{:count, :integer, []}, {:size, :float, []}])

      ops = [
        modify(:count, type: :float),
        rename(:count, :amount),
        delete(:amount, name(:size))
      ]

      stand_in = after_ops!({:field, :count}, ops, model)

      assert value(stand_in, %{size: 7.0}) == {:ok, 7}
    end

    test "an enum renamed, deleted, and renamed under what stands in for it" do
      model = model([{:state, :enum, values: [:finished, :open]}, status([:done, :open])])

      ops = [
        rename_value(:done, :finished),
        delete(:status, name(:state)),
        %{rename_value(:finished, :over) | attribute: :state}
      ]

      stand_in = after_ops!({:field, :status}, ops, model)

      assert value(stand_in, %{state: :over}) == {:ok, :done}
      assert value(stand_in, %{state: :open}) == {:ok, :open}
    end

    test "an enum value renamed after the attribute turned optional" do
      model = model([status([:done, :open])])

      ops = [
        rename_value(:open, :todo),
        modify(:status, optional: true, old_clients_get: :todo),
        rename_value(:todo, :waiting)
      ]

      stand_in = after_ops!({:field, :status}, ops, model)

      assert value(stand_in, %{status: nil}) == {:ok, :open}
      assert value(stand_in, %{status: :waiting}) == {:ok, :open}
      assert value(stand_in, %{status: :done}) == {:ok, :done}
    end

    test "an enum value added and deleted after the attribute turned optional" do
      model = model([status([:done, :open])])

      ops = [
        add_value(:stuck),
        modify(:status, optional: true, old_clients_get: :open),
        op(:delete_enum_value, attribute: :status, value: :stuck)
      ]

      refute may_give_none?(after_ops!({:field, :status}, ops, model))
    end

    # The value reads the attribute itself under its new type, which the same op doesn't rewrite.
    test "a type change whose value reads the attribute itself, then a rename" do
      model = model([{:title, :string, []}, {:count, :integer, []}])

      op =
        modify(:count,
          type: :string,
          old_clients_get: %Value{
            args: [:count],
            term: {:function, String, :to_integer, [:count]}
          }
        )

      stand_in = after_ops!({:field, :count}, [op, rename(:count, :amount)], model)

      assert fields(stand_in) == [:amount]
      assert value(stand_in, %{amount: "007"}) == {:ok, 7}
    end

    test "a name used again after a delete" do
      model = model([{:name, :string, []}, {:title, :string, []}])

      ops = [
        delete(:title, name(:name)),
        op(:add_attribute, name: :title, type: :integer, opts: [optional: true]),
        delete(:title)
      ]

      stand_in = after_ops!({:field, :title}, ops, model)

      assert value(stand_in, %{name: "Rome"}) == {:ok, "Rome"}
    end
  end

  describe "value/2" do
    defp cast_back_value(value, from_type, to_type),
      do: value({:cast, from_type, to_type, {:field, :it}}, %{it: value})

    defp fn_stand_in(function, type) do
      origin = %{entity: MyApp.Trip, line: 3, name: :title, type: type}

      {:term, {:function, Functions, function, [:name], type}, %{name: {:field, :name}}, origin}
    end

    test "gives a field" do
      assert value({:field, :title}, %{title: "Rome"}) == {:ok, "Rome"}
      assert value({:field, :title}, %{title: nil}) == {:ok, nil}
    end

    test "gives nothing for a field the row doesn't have" do
      assert value({:field, :title}, %{}) == :none
      assert value({:labels, %{}, {:field, :title}}, %{}) == :none
      assert value({:cast, :integer, :string, {:field, :title}}, %{}) == :none
      assert value({:when_nil, {:field, :title}, {:constant, 1}}, %{}) == :none
      assert value({:when_nil, {:field, :title}, {:field, :name}}, %{title: nil}) == :none
    end

    test "gives a constant" do
      assert value({:constant, "Rome"}, %{}) == {:ok, "Rome"}
      assert value({:constant, nil}, %{}) == {:ok, nil}
    end

    test "gives an enum's older value" do
      stand_in = {:labels, %{doing: :open, stuck: :"$new"}, {:field, :status}}

      assert value(stand_in, %{status: :doing}) == {:ok, :open}
      assert value(stand_in, %{status: :done}) == {:ok, :done}
      assert value(stand_in, %{status: nil}) == {:ok, nil}
      assert value(stand_in, %{status: :stuck}) == :none
    end

    test "gives another value for nil" do
      stand_in = {:when_nil, {:field, :flag}, {:constant, true}}

      assert value(stand_in, %{flag: nil}) == {:ok, true}
      assert value(stand_in, %{flag: false}) == {:ok, false}
    end

    test "gives what an expression computes" do
      model = model([{:area, :string, []}, {:name, :string, []}, {:title, :string, []}])

      value =
        expression(
          {:concat,
           [
             {:at, {:split, {:name, [:area]}, {:value, ","}}, {:value, 0}},
             {:value, ": "},
             {:coalesce, [{:name, [:name]}, {:value, "none"}]}
           ]}
        )

      stand_in = option!(delete(:title, value), model)

      assert value(stand_in, %{area: "Lazio,Italy", name: "Rome"}) == {:ok, "Lazio: Rome"}
      assert value(stand_in, %{area: "Lazio,Italy", name: nil}) == {:ok, "Lazio: none"}
      assert value(stand_in, %{area: "Lazio,Italy"}) == :none
    end

    test "gives what a fn returns" do
      model = model([{:name, :string, []}, {:title, :string, []}])
      stand_in = option!(delete(:title, function(:shout, [:name])), model)

      assert value(stand_in, %{name: "Rome"}) == {:ok, "ROME"}
      assert value(stand_in, %{name: nil}) == {:ok, "NONE"}
    end

    test "gives nothing for a fn that raises, with one warning" do
      stand_in = fn_stand_in(:fail, :string)

      log =
        capture_log(fn ->
          assert value(stand_in, %{name: "Rome"}) == :none
          assert value(stand_in, %{name: "Oslo"}) == :none
        end)

      assert log =~
               "Hologram: the old_clients_get of :title on MyApp.Trip (line 3 of its migration) " <>
                 "raised RuntimeError. Tabs of an older model aren't sent the rows it happens for."

      refute log =~ "boom"
      assert length(String.split(log, "RuntimeError")) == 2
    end

    test "warns for each op" do
      {:term, resolved, reads, origin} = stand_in = fn_stand_in(:fail, :string)

      log =
        capture_log(fn ->
          value(stand_in, %{name: "Rome"})
          value({:term, resolved, reads, %{origin | name: :place}}, %{name: "Rome"})
        end)

      assert log =~ "of :title on"
      assert log =~ "of :place on"
    end

    test "gives nothing for a fn that throws" do
      log =
        capture_log(fn ->
          assert value(fn_stand_in(:throw_it, :string), %{name: "Rome"}) == :none
        end)

      assert log =~ "threw a value"
    end

    test "gives nothing for a fn returning a value of another type, with a warning" do
      log =
        capture_log(fn ->
          assert value(fn_stand_in(:wrong_type, :string), %{name: "Rome"}) == :none
        end)

      assert log =~ "gave a value that isn't of the type the member had"
    end

    test "gives nothing for a fn returning a value its enum doesn't have" do
      type = {:enum, MyApp.Trip, :status, [:open]}

      capture_log(fn ->
        assert value(fn_stand_in(:unknown_status, type), %{name: "Rome"}) == :none
      end)
    end

    test "casts to a string" do
      assert cast_back_value(7, :integer, :string) == {:ok, "7"}

      assert cast_back_value(9_007_199_254_740_993, :integer, :string) ==
               {:ok, "9007199254740993"}

      assert cast_back_value(0.1, :float, :string) == {:ok, "0.1"}
      assert cast_back_value(1.0e300, :float, :string) == {:ok, "1e+300"}
      assert cast_back_value(5.0e-324, :float, :string) == {:ok, "5e-324"}

      assert cast_back_value(1.797_693_134_862_315_7e308, :float, :string) ==
               {:ok, "1.7976931348623157e+308"}

      assert cast_back_value(-0.0, :float, :string) == {:ok, "-0"}
    end

    test "casts the floats that are no number to a string" do
      assert cast_back_value(:NaN, :float, :string) == {:ok, "NaN"}
      assert cast_back_value(:inf, :float, :string) == {:ok, "Infinity"}
      assert cast_back_value(:"-inf", :float, :string) == {:ok, "-Infinity"}

      assert cast_back_value(:NaN, :float, :integer) == :none
    end

    test "casts between an id and a uuid" do
      assert {:ok, id} = cast_back_value(@uuid, :uuid, :id)
      assert cast_back_value(id, :id, :uuid) == {:ok, @uuid}
      assert {:ok, _uuid} = cast_back_value(@trip_id, :id, :uuid)
    end

    test "casts a float to an integer, a whole one only" do
      assert cast_back_value(2.0, :float, :integer) == {:ok, 2}
      assert cast_back_value(-0.0, :float, :integer) == {:ok, 0}

      assert cast_back_value(9_007_199_254_740_994.0, :float, :integer) ==
               {:ok, 9_007_199_254_740_994}

      assert cast_back_value(2.5, :float, :integer) == :none
      assert cast_back_value(1.0e300, :float, :integer) == :none
    end

    test "casts an integer to a float, one a float holds only" do
      assert {:ok, value} = cast_back_value(2, :integer, :float)
      assert value === 2.0

      assert cast_back_value(9_007_199_254_740_993, :integer, :float) == :none
    end

    test "casts a datetime to a date, the start of a day only" do
      assert cast_back_value(~U[2026-01-02 00:00:00.000000Z], :datetime, :date) ==
               {:ok, ~D[2026-01-02]}

      assert cast_back_value(~U[2026-01-02 00:00:00.000001Z], :datetime, :date) == :none
    end

    test "casts a date to a datetime, one a datetime holds only" do
      assert cast_back_value(~D[2026-01-02], :date, :datetime) ==
               {:ok, ~U[2026-01-02 00:00:00.000000Z]}

      assert cast_back_value(Date.new!(10_000, 1, 1), :date, :datetime) == :none
    end

    test "casts a string to a number, one spelled as its cast spells it only" do
      assert cast_back_value("7", :string, :integer) == {:ok, 7}

      assert cast_back_value("9007199254740993", :string, :integer) ==
               {:ok, 9_007_199_254_740_993}

      assert cast_back_value("007", :string, :integer) == :none
      assert cast_back_value("many", :string, :integer) == :none

      assert cast_back_value(String.duplicate("9", 2_000_000), :string, :integer) == :none

      assert cast_back_value("0.5", :string, :float) == {:ok, 0.5}
      assert cast_back_value("0.50", :string, :float) == :none
      assert cast_back_value("half", :string, :float) == :none

      longest = "-2.2250738585072014e-308"

      assert cast_back_value(longest, :string, :float) == {:ok, String.to_float(longest)}
    end

    test "casts nil to nil" do
      assert cast_back_value(nil, :float, :integer) == {:ok, nil}
    end

    test "gives nothing for a cast with no cast back" do
      assert cast_back_value("true", :string, :boolean) == :none
    end

    test "gives nothing for a value that isn't of the type it's cast from" do
      assert cast_back_value("soon", :datetime, :date) == :none
    end
  end
end
