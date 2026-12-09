defmodule Hologram.Sync.Lens.StandInTest do
  use Hologram.Test.BasicCase, async: true

  import ExUnit.CaptureLog
  import Hologram.Sync.Lens.StandIn

  alias Hologram.Entity.Model
  alias Hologram.Entity.NotIncluded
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

    %{Model.empty() | entity_types: %{MyApp.Trip => entry, MyApp.User => user}}
  end

  defp op(kind, fields), do: Enum.into(fields, %{op: kind, entity_type: MyApp.Trip, line: 3})

  defp add_value(value, opts \\ []),
    do: op(:add_enum_value, attribute: :status, value: value, opts: opts)

  defp delete(name), do: op(:delete_attribute, name: name)

  defp delete(name, value), do: op(:delete_attribute, name: name, opts: [old_clients_get: value])

  defp update(name, changes), do: op(:update_attribute, name: name, changes: changes)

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

  defp entry(attributes, relationships \\ []),
    do: %{attributes: attributes, relationships: relationships, roles: [], uniques: []}

  # A trip at a place in a region, with tags, and with the items that point at it.
  defp related_model(changes \\ %{}) do
    entities = %{
      MyApp.Item => entry([{:name, :string, []}], [{:trip, MyApp.Trip, optional: true}]),
      MyApp.Place =>
        entry(
          [
            {:city, :string, []},
            {:name, :string, []},
            {:rank, :integer, []},
            status([:done, :open])
          ],
          [{:guide, MyApp.User, optional: true}, {:region, MyApp.Region, []}]
        ),
      MyApp.Region => entry([{:code, :string, []}, {:name, :string, []}]),
      MyApp.Tag => entry([{:name, :string, []}]),
      MyApp.Trip =>
        entry(
          [{:count, :integer, []}, {:name, :string, []}, {:title, :string, []}],
          [
            {:owner, MyApp.User, optional: true},
            {:parent, MyApp.Trip, optional: true},
            {:place, MyApp.Place, []},
            {:tags, [MyApp.Tag], []}
          ]
        ),
      MyApp.User => entry([{:name, :string, []}])
    }

    %{Model.empty() | entity_types: Map.merge(entities, changes)}
  end

  defp path(path), do: expression({:name, path})

  defp on(entity_type, kind, fields), do: op(kind, [{:entity_type, entity_type} | fields])

  defp without_title(model), do: Model.fold_op(model, delete(:title))

  # What an old title computed from the given term gives once the ops after its delete ran.
  defp title_after(term, ops, model \\ related_model()) do
    :title
    |> delete(term)
    |> option!(model)
    |> after_ops(ops, without_title(model))
  end

  defp title_after!(term, ops, model \\ related_model()) do
    {:ok, stand_in} = title_after(term, ops, model)

    stand_in
  end

  defp title(term, model \\ related_model()), do: option!(delete(:title, term), model)

  defp count(term, model \\ related_model()),
    do: option!(delete(:count, expression({:count, term})), model)

  defp items_model do
    trip = entry([status([:bag, :box])])
    item = entry([status([:bag, :box])], [{:trip, MyApp.Trip, []}])

    related_model(%{MyApp.Item => item, MyApp.Trip => trip})
  end

  # An old status, the one most items of the trip have.
  defp most_common_status do
    term = {:most_common, {:referencing, MyApp.Item, :trip}, :status}

    :status
    |> delete(expression(term))
    |> option!(items_model())
  end

  # Turns the trip's to-one owner into a to-many.
  defp widen(opts \\ []),
    do: op(:update_relationship, name: :owner, changes: [{:type, [MyApp.User]} | opts])

  defp owners_model do
    relationships = [
      {:creator, MyApp.User, []},
      {:owner, MyApp.User, []},
      {:reviewer, MyApp.User, optional: true}
    ]

    model([], relationships)
  end

  # What an old owner is given once it was turned into a to-many with the given options and the ops
  # after that ran.
  defp widened(opts \\ [], ops \\ []),
    do: after_ops({:reference, :owner_id}, [widen(opts) | ops], owners_model())

  defp widened!(opts \\ [], ops \\ []) do
    {:ok, stand_in} = widened(opts, ops)

    stand_in
  end

  # A row as the recheck reads it, as far as a revision asks.
  defp row(revisions, fields), do: Map.put(fields, :__meta__, %{revisions: revisions})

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

    test "is true for what reads related rows only for a nil" do
      city = {:name, [:place, :city], :string}
      place = {:related, {:to_one, :place}, MyApp.Place, %{city: {:constant, nil}}}
      reads = %{name: {:field, :name}, place: place}
      stand_in = {:term, city, reads, %{}}

      assert always_nil?(stand_in)
      assert always_nil?({:labels, %{done: :closed}, stand_in})
      assert always_nil?({:cast, :string, :integer, stand_in})
      assert always_nil?({:when_nil, stand_in, {:constant, nil}})

      refute always_nil?({:when_nil, stand_in, {:field, :name}})
      refute always_nil?({:when_nil, {:field, :name}, stand_in})
      refute always_nil?({:term, {:coalesce, [city, {:name, [:name], :string}]}, reads, %{}})
    end

    test "is true for what reads related rows that never have a value" do
      none = {:labels, %{stuck: Lens.new_since()}, {:constant, :stuck}}
      area = {:related, {:to_one, :area}, MyApp.Place, %{status: none}}

      assert always_nil?({:term, {:name, [:area, :status], :string}, %{area: area}, %{}})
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

    test "gives the reference a related row is found by, and nothing of that row" do
      assert fields(title(path([:place, :region, :name]))) == [:place_id]
      assert fields(count({:relationship, [:tags]})) == []
      assert fields(count({:referencing, MyApp.Item, :trip})) == []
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
      op = update(:count, type: :string, old_clients_get: 0)

      assert option(op, model) === {:ok, {:constant, 0}}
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

    test "reads a related row through a to-one" do
      stand_in = title(path([:place, :city]))

      assert {:term, {:name, [:place, :city], :string}, reads, _origin} = stand_in

      assert reads == %{
               place: {:related, {:to_one, :place}, MyApp.Place, %{city: {:field, :city}}}
             }

      assert value(stand_in, %{place: %{city: "Rome"}}) == {:ok, "Rome"}
    end

    test "reads through two to-ones" do
      stand_in = title(path([:place, :region, :name]))

      assert value(stand_in, %{place: %{region: %{name: "Lazio"}}}) == {:ok, "Lazio"}
    end

    test "reads several fields of the same related rows" do
      term =
        {:concat,
         [
           {:name, [:place, :region, :name]},
           {:value, ", "},
           {:name, [:place, :city]},
           {:value, ", "},
           {:name, [:name]},
           {:value, ", "},
           {:name, [:place, :region, :code]}
         ]}

      stand_in = title(expression(term))
      row = %{name: "Trip", place: %{city: "Rome", region: %{code: "RM", name: "Lazio"}}}

      assert value(stand_in, row) == {:ok, "Lazio, Rome, Trip, RM"}
    end

    test "counts a to-many, the related rows' own one and the rows pointing at the row" do
      trips = %{MyApp.Place => entry([], [{:tags, [MyApp.Tag], []}])}

      assert value(count({:relationship, [:tags]}), %{tags: [%{}, %{}]}) === {:ok, 2}

      assert {:relationship, [:place, :tags]}
             |> count(related_model(trips))
             |> value(%{place: %{tags: [%{}]}}) === {:ok, 1}

      assert value(count({:referencing, MyApp.Item, :trip}), %{{MyApp.Item, :trip} => []}) ===
               {:ok, 0}
    end

    test "groups the rows pointing at the row" do
      items = Enum.map([:box, :bag, :box], &%{status: &1})

      assert value(most_common_status(), %{{MyApp.Item, :trip} => items}) == {:ok, :box}
    end

    test "reads a reference of a related row, and its entity as the same" do
      for name <- [:guide, :guide_id] do
        op =
          op(:delete_relationship, name: :owner, opts: [old_clients_get: path([:place, name])])

        stand_in = option!(op, related_model())

        assert {:term, _resolved, %{place: {:related, _link, _type, reads}}, _origin} = stand_in
        assert reads == %{guide_id: {:reference, :guide_id}}
        assert value(stand_in, %{place: %{guide_id: @user_id}}) == {:ok, @user_id}
      end
    end

    # The file may give the reference's name to an attribute while it deletes the to-one below.
    test "tells an entity of a related row from an attribute named like its reference" do
      place = entry([{:guide_id, :string, []}], [{:guide, MyApp.User, []}])
      model = related_model(%{MyApp.Place => place})

      entity =
        op(:delete_relationship, name: :owner, opts: [old_clients_get: path([:place, :guide])])

      assert {:term, _resolved, %{place: {:related, _link, _type, reads}}, _origin} =
               option!(entity, model)

      assert reads == %{guide_id: {:reference, :guide_id}}

      assert {:term, _resolved, %{place: {:related, _link, _type, attribute_reads}}, _origin} =
               title(path([:place, :guide_id]), model)

      assert attribute_reads == %{guide_id: {:field, :guide_id}}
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

    test "gives those of related rows" do
      rename = on(MyApp.Place, :rename_enum_value, attribute: :status, from: :done, to: :closed)
      trip = entry([status([:done, :open])], [{:place, MyApp.Place, []}])
      model = related_model(%{MyApp.Trip => trip})

      stand_in =
        :status
        |> delete(path([:place, :status]))
        |> option!(model)
        |> after_ops!([rename], Model.fold_op(model, delete(:status)))

      assert labels(stand_in) == [%{closed: :done}]
      assert value(stand_in, %{place: %{status: :closed}}) == {:ok, :done}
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

    # The user may not read the row a to-one points at, while one of a set is only left out of it.
    test "is true for what's read through a to-one, and asks what's inside a set" do
      new = on(MyApp.Item, :add_enum_value, attribute: :status, value: :sack, opts: [])

      assert may_give_none?(title(path([:place, :city])))
      refute may_give_none?(count({:relationship, [:tags]}))
      refute may_give_none?(most_common_status())

      assert most_common_status()
             |> after_ops!([new], items_model())
             |> may_give_none?()
    end

    test "is true for a to-one turned into a to-many with nothing to give for several links" do
      assert may_give_none?(widened!())
      refute may_give_none?(widened!(old_clients_get: name(:creator_id)))
      refute may_give_none?(widened!(old_clients_get: @user_id))
    end
  end

  describe "merge_reads/1" do
    test "gives everything the trees hold, once" do
      trees = [%{place: %{region: %{}}}, %{tags: %{}}, %{place: %{guide: %{}}}, %{place: %{}}]

      assert merge_reads(trees) == %{place: %{guide: %{}, region: %{}}, tags: %{}}
      assert merge_reads([]) == %{}
    end
  end

  describe "never_gives?/3" do
    setup do
      [none: {:labels, %{stuck: Lens.new_since()}, {:constant, :stuck}}]
    end

    # Each trip has a place, and may have an area.
    defp never_gives?(stand_in) do
      relationships = [
        {:area, MyApp.Place, optional: true},
        {:place, MyApp.Place, []},
        {:tags, [MyApp.Tag], []}
      ]

      place = %{
        attributes: [],
        relationships: [{:area, MyApp.Place, optional: true}, {:owner, MyApp.User, []}]
      }

      model = put_in(model([], relationships).entity_types[MyApp.Place], place)

      never_gives?(stand_in, model, MyApp.Trip)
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

    test "is true for what needs one once the values before it are nil for every row", %{
      none: none
    } do
      origin = %{entity: MyApp.Trip, line: 1, name: :nickname, type: :string}

      gone = {:name, [:title], :string}
      state = {:name, [:state], :string}
      name = {:name, [:name], :string}
      comma = {:value, ",", :string}

      place = {:related, {:to_one, :place}, MyApp.Place, %{city: {:constant, nil}}}
      tags = {:related, {:to_many, :tags}, MyApp.Tag, %{name: {:constant, nil}}}
      nested = {:term, gone, %{title: {:constant, nil}}, origin}

      reads = %{
        name: {:field, :name},
        nested: nested,
        place: place,
        state: none,
        tags: tags,
        title: {:constant, nil}
      }

      for first <- [
            gone,
            {:value, nil, :string},
            {:name, [:nested], :string},
            {:name, [:place, :city], :string},
            {:most_common, {:relationship, [:tags]}, :name, :string, nil},
            {:concat, [name, gone]},
            {:at, {:split, gone, comma}, {:value, 0, :integer}},
            {:coalesce, [gone, gone]}
          ] do
        coalesce = {:coalesce, [first, state, name]}

        assert never_gives?({:term, coalesce, reads, origin})
        assert never_gives?({:term, {:concat, [coalesce, comma]}, reads, origin})

        refute never_gives?({:term, {:coalesce, [first, name, state]}, reads, origin})

        assert never_gives?({:when_nil, {:term, first, reads, origin}, none})
        refute never_gives?({:when_nil, {:term, first, reads, origin}, {:field, :name}})
      end

      refute never_gives?({:when_nil, {:term, name, reads, origin}, none})

      assert never_gives?({:term, {:coalesce, [{:concat, [gone, state]}, name]}, reads, origin})
    end

    test "is false for what only a fallback reads", %{none: none} do
      coalesce = {:coalesce, [{:name, [:title], :string}, {:name, [:state], :string}]}
      split = {:split, coalesce, {:value, ",", :string}}
      reads = %{state: none, title: {:field, :title}}

      for term <- [
            coalesce,
            {:concat, [coalesce, {:value, "!", :string}]},
            {:at, split, {:value, 0, :integer}}
          ] do
        refute never_gives?({:term, term, reads, %{}})
        assert never_gives?({:term, term, %{reads | title: none}, %{}})
      end
    end

    test "is false for what's read of related rows a row may have none of", %{none: none} do
      area = {:related, {:to_one, :area}, MyApp.Place, %{status: none}}
      tags = %{tags: {:related, {:to_many, :tags}, MyApp.Tag, %{status: none}}}
      most_common = {:most_common, {:relationship, [:tags]}, :status, :string, nil}

      refute never_gives?({:term, {:name, [:area, :status], :string}, %{area: area}, %{}})
      refute never_gives?({:term, most_common, tags, %{}})

      place = {:related, {:to_one, :place}, MyApp.Place, %{area: area}}

      refute never_gives?(
               {:term, {:name, [:place, :area, :status], :string}, %{place: place}, %{}}
             )
    end

    test "is true for what's read through required to-ones", %{none: none} do
      status = {:name, [:place, :status], :string}
      name = {:name, [:name], :string}
      place = {:related, {:to_one, :place}, MyApp.Place, %{status: none}}
      reads = %{name: {:field, :name}, place: place}

      assert never_gives?({:term, status, reads, %{}})
      assert never_gives?({:term, {:coalesce, [status, name]}, reads, %{}})
      refute never_gives?({:term, {:coalesce, [name, status]}, reads, %{}})

      owner = {:related, {:to_one, :owner}, MyApp.User, %{status: none}}
      owned = {:related, {:to_one, :place}, MyApp.Place, %{owner: owner}}
      path = {:name, [:place, :owner, :status], :string}

      assert never_gives?({:term, path, %{place: owned}, %{}})
    end

    test "is false for a to-one turned into a to-many, as a row may have one link" do
      refute never_gives?(widened!())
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

    test "is false for one that gives no value", %{model: model} do
      refute nilable?(:none, model, MyApp.Trip)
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

    test "follows every reference on the way to a related row's field" do
      model = related_model()

      refute nilable?(title(path([:place, :region, :name])), model, MyApp.Trip)
      assert nilable?(title(path([:place, :guide, :name])), model, MyApp.Trip)
      assert nilable?(title(path([:parent, :name])), model, MyApp.Trip)
    end

    test "follows a related row's field" do
      region = entry([{:code, :string, optional: true}, {:name, :string, []}])
      model = related_model(%{MyApp.Region => region})

      assert nilable?(title(path([:place, :region, :code])), model, MyApp.Trip)
      refute nilable?(title(path([:place, :region, :name])), model, MyApp.Trip)
    end

    test "is false for a count and true for the most common value" do
      refute nilable?(count({:relationship, [:tags]}), related_model(), MyApp.Trip)
      assert nilable?(most_common_status(), related_model(), MyApp.Trip)
    end

    test "is true for a to-one turned into a to-many, whatever stands in for several links" do
      model = Model.fold_op(owners_model(), widen())

      assert nilable?(widened!(), model, MyApp.Trip)
      assert nilable?(widened!(old_clients_get: @user_id), model, MyApp.Trip)
    end
  end

  describe "paths/1" do
    test "gives none for what reads the row only" do
      assert paths({:field, :title}) == []
      assert paths({:constant, 1}) == []
      assert paths(title(name(:name))) == []
    end

    test "gives every step of a path, with the fields read at each" do
      assert paths(title(path([:place, :region, :name]))) == [
               {[:place], MyApp.Place, [:region_id]},
               {[:place, :region], MyApp.Region, [:name]}
             ]
    end

    test "gives each of the related rows read, with every field read of them" do
      names = [[:place, :name], [:place, :city], [:parent, :name]]
      term = {:concat, Enum.map(names, &{:name, &1})}

      paths =
        term
        |> expression()
        |> title()
        |> paths()

      assert Enum.sort(paths) == [
               {[:parent], MyApp.Trip, [:name]},
               {[:place], MyApp.Place, [:city, :name]}
             ]
    end

    test "gives no field of rows that are only counted" do
      assert paths(count({:relationship, [:tags]})) == [{[:tags], MyApp.Tag, []}]
    end

    test "gives the rows pointing at the row by their type and its to-one" do
      assert paths(most_common_status()) == [{[{MyApp.Item, :trip}], MyApp.Item, [:status]}]
    end

    test "gives the rows pointing at a related row, which a deleted field of it is given from" do
      name = expression({:most_common, {:referencing, MyApp.Trip, :place}, :name})
      ops = [on(MyApp.Place, :delete_attribute, name: :city, opts: [old_clients_get: name])]

      assert paths(title_after!(path([:place, :city]), ops)) == [
               {[:place], MyApp.Place, []},
               {[:place, {MyApp.Trip, :place}], MyApp.Trip, [:name]}
             ]
    end

    test "gives the current names after a rename, and what a deleted related field is given from" do
      ops = [
        on(MyApp.Place, :rename_attribute, from: :city, to: :town),
        op(:rename_relationship, from: :place, to: :spot),
        on(MyApp.Place, :delete_attribute,
          name: :town,
          opts: [old_clients_get: path([:region, :name])]
        )
      ]

      assert paths(title_after!(path([:place, :city]), ops)) == [
               {[:spot], MyApp.Place, [:region_id]},
               {[:spot, :region], MyApp.Region, [:name]}
             ]
    end

    test "gives the links of a to-one turned into a to-many, with no field of their rows" do
      assert paths(widened!()) == [{[:owner], MyApp.User, []}]
    end
  end

  describe "reads/1" do
    test "gives nothing for what reads the row only" do
      assert reads({:field, :title}) == %{}
      assert reads({:constant, 1}) == %{}
      assert reads(title(name(:name))) == %{}
    end

    test "gives the related rows read, by the loader's keys" do
      term = {:concat, [{:name, [:place, :region, :name]}, {:name, [:parent, :name]}]}

      assert reads(title(expression(term))) == %{parent: %{}, place: %{region: %{}}}
      assert reads(count({:relationship, [:tags]})) == %{tags: %{}}
      assert reads(most_common_status()) == %{{MyApp.Item, :trip} => %{}}
    end

    test "gives what's read at every depth" do
      related = {:term, {:name, [:name], :string}, %{}, %{}}
      place = put_elem(related, 2, %{place: {:related, {:to_one, :place}, MyApp.Place, %{}}})
      tags = put_elem(related, 2, %{tags: {:related, {:to_many, :tags}, MyApp.Tag, %{}}})

      assert reads({:labels, %{}, place}) == %{place: %{}}
      assert reads({:cast, :integer, :string, place}) == %{place: %{}}
      assert reads({:when_nil, place, tags}) == %{place: %{}, tags: %{}}
    end

    test "gives the links of a to-one turned into a to-many" do
      assert reads(widened!()) == %{owner: %{}}
    end
  end

  describe "revision/2" do
    test "gives the highest of the fields read" do
      stand_in = title(expression({:concat, [{:name, [:name]}, {:name, [:place, :city]}]}))

      place = row(%{city: 2, name: 9}, %{city: "Rome", name: "Centre"})
      trip = row(%{count: 9, name: 1}, %{name: "Trip", place: place})

      assert revision(stand_in, trip) === 2
      assert revision(stand_in, put_in(trip.__meta__.revisions.name, 3)) === 3
    end

    test "counts the references a related row is found by" do
      stand_in = title(path([:place, :region, :name]))
      place = row(%{region_id: 3}, %{region: row(%{name: 1}, %{name: "Lazio"})})

      assert revision(stand_in, row(%{place_id: 4}, %{place: place})) === 4
      assert revision(stand_in, row(%{place_id: 2}, %{place: place})) === 3
      assert revision(stand_in, row(%{place_id: 2}, %{place: nil})) === 2
    end

    test "counts the references of the rows pointing at the row, and what is read of them" do
      item = row(%{status: 2, trip_id: 5}, %{status: :bag})
      other_item = row(%{status: 6, trip_id: 1}, %{status: :box})

      assert revision(most_common_status(), row(%{}, %{{MyApp.Item, :trip} => [item]})) === 5

      assert revision(
               most_common_status(),
               row(%{}, %{{MyApp.Item, :trip} => [item, other_item]})
             ) === 6
    end

    test "counts only the row's own fields when it was read without its related rows" do
      stand_in = {:when_nil, {:field, :name}, title(path([:place, :city]))}
      place = %NotIncluded{__meta__: %{field: :place}}
      trip = row(%{name: 1, place_id: 2}, %{name: "Trip", place: place})

      assert value(stand_in, trip) == {:ok, "Trip"}
      assert revision(stand_in, trip) === 2
    end

    test "is nil when nothing read has one" do
      assert revision({:constant, "none"}, row(%{title: 1}, %{})) === nil
      assert revision({:field, :title}, row(%{}, %{title: "Trip"})) === nil
      assert revision(count({:relationship, [:tags]}), row(%{}, %{tags: []})) === nil

      tag = row(%{name: 1}, %{name: "Sea"})
      assert revision(count({:relationship, [:tags]}), row(%{}, %{tags: [tag]})) === nil
    end

    test "is nil for a to-one turned into a to-many, whatever it gives" do
      stand_in = widened!(old_clients_get: name(:creator_id))
      users = [row(%{name: 5}, %{id: @user_id}), row(%{name: 6}, %{id: @trip_id})]

      for count <- 0..2 do
        owners = Enum.take(users, count)
        trip = row(%{creator_id: 4}, %{creator_id: @user_id, owner: owners})

        assert revision(stand_in, trip) === nil
        assert revision({:when_nil, stand_in, {:field, :creator_id}}, trip) === 4
      end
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

      rename = %{op: :rename_entity_type, from: MyApp.Trip, to: MyApp.Journey, line: 3}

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

      assert after_ops({:field, :count}, [update(:count, type: :float)], model) ==
               {:ok, {:cast, :float, :integer, {:field, :count}}}
    end

    test "puts a type change's value in the field's place" do
      model = model([{:count, :integer, []}, {:size, :integer, []}])
      op = update(:count, type: :string, old_clients_get: name(:size))

      stand_in = after_ops!({:field, :count}, [op], model)

      assert value(stand_in, %{count: "many", size: 7}) === {:ok, 7}
    end

    test "is unservable for a type change with no cast back" do
      model = model([{:flag, :boolean, []}])

      assert after_ops({:field, :flag}, [update(:flag, type: :string)], model) == :unservable
    end

    test "casts nothing for an op stating the type the attribute has" do
      model = model([{:count, :integer, []}])

      assert after_ops({:field, :count}, [update(:count, type: :integer, min: 1)], model) ==
               {:ok, {:field, :count}}
    end

    test "gives a member turned optional its value for nil" do
      model = model([{:name, :string, []}, {:title, :string, []}])
      op = update(:title, optional: true, old_clients_get: name(:name))

      stand_in = after_ops!({:field, :title}, [op], model)

      assert value(stand_in, %{name: "Rome", title: nil}) == {:ok, "Rome"}
      assert value(stand_in, %{name: "Rome", title: "Trip"}) == {:ok, "Trip"}
    end

    test "gives a to-one turned optional its value for nil" do
      model = model([], [{:creator, MyApp.User, []}, {:owner, MyApp.User, []}])

      op =
        op(:update_relationship,
          name: :owner,
          changes: [optional: true, old_clients_get: name(:creator_id)]
        )

      stand_in = after_ops!({:reference, :owner_id}, [op], model)

      assert value(stand_in, %{creator_id: @user_id, owner_id: nil}) == {:ok, @user_id}
    end

    test "leaves a member turned optional with no value alone" do
      model = model([{:title, :string, []}])

      assert after_ops({:field, :title}, [update(:title, optional: true)], model) ==
               {:ok, {:field, :title}}
    end

    test "leaves a member turned required alone, filled or not" do
      model = model([{:title, :string, optional: true}], [{:owner, MyApp.User, optional: true}])

      assert after_ops({:field, :title}, [update(:title, optional: false)], model) ==
               {:ok, {:field, :title}}

      filled = update(:title, optional: false, backfill: "none")

      assert after_ops({:field, :title}, [filled], model) == {:ok, {:field, :title}}

      relationship = op(:update_relationship, name: :owner, changes: [optional: false])

      assert after_ops({:reference, :owner_id}, [relationship], model) ==
               {:ok, {:reference, :owner_id}}
    end

    test "is unservable for an attribute turned server_only" do
      model = model([{:title, :string, []}])

      assert after_ops({:field, :title}, [update(:title, server_only: true)], model) ==
               :unservable
    end

    test "is unservable for a to-one pointing at another type, or turned into a to-many of one" do
      model = model([], [{:owner, MyApp.User, []}])

      for type <- [MyApp.Trip, [MyApp.Trip]] do
        op = op(:update_relationship, name: :owner, changes: [type: type])

        assert after_ops({:reference, :owner_id}, [op], model) == :unservable
      end
    end

    test "gives a to-one turned into a to-many its only link" do
      links = {:related, {:to_many, :owner}, MyApp.User, %{}}

      assert widened() == {:ok, {:one_link, links, :none}}

      assert widened(old_clients_get: @user_id) ==
               {:ok, {:one_link, links, {:constant, @user_id}}}
    end

    # A to-many has no reference field, so an attribute may have the name it would have.
    test "leaves an attribute named like a to-many's reference alone" do
      model = model([{:source_id, :string, []}], [{:source, [MyApp.User], []}])

      for op <- [
            op(:delete_relationship, name: :source),
            op(:delete_relationship, name: :source, opts: [old_clients_get: []]),
            op(:update_relationship, name: :source, changes: [type: [MyApp.Trip]]),
            op(:rename_relationship, from: :source, to: :origin)
          ] do
        assert after_ops({:field, :source_id}, [op], model) == {:ok, {:field, :source_id}}
      end
    end

    test "a type changed and changed back, with the attribute turned optional between" do
      model = model([{:rating, :float, []}])

      ops = [
        update(:rating, type: :integer),
        update(:rating, optional: true, old_clients_get: 3),
        update(:rating, type: :float)
      ]

      stand_in = after_ops!({:field, :rating}, ops, model)

      assert value(stand_in, %{rating: 2.5}) == {:ok, 2.5}
      assert value(stand_in, %{rating: nil}) === {:ok, 3.0}
      refute may_give_none?(stand_in)
    end

    test "a type changed and the attribute turned optional, one after the other" do
      model = model([{:count, :integer, []}, {:other, :integer, []}])

      ops = [
        update(:count, type: :float),
        update(:count, optional: true, old_clients_get: 7.5),
        update(:other, type: :float)
      ]

      stand_in = after_ops!({:field, :count}, ops, model)

      assert value(stand_in, %{count: 2.0}) === {:ok, 2}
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

      assert after_ops({:field, :count}, [update(:count, optional: true, type: :float)], model) ==
               {:ok, {:cast, :float, :integer, {:field, :count}}}

      op = update(:count, optional: true, type: :float, old_clients_get: 0)

      assert after_ops({:field, :count}, [op], model) === {:ok, {:constant, 0}}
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
      ops = [delete(:title, name(:name)), update(:name, server_only: true)]

      assert after_ops({:field, :title}, ops, model) == :unservable
    end

    test "a type change under an expression" do
      model = model([{:count, :integer, []}, {:size, :integer, []}])
      ops = [delete(:count, name(:size)), update(:size, type: :float)]

      stand_in = after_ops!({:field, :count}, ops, model)

      assert value(stand_in, %{size: 7.0}) === {:ok, 7}
      assert value(stand_in, %{size: 7.5}) == :none
    end

    test "a type changed twice" do
      model = model([{:count, :integer, []}])
      ops = [update(:count, type: :float), update(:count, type: :string)]

      stand_in = after_ops!({:field, :count}, ops, model)

      assert value(stand_in, %{count: "7"}) === {:ok, 7}
      assert value(stand_in, %{count: "7.5"}) == :none
    end

    test "a type changed and changed back" do
      model = model([{:rating, :float, []}])
      ops = [update(:rating, type: :integer), update(:rating, type: :float)]

      assert after_ops({:field, :rating}, ops, model) == {:ok, {:field, :rating}}
    end

    test "a type changed twice, to one holding values the one between can't" do
      model = model([{:code, :string, []}])
      ops = [update(:code, type: :integer), update(:code, type: :float)]

      stand_in = after_ops!({:field, :code}, ops, model)

      assert value(stand_in, %{code: 7.5}) == {:ok, "7.5"}
      refute may_give_none?(stand_in)
    end

    test "a type changed back under an expression" do
      model = model([{:size, :float, []}, {:rating, :float, []}])

      ops = [
        delete(:rating, name(:size)),
        update(:size, type: :integer),
        update(:size, type: :float)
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
        update(:count, type: :float),
        rename(:count, :amount),
        delete(:amount, name(:size))
      ]

      stand_in = after_ops!({:field, :count}, ops, model)

      assert value(stand_in, %{size: 7.0}) === {:ok, 7}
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
        update(:status, optional: true, old_clients_get: :todo),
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
        update(:status, optional: true, old_clients_get: :open),
        op(:delete_enum_value, attribute: :status, value: :stuck)
      ]

      refute may_give_none?(after_ops!({:field, :status}, ops, model))
    end

    # The value reads the attribute itself under its new type, which the same op doesn't rewrite.
    test "a type change whose value reads the attribute itself, then a rename" do
      model = model([{:title, :string, []}, {:count, :integer, []}])

      op =
        update(:count,
          type: :string,
          old_clients_get: %Value{
            args: [:count],
            term: {:function, String, :to_integer, [:count]}
          }
        )

      stand_in = after_ops!({:field, :count}, [op, rename(:count, :amount)], model)

      assert fields(stand_in) == [:amount]
      assert value(stand_in, %{amount: "007"}) === {:ok, 7}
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

    test "follows a rename of a to-one, a related field and a related type" do
      term = path([:place, :region, :name])

      ops = [
        op(:rename_relationship, from: :place, to: :spot),
        on(MyApp.Place, :rename_relationship, from: :region, to: :area),
        on(MyApp.Region, :rename_attribute, from: :name, to: :label),
        %{op: :rename_entity_type, from: MyApp.Region, to: MyApp.Area},
        %{op: :rename_entity_type, from: MyApp.Place, to: MyApp.Spot},
        on(MyApp.Area, :rename_attribute, from: :label, to: :caption),
        on(MyApp.Spot, :rename_relationship, from: :area, to: :zone)
      ]

      stand_in = title_after!(term, ops)

      assert fields(stand_in) == [:spot_id]
      assert reads(stand_in) == %{spot: %{zone: %{}}}
      assert value(stand_in, %{spot: %{zone: %{caption: "Lazio"}}}) == {:ok, "Lazio"}
      assert value(stand_in, %{place: %{region: %{name: "Lazio"}}}) == :none
    end

    test "follows a rename of a to-many, and of the type and the to-one pointing at the row" do
      tags =
        after_ops!(
          count({:relationship, [:tags]}),
          [op(:rename_relationship, from: :tags, to: :labels)],
          related_model()
        )

      assert reads(tags) == %{labels: %{}}

      ops = [
        on(MyApp.Item, :rename_relationship, from: :trip, to: :journey),
        %{op: :rename_entity_type, from: MyApp.Item, to: MyApp.Thing}
      ]

      items = after_ops!(most_common_status(), ops, items_model())

      assert reads(items) == %{{MyApp.Thing, :journey} => %{}}
      assert value(items, %{{MyApp.Thing, :journey} => [%{status: :box}]}) == {:ok, :box}
    end

    test "leaves the same names on another type alone" do
      ops = [
        on(MyApp.Region, :rename_attribute, from: :name, to: :label),
        on(MyApp.Tag, :delete_attribute, name: :name)
      ]

      stand_in = title(path([:parent, :name]))

      assert after_ops(stand_in, ops, related_model()) == {:ok, stand_in}
    end

    test "keeps to the rows it read when their names are used again" do
      ops = [
        op(:rename_relationship, from: :place, to: :spot),
        op(:add_relationship, name: :place, type: MyApp.Region, opts: []),
        op(:delete_relationship, name: :place),
        %{op: :rename_entity_type, from: MyApp.Place, to: MyApp.Spot},
        %{op: :create_entity_type, entity_type: MyApp.Place},
        on(MyApp.Place, :add_attribute, name: :city, type: :string, opts: []),
        on(MyApp.Place, :delete_attribute, name: :city),
        %{op: :delete_entity_type, entity_type: MyApp.Place, opts: [old_clients_get: []]}
      ]

      stand_in = title_after!(path([:place, :city]), ops)

      assert value(stand_in, %{spot: %{city: "Rome"}}) == {:ok, "Rome"}
    end

    test "puts a related field's value in its place" do
      ops = [
        on(MyApp.Place, :delete_attribute, name: :city, opts: [old_clients_get: name(:name)])
      ]

      stand_in = title_after!(path([:place, :city]), ops)

      assert value(stand_in, %{name: "Trip", place: %{name: "Centre"}}) == {:ok, "Centre"}
    end

    test "puts in a related field's place a value reading rows related to that one" do
      ops = [
        on(MyApp.Place, :delete_attribute,
          name: :city,
          opts: [old_clients_get: path([:region, :name])]
        ),
        on(MyApp.Region, :rename_attribute, from: :name, to: :label)
      ]

      stand_in = title_after!(path([:place, :city]), ops)

      assert reads(stand_in) == %{place: %{region: %{}}}
      assert value(stand_in, %{place: %{region: %{label: "Lazio"}}}) == {:ok, "Lazio"}
    end

    test "puts in a field's place a value reading related rows" do
      delete_name = delete(:name, path([:place, :city]))
      stand_in = title_after!(name(:name), [delete_name])

      assert fields(stand_in) == [:place_id]
      assert value(stand_in, %{place: %{city: "Rome"}}) == {:ok, "Rome"}
    end

    # The value is spelled as of the delete, so the name in it is the one right after that op.
    test "changes a type related to itself once for the row and once for the related row" do
      term = {:concat, [{:name, [:name]}, {:value, "/"}, {:name, [:parent, :name]}]}
      delete_name = delete(:name, path([:parent, :place, :city]))
      stand_in = title_after!(expression(term), [delete_name])

      grandparent = %{place: %{city: "Rome"}}
      parent = %{parent: grandparent, place: %{city: "Oslo"}}

      assert reads(stand_in) == %{parent: %{parent: %{place: %{}}, place: %{}}}
      assert value(stand_in, %{parent: parent}) == {:ok, "Oslo/Rome"}

      renamed = title_after!(expression(term), [rename(:name, :label)])

      assert value(renamed, %{label: "A", parent: %{label: "B"}}) == {:ok, "A/B"}
    end

    test "is unservable for a related field deleted with no value" do
      ops = [on(MyApp.Region, :delete_attribute, name: :name)]

      assert title_after(path([:place, :region, :name]), ops) == :unservable
      assert {:ok, _stand_in} = title_after(path([:place, :region, :code]), ops)
    end

    test "is unservable for a related field turned server-only" do
      ops = [on(MyApp.Place, :update_attribute, name: :city, changes: [server_only: true])]

      assert title_after(path([:place, :city]), ops) == :unservable
      assert {:ok, _stand_in} = title_after(path([:place, :name]), ops)
    end

    test "is unservable for a deleted way to related rows, whatever old clients get" do
      for opts <- [[], [old_clients_get: @user_id]] do
        place = op(:delete_relationship, name: :place, opts: opts)

        assert title_after(path([:place, :city]), [place]) == :unservable
      end

      guide = on(MyApp.Place, :delete_relationship, name: :guide, opts: [old_clients_get: nil])
      tags = op(:delete_relationship, name: :tags, opts: [old_clients_get: []])
      trip = on(MyApp.Item, :delete_relationship, name: :trip, opts: [old_clients_get: nil])

      assert title_after(path([:place, :guide, :name]), [guide]) == :unservable
      assert after_ops(count({:relationship, [:tags]}), [tags], related_model()) == :unservable

      assert after_ops(count({:referencing, MyApp.Item, :trip}), [trip], related_model()) ==
               :unservable
    end

    test "is unservable for a way to related rows that leads elsewhere since" do
      retarget = op(:update_relationship, name: :place, changes: [type: MyApp.Region])
      widen = op(:update_relationship, name: :place, changes: [type: [MyApp.Place]])
      tags = op(:update_relationship, name: :tags, changes: [type: [MyApp.Region]])

      assert title_after(path([:place, :name]), [retarget]) == :unservable
      assert title_after(path([:place, :name]), [widen]) == :unservable
      assert after_ops(count({:relationship, [:tags]}), [tags], related_model()) == :unservable
    end

    test "is unservable for a deleted related type" do
      region = %{op: :delete_entity_type, entity_type: MyApp.Region, opts: [old_clients_get: []]}
      tag = %{op: :delete_entity_type, entity_type: MyApp.Tag, opts: [old_clients_get: []]}
      item = %{op: :delete_entity_type, entity_type: MyApp.Item, opts: [old_clients_get: []]}

      assert title_after(path([:place, :region, :name]), [region]) == :unservable
      assert after_ops(count({:relationship, [:tags]}), [tag], related_model()) == :unservable

      assert after_ops(count({:referencing, MyApp.Item, :trip}), [item], related_model()) ==
               :unservable
    end

    test "leaves a stand-in alone when its own type is deleted" do
      delete_trip = %{
        op: :delete_entity_type,
        entity_type: MyApp.Trip,
        opts: [old_clients_get: []]
      }

      stand_in = title(path([:parent, :name]))

      assert after_ops(stand_in, [delete_trip], related_model()) == {:ok, stand_in}
    end

    # The rows the given value leads to aren't the ones the relationship leads to now.
    test "follows a way to related rows turned optional only with no value for old clients" do
      optional = op(:update_relationship, name: :place, changes: [optional: true])
      with_value = put_in(optional.changes, optional: true, old_clients_get: @user_id)
      stand_in = title(path([:place, :city]))

      assert after_ops(stand_in, [optional], related_model()) == {:ok, stand_in}
      assert after_ops(stand_in, [with_value], related_model()) == :unservable
    end

    test "gives a related enum's older values and casts a related field back" do
      add =
        on(MyApp.Item, :add_enum_value,
          attribute: :status,
          value: :sack,
          opts: [old_clients_get: :bag]
        )

      statuses = after_ops!(most_common_status(), [add], items_model())
      items = Enum.map([:sack, :box, :bag, :box, :sack], &%{status: &1})

      assert value(statuses, %{{MyApp.Item, :trip} => items}) == {:ok, :bag}

      rank = on(MyApp.Place, :update_attribute, name: :rank, changes: [type: :float])

      count =
        :count
        |> delete(path([:place, :rank]))
        |> option!(related_model())
        |> after_ops!([rank], Model.fold_op(related_model(), delete(:count)))

      assert value(count, %{place: %{rank: 3.0}}) === {:ok, 3}
      assert value(count, %{place: %{rank: 3.5}}) == :none
    end

    test "turns a nil related field into the value old clients get" do
      optional =
        on(MyApp.Place, :update_attribute,
          name: :city,
          changes: [optional: true, old_clients_get: name(:name)]
        )

      stand_in = title_after!(path([:place, :city]), [optional])

      assert value(stand_in, %{place: %{city: nil, name: "Centre"}}) == {:ok, "Centre"}
      assert value(stand_in, %{place: %{city: "Rome", name: "Centre"}}) == {:ok, "Rome"}
    end
  end

  describe "rewrite/4, a to-one turned into a to-many" do
    test "follows the to-many's rename, and the rename of its type" do
      ops = [
        op(:rename_relationship, from: :owner, to: :owners),
        %{op: :rename_entity_type, from: MyApp.User, to: MyApp.Member}
      ]

      stand_in = widened!([], ops)

      assert paths(stand_in) == [{[:owners], MyApp.Member, []}]
      assert value(stand_in, %{owners: [%{id: @user_id}]}) == {:ok, @user_id}
    end

    test "gives nil for every row once the to-many is deleted as empty, renamed or not" do
      delete = fn name -> op(:delete_relationship, name: name, opts: [old_clients_get: []]) end
      rename = op(:rename_relationship, from: :owner, to: :owners)

      for ops <- [[delete.(:owner)], [rename, delete.(:owners)]],
          opts <- [[], [old_clients_get: name(:creator_id)]] do
        assert widened(opts, ops) == {:ok, {:constant, nil}}
      end
    end

    test "is unservable once the to-many is deleted with nothing in its place" do
      assert widened([], [op(:delete_relationship, name: :owner)]) == :unservable
    end

    test "is unservable once the to-many leads to another type or a single row" do
      for type <- [[MyApp.Trip], MyApp.User] do
        op = op(:update_relationship, name: :owner, changes: [type: type])

        assert widened([], [op]) == :unservable
      end
    end

    test "is left alone as another relationship is deleted or takes the name it had" do
      rename = op(:rename_relationship, from: :owner, to: :owners)

      add = op(:add_relationship, name: :owner, type: [MyApp.User], opts: [])
      delete = op(:delete_relationship, name: :owner, opts: [old_clients_get: []])

      assert widened([], [rename, add, delete]) == widened([], [rename])
    end

    test "follows what stands in for several links" do
      option = [old_clients_get: name(:creator_id)]
      rename = op(:rename_relationship, from: :creator, to: :author)
      delete = op(:delete_relationship, name: :author)
      replace = Map.put(delete, :opts, old_clients_get: @user_id)
      several = %{author_id: @trip_id, owner: [%{id: "a"}, %{id: "b"}]}

      assert value(widened!(option, [rename]), several) == {:ok, @trip_id}
      assert value(widened!(option, [rename, replace]), several) == {:ok, @user_id}
      assert widened(option, [rename, delete]) == :unservable
    end

    test "gives the link where another deleted to-one was given the widened one" do
      delete = op(:delete_relationship, name: :creator, opts: [old_clients_get: name(:owner_id)])
      stand_in = after_ops!({:reference, :creator_id}, [delete, widen()], owners_model())

      assert value(stand_in, %{owner: [%{id: @user_id}]}) == {:ok, @user_id}
      assert value(stand_in, %{owner: []}) == {:ok, nil}
      assert value(stand_in, %{owner: [%{id: @user_id}, %{id: @trip_id}]}) == :none
    end

    test "gives its value for nil to a to-one turned optional before it's widened" do
      optional =
        op(:update_relationship,
          name: :owner,
          changes: [optional: true, old_clients_get: name(:creator_id)]
        )

      stand_in = after_ops!({:reference, :owner_id}, [optional, widen()], owners_model())

      assert value(stand_in, %{creator_id: @trip_id, owner: []}) == {:ok, @trip_id}
      assert value(stand_in, %{creator_id: @trip_id, owner: [%{id: @user_id}]}) == {:ok, @user_id}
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

    test "reads a fallback only when the values before it are nil" do
      place = %{city: "Rome", region: %NotIncluded{}}
      first = {:name, [:name]}
      second = {:name, [:place, :city]}
      third = {:name, [:place, :region, :code]}

      coalesce = {:coalesce, [first, second, third]}
      stand_in = title(expression(coalesce))

      assert value(stand_in, %{name: "Trip", place: %NotIncluded{}}) == {:ok, "Trip"}
      assert value(stand_in, %{name: nil, place: %NotIncluded{}}) == :none
      assert value(stand_in, %{name: nil, place: place}) == {:ok, "Rome"}
      assert value(stand_in, %{name: nil, place: %{place | city: nil}}) == :none
      assert value(stand_in, %{place: place}) == :none

      region = %{code: "LAZ"}

      assert value(stand_in, %{name: nil, place: %{city: nil, region: region}}) == {:ok, "LAZ"}
      assert value(stand_in, %{name: nil, place: %{city: nil, region: nil}}) == {:ok, nil}
    end

    test "reads a fallback inside another expression only when the values before it are nil" do
      coalesce = {:coalesce, [{:name, [:name]}, {:name, [:place, :city]}]}
      concat = title(expression({:concat, [coalesce, {:value, "!"}]}))
      at = title(expression({:at, {:split, coalesce, {:value, ","}}, {:value, 0}}))

      hidden = %{name: "Rome,Italy", place: %NotIncluded{}}

      assert value(concat, hidden) == {:ok, "Rome,Italy!"}
      assert value(at, hidden) == {:ok, "Rome"}

      assert value(concat, %{hidden | name: nil}) == :none
      assert value(at, %{hidden | name: nil}) == :none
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

      # The log has what other tests log meanwhile too. A message can have several lines, and each one
      # logged starts with its time.
      warning =
        "Hologram: the old_clients_get of :title on MyApp.Trip (line 3 of its migration) " <>
          "raised RuntimeError. Tabs of an older data model aren't sent the rows it happens for."

      assert [logged] =
               log
               |> String.split(~r/^(?=\S*\d\d:\d\d:\d\d\.\d{3} )/m)
               |> Enum.filter(&(&1 =~ "the old_clients_get of :title on MyApp.Trip"))

      assert logged =~ warning

      # The exception's message can hold values of the row.
      refute logged =~ "boom"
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
      assert cast_back_value(2.0, :float, :integer) === {:ok, 2}
      assert cast_back_value(-0.0, :float, :integer) === {:ok, 0}

      assert cast_back_value(9_007_199_254_740_994.0, :float, :integer) ===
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
      assert cast_back_value("7", :string, :integer) === {:ok, 7}

      assert cast_back_value("9007199254740993", :string, :integer) ===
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

    test "gives nil through a nil reference, on any hop" do
      stand_in = title(path([:place, :region, :name]))

      assert value(stand_in, %{place: nil}) == {:ok, nil}
      assert value(stand_in, %{place: %{region: nil}}) == {:ok, nil}
    end

    test "gives nothing through a to-one the row doesn't have, on any hop" do
      stand_in = title(path([:place, :region, :name]))

      assert value(stand_in, %{}) == :none
      assert value(stand_in, %{place: %{}}) == :none
    end

    test "gives nothing for a row read without its related rows" do
      place = title(path([:place, :city]))
      tags = count({:relationship, [:tags]})

      log =
        capture_log(fn ->
          assert value(place, %{place: %NotIncluded{}}) == :none
          assert value(tags, %{tags: %NotIncluded{}}) == :none
        end)

      # The log has what other tests log meanwhile too.
      refute log =~ "the old_clients_get of :title on MyApp.Trip"
      refute log =~ "the old_clients_get of :count on MyApp.Trip"
    end

    test "gives nothing for a set with a row that has no value to give" do
      new = on(MyApp.Item, :add_enum_value, attribute: :status, value: :sack, opts: [])
      stand_in = after_ops!(most_common_status(), [new], items_model())

      assert value(stand_in, %{{MyApp.Item, :trip} => [%{status: :bag}]}) == {:ok, :bag}

      assert value(stand_in, %{{MyApp.Item, :trip} => [%{status: :bag}, %{status: :sack}]}) ==
               :none
    end

    test "gives nil for the most common value of no rows" do
      assert value(most_common_status(), %{{MyApp.Item, :trip} => []}) == {:ok, nil}
    end

    test "gives the only link of a to-one turned into a to-many, and nil with none" do
      for opts <- [[], [old_clients_get: name(:creator_id)]] do
        stand_in = widened!(opts)

        assert value(stand_in, %{creator_id: @trip_id, owner: [%{id: @user_id}]}) ==
                 {:ok, @user_id}

        assert value(stand_in, %{creator_id: @trip_id, owner: []}) == {:ok, nil}
      end
    end

    test "gives what stands in for several links, and nothing without it" do
      row = %{creator_id: @trip_id, owner: [%{id: @user_id}, %{id: @trip_id}], reviewer_id: nil}

      assert value(widened!(), row) == :none
      assert value(widened!(old_clients_get: name(:creator_id)), row) == {:ok, @trip_id}
      assert value(widened!(old_clients_get: @user_id), row) == {:ok, @user_id}
      assert value(widened!(old_clients_get: name(:reviewer_id)), row) == {:ok, nil}
    end

    test "gives nothing for a row read without its links" do
      assert value(widened!(), %{owner: %NotIncluded{}}) == :none
      assert value(widened!(), %{}) == :none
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
