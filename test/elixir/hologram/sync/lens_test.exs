defmodule Hologram.Sync.LensTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Sync.Lens

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Codec
  alias Hologram.Entity.Metadata
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Migration.Value
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Lens.StandIn
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module17
  alias Hologram.Test.Fixtures.Entity.Module21
  alias Hologram.Test.Fixtures.Entity.Module24
  alias Hologram.Test.Fixtures.Entity.Module30
  alias Hologram.Test.Fixtures.Entity.Module34
  alias Hologram.Test.Fixtures.Entity.Module39
  alias Hologram.Test.Fixtures.Entity.Module40
  alias Hologram.Test.Fixtures.Policy.Module20, as: PolicyTask
  alias Hologram.Test.Fixtures.Policy.Module21, as: PolicyTag
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module1, as: RelatedTrip
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module2, as: RelatedPlace
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module3, as: RelatedTag
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module4, as: RelatedRegion
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module5, as: RelatedItem
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module6, as: RelatedMember

  # Op maps as `use Hologram.Migration` records them. The lens reads only the ops, so the modules
  # they name need not exist.
  @trip MyApp.Trip
  @journey MyApp.Journey
  @stop MyApp.Stop
  @related_id "02y1zRviSAYGVwSyzxs4pv"
  @admin MyApp.Roles.Admin
  @staff MyApp.Roles.Staff

  # The model term at the tab's point. A chain that deletes no attribute or relationship, changes no
  # type, turns nothing optional and puts no enum's values in another order reads only server-only
  # attributes and the user entity type from it.
  @model %{Model.empty() | entity_types: %{}, roles: [], user_entity_type: nil}

  defp trip_entry(budget_opts) do
    %{
      attributes: [{:budget, :integer, budget_opts}],
      relationships: [],
      roles: [],
      uniques: []
    }
  end

  defp lens!(ops, model \\ @model) do
    {:ok, lens} = build(model, ops)

    lens
  end

  describe "build/2" do
    test "no ops give a lens that changes nothing" do
      lens = lens!([])

      assert lens == %Lens{}
      assert old_type(lens, @trip) == @trip
      assert old_attribute(lens, @trip, :destination) == :destination
      assert old_relationship(lens, @trip, :stops) == :stops
      assert old_enum_value(lens, @trip, :status, :draft) == :draft
      assert old_role(lens, @trip, :owner) == :owner
      assert old_global_role(lens, @admin) == @admin
    end

    test "a created entity type is new, and so is everything on it" do
      lens =
        lens!([
          %{op: :create_entity_type, entity_type: @stop},
          %{op: :add_attribute, entity_type: @stop, name: :city, type: :string, opts: []},
          %{op: :add_role, entity_type: @stop, name: :guide, opts: []}
        ])

      assert old_type(lens, @stop) == new_since()
      assert old_attribute(lens, @stop, :city) == new_since()
      assert old_relationship(lens, @stop, :trip) == new_since()
      assert old_enum_value(lens, @stop, :kind, :bus) == new_since()
      assert old_role(lens, @stop, :guide) == new_since()
      assert old_type(lens, @trip) == @trip
    end

    test "a renamed entity type keeps its old name and what was said of its members" do
      lens =
        lens!([
          %{op: :rename_attribute, entity_type: @trip, from: :destination, to: :place},
          %{op: :rename_entity_type, from: @trip, to: @journey}
        ])

      assert old_type(lens, @journey) == @trip
      assert old_attribute(lens, @journey, :place) == :destination
      assert old_attribute(lens, @journey, :notes) == :notes
    end

    test "a type renamed twice keeps its first name" do
      lens =
        lens!([
          %{op: :rename_entity_type, from: @trip, to: @journey},
          %{op: :rename_entity_type, from: @journey, to: @stop}
        ])

      assert old_type(lens, @stop) == @trip
    end

    test "a type created and then renamed stays new" do
      lens =
        lens!([
          %{op: :create_entity_type, entity_type: @stop},
          %{op: :rename_entity_type, from: @stop, to: @journey}
        ])

      assert old_type(lens, @journey) == new_since()
      assert old_attribute(lens, @journey, :city) == new_since()
    end

    test "an added attribute is new" do
      lens =
        lens!([%{op: :add_attribute, entity_type: @trip, name: :notes, type: :string, opts: []}])

      assert old_attribute(lens, @trip, :notes) == new_since()
      assert old_attribute(lens, @trip, :destination) == :destination
    end

    test "a renamed attribute keeps its old name" do
      lens = lens!([%{op: :rename_attribute, entity_type: @trip, from: :destination, to: :place}])

      assert old_attribute(lens, @trip, :place) == :destination
    end

    test "an attribute renamed twice keeps its first name" do
      lens =
        lens!([
          %{op: :rename_attribute, entity_type: @trip, from: :destination, to: :place},
          %{op: :rename_attribute, entity_type: @trip, from: :place, to: :where}
        ])

      assert old_attribute(lens, @trip, :where) == :destination
    end

    test "an attribute renamed and back is itself" do
      lens =
        lens!([
          %{op: :rename_attribute, entity_type: @trip, from: :destination, to: :place},
          %{op: :rename_attribute, entity_type: @trip, from: :place, to: :destination}
        ])

      assert old_attribute(lens, @trip, :destination) == :destination
    end

    test "a name given to a new attribute after a rename took it away is new" do
      lens =
        lens!([
          %{op: :rename_attribute, entity_type: @trip, from: :destination, to: :place},
          %{op: :add_attribute, entity_type: @trip, name: :destination, type: :string, opts: []}
        ])

      assert old_attribute(lens, @trip, :place) == :destination
      assert old_attribute(lens, @trip, :destination) == new_since()
    end

    test "an added attribute renamed later stays new" do
      lens =
        lens!([
          %{op: :add_attribute, entity_type: @trip, name: :notes, type: :string, opts: []},
          %{op: :rename_attribute, entity_type: @trip, from: :notes, to: :remarks}
        ])

      assert old_attribute(lens, @trip, :remarks) == new_since()
    end

    test "an added relationship is new, a renamed one keeps its old name" do
      lens =
        lens!([
          %{op: :add_relationship, entity_type: @trip, name: :stops, type: [@stop], opts: []},
          %{op: :rename_relationship, entity_type: @trip, from: :owner, to: :organizer}
        ])

      assert old_relationship(lens, @trip, :stops) == new_since()
      assert old_relationship(lens, @trip, :organizer) == :owner
      assert old_relationship(lens, @trip, :owner) == :owner
    end

    test "an added enum value is new, a renamed one keeps its old name" do
      lens =
        lens!([
          %{
            op: :add_enum_value,
            entity_type: @trip,
            attribute: :status,
            value: :cancelled,
            opts: []
          },
          %{
            op: :rename_enum_value,
            entity_type: @trip,
            attribute: :status,
            from: :done,
            to: :finished
          }
        ])

      assert old_enum_value(lens, @trip, :status, :cancelled) == new_since()
      assert old_enum_value(lens, @trip, :status, :finished) == :done
      assert old_enum_value(lens, @trip, :status, :draft) == :draft
    end

    test "an enum value named new that the walk never touched is itself" do
      lens =
        lens!([
          %{op: :add_enum_value, entity_type: @trip, attribute: :status, value: :closed, opts: []}
        ])

      assert old_enum_value(lens, @trip, :status, :new) == :new
      assert old_enum_value(lens, @trip, :status, :closed) == new_since()
    end

    test "an enum value renamed and back is itself" do
      lens =
        lens!([
          %{
            op: :rename_enum_value,
            entity_type: @trip,
            attribute: :status,
            from: :done,
            to: :finished
          },
          %{
            op: :rename_enum_value,
            entity_type: @trip,
            attribute: :status,
            from: :finished,
            to: :done
          }
        ])

      assert old_enum_value(lens, @trip, :status, :done) == :done
    end

    test "an enum attribute's values follow its rename" do
      lens =
        lens!([
          %{
            op: :add_enum_value,
            entity_type: @trip,
            attribute: :status,
            value: :cancelled,
            opts: []
          },
          %{op: :rename_attribute, entity_type: @trip, from: :status, to: :state},
          %{
            op: :rename_enum_value,
            entity_type: @trip,
            attribute: :state,
            from: :done,
            to: :finished
          }
        ])

      assert old_enum_value(lens, @trip, :state, :cancelled) == new_since()
      assert old_enum_value(lens, @trip, :state, :finished) == :done
      assert old_enum_value(lens, @trip, :status, :cancelled) == :cancelled
    end

    test "any value of an added enum attribute is new" do
      lens =
        lens!([
          %{
            op: :add_attribute,
            entity_type: @trip,
            name: :kind,
            type: :enum,
            opts: [values: [:a]]
          }
        ])

      assert old_enum_value(lens, @trip, :kind, :a) == new_since()
    end

    test "an added role of an entity type is new, a renamed one keeps its old name" do
      lens =
        lens!([
          %{op: :add_role, entity_type: @trip, name: :guide, opts: []},
          %{op: :rename_role, entity_type: @trip, from: :editor, to: :maintainer}
        ])

      assert old_role(lens, @trip, :guide) == new_since()
      assert old_role(lens, @trip, :maintainer) == :editor
      assert old_role(lens, @trip, :owner) == :owner
      assert old_role(lens, @stop, :maintainer) == :maintainer
    end

    test "an added global role is new, a renamed one keeps its old module" do
      auditor = MyApp.Roles.Auditor

      lens =
        lens!([
          %{op: :create_role, role: auditor, opts: []},
          %{op: :rename_role, from: @admin, to: @staff}
        ])

      assert old_global_role(lens, auditor) == new_since()
      assert old_global_role(lens, @staff) == @admin
      assert old_global_role(lens, @admin) == @admin
    end

    test "changes that keep every row's shape change nothing" do
      ops = [
        %{op: :add_unique, entity_type: @trip, fields: [:slug], opts: []},
        %{op: :delete_unique, entity_type: @trip, fields: [:code]},
        %{op: :update_role, entity_type: @trip, name: :editor, changes: [extends: [:viewer]]},
        %{op: :update_role, entity_type: @trip, name: :owner, changes: [granted_to: :creator]},
        %{op: :update_role, role: @admin, changes: [extends: [@staff]]},
        %{op: :update_relationship, entity_type: @trip, name: :owner, changes: [optional: false]},
        %{op: :update_relationship, entity_type: @trip, name: :owner, changes: [unique: true]},
        %{op: :update_relationship, entity_type: @trip, name: :stops, changes: [sort: :position]},
        %{op: :update_relationship, entity_type: @trip, name: :owner, changes: [optional: nil]},
        %{op: :update_attribute, entity_type: @trip, name: :notes, changes: [optional: nil]},
        %{
          op: :update_attribute,
          entity_type: @trip,
          name: :title,
          changes: [
            default: "Untitled",
            format: ~r/\A\w+\z/,
            in: ["a", "b"],
            length: 3,
            max: 9,
            max_length: 80,
            min: 1,
            min_length: 2,
            optional: false,
            unique: true
          ]
        }
      ]

      assert build(@model, ops) == {:ok, %Lens{}}
    end

    test "an attribute the tab had as server-only is new once turned off, whatever else the change says" do
      model = %{@model | entity_types: %{@trip => trip_entry(server_only: true)}}

      for flag <- [false, nil] do
        lens =
          lens!(
            [
              %{
                op: :update_attribute,
                entity_type: @trip,
                name: :budget,
                changes: [default: 0, server_only: flag]
              }
            ],
            model
          )

        assert old_attribute(lens, @trip, :budget) == new_since()
      end
    end

    test "an attribute the tab had as server-only is new once turned off under another name" do
      model = %{@model | entity_types: %{@trip => trip_entry(server_only: true)}}

      lens =
        lens!(
          [
            %{op: :rename_entity_type, from: @trip, to: @journey},
            %{op: :rename_attribute, entity_type: @journey, from: :budget, to: :cost},
            %{
              op: :update_attribute,
              entity_type: @journey,
              name: :cost,
              changes: [server_only: false]
            }
          ],
          model
        )

      assert old_attribute(lens, @journey, :cost) == new_since()
    end

    test "an attribute the tab could read turned server-only off changes nothing" do
      model = %{@model | entity_types: %{@trip => trip_entry([])}}

      ops = [
        %{op: :update_attribute, entity_type: @trip, name: :budget, changes: [server_only: false]}
      ]

      assert build(model, ops) == {:ok, %Lens{}}
    end

    test "a user entity type renamed and set again under its new name stays served" do
      model = %{@model | user_entity_type: @trip}

      lens =
        lens!(
          [
            %{op: :rename_entity_type, from: @trip, to: @journey},
            %{op: :set_user_entity_type, entity_type: @journey}
          ],
          model
        )

      assert old_type(lens, @journey) == @trip
    end

    test "a user entity type renamed twice and set again under its last name stays served" do
      lens =
        lens!(
          [
            %{op: :rename_entity_type, from: @trip, to: @journey},
            %{op: :rename_entity_type, from: @journey, to: @stop},
            %{op: :set_user_entity_type, entity_type: @stop}
          ],
          %{@model | user_entity_type: @trip}
        )

      assert old_type(lens, @stop) == @trip
    end

    test "a user entity type the walk changes nothing of gives the lens that changes nothing" do
      assert build(%{@model | user_entity_type: @trip}, []) == {:ok, %Lens{}}
    end

    test "a user entity type that changes, arrives or leaves makes the chain unservable" do
      assert build(%{@model | user_entity_type: @trip}, [
               %{op: :set_user_entity_type, entity_type: @stop}
             ]) == :unservable

      assert build(@model, [%{op: :set_user_entity_type, entity_type: @trip}]) == :unservable

      assert build(%{@model | user_entity_type: @trip}, [
               %{op: :set_user_entity_type, entity_type: nil}
             ]) == :unservable
    end

    test "an op nothing can give back makes the chain unservable" do
      unservable = [
        %{op: :delete_entity_type, entity_type: @stop},
        %{op: :delete_role, entity_type: @trip, name: :editor},
        %{op: :delete_role, role: @admin},
        %{op: :delete_role_grants, line: 3},
        %{op: :resolve!, kind: :rename, payload: %{}, line: 3},
        %{op: :some_future_op}
      ]

      for op <- unservable do
        assert build(@model, [op]) == :unservable, inspect(op)
      end
    end

    test "a change nothing can give back makes the chain unservable" do
      changes = [
        {:update_attribute, :title, [type: :boolean]},
        {:update_attribute, :title, [type: :enum, values: [:a, :b]]},
        {:update_attribute, :title, [optional: true, type: :boolean]},
        {:update_attribute, :title, [server_only: true]},
        {:update_attribute, :title, [optional: true, server_only: true]},
        {:update_attribute, :title, [some_future_option: 1]},
        {:update_attribute, :title, [optional: true, some_future_option: 1]},
        {:update_relationship, :owner, [type: @trip]},
        {:update_relationship, :owner, [some_future_option: 1]}
      ]

      model = trip_model([{:title, :string, []}], [{:owner, @stop, []}])

      for {op, name, changes} <- changes do
        assert build(model, [trip_op(op, changes: changes, name: name)]) == :unservable,
               inspect({op, changes})
      end

      values = %{op: :update_attribute, entity_type: @trip, name: :x, changes: [values: [:a, :b]]}
      assert build(@model, [values]) == :unservable

      assert build(@model, [
               %{op: :update_role, entity_type: @trip, name: :x, changes: [other: 1]}
             ]) ==
               :unservable

      assert build(@model, [%{op: :update_role, role: @admin, changes: [other: 1]}]) ==
               :unservable
    end

    test "a relationship added with a create backfill is new, whatever the file does with the values" do
      create = %Value{term: {:create, [street: {:name, [:street]}]}}
      model = trip_model([{:street, :string, []}])
      new = %{stop: new_since()}

      for opts <- [[backfill: create], [backfill: create, optional: true]] do
        op = trip_op(:add_relationship, name: :stop, opts: opts, type: @stop)

        assert {:ok, %Lens{types: %{@trip => kept}}} = build(model, [op])
        assert %{attributes: attributes, relationships: ^new} = kept
        assert attributes == %{}

        assert {:ok, %Lens{types: %{@trip => deleted}}} =
                 build(model, [op, delete(:street, "none")])

        assert %{given: given, relationships: ^new} = deleted
        assert Map.keys(given) == [:street]
      end
    end

    test "a deleted attribute a create backfill moved is read through the relationship" do
      op =
        trip_op(:add_relationship,
          name: :stop,
          opts: [backfill: %Value{term: {:create, [street: {:name, [:street]}]}}],
          type: @stop
        )

      street = %{op: :add_attribute, entity_type: @stop, name: :street, type: :string, opts: []}

      model =
        [{:street, :string, []}]
        |> trip_model()
        |> Model.fold_op(street)

      read = expression({:name, [:stop, :street]})

      lens = lens!([op, delete(:street, read)], model)

      assert related_paths_of(lens, @trip, :street) == [{[:stop], @stop, [:street]}]
    end

    test "a create backfill filling a relationship added since, or of a type created since, changes nothing" do
      create = %Value{term: {:create, [street: {:name, [:street]}]}}

      add = trip_op(:add_relationship, name: :stop, opts: [optional: true], type: @stop)
      fill = update_relationship(:stop, backfill: create, optional: false)
      model = trip_model([{:street, :string, []}])

      assert {:ok, %Lens{}} = added = build(model, [add])
      assert build(model, [add, fill]) == added

      since = [
        %{op: :create_entity_type, entity_type: @journey},
        %{add | entity_type: @journey}
      ]

      filled = [%{fill | entity_type: @journey}]

      assert {:ok, %Lens{}} = created = build(model, since)
      assert build(model, since ++ filled) == created
    end

    test "a create backfill filling a relationship turned optional before changes nothing" do
      create = %Value{term: {:create, [street: {:name, [:street]}]}}
      owner = %Value{term: {:name, [:owner_id]}}

      optional = update_relationship(:stop, old_clients_get: owner, optional: true)
      fill = update_relationship(:stop, backfill: create, optional: false)

      model =
        trip_model([{:street, :string, []}], [{:owner, @stop, []}, {:stop, @stop, []}])

      assert {:ok, %Lens{}} = served = build(model, [optional])
      assert build(model, [optional, fill]) == served
    end

    test "a create backfill filling a relationship the tab has changes nothing" do
      create = %Value{term: {:create, [street: {:name, [:street]}]}}

      op =
        trip_op(:update_relationship, changes: [backfill: create, optional: false], name: :stop)

      model = trip_model([{:street, :string, []}], [{:stop, @stop, optional: true}])

      assert build(model, [op]) == {:ok, %Lens{}}
    end

    test "a relationship added with another backfill is new" do
      for backfill <- ["0198c0c8-0000-7000-8000-000000000000", %Value{term: {:name, [:owner]}}] do
        lens =
          lens!([
            %{
              op: :add_relationship,
              entity_type: @trip,
              name: :stop,
              type: @stop,
              opts: [backfill: backfill]
            }
          ])

        assert old_relationship(lens, @trip, :stop) == new_since()
      end
    end

    # The tab's trips had a city read from their stop since, and a rank counting their stops.
    defp related_reads_model do
      @model
      |> Map.put(
        :entity_types,
        trip_model([{:rank, :integer, []}, {:title, :string, []}]).entity_types
      )
      |> put_in([:entity_types, @trip, :relationships], [
        {:stop, @stop, []},
        {:stops, [@stop], []}
      ])
      |> put_in([:entity_types, @stop, :attributes], [{:city, :string, []}, {:rank, :integer, []}])
    end

    defp related_paths_of(lens, entity_type, name) do
      lens
      |> given_stand_ins(entity_type)
      |> Map.fetch!(name)
      |> StandIn.paths()
    end

    test "a value read from related rows is given to the tab" do
      model = related_reads_model()
      title = delete(:title, expression({:name, [:stop, :city]}))
      count = delete(:rank, expression({:count, {:relationship, [:stops]}}))

      retype =
        update(:rank, old_clients_get: expression({:name, [:stop, :rank]}), type: :string)

      lens = lens!([title, count], model)

      assert related_paths_of(lens, @trip, :title) == [{[:stop], @stop, [:city]}]
      assert related_paths_of(lens, @trip, :rank) == [{[:stops], @stop, []}]

      assert [retype]
             |> lens!(model)
             |> related_paths_of(@trip, :rank) == [{[:stop], @stop, [:rank]}]

      delete_trip = %{op: :delete_entity_type, entity_type: @trip, opts: [old_clients_get: []]}

      for op <- [title, count, retype] do
        assert lens!([op, delete_trip], model).deleted_types == [@trip]
      end
    end

    test "a value read from related rows follows the ops on their type" do
      model = related_reads_model()
      title = delete(:title, expression({:name, [:stop, :city]}))
      city = %{entity_type: @stop, line: 4}
      rename = Map.merge(city, %{op: :rename_attribute, from: :city, to: :town})
      halt = MyApp.Halt

      delete = fn opts ->
        Map.merge(city, %{op: :delete_attribute, name: :city, opts: opts})
      end

      renamed =
        lens!(
          [
            title,
            rename,
            %{op: :rename_entity_type, from: @stop, to: halt},
            trip_op(:rename_relationship, from: :stop, to: :halt),
            %{op: :rename_entity_type, from: @trip, to: @journey}
          ],
          model
        )

      assert related_paths_of(renamed, @journey, :title) == [{[:halt], halt, [:town]}]

      replaced = lens!([title, delete.(old_clients_get: "gone")], model)

      assert related_paths_of(replaced, @trip, :title) == [{[:stop], @stop, []}]
      assert build(model, [title, delete.([])]) == :unservable
    end

    test "an unservable op anywhere in the chain makes it unservable" do
      ops = [
        %{op: :add_attribute, entity_type: @trip, name: :notes, type: :string, opts: []},
        %{op: :delete_role, entity_type: @trip, name: :editor},
        %{op: :rename_entity_type, from: @trip, to: @journey}
      ]

      assert build(@model, ops) == :unservable
    end
  end

  # The model term at the tab's point, with the given members on the trip.
  defp trip_model(attributes, relationships \\ []) do
    entry = %{attributes: attributes, relationships: relationships, roles: [], uniques: []}

    %{
      @model
      | entity_types: %{@trip => entry, @stop => %{entry | attributes: [], relationships: []}}
    }
  end

  defp trip_op(kind, fields), do: Enum.into(fields, %{op: kind, entity_type: @trip, line: 3})

  defp add(name, type, opts \\ []),
    do: trip_op(:add_attribute, name: name, type: type, opts: opts)

  defp delete(name), do: trip_op(:delete_attribute, name: name)

  defp delete(name, value),
    do: trip_op(:delete_attribute, name: name, opts: [old_clients_get: value])

  defp delete_relationship(name), do: trip_op(:delete_relationship, name: name)

  defp delete_relationship(name, value),
    do: trip_op(:delete_relationship, name: name, opts: [old_clients_get: value])

  defp update(name, changes), do: trip_op(:update_attribute, changes: changes, name: name)

  defp update_relationship(name, changes),
    do: trip_op(:update_relationship, changes: changes, name: name)

  defp rename(from, to), do: trip_op(:rename_attribute, from: from, to: to)

  defp rename_stop(to), do: trip_op(:rename_relationship, from: :stop, to: to)

  defp expression(term), do: %Value{term: term}

  defp name(name), do: expression({:name, [name]})

  # `title` as "area - name".
  defp joined_title do
    expression({:concat, [{:name, [:area]}, {:value, " - "}, {:name, [:name]}]})
  end

  # The part of `title` at the given position.
  defp title_part(position) do
    expression({:at, {:split, {:name, [:title]}, {:value, " - "}}, {:value, position}})
  end

  # What the tab gets for the trip's member of the given old name, computed from the given row.
  defp given_value(lens, old_name, row) do
    StandIn.value(lens.types[@trip].given[old_name].stand_in, row)
  end

  describe "build/2 - deletes" do
    test "gives a deleted attribute what its op says, as the tab's model defines it" do
      model = trip_model([{:rank, :integer, [min: 0]}, {:title, :string, []}])
      lens = lens!([delete(:rank, 5)], model)

      assert lens.types[@trip].given == %{
               rank: %{
                 kind: :attribute,
                 opts: [min: 0],
                 required?: true,
                 stand_in: {:constant, 5},
                 type: :integer
               }
             }

      assert old_attribute(lens, @trip, :title) == :title
    end

    test "a delete that doesn't say what old clients get makes the chain unservable" do
      model = trip_model([{:title, :string, []}], [{:owner, @stop, []}, {:stops, [@stop], []}])

      for op <- [delete(:title), delete_relationship(:owner), delete_relationship(:stops)] do
        assert build(model, [op]) == :unservable, inspect(op)
      end
    end

    test "gives nil for an optional member" do
      model =
        trip_model([{:notes, :string, [optional: true]}], [{:owner, @stop, [optional: true]}])

      lens = lens!([delete(:notes, nil), delete_relationship(:owner, nil)], model)

      assert %{notes: notes, owner: owner} = lens.types[@trip].given
      assert %{kind: :attribute, required?: false, stand_in: {:constant, nil}} = notes
      assert %{kind: :relationship, required?: false, stand_in: {:constant, nil}} = owner
    end

    test "gives an attribute split in two the parts put together" do
      ops = [
        add(:area, :string, backfill: title_part(0)),
        add(:name, :string, backfill: title_part(1)),
        delete(:title, joined_title())
      ]

      lens = lens!(ops, trip_model([{:title, :string, []}]))

      assert given_value(lens, :title, %{area: "Garage", name: "Paint"}) ==
               {:ok, "Garage - Paint"}

      assert old_attribute(lens, @trip, :area) == new_since()
      assert old_attribute(lens, @trip, :name) == new_since()
    end

    test "gives two attributes merged into one its parts" do
      ops = [
        add(:title, :string, backfill: joined_title()),
        delete(:area, title_part(0)),
        delete(:name, title_part(1))
      ]

      lens = lens!(ops, trip_model([{:area, :string, []}, {:name, :string, []}]))
      row = %{title: "Garage - Paint"}

      assert given_value(lens, :area, row) == {:ok, "Garage"}
      assert given_value(lens, :name, row) == {:ok, "Paint"}
    end

    test "follows what a given member is computed from through later files" do
      ops = [
        add(:area, :string, backfill: title_part(0)),
        add(:name, :string, backfill: title_part(1)),
        delete(:title, joined_title()),
        rename(:name, :label),
        add(:zone, :string, backfill: name(:area)),
        delete(:area, name(:zone)),
        %{op: :rename_entity_type, from: @trip, to: @journey},
        %{rename(:zone, :region) | entity_type: @journey}
      ]

      lens = lens!(ops, trip_model([{:title, :string, []}]))

      assert %{given: %{title: title} = given, old: @trip} = lens.types[@journey]
      assert map_size(given) == 1

      assert StandIn.value(title.stand_in, %{label: "Paint", region: "Garage"}) ==
               {:ok, "Garage - Paint"}
    end

    test "a later delete taking what a given member is computed from makes the chain unservable" do
      ops = [
        add(:name, :string, backfill: name(:title)),
        delete(:title, name(:name)),
        delete(:name)
      ]

      assert build(trip_model([{:title, :string, []}]), ops) == :unservable
    end

    test "a given member computed from an attribute turned server-only makes the chain unservable" do
      hide = trip_op(:update_attribute, name: :name, changes: [server_only: true])
      ops = [add(:name, :string, backfill: name(:title)), delete(:title, name(:name)), hide]

      assert build(trip_model([{:title, :string, []}]), ops) == :unservable
    end

    test "gives a deleted to-one the reference its op says" do
      ops = [
        trip_op(:add_relationship, name: :lead, type: @stop, opts: [backfill: name(:owner_id)]),
        delete_relationship(:owner, name(:lead_id)),
        trip_op(:rename_relationship, from: :lead, to: :guide)
      ]

      lens = lens!(ops, trip_model([], [{:owner, @stop, []}]))

      assert %{owner: owner} = lens.types[@trip].given
      assert %{kind: :relationship, required?: true, type: @stop} = owner
      assert StandIn.value(owner.stand_in, %{guide_id: @related_id}) == {:ok, @related_id}
      assert StandIn.fields(owner.stand_in) == [:guide_id]
      assert old_relationship(lens, @trip, :guide) == new_since()
    end

    test "gives a deleted to-many as an empty set" do
      lens = lens!([delete_relationship(:stops, [])], trip_model([], [{:stops, [@stop], []}]))

      assert lens.types[@trip].given == %{
               stops: %{
                 kind: :relationship,
                 opts: [],
                 required?: false,
                 stand_in: {:constant, []},
                 type: [@stop]
               }
             }
    end

    test "gives a member renamed before its delete under the tab's name" do
      ops = [rename(:title, :name), delete(:name, "none")]
      lens = lens!(ops, trip_model([{:title, :string, []}]))

      assert Map.keys(lens.types[@trip].given) == [:title]
    end

    test "gives a deleted enum attribute in the tab's values" do
      status = {:status, :enum, values: [:open, :closed]}

      rename_value =
        trip_op(:rename_enum_value, attribute: :status, from: :closed, to: :done)

      add_value = trip_op(:add_enum_value, attribute: :status, value: :stuck, opts: [])

      copy =
        add(:state, :enum, backfill: name(:status), values: [:open, :done, :stuck])

      ops = [rename_value, add_value, copy, delete(:status, name(:state))]
      lens = lens!(ops, trip_model([status]))

      assert lens.types[@trip].given.status.opts == [values: [:open, :closed]]
      assert given_value(lens, :status, %{state: :open}) == {:ok, :open}
      assert given_value(lens, :status, %{state: :done}) == {:ok, :closed}
      assert given_value(lens, :status, %{state: :stuck}) == :none
    end

    test "a constant the tab has no value for makes the chain unservable" do
      model = trip_model([{:status, :enum, values: [:open, :closed]}])
      add_value = trip_op(:add_enum_value, attribute: :status, value: :stuck, opts: [])

      assert build(model, [add_value, delete(:status, :stuck)]) == :unservable
      assert {:ok, _lens} = build(model, [add_value, delete(:status, :open)])

      copied = fn value ->
        [
          add(:state, :enum, backfill: name(:status), values: [:open, :closed]),
          delete(:status, name(:state)),
          %{add_value | attribute: :state},
          delete(:state, value)
        ]
      end

      assert build(model, copied.(:stuck)) == :unservable
      assert {:ok, _lens} = build(model, copied.(:open))
    end

    test "a required member given nil for every row makes the chain unservable" do
      add_notes = add(:notes, :string, backfill: name(:title), optional: true)
      ops = [add_notes, delete(:title, name(:notes)), delete(:notes, nil)]

      split = [
        add(:name, :string, backfill: name(:title)),
        delete(
          :title,
          expression({:at, {:split, {:name, [:name]}, {:value, " - "}}, {:value, 1}})
        ),
        delete(:name, "none")
      ]

      required = trip_model([{:title, :string, []}])
      optional = trip_model([{:title, :string, [optional: true]}])

      for chain <- [ops, split] do
        assert build(required, chain) == :unservable
        assert {:ok, _lens} = build(optional, chain)
      end
    end

    test "a required member read from related rows that are all given nil makes it unservable" do
      attributes = [{:name, :string, []}, {:title, :string, []}]

      model =
        put_in(
          trip_model(attributes, [{:stop, @stop, []}]).entity_types[@stop].attributes,
          [{:city, :string, [optional: true]}]
        )

      city = {:name, [:stop, :city]}
      delete_city = %{delete(:city, nil) | entity_type: @stop}

      assert build(model, [delete(:title, expression(city)), delete_city]) == :unservable

      fallback = expression({:coalesce, [city, {:name, [:name]}]})
      assert {:ok, _lens} = build(model, [delete(:title, fallback), delete_city])
    end

    test "a member read through a to-one that never has a value for it makes the chain unservable" do
      add_status = %{add(:status, :enum, optional: true, values: [:open]) | entity_type: @stop}

      add_fresh =
        trip_op(:add_enum_value, attribute: :status, value: :fresh, opts: [], entity_type: @stop)

      delete_status = %{delete(:status, :fresh) | entity_type: @stop}

      ops = [
        add_status,
        delete(:title, expression({:name, [:stop, :status]})),
        add_fresh,
        delete_status
      ]

      build_with = fn title_opts, stop_opts ->
        build(
          trip_model([{:title, :enum, [values: [:open]] ++ title_opts}], [
            {:stop, @stop, stop_opts}
          ]),
          ops
        )
      end

      optional = [optional: true]

      assert build_with.([], []) == :unservable
      assert build_with.([], optional) == :unservable
      assert build_with.(optional, []) == :unservable

      # The trips with no stop are given nil.
      assert {:ok, _lens} = build_with.(optional, optional)
    end

    test "a deleted enum value added since to what a given member is computed from isn't new" do
      ops = [
        add(:state, :enum, backfill: name(:status), values: [:open, :closed]),
        delete(:status, name(:state)),
        trip_op(:add_enum_value, attribute: :state, value: :stuck, opts: []),
        trip_op(:delete_enum_value, attribute: :state, value: :stuck)
      ]

      lens = lens!(ops, trip_model([{:status, :enum, values: [:open, :closed]}]))

      refute changed_enum_value?(lens, :stuck)
      refute StandIn.may_give_none?(lens.types[@trip].given.status.stand_in)
    end

    # The values of `stage` keep their names for the tab beside the ones given from them.
    test "keeps the renamed values of an enum a given member is computed from" do
      stage = {:stage, :enum, values: [:open, :closed]}
      status = {:status, :enum, values: [:open, :closed]}

      rename_value = trip_op(:rename_enum_value, attribute: :stage, from: :closed, to: :done)

      lens = lens!([delete(:status, name(:stage)), rename_value], trip_model([stage, status]))

      assert given_value(lens, :status, %{stage: :done}) == {:ok, :closed}
      assert old_enum_value(lens, @trip, :stage, :done) == :closed
      assert changed_enum_value?(lens, :done)
      assert changed_enum_value?(lens, :closed)
    end

    test "a member the tab never had is served whatever its delete says" do
      add_stops = trip_op(:add_relationship, name: :stops, type: [@stop], opts: [])
      add_owner = trip_op(:add_relationship, name: :owner, type: @stop, opts: [optional: true])

      deletes = [
        [add(:notes, :string), delete(:notes)],
        [add(:notes, :string), delete(:notes, "none")],
        [add(:notes, :string), rename(:notes, :remarks), delete(:remarks)],
        [add_stops, delete_relationship(:stops)],
        [add_owner, delete_relationship(:owner, nil)]
      ]

      for ops <- deletes do
        lens = lens!(ops, trip_model([{:title, :string, []}]))

        assert %{attributes: attributes, given: given, relationships: relationships} =
                 lens.types[@trip]

        assert {attributes, given, relationships} == {%{}, %{}, %{}}
      end
    end

    test "a member of an entity type the tab never had is served" do
      create = %{op: :create_entity_type, entity_type: @journey}

      ops = [
        create,
        %{add(:notes, :string) | entity_type: @journey},
        %{delete(:notes, "none") | entity_type: @journey}
      ]

      lens = lens!(ops, trip_model([]))

      assert old_type(lens, @journey) == new_since()
      assert lens.types[@journey].given == %{}
    end

    test "a member that was server-only for the tab is served whatever its delete says" do
      model = trip_model([{:secret, :string, [server_only: true]}])
      show = trip_op(:update_attribute, name: :secret, changes: [server_only: false])

      for ops <- [
            [delete(:secret)],
            [rename(:secret, :code), delete(:code)],
            [show, delete(:secret)]
          ] do
        assert lens!(ops, model).types[@trip].given == %{}
      end
    end

    test "gives a member of an entity type renamed before its delete" do
      ops = [
        %{op: :rename_entity_type, from: @trip, to: @journey},
        %{delete(:title, "none") | entity_type: @journey}
      ]

      lens = lens!(ops, trip_model([{:title, :string, []}]))

      assert %{given: %{title: %{stand_in: {:constant, "none"}}}, old: @trip} =
               lens.types[@journey]
    end

    test "a relationship added under a deleted one's name is new" do
      add_stops = trip_op(:add_relationship, name: :stops, type: [@journey], opts: [])
      ops = [delete_relationship(:stops, []), add_stops]
      tab_model = trip_model([], [{:stops, [@stop], []}])
      lens = lens!(ops, put_in(tab_model.entity_types[@journey], tab_model.entity_types[@stop]))

      assert old_relationship(lens, @trip, :stops) == new_since()
      assert %{stops: %{stand_in: {:constant, []}, type: [@stop]}} = lens.types[@trip].given
    end

    test "a name used again after its delete is new, with the deleted one given under it" do
      ops = [
        add(:name, :string, backfill: name(:title)),
        delete(:title, name(:name)),
        add(:title, :integer, optional: true)
      ]

      lens = lens!(ops, trip_model([{:title, :string, []}]))

      assert old_attribute(lens, @trip, :title) == new_since()
      assert given_value(lens, :title, %{name: "Paint", title: 7}) == {:ok, "Paint"}
    end

    test "a member renamed to a deleted one's name keeps its old name" do
      ops = [delete(:title, "none"), rename(:label, :title)]
      lens = lens!(ops, trip_model([{:label, :string, []}, {:title, :string, []}]))

      assert old_attribute(lens, @trip, :title) == :label
      assert given_value(lens, :title, %{title: "Paint"}) == {:ok, "none"}
    end

    test "leaves nothing of a deleted enum attribute to another one of its name" do
      status = {:status, :enum, values: [:open, :closed]}
      label = {:label, :enum, values: [:open, :closed]}

      ops = [
        trip_op(:rename_enum_value, attribute: :status, from: :closed, to: :done),
        trip_op(:reorder_enum_values, attribute: :status, values: [:done, :open]),
        delete(:status, :open),
        rename(:label, :status)
      ]

      lens = lens!(ops, trip_model([label, status]))

      refute reordered?(lens, @trip, :status)
      assert old_enum_value(lens, @trip, :status, :done) == :done
    end

    test "a deleted enum value leaves the names of the others" do
      ops = [
        trip_op(:rename_enum_value, attribute: :status, from: :closed, to: :done),
        trip_op(:delete_enum_value, attribute: :status, value: :open)
      ]

      lens = lens!(ops)

      assert old_enum_value(lens, @trip, :status, :done) == :closed
      assert lens!([List.last(ops)]) == %Lens{}
    end

    test "a deleted enum value added since is no longer new" do
      ops = [
        %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :staff, opts: []},
        %{op: :delete_enum_value, entity_type: Module39, attribute: :kind, value: :staff}
      ]

      lens = lens!(ops)

      assert new_enum_values(lens, Module39) == %{}
      refute withholds?(lens, Module39)
    end

    test "a deleted role is served only when the tab never had it" do
      added = [
        %{op: :add_role, entity_type: @trip, name: :guide, opts: []},
        %{op: :create_role, role: @admin, opts: []}
      ]

      deletes = [
        %{op: :delete_role, entity_type: @trip, name: :guide},
        %{op: :delete_role, role: @admin}
      ]

      lens = lens!(added ++ deletes)

      assert lens.global_roles == %{}
      assert lens.types[@trip].roles == %{}
      for op <- deletes, do: assert(build(@model, [op]) == :unservable)
    end
  end

  describe "build/2 - deleted entity types" do
    @delete_stop %{op: :delete_entity_type, entity_type: @stop, line: 3}
    @delete_stop_served Map.put(@delete_stop, :opts, old_clients_get: [])

    test "a deleted type the tab has is served when its op says what old clients get" do
      assert build(@model, [@delete_stop]) == :unservable
      assert build(@model, [@delete_stop_served]) == {:ok, %Lens{deleted_types: [@stop]}}
    end

    test "a deleted type the tab never had is served whatever its op says" do
      create = %{op: :create_entity_type, entity_type: @stop}

      reorder = %{
        op: :reorder_enum_values,
        entity_type: @stop,
        attribute: :kind,
        values: [:bus, :train]
      }

      for delete <- [@delete_stop, @delete_stop_served] do
        assert build(@model, [create, reorder, delete]) == {:ok, %Lens{}}
      end
    end

    test "a type deleted under a later name is kept under the tab's" do
      ops = [
        %{op: :rename_entity_type, from: @trip, to: @journey},
        %{op: :rename_attribute, entity_type: @journey, from: :title, to: :name},
        %{@delete_stop_served | entity_type: @journey},
        @delete_stop_served
      ]

      assert build(@model, ops) == {:ok, %Lens{deleted_types: [@stop, @trip]}}
    end

    test "what the tab is given for a deleted type's members goes with the type" do
      ops = [delete(:rank, 5), %{@delete_stop_served | entity_type: @trip}]

      assert build(trip_model([{:rank, :integer, []}]), ops) ==
               {:ok, %Lens{deleted_types: [@trip]}}
    end

    test "a type created under a deleted one's name is new, and can be deleted again" do
      create = %{op: :create_entity_type, entity_type: @stop}
      lens = lens!([@delete_stop_served, create])

      assert lens.deleted_types == [@stop]
      assert old_type(lens, @stop) == new_since()

      assert build(@model, [@delete_stop_served, create, @delete_stop]) ==
               {:ok, %Lens{deleted_types: [@stop]}}
    end

    test "a type renamed to a deleted one's name keeps its own old name" do
      lens = lens!([@delete_stop_served, %{op: :rename_entity_type, from: @trip, to: @stop}])

      assert lens.deleted_types == [@stop]
      assert old_type(lens, @stop) == @trip
    end

    test "a deleted user entity type makes the chain unservable" do
      assert build(%{@model | user_entity_type: @stop}, [@delete_stop_served]) == :unservable
    end
  end

  describe "build/2 - type changes and members turned optional" do
    test "casts a retyped attribute back, as the tab's model defines it" do
      lens = lens!([update(:rank, type: :string)], trip_model([{:rank, :integer, [min: 0]}]))

      assert lens.types[@trip].given == %{
               rank: %{
                 kind: :attribute,
                 opts: [min: 0],
                 required?: true,
                 stand_in: {:cast, :string, :integer, {:field, :rank}},
                 type: :integer
               }
             }

      assert old_attribute(lens, @trip, :rank) == new_since()
      assert given_value(lens, :rank, %{rank: "5"}) == {:ok, 5}
      assert given_value(lens, :rank, %{rank: "five"}) == :none
    end

    test "casts every value of a pair back that loses none" do
      lens = lens!([update(:rank, type: :integer)], trip_model([{:rank, :string, []}]))

      assert given_value(lens, :rank, %{rank: 5}) == {:ok, "5"}
      refute StandIn.may_give_none?(lens.types[@trip].given.rank.stand_in)
    end

    test "gives a retyped attribute what its op says, with a cast back or without one" do
      model = trip_model([{:flag, :boolean, []}, {:rank, :integer, []}])

      ops = [
        update(:flag, old_clients_get: true, type: :string),
        update(:rank, old_clients_get: 0, type: :string)
      ]

      lens = lens!(ops, model)

      assert given_value(lens, :flag, %{}) == {:ok, true}
      assert given_value(lens, :rank, %{rank: "5"}) == {:ok, 0}
    end

    test "gives a retyped enum its op's value under the tab's name, and forgets its values" do
      model = trip_model([{:status, :enum, values: [:closed, :open]}])

      ops = [
        trip_op(:rename_enum_value, attribute: :status, from: :closed, to: :done),
        trip_op(:reorder_enum_values, attribute: :status, values: [:open, :done]),
        update(:status, old_clients_get: :done, type: :string)
      ]

      lens = lens!(ops, model)

      assert given_value(lens, :status, %{}) == {:ok, :closed}
      assert lens.types[@trip].enums == %{}
      refute reordered?(lens, @trip, :status)
      assert changed_enum_value?(lens, :closed)
    end

    test "follows a retyped attribute through renames" do
      ops = [
        rename(:rank, :level),
        update(:level, type: :string),
        rename(:level, :grade),
        %{op: :rename_entity_type, from: @trip, to: @journey}
      ]

      lens = lens!(ops, trip_model([{:rank, :integer, []}]))

      assert %{given: %{rank: rank}, old: @trip} = lens.types[@journey]
      assert rank.stand_in == {:cast, :string, :integer, {:field, :grade}}
      assert old_attribute(lens, @journey, :grade) == new_since()
    end

    test "gives a retyped attribute deleted later what the delete says, cast back" do
      ops = [update(:rank, type: :string), delete(:rank, "7")]
      model = trip_model([{:rank, :integer, []}])

      assert given_value(lens!(ops, model), :rank, %{}) == {:ok, 7}
      assert build(model, [update(:rank, type: :string), delete(:rank)]) == :unservable

      # No row has a value the tab could take.
      assert build(model, [update(:rank, type: :string), delete(:rank, "none")]) == :unservable
    end

    test "leaves out the rows holding nil in a member turned optional, which stays the tab's" do
      model =
        trip_model(
          [{:notes, :string, [optional: true]}, {:title, :string, []}],
          [{:owner, @stop, []}]
        )

      ops = [
        update(:title, optional: true),
        update_relationship(:owner, optional: true),
        rename(:title, :label)
      ]

      lens = lens!(ops, model)

      assert %{given: given, required: [:label, :owner_id]} = lens.types[@trip]
      assert given == %{}
      assert old_attribute(lens, @trip, :label) == :title
      assert old_relationship(lens, @trip, :owner) == :owner
    end

    test "leaves out no row once the member is required again, deleted or wasn't required" do
      model = trip_model([{:notes, :string, [optional: true]}, {:title, :string, []}])

      turned_back = [update(:title, optional: true), update(:title, optional: false)]
      deleted = [update(:title, optional: true), delete(:title, "none")]
      filled = [update(:notes, backfill: "none", optional: false), update(:notes, optional: true)]

      assert build(model, turned_back) == {:ok, %Lens{}}
      assert build(model, filled) == {:ok, %Lens{}}
      assert lens!(deleted, model).types[@trip].required == []
    end

    test "a to-many turned optional changes nothing, and one of another type is unservable" do
      model = trip_model([], [{:stops, [@stop], []}])

      assert build(model, [update_relationship(:stops, optional: true)]) == {:ok, %Lens{}}
      assert build(model, [update_relationship(:stops, type: [@trip])]) == :unservable
    end

    test "gives a to-one turned into a to-many its only link, as the tab's model defines it" do
      model = trip_model([], [{:stop, @stop, [optional: true]}])
      ops = [update_relationship(:stop, type: [@stop]), rename_stop(:stops)]
      lens = lens!(ops, model)

      assert %{given: %{stop: given}, relationships: relationships} = lens.types[@trip]
      assert relationships == %{stops: new_since()}
      assert %{kind: :relationship, opts: [optional: true], required?: false, type: @stop} = given

      assert related_paths(lens) == %{@trip => [{[:stops], @stop, []}]}

      assert given_value(lens, :stop, %{stops: []}) == {:ok, nil}
      assert given_value(lens, :stop, %{stops: [%{id: @related_id}]}) == {:ok, @related_id}

      assert given_value(lens, :stop, %{
               stops: [%{id: @related_id}, %{id: "02y1zRviSAYGVwSyzxs4pw"}]
             }) ==
               :none
    end

    test "gives a to-one turned into a to-many its op's value for several links only" do
      model = trip_model([], [{:last, @stop, []}, {:stop, @stop, []}])
      op = update_relationship(:stop, old_clients_get: name(:last_id), type: [@stop])
      lens = lens!([op], model)

      several = [%{id: @related_id}, %{id: "02y1zRviSAYGVwSyzxs4px"}]

      assert given_value(lens, :stop, %{last_id: "02y1zRviSAYGVwSyzxs4pw", stop: []}) ==
               {:ok, nil}

      assert given_value(lens, :stop, %{
               last_id: "02y1zRviSAYGVwSyzxs4pw",
               stop: [%{id: @related_id}]
             }) ==
               {:ok, @related_id}

      assert given_value(lens, :stop, %{last_id: "02y1zRviSAYGVwSyzxs4pw", stop: several}) ==
               {:ok, "02y1zRviSAYGVwSyzxs4pw"}
    end

    test "gives nil for a to-one turned into a to-many deleted since as empty, when it may be nil" do
      widen = update_relationship(:stop, type: [@stop])
      ops = [widen, delete_relationship(:stop, [])]

      optional = lens!(ops, trip_model([], [{:stop, @stop, [optional: true]}]))

      assert optional.types[@trip].given.stop.stand_in == {:constant, nil}
      assert related_paths(optional) == %{}
      refute withholds?(optional, @trip)

      model = trip_model([], [{:stop, @stop, []}])

      assert build(model, [widen, delete_relationship(:stop)]) == :unservable
      assert build(model, ops) == :unservable
    end

    test "a member given since turned server-only makes the chain unservable" do
      model = trip_model([{:rank, :integer, []}, {:title, :string, []}])

      for op <- [
            update(:rank, type: :string),
            update(:title, old_clients_get: "none", optional: true)
          ] do
        assert {:ok, _lens} = build(model, [op])
        assert build(model, [op, update(op.name, server_only: true)]) == :unservable
      end
    end

    test "casts an attribute retyped twice back at once, and not at all when it's back as it was" do
      model = trip_model([{:rank, :integer, []}])
      other = lens!([update(:rank, type: :string), update(:rank, type: :float)], model)
      same = lens!([update(:rank, type: :string), update(:rank, type: :integer)], model)

      assert other.types[@trip].given.rank.stand_in == {:cast, :float, :integer, {:field, :rank}}
      assert same.types[@trip].given.rank.stand_in == {:field, :rank}
    end

    test "casts an attribute retyped and turned optional by one op, or gives its op's value" do
      model = trip_model([{:rank, :integer, []}])
      cast = lens!([update(:rank, optional: true, type: :string)], model)

      assert cast.types[@trip].required == []
      assert given_value(cast, :rank, %{rank: "5"}) == {:ok, 5}
      assert given_value(cast, :rank, %{rank: nil}) == {:ok, nil}

      op = update(:rank, old_clients_get: 0, optional: true, type: :string)

      assert given_value(lens!([op], model), :rank, %{rank: nil}) == {:ok, 0}
    end

    test "gives a member turned optional what its op says in place of nil" do
      model = trip_model([{:title, :string, []}], [{:creator, @stop, []}, {:owner, @stop, []}])

      ops = [
        update(:title, old_clients_get: "none", optional: true),
        update_relationship(:owner, old_clients_get: name(:creator_id), optional: true)
      ]

      lens = lens!(ops, model)

      assert lens.types[@trip].required == []
      assert %{kind: :attribute, required?: true} = lens.types[@trip].given.title
      assert %{kind: :relationship, required?: true, type: @stop} = lens.types[@trip].given.owner

      assert given_value(lens, :title, %{title: nil}) == {:ok, "none"}
      assert given_value(lens, :title, %{title: "Rome"}) == {:ok, "Rome"}

      assert given_value(lens, :owner, %{creator_id: @related_id, owner_id: nil}) ==
               {:ok, @related_id}

      assert old_attribute(lens, @trip, :title) == new_since()
      assert old_relationship(lens, @trip, :owner) == new_since()
      assert old_relationship(lens, @trip, :creator) == :creator
    end

    test "maps the values of an enum turned optional, renamed before or after" do
      model = trip_model([{:status, :enum, values: [:closed, :open]}])

      ops = [
        trip_op(:rename_enum_value, attribute: :status, from: :closed, to: :done),
        update(:status, old_clients_get: :done, optional: true),
        trip_op(:rename_enum_value, attribute: :status, from: :open, to: :active),
        trip_op(:add_enum_value, attribute: :status, opts: [], value: :stuck)
      ]

      lens = lens!(ops, model)

      for {value, given} <- [{nil, :closed}, {:done, :closed}, {:active, :open}] do
        assert given_value(lens, :status, %{status: value}) == {:ok, given}
      end

      assert given_value(lens, :status, %{status: :stuck}) == :none

      for value <- [:active, :closed, :done, :open, :stuck] do
        assert changed_enum_value?(lens, value)
      end
    end

    test "a member turned required is the tab's, filled or not" do
      model =
        trip_model([{:notes, :string, optional: true}], [{:owner, @stop, optional: true}])

      ops = [
        update(:notes, backfill: "none", optional: false),
        update_relationship(:owner, optional: false)
      ]

      assert build(model, ops) == {:ok, %Lens{}}
    end

    test "a change of what the tab never had needs nothing" do
      secret = {:secret, :integer, server_only: true}

      ops = [
        add(:rank, :integer),
        update(:rank, type: :boolean),
        update(:rank, server_only: true),
        update(:secret, optional: true, type: :boolean),
        trip_op(:add_relationship, name: :owner, opts: [], type: @stop),
        update_relationship(:owner, optional: true)
      ]

      lens = lens!(ops, trip_model([secret]))

      assert %{given: given, required: []} = lens.types[@trip]
      assert given == %{}
      assert old_attribute(lens, @trip, :rank) == new_since()

      shown = lens!([update(:secret, server_only: false, type: :boolean)], trip_model([secret]))
      assert old_attribute(shown, @trip, :secret) == new_since()
    end

    test "a change of a type created since needs nothing" do
      ops = [
        %{op: :create_entity_type, entity_type: @journey},
        %{add(:title, :string) | entity_type: @journey},
        %{update(:title, optional: true) | entity_type: @journey}
      ]

      lens = lens!(ops, trip_model([]))

      assert %{old: old, required: []} = lens.types[@journey]
      assert old == new_since()
    end
  end

  # The fixtures the translation reads: Module39 has an enum `kind` (:guest, :staff), a to-one
  # `member` and a to-many `mentors`, both of Module34. Module30 has a to-many `follows` with its
  # inverse `followers`, and a to-one `parent` with its inverse `replies`.
  @entity_types [Module30, Module34, Module39, RoleGrant]

  @id_1 "02y1zRviSAYGVwSyzxs4pt"
  @id_2 "02y1zRviSAYGVwSyzxs4pu"

  defp resolved!(ops, model \\ @model) do
    ops
    |> lens!(model)
    |> resolve(@entity_types)
  end

  # The lens of a tab whose trips had an attribute of each given name since deleted, which old
  # clients get as the given term says, for the fixtures of `Hologram.Sync.Lens.Related`.
  defp reading_lens!(members, extra_ops \\ []) do
    entity_types = [
      RelatedItem,
      RelatedMember,
      RelatedPlace,
      RelatedRegion,
      RelatedTag,
      RelatedTrip,
      Module14
    ]

    current = Model.from_modules(entity_types)

    {model, deletes} =
      Enum.reduce(members, {current, []}, fn {name, type, opts, term}, {model, ops} ->
        member = %{entity_type: RelatedTrip, line: 3, name: name}
        add = Map.merge(member, %{op: :add_attribute, opts: opts, type: type})
        delete_opts = [old_clients_get: expression(term)]
        delete = Map.merge(member, %{op: :delete_attribute, opts: delete_opts})

        {Model.fold_op(model, add), [delete | ops]}
      end)

    (Enum.reverse(deletes) ++ extra_ops)
    |> lens!(model)
    |> resolve(entity_types)
  end

  @item_kind {:most_common, {:referencing, RelatedItem, :trip}, :kind}
  @place_city {:name, [:place, :city]}
  @place_region {:name, [:place, :region, :name]}
  @tag_count {:count, {:relationship, [:tags]}}

  # The tab's trips had a :tag of the given options, turned into the to-many :tags with the given
  # changes.
  defp widened_tag!(opts, changes \\ []) do
    tag = %{entity_type: RelatedTrip, line: 3, name: :tag}
    tags = %{entity_type: RelatedTrip, name: :tags, op: :delete_relationship, opts: []}
    add = Map.merge(tag, %{op: :add_relationship, opts: opts, type: RelatedTag})

    widen =
      Map.merge(tag, %{changes: [{:type, [RelatedTag]} | changes], op: :update_relationship})

    rename = %{entity_type: RelatedTrip, from: :tag, op: :rename_relationship, to: :tags}

    entity_types = [Module14, RelatedPlace, RelatedRegion, RelatedTag, RelatedTrip]

    model =
      entity_types
      |> Model.from_modules()
      |> Model.fold_op(tags)
      |> Model.fold_op(add)

    [widen, rename]
    |> lens!(model)
    |> resolve(entity_types)
  end

  # A lens giving the tab the given members of Module39, by their old names, and taking the current
  # ones they come from as new since, without the ops `build/2` would make it from.
  defp giving!(given, new_members, ops \\ []) do
    lens = lens!(ops)

    untouched = %{enums: %{}, merged: %{}, old: Module39, required: [], reshaped: [], roles: %{}}
    entry = Map.get(lens.types, Module39, untouched)

    giving_entry =
      Map.merge(entry, %{
        attributes: Map.new(new_members[:attributes] || [], &{&1, new_since()}),
        given: given,
        relationships: Map.new(new_members[:relationships] || [], &{&1, new_since()})
      })

    resolve(%{lens | types: Map.put(lens.types, Module39, giving_entry)}, @entity_types)
  end

  defp given_attribute(stand_in, type, opts \\ []) do
    %{
      kind: :attribute,
      opts: opts,
      required?: opts[:optional] != true,
      stand_in: stand_in,
      type: type
    }
  end

  defp given_relationship(stand_in, type, opts \\ []) do
    %{
      kind: :relationship,
      opts: opts,
      required?: not is_list(type) and opts[:optional] != true,
      stand_in: stand_in,
      type: type
    }
  end

  # The tab had `level`, a string, where `score` is now, `category` where `kind` is, with `:guest`
  # called `:visitor`, the to-one `buddy` where `member` is, and a to-many `fans` since deleted.
  defp reshaped_lens! do
    level = given_attribute({:cast, :integer, :string, {:field, :score}}, :string)

    category =
      given_attribute({:labels, %{guest: :visitor}, {:field, :kind}}, :enum,
        values: [:visitor, :staff]
      )

    given = %{
      buddy: given_relationship({:reference, :member_id}, Module34, optional: true),
      category: category,
      fans: given_relationship({:constant, []}, [Module34]),
      level: level
    }

    giving!(given, attributes: [:kind, :score], relationships: [:member])
  end

  # The tab's Module39 requires `member`, which was turned optional with the given changes.
  defp optional_member!(changes \\ []) do
    entry = %{attributes: [], relationships: [{:member, Module34, []}], roles: [], uniques: []}
    empty = %{entry | relationships: []}
    model = %{@model | entity_types: %{Module34 => empty, Module39 => entry}}

    op = %{
      op: :update_relationship,
      changes: [{:optional, true} | changes],
      entity_type: Module39,
      line: 3,
      name: :member
    }

    resolved!([op], model)
  end

  # A row of Module39, with the revisions of its fields.
  defp member_row(fields \\ []) do
    struct!(
      %Module39{
        __meta__: %Metadata{revisions: %{kind: 4, member_id: 6, score: 5}},
        id: @id_1,
        kind: :guest,
        member_id: @id_2,
        score: 12
      },
      fields
    )
  end

  # The given delta of the given row as the tab is sent it.
  defp sent(lens, delta, row) do
    {:ok, values} = given_values(lens, row)
    row_given = {values, given_revisions(lens, row)}

    deltas(lens, [put_given(lens, delta, row.__struct__, row_given)])
  end

  defp patch_delta(row, fields, verdicts \\ nil) do
    patched = [{row, Map.take(row, fields), verdicts}]

    [delta] = Frame.deltas(%{appeared: [], edges: [], patched: patched, unsynced: []}, nil)

    delta
  end

  # Edges as `Hologram.Sync.Pot` hands them to `Hologram.Sync.Frame`: the relationship a string.
  defp edge_deltas(op, relationships) do
    edges =
      for relationship <- relationships do
        %{entity_id: @id_1, op: op, relationship: relationship, target_id: @id_2, type: Module30}
      end

    Frame.deltas(%{appeared: [], edges: edges, patched: [], unsynced: []}, nil)
  end

  defp deltas(lens, deltas) do
    {:sync_deltas, "cursor", translated, 7, 9} =
      message(lens, {:sync_deltas, "cursor", deltas, 7, 9})

    translated
  end

  defp label(module), do: Codec.encode_enum_value(module)

  describe "build/2 - enum values old clients get as an older one" do
    # Adds the given value to the trip's `status`, which old clients get as the given older one.
    defp add_value_as(value, older) do
      trip_op(:add_enum_value, attribute: :status, opts: [old_clients_get: older], value: value)
    end

    defp delete_value(value), do: trip_op(:delete_enum_value, attribute: :status, value: value)

    defp rename_value(from, to) do
      trip_op(:rename_enum_value, attribute: :status, from: from, to: to)
    end

    test "the value goes out as the older one" do
      lens = lens!([add_value_as(:paused, :open)])

      assert old_enum_value(lens, @trip, :status, :paused) == :open
      assert old_enum_value(lens, @trip, :status, :open) == :open
      assert shared_enum_names?(lens, @trip, :status)
    end

    test "one added later as it goes out the same way" do
      lens = lens!([add_value_as(:paused, :open), add_value_as(:blocked, :paused)])

      assert old_enum_value(lens, @trip, :status, :blocked) == :open
      assert current_enum_value(lens, @trip, :status, :open) == :open
    end

    test "the value goes out under the tab's name of an older one renamed before or after" do
      before = lens!([rename_value(:open, :active), add_value_as(:paused, :active)])
      later = lens!([add_value_as(:paused, :open), rename_value(:open, :active)])

      for lens <- [before, later] do
        assert old_enum_value(lens, @trip, :status, :active) == :open
        assert old_enum_value(lens, @trip, :status, :paused) == :open
        assert current_enum_value(lens, @trip, :status, :open) == :active
      end

      assert before == later
    end

    test "the value stays one that goes out as the older one once renamed itself" do
      lens = lens!([add_value_as(:paused, :open), rename_value(:paused, :halted)])

      assert old_enum_value(lens, @trip, :status, :halted) == :open
      assert old_enum_value(lens, @trip, :status, :paused) == :paused
      assert current_enum_value(lens, @trip, :status, :open) == :open
      assert shared_enum_names?(lens, @trip, :status)
    end

    test "the value is new when the older one is" do
      add_value = trip_op(:add_enum_value, attribute: :status, opts: [], value: :stuck)
      lens = lens!([add_value, add_value_as(:blocked, :stuck)])

      assert old_enum_value(lens, @trip, :status, :blocked) == new_since()
      refute shared_enum_names?(lens, @trip, :status)
    end

    test "the value takes the older one's place once that one is deleted" do
      ops = [
        add_value_as(:paused, :open),
        rename_value(:open, :active),
        delete_value(:active)
      ]

      lens = lens!(ops, trip_model([{:status, :enum, values: [:open, :closed]}]))

      assert old_enum_value(lens, @trip, :status, :paused) == :open
      assert current_enum_value(lens, @trip, :status, :open) == :paused
      refute shared_enum_names?(lens, @trip, :status)

      # It needn't stand where the older one did.
      assert lens.reordered == %{@trip => %{status: [:open, :closed]}}
    end

    test "a value that is false takes the older one's place too" do
      model = trip_model([{:status, :enum, values: [:open, true]}])
      lens = lens!([add_value_as(false, :open), delete_value(:open)], model)

      assert old_enum_value(lens, @trip, :status, false) == :open
      assert current_enum_value(lens, @trip, :status, :open) == false
      refute shared_enum_names?(lens, @trip, :status)
    end

    test "the first of several values takes the older one's place, and the others go out as it" do
      model = trip_model([{:status, :enum, values: [:open, :closed]}])

      for {first, second} <- [paused: :blocked, blocked: :paused],
          older <- [:open, first] do
        ops = [add_value_as(first, :open), add_value_as(second, older), delete_value(:open)]
        lens = lens!(ops, model)

        assert old_enum_value(lens, @trip, :status, first) == :open
        assert old_enum_value(lens, @trip, :status, second) == :open
        assert current_enum_value(lens, @trip, :status, :open) == first
        assert shared_enum_names?(lens, @trip, :status)
      end
    end

    test "a value added under the older one's earlier name goes out as it" do
      lens = lens!([rename_value(:open, :active), add_value_as(:open, :active)])

      assert old_enum_value(lens, @trip, :status, :active) == :open
      assert old_enum_value(lens, @trip, :status, :open) == :open
      assert current_enum_value(lens, @trip, :status, :open) == :active
      assert current_names(lens) == %{open: [:active]}
    end

    test "a deleted value leaves the older one as it was" do
      lens = lens!([add_value_as(:paused, :open), delete_value(:paused)])

      assert old_enum_value(lens, @trip, :status, :open) == :open
      assert old_enum_value(lens, @trip, :status, :paused) == :paused
      refute reordered?(lens, @trip, :status)
      refute shared_enum_names?(lens, @trip, :status)
    end

    test "the values follow a rename of their attribute and of its entity type" do
      lens =
        lens!([
          add_value_as(:paused, :open),
          rename(:status, :state),
          %{op: :rename_entity_type, from: @trip, to: @journey}
        ])

      assert old_enum_value(lens, @journey, :state, :paused) == :open
      assert shared_enum_names?(lens, @journey, :state)
      refute shared_enum_names?(lens, @journey, :status)
      refute shared_enum_names?(lens, @trip, :state)
    end

    test "an enum given with another value in place of nil gets the older value" do
      model = trip_model([{:status, :enum, optional: false, values: [:open, :closed]}])

      ops = [
        update(:status, old_clients_get: :closed, optional: true),
        add_value_as(:paused, :open)
      ]

      lens = lens!(ops, model)

      assert given_value(lens, :status, %{status: :paused}) == {:ok, :open}
      assert given_value(lens, :status, %{status: nil}) == {:ok, :closed}

      for value <- [:open, :paused], do: assert(changed_enum_value?(lens, value))
    end

    test "an enum turned into another type has none of its values" do
      model = trip_model([{:status, :enum, values: [:open, :closed]}])
      retype = update(:status, old_clients_get: :closed, type: :string)

      refute [add_value_as(:paused, :open), retype]
             |> lens!(model)
             |> shared_enum_names?(@trip, :status)
    end

    test "an attribute added under a deleted one's name has none of its values" do
      model = trip_model([{:status, :enum, values: [:open, :closed]}])

      ops = [
        add_value_as(:paused, :open),
        delete(:status, :closed),
        add(:status, :enum, values: [:paused, :open])
      ]

      refute ops
             |> lens!(model)
             |> shared_enum_names?(@trip, :status)
    end

    test "an attribute given from the enum gets the older value" do
      model = trip_model([{:status, :enum, values: [:open, :closed]}])

      ops = [
        add_value_as(:paused, :open),
        add(:state, :enum, backfill: name(:status), values: [:open, :closed, :paused]),
        delete(:status, name(:state))
      ]

      lens = lens!(ops, model)

      assert given_value(lens, :status, %{state: :paused}) == {:ok, :open}
      assert given_value(lens, :status, %{state: :closed}) == {:ok, :closed}
    end
  end

  describe "changed_enum_value?/2" do
    test "tells a value renamed to, renamed from or added since, whatever attribute has it" do
      lens =
        lens!([
          %{
            op: :rename_enum_value,
            entity_type: @trip,
            attribute: :status,
            from: :open,
            to: :active
          },
          %{op: :add_enum_value, entity_type: @stop, attribute: :kind, value: :bus}
        ])

      assert changed_enum_value?(lens, :active)
      assert changed_enum_value?(lens, :bus)
      assert changed_enum_value?(lens, :open)
      refute changed_enum_value?(lens, :draft)
    end

    test "tells a value an enum since deleted had renamed" do
      model = trip_model([{:status, :enum, values: [:open, :closed]}])

      lens =
        lens!(
          [
            trip_op(:rename_enum_value, attribute: :status, from: :closed, to: :done),
            delete(:status, :done)
          ],
          model
        )

      assert changed_enum_value?(lens, :closed)
      assert changed_enum_value?(lens, :done)
      refute changed_enum_value?(lens, :open)
    end

    test "tells a value renamed in an enum deleted after the one given from it" do
      model = trip_model([{:status, :enum, values: [:open, :closed]}])

      lens =
        lens!(
          [
            add(:state, :enum, backfill: name(:status), values: [:open, :closed]),
            delete(:status, name(:state)),
            trip_op(:rename_enum_value, attribute: :state, from: :closed, to: :done),
            add(:phase, :enum, backfill: name(:state), values: [:open, :done]),
            delete(:state, name(:phase))
          ],
          model
        )

      assert given_value(lens, :status, %{phase: :done}) == {:ok, :closed}
      assert changed_enum_value?(lens, :closed)
      assert changed_enum_value?(lens, :done)
      refute changed_enum_value?(lens, :open)
    end

    test "tells a value that goes out as an older one, and that one" do
      lens = lens!([add_value_as(:paused, :open)])

      assert changed_enum_value?(lens, :open)
      assert changed_enum_value?(lens, :paused)
      refute changed_enum_value?(lens, :closed)
    end

    test "tells no value renamed and back" do
      lens =
        lens!([
          %{
            op: :rename_enum_value,
            entity_type: @trip,
            attribute: :status,
            from: :open,
            to: :active
          },
          %{
            op: :rename_enum_value,
            entity_type: @trip,
            attribute: :status,
            from: :active,
            to: :open
          }
        ])

      refute changed_enum_value?(lens, :open)
    end
  end

  describe "current_enum_value/4" do
    test "tells the value the tab calls by a name, or the name itself" do
      lens =
        lens!([
          %{
            op: :rename_enum_value,
            entity_type: @trip,
            attribute: :status,
            from: :open,
            to: :active
          },
          %{op: :add_enum_value, entity_type: @trip, attribute: :status, value: :open}
        ])

      assert current_enum_value(lens, @trip, :status, :open) == :active
      assert current_enum_value(lens, @trip, :status, :draft) == :draft
      assert current_enum_value(lens, @trip, :kind, :open) == :open
      assert current_enum_value(lens, @stop, :status, :open) == :open
    end

    test "tells a value renamed to false" do
      lens =
        lens!([
          %{op: :rename_enum_value, entity_type: @trip, attribute: :status, from: :no, to: false}
        ])

      assert current_enum_value(lens, @trip, :status, :no) == false
    end

    test "takes the new-since marker for no value's name" do
      lens =
        lens!([%{op: :add_enum_value, entity_type: @trip, attribute: :status, value: :active}])

      assert current_enum_value(lens, @trip, :status, new_since()) == new_since()
    end
  end

  describe "current_names/1" do
    test "tells the current names of everything renamed, by the tab's name" do
      lens =
        lens!([
          %{op: :rename_entity_type, from: @journey, to: @trip},
          %{op: :rename_attribute, entity_type: @trip, from: :state, to: :status},
          %{
            op: :rename_enum_value,
            entity_type: @trip,
            attribute: :status,
            from: :open,
            to: :active
          },
          %{op: :rename_relationship, entity_type: @trip, from: :owner, to: :organizer},
          %{op: :rename_role, entity_type: @trip, from: :owner, to: :leader},
          %{op: :rename_role, from: @staff, to: @admin},
          %{op: :rename_attribute, entity_type: @stop, from: :state, to: :phase}
        ])

      assert current_names(lens) == %{
               @journey => [@trip],
               @staff => [@admin],
               open: [:active],
               owner: [:leader, :organizer],
               owner_id: [:organizer_id],
               state: [:phase, :status]
             }
    end

    test "leaves out what is new since and what was renamed and back" do
      lens =
        lens!([
          %{op: :create_entity_type, entity_type: @stop},
          %{op: :rename_attribute, entity_type: @stop, from: :name, to: :title},
          %{op: :add_attribute, entity_type: @trip, name: :kind, type: :enum, opts: []},
          %{op: :rename_enum_value, entity_type: @trip, attribute: :kind, from: :bus, to: :coach},
          %{op: :add_relationship, entity_type: @trip, name: :guide, type: @stop, opts: []},
          %{op: :rename_attribute, entity_type: @trip, from: :notes, to: :text},
          %{op: :rename_attribute, entity_type: @trip, from: :text, to: :notes}
        ])

      assert current_names(lens) == %{}
    end

    test "names the older value alone when one added since goes out as it" do
      lens = lens!([add_value_as(:paused, :open), rename_value(:open, :active)])

      assert current_names(lens) == %{open: [:active]}
      assert current_names(lens!([add_value_as(:paused, :open)])) == %{}
    end
  end

  describe "current_role/3" do
    test "tells the role the tab calls by a name, or the name itself" do
      lens =
        lens!([
          %{op: :rename_role, entity_type: @trip, from: :owner, to: :leader},
          %{op: :rename_role, from: @staff, to: @admin}
        ])

      assert current_role(lens, @trip, :owner) == :leader
      assert current_role(lens, @trip, :guest) == :guest
      assert current_role(lens, @stop, :owner) == :owner
      assert current_role(lens, nil, @staff) == @admin
      assert current_role(lens, nil, :owner) == :owner
    end
  end

  describe "old_enum_order/3" do
    defp enum_op(kind, fields), do: Enum.into(fields, %{op: kind, entity_type: Module17, line: 3})

    defp order_of_priority(ops, old_values \\ [:low, :medium, :high]) do
      definitions = %{
        attributes: [{:priority, :enum, [optional: true, values: old_values]}],
        relationships: [],
        roles: [],
        uniques: []
      }

      ops
      |> lens!(%{@model | entity_types: %{Module17 => definitions}})
      |> old_enum_order(Module17, :priority)
    end

    test "gives the declared order, without the values new since" do
      assert order_of_priority([]) == [low: [:low], medium: [:medium], high: [:high]]

      ops = [
        enum_op(:add_enum_value, attribute: :priority, opts: [before: :high], value: :medium),
        enum_op(:rename_enum_value, attribute: :priority, from: :top, to: :high)
      ]

      assert order_of_priority(ops, [:low, :top]) == [low: [:low], top: [:high]]
    end

    test "has a value the tab calls false" do
      ops = [enum_op(:rename_enum_value, attribute: :priority, from: false, to: :medium)]

      assert order_of_priority(ops, [:low, false, :high]) ==
               [{:low, [:low]}, {false, [:medium]}, {:high, [:high]}]
    end

    test "has a value that goes out as an older one with that one" do
      ops = [
        enum_op(:add_enum_value,
          attribute: :priority,
          opts: [before: :medium, old_clients_get: :high],
          value: :low
        )
      ]

      assert order_of_priority(ops, [:medium, :high]) == [medium: [:medium], high: [:low, :high]]
    end

    test "gives the tab's order of reordered values, with the ones deleted since" do
      ops = [
        enum_op(:reorder_enum_values,
          attribute: :priority,
          values: [:low, :none, :medium, :high]
        ),
        enum_op(:delete_enum_value, attribute: :priority, value: :none)
      ]

      assert order_of_priority(ops, [:high, :none, :medium, :low]) ==
               [high: [:high], none: [], medium: [:medium], low: [:low]]
    end
  end

  describe "old_inverse/3" do
    test "names the type and the relationship reversed as they are when nothing renamed them" do
      assert old_inverse(lens!([]), Module30, :followers) == {Module30, :follows}
    end

    test "names a renamed source type by its old name" do
      lens = lens!([%{op: :rename_entity_type, from: MyApp.Task, to: PolicyTask}])

      assert old_inverse(lens, PolicyTag, :tasks) == {MyApp.Task, :tags}
    end

    test "names a renamed relationship by its old name" do
      lens =
        lens!([
          %{op: :rename_relationship, entity_type: PolicyTask, from: :labels, to: :tags}
        ])

      assert old_inverse(lens, PolicyTag, :tasks) == {PolicyTask, :labels}
    end

    test "tells an inverse is new when its relationship, its source type or its own type is" do
      add_tags = %{
        op: :add_relationship,
        entity_type: PolicyTask,
        name: :tags,
        opts: [],
        type: [PolicyTag]
      }

      for op <- [
            add_tags,
            %{op: :create_entity_type, entity_type: PolicyTask},
            %{op: :create_entity_type, entity_type: PolicyTag}
          ] do
        assert old_inverse(lens!([op]), PolicyTag, :tasks) == new_since()
      end
    end

    test "tells an inverse is new when the tab has its name for another member" do
      lens =
        lens!([
          %{op: :rename_relationship, entity_type: Module30, from: :followers, to: :follows}
        ])

      assert old_inverse(lens, Module30, :followers) == new_since()
    end
  end

  describe "old_name?/3" do
    test "tells the old names of what was renamed, a to-one's reference field included" do
      lens =
        lens!([
          %{op: :rename_attribute, entity_type: Module39, from: :points, to: :score},
          %{op: :rename_relationship, entity_type: Module39, from: :player, to: :member}
        ])

      assert old_name?(lens, Module39, :points)
      assert old_name?(lens, Module39, :player)
      assert old_name?(lens, Module39, :player_id)
      refute old_name?(lens, Module39, :score)
      refute old_name?(lens, Module39, :member_id)
      refute old_name?(lens, Module40, :points)
    end

    test "tells no reference field of a renamed to-many" do
      lens =
        lens!([%{op: :rename_relationship, entity_type: Module39, from: :coaches, to: :mentors}])

      assert old_name?(lens, Module39, :coaches)
      refute old_name?(lens, Module39, :coaches_id)
    end

    test "tells the names of the members given to the tab, a to-one's reference field included" do
      lens = reshaped_lens!()

      for name <- [:buddy, :buddy_id, :category, :fans, :level] do
        assert old_name?(lens, Module39, name)
      end

      refute old_name?(lens, Module39, :fans_id)
      refute old_name?(lens, Module39, :level_id)
      refute old_name?(lens, Module39, :score)
    end

    test "tells no name of what is new" do
      lens =
        lens!([
          %{op: :add_attribute, entity_type: Module39, name: :kind, type: :string, opts: []}
        ])

      refute old_name?(lens, Module39, :kind)
    end
  end

  describe "old_reference/3" do
    test "names the reference field by the relationship's old name, or tells it is new" do
      lens =
        lens!([
          %{op: :rename_relationship, entity_type: @trip, from: :owner, to: :organizer},
          %{op: :add_relationship, entity_type: @trip, name: :guide, type: @stop, opts: []}
        ])

      assert old_reference(lens, @trip, :organizer) == :owner_id
      assert old_reference(lens, @trip, :guide) == new_since()
      assert old_reference(lens, @trip, :start) == :start_id
    end
  end

  describe "reordered?/3" do
    @reorder_status %{
      op: :reorder_enum_values,
      entity_type: @trip,
      attribute: :status,
      values: [:done, :draft]
    }

    # Builds the lens of a tab whose trip has the enums the tests reorder, and whose stop has the same.
    defp reordered_lens!(ops) do
      opts = [values: [:draft, :done]]
      model = trip_model([{:kind, :enum, opts}, {:status, :enum, opts}])

      lens!(ops, put_in(model.entity_types[@stop], model.entity_types[@trip]))
    end

    test "tells an enum attribute whose values were reordered, and changes no name" do
      lens = reordered_lens!([@reorder_status])

      assert reordered?(lens, @trip, :status)
      refute reordered?(lens, @trip, :kind)
      refute reordered?(lens, @stop, :status)
      assert %{lens | reordered: %{}} == %Lens{}
    end

    test "tells every attribute reordered on one entity type" do
      lens = reordered_lens!([@reorder_status, %{@reorder_status | attribute: :kind}])

      assert reordered?(lens, @trip, :kind)
      assert reordered?(lens, @trip, :status)
    end

    test "tells no attribute a value was added to or renamed on" do
      lens =
        reordered_lens!([
          %{
            op: :add_enum_value,
            entity_type: @trip,
            attribute: :status,
            value: :booked,
            opts: [after: :draft]
          },
          %{
            op: :rename_enum_value,
            entity_type: @trip,
            attribute: :status,
            from: :draft,
            to: :planned
          }
        ])

      refute reordered?(lens, @trip, :status)
    end

    test "follows the attribute and its entity type through renames" do
      lens =
        reordered_lens!([
          @reorder_status,
          %{op: :rename_attribute, entity_type: @trip, from: :status, to: :state},
          %{op: :rename_entity_type, from: @trip, to: @journey},
          %{op: :rename_attribute, entity_type: @journey, from: :state, to: :phase}
        ])

      assert reordered?(lens, @journey, :phase)
      refute reordered?(lens, @journey, :state)
      refute reordered?(lens, @trip, :status)
    end

    test "tells no attribute given a name a rename took away" do
      lens =
        reordered_lens!([
          @reorder_status,
          %{op: :rename_attribute, entity_type: @trip, from: :status, to: :state},
          %{op: :rename_attribute, entity_type: @trip, from: :kind, to: :status}
        ])

      assert reordered?(lens, @trip, :state)
      refute reordered?(lens, @trip, :status)
    end

    test "tells no attribute of an entity type given a name a rename took away" do
      lens =
        reordered_lens!([
          @reorder_status,
          %{op: :rename_entity_type, from: @trip, to: @journey},
          %{op: :rename_entity_type, from: @stop, to: @trip}
        ])

      assert reordered?(lens, @journey, :status)
      refute reordered?(lens, @trip, :status)
    end

    test "tells an attribute whose order a later file took back" do
      lens = reordered_lens!([@reorder_status, %{@reorder_status | values: [:draft, :done]}])

      assert reordered?(lens, @trip, :status)
    end

    test "tells no attribute new since" do
      ops = [
        add(:phase, :enum, values: [:draft, :done]),
        %{@reorder_status | attribute: :phase},
        %{op: :create_entity_type, entity_type: @journey},
        %{
          op: :add_attribute,
          entity_type: @journey,
          name: :status,
          type: :enum,
          opts: [values: [:draft, :done]]
        },
        %{@reorder_status | entity_type: @journey}
      ]

      lens = reordered_lens!(ops)

      refute reordered?(lens, @trip, :phase)
      refute reordered?(lens, @journey, :status)
    end

    test "tells a server-only attribute, unless it was no enum for the tab" do
      model =
        trip_model([
          {:note, :string, server_only: true},
          {:status, :enum, server_only: true, values: [:draft, :done]}
        ])

      ops = [
        update(:note, type: :enum, values: [:draft, :done]),
        %{@reorder_status | attribute: :note},
        @reorder_status
      ]

      lens = lens!(ops, model)

      refute reordered?(lens, @trip, :note)
      assert reordered?(lens, @trip, :status)
    end
  end

  describe "build/2 - the tab's order of reordered enum values" do
    @old_values [:draft, :open, :done]

    defp old_order(ops, entity_type \\ @trip, attribute \\ :status) do
      lens = lens!(ops, trip_model([{:status, :enum, values: @old_values}]))

      lens.reordered[entity_type][attribute]
    end

    defp reorder(values), do: trip_op(:reorder_enum_values, attribute: :status, values: values)

    defp value_op(kind, fields), do: trip_op(kind, [{:attribute, :status} | fields])

    test "is kept through a reorder, two in a row and one taken back" do
      first = reorder([:done, :open, :draft])

      assert old_order([]) == nil
      assert old_order([first]) == @old_values
      assert old_order([first, reorder([:open, :done, :draft])]) == @old_values
      assert old_order([first, reorder(@old_values)]) == @old_values
    end

    test "has the tab's names of values renamed before and after the reorder" do
      ops = [
        value_op(:rename_enum_value, from: :open, to: :active),
        reorder([:done, :active, :draft]),
        value_op(:rename_enum_value, from: :done, to: :closed)
      ]

      assert old_order(ops) == @old_values
    end

    test "is found under the names the attribute and its entity type have by then" do
      rename_type = %{op: :rename_entity_type, from: @trip, to: @journey}
      reorder = reorder([:done, :open, :draft])

      assert old_order([reorder, rename(:status, :state), rename_type], @journey, :state) ==
               @old_values

      assert old_order(
               [
                 rename(:status, :state),
                 rename_type,
                 %{reorder | attribute: :state, entity_type: @journey}
               ],
               @journey,
               :state
             ) == @old_values
    end

    test "lacks the values added since, and has the ones deleted since" do
      ops = [
        value_op(:add_enum_value, opts: [after: :draft], value: :paused),
        reorder([:done, :paused, :open, :draft]),
        value_op(:add_enum_value, opts: [old_clients_get: :open], value: :blocked),
        value_op(:delete_enum_value, value: :draft)
      ]

      assert old_order(ops) == @old_values
    end

    test "is kept once a value added since takes a deleted one's place" do
      ops = [
        value_op(:add_enum_value, opts: [old_clients_get: :open], value: :paused),
        value_op(:delete_enum_value, value: :open)
      ]

      assert old_order([hd(ops)]) == nil
      assert old_order(ops) == @old_values
    end
  end

  describe "message/2" do
    test "a put takes the old keys and revisions, without what is new since" do
      lens =
        resolved!([
          %{op: :rename_attribute, entity_type: Module39, from: :points, to: :score},
          %{
            op: :add_relationship,
            entity_type: Module39,
            name: :mentors,
            type: [Module34],
            opts: []
          },
          %{op: :rename_relationship, entity_type: Module39, from: :buddy, to: :member}
        ])

      row = %Module39{
        __meta__: %Metadata{revisions: %{kind: 1, member_id: 2, score: 3}},
        id: @id_1,
        kind: :staff,
        member_id: @id_2,
        mentors: [%Module34{id: @id_2}],
        score: 5
      }

      [put] = deltas(lens, [Frame.put_entity(row, %{})])

      assert put.type == label(Module39)

      assert put.data == %{
               "$revisions": %{buddy_id: 2, kind: 1, points: 3},
               buddy_id: @id_2,
               created_at: nil,
               id: @id_1,
               kind: "staff",
               points: 5,
               server_created_at: nil,
               server_created_seq: nil,
               server_updated_at: nil,
               server_updated_seq: nil,
               updated_at: nil
             }
    end

    test "a put keeps its mark as the client's own" do
      lens =
        resolved!([%{op: :rename_attribute, entity_type: Module39, from: :points, to: :score}])

      row = %Module39{id: @id_1, score: 5}
      own_put = Frame.put_entity(row, %{}, true)

      [put] = deltas(lens, [own_put])

      assert put.data[:"$own"] == true
      assert put.data.points == 5
    end

    test "a to-many renamed since goes under its old name, and its edges too, while its inverse keeps its own" do
      lens =
        resolved!([
          %{op: :rename_relationship, entity_type: Module30, from: :likes, to: :follows}
        ])

      put = %{
        data: %{followers: [@id_2], follows: [@id_2], id: @id_1},
        id: @id_1,
        op: :put_entity,
        type: label(Module30)
      }

      assert deltas(lens, [put | edge_deltas(:put_relationship, ["follows", "followers"])]) == [
               %{put | data: %{followers: [@id_2], id: @id_1, likes: [@id_2]}}
               | edge_deltas(:put_relationship, ["likes", "followers"])
             ]
    end

    test "an inverse whose name the tab has for a renamed to-many is left out with its edges" do
      lens =
        resolved!([
          %{op: :rename_relationship, entity_type: Module30, from: :followers, to: :follows}
        ])

      put = %{
        data: %{followers: [@id_1], follows: [@id_2], id: @id_1},
        id: @id_1,
        op: :put_entity,
        type: label(Module30)
      }

      assert deltas(lens, [put | edge_deltas(:put_relationship, ["follows", "followers"])]) == [
               %{put | data: %{followers: [@id_2], id: @id_1}}
               | edge_deltas(:put_relationship, ["followers"])
             ]
    end

    test "an inverse whose name the tab has for a given to-many is left out with its edges" do
      built = lens!([%{op: :add_role, entity_type: Module30, name: :viewer, opts: []}])
      given = %{followers: given_relationship({:constant, []}, [Module30])}
      lens = resolve(put_in(built.types[Module30].given, given), @entity_types)

      row = %Module30{__meta__: %Metadata{}, body: "hi", id: @id_1}
      put = Frame.put_entity(%{row | followers: [%Module30{id: @id_2}]}, %{})

      assert put.data.followers == [@id_2]
      assert [%{data: %{followers: []}}] = sent(lens, put, row)
      assert deltas(lens, edge_deltas(:put_relationship, ["followers"])) == []
    end

    test "the links among held rows go under the old names of their types and relationships" do
      lens =
        resolved!([
          %{op: :rename_relationship, entity_type: @trip, from: :likes, to: :follows},
          %{op: :rename_entity_type, from: @trip, to: Module30}
        ])

      links = edge_deltas(:put_relationship, ["follows", "followers"])

      old_links =
        for link <- edge_deltas(:put_relationship, ["likes", "followers"]),
            do: %{link | type: label(@trip)}

      assert message(lens, {:sync_query, {:held, %{"MyApp.Old" => [@id_1]}, links}}) ==
               {:sync_query, {:held, %{"MyApp.Old" => [@id_1]}, old_links}}
    end

    test "leaves out the links of a to-many new since" do
      lens =
        resolved!([
          %{
            op: :add_relationship,
            entity_type: Module30,
            name: :follows,
            type: [Module30],
            opts: []
          }
        ])

      links = edge_deltas(:put_relationship, ["follows", "followers"])

      assert message(lens, {:sync_query, {:held, %{}, links}}) == {:sync_query, {:held, %{}, []}}
    end

    test "a to-many new since leaves out its set, its inverse's set and the edges of both" do
      lens =
        resolved!([
          %{
            op: :add_relationship,
            entity_type: Module30,
            name: :follows,
            type: [Module30],
            opts: []
          }
        ])

      put = %{
        data: %{body: "hi", followers: [@id_2], follows: [@id_2], id: @id_1},
        id: @id_1,
        op: :put_entity,
        type: label(Module30)
      }

      edges = edge_deltas(:unsync_relationship, ["follows", "followers"])

      assert deltas(lens, [put | edges]) == [%{put | data: %{body: "hi", id: @id_1}}]
    end

    test "a to-one renamed since takes its old reference field" do
      lens =
        resolved!([
          %{op: :rename_relationship, entity_type: Module30, from: :reply_to, to: :parent}
        ])

      put = %{
        data: %{body: "hi", id: @id_1, parent_id: @id_2},
        id: @id_1,
        op: :put_entity,
        type: label(Module30)
      }

      assert deltas(lens, [put]) == [%{put | data: %{body: "hi", id: @id_1, reply_to_id: @id_2}}]
    end

    test "a to-one new since leaves out its reference field and its revision" do
      lens =
        resolved!([
          %{op: :add_relationship, entity_type: Module39, name: :member, type: Module34, opts: []}
        ])

      row = %Module39{
        __meta__: %Metadata{revisions: %{member_id: 2, score: 3}},
        id: @id_1,
        member_id: @id_2,
        score: 5
      }

      [put] = deltas(lens, [Frame.put_entity(row, %{})])

      refute Map.has_key?(put.data, :member_id)
      assert put.data[:"$revisions"] == %{score: 3}
      assert put.data.score == 5
    end

    test "a patch takes the old keys and revisions, a to-one's among them" do
      lens =
        resolved!([
          %{op: :rename_relationship, entity_type: Module39, from: :buddy, to: :member},
          %{op: :add_attribute, entity_type: Module39, name: :score, type: :integer, opts: []}
        ])

      row = %Module39{
        __meta__: %Metadata{revisions: %{member_id: 2, score: 3}},
        id: @id_1,
        member_id: @id_2,
        score: 5
      }

      news = %{
        appeared: [],
        edges: [],
        patched: [{row, %{member_id: @id_2, score: 5}, nil}],
        unsynced: []
      }

      assert [%{op: :patch_entity} = patch] = deltas(lens, Frame.deltas(news, nil))
      assert patch.data == %{"$revisions": %{buddy_id: 2}, buddy_id: @id_2}
    end

    test "an enum value takes its old label, and one of an attribute renamed since too" do
      lens =
        resolved!([
          %{
            op: :rename_enum_value,
            entity_type: Module39,
            attribute: :category,
            from: :worker,
            to: :staff
          },
          %{op: :rename_attribute, entity_type: Module39, from: :category, to: :kind}
        ])

      put = %{
        data: %{id: @id_1, kind: "staff"},
        id: @id_1,
        op: :put_entity,
        type: label(Module39)
      }

      guest = %{put | data: %{id: @id_1, kind: "guest"}}
      unset = %{put | data: %{id: @id_1, kind: nil}}

      assert deltas(lens, [put, guest, unset]) == [
               %{put | data: %{category: "worker", id: @id_1}},
               %{put | data: %{category: "guest", id: @id_1}},
               %{put | data: %{category: nil, id: @id_1}}
             ]
    end

    test "a row holding an enum value new since is dropped" do
      lens =
        resolved!([
          %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :staff, opts: []}
        ])

      put = %{
        data: %{id: @id_1, kind: "staff"},
        id: @id_1,
        op: :put_entity,
        type: label(Module39)
      }

      patch = %{put | op: :patch_entity}

      assert deltas(lens, [put, patch]) == []
    end

    test "a row holding an enum value old clients get as an older one goes out with that one" do
      lens =
        resolved!([
          %{
            op: :rename_enum_value,
            entity_type: Module39,
            attribute: :kind,
            from: :visitor,
            to: :guest
          },
          %{
            op: :add_enum_value,
            entity_type: Module39,
            attribute: :kind,
            value: :staff,
            opts: [old_clients_get: :guest]
          }
        ])

      put = %{
        data: %{id: @id_1, kind: "staff"},
        id: @id_1,
        op: :put_entity,
        type: label(Module39)
      }

      patch = %{put | op: :patch_entity}
      data = %{id: @id_1, kind: "visitor"}

      assert deltas(lens, [put, patch]) == [%{put | data: data}, %{patch | data: data}]
    end

    test "a patch of only what is new since is dropped, unless it carries verdicts" do
      lens =
        resolved!([
          %{op: :add_attribute, entity_type: Module39, name: :score, type: :integer, opts: []}
        ])

      patch = %{
        data: %{"$revisions": %{score: 4}, score: 9},
        id: @id_1,
        op: :patch_entity,
        type: label(Module39)
      }

      with_verdicts = %{patch | data: Map.put(patch.data, :"$verdicts", %{"read:ab" => true})}
      with_kind = %{patch | data: %{"$revisions": %{kind: 5, score: 4}, kind: "guest", score: 9}}

      assert deltas(lens, [patch, with_verdicts, with_kind]) == [
               %{patch | data: %{"$revisions": %{}, "$verdicts": %{"read:ab" => true}}},
               %{patch | data: %{"$revisions": %{kind: 5}, kind: "guest"}}
             ]
    end

    test "drops, hashed drops and kept lists name the old type, and none of a type new since" do
      lens =
        resolved!([
          %{op: :rename_entity_type, from: MyApp.Member, to: Module34},
          %{op: :create_entity_type, entity_type: Module30}
        ])

      digests = %{digests: ["0123456789abcdef"], salt: "s"}

      deltas = [
        %{id: @id_1, op: :unsync_entity, type: label(Module34)},
        %{data: digests, op: :unsync_hashed, type: label(Module34)},
        %{data: digests, op: :keep_hashed, type: label(Module34)},
        %{id: @id_1, op: :unsync_entity, type: label(Module30)},
        %{data: digests, op: :keep_hashed, type: label(Module30)}
      ]

      assert deltas(lens, deltas) == [
               %{id: @id_1, op: :unsync_entity, type: "MyApp.Member"},
               %{data: digests, op: :unsync_hashed, type: "MyApp.Member"},
               %{data: digests, op: :keep_hashed, type: "MyApp.Member"}
             ]
    end

    test "a delta of a type new since is dropped, listed or not" do
      lens =
        [%{op: :create_entity_type, entity_type: MyApp.Unlisted}]
        |> lens!()
        |> resolve(@entity_types)

      assert deltas(lens, [%{id: @id_1, op: :unsync_entity, type: "MyApp.Unlisted"}]) == []
    end

    test "a type the lens changes nothing of passes as it is" do
      lens =
        resolved!([
          %{op: :add_attribute, entity_type: Module39, name: :score, type: :integer, opts: []}
        ])

      put = %{
        data: %{id: @id_1, nickname: "x"},
        id: @id_1,
        op: :put_entity,
        type: label(Module34)
      }

      assert deltas(lens, [put]) == [put]
    end

    test "a grant takes the old labels of its entity type and role" do
      lens =
        resolved!([
          %{op: :rename_role, entity_type: Module39, from: :editor, to: :maintainer},
          %{op: :rename_entity_type, from: MyApp.Member, to: Module34},
          %{op: :rename_role, from: MyApp.Roles.Admin, to: MyApp.Roles.Staff}
        ])

      grant = fn entity_type, entity_id, role ->
        %{
          data: %{
            entity_id: entity_id,
            entity_type: entity_type && label(entity_type),
            id: @id_1,
            role: role,
            user_id: @id_2
          },
          id: @id_1,
          op: :put_entity,
          type: label(RoleGrant)
        }
      end

      [on_row, type_wide, global, untouched] =
        deltas(lens, [
          grant.(Module39, @id_2, "maintainer"),
          grant.(Module34, nil, "member"),
          grant.(nil, nil, "MyApp.Roles.Staff"),
          grant.(Module30, @id_2, "maintainer")
        ])

      assert {on_row.data.entity_type, on_row.data.role} == {label(Module39), "editor"}
      assert {type_wide.data.entity_type, type_wide.data.role} == {"MyApp.Member", "member"}
      assert {global.data.entity_type, global.data.role} == {nil, "MyApp.Roles.Admin"}
      assert {untouched.data.entity_type, untouched.data.role} == {label(Module30), "maintainer"}
    end

    test "a grants keep list passes as it is" do
      lens = resolved!([%{op: :add_role, entity_type: Module39, name: :guide, opts: []}])

      keep = %{
        data: %{digests: ["0123456789abcdef"], salt: "s"},
        op: :keep_hashed,
        type: label(RoleGrant)
      }

      assert deltas(lens, [keep]) == [keep]
    end

    test "a grant of a role or an entity type new since is dropped" do
      lens =
        resolved!([
          %{op: :add_role, entity_type: Module39, name: :guide, opts: []},
          %{op: :create_entity_type, entity_type: Module30},
          %{op: :create_role, role: MyApp.Roles.Auditor, opts: []}
        ])

      grant = fn entity_type, role ->
        %{
          data: %{
            entity_type: entity_type && label(entity_type),
            id: @id_1,
            role: role,
            user_id: @id_2
          },
          id: @id_1,
          op: :put_entity,
          type: label(RoleGrant)
        }
      end

      assert deltas(lens, [
               grant.(Module39, "guide"),
               grant.(Module30, "owner"),
               grant.(nil, "MyApp.Roles.Auditor")
             ]) == []
    end

    test "a types marker names the old types, without those new since" do
      lens =
        resolved!([
          %{op: :rename_entity_type, from: MyApp.Member, to: Module34},
          %{op: :create_entity_type, entity_type: Module30}
        ])

      assert message(lens, {:sync_synced, {:types, [Module30, Module34, Module39], 7}, "c", 9}) ==
               {:sync_synced, {:types, [MyApp.Member, Module39], 7}, "c", 9}
    end

    test "any other message passes as it is" do
      lens = resolved!([])

      assert message(lens, {:sync_synced, :all, "c", nil}) == {:sync_synced, :all, "c", nil}

      assert message(lens, {:sync_resync, :data_model_digest}) ==
               {:sync_resync, :data_model_digest}
    end
  end

  describe "computed_fields/2" do
    test "gives the members given to the tab a write sets, by the names it spells them by" do
      members = %{
        buddies: given_relationship({:related, :members, [], %{}}, [Module34]),
        buddy: given_relationship({:reference, :member_id}, Module34),
        level: given_attribute({:field, :score}, :integer)
      }

      assert computed_fields(giving!(members, []), Module39) ==
               %{
                 "buddy_id" => {{:reference, :member_id}, :id},
                 "level" => {{:field, :score}, :integer}
               }
    end

    test "gives an enum with a value renamed since or standing in for another, under the tab's name" do
      lens = giving!(%{}, attributes: [:state])
      entry = lens.types[Module39]

      enum_lens = fn values, old_name ->
        changed = %{entry | attributes: %{state: old_name}, enums: %{state: values}}

        put_in(lens.types[Module39], changed)
      end

      stand_in = {:labels, %{paused: :open}, {:field, :state}}

      assert computed_fields(enum_lens.(%{paused: :open}, :status), Module39) ==
               %{"status" => {stand_in, :enum}}

      # A value that took the name of one renamed and deleted since.
      assert %{"status" => {_stand_in, :enum}} =
               computed_fields(enum_lens.(%{open: :open}, :status), Module39)

      assert computed_fields(enum_lens.(%{paused: new_since()}, :status), Module39) == %{}
      assert computed_fields(enum_lens.(%{}, :status), Module39) == %{}
      assert computed_fields(enum_lens.(%{paused: :open}, new_since()), Module39) == %{}
    end

    test "gives none of a type new since" do
      lens = giving!(%{level: given_attribute({:field, :score}, :integer)}, [])

      assert computed_fields(put_in(lens.types[Module39].old, new_since()), Module39) == %{}
    end
  end

  describe "given_stand_ins/2" do
    test "gives the stand-ins of the members given to the tab, by their old names" do
      level = given_attribute({:field, :score}, :integer)
      buddy = given_relationship({:reference, :member_id}, Module34)
      lens = giving!(%{buddy: buddy, level: level}, [])

      assert given_stand_ins(lens, Module39) ==
               %{buddy: {:reference, :member_id}, level: {:field, :score}}
    end

    test "gives none for a type no member is given of or one new since" do
      lens = giving!(%{level: given_attribute({:field, :score}, :integer)}, [])

      assert given_stand_ins(lens, Module34) == %{}
      assert given_stand_ins(put_in(lens.types[Module39].old, new_since()), Module39) == %{}
    end
  end

  describe "given_values/2" do
    test "gives the values of the members given to the tab, by their old names" do
      assert given_values(reshaped_lens!(), member_row()) ==
               {:ok, %{buddy: @id_2, category: :visitor, fans: [], level: "12"}}
    end

    test "gives nothing for a row of a type no member is given of" do
      assert given_values(reshaped_lens!(), %Module34{}) == {:ok, %{}}
    end

    test "gives nothing for a row of a type new since" do
      lens = giving!(%{level: given_attribute({:field, :score}, :integer)}, attributes: [:score])
      new_type = put_in(lens.types[Module39].old, new_since())

      assert given_values(new_type, member_row(score: nil)) == {:ok, %{}}
    end

    test "has none for a row a stand-in has no value for" do
      level = given_attribute({:cast, :float, :integer, {:field, :score}}, :integer)
      lens = giving!(%{level: level}, attributes: [:score])

      assert given_values(lens, member_row(score: 2.0)) == {:ok, %{level: 2}}
      assert given_values(lens, member_row(score: 2.5)) == :none
    end

    test "has none for a row giving nil for a member the tab's model requires" do
      required = given_relationship({:reference, :member_id}, Module34)
      optional = given_relationship({:reference, :member_id}, Module34, optional: true)
      row = member_row(member_id: nil)

      assert given_values(giving!(%{buddy: required}, relationships: [:member]), row) == :none

      assert given_values(giving!(%{buddy: optional}, relationships: [:member]), row) ==
               {:ok, %{buddy: nil}}
    end

    test "has none for a row giving an enum value the tab's model lacks" do
      category = given_attribute({:field, :kind}, :enum, values: [:guest])
      lens = giving!(%{category: category}, attributes: [:kind])

      assert given_values(lens, member_row()) == {:ok, %{category: :guest}}
      assert given_values(lens, member_row(kind: :staff)) == :none
    end

    test "has none for a row holding a value new since in a member that's only renamed" do
      ops = [
        %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :staff, opts: []}
      ]

      lens = giving!(%{level: given_attribute({:field, :score}, :integer)}, [], ops)

      assert given_values(lens, member_row()) == {:ok, %{level: 12}}
      assert given_values(lens, member_row(kind: :staff)) == :none
    end
  end

  describe "given_revisions/2" do
    test "gives the highest revision of the fields each value is computed from" do
      assert given_revisions(reshaped_lens!(), member_row()) ==
               %{buddy: 6, category: 4, level: 5}
    end

    test "counts the fields of related rows" do
      lens = reading_lens!([{:city, :string, [], @place_city}])
      meta = %Metadata{revisions: %{place_id: 6}}
      place = %RelatedPlace{__meta__: %Metadata{revisions: %{city: 7}}, city: "Rome", id: @id_2}
      row = %RelatedTrip{__meta__: meta, id: @id_1, place: place, place_id: @id_2}

      assert given_revisions(lens, row) == %{city: 7}
    end

    test "gives none for a type no member is given of" do
      assert given_revisions(reshaped_lens!(), %Module34{}) == %{}
    end
  end

  describe "put_given/4" do
    test "a put carries every value under the old names, with its revision" do
      lens = reshaped_lens!()
      row = member_row()

      assert [%{data: data, op: :put_entity}] = sent(lens, Frame.put_entity(row, %{}), row)

      assert %{buddy_id: @id_2, category: "visitor", fans: [], level: "12"} = data
      assert data[:"$revisions"] == %{buddy_id: 6, category: 4, level: 5}

      for key <- [:"$given", :buddy, :kind, :member_id, :score], do: refute(is_map_key(data, key))
    end

    test "a patch carries the values computed from a field it carries" do
      row = member_row()

      assert [%{data: data, op: :patch_entity}] =
               sent(reshaped_lens!(), patch_delta(row, [:score]), row)

      assert data == %{"$revisions": %{level: 5}, level: "12"}
    end

    test "a patch of a to-one carries the one given for it, under its reference field" do
      row = member_row()

      assert [%{data: data}] = sent(reshaped_lens!(), patch_delta(row, [:member_id]), row)
      assert data == %{"$revisions": %{buddy_id: 6}, buddy_id: @id_2}
    end

    test "a patch carries the values read from related rows, whatever it carries" do
      lens =
        reading_lens!([
          {:city, :string, [], @place_city},
          {:title, :string, [optional: true], {:name, [:name]}}
        ])

      place = %RelatedPlace{__meta__: %Metadata{revisions: %{city: 7}}, city: "Rome", id: @id_2}
      meta = %Metadata{revisions: %{name: 4, open: 5, place_id: 6}}

      row = %RelatedTrip{
        __meta__: meta,
        id: @id_1,
        name: "Trip",
        open: true,
        place: place,
        place_id: @id_2
      }

      assert [%{data: data}] = sent(lens, patch_delta(row, [:open]), row)
      assert data == %{"$revisions": %{city: 7, open: 5}, city: "Rome", open: true}

      assert [%{data: data, op: :patch_entity}] = sent(lens, patch_delta(row, []), row)
      assert data == %{"$revisions": %{city: 7}, city: "Rome"}
    end

    test "a patch of no field a value is computed from carries none" do
      row = member_row()
      lens = giving!(%{level: given_attribute({:field, :score}, :integer)}, attributes: [:score])

      assert [%{data: data}] = sent(lens, patch_delta(row, [:kind]), row)
      assert data == %{"$revisions": %{kind: 4}, kind: "guest"}
    end

    test "a patch carries a value computed from server_updated_seq, whatever it carries" do
      lens = giving!(%{level: given_attribute({:field, :server_updated_seq}, :integer)}, [])
      row = member_row(server_updated_seq: 8)

      assert [%{data: data}] = sent(lens, patch_delta(row, [:kind]), row)
      assert data == %{"$revisions": %{kind: 4}, kind: "guest", level: 8}
    end

    test "a patch of verdicts alone carries no value" do
      row = member_row()
      verdicts = %{"read:ab" => true}

      assert [%{data: data}] = sent(reshaped_lens!(), patch_delta(row, [], verdicts), row)
      assert data == %{"$revisions": %{}, "$verdicts": verdicts}
    end

    test "a patch of a member new since, which no value is computed from, is dropped" do
      row = member_row()

      lens =
        giving!(%{level: given_attribute({:field, :score}, :integer)},
          attributes: [:kind, :score]
        )

      assert sent(lens, patch_delta(row, [:kind]), row) == []
    end

    test "a value computed from several fields takes their highest revision" do
      stand_in = {:when_nil, {:field, :member_id}, {:field, :score}}
      lens = giving!(%{level: given_attribute(stand_in, :string)}, attributes: [:score])
      row = member_row()

      assert [%{data: data}] = sent(lens, patch_delta(row, [:score]), row)
      assert data == %{"$revisions": %{level: 6}, level: @id_2}
    end

    test "a value computed from fields with no revision has none" do
      lens = giving!(%{level: given_attribute({:field, :created_at}, :datetime)}, [])
      row = member_row(created_at: ~U[2026-01-01 00:00:00.000000Z])

      assert [%{data: data}] = sent(lens, patch_delta(row, [:created_at]), row)
      assert data.level == data.created_at
      assert data[:"$revisions"] == %{}
    end

    test "a value goes out under a name a current member took since" do
      level = given_attribute({:cast, :integer, :string, {:field, :score}}, :string)
      lens = giving!(%{kind: level}, attributes: [:kind, :score])
      row = member_row()

      assert [%{data: data}] = sent(lens, patch_delta(row, [:kind, :score]), row)
      assert data == %{"$revisions": %{kind: 5}, kind: "12"}
    end

    test "a value is encoded as the tab's model types it" do
      number = 9_007_199_254_740_993
      lens = giving!(%{level: given_attribute({:field, :score}, :integer)}, attributes: [:score])
      row = member_row(score: number)

      assert [%{data: %{level: "9007199254740993"}}] =
               sent(lens, patch_delta(row, [:score]), row)
    end
  end

  describe "reads_related?/2" do
    test "is true for a type given a value read from related rows" do
      for {type, term} <- [string: @place_city, integer: @tag_count, string: @item_kind] do
        lens =
          reading_lens!([
            {:other, type, [optional: true], term},
            {:title, :string, [optional: true], {:name, [:name]}}
          ])

        assert reads_related?(lens, RelatedTrip)
        refute reads_related?(lens, RelatedPlace)
      end
    end

    test "is false for a type whose values are computed from the row itself" do
      refute reads_related?(reshaped_lens!(), Module39)
      refute reads_related?(reshaped_lens!(), Module34)
    end
  end

  describe "reads_related_set?/2" do
    defp reads_set?(type \\ :string, term) do
      lens = reading_lens!([{:other, type, [optional: true], term}])

      reads_related_set?(lens, RelatedTrip)
    end

    test "is true for a value read from a to-many or from the rows pointing at the row" do
      assert reads_set?(:integer, @tag_count)
      assert reads_set?(@item_kind)
      assert reads_set?(:integer, {:count, {:relationship, [:parent, :tags]}})
      assert reads_related_set?(widened_tag!([]), RelatedTrip)
    end

    test "is false for values read through to-ones" do
      refute reads_set?(@place_city)
      refute reads_set?(@place_region)
      refute reads_related_set?(reshaped_lens!(), Module39)
    end
  end

  describe "related_paths/1" do
    test "tells what the values given to the tab are read from, by entity type" do
      lens =
        reading_lens!([
          {:city, :string, [], @place_city},
          {:kind, :string, [optional: true], @item_kind},
          {:tag_count, :integer, [], @tag_count}
        ])

      assert related_paths(lens) == %{
               RelatedTrip => [
                 {[:place], RelatedPlace, [:city]},
                 {[:tags], RelatedTag, []},
                 {[{RelatedItem, :trip}], RelatedItem, [:kind]}
               ]
             }
    end

    test "is equal for lenses reading the same" do
      city = {:city, :string, [], @place_city}
      tag_count = {:tag_count, :integer, [], @tag_count}
      town = {:town, :string, [optional: true], @place_city}

      lens = reading_lens!([city, tag_count])
      assert related_paths(reading_lens!([tag_count, town, city])) == related_paths(lens)
    end

    test "is empty when every value is computed from the row itself" do
      assert related_paths(reshaped_lens!()) == %{}
      assert related_paths(%Lens{}) == %{}
    end
  end

  describe "hides_past_clauses?/2" do
    test "a type can when a stand-in may have no value for a row" do
      partial_cast = given_attribute({:cast, :string, :integer, {:field, :score}}, :integer)
      exact_cast = given_attribute({:cast, :integer, :string, {:field, :score}}, :string)

      lens = giving!(%{level: partial_cast}, attributes: [:score])
      assert hides_past_clauses?(lens, Module39)
      refute hides_past_clauses?(lens, Module34)

      refute hides_past_clauses?(giving!(%{level: exact_cast}, attributes: [:score]), Module39)
    end

    test "a type can when nil for a member the tab requires comes of more than a field" do
      bare = {:reference, :member_id}

      for {stand_in, opts, expected} <- [
            {bare, [], false},
            {{:labels, %{}, bare}, [], true},
            {{:labels, %{}, bare}, [optional: true], false}
          ] do
        given = %{buddy: given_relationship(stand_in, Module34, opts)}
        lens = giving!(given, relationships: [:member])

        assert hides_past_clauses?(lens, Module39) == expected
      end
    end

    test "a type can for a to-one turned into a to-many, unless the tab takes all it gives" do
      for {opts, changes, expected} <- [
            {[optional: true], [], true},
            {[optional: true], [old_clients_get: nil], false},
            {[optional: true], [old_clients_get: @id_1], false},
            {[], [], true},
            {[], [old_clients_get: @id_1], true}
          ] do
        lens = widened_tag!(opts, changes)

        assert hides_past_clauses?(lens, RelatedTrip) == expected
        assert withholds?(lens, RelatedTrip) == expected
        assert required_fields(lens, RelatedTrip) == []
      end
    end

    test "a type can't for what a clause can say" do
      lens =
        lens!([
          %{
            op: :add_enum_value,
            entity_type: Module39,
            attribute: :kind,
            value: :staff,
            opts: []
          },
          %{op: :create_role, role: GlobalRole, opts: []}
        ])

      for lens <- [lens, optional_member!()], type <- [Module39, RoleGrant] do
        refute hides_past_clauses?(lens, type)
      end
    end
  end

  describe "required_fields/2" do
    test "tells the fields of members turned optional, with nothing in their place" do
      assert required_fields(optional_member!(), Module39) == [:member_id]
      assert required_fields(optional_member!(old_clients_get: @id_1), Module39) == []
    end

    test "tells the fields read as they are for a required member and optional now" do
      given = %{
        buddy: given_relationship({:reference, :member_id}, Module34),
        friend: given_relationship({:reference, :member_id}, Module34),
        level: given_attribute({:field, :score}, :integer)
      }

      lens = giving!(given, attributes: [:score], relationships: [:member])

      assert required_fields(lens, Module39) == [:member_id]
      assert required_fields(lens, Module34) == []
    end

    test "tells no field of an optional member, nor one a stand-in does more than read" do
      stand_in = {:labels, %{}, {:reference, :member_id}}

      given = %{
        buddy: given_relationship({:reference, :member_id}, Module34, optional: true),
        friend: given_relationship(stand_in, Module34)
      }

      assert required_fields(giving!(given, relationships: [:member]), Module39) == []
    end
  end

  describe "servable?/2" do
    test "a row holding nil in a member turned optional isn't servable without an option" do
      lens = optional_member!()

      assert servable?(lens, member_row())
      refute servable?(lens, member_row(member_id: nil))

      given = optional_member!(old_clients_get: @id_1)

      assert given_values(given, member_row(member_id: nil)) == {:ok, %{member: @id_1}}
    end

    test "a row a given member has no value for isn't servable" do
      buddy = given_relationship({:reference, :member_id}, Module34)
      lens = giving!(%{buddy: buddy}, relationships: [:member])

      assert servable?(lens, member_row())
      refute servable?(lens, member_row(member_id: nil))
    end

    test "a row holding an enum value new since isn't servable" do
      lens =
        lens!([
          %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :staff, opts: []}
        ])

      refute servable?(lens, %Module39{kind: :staff})
      assert servable?(lens, %Module39{kind: :guest})
      assert servable?(lens, %Module39{kind: nil})
      assert servable?(lens, %Module34{})
    end

    test "a row holding an enum value old clients get as an older one is servable" do
      op = %{
        op: :add_enum_value,
        entity_type: Module39,
        attribute: :kind,
        value: :staff,
        opts: [old_clients_get: :guest]
      }

      lens = lens!([op])

      assert servable?(lens, %Module39{kind: :staff})
      refute withholds?(lens, Module39)
      assert new_enum_values(lens, Module39) == %{}
    end

    test "a row holding an enum value named new that the tab has is servable" do
      lens =
        lens!([
          %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :staff, opts: []}
        ])

      assert servable?(lens, %Module39{kind: :new})
    end

    test "a row holding an enum value renamed away from new is servable, and told under new" do
      lens =
        lens!([
          %{
            op: :rename_enum_value,
            entity_type: Module39,
            attribute: :kind,
            from: :new,
            to: :guest
          }
        ])

      assert servable?(lens, %Module39{kind: :guest})

      put = %{
        data: %{id: @id_1, kind: "guest"},
        id: @id_1,
        op: :put_entity,
        type: label(Module39)
      }

      assert deltas(resolve(lens, @entity_types), [put]) == [
               %{put | data: %{id: @id_1, kind: "new"}}
             ]
    end

    test "a row of an enum attribute new since is servable, since the attribute is left out" do
      lens =
        lens!([
          %{
            op: :add_attribute,
            entity_type: Module39,
            name: :kind,
            type: :enum,
            opts: [values: [:a]]
          },
          %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :staff, opts: []}
        ])

      assert servable?(lens, %Module39{kind: :staff})
    end

    test "a grant naming an entity type or a role new since isn't servable" do
      lens =
        lens!([
          %{op: :add_role, entity_type: Module39, name: :guide, opts: []},
          %{op: :create_entity_type, entity_type: Module30},
          %{op: :create_role, role: MyApp.Roles.Auditor, opts: []}
        ])

      refute servable?(lens, %RoleGrant{entity_type: Module39, role: :guide})
      refute servable?(lens, %RoleGrant{entity_type: Module30, role: :owner})
      refute servable?(lens, %RoleGrant{entity_type: nil, role: MyApp.Roles.Auditor})
      assert servable?(lens, %RoleGrant{entity_type: Module39, role: :owner})
      assert servable?(lens, %RoleGrant{entity_type: nil, role: MyApp.Roles.Admin})
    end
  end

  describe "withholds?/2" do
    test "a type with a member turned optional can, unless something stands in for nil" do
      assert withholds?(optional_member!(), Module39)
      refute withholds?(optional_member!(), Module34)
      refute withholds?(optional_member!(old_clients_get: @id_1), Module39)
    end

    test "a type can hold rows a stand-in has no value for" do
      partial_cast = given_attribute({:cast, :string, :integer, {:field, :score}}, :integer)
      exact_cast = given_attribute({:cast, :integer, :string, {:field, :score}}, :string)
      new_label = {:labels, %{staff: new_since()}, {:field, :kind}}
      category = given_attribute(new_label, :enum, values: [:guest])

      assert withholds?(giving!(%{level: partial_cast}, attributes: [:score]), Module39)
      refute withholds?(giving!(%{level: exact_cast}, attributes: [:score]), Module39)
      assert withholds?(giving!(%{category: category}, attributes: [:kind]), Module39)
    end

    test "a type can hold rows giving nil for a member only when the tab's model requires it" do
      required = given_relationship({:reference, :member_id}, Module34)
      optional = given_relationship({:reference, :member_id}, Module34, optional: true)
      level = given_attribute({:field, :score}, :integer)

      assert withholds?(giving!(%{buddy: required}, relationships: [:member]), Module39)
      refute withholds?(giving!(%{buddy: optional}, relationships: [:member]), Module39)

      # `score` is never nil.
      refute withholds?(giving!(%{level: level}, attributes: [:score]), Module39)
    end

    test "a type given a value read from related rows can, unless it's one every set has" do
      member = fn opts, type, term -> reading_lens!([{:member, type, opts, term}]) end

      # The related row can be one the user may not read.
      assert withholds?(member.([optional: true], :string, @place_city), RelatedTrip)

      # The set can be empty.
      assert withholds?(member.([], :string, @item_kind), RelatedTrip)
      refute withholds?(member.([optional: true], :string, @item_kind), RelatedTrip)
      refute withholds?(member.([], :integer, @tag_count), RelatedTrip)
    end

    test "a type with an enum value new since can hold rows the tab is kept from" do
      lens =
        lens!([
          %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :staff, opts: []}
        ])

      assert withholds?(lens, Module39)
      refute withholds?(lens, Module34)
      refute withholds?(lens, RoleGrant)
    end

    test "a type's enum values new since keep nothing from the tab when it never gets them" do
      new_attribute = [
        %{
          op: :add_attribute,
          entity_type: Module39,
          name: :kind,
          type: :enum,
          opts: [values: [:a]]
        },
        %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :staff, opts: []}
      ]

      new_type = [
        %{op: :create_entity_type, entity_type: Module39},
        %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :staff, opts: []}
      ]

      refute withholds?(lens!(new_attribute), Module39)
      refute withholds?(lens!(new_type), Module39)
    end

    test "a server-only attribute's values new since keep nothing from the tab" do
      # Module21's `balance` is server-only. The lens takes the ops as they come, so a value added
      # to it stands for one added to a server-only enum attribute, which the tab is never sent.
      lens =
        lens!([
          %{op: :add_enum_value, entity_type: Module21, attribute: :balance, value: :x, opts: []}
        ])

      refute withholds?(lens, Module21)
      assert servable?(lens, %Module21{balance: :x})
    end

    test "grants can be kept from the tab once a role or an entity type is new" do
      refute withholds?(
               lens!([%{op: :rename_role, entity_type: Module39, from: :a, to: :b}]),
               RoleGrant
             )

      assert withholds?(
               lens!([%{op: :add_role, entity_type: Module39, name: :guide, opts: []}]),
               RoleGrant
             )

      assert withholds?(
               lens!([%{op: :create_role, role: MyApp.Roles.Auditor, opts: []}]),
               RoleGrant
             )

      assert withholds?(lens!([%{op: :create_entity_type, entity_type: Module30}]), RoleGrant)
    end
  end

  describe "new_enum_values/2" do
    test "tells the values new since by attribute, without those renamed" do
      lens =
        lens!([
          %{
            op: :add_enum_value,
            entity_type: Module39,
            attribute: :kind,
            value: :staff,
            opts: []
          },
          %{
            op: :add_enum_value,
            entity_type: Module39,
            attribute: :kind,
            value: :coach,
            opts: []
          },
          %{
            op: :rename_enum_value,
            entity_type: Module39,
            attribute: :kind,
            from: :a,
            to: :guest
          },
          %{op: :rename_enum_value, entity_type: Module39, attribute: :size, from: :b, to: :large}
        ])

      assert new_enum_values(lens, Module39) == %{kind: [:coach, :staff]}
      assert new_enum_values(lens, Module34) == %{}
    end

    test "tells a value added and then renamed under its current name" do
      lens =
        lens!([
          %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :crew, opts: []},
          %{
            op: :rename_enum_value,
            entity_type: Module39,
            attribute: :kind,
            from: :crew,
            to: :staff
          }
        ])

      assert new_enum_values(lens, Module39) == %{kind: [:staff]}
    end

    test "tells no value of an attribute the tab is never sent" do
      new_attribute = [
        %{
          op: :add_attribute,
          entity_type: Module39,
          name: :kind,
          type: :enum,
          opts: [values: [:a]]
        },
        %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :staff, opts: []}
      ]

      # Module21's `balance` is server-only.
      server_only = [
        %{op: :add_enum_value, entity_type: Module21, attribute: :balance, value: :x, opts: []}
      ]

      assert new_enum_values(lens!(new_attribute), Module39) == %{}
      assert new_enum_values(lens!(server_only), Module21) == %{}
    end
  end

  describe "new_grant_values/1" do
    test "tells the entity types and the roles new since, without those renamed" do
      lens =
        lens!([
          %{op: :create_entity_type, entity_type: Module30},
          %{op: :add_role, entity_type: Module30, name: :owner, opts: []},
          %{op: :rename_entity_type, from: @trip, to: Module34},
          %{op: :add_role, entity_type: Module39, name: :guide, opts: []},
          %{op: :add_role, entity_type: Module39, name: :coach, opts: []},
          %{op: :rename_role, entity_type: Module39, from: :a, to: :b},
          %{op: :create_role, role: @staff, opts: []},
          %{op: :rename_role, from: MyApp.Roles.Boss, to: @admin}
        ])

      assert new_grant_values(lens) == %{
               entity_types: [Module30],
               roles: %{nil => [@staff], Module39 => [:coach, :guide]}
             }
    end

    test "tells nothing when nothing is new" do
      assert new_grant_values(lens!([])) == %{entity_types: [], roles: %{}}
    end
  end

  describe "servable_members/3" do
    test "a set leaves out the rows the tab is kept from" do
      lens =
        lens!([
          %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :staff, opts: []}
        ])

      staff = %Module39{id: @id_1, kind: :staff}
      guest = %Module39{id: @id_2, kind: :guest}

      # Module40's `players` holds Module39 rows.
      row = %Module40{players: [staff, guest]}

      assert servable_members(lens, row, &servable?(lens, &1)) == %Module40{players: [guest]}
    end

    test "a set keeps the rows the given function is true for" do
      lens = lens!([])

      player_1 = %Module39{id: @id_1, kind: :guest}
      player_2 = %Module39{id: @id_2, kind: :guest}
      row = %Module40{players: [player_1, player_2]}

      assert Enum.all?(row.players, &servable?(lens, &1))
      assert servable_members(lens, row, &(&1 == player_2)) == %Module40{players: [player_2]}
      assert servable_members(lens, row, fn _player -> false end) == %Module40{players: []}
    end

    test "a set new since is left empty" do
      lens =
        lens!([
          %{
            op: :add_relationship,
            entity_type: Module40,
            name: :players,
            type: [Module39],
            opts: []
          }
        ])

      row = %Module40{players: [%Module39{id: @id_1, kind: :guest}]}

      assert servable_members(lens, row, &servable?(lens, &1)) == %Module40{players: []}
    end

    test "an inverse of a to-many new since is left empty" do
      lens =
        lens!([
          %{
            op: :add_relationship,
            entity_type: PolicyTask,
            name: :tags,
            type: [PolicyTag],
            opts: []
          }
        ])

      # Module21's `tasks` is the inverse of Module20's `tags`.
      row = %PolicyTag{tasks: [%PolicyTask{id: @id_1}]}

      assert servable_members(lens, row, &servable?(lens, &1)) == %PolicyTag{tasks: []}
    end

    test "an inverse whose name the tab has for a renamed to-many is left empty" do
      lens =
        lens!([
          %{op: :rename_relationship, entity_type: Module30, from: :followers, to: :follows}
        ])

      follow = %Module30{id: @id_2}
      row = %Module30{followers: [%Module30{id: @id_1}], follows: [follow]}

      assert servable_members(lens, row, &servable?(lens, &1)) == %Module30{
               followers: [],
               follows: [follow]
             }
    end

    test "an inverse whose name the tab has for a deleted to-many is left empty" do
      built = lens!([%{op: :add_role, entity_type: Module30, name: :viewer, opts: []}])
      given = %{followers: given_relationship({:constant, []}, [Module30])}
      lens = put_in(built.types[Module30].given, given)
      follow = %Module30{id: @id_2}
      row = %Module30{followers: [%Module30{id: @id_1}], follows: [follow]}

      assert servable_members(lens, row, &servable?(lens, &1)) == %Module30{
               followers: [],
               follows: [follow]
             }
    end

    test "a set not read with the row is left as it is" do
      lens =
        lens!([
          %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :staff, opts: []}
        ])

      assert servable_members(lens, %Module40{}, &servable?(lens, &1)) == %Module40{}
    end
  end

  describe "reordered_enums/1" do
    @reorder_priority %{
      op: :reorder_enum_values,
      entity_type: Module24,
      attribute: :priority,
      values: [:low, :medium, :high]
    }

    # The enums told for a tab that has the given values of each enum the tests change.
    defp reordered_enums_of(ops, old_values) do
      opts = [optional: true, values: old_values]

      definitions = %{
        attributes: [{:level, :enum, opts}, {:priority, :enum, opts}],
        relationships: [],
        roles: [],
        uniques: []
      }

      ops
      |> lens!(%{@model | entity_types: %{Module17 => definitions, Module24 => definitions}})
      |> reordered_enums()
      |> Enum.sort()
    end

    defp priority_op(kind, fields),
      do: Enum.into(fields, %{op: kind, entity_type: Module24, attribute: :priority})

    test "tells the enums whose values were reordered, on every entity type" do
      ops = [
        @reorder_priority,
        %{@reorder_priority | attribute: :level},
        %{@reorder_priority | entity_type: Module17}
      ]

      assert reordered_enums_of(ops, [:high, :medium, :low]) ==
               [{Module17, :priority}, {Module24, :level}, {Module24, :priority}]
    end

    test "tells none without a reorder, or once the attribute is deleted" do
      delete = %{
        op: :delete_attribute,
        entity_type: Module24,
        line: 1,
        name: :priority,
        opts: [old_clients_get: :low]
      }

      assert reordered_enums_of([], [:low, :medium, :high]) == []
      assert reordered_enums_of([@reorder_priority, delete], [:high, :medium, :low]) == []
    end

    test "tells none whose order a later file took back, also with a value renamed or added since" do
      reorder = %{@reorder_priority | values: [:high, :medium, :low]}

      assert reordered_enums_of([reorder, @reorder_priority], [:low, :medium, :high]) == []

      ops = [
        priority_op(:reorder_enum_values, values: [:top, :low]),
        priority_op(:reorder_enum_values, values: [:low, :top]),
        priority_op(:rename_enum_value, from: :top, to: :high),
        priority_op(:add_enum_value, opts: [after: :low], value: :medium)
      ]

      assert reordered_enums_of(ops, [:low, :top]) == []
    end

    test "tells an enum by where an added value stands that took a deleted one's name" do
      ops = [
        priority_op(:add_enum_value, opts: [after: :low, old_clients_get: :mid], value: :medium),
        priority_op(:delete_enum_value, value: :mid)
      ]

      assert reordered_enums_of(ops, [:low, :mid, :high]) == []
      assert reordered_enums_of(ops, [:mid, :low, :high]) == [{Module24, :priority}]
    end

    test "leaves out the place of a value deleted since" do
      ops = [
        priority_op(:reorder_enum_values, values: [:low, :medium, :none, :high]),
        priority_op(:delete_enum_value, value: :none)
      ]

      assert reordered_enums_of(ops, [:none, :low, :medium, :high]) == []
      assert reordered_enums_of(ops, [:none, :high, :medium, :low]) == [{Module24, :priority}]
    end
  end

  describe "replaced_fields/1" do
    test "tells the fields new since that a member given to the tab is computed from" do
      given = %{
        level: given_attribute({:cast, :string, :integer, {:field, :score}}, :integer),
        rank: given_attribute({:constant, 1}, :integer),
        stars: given_attribute({:field, :score}, :string)
      }

      lens = giving!(given, attributes: [:rating, :score])

      assert replaced_fields(lens) == [{Module39, :score}]
    end

    test "tells the reference field of a to-one" do
      given = %{owner: given_relationship({:reference, :member_id}, Module34)}
      lens = giving!(given, relationships: [:member])

      assert replaced_fields(lens) == [{Module39, :member_id}]
    end

    test "tells the field of a member given as it was, whatever that's computed from" do
      model = trip_model([{:position, :integer, []}, {:rank, :integer, []}])

      for value <- [0, name(:position)] do
        lens = lens!([update(:rank, old_clients_get: value, type: :string)], model)

        assert replaced_fields(lens) == [{@trip, :rank}]
      end
    end

    test "follows the field through renames, and forgets it once it's deleted" do
      model = trip_model([{:rank, :integer, []}], [{:owner, @stop, []}])

      ops = [
        update(:rank, old_clients_get: 0, type: :string),
        update_relationship(:owner, old_clients_get: @id_1, optional: true),
        rename(:rank, :level),
        trip_op(:rename_relationship, from: :owner, to: :trip),
        %{op: :rename_entity_type, from: @trip, to: RelatedItem}
      ]

      replaced =
        ops
        |> lens!(model)
        |> replaced_fields()

      assert Enum.sort(replaced) == [{RelatedItem, :level}, {RelatedItem, :trip_id}]

      # Another attribute and to-one take the names.
      again = [
        update(:rank, old_clients_get: 0, type: :string),
        update_relationship(:owner, old_clients_get: @id_1, optional: true),
        delete(:rank, 0),
        delete_relationship(:owner, @id_1),
        add(:rank, :integer),
        trip_op(:add_relationship, name: :owner, opts: [], type: @stop),
        trip_op(:rename_relationship, from: :owner, to: :trip),
        %{op: :rename_entity_type, from: @trip, to: RelatedItem}
      ]

      assert again
             |> lens!(model)
             |> replaced_fields() == []
    end

    test "tells the fields new since of the related rows a given member is read from" do
      lens =
        reading_lens!([
          {:city, :string, [], @place_region},
          {:kind, :string, [optional: true], @item_kind}
        ])

      assert replaced_fields(lens) == []

      untouched = Map.merge(lens.types[RelatedTrip], %{given: %{}, old: nil})
      type = &Map.merge(untouched, Map.put(&2, :old, &1))

      types = %{
        RelatedItem => type.(RelatedItem, %{relationships: %{trip: new_since()}}),
        RelatedPlace => type.(RelatedPlace, %{attributes: %{open: new_since()}}),
        RelatedRegion => type.(new_since(), %{})
      }

      replaced = replaced_fields(%{lens | types: Map.merge(lens.types, types)})

      assert Enum.sort(replaced) == [{RelatedRegion, :name}, {RelatedItem, :trip_id}]
    end

    test "tells a to-many that was a to-one by its own name, not a reference field" do
      assert replaced_fields(widened_tag!([])) == [{RelatedTrip, :tags}]
    end

    test "tells a to-many new since that a given member is read from" do
      lens = reading_lens!([{:tag_count, :integer, [], @tag_count}])
      assert replaced_fields(lens) == []

      entry = %{lens.types[RelatedTrip] | relationships: %{tags: new_since()}}
      types = Map.put(lens.types, RelatedTrip, entry)

      assert replaced_fields(%{lens | types: types}) == [{RelatedTrip, :tags}]
    end

    test "leaves out an attribute called as the reference of a to-many new since" do
      trip_entry = %{
        attributes: [{:code, :string, []}, {:tags_id, :string, []}],
        relationships: [],
        roles: [],
        uniques: []
      }

      item_entry = %{
        trip_entry
        | attributes: [{:code, :string, [optional: true]}],
          relationships: [{:trip, RelatedTrip, []}]
      }

      tag_entry = %{trip_entry | attributes: []}

      entities = %{RelatedItem => item_entry, RelatedTag => tag_entry, RelatedTrip => trip_entry}
      model = %{@model | entity_types: entities}

      add = %{
        op: :add_relationship,
        entity_type: RelatedTrip,
        name: :tags,
        opts: [],
        type: [RelatedTag]
      }

      for {entity_type, path} <- [{RelatedTrip, [:tags_id]}, {RelatedItem, [:trip, :tags_id]}] do
        delete = %{
          op: :delete_attribute,
          entity_type: entity_type,
          line: 3,
          name: :code,
          opts: [old_clients_get: expression({:name, path})]
        }

        lens = lens!([delete, add], model)

        assert %{code: _given} = lens.types[entity_type].given
        assert replaced_fields(lens) == []
      end
    end

    test "leaves out an attribute called as the reference of a to-one given as it was, then widened" do
      entry = %{
        attributes: [{:tags_id, :string, []}],
        relationships: [{:tag, RelatedTag, []}],
        roles: [],
        uniques: []
      }

      tag_entry = %{entry | attributes: [], relationships: []}
      model = %{@model | entity_types: %{RelatedTag => tag_entry, RelatedTrip => entry}}
      update = %{op: :update_relationship, entity_type: RelatedTrip, line: 3, name: :tag}

      ops = [
        Map.put(update, :changes, optional: true, old_clients_get: @id_1),
        Map.put(update, :changes, type: [RelatedTag]),
        %{op: :rename_relationship, entity_type: RelatedTrip, from: :tag, to: :tags}
      ]

      assert ops
             |> lens!(model)
             |> replaced_fields() == [{RelatedTrip, :tags}]
    end

    test "leaves out a field the tab is sent too" do
      given = %{level: given_attribute({:field, :score}, :integer)}

      assert replaced_fields(giving!(given, attributes: [:rating])) == []
      assert replaced_fields(lens!([])) == []
    end
  end

  describe "shared_enums/1" do
    test "tells the enums with a value that goes out as an older one" do
      add_value = trip_op(:add_enum_value, attribute: :kind, opts: [], value: :bus)
      add_paused = add_value_as(:paused, :open)

      shared = lens!([add_value, add_paused])
      assert shared_enums(shared) == [{@trip, :status}]

      deleted = lens!([add_value, add_paused, delete_value(:paused)])
      assert shared_enums(deleted) == []
    end
  end

  describe "stand_in/3" do
    test "tells the one of a member given to the tab" do
      stand_in = {:field, :score}
      lens = giving!(%{level: given_attribute(stand_in, :integer)}, attributes: [:score])

      assert stand_in(lens, Module39, :level) == stand_in
    end

    test "tells the current attribute the tab has under another name, or the same one" do
      lens = lens!([rename(:title, :name)])

      assert stand_in(lens, @trip, :title) == {:field, :name}
      assert stand_in(lens, @trip, :notes) == {:field, :notes}
      assert stand_in(lens, @stop, :title) == {:field, :title}
    end

    test "tells the labels of an enum's changed values" do
      add_value = trip_op(:add_enum_value, attribute: :status, opts: [], value: :stuck)

      lens =
        lens!([
          add_value,
          add_value_as(:paused, :open),
          rename_value(:closed, :done),
          rename(:status, :state)
        ])

      assert stand_in(lens, @trip, :status) ==
               {:labels, %{done: :closed, paused: :open, stuck: new_since()}, {:field, :state}}
    end
  end

  describe "for_digest/3" do
    # Three files: the first creates Module39 with `points`, the second renames it to `score`, the
    # third renames it back, so the first and the third record one digest.
    defp history(overrides \\ %{}) do
      migrations = [
        %{
          ops: [
            %{op: :create_entity_type, entity_type: Module39},
            %{op: :add_attribute, entity_type: Module39, name: :points, type: :integer, opts: []}
          ],
          version: "20260101000000000"
        },
        %{
          ops: [%{op: :rename_attribute, entity_type: Module39, from: :points, to: :score}],
          version: "20260102000000000"
        },
        %{
          ops: [%{op: :rename_attribute, entity_type: Module39, from: :score, to: :points}],
          version: "20260103000000000"
        },
        %{
          ops: [%{op: :rename_attribute, entity_type: Module39, from: :points, to: :score}],
          version: "20260104000000000"
        }
      ]

      recorded = %{
        "20260101000000000" => "h1",
        "20260102000000000" => "h2",
        "20260103000000000" => "h1",
        "20260104000000000" => "h2"
      }

      overrides
      |> Map.get(:recorded, recorded)
      |> history(Map.get(overrides, :migrations, migrations))
    end

    # The client digest a bundle built at the given version sends, of the digest the table records
    # for it (see `Hologram.Migration.History.client_digest/2`).
    defp at(history, version) do
      versions =
        for migration <- history.migrations, migration.version <= version, do: migration.version

      history.recorded
      |> Map.fetch!(version)
      |> History.client_digest(versions)
    end

    # The history with the given digest standing for several points, the latest first. No client
    # digest does, but a lens is served from such points only when they agree.
    defp standing(history, digest, versions), do: put_in(history.positions[digest], versions)

    test "serves a point through a lens of the files after it" do
      history = history()

      assert {:ok, lens} = for_digest(at(history, "20260103000000000"), history, @entity_types)

      assert old_attribute(lens, Module39, :score) == :points
      assert current_type(lens, label(Module39)) == Module39
    end

    test "serves the latest point, with no file after it, through a lens that changes nothing" do
      history = history()

      assert {:ok, lens} = for_digest(at(history, "20260104000000000"), history, @entity_types)

      assert old_attribute(lens, Module39, :score) == :score
      assert old_type(lens, Module39) == Module39
    end

    # The second file swaps `points` and `score` through a temporary name, so the first two points
    # record one data model digest with each value under the other's name.
    test "serves each point of a swap through a temporary name through its own lens" do
      migrations = [
        %{
          ops: [
            %{op: :create_entity_type, entity_type: Module39},
            %{op: :add_attribute, entity_type: Module39, name: :points, type: :integer, opts: []},
            %{op: :add_attribute, entity_type: Module39, name: :score, type: :integer, opts: []}
          ],
          version: "20260101000000000"
        },
        %{
          ops: [
            %{op: :rename_attribute, entity_type: Module39, from: :points, to: :tmp},
            %{op: :rename_attribute, entity_type: Module39, from: :score, to: :points},
            %{op: :rename_attribute, entity_type: Module39, from: :tmp, to: :score}
          ],
          version: "20260102000000000"
        },
        %{
          ops: [
            %{
              op: :add_attribute,
              entity_type: Module39,
              name: :bonus,
              type: :integer,
              opts: [optional: true]
            }
          ],
          version: "20260103000000000"
        }
      ]

      recorded = %{
        "20260101000000000" => "h1",
        "20260102000000000" => "h1",
        "20260103000000000" => "h3"
      }

      history = history(recorded, migrations)

      assert {:ok, swapped} = for_digest(at(history, "20260101000000000"), history, @entity_types)
      assert old_attribute(swapped, Module39, :points) == :score
      assert old_attribute(swapped, Module39, :score) == :points

      assert {:ok, lens} = for_digest(at(history, "20260102000000000"), history, @entity_types)
      assert old_attribute(lens, Module39, :points) == :points
      assert old_attribute(lens, Module39, :score) == :score
    end

    # The second file reorders the values and the third puts them back, so the first and the third
    # record one digest, and only the first has reorders after it.
    test "serves a digest whose points differ only in the reorders after them" do
      reorder = %{
        op: :reorder_enum_values,
        entity_type: Module39,
        attribute: :status,
        values: [:done, :draft]
      }

      migrations = [
        %{
          ops: [
            %{op: :create_entity_type, entity_type: Module39},
            %{
              op: :add_attribute,
              entity_type: Module39,
              name: :status,
              type: :enum,
              opts: [values: [:draft, :done]]
            }
          ],
          version: "20260101000000000"
        },
        %{ops: [reorder], version: "20260102000000000"},
        %{ops: [%{reorder | values: [:draft, :done]}], version: "20260103000000000"}
      ]

      recorded = %{
        "20260101000000000" => "h1",
        "20260102000000000" => "h2",
        "20260103000000000" => "h1"
      }

      history = history(recorded, migrations)

      assert {:ok, lens} =
               history
               |> standing("h1", ["20260103000000000", "20260101000000000"])
               |> then(&for_digest("h1", &1, @entity_types))

      refute reordered?(lens, Module39, :status)

      assert {:ok, reordered_lens} =
               for_digest(at(history, "20260102000000000"), history, @entity_types)

      assert reordered?(reordered_lens, Module39, :status)
    end

    # The second file adds a value old clients get as an older one and the third deletes it, so the
    # first and the third record one digest.
    test "serves a digest whose points differ only in a value added and deleted after the first" do
      add_value = %{
        op: :add_enum_value,
        attribute: :kind,
        entity_type: Module39,
        opts: [old_clients_get: :guest],
        value: :staff
      }

      delete_value = %{
        op: :delete_enum_value,
        attribute: :kind,
        entity_type: Module39,
        value: :staff
      }

      kind = %{
        op: :add_attribute,
        entity_type: Module39,
        name: :kind,
        opts: [values: [:guest]],
        type: :enum
      }

      migrations = [
        %{
          ops: [%{op: :create_entity_type, entity_type: Module39}, kind],
          version: "20260101000000000"
        },
        %{ops: [add_value], version: "20260102000000000"},
        %{ops: [delete_value], version: "20260103000000000"},
        %{ops: [add_value], version: "20260104000000000"}
      ]

      recorded = %{
        "20260101000000000" => "h1",
        "20260102000000000" => "h2",
        "20260103000000000" => "h1",
        "20260104000000000" => "h2"
      }

      history =
        standing(history(recorded, migrations), "h1", ["20260103000000000", "20260101000000000"])

      assert {:ok, lens} = for_digest("h1", history, @entity_types)
      assert old_enum_value(lens, Module39, :kind, :staff) == :guest
    end

    # The type the second file deletes, the third creates again: the first and the third record one
    # digest, but only a tab of the first has rows of the deleted type.
    test "serves nothing for a digest whose points differ by a type deleted and created again" do
      create = %{op: :create_entity_type, entity_type: Module39}
      delete = %{op: :delete_entity_type, entity_type: Module39, opts: [old_clients_get: []]}

      migrations = [
        %{ops: [create], version: "20260101000000000"},
        %{ops: [delete], version: "20260102000000000"},
        %{ops: [create], version: "20260103000000000"},
        %{ops: [delete], version: "20260104000000000"}
      ]

      recorded = %{
        "20260101000000000" => "h1",
        "20260102000000000" => "h2",
        "20260103000000000" => "h1",
        "20260104000000000" => "h2"
      }

      # Both points have the type deleted after them.
      points = ["20260103000000000", "20260101000000000"]

      assert {:ok, %Lens{deleted_types: [Module39]}} =
               for_digest(
                 "h1",
                 standing(history(recorded, migrations), "h1", points),
                 @entity_types
               )

      kept =
        recorded
        |> Map.delete("20260104000000000")
        |> history(Enum.take(migrations, 3))
        |> standing("h1", points)

      assert for_digest("h1", kept, @entity_types) == :error
    end

    # The attribute the second file deletes, the third adds again: the first and the third record
    # one digest, but only the third is servable.
    test "serves nothing for a digest one of whose points is unservable" do
      readding = [
        %{
          ops: [
            %{op: :create_entity_type, entity_type: Module39},
            %{
              op: :add_attribute,
              entity_type: Module39,
              name: :points,
              type: :integer,
              opts: [optional: true]
            }
          ],
          version: "20260101000000000"
        },
        %{
          ops: [%{op: :delete_attribute, entity_type: Module39, name: :points}],
          version: "20260102000000000"
        },
        %{
          ops: [
            %{
              op: :add_attribute,
              entity_type: Module39,
              name: :points,
              type: :integer,
              opts: [optional: true]
            }
          ],
          version: "20260103000000000"
        }
      ]

      recorded = %{
        "20260101000000000" => "h1",
        "20260102000000000" => "h2",
        "20260103000000000" => "h1"
      }

      history =
        standing(history(recorded, readding), "h1", ["20260103000000000", "20260101000000000"])

      assert for_digest("h1", history, @entity_types) == :error
    end

    test "serves nothing for a digest no point records" do
      assert for_digest("h9", history(), @entity_types) == :error
    end

    test "serves nothing from a point the release has no migration for" do
      %{migrations: migrations, recorded: recorded} = history()
      without_point = history(recorded, List.delete_at(migrations, 3))
      digest = at(history(), "20260104000000000")

      assert for_digest(digest, without_point, @entity_types) == :error
    end

    test "serves nothing from a point before a recorded version the release lacks" do
      %{migrations: migrations, recorded: recorded} = history()
      lacking = history(Map.put(recorded, "20260105000000000", "h3"), migrations)

      assert for_digest(at(lacking, "20260103000000000"), lacking, @entity_types) == :error
    end

    # A tab built at the point held the file the release no longer has, so what the rest fold to
    # isn't what it read.
    test "serves nothing from a point after a recorded version the release lacks" do
      %{migrations: migrations, recorded: recorded} = history()
      lacking = history(Map.put(recorded, "20260101120000000", "h0"), migrations)

      assert for_digest(at(lacking, "20260102000000000"), lacking, @entity_types) == :error
    end

    # A file removed before the point was applied is one the tab's build never held either.
    test "serves a point after a removed version when its files fold to the digest it recorded" do
      %{migrations: migrations} = history()

      recorded =
        migrations
        |> Enum.scan({nil, Model.empty()}, fn migration, {_version, model} ->
          {migration.version, Model.fold(model, migration.ops)}
        end)
        |> Map.new(fn {version, model} -> {version, Model.digest(model)} end)

      history = history(Map.put(recorded, "20251231000000000", "h0"), migrations)

      assert {:ok, lens} = for_digest(at(history, "20260101000000000"), history, @entity_types)
      assert old_attribute(lens, Module39, :score) == :points
    end

    # The tab was built between the two applied files, so the older one merged after them isn't
    # in its model, though it sorts before its point.
    test "serves nothing from a point an older file was applied after" do
      create = %{
        ops: [
          %{op: :create_entity_type, entity_type: Module39},
          %{op: :add_attribute, entity_type: Module39, name: :points, type: :integer, opts: []}
        ],
        version: "20260101000000000"
      }

      late = %{
        ops: [%{op: :rename_attribute, entity_type: Module39, from: :points, to: :score}],
        version: "20260102000000000"
      }

      added = %{
        ops: [
          %{
            op: :add_attribute,
            entity_type: Module39,
            name: :kind,
            type: :string,
            opts: [optional: true]
          }
        ],
        version: "20260103000000000"
      }

      built_at =
        Model.empty()
        |> Model.fold(create.ops)
        |> Model.fold(added.ops)
        |> Model.digest()

      recorded = %{
        create.version => "h1",
        added.version => built_at,
        late.version => "h3"
      }

      applied = %{
        create.version => ~U[2026-01-01 00:00:00Z],
        added.version => ~U[2026-01-02 00:00:00Z],
        late.version => ~U[2026-01-03 00:00:00Z]
      }

      history = history(recorded, [create, late, added], applied)

      assert for_digest(at(history, added.version), history, @entity_types) == :error
    end

    # The digest a clean history records can come from a Hologram that spelled the model another
    # way.
    test "serves a point of files applied in order whatever digest it recorded" do
      %{migrations: migrations, recorded: recorded} = history()

      applied =
        recorded
        |> Map.keys()
        |> Enum.sort()
        |> Enum.with_index(1)
        |> Map.new(fn {version, day} ->
          {version, DateTime.add(~U[2026-01-01 00:00:00Z], day, :day)}
        end)

      history = history(recorded, migrations, applied)

      assert {:ok, lens} = for_digest(at(history, "20260103000000000"), history, @entity_types)
      assert old_attribute(lens, Module39, :score) == :points
    end

    test "serves a point before a delete saying what old clients get" do
      %{migrations: migrations, recorded: recorded} = history()

      ops = [
        %{
          op: :add_attribute,
          entity_type: Module39,
          name: :score,
          type: :integer,
          opts: [backfill: name(:points)]
        },
        %{
          op: :delete_attribute,
          entity_type: Module39,
          name: :points,
          line: 3,
          opts: [old_clients_get: name(:score)]
        }
      ]

      deleting = List.replace_at(migrations, 3, %{ops: ops, version: "20260104000000000"})

      history = history(recorded, deleting)

      assert {:ok, lens} = for_digest(at(history, "20260103000000000"), history, @entity_types)

      row = member_row()
      delta = Frame.put_entity(row, %{})

      assert [%{data: data}] = sent(lens, delta, row)
      assert %{"$revisions": %{points: 5}, points: 12} = data
      refute is_map_key(data, :score)
    end

    test "serves nothing across a change no lens can give back" do
      %{migrations: migrations, recorded: recorded} = history()

      deleting =
        List.replace_at(migrations, 3, %{
          ops: [%{op: :delete_attribute, entity_type: Module39, name: :points}],
          version: "20260104000000000"
        })

      history = history(recorded, deleting)

      assert for_digest(at(history, "20260103000000000"), history, @entity_types) == :error
    end

    test "serves nothing from a point whose files a fold refuses" do
      %{migrations: migrations, recorded: recorded} = history()

      drafted =
        List.update_at(migrations, 0, fn migration ->
          draft = %{op: :resolve!, kind: :rename, payload: %{}, line: 1}

          %{migration | ops: [draft | migration.ops]}
        end)

      # The history's own fold would refuse it too, so the history is built from the files without
      # the draft, and the point folded through the drafted ones.
      history = %{history(recorded, migrations) | migrations: drafted}

      assert for_digest(at(history, "20260103000000000"), history, @entity_types) == :error
    end

    # A Hologram whose model term differs from the one that applied a file builds bundles under a
    # digest the table never recorded.
    test "serves a digest this Hologram works out for a point the table records another for" do
      %{migrations: [first | _later]} = history()

      digest =
        Model.empty()
        |> Model.fold(first.ops)
        |> Model.digest()
        |> History.client_digest([first.version])

      assert {:ok, lens} = for_digest(digest, history(), @entity_types)

      assert old_attribute(lens, Module39, :score) == :points
    end
  end

  describe "deleted_type?/2" do
    test "returns whether the tab's label is of a type deleted since" do
      lens =
        resolved!([
          %{op: :rename_entity_type, from: MyApp.Member, to: Module34},
          %{op: :delete_entity_type, entity_type: Module34, opts: [old_clients_get: []]},
          %{op: :create_entity_type, entity_type: Module34}
        ])

      assert deleted_type?(lens, "MyApp.Member")
      refute deleted_type?(lens, label(Module34))
      refute deleted_type?(lens, label(Module39))
      refute deleted_type?(lens, "No.Such.Module.Anywhere")
    end

    test "a label used again by a new type is the deleted one's" do
      lens =
        resolved!([
          %{op: :delete_entity_type, entity_type: Module34, opts: [old_clients_get: []]},
          %{op: :create_entity_type, entity_type: Module34}
        ])

      assert deleted_type?(lens, label(Module34))
      assert current_type(lens, label(Module34)) == nil
    end
  end

  describe "current_type/2" do
    test "an old label names the current type the tab's type became" do
      lens =
        resolved!([
          %{op: :rename_entity_type, from: MyApp.Member, to: Module34},
          %{op: :create_entity_type, entity_type: Module30}
        ])

      assert current_type(lens, "MyApp.Member") == Module34
      assert current_type(lens, label(Module39)) == Module39
      assert current_type(lens, label(Module34)) == nil
      assert current_type(lens, label(Module30)) == nil
      assert current_type(lens, "No.Such.Module.Anywhere") == nil
      assert current_type(lens, label(Hologram.Sync.Lens)) == nil
    end

    test "an old label of a type the current model doesn't list names nothing" do
      lens =
        [%{op: :rename_entity_type, from: MyApp.Member, to: MyApp.Unlisted}]
        |> lens!()
        |> resolve(@entity_types)

      assert current_type(lens, "MyApp.Member") == nil
    end
  end
end
