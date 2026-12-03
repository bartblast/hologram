defmodule Hologram.Sync.LensTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Sync.Lens

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Codec
  alias Hologram.Entity.Metadata
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Lens.StandIn
  alias Hologram.Test.Fixtures.Entity.Module21
  alias Hologram.Test.Fixtures.Entity.Module30
  alias Hologram.Test.Fixtures.Entity.Module34
  alias Hologram.Test.Fixtures.Entity.Module39
  alias Hologram.Test.Fixtures.Entity.Module40
  alias Hologram.Test.Fixtures.Policy.Module20, as: PolicyTask
  alias Hologram.Test.Fixtures.Policy.Module21, as: PolicyTag

  # Op maps as `use Hologram.Migration` records them. The lens reads only the ops, so the modules
  # they name need not exist.
  @trip MyApp.Trip
  @journey MyApp.Journey
  @stop MyApp.Stop
  @stop_id "02y1zRviSAYGVwSyzxs4pv"
  @admin MyApp.Roles.Admin
  @staff MyApp.Roles.Staff

  # The model term at the tab's point. A chain deleting no attribute or relationship reads only
  # server-only attributes and the user entity type from it.
  @model %{Model.empty() | entities: %{}, roles: %{}, user_entity: nil}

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
          %{op: :create_entity, entity: @stop},
          %{op: :add_attribute, entity: @stop, name: :city, type: :string, opts: []},
          %{op: :add_role, entity: @stop, name: :guide, opts: []}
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
          %{op: :rename_attribute, entity: @trip, from: :destination, to: :place},
          %{op: :rename_entity, from: @trip, to: @journey}
        ])

      assert old_type(lens, @journey) == @trip
      assert old_attribute(lens, @journey, :place) == :destination
      assert old_attribute(lens, @journey, :notes) == :notes
    end

    test "a type renamed twice keeps its first name" do
      lens =
        lens!([
          %{op: :rename_entity, from: @trip, to: @journey},
          %{op: :rename_entity, from: @journey, to: @stop}
        ])

      assert old_type(lens, @stop) == @trip
    end

    test "a type created and then renamed stays new" do
      lens =
        lens!([
          %{op: :create_entity, entity: @stop},
          %{op: :rename_entity, from: @stop, to: @journey}
        ])

      assert old_type(lens, @journey) == new_since()
      assert old_attribute(lens, @journey, :city) == new_since()
    end

    test "an added attribute is new" do
      lens = lens!([%{op: :add_attribute, entity: @trip, name: :notes, type: :string, opts: []}])

      assert old_attribute(lens, @trip, :notes) == new_since()
      assert old_attribute(lens, @trip, :destination) == :destination
    end

    test "a renamed attribute keeps its old name" do
      lens = lens!([%{op: :rename_attribute, entity: @trip, from: :destination, to: :place}])

      assert old_attribute(lens, @trip, :place) == :destination
    end

    test "an attribute renamed twice keeps its first name" do
      lens =
        lens!([
          %{op: :rename_attribute, entity: @trip, from: :destination, to: :place},
          %{op: :rename_attribute, entity: @trip, from: :place, to: :where}
        ])

      assert old_attribute(lens, @trip, :where) == :destination
    end

    test "an attribute renamed and back is itself" do
      lens =
        lens!([
          %{op: :rename_attribute, entity: @trip, from: :destination, to: :place},
          %{op: :rename_attribute, entity: @trip, from: :place, to: :destination}
        ])

      assert old_attribute(lens, @trip, :destination) == :destination
    end

    test "a name given to a new attribute after a rename took it away is new" do
      lens =
        lens!([
          %{op: :rename_attribute, entity: @trip, from: :destination, to: :place},
          %{op: :add_attribute, entity: @trip, name: :destination, type: :string, opts: []}
        ])

      assert old_attribute(lens, @trip, :place) == :destination
      assert old_attribute(lens, @trip, :destination) == new_since()
    end

    test "an added attribute renamed later stays new" do
      lens =
        lens!([
          %{op: :add_attribute, entity: @trip, name: :notes, type: :string, opts: []},
          %{op: :rename_attribute, entity: @trip, from: :notes, to: :remarks}
        ])

      assert old_attribute(lens, @trip, :remarks) == new_since()
    end

    test "an added relationship is new, a renamed one keeps its old name" do
      lens =
        lens!([
          %{op: :add_relationship, entity: @trip, name: :stops, type: [@stop], opts: []},
          %{op: :rename_relationship, entity: @trip, from: :owner, to: :organizer}
        ])

      assert old_relationship(lens, @trip, :stops) == new_since()
      assert old_relationship(lens, @trip, :organizer) == :owner
      assert old_relationship(lens, @trip, :owner) == :owner
    end

    test "an added enum value is new, a renamed one keeps its old name" do
      lens =
        lens!([
          %{op: :add_enum_value, entity: @trip, attribute: :status, value: :cancelled, opts: []},
          %{op: :rename_enum_value, entity: @trip, attribute: :status, from: :done, to: :finished}
        ])

      assert old_enum_value(lens, @trip, :status, :cancelled) == new_since()
      assert old_enum_value(lens, @trip, :status, :finished) == :done
      assert old_enum_value(lens, @trip, :status, :draft) == :draft
    end

    test "an enum value named new that the walk never touched is itself" do
      lens =
        lens!([
          %{op: :add_enum_value, entity: @trip, attribute: :status, value: :closed, opts: []}
        ])

      assert old_enum_value(lens, @trip, :status, :new) == :new
      assert old_enum_value(lens, @trip, :status, :closed) == new_since()
    end

    test "an enum value renamed and back is itself" do
      lens =
        lens!([
          %{
            op: :rename_enum_value,
            entity: @trip,
            attribute: :status,
            from: :done,
            to: :finished
          },
          %{op: :rename_enum_value, entity: @trip, attribute: :status, from: :finished, to: :done}
        ])

      assert old_enum_value(lens, @trip, :status, :done) == :done
    end

    test "an enum attribute's values follow its rename" do
      lens =
        lens!([
          %{op: :add_enum_value, entity: @trip, attribute: :status, value: :cancelled, opts: []},
          %{op: :rename_attribute, entity: @trip, from: :status, to: :state},
          %{op: :rename_enum_value, entity: @trip, attribute: :state, from: :done, to: :finished}
        ])

      assert old_enum_value(lens, @trip, :state, :cancelled) == new_since()
      assert old_enum_value(lens, @trip, :state, :finished) == :done
      assert old_enum_value(lens, @trip, :status, :cancelled) == :cancelled
    end

    test "any value of an added enum attribute is new" do
      lens =
        lens!([
          %{op: :add_attribute, entity: @trip, name: :kind, type: :enum, opts: [values: [:a]]}
        ])

      assert old_enum_value(lens, @trip, :kind, :a) == new_since()
    end

    test "an added entity role is new, a renamed one keeps its old name" do
      lens =
        lens!([
          %{op: :add_role, entity: @trip, name: :guide, opts: []},
          %{op: :rename_role, entity: @trip, from: :editor, to: :maintainer}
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
          %{op: :add_role, role: auditor, opts: []},
          %{op: :rename_role, from: @admin, to: @staff}
        ])

      assert old_global_role(lens, auditor) == new_since()
      assert old_global_role(lens, @staff) == @admin
      assert old_global_role(lens, @admin) == @admin
    end

    test "changes that keep every row's shape change nothing" do
      ops = [
        %{op: :add_unique, entity: @trip, fields: [:slug]},
        %{op: :delete_unique, entity: @trip, fields: [:code]},
        %{op: :modify_role, entity: @trip, name: :editor, changes: [extends: [:viewer]]},
        %{op: :modify_role, entity: @trip, name: :owner, changes: [granted_to: :creator]},
        %{op: :modify_role, role: @admin, changes: [extends: [@staff]]},
        %{op: :modify_relationship, entity: @trip, name: :owner, changes: [optional: false]},
        %{op: :modify_relationship, entity: @trip, name: :owner, changes: [unique: true]},
        %{op: :modify_relationship, entity: @trip, name: :stops, changes: [sort: :position]},
        %{op: :modify_relationship, entity: @trip, name: :owner, changes: [optional: nil]},
        %{op: :modify_attribute, entity: @trip, name: :notes, changes: [optional: nil]},
        %{
          op: :modify_attribute,
          entity: @trip,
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
      model = %{@model | entities: %{@trip => trip_entry(server_only: true)}}

      for flag <- [false, nil] do
        lens =
          lens!(
            [
              %{
                op: :modify_attribute,
                entity: @trip,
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
      model = %{@model | entities: %{@trip => trip_entry(server_only: true)}}

      lens =
        lens!(
          [
            %{op: :rename_entity, from: @trip, to: @journey},
            %{op: :rename_attribute, entity: @journey, from: :budget, to: :cost},
            %{op: :modify_attribute, entity: @journey, name: :cost, changes: [server_only: false]}
          ],
          model
        )

      assert old_attribute(lens, @journey, :cost) == new_since()
    end

    test "an attribute the tab could read turned server-only off changes nothing" do
      model = %{@model | entities: %{@trip => trip_entry([])}}

      ops = [
        %{op: :modify_attribute, entity: @trip, name: :budget, changes: [server_only: false]}
      ]

      assert build(model, ops) == {:ok, %Lens{}}
    end

    test "a user entity type renamed and designated under its new name stays served" do
      model = %{@model | user_entity: @trip}

      lens =
        lens!(
          [
            %{op: :rename_entity, from: @trip, to: @journey},
            %{op: :designate_user_entity, entity: @journey}
          ],
          model
        )

      assert old_type(lens, @journey) == @trip
    end

    test "a user entity type renamed twice and designated under its last name stays served" do
      lens =
        lens!(
          [
            %{op: :rename_entity, from: @trip, to: @journey},
            %{op: :rename_entity, from: @journey, to: @stop},
            %{op: :designate_user_entity, entity: @stop}
          ],
          %{@model | user_entity: @trip}
        )

      assert old_type(lens, @stop) == @trip
    end

    test "a user entity type the walk changes nothing of gives the lens that changes nothing" do
      assert build(%{@model | user_entity: @trip}, []) == {:ok, %Lens{}}
    end

    test "a designation that moves, arrives or leaves makes the chain unservable" do
      assert build(%{@model | user_entity: @trip}, [
               %{op: :designate_user_entity, entity: @stop}
             ]) == :unservable

      assert build(@model, [%{op: :designate_user_entity, entity: @trip}]) == :unservable

      assert build(%{@model | user_entity: @trip}, [
               %{op: :designate_user_entity, entity: nil}
             ]) == :unservable
    end

    test "an op nothing can give back makes the chain unservable" do
      unservable = [
        %{op: :delete_entity, entity: @stop},
        %{op: :delete_role, entity: @trip, name: :editor},
        %{op: :delete_role, role: @admin},
        %{op: :delete_role_grants, line: 3},
        %{op: :resolve!, kind: :rename, payload: %{}, line: 3},
        %{op: :some_future_op}
      ]

      for op <- unservable do
        assert build(@model, [op]) == :unservable, inspect(op)
      end
    end

    test "a change no renaming can give back makes the chain unservable" do
      changes = [
        {:modify_attribute, [type: :float]},
        {:modify_attribute, [values: [:a, :b]]},
        {:modify_attribute, [optional: true]},
        {:modify_attribute, [server_only: true]},
        {:modify_attribute, [default: 0, optional: true]},
        {:modify_attribute, [server_only: false, type: :float]},
        {:modify_attribute, [some_future_option: 1]},
        {:modify_relationship, [type: @stop]},
        {:modify_relationship, [optional: true]},
        {:modify_relationship, [some_future_option: 1]}
      ]

      for {op, change} <- changes do
        assert build(@model, [%{op: op, entity: @trip, name: :x, changes: change}]) == :unservable,
               inspect({op, change})
      end

      assert build(@model, [%{op: :modify_role, entity: @trip, name: :x, changes: [other: 1]}]) ==
               :unservable

      assert build(@model, [%{op: :modify_role, role: @admin, changes: [other: 1]}]) ==
               :unservable
    end

    test "a create backfill makes the chain unservable, whatever becomes of the attributes it read" do
      create = %Value{term: {:create, [street: {:name, [:street]}]}}

      extracts = [
        [
          %{
            op: :add_relationship,
            entity: @trip,
            name: :stop,
            type: @stop,
            opts: [backfill: create]
          }
        ],
        [
          %{
            op: :add_relationship,
            entity: @trip,
            name: :stop,
            type: @stop,
            opts: [backfill: create, optional: true]
          }
        ],
        [
          %{
            op: :modify_relationship,
            entity: @trip,
            name: :stop,
            changes: [optional: false, backfill: create]
          }
        ]
      ]

      for [%{op: kind} = op] = extract <- extracts do
        stops = if kind == :modify_relationship, do: [{:stop, @stop, [optional: true]}], else: []
        model = trip_model([{:street, :string, []}], stops)

        assert build(model, extract) == :unservable
        assert build(model, [op, delete(:street, "none")]) == :unservable
      end
    end

    test "a relationship added with another backfill is new" do
      for backfill <- ["0198c0c8-0000-7000-8000-000000000000", %Value{term: {:name, [:owner]}}] do
        lens =
          lens!([
            %{
              op: :add_relationship,
              entity: @trip,
              name: :stop,
              type: @stop,
              opts: [backfill: backfill]
            }
          ])

        assert old_relationship(lens, @trip, :stop) == new_since()
      end
    end

    test "an unservable op anywhere in the chain makes it unservable" do
      ops = [
        %{op: :add_attribute, entity: @trip, name: :notes, type: :string, opts: []},
        %{op: :delete_role, entity: @trip, name: :editor},
        %{op: :rename_entity, from: @trip, to: @journey}
      ]

      assert build(@model, ops) == :unservable
    end
  end

  # The model term at the tab's point, with the given members on the trip.
  defp trip_model(attributes, relationships \\ []) do
    entry = %{attributes: attributes, relationships: relationships, roles: [], uniques: []}

    %{@model | entities: %{@trip => entry, @stop => %{entry | attributes: [], relationships: []}}}
  end

  defp trip_op(kind, fields), do: Enum.into(fields, %{op: kind, entity: @trip, line: 3})

  defp add(name, type, opts \\ []),
    do: trip_op(:add_attribute, name: name, type: type, opts: opts)

  defp delete(name), do: trip_op(:delete_attribute, name: name)

  defp delete(name, value),
    do: trip_op(:delete_attribute, name: name, opts: [old_clients_get: value])

  defp delete_relationship(name), do: trip_op(:delete_relationship, name: name)

  defp delete_relationship(name, value),
    do: trip_op(:delete_relationship, name: name, opts: [old_clients_get: value])

  defp rename(from, to), do: trip_op(:rename_attribute, from: from, to: to)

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
        %{op: :rename_entity, from: @trip, to: @journey},
        %{rename(:zone, :region) | entity: @journey}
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
      hide = trip_op(:modify_attribute, name: :name, changes: [server_only: true])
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
      assert StandIn.value(owner.stand_in, %{guide_id: @stop_id}) == {:ok, @stop_id}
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
      create = %{op: :create_entity, entity: @journey}

      ops = [
        create,
        %{add(:notes, :string) | entity: @journey},
        %{delete(:notes, "none") | entity: @journey}
      ]

      lens = lens!(ops, trip_model([]))

      assert old_type(lens, @journey) == new_since()
      assert lens.types[@journey].given == %{}
    end

    test "a member that was server-only for the tab is served whatever its delete says" do
      model = trip_model([{:secret, :string, [server_only: true]}])
      show = trip_op(:modify_attribute, name: :secret, changes: [server_only: false])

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
        %{op: :rename_entity, from: @trip, to: @journey},
        %{delete(:title, "none") | entity: @journey}
      ]

      lens = lens!(ops, trip_model([{:title, :string, []}]))

      assert %{given: %{title: %{stand_in: {:constant, "none"}}}, old: @trip} =
               lens.types[@journey]
    end

    test "a relationship added under a deleted one's name is new" do
      add_stops = trip_op(:add_relationship, name: :stops, type: [@journey], opts: [])
      ops = [delete_relationship(:stops, []), add_stops]
      tab_model = trip_model([], [{:stops, [@stop], []}])
      lens = lens!(ops, put_in(tab_model.entities[@journey], tab_model.entities[@stop]))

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
        %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :staff, opts: []},
        %{op: :delete_enum_value, entity: Module39, attribute: :kind, value: :staff}
      ]

      lens = lens!(ops)

      assert new_enum_values(lens, Module39) == %{}
      refute withholds?(lens, Module39)
    end

    test "a deleted role is served only when the tab never had it" do
      added = [
        %{op: :add_role, entity: @trip, name: :guide, opts: []},
        %{op: :add_role, role: @admin, opts: []}
      ]

      deletes = [
        %{op: :delete_role, entity: @trip, name: :guide},
        %{op: :delete_role, role: @admin}
      ]

      lens = lens!(added ++ deletes)

      assert lens.global_roles == %{}
      assert lens.types[@trip].roles == %{}
      for op <- deletes, do: assert(build(@model, [op]) == :unservable)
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

  # A lens giving the tab the given members of Module39, by their old names, and taking the current
  # ones they come from as new since, without the ops `build/2` would make it from.
  defp giving!(given, new_members, ops \\ []) do
    lens = lens!(ops)
    entry = Map.get(lens.types, Module39, %{enums: %{}, old: Module39, roles: %{}})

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

    deltas(lens, [put_given(lens, delta, row, values)])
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

  describe "changed_enum_value?/2" do
    test "tells a value renamed to, renamed from or added since, whatever attribute has it" do
      lens =
        lens!([
          %{op: :rename_enum_value, entity: @trip, attribute: :status, from: :open, to: :active},
          %{op: :add_enum_value, entity: @stop, attribute: :kind, value: :bus}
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

    test "tells no value renamed and back" do
      lens =
        lens!([
          %{op: :rename_enum_value, entity: @trip, attribute: :status, from: :open, to: :active},
          %{op: :rename_enum_value, entity: @trip, attribute: :status, from: :active, to: :open}
        ])

      refute changed_enum_value?(lens, :open)
    end
  end

  describe "current_enum_value/4" do
    test "tells the value the tab calls by a name, or the name itself" do
      lens =
        lens!([
          %{op: :rename_enum_value, entity: @trip, attribute: :status, from: :open, to: :active},
          %{op: :add_enum_value, entity: @trip, attribute: :status, value: :open}
        ])

      assert current_enum_value(lens, @trip, :status, :open) == :active
      assert current_enum_value(lens, @trip, :status, :draft) == :draft
      assert current_enum_value(lens, @trip, :kind, :open) == :open
      assert current_enum_value(lens, @stop, :status, :open) == :open
    end

    test "tells a value renamed to false" do
      lens =
        lens!([
          %{op: :rename_enum_value, entity: @trip, attribute: :status, from: :no, to: false}
        ])

      assert current_enum_value(lens, @trip, :status, :no) == false
    end

    test "takes the new-since marker for no value's name" do
      lens =
        lens!([%{op: :add_enum_value, entity: @trip, attribute: :status, value: :active}])

      assert current_enum_value(lens, @trip, :status, new_since()) == new_since()
    end
  end

  describe "current_names/1" do
    test "tells the current names of everything renamed, by the tab's name" do
      lens =
        lens!([
          %{op: :rename_entity, from: @journey, to: @trip},
          %{op: :rename_attribute, entity: @trip, from: :state, to: :status},
          %{op: :rename_enum_value, entity: @trip, attribute: :status, from: :open, to: :active},
          %{op: :rename_relationship, entity: @trip, from: :owner, to: :organizer},
          %{op: :rename_role, entity: @trip, from: :owner, to: :leader},
          %{op: :rename_role, from: @staff, to: @admin},
          %{op: :rename_attribute, entity: @stop, from: :state, to: :phase}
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
          %{op: :create_entity, entity: @stop},
          %{op: :rename_attribute, entity: @stop, from: :name, to: :title},
          %{op: :add_attribute, entity: @trip, name: :kind, type: :enum, opts: []},
          %{op: :rename_enum_value, entity: @trip, attribute: :kind, from: :bus, to: :coach},
          %{op: :add_relationship, entity: @trip, name: :guide, type: @stop, opts: []},
          %{op: :rename_attribute, entity: @trip, from: :notes, to: :text},
          %{op: :rename_attribute, entity: @trip, from: :text, to: :notes}
        ])

      assert current_names(lens) == %{}
    end
  end

  describe "current_role/3" do
    test "tells the role the tab calls by a name, or the name itself" do
      lens =
        lens!([
          %{op: :rename_role, entity: @trip, from: :owner, to: :leader},
          %{op: :rename_role, from: @staff, to: @admin}
        ])

      assert current_role(lens, @trip, :owner) == :leader
      assert current_role(lens, @trip, :guest) == :guest
      assert current_role(lens, @stop, :owner) == :owner
      assert current_role(lens, nil, @staff) == @admin
      assert current_role(lens, nil, :owner) == :owner
    end
  end

  describe "old_name?/3" do
    test "tells the old names of what was renamed, a to-one's reference field included" do
      lens =
        lens!([
          %{op: :rename_attribute, entity: Module39, from: :points, to: :score},
          %{op: :rename_relationship, entity: Module39, from: :player, to: :member}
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
        lens!([%{op: :rename_relationship, entity: Module39, from: :coaches, to: :mentors}])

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
        lens!([%{op: :add_attribute, entity: Module39, name: :kind, type: :string, opts: []}])

      refute old_name?(lens, Module39, :kind)
    end
  end

  describe "old_reference/3" do
    test "names the reference field by the relationship's old name, or tells it is new" do
      lens =
        lens!([
          %{op: :rename_relationship, entity: @trip, from: :owner, to: :organizer},
          %{op: :add_relationship, entity: @trip, name: :guide, type: @stop, opts: []}
        ])

      assert old_reference(lens, @trip, :organizer) == :owner_id
      assert old_reference(lens, @trip, :guide) == new_since()
      assert old_reference(lens, @trip, :start) == :start_id
    end
  end

  describe "reordered?/3" do
    @reorder_status %{
      op: :reorder_enum_values,
      entity: @trip,
      attribute: :status,
      values: [:done, :draft]
    }

    test "tells an enum attribute whose values were reordered, and changes no name" do
      lens = lens!([@reorder_status])

      assert reordered?(lens, @trip, :status)
      refute reordered?(lens, @trip, :kind)
      refute reordered?(lens, @stop, :status)
      assert %{lens | reordered: %{}} == %Lens{}
    end

    test "tells every attribute reordered on one entity type" do
      lens = lens!([@reorder_status, %{@reorder_status | attribute: :kind}])

      assert reordered?(lens, @trip, :kind)
      assert reordered?(lens, @trip, :status)
    end

    test "tells no attribute a value was added to or renamed on" do
      lens =
        lens!([
          %{
            op: :add_enum_value,
            entity: @trip,
            attribute: :status,
            value: :booked,
            opts: [after: :draft]
          },
          %{op: :rename_enum_value, entity: @trip, attribute: :status, from: :draft, to: :planned}
        ])

      refute reordered?(lens, @trip, :status)
    end

    test "follows the attribute and its entity type through renames" do
      lens =
        lens!([
          @reorder_status,
          %{op: :rename_attribute, entity: @trip, from: :status, to: :state},
          %{op: :rename_entity, from: @trip, to: @journey},
          %{op: :rename_attribute, entity: @journey, from: :state, to: :phase}
        ])

      assert reordered?(lens, @journey, :phase)
      refute reordered?(lens, @journey, :state)
      refute reordered?(lens, @trip, :status)
    end

    test "tells no attribute given a name a rename took away" do
      lens =
        lens!([
          @reorder_status,
          %{op: :rename_attribute, entity: @trip, from: :status, to: :state},
          %{op: :rename_attribute, entity: @trip, from: :kind, to: :status}
        ])

      assert reordered?(lens, @trip, :state)
      refute reordered?(lens, @trip, :status)
    end

    test "tells no attribute of an entity type given a name a rename took away" do
      lens =
        lens!([
          @reorder_status,
          %{op: :rename_entity, from: @trip, to: @journey},
          %{op: :rename_entity, from: @stop, to: @trip}
        ])

      assert reordered?(lens, @journey, :status)
      refute reordered?(lens, @trip, :status)
    end

    test "tells an attribute whose order a later file took back" do
      lens = lens!([@reorder_status, %{@reorder_status | values: [:draft, :done]}])

      assert reordered?(lens, @trip, :status)
    end
  end

  describe "message/2" do
    test "a put takes the old keys and revisions, without what is new since" do
      lens =
        resolved!([
          %{op: :rename_attribute, entity: Module39, from: :points, to: :score},
          %{op: :add_relationship, entity: Module39, name: :mentors, type: [Module34], opts: []},
          %{op: :rename_relationship, entity: Module39, from: :buddy, to: :member}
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
      lens = resolved!([%{op: :rename_attribute, entity: Module39, from: :points, to: :score}])
      row = %Module39{id: @id_1, score: 5}
      own_put = Frame.put_entity(row, %{}, true)

      [put] = deltas(lens, [own_put])

      assert put.data[:"$own"] == true
      assert put.data.points == 5
    end

    test "a to-many renamed since goes under its old name, and its edges too, while its inverse keeps its own" do
      lens =
        resolved!([%{op: :rename_relationship, entity: Module30, from: :likes, to: :follows}])

      put = %{
        data: %{followers: [@id_2], follows: [@id_2], id: @id_1},
        id: @id_1,
        op: :put_entity,
        type: label(Module30)
      }

      assert deltas(lens, [put | edge_deltas(:add_relationship, ["follows", "followers"])]) == [
               %{put | data: %{followers: [@id_2], id: @id_1, likes: [@id_2]}}
               | edge_deltas(:add_relationship, ["likes", "followers"])
             ]
    end

    test "an inverse whose name the tab has for a renamed to-many is left out with its edges" do
      lens =
        resolved!([%{op: :rename_relationship, entity: Module30, from: :followers, to: :follows}])

      put = %{
        data: %{followers: [@id_1], follows: [@id_2], id: @id_1},
        id: @id_1,
        op: :put_entity,
        type: label(Module30)
      }

      assert deltas(lens, [put | edge_deltas(:add_relationship, ["follows", "followers"])]) == [
               %{put | data: %{followers: [@id_2], id: @id_1}}
               | edge_deltas(:add_relationship, ["followers"])
             ]
    end

    test "an inverse whose name the tab has for a given to-many is left out with its edges" do
      built = lens!([%{op: :add_role, entity: Module30, name: :viewer, opts: []}])
      given = %{followers: given_relationship({:constant, []}, [Module30])}
      lens = resolve(put_in(built.types[Module30].given, given), @entity_types)

      row = %Module30{__meta__: %Metadata{}, body: "hi", id: @id_1}
      put = Frame.put_entity(%{row | followers: [%Module30{id: @id_2}]}, %{})

      assert put.data.followers == [@id_2]
      assert [%{data: %{followers: []}}] = sent(lens, put, row)
      assert deltas(lens, edge_deltas(:add_relationship, ["followers"])) == []
    end

    test "the links among held rows go under the old names of their types and relationships" do
      lens =
        resolved!([
          %{op: :rename_relationship, entity: @trip, from: :likes, to: :follows},
          %{op: :rename_entity, from: @trip, to: Module30}
        ])

      links = edge_deltas(:add_relationship, ["follows", "followers"])

      old_links =
        for link <- edge_deltas(:add_relationship, ["likes", "followers"]),
            do: %{link | type: label(@trip)}

      assert message(lens, {:sync_query, {:held, %{"MyApp.Old" => [@id_1]}, links}}) ==
               {:sync_query, {:held, %{"MyApp.Old" => [@id_1]}, old_links}}
    end

    test "leaves out the links of a to-many new since" do
      lens =
        resolved!([
          %{op: :add_relationship, entity: Module30, name: :follows, type: [Module30], opts: []}
        ])

      links = edge_deltas(:add_relationship, ["follows", "followers"])

      assert message(lens, {:sync_query, {:held, %{}, links}}) == {:sync_query, {:held, %{}, []}}
    end

    test "a to-many new since leaves out its set, its inverse's set and the edges of both" do
      lens =
        resolved!([
          %{op: :add_relationship, entity: Module30, name: :follows, type: [Module30], opts: []}
        ])

      put = %{
        data: %{body: "hi", followers: [@id_2], follows: [@id_2], id: @id_1},
        id: @id_1,
        op: :put_entity,
        type: label(Module30)
      }

      edges = edge_deltas(:del_relationship, ["follows", "followers"])

      assert deltas(lens, [put | edges]) == [%{put | data: %{body: "hi", id: @id_1}}]
    end

    test "a to-one renamed since takes its old reference field" do
      lens =
        resolved!([%{op: :rename_relationship, entity: Module30, from: :reply_to, to: :parent}])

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
          %{op: :add_relationship, entity: Module39, name: :member, type: Module34, opts: []}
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
          %{op: :rename_relationship, entity: Module39, from: :buddy, to: :member},
          %{op: :add_attribute, entity: Module39, name: :score, type: :integer, opts: []}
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
            entity: Module39,
            attribute: :category,
            from: :worker,
            to: :staff
          },
          %{op: :rename_attribute, entity: Module39, from: :category, to: :kind}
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
          %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :staff, opts: []}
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

    test "a patch of only what is new since is dropped, unless it carries verdicts" do
      lens =
        resolved!([
          %{op: :add_attribute, entity: Module39, name: :score, type: :integer, opts: []}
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
          %{op: :rename_entity, from: MyApp.Member, to: Module34},
          %{op: :create_entity, entity: Module30}
        ])

      hashes = %{hashes: ["0123456789abcdef"], salt: "s"}

      deltas = [
        %{id: @id_1, op: :unsync_entity, type: label(Module34)},
        %{data: hashes, op: :unsync_hashed, type: label(Module34)},
        %{data: hashes, op: :keep_hashed, type: label(Module34)},
        %{id: @id_1, op: :unsync_entity, type: label(Module30)},
        %{data: hashes, op: :keep_hashed, type: label(Module30)}
      ]

      assert deltas(lens, deltas) == [
               %{id: @id_1, op: :unsync_entity, type: "MyApp.Member"},
               %{data: hashes, op: :unsync_hashed, type: "MyApp.Member"},
               %{data: hashes, op: :keep_hashed, type: "MyApp.Member"}
             ]
    end

    test "a delta of a type new since is dropped, listed or not" do
      lens =
        [%{op: :create_entity, entity: MyApp.Unlisted}]
        |> lens!()
        |> resolve(@entity_types)

      assert deltas(lens, [%{id: @id_1, op: :unsync_entity, type: "MyApp.Unlisted"}]) == []
    end

    test "a type the lens changes nothing of passes as it is" do
      lens =
        resolved!([
          %{op: :add_attribute, entity: Module39, name: :score, type: :integer, opts: []}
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
          %{op: :rename_role, entity: Module39, from: :editor, to: :maintainer},
          %{op: :rename_entity, from: MyApp.Member, to: Module34},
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
      lens = resolved!([%{op: :add_role, entity: Module39, name: :guide, opts: []}])

      keep = %{
        data: %{hashes: ["0123456789abcdef"], salt: "s"},
        op: :keep_hashed,
        type: label(RoleGrant)
      }

      assert deltas(lens, [keep]) == [keep]
    end

    test "a grant of a role or an entity type new since is dropped" do
      lens =
        resolved!([
          %{op: :add_role, entity: Module39, name: :guide, opts: []},
          %{op: :create_entity, entity: Module30},
          %{op: :add_role, role: MyApp.Roles.Auditor, opts: []}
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
          %{op: :rename_entity, from: MyApp.Member, to: Module34},
          %{op: :create_entity, entity: Module30}
        ])

      assert message(lens, {:sync_synced, {:types, [Module30, Module34, Module39], 7}, "c", 9}) ==
               {:sync_synced, {:types, [MyApp.Member, Module39], 7}, "c", 9}
    end

    test "any other message passes as it is" do
      lens = resolved!([])

      assert message(lens, {:sync_synced, :all, "c", nil}) == {:sync_synced, :all, "c", nil}
      assert message(lens, {:sync_resync, :model_hash}) == {:sync_resync, :model_hash}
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
      ops = [%{op: :add_enum_value, entity: Module39, attribute: :kind, value: :staff, opts: []}]
      lens = giving!(%{level: given_attribute({:field, :score}, :integer)}, [], ops)

      assert given_values(lens, member_row()) == {:ok, %{level: 12}}
      assert given_values(lens, member_row(kind: :staff)) == :none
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

    test "a patch of no field a value is computed from carries none" do
      row = member_row()
      lens = giving!(%{level: given_attribute({:field, :score}, :integer)}, attributes: [:score])

      assert [%{data: data}] = sent(lens, patch_delta(row, [:kind]), row)
      assert data == %{"$revisions": %{kind: 4}, kind: "guest"}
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

  describe "required_fields/2" do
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
    test "a row a given member has no value for isn't servable" do
      buddy = given_relationship({:reference, :member_id}, Module34)
      lens = giving!(%{buddy: buddy}, relationships: [:member])

      assert servable?(lens, member_row())
      refute servable?(lens, member_row(member_id: nil))
    end

    test "a row holding an enum value new since isn't servable" do
      lens =
        lens!([
          %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :staff, opts: []}
        ])

      refute servable?(lens, %Module39{kind: :staff})
      assert servable?(lens, %Module39{kind: :guest})
      assert servable?(lens, %Module39{kind: nil})
      assert servable?(lens, %Module34{})
    end

    test "a row holding an enum value named new that the tab has is servable" do
      lens =
        lens!([
          %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :staff, opts: []}
        ])

      assert servable?(lens, %Module39{kind: :new})
    end

    test "a row holding an enum value renamed away from new is servable, and told under new" do
      lens =
        lens!([
          %{op: :rename_enum_value, entity: Module39, attribute: :kind, from: :new, to: :guest}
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
          %{op: :add_attribute, entity: Module39, name: :kind, type: :enum, opts: [values: [:a]]},
          %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :staff, opts: []}
        ])

      assert servable?(lens, %Module39{kind: :staff})
    end

    test "a grant naming an entity type or a role new since isn't servable" do
      lens =
        lens!([
          %{op: :add_role, entity: Module39, name: :guide, opts: []},
          %{op: :create_entity, entity: Module30},
          %{op: :add_role, role: MyApp.Roles.Auditor, opts: []}
        ])

      refute servable?(lens, %RoleGrant{entity_type: Module39, role: :guide})
      refute servable?(lens, %RoleGrant{entity_type: Module30, role: :owner})
      refute servable?(lens, %RoleGrant{entity_type: nil, role: MyApp.Roles.Auditor})
      assert servable?(lens, %RoleGrant{entity_type: Module39, role: :owner})
      assert servable?(lens, %RoleGrant{entity_type: nil, role: MyApp.Roles.Admin})
    end
  end

  describe "withholds?/2" do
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

    test "a type with an enum value new since can hold rows the tab is kept from" do
      lens =
        lens!([
          %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :staff, opts: []}
        ])

      assert withholds?(lens, Module39)
      refute withholds?(lens, Module34)
      refute withholds?(lens, RoleGrant)
    end

    test "a type's enum values new since keep nothing from the tab when it never gets them" do
      new_attribute = [
        %{op: :add_attribute, entity: Module39, name: :kind, type: :enum, opts: [values: [:a]]},
        %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :staff, opts: []}
      ]

      new_type = [
        %{op: :create_entity, entity: Module39},
        %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :staff, opts: []}
      ]

      refute withholds?(lens!(new_attribute), Module39)
      refute withholds?(lens!(new_type), Module39)
    end

    test "a server-only attribute's values new since keep nothing from the tab" do
      # Module21's `balance` is server-only. The lens takes the ops as they come, so a value added
      # to it stands for one added to a server-only enum attribute, which the tab is never sent.
      lens =
        lens!([
          %{op: :add_enum_value, entity: Module21, attribute: :balance, value: :x, opts: []}
        ])

      refute withholds?(lens, Module21)
      assert servable?(lens, %Module21{balance: :x})
    end

    test "grants can be kept from the tab once a role or an entity type is new" do
      refute withholds?(
               lens!([%{op: :rename_role, entity: Module39, from: :a, to: :b}]),
               RoleGrant
             )

      assert withholds?(
               lens!([%{op: :add_role, entity: Module39, name: :guide, opts: []}]),
               RoleGrant
             )

      assert withholds?(lens!([%{op: :add_role, role: MyApp.Roles.Auditor, opts: []}]), RoleGrant)
      assert withholds?(lens!([%{op: :create_entity, entity: Module30}]), RoleGrant)
    end
  end

  describe "new_enum_values/2" do
    test "tells the values new since by attribute, without those renamed" do
      lens =
        lens!([
          %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :staff, opts: []},
          %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :coach, opts: []},
          %{op: :rename_enum_value, entity: Module39, attribute: :kind, from: :a, to: :guest},
          %{op: :rename_enum_value, entity: Module39, attribute: :size, from: :b, to: :large}
        ])

      assert new_enum_values(lens, Module39) == %{kind: [:coach, :staff]}
      assert new_enum_values(lens, Module34) == %{}
    end

    test "tells a value added and then renamed under its current name" do
      lens =
        lens!([
          %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :crew, opts: []},
          %{op: :rename_enum_value, entity: Module39, attribute: :kind, from: :crew, to: :staff}
        ])

      assert new_enum_values(lens, Module39) == %{kind: [:staff]}
    end

    test "tells no value of an attribute the tab is never sent" do
      new_attribute = [
        %{op: :add_attribute, entity: Module39, name: :kind, type: :enum, opts: [values: [:a]]},
        %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :staff, opts: []}
      ]

      # Module21's `balance` is server-only.
      server_only = [
        %{op: :add_enum_value, entity: Module21, attribute: :balance, value: :x, opts: []}
      ]

      assert new_enum_values(lens!(new_attribute), Module39) == %{}
      assert new_enum_values(lens!(server_only), Module21) == %{}
    end
  end

  describe "new_grant_values/1" do
    test "tells the entity types and the roles new since, without those renamed" do
      lens =
        lens!([
          %{op: :create_entity, entity: Module30},
          %{op: :add_role, entity: Module30, name: :owner, opts: []},
          %{op: :rename_entity, from: @trip, to: Module34},
          %{op: :add_role, entity: Module39, name: :guide, opts: []},
          %{op: :add_role, entity: Module39, name: :coach, opts: []},
          %{op: :rename_role, entity: Module39, from: :a, to: :b},
          %{op: :add_role, role: @staff, opts: []},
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

  describe "servable_members/2" do
    test "a set leaves out the rows the tab is kept from" do
      lens =
        lens!([
          %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :staff, opts: []}
        ])

      staff = %Module39{id: @id_1, kind: :staff}
      guest = %Module39{id: @id_2, kind: :guest}

      # Module40's `players` holds Module39 rows.
      row = %Module40{players: [staff, guest]}

      assert servable_members(lens, row) == %Module40{players: [guest]}
    end

    test "a set new since is left empty" do
      lens =
        lens!([
          %{op: :add_relationship, entity: Module40, name: :players, type: [Module39], opts: []}
        ])

      row = %Module40{players: [%Module39{id: @id_1, kind: :guest}]}

      assert servable_members(lens, row) == %Module40{players: []}
    end

    test "an inverse of a to-many new since is left empty" do
      lens =
        lens!([
          %{op: :add_relationship, entity: PolicyTask, name: :tags, type: [PolicyTag], opts: []}
        ])

      # Module21's `tasks` is the inverse of Module20's `tags`.
      row = %PolicyTag{tasks: [%PolicyTask{id: @id_1}]}

      assert servable_members(lens, row) == %PolicyTag{tasks: []}
    end

    test "an inverse whose name the tab has for a renamed to-many is left empty" do
      lens =
        lens!([%{op: :rename_relationship, entity: Module30, from: :followers, to: :follows}])

      follow = %Module30{id: @id_2}
      row = %Module30{followers: [%Module30{id: @id_1}], follows: [follow]}

      assert servable_members(lens, row) == %Module30{followers: [], follows: [follow]}
    end

    test "an inverse whose name the tab has for a deleted to-many is left empty" do
      built = lens!([%{op: :add_role, entity: Module30, name: :viewer, opts: []}])
      given = %{followers: given_relationship({:constant, []}, [Module30])}
      lens = put_in(built.types[Module30].given, given)
      follow = %Module30{id: @id_2}
      row = %Module30{followers: [%Module30{id: @id_1}], follows: [follow]}

      assert servable_members(lens, row) == %Module30{followers: [], follows: [follow]}
    end

    test "a set not read with the row is left as it is" do
      lens =
        lens!([
          %{op: :add_enum_value, entity: Module39, attribute: :kind, value: :staff, opts: []}
        ])

      assert servable_members(lens, %Module40{}) == %Module40{}
    end
  end

  describe "for_hash/3" do
    # Three files: the first creates Module39 with `points`, the second renames it to `score`, the
    # third renames it back, so the first and the third record one hash.
    defp history(overrides \\ %{}) do
      migrations = [
        %{
          ops: [
            %{op: :create_entity, entity: Module39},
            %{op: :add_attribute, entity: Module39, name: :points, type: :integer, opts: []}
          ],
          version: "20260101000000"
        },
        %{
          ops: [%{op: :rename_attribute, entity: Module39, from: :points, to: :score}],
          version: "20260102000000"
        },
        %{
          ops: [%{op: :rename_attribute, entity: Module39, from: :score, to: :points}],
          version: "20260103000000"
        },
        %{
          ops: [%{op: :rename_attribute, entity: Module39, from: :points, to: :score}],
          version: "20260104000000"
        }
      ]

      recorded = %{
        "20260101000000" => "h1",
        "20260102000000" => "h2",
        "20260103000000" => "h1",
        "20260104000000" => "h2"
      }

      overrides
      |> Map.get(:recorded, recorded)
      |> history(Map.get(overrides, :migrations, migrations))
    end

    test "serves a hash from the latest point that records it" do
      assert {:ok, lens} = for_hash("h1", history(), @entity_types)

      assert old_attribute(lens, Module39, :score) == :points
      assert current_type(lens, label(Module39)) == Module39
    end

    test "serves the latest point, with no file after it, through a lens that changes nothing" do
      assert {:ok, lens} = for_hash("h2", history(), @entity_types)

      assert old_attribute(lens, Module39, :score) == :score
      assert old_type(lens, Module39) == Module39
    end

    # The second file swaps `points` and `score` through a temporary name, so the first two points
    # record one hash with each value under the other's name.
    test "serves nothing for a hash whose points translate otherwise" do
      migrations = [
        %{
          ops: [
            %{op: :create_entity, entity: Module39},
            %{op: :add_attribute, entity: Module39, name: :points, type: :integer, opts: []},
            %{op: :add_attribute, entity: Module39, name: :score, type: :integer, opts: []}
          ],
          version: "20260101000000"
        },
        %{
          ops: [
            %{op: :rename_attribute, entity: Module39, from: :points, to: :tmp},
            %{op: :rename_attribute, entity: Module39, from: :score, to: :points},
            %{op: :rename_attribute, entity: Module39, from: :tmp, to: :score}
          ],
          version: "20260102000000"
        },
        %{
          ops: [
            %{
              op: :add_attribute,
              entity: Module39,
              name: :bonus,
              type: :integer,
              opts: [optional: true]
            }
          ],
          version: "20260103000000"
        }
      ]

      recorded = %{
        "20260101000000" => "h1",
        "20260102000000" => "h1",
        "20260103000000" => "h3"
      }

      assert for_hash("h1", history(recorded, migrations), @entity_types) == :error
    end

    # The second file reorders the values and the third puts them back, so the first and the third
    # record one hash, and only the first has reorders after it.
    test "serves a hash whose points differ only in the reorders after them" do
      reorder = %{
        op: :reorder_enum_values,
        entity: Module39,
        attribute: :status,
        values: [:done, :draft]
      }

      migrations = [
        %{
          ops: [
            %{op: :create_entity, entity: Module39},
            %{
              op: :add_attribute,
              entity: Module39,
              name: :status,
              type: :enum,
              opts: [values: [:draft, :done]]
            }
          ],
          version: "20260101000000"
        },
        %{ops: [reorder], version: "20260102000000"},
        %{ops: [%{reorder | values: [:draft, :done]}], version: "20260103000000"}
      ]

      recorded = %{
        "20260101000000" => "h1",
        "20260102000000" => "h2",
        "20260103000000" => "h1"
      }

      assert {:ok, lens} = for_hash("h1", history(recorded, migrations), @entity_types)
      refute reordered?(lens, Module39, :status)

      assert {:ok, reordered_lens} = for_hash("h2", history(recorded, migrations), @entity_types)
      assert reordered?(reordered_lens, Module39, :status)
    end

    # The attribute the second file deletes, the third adds again: the first and the third record
    # one hash, but only the third is servable.
    test "serves nothing for a hash one of whose points is unservable" do
      readding = [
        %{
          ops: [
            %{op: :create_entity, entity: Module39},
            %{
              op: :add_attribute,
              entity: Module39,
              name: :points,
              type: :integer,
              opts: [optional: true]
            }
          ],
          version: "20260101000000"
        },
        %{
          ops: [%{op: :delete_attribute, entity: Module39, name: :points}],
          version: "20260102000000"
        },
        %{
          ops: [
            %{
              op: :add_attribute,
              entity: Module39,
              name: :points,
              type: :integer,
              opts: [optional: true]
            }
          ],
          version: "20260103000000"
        }
      ]

      recorded = %{
        "20260101000000" => "h1",
        "20260102000000" => "h2",
        "20260103000000" => "h1"
      }

      assert for_hash("h1", history(recorded, readding), @entity_types) == :error
    end

    test "serves nothing for a hash no point records" do
      assert for_hash("h9", history(), @entity_types) == :error
    end

    test "serves nothing from a point the release has no migration for" do
      %{migrations: migrations, recorded: recorded} = history()
      without_point = history(recorded, List.delete_at(migrations, 3))

      assert for_hash("h2", without_point, @entity_types) == :error
    end

    test "serves nothing from a point before a recorded version the release lacks" do
      %{migrations: migrations, recorded: recorded} = history()
      lacking = history(Map.put(recorded, "20260105000000", "h3"), migrations)

      assert for_hash("h1", lacking, @entity_types) == :error
    end

    # A tab built at the point held the file the release no longer has, so what the rest fold to
    # isn't what it read.
    test "serves nothing from a point after a recorded version the release lacks" do
      %{migrations: migrations, recorded: recorded} = history()
      lacking = history(Map.put(recorded, "20260101120000", "h0"), migrations)

      assert for_hash("h2", lacking, @entity_types) == :error
    end

    # A file removed before the point was applied is one the tab's build never held either.
    test "serves a point after a removed version when its files fold to the hash it recorded" do
      %{migrations: migrations} = history()

      recorded =
        migrations
        |> Enum.scan({nil, Model.empty()}, fn migration, {_version, model} ->
          {migration.version, Model.fold(model, migration.ops)}
        end)
        |> Map.new(fn {version, model} -> {version, Model.hash(model)} end)

      removed = Map.put(recorded, "20251231000000", "h0")
      first_hash = recorded["20260101000000"]

      assert {:ok, lens} = for_hash(first_hash, history(removed, migrations), @entity_types)
      assert old_attribute(lens, Module39, :score) == :points
    end

    # The tab was built between the two applied files, so the older one merged after them isn't
    # in its model, though it sorts before its point.
    test "serves nothing from a point an older file was applied after" do
      create = %{
        ops: [
          %{op: :create_entity, entity: Module39},
          %{op: :add_attribute, entity: Module39, name: :points, type: :integer, opts: []}
        ],
        version: "20260101000000"
      }

      late = %{
        ops: [%{op: :rename_attribute, entity: Module39, from: :points, to: :score}],
        version: "20260102000000"
      }

      added = %{
        ops: [
          %{
            op: :add_attribute,
            entity: Module39,
            name: :kind,
            type: :string,
            opts: [optional: true]
          }
        ],
        version: "20260103000000"
      }

      built_at =
        Model.empty()
        |> Model.fold(create.ops)
        |> Model.fold(added.ops)
        |> Model.hash()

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

      assert for_hash(built_at, history(recorded, [create, late, added], applied), @entity_types) ==
               :error
    end

    # The hash a clean history records can come from a Hologram that spelled the model another way.
    test "serves a point of files applied in order whatever hash it recorded" do
      %{migrations: migrations, recorded: recorded} = history()

      applied =
        recorded
        |> Map.keys()
        |> Enum.sort()
        |> Enum.with_index(1)
        |> Map.new(fn {version, day} ->
          {version, DateTime.add(~U[2026-01-01 00:00:00Z], day, :day)}
        end)

      assert {:ok, lens} = for_hash("h1", history(recorded, migrations, applied), @entity_types)
      assert old_attribute(lens, Module39, :score) == :points
    end

    test "serves a point before a delete saying what old clients get" do
      %{migrations: migrations, recorded: recorded} = history()

      ops = [
        %{
          op: :add_attribute,
          entity: Module39,
          name: :score,
          type: :integer,
          opts: [backfill: name(:points)]
        },
        %{
          op: :delete_attribute,
          entity: Module39,
          name: :points,
          line: 3,
          opts: [old_clients_get: name(:score)]
        }
      ]

      deleting = List.replace_at(migrations, 3, %{ops: ops, version: "20260104000000"})

      assert {:ok, lens} = for_hash("h1", history(recorded, deleting), @entity_types)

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
          ops: [%{op: :delete_attribute, entity: Module39, name: :points}],
          version: "20260104000000"
        })

      assert for_hash("h1", history(recorded, deleting), @entity_types) == :error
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

      assert for_hash("h1", history, @entity_types) == :error
    end

    # A Hologram whose model term differs from the one that applied a file builds bundles under a
    # hash the table never recorded.
    test "serves a hash this Hologram works out for a point the table records another for" do
      %{migrations: migrations} = history()

      first_model = Model.fold(Model.empty(), hd(migrations).ops)

      assert {:ok, lens} =
               for_hash(Model.hash(first_model), history(), @entity_types)

      assert old_attribute(lens, Module39, :score) == :points
    end
  end

  describe "current_type/2" do
    test "an old label names the current type the tab's type became" do
      lens =
        resolved!([
          %{op: :rename_entity, from: MyApp.Member, to: Module34},
          %{op: :create_entity, entity: Module30}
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
        [%{op: :rename_entity, from: MyApp.Member, to: MyApp.Unlisted}]
        |> lens!()
        |> resolve(@entity_types)

      assert current_type(lens, "MyApp.Member") == nil
    end
  end
end
