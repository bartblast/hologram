defmodule Hologram.Sync.Lens.OldRowTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.Sync.Lens

  # The functions a migration's fn values would be hoisted to.
  defmodule Functions do
    @spec fail(any) :: no_return
    def fail(_value), do: raise("boom")

    @spec shout(any) :: String.t() | nil
    def shout(nil), do: nil

    def shout(value), do: String.upcase(value)

    @spec wrong_type(any) :: integer
    def wrong_type(_value), do: 1
  end

  # The lens reads only the ops and the model terms, so the modules they name need not exist.
  @person MyApp.Person
  @place MyApp.Place
  @stop MyApp.Stop
  @trip MyApp.Trip

  @created [
    %{op: :create_entity_type, entity_type: @trip},
    %{op: :add_attribute, entity_type: @trip, name: :title, type: :string, opts: []},
    %{
      op: :add_attribute,
      entity_type: @trip,
      name: :status,
      type: :enum,
      opts: [values: [:draft, :live]]
    },
    %{
      op: :add_attribute,
      entity_type: @trip,
      name: :secret,
      type: :string,
      opts: [server_only: true]
    },
    %{op: :create_entity_type, entity_type: @stop},
    %{op: :add_attribute, entity_type: @stop, name: :city, type: :string, opts: []},
    %{
      op: :add_attribute,
      entity_type: @stop,
      name: :kind,
      type: :enum,
      opts: [values: [:sight, :meal]]
    },
    %{op: :add_relationship, entity_type: @stop, name: :trip, type: @trip, opts: []},
    %{op: :add_relationship, entity_type: @trip, name: :stops, type: [@stop], opts: []},
    %{op: :create_entity_type, entity_type: @person},
    %{op: :add_attribute, entity_type: @person, name: :name, type: :string, opts: []},
    %{op: :add_attribute, entity_type: @trip, name: :area, type: :string, opts: [optional: true]},
    %{op: :add_attribute, entity_type: @trip, name: :code, type: :string, opts: [optional: true]},
    %{op: :add_attribute, entity_type: @trip, name: :day, type: :date, opts: [optional: true]},
    %{op: :add_attribute, entity_type: @trip, name: :note, type: :string, opts: [optional: true]},
    %{
      op: :add_attribute,
      entity_type: @trip,
      name: :rank,
      type: :integer,
      opts: [optional: true]
    },
    %{
      op: :add_relationship,
      entity_type: @trip,
      name: :creator,
      type: @person,
      opts: [optional: true]
    },
    %{
      op: :add_relationship,
      entity_type: @trip,
      name: :owner,
      type: @person,
      opts: [optional: true]
    },
    %{
      op: :add_relationship,
      entity_type: @person,
      name: :manager,
      type: @person,
      opts: [optional: true]
    }
  ]

  @add_snack %{op: :add_enum_value, entity_type: @stop, attribute: :kind, value: :snack, opts: []}

  defp trip_op(kind, fields), do: Enum.into(fields, %{op: kind, entity_type: @trip, line: 3})

  defp delete_note(value),
    do: trip_op(:delete_attribute, name: :note, opts: [old_clients_get: value])

  defp expression(term), do: %Value{term: term}

  defp function(function, args),
    do: %Value{args: args, term: {:function, Functions, function, args}}

  # What a tab built right before the given ops gets for the row, spelled as the ops leave it.
  defp old_row(ops, entity_type, row) do
    pre_model = Model.fold(Model.empty(), @created)
    {:ok, lens} = Lens.build(pre_model, ops)

    Lens.old_row(lens, entity_type, row, Model.fold(pre_model, ops))
  end

  test "a row no op touched comes out as it is" do
    row = %{id: "t1", title: "Paris", status: :live}

    assert old_row([], @trip, row) == {:ok, row}
  end

  test "an attribute renamed since goes out under its old name" do
    ops = [%{op: :rename_attribute, entity_type: @trip, from: :title, to: :name}]

    assert old_row(ops, @trip, %{name: "Paris"}) == {:ok, %{title: "Paris"}}
  end

  test "a to-one renamed since goes out under its old name, its reference field too" do
    ops = [%{op: :rename_relationship, entity_type: @stop, from: :trip, to: :journey}]

    assert old_row(ops, @stop, %{journey_id: "t1"}) == {:ok, %{trip_id: "t1"}}

    assert old_row(ops, @stop, %{journey: %{title: "Paris"}}) ==
             {:ok, %{trip: %{title: "Paris"}}}
  end

  test "a to-many renamed since goes out under its old name" do
    ops = [%{op: :rename_relationship, entity_type: @trip, from: :stops, to: :halts}]

    assert old_row(ops, @trip, %{halts: [%{city: "Lyon"}]}) ==
             {:ok, %{stops: [%{city: "Lyon"}]}}
  end

  test "a row of a type renamed since is given by its current name" do
    ops = [%{op: :rename_entity_type, from: @trip, to: MyApp.Journey}]

    assert old_row(ops, MyApp.Journey, %{title: "Paris"}) == {:ok, %{title: "Paris"}}
  end

  test "a {Type, ref} list goes out under the tab's names of the type and the to-one" do
    ops = [
      %{op: :rename_entity_type, from: @stop, to: MyApp.Halt},
      %{op: :rename_relationship, entity_type: MyApp.Halt, from: :trip, to: :journey}
    ]

    row = %{:id => "t1", {MyApp.Halt, :journey} => [%{city: "Lyon", journey_id: "t1"}]}

    assert old_row(ops, @trip, row) ==
             {:ok, %{:id => "t1", {@stop, :trip} => [%{city: "Lyon", trip_id: "t1"}]}}
  end

  test "what is new since is left out" do
    ops = [
      %{
        op: :add_attribute,
        entity_type: @trip,
        name: :rating,
        type: :integer,
        opts: [optional: true]
      },
      %{op: :create_entity_type, entity_type: @place},
      %{
        op: :add_relationship,
        entity_type: @stop,
        name: :place,
        type: @place,
        opts: [optional: true]
      },
      %{op: :add_relationship, entity_type: @trip, name: :places, type: [@place], opts: []}
    ]

    assert old_row(ops, @trip, %{title: "Paris", rating: 3, places: []}) ==
             {:ok, %{title: "Paris"}}

    assert old_row(ops, @stop, %{city: "Lyon", place_id: "p1", place: %{id: "p1"}}) ==
             {:ok, %{city: "Lyon"}}
  end

  test "a {Type, ref} list of a to-one new since is left out" do
    ops = [
      %{
        op: :add_relationship,
        entity_type: @stop,
        name: :next,
        type: @trip,
        opts: [optional: true]
      }
    ]

    assert old_row(ops, @trip, %{:id => "t1", {@stop, :next} => [%{city: "Lyon"}]}) ==
             {:ok, %{id: "t1"}}
  end

  test "an enum value renamed since goes out with its old label" do
    ops = [
      %{op: :rename_enum_value, entity_type: @trip, attribute: :status, from: :live, to: :open}
    ]

    assert old_row(ops, @trip, %{status: :open}) == {:ok, %{status: :live}}
    assert old_row(ops, @trip, %{status: :draft}) == {:ok, %{status: :draft}}
    assert old_row(ops, @trip, %{status: nil}) == {:ok, %{status: nil}}
  end

  test "a row holding an enum value added since is withheld" do
    assert old_row([@add_snack], @stop, %{kind: :snack}) == :withheld
    assert old_row([@add_snack], @stop, %{kind: :meal}) == {:ok, %{kind: :meal}}
  end

  test "a row holding an enum value added since, given by a row of a {Type, ref} list, is withheld" do
    ops = [%{op: :add_enum_value, entity_type: @trip, attribute: :status, value: :done, opts: []}]
    row = %{:id => "t1", {@stop, :trip} => [%{trip: %{status: :done}}]}

    assert old_row(ops, @trip, row) == :withheld
  end

  test "an enum value added since that old clients get as an older one goes out as it" do
    ops = [Map.put(@add_snack, :opts, old_clients_get: :meal)]

    assert old_row(ops, @stop, %{kind: :snack}) == {:ok, %{kind: :meal}}
  end

  test "a row of a type created since is withheld" do
    ops = [%{op: :create_entity_type, entity_type: @place}]

    assert old_row(ops, @place, %{}) == :withheld
  end

  test "a row of a type deleted since, old clients getting none of its rows, is withheld" do
    ops = [
      %{op: :delete_relationship, entity_type: @trip, name: :stops, opts: [old_clients_get: []]},
      %{op: :delete_entity_type, entity_type: @stop, opts: [old_clients_get: []]}
    ]

    assert old_row(ops, @stop, %{city: "Lyon"}) == :withheld
  end

  test "a server-only attribute isn't sent" do
    assert old_row([], @trip, %{title: "Paris", secret: "s"}) == {:ok, %{title: "Paris"}}
  end

  # Each list's rows read the row holding it with the other lists, so going through every one of
  # them from each would take a time growing with the factorial of their number.
  @tag timeout: 5_000
  test "a row of many {Type, ref} lists is read in time linear in them" do
    types = [
      MyApp.List1,
      MyApp.List2,
      MyApp.List3,
      MyApp.List4,
      MyApp.List5,
      MyApp.List6,
      MyApp.List7,
      MyApp.List8,
      MyApp.List9,
      MyApp.List10
    ]

    created =
      Enum.flat_map(types, fn type ->
        [
          %{op: :create_entity_type, entity_type: type},
          %{op: :add_relationship, entity_type: type, name: :trip, type: @trip, opts: []}
        ]
      end)

    model =
      Model.empty()
      |> Model.fold(@created)
      |> Model.fold(created)

    {:ok, lens} = Lens.build(model, [])
    row = Map.new(types, &{{&1, :trip}, [%{id: "x"}]})

    assert Lens.old_row(lens, @trip, row, model) == {:ok, row}
  end

  test "a server-only enum's values keep no row from the tab" do
    tier = %{
      op: :add_attribute,
      entity_type: @trip,
      name: :tier,
      type: :enum,
      opts: [optional: true, server_only: true, values: [:basic]]
    }

    pre_model =
      Model.empty()
      |> Model.fold(@created)
      |> Model.fold([tier])

    ops = [%{op: :add_enum_value, entity_type: @trip, attribute: :tier, value: :gold, opts: []}]
    {:ok, lens} = Lens.build(pre_model, ops)
    row = %{title: "Paris", tier: :gold}

    assert Lens.old_row(lens, @trip, row, Model.fold(pre_model, ops)) == {:ok, %{title: "Paris"}}
  end

  test "system fields go out as they are" do
    row = %{id: "t1", server_updated_seq: 4, created_at: ~U[2026-01-01 00:00:00Z]}

    assert old_row([], @trip, row) == {:ok, row}
  end

  test "nested rows go out in their own old shape, without the ones the tab isn't told about" do
    ops = [
      %{op: :rename_attribute, entity_type: @stop, from: :city, to: :town},
      @add_snack
    ]

    row = %{
      :id => "t1",
      :stops => [%{town: "Lyon", kind: :meal}, %{town: "Nice", kind: :snack}],
      {@stop, :trip} => [%{town: "Dijon", kind: :snack}, %{town: "Metz"}]
    }

    assert old_row(ops, @trip, row) ==
             {:ok,
              %{
                :id => "t1",
                :stops => [%{city: "Lyon", kind: :meal}],
                {@stop, :trip} => [%{city: "Metz"}]
              }}
  end

  test "a nested to-one row the tab isn't told about leaves its reference" do
    ops = [
      %{op: :add_enum_value, entity_type: @trip, attribute: :status, value: :done, opts: []}
    ]

    assert old_row(ops, @stop, %{trip: %{id: "t1", status: :done}}) == {:ok, %{trip_id: "t1"}}
    assert old_row(ops, @stop, %{city: "Lyon", trip: %{status: :done}}) == {:ok, %{city: "Lyon"}}
    assert old_row(ops, @stop, %{trip: nil}) == {:ok, %{trip: nil}}
  end

  test "a field the type doesn't have right after the migration raises" do
    ops = [%{op: :rename_attribute, entity_type: @trip, from: :title, to: :name}]

    message =
      "MyApp.Trip has no field :title right after the migration - a row is given in the shape " <>
        "the model has there"

    assert_raise Hologram.MisuseError, message, fn -> old_row(ops, @trip, %{title: "Paris"}) end
  end

  test "a field of a nested row the type doesn't have raises, though the row is withheld" do
    ops = [%{op: :create_entity_type, entity_type: @place}]

    assert_raise Hologram.MisuseError, ~r/MyApp.Place has no field :city/, fn ->
      old_row(ops, @place, %{city: "Lyon"})
    end

    assert_raise Hologram.MisuseError, ~r/MyApp.Stop has no field :town/, fn ->
      old_row([@add_snack], @trip, %{stops: [%{kind: :snack, town: "Lyon"}]})
    end
  end

  test "a {Type, ref} key naming no to-one at the type raises" do
    assert_raise Hologram.MisuseError, ~r/MyApp.Trip has no field \{MyApp.Stop, :city\}/, fn ->
      old_row([], @trip, %{{@stop, :city} => []})
    end
  end

  test "a type the model doesn't have right after the migration raises" do
    ops = [%{op: :rename_entity_type, from: @trip, to: MyApp.Journey}]

    assert_raise Hologram.MisuseError,
                 "there is no entity type MyApp.Trip right after the migration",
                 fn ->
                   old_row(ops, @trip, %{})
                 end
  end

  test "a row that isn't a plain map raises" do
    assert_raise Hologram.MisuseError,
                 ~r/expected a MyApp.Trip row as a map, got: ~D\[2026-01-01\]/,
                 fn ->
                   old_row([], @trip, ~D[2026-01-01])
                 end
  end

  test "a to-one or a to-many of the wrong shape raises" do
    assert_raise Hologram.MisuseError, ~r/:trip of a MyApp.Stop row is a to-one/, fn ->
      old_row([], @stop, %{trip: "t1"})
    end

    assert_raise Hologram.MisuseError, ~r/:stops of a MyApp.Trip row is a list of rows/, fn ->
      old_row([], @trip, %{stops: %{}})
    end

    assert_raise Hologram.MisuseError, ~r/:stops of a MyApp.Trip row holds rows as maps/, fn ->
      old_row([], @trip, %{stops: ["s1"]})
    end
  end

  test "a nested row whose id or reference the row holding it contradicts raises" do
    assert_raise Hologram.MisuseError,
                 ~s(:id of a MyApp.Person row is "p2", but the row it is nested in says "p1"),
                 fn -> old_row([], @trip, %{creator_id: "p1", creator: %{id: "p2"}}) end

    row = %{:id => "t1", {@stop, :trip} => [%{trip_id: "t2"}]}

    assert_raise Hologram.MisuseError,
                 ~s(:trip_id of a MyApp.Stop row is "t2", but the row it is nested in says "t1"),
                 fn -> old_row([], @trip, row) end
  end

  test "a to-one given as both its reference and its row, nil in only one, raises" do
    assert_raise Hologram.MisuseError,
                 ~s(:creator_id of a MyApp.Trip row is nil, but the row under :creator is %{id: "p1"}),
                 fn -> old_row([], @trip, %{creator_id: nil, creator: %{id: "p1"}}) end

    assert_raise Hologram.MisuseError,
                 ~s(:creator_id of a MyApp.Trip row is "p1", but the row under :creator is nil),
                 fn -> old_row([], @trip, %{creator_id: "p1", creator: nil}) end
  end

  test "a {Type, ref} row giving the row under ref gives the row holding the list again" do
    holder = %{:id => "t1", :title => "Paris"}

    assert old_row([], @trip, Map.put(holder, {@stop, :trip}, [%{trip: %{id: "t1"}}])) ==
             {:ok, Map.put(holder, {@stop, :trip}, [%{trip: %{id: "t1"}}])}

    assert_raise Hologram.MisuseError,
                 ~s(:title of the row under :trip of a MyApp.Stop row is "Rome", but the row ) <>
                   ~s(holding the list, which it is, says "Paris"),
                 fn ->
                   old_row(
                     [],
                     @trip,
                     Map.put(holder, {@stop, :trip}, [%{trip: %{title: "Rome"}}])
                   )
                 end

    assert_raise Hologram.MisuseError,
                 ":trip of a MyApp.Stop row is nil, but the row is in a list of the row it " <>
                   "points at by :trip",
                 fn -> old_row([], @trip, Map.put(holder, {@stop, :trip}, [%{trip: nil}])) end

    assert_raise Hologram.MisuseError,
                 ~r/the row under :trip of a MyApp.Stop row gives :stops, but it is the row holding/,
                 fn ->
                   old_row([], @trip, Map.put(holder, {@stop, :trip}, [%{trip: %{stops: []}}]))
                 end
  end

  test "a {Type, ref} row's row under ref takes struct values and refuses a struct row" do
    row = %{:id => "t1", {@stop, :trip} => [%{trip: %{day: ~D[2026-01-01]}}]}

    assert old_row([], @trip, row) == {:ok, row}

    assert_raise Hologram.MisuseError,
                 ~r/:trip of a MyApp.Stop row is a to-one, given as a row/,
                 fn ->
                   old_row([], @trip, %{:id => "t1", {@stop, :trip} => [%{trip: ~D[2026-01-01]}]})
                 end
  end

  test "{Type, ref} rows giving the row under ref that disagree with each other raise" do
    row = %{:id => "t1", {@stop, :trip} => [%{trip: %{area: "X"}}, %{trip: %{area: "Y"}}]}

    assert_raise Hologram.MisuseError,
                 ~s(:area of the row under :trip of a MyApp.Stop row is "Y", but the row ) <>
                   ~s(holding the list, which it is, says "X"),
                 fn -> old_row([], @trip, row) end
  end

  describe "given members" do
    test "a deleted attribute goes out as what old clients get" do
      assert old_row([delete_note("none")], @trip, %{title: "Paris"}) ==
               {:ok, %{title: "Paris", note: "none"}}

      assert old_row([delete_note(nil)], @trip, %{title: "Paris"}) ==
               {:ok, %{title: "Paris", note: nil}}

      joined = expression({:concat, [{:name, [:area]}, {:value, ": "}, {:name, [:title]}]})

      assert old_row([delete_note(joined)], @trip, %{area: "EU", title: "Paris"}) ==
               {:ok, %{area: "EU", title: "Paris", note: "EU: Paris"}}

      shouted = function(:shout, [:title])

      assert old_row([delete_note(shouted)], @trip, %{title: "Paris"}) ==
               {:ok, %{title: "Paris", note: "PARIS"}}
    end

    test "a deleted to-one goes out as its reference" do
      for value <- [expression({:name, [:creator]}), expression({:name, [:creator_id]})] do
        ops = [trip_op(:delete_relationship, name: :owner, opts: [old_clients_get: value])]

        assert old_row(ops, @trip, %{creator_id: "p1"}) ==
                 {:ok, %{creator_id: "p1", owner_id: "p1"}}

        assert old_row(ops, @trip, %{creator: %{id: "p1", name: "Ann"}}) ==
                 {:ok, %{creator: %{id: "p1", name: "Ann"}, owner_id: "p1"}}
      end
    end

    test "a deleted to-many goes out as what old clients get" do
      ops = [trip_op(:delete_relationship, name: :stops, opts: [old_clients_get: []])]

      assert old_row(ops, @trip, %{title: "Paris"}) == {:ok, %{title: "Paris", stops: []}}
    end

    test "a value whose type changed since goes out cast back" do
      ops = [trip_op(:update_attribute, name: :code, changes: [type: :float])]

      assert old_row(ops, @trip, %{code: 1.5}) == {:ok, %{code: "1.5"}}
      assert old_row(ops, @trip, %{code: nil}) == {:ok, %{code: nil}}
    end

    test "a row holding a value that doesn't cast back is withheld" do
      ops = [trip_op(:update_attribute, name: :rank, changes: [type: :float])]

      assert old_row(ops, @trip, %{rank: 2.0}) == {:ok, %{rank: 2}}
      assert old_row(ops, @trip, %{rank: 2.5}) == :withheld
    end

    test "a value whose type changed since goes out as what old clients get" do
      ops = [trip_op(:update_attribute, name: :rank, changes: [old_clients_get: 0, type: :float])]

      assert old_row(ops, @trip, %{rank: 2.5}) == {:ok, %{rank: 0}}
    end

    test "a nested row withheld leaves the id a copy of it a row of its lists gives" do
      ops = [trip_op(:update_attribute, name: :title, changes: [optional: true])]
      trip = %{:title => nil, {@stop, :trip} => [%{trip: %{id: "t1"}}]}

      assert old_row(ops, @stop, %{trip: trip}) == {:ok, %{trip_id: "t1"}}
    end

    test "a row holding nil in a member turned optional since is withheld" do
      ops = [trip_op(:update_attribute, name: :title, changes: [optional: true])]

      assert old_row(ops, @trip, %{title: nil}) == :withheld
      assert old_row(ops, @trip, %{title: "Paris"}) == {:ok, %{title: "Paris"}}
      assert old_row(ops, @trip, %{status: :live}) == {:ok, %{status: :live}}
    end

    test "a to-one turned optional since, given as a nil row, withholds the row" do
      ops = [
        %{
          trip_op(:update_relationship, name: :trip, changes: [optional: true])
          | entity_type: @stop
        }
      ]

      assert old_row(ops, @stop, %{trip: nil}) == :withheld
      assert old_row(ops, @stop, %{trip_id: nil}) == :withheld
      assert old_row(ops, @stop, %{trip: %{id: "t1"}}) == {:ok, %{trip: %{id: "t1"}}}
    end

    test "a member turned optional since goes out as what old clients get in place of nil" do
      changes = [old_clients_get: "none", optional: true]
      ops = [trip_op(:update_attribute, name: :title, changes: changes)]

      assert old_row(ops, @trip, %{title: nil}) == {:ok, %{title: "none"}}
      assert old_row(ops, @trip, %{title: "Paris"}) == {:ok, %{title: "Paris"}}
    end

    test "a to-one turned into a to-many goes out as the reference to its one row" do
      ops = [trip_op(:update_relationship, name: :owner, changes: [type: [@person]])]

      assert old_row(ops, @trip, %{owner: [%{id: "p1"}]}) == {:ok, %{owner_id: "p1"}}
      assert old_row(ops, @trip, %{owner: []}) == {:ok, %{owner_id: nil}}
      assert old_row(ops, @trip, %{owner: [%{id: "p1"}, %{id: "p2"}]}) == :withheld

      message = ~r/the only row under :owner gives no :id/

      assert_raise Hologram.MisuseError, message, fn ->
        old_row(ops, @trip, %{owner: [%{name: "Ann"}]})
      end

      assert_raise Hologram.MisuseError, message, fn ->
        old_row(ops, @trip, %{owner: [%{id: nil}]})
      end
    end

    test "a member computed through a nested to-one row" do
      ops = [delete_note(expression({:name, [:creator, :name]}))]

      assert old_row(ops, @trip, %{creator: %{name: "Ann"}}) ==
               {:ok, %{creator: %{name: "Ann"}, note: "Ann"}}

      assert old_row(ops, @trip, %{creator: nil}) == {:ok, %{creator: nil, note: nil}}
    end

    test "a reference a member reads as a value is needed, though the member goes through its to-one" do
      value = expression({:coalesce, [{:name, [:creator, :manager_id]}, {:name, [:creator_id]}]})
      ops = [trip_op(:delete_relationship, name: :owner, opts: [old_clients_get: value])]

      assert_raise Hologram.MisuseError,
                   "a MyApp.Trip row gives no :creator_id, which what old tabs get for :owner is " <>
                     "computed from - give it in the row",
                   fn -> old_row(ops, @trip, %{creator: %{manager_id: "p2"}}) end

      assert old_row(ops, @trip, %{creator_id: "p1", creator: %{manager_id: nil}}) ==
               {:ok, %{creator_id: "p1", creator: %{manager_id: nil}, owner_id: "p1"}}

      assert old_row(ops, @trip, %{creator_id: "p1", creator: %{manager_id: "p2"}}) ==
               {:ok, %{creator_id: "p1", creator: %{manager_id: "p2"}, owner_id: "p2"}}

      nested =
        expression(
          {:coalesce,
           [{:name, [:creator, :manager, :manager_id]}, {:name, [:creator, :manager_id]}]}
        )

      nested_ops = [trip_op(:delete_relationship, name: :owner, opts: [old_clients_get: nested])]

      assert_raise Hologram.MisuseError,
                   ~r/a MyApp.Trip row gives no \[:creator, :manager_id\],/,
                   fn ->
                     old_row(nested_ops, @trip, %{creator: %{manager: %{manager_id: "p3"}}})
                   end

      row = %{creator: %{manager_id: "p2", manager: %{manager_id: nil}}}

      assert old_row(nested_ops, @trip, row) == {:ok, Map.put(row, :owner_id, "p2")}
    end

    test "a member computed from {Type, ref} rows" do
      counted = expression({:count, {:referencing, @stop, :trip}})
      ops = [trip_op(:delete_attribute, name: :rank, opts: [old_clients_get: counted])]
      row = %{:id => "t1", {@stop, :trip} => [%{city: "Lyon"}, %{city: "Nice"}]}

      assert old_row(ops, @trip, row) == {:ok, Map.put(row, :rank, 2)}
    end

    test "a member computed from {Type, ref} rows, one of which gives the row holding it" do
      counted = expression({:count, {:referencing, @stop, :trip}})
      ops = [trip_op(:delete_attribute, name: :rank, opts: [old_clients_get: counted])]
      stops = [%{city: "Lyon", trip: %{id: "t1"}}, %{city: "Nice"}]
      row = %{:id => "t1", {@stop, :trip} => stops}

      assert old_row(ops, @trip, row) ==
               {:ok,
                %{
                  :id => "t1",
                  :rank => 2,
                  {@stop, :trip} => [%{city: "Lyon", trip: %{id: "t1", rank: 2}}, %{city: "Nice"}]
                }}
    end

    test "a {Type, ref} row giving its reference to a row holding the list that gives no id" do
      ops = [trip_op(:delete_attribute, name: :rank, opts: [old_clients_get: 0])]

      assert_raise Hologram.MisuseError,
                   ~r/a MyApp.Stop row under \{MyApp.Stop, :trip\} gives :trip_id nil, but it points at the MyApp.Trip row holding it/,
                   fn -> old_row(ops, @trip, %{{@stop, :trip} => [%{trip_id: nil}]}) end

      assert_raise Hologram.MisuseError,
                   ~r/gives :trip_id "t1", but the MyApp.Trip row holding it gives no :id - give it :id "t1"/,
                   fn -> old_row(ops, @trip, %{{@stop, :trip} => [%{trip_id: "t1"}]}) end

      assert old_row(ops, @trip, %{:id => "t1", {@stop, :trip} => [%{trip_id: "t1"}]}) ==
               {:ok, %{:id => "t1", :rank => 0, {@stop, :trip} => [%{trip_id: "t1"}]}}
    end

    test "a member of a {Type, ref} row reads back through the row holding it the list it's in" do
      visits = %{
        op: :add_attribute,
        entity_type: @stop,
        name: :visits,
        type: :integer,
        opts: [optional: true]
      }

      pre_model =
        Model.empty()
        |> Model.fold(@created)
        |> Model.fold([visits])

      ops = [
        %{
          op: :delete_attribute,
          entity_type: @stop,
          name: :visits,
          line: 3,
          opts: [old_clients_get: expression({:name, [:trip, :rank]})]
        },
        trip_op(:delete_attribute,
          name: :rank,
          opts: [old_clients_get: expression({:count, {:referencing, @stop, :trip}})]
        )
      ]

      {:ok, lens} = Lens.build(pre_model, ops)
      row = %{:id => "t1", {@stop, :trip} => [%{id: "s1"}, %{id: "s2"}]}

      assert Lens.old_row(lens, @trip, row, Model.fold(pre_model, ops)) ==
               {:ok,
                Map.put(
                  %{row | {@stop, :trip} => [%{id: "s1", visits: 2}, %{id: "s2", visits: 2}]},
                  :rank,
                  2
                )}
    end

    test "a member of a nested to-one row reads its id from the reference beside it" do
      name = function(:shout, [:id])

      ops = [
        %{
          op: :delete_attribute,
          entity_type: @person,
          name: :name,
          line: 3,
          opts: [old_clients_get: name]
        }
      ]

      assert old_row(ops, @trip, %{creator_id: "p1", creator: %{}}) ==
               {:ok, %{creator_id: "p1", creator: %{name: "P1"}}}
    end

    test "a member reads the id of a nested to-one row from the reference beside it" do
      value = expression({:name, [:creator, :id]})
      ops = [trip_op(:delete_relationship, name: :owner, opts: [old_clients_get: value])]

      assert old_row(ops, @trip, %{creator_id: "p1", creator: %{}}) ==
               {:ok, %{creator_id: "p1", creator: %{}, owner_id: "p1"}}
    end

    test "a row nested in a nested row reads what its own holder implies" do
      city = function(:shout, [:trip_id])

      ops = [
        %{
          op: :delete_attribute,
          entity_type: @stop,
          name: :city,
          line: 3,
          opts: [old_clients_get: city]
        }
      ]

      row = %{trip_id: "t1", trip: %{{@stop, :trip} => [%{}]}}

      assert old_row(ops, @stop, row) ==
               {:ok, %{city: "T1", trip_id: "t1", trip: %{{@stop, :trip} => [%{city: "T1"}]}}}
    end

    test "the rows of a {Type, ref} list and the row holding it read what one of them gives under ref" do
      city = expression({:name, [:trip, :area]})

      ops = [
        %{
          op: :delete_attribute,
          entity_type: @stop,
          name: :city,
          line: 3,
          opts: [old_clients_get: city]
        },
        delete_note(expression({:name, [:area]}))
      ]

      row = %{:id => "t1", {@stop, :trip} => [%{trip: %{area: "X"}}, %{}]}

      assert old_row(ops, @trip, row) ==
               {:ok,
                %{
                  :id => "t1",
                  :note => "X",
                  {@stop, :trip} => [%{trip: %{area: "X", note: "X"}, city: "X"}, %{city: "X"}]
                }}
    end

    test "the row a {Type, ref} row gives under ref reads the fields of the row holding the list" do
      ops = [delete_note(expression({:name, [:title]}))]
      row = %{:id => "t1", :title => "Paris", {@stop, :trip} => [%{trip: %{id: "t1"}}]}

      assert old_row(ops, @trip, row) ==
               {:ok,
                %{
                  :id => "t1",
                  :title => "Paris",
                  :note => "Paris",
                  {@stop, :trip} => [%{trip: %{id: "t1", note: "Paris"}}]
                }}
    end

    test "a member of a {Type, ref} row reads the title its own row under ref gives with the holder's" do
      city = expression({:name, [:trip, :title]})

      ops = [
        %{
          op: :delete_attribute,
          entity_type: @stop,
          name: :city,
          line: 3,
          opts: [old_clients_get: city]
        }
      ]

      row = %{:id => "t1", :title => "Paris", {@stop, :trip} => [%{trip: %{id: "t1"}}]}

      assert old_row(ops, @trip, row) ==
               {:ok,
                %{
                  :id => "t1",
                  :title => "Paris",
                  {@stop, :trip} => [%{trip: %{id: "t1"}, city: "Paris"}]
                }}
    end

    test "a member of a {Type, ref} row reads the row holding it through the to-one" do
      city = expression({:name, [:trip, :title]})

      ops = [
        %{
          op: :delete_attribute,
          entity_type: @stop,
          name: :city,
          line: 3,
          opts: [old_clients_get: city]
        }
      ]

      row = %{:id => "t1", :title => "Paris", {@stop, :trip} => [%{}]}

      assert old_row(ops, @trip, row) ==
               {:ok, %{:id => "t1", :title => "Paris", {@stop, :trip} => [%{city: "Paris"}]}}
    end

    test "a member of a {Type, ref} row reads its reference from the id of the row holding it" do
      city = function(:shout, [:trip_id])

      ops = [
        %{
          op: :delete_attribute,
          entity_type: @stop,
          name: :city,
          line: 3,
          opts: [old_clients_get: city]
        }
      ]

      row = %{:id => "t1", {@stop, :trip} => [%{}]}

      assert old_row(ops, @trip, row) == {:ok, %{:id => "t1", {@stop, :trip} => [%{city: "T1"}]}}
    end

    test "a field a member is computed from that the row doesn't give raises" do
      ops = [delete_note(expression({:name, [:creator, :name]}))]

      assert_raise Hologram.MisuseError,
                   "a MyApp.Trip row gives no [:creator, :name], which what old tabs get for " <>
                     ":note is computed from - give it in the row",
                   fn -> old_row(ops, @trip, %{creator: %{id: "p1"}}) end

      assert_raise Hologram.MisuseError, ~r/a MyApp.Trip row gives no :creator,/, fn ->
        old_row(ops, @trip, %{creator_id: "p1"})
      end

      counted = expression({:count, {:referencing, @stop, :trip}})
      count = [trip_op(:delete_attribute, name: :rank, opts: [old_clients_get: counted])]

      assert_raise Hologram.MisuseError, ~r/gives no \{MyApp.Stop, :trip\}/, fn ->
        old_row(count, @trip, %{id: "t1"})
      end
    end

    test "a fn that raises lets it through" do
      assert_raise RuntimeError, "boom", fn ->
        old_row([delete_note(function(:fail, [:title]))], @trip, %{title: "Paris"})
      end
    end

    # The members are tried in both orders, since a map's order isn't the order of its keys.
    test "a fn that raises lets it through though another member withholds the row" do
      fail = function(:fail, [:area])

      cases = [
        {trip_op(:update_attribute, name: :rank, changes: [type: :float]), :code, %{rank: 2.5}},
        {trip_op(:update_attribute, name: :day, changes: [type: :datetime]), :rank,
         %{day: ~U[2026-01-01 10:00:00Z]}}
      ]

      for {withholding, failing, row} <- cases do
        ops = [
          withholding,
          trip_op(:delete_attribute, name: failing, opts: [old_clients_get: fail])
        ]

        assert_raise RuntimeError, "boom", fn ->
          old_row(ops, @trip, Map.put(row, :area, "EU"))
        end
      end
    end

    test "a fn giving a value of another type raises" do
      message =
        "the old_clients_get of :note on MyApp.Trip (line 3 of its migration) gave a value that " <>
          "isn't of the type the member had: 1"

      assert_raise ArgumentError, message, fn ->
        old_row([delete_note(function(:wrong_type, [:title]))], @trip, %{title: "Paris"})
      end
    end
  end
end
