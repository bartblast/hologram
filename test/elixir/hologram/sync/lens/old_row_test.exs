defmodule Hologram.Sync.Lens.OldRowTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Entity.Model
  alias Hologram.Sync.Lens

  # The lens reads only the ops and the model terms, so the modules they name need not exist.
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
    %{op: :add_relationship, entity_type: @trip, name: :stops, type: [@stop], opts: []}
  ]

  @add_snack %{op: :add_enum_value, entity_type: @stop, attribute: :kind, value: :snack, opts: []}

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

    assert old_row(ops, @stop, %{city: "Lyon", place_id: "p1", place: nil}) ==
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

  test "a server-only enum's values keep no row from the tab" do
    ops = [
      %{
        op: :add_attribute,
        entity_type: @trip,
        name: :tier,
        type: :enum,
        opts: [optional: true, server_only: true, values: [:basic]]
      },
      %{op: :add_enum_value, entity_type: @trip, attribute: :tier, value: :gold, opts: []}
    ]

    assert old_row(ops, @trip, %{title: "Paris", tier: :gold}) == {:ok, %{title: "Paris"}}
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

    assert_raise ArgumentError, message, fn -> old_row(ops, @trip, %{title: "Paris"}) end
  end

  test "a field of a nested row the type doesn't have raises, though the row is withheld" do
    ops = [%{op: :create_entity_type, entity_type: @place}]

    assert_raise ArgumentError, ~r/MyApp.Place has no field :city/, fn ->
      old_row(ops, @place, %{city: "Lyon"})
    end

    assert_raise ArgumentError, ~r/MyApp.Stop has no field :town/, fn ->
      old_row([@add_snack], @trip, %{stops: [%{kind: :snack, town: "Lyon"}]})
    end
  end

  test "a {Type, ref} key naming no to-one at the type raises" do
    assert_raise ArgumentError, ~r/MyApp.Trip has no field \{MyApp.Stop, :city\}/, fn ->
      old_row([], @trip, %{{@stop, :city} => []})
    end
  end

  test "a type the model doesn't have right after the migration raises" do
    ops = [%{op: :rename_entity_type, from: @trip, to: MyApp.Journey}]

    assert_raise ArgumentError,
                 "there is no entity type MyApp.Trip right after the migration",
                 fn ->
                   old_row(ops, @trip, %{})
                 end
  end

  test "a row that isn't a plain map raises" do
    assert_raise ArgumentError,
                 ~r/expected a MyApp.Trip row as a map, got: ~D\[2026-01-01\]/,
                 fn ->
                   old_row([], @trip, ~D[2026-01-01])
                 end
  end

  test "a to-one or a to-many of the wrong shape raises" do
    assert_raise ArgumentError, ~r/:trip of a MyApp.Stop row is a to-one/, fn ->
      old_row([], @stop, %{trip: "t1"})
    end

    assert_raise ArgumentError, ~r/:stops of a MyApp.Trip row is a list of rows/, fn ->
      old_row([], @trip, %{stops: %{}})
    end

    assert_raise ArgumentError, ~r/:stops of a MyApp.Trip row holds rows as maps/, fn ->
      old_row([], @trip, %{stops: ["s1"]})
    end
  end
end
