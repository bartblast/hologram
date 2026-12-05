defmodule Hologram.Sync.Lens.RelatedTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.DB.EntityOperations, only: [add_relationship: 4]
  import Hologram.Sync.Lens.Related

  alias Hologram.DB
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Lens.StandIn
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module1
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module2
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module3
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module4
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module5
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module6

  @entity_types [Module1, Module2, Module3, Module4, Module5, Module6, Module14]

  @city {:name, [:place, :city]}
  @region {:name, [:place, :region, :name]}
  @parent_tag_count {:count, {:relationship, [:parent, :tags]}}
  @tag_count {:count, {:relationship, [:tags]}}
  @top_kind {:most_common, {:referencing, Module5, :trip}, :kind}

  defp create(entity_type, values \\ %{}) do
    values
    |> entity_type.new()
    |> DB.create!()
  end

  # The tab's trips had an attribute of each given name, deleted since, which old clients get as the
  # given term says. It may be nil.
  defp lens(members) do
    given =
      Map.new(members, fn {name, type, term} ->
        {name, given_member(name, type, term, optional: true)}
      end)

    lens_giving(given)
  end

  defp lens_giving(given) do
    entry = %{
      attributes: %{},
      enums: %{},
      given: given,
      merged: %{},
      old: Module1,
      relationships: %{},
      required: [],
      reshaped: [],
      roles: %{}
    }

    %Lens{types: %{Module1 => entry}}
  end

  defp given_member(name, type, term, opts, model \\ Model.from_modules(@entity_types)) do
    add = %{op: :add_attribute, entity_type: Module1, name: name, opts: opts, type: type}

    delete = %{
      op: :delete_attribute,
      entity_type: Module1,
      line: 3,
      name: name,
      opts: [old_clients_get: %Value{term: term}]
    }

    {:ok, stand_in} = StandIn.from_option(delete, {Model.fold_op(model, add), model})

    %{
      kind: :attribute,
      opts: opts,
      required?: opts[:optional] != true,
      stand_in: stand_in,
      type: type
    }
  end

  # A nilable :title the tab's trips had, read from the :label of the given type, which was deleted
  # after it and is what the given term says.
  defp replaced_member(term, entity_type, label_term) do
    type = [entity_type: entity_type, name: :label]
    add = Map.new([op: :add_attribute, opts: [optional: true], type: :string] ++ type)
    opts = [old_clients_get: %Value{term: label_term}]
    delete = Map.new([op: :delete_attribute, line: 4, opts: opts] ++ type)

    model = Model.from_modules(@entity_types)
    labeled_model = Model.fold_op(model, add)
    member = given_member(:title, :string, term, [optional: true], labeled_model)
    {:ok, stand_in} = StandIn.rewrite(member.stand_in, delete, Module1, {labeled_model, model})

    %{member | stand_in: stand_in}
  end

  # A :tag the tab's trips had, turned since into the to-many :tags.
  defp widened_lens(opts, option \\ []) do
    model = Model.from_modules(@entity_types)
    tags = %{entity_type: Module1, name: :tags, op: :delete_relationship, opts: []}
    tag = %{entity_type: Module1, name: :tag, op: :add_relationship, opts: opts, type: Module3}
    changes = [{:type, [Module3]} | option]

    widen = %{
      changes: changes,
      entity_type: Module1,
      line: 3,
      name: :tag,
      op: :update_relationship
    }

    rename = %{entity_type: Module1, from: :tag, op: :rename_relationship, to: :tags}

    old_model = Enum.reduce([tags, tag], model, &Model.fold_op(&2, &1))
    {:ok, lens} = Lens.build(old_model, [widen, rename])

    %{Lens.resolve(lens, @entity_types) | data_model_digest: Model.digest()}
  end

  defp create_tagged(tag_opens, values \\ %{}) do
    trip = create(Module1, values)

    tags =
      for open <- tag_opens do
        tag = create(Module3, %{open: open})
        add_relationship(Module1, trip.id, :tags, tag.id)

        tag
      end

    {trip, tags}
  end

  defp given_one(lens, trip, user_id \\ nil) do
    %{} = given = given(lens, Module1, [trip.id], user_id)

    assert Map.keys(given) == [trip.id]

    given[trip.id]
  end

  describe "given/4" do
    test "gives a value read through a to-one, with its revision" do
      place = create(Module2, %{city: "Rome"})
      trip = create(Module1, %{place_id: place.id})

      set_revisions(Module1, trip.id, %{"place_id" => 1})
      set_revisions(Module2, place.id, %{"city" => 2, "open" => 3})

      assert given_one(lens([{:city, :string, @city}]), trip) ===
               {:ok, %{city: "Rome"}, %{city: 2}}
    end

    test "gives a value read through two to-ones" do
      region = create(Module4, %{name: "Lazio"})
      place = create(Module2, %{region_id: region.id})
      trip = create(Module1, %{place_id: place.id})

      set_revisions(Module1, trip.id, %{"place_id" => 1})
      set_revisions(Module2, place.id, %{"region_id" => 3})
      set_revisions(Module4, region.id, %{"name" => 2})

      assert given_one(lens([{:region, :string, @region}]), trip) ===
               {:ok, %{region: "Lazio"}, %{region: 3}}
    end

    test "gives nil through a nil reference, with the revision of the reference" do
      place = create(Module2)
      trip = create(Module1, %{place_id: place.id})
      bare_trip = create(Module1)

      set_revisions(Module1, trip.id, %{"place_id" => 1})
      set_revisions(Module1, bare_trip.id, %{"place_id" => 4})
      set_revisions(Module2, place.id, %{"region_id" => 3})

      lens = lens([{:region, :string, @region}])

      assert given_one(lens, trip) === {:ok, %{region: nil}, %{region: 3}}
      assert given_one(lens, bare_trip) === {:ok, %{region: nil}, %{region: 4}}
    end

    test "counts a to-many and finds the most common value of the rows pointing at the row" do
      trip = create(Module1)
      empty_trip = create(Module1)

      for _index <- 1..2 do
        add_relationship(Module1, trip.id, :tags, create(Module3).id)
      end

      for {kind, revision} <- [{"bag", 5}, {"box", 7}, {"box", 6}] do
        item = create(Module5, %{kind: kind, trip_id: trip.id})

        set_revisions(Module5, item.id, %{"kind" => revision, "open" => 9, "trip_id" => 1})
      end

      lens = lens([{:kind, :string, @top_kind}, {:tag_count, :integer, @tag_count}])

      assert given_one(lens, trip) === {:ok, %{kind: "box", tag_count: 2}, %{kind: 7}}
      assert given_one(lens, empty_trip) === {:ok, %{kind: nil, tag_count: 0}, %{}}
    end

    test "reads a row of the same type, also one asked for itself" do
      parent = create(Module1, %{name: "Parent"})
      trip = create(Module1, %{name: "Trip", parent_id: parent.id})

      add_relationship(Module1, parent.id, :tags, create(Module3).id)
      add_relationship(Module1, parent.id, :tags, create(Module3, %{open: false}).id)

      lens =
        lens([
          {:parent_name, :string, {:name, [:parent, :name]}},
          {:parent_tags, :integer, @parent_tag_count}
        ])

      given = given(lens, Module1, [trip.id, parent.id, trip.id], nil)

      assert map_size(given) == 2
      assert {:ok, %{parent_name: "Parent", parent_tags: 1}, _revisions} = given[trip.id]
      assert {:ok, %{parent_name: nil}, _revisions} = given[parent.id]
    end

    test "gives every row asked for its own values" do
      rome = create(Module2, %{city: "Rome"})
      oslo = create(Module2, %{city: "Oslo"})

      [trip_1, trip_2, trip_3] =
        for place <- [rome, oslo, rome], do: create(Module1, %{place_id: place.id})

      given =
        given(lens([{:city, :string, @city}]), Module1, [trip_1.id, trip_2.id, trip_3.id], nil)

      cities = Map.new(given, fn {id, {:ok, values, _revisions}} -> {id, values.city} end)

      assert cities == %{trip_1.id => "Rome", trip_2.id => "Oslo", trip_3.id => "Rome"}
    end

    test "has none for a row reading one the user may not read through a to-one" do
      alice = create(Module14, %{email: "alice@example.com"})
      region = create(Module4, %{name: "Lazio", open: false})
      place = create(Module2, %{city: "Rome", open: false, region_id: region.id})
      open_place = create(Module2, %{city: "Oslo", region_id: region.id})
      trip = create(Module1, %{place_id: place.id})
      other_trip = create(Module1, %{place_id: open_place.id})

      create(Module6, %{place_id: place.id, user_id: alice.id})

      lens = lens([{:city, :string, @city}])

      assert given_one(lens, trip) == :none
      assert {:ok, %{city: "Rome"}, _revisions} = given_one(lens, trip, alice.id)

      region_lens = lens([{:region, :string, @region}])

      assert given_one(region_lens, trip, alice.id) == :none
      assert given_one(region_lens, other_trip) == :none
    end

    test "has none for a row whose replaced related field reads one the user may not read" do
      region = create(Module4, %{name: "Lazio"})
      hidden_region = create(Module4, %{name: "Viken", open: false})

      [trip, other_trip] =
        for %{id: region_id} <- [region, hidden_region] do
          create(Module1, %{place_id: create(Module2, %{region_id: region_id}).id})
        end

      title = replaced_member({:name, [:place, :label]}, Module2, {:name, [:region, :name]})
      lens = lens_giving(%{title: title})

      assert {:ok, %{title: "Lazio"}, _revisions} = given_one(lens, trip)
      assert given_one(lens, other_trip) == :none
    end

    # The item is in the set, so leaving it out would say something else of the rows the user reads.
    test "has none for a set with a row whose replaced field reads one the user may not read" do
      place = create(Module2, %{city: "Rome"})
      hidden_place = create(Module2, %{city: "Oslo", open: false})

      [trip, other_trip] =
        for %{id: place_id} <- [place, hidden_place] do
          trip = create(Module1, %{place_id: place_id})
          create(Module5, %{trip_id: trip.id})

          trip
        end

      term = {:most_common, {:referencing, Module5, :trip}, :label}
      title = replaced_member(term, Module5, {:name, [:trip, :place, :city]})
      lens = lens_giving(%{title: title})

      assert {:ok, %{title: "Rome"}, _revisions} = given_one(lens, trip)
      assert given_one(lens, other_trip) == :none
    end

    test "has none for a count through a to-one to a row the user may not read" do
      parent = create(Module1, %{open: false})
      trip = create(Module1, %{parent_id: parent.id})

      add_relationship(Module1, parent.id, :tags, create(Module3).id)

      assert given_one(lens([{:tag_count, :integer, @parent_tag_count}]), trip) == :none
    end

    test "leaves the rows the user may not read out of a set, with their revisions" do
      trip = create(Module1)

      for open <- [true, false, false] do
        add_relationship(Module1, trip.id, :tags, create(Module3, %{open: open}).id)
      end

      item = create(Module5, %{kind: "bag", trip_id: trip.id})

      for _index <- 1..2 do
        hidden = create(Module5, %{kind: "box", open: false, trip_id: trip.id})

        set_revisions(Module5, hidden.id, %{"kind" => 8, "trip_id" => 9})
      end

      set_revisions(Module5, item.id, %{"kind" => 2, "trip_id" => 3})

      lens = lens([{:kind, :string, @top_kind}, {:tag_count, :integer, @tag_count}])

      assert given_one(lens, trip) === {:ok, %{kind: "bag", tag_count: 1}, %{kind: 3}}
    end

    test "gives the only link of a to-one turned into a to-many, with no revision" do
      {trip, [tag]} = create_tagged([true])
      {bare_trip, []} = create_tagged([])

      for option <- [[], [old_clients_get: nil]] do
        lens = widened_lens([optional: true], option)

        assert given_one(lens, trip) === {:ok, %{tag: tag.id}, %{}}
        assert given_one(lens, bare_trip) === {:ok, %{tag: nil}, %{}}
      end
    end

    test "has none for a row with no link of a to-one the tab's model requires" do
      {trip, [tag]} = create_tagged([true])
      {bare_trip, []} = create_tagged([])
      lens = widened_lens([])

      assert given_one(lens, trip) === {:ok, %{tag: tag.id}, %{}}
      assert given_one(lens, bare_trip) == :none
    end

    test "gives what stands in for several links of a to-one, and has none without it" do
      {trip, _tags} = create_tagged([true, true])
      {_other_trip, [tag]} = create_tagged([true])

      assert given_one(widened_lens(optional: true), trip) == :none

      assert given_one(widened_lens([], old_clients_get: tag.id), trip) ===
               {:ok, %{tag: tag.id}, %{}}
    end

    test "counts only the links to rows the user may read" do
      {trip, [_hidden_tag, tag]} = create_tagged([false, true])
      {hidden_trip, _tags} = create_tagged([false])
      lens = widened_lens(optional: true)

      assert given_one(lens, trip) === {:ok, %{tag: tag.id}, %{}}
      assert given_one(lens, hidden_trip) === {:ok, %{tag: nil}, %{}}
    end

    test "has none for a row the user may not read and for one that's gone" do
      place = create(Module2, %{city: "Rome"})
      hidden = create(Module1, %{open: false, place_id: place.id})
      gone = Entity.generate_id()

      assert given(lens([{:city, :string, @city}]), Module1, [hidden.id, gone], nil) ==
               %{hidden.id => :none, gone => :none}
    end

    test "has none for a row giving nil for a member the tab's model requires" do
      place = create(Module2, %{city: "Rome"})
      trip = create(Module1, %{place_id: place.id})
      bare_trip = create(Module1)

      lens = lens_giving(%{city: given_member(:city, :string, @city, [])})

      assert {:ok, %{city: "Rome"}, _revisions} = given_one(lens, trip)
      assert given_one(lens, bare_trip) == :none
    end

    # The values the row itself has come from the same rows, so they agree with the related ones.
    test "gives the members computed from the row itself too" do
      place = create(Module2, %{city: "Rome"})
      trip = create(Module1, %{name: "Trip", place_id: place.id})

      set_revisions(Module1, trip.id, %{"name" => 5, "place_id" => 1})

      lens = lens([{:city, :string, @city}, {:title, :string, {:name, [:name]}}])

      assert {:ok, %{city: "Rome", title: "Trip"}, %{title: 5}} = given_one(lens, trip)
    end

    test "gives nothing for a type with no member read from related rows, and for no ids" do
      trip = create(Module1, %{name: "Trip"})

      assert given(lens([{:title, :string, {:name, [:name]}}]), Module1, [trip.id], nil) == %{}
      assert given(lens([{:city, :string, @city}]), Module2, [trip.id], nil) == %{}
      assert given(lens([{:city, :string, @city}]), Module1, [], nil) == %{}
    end
  end

  # The lens of a tab of an older model of the running app.
  defp current(lens), do: %{lens | data_model_digest: Model.digest()}

  defp servable_ids(lens, rows, user_id) do
    lens
    |> servable(rows, user_id)
    |> Enum.map(fn {row, _given} -> row.id end)
  end

  describe "readable_with/4" do
    test "gives the rows the user may read, with the related rows they may read" do
      place = create(Module2, %{city: "Rome"})
      trip = create(Module1, %{place_id: place.id})
      hidden = create(Module1, %{open: false, place_id: place.id})
      {tagged, [_hidden_tag, tag]} = create_tagged([false, true])

      %{given: given} =
        lens([{:city, :string, @city}, {:size, :integer, @tag_count}]).types[Module1]

      stand_ins = Map.new(given, fn {name, member} -> {name, member.stand_in} end)
      ids = [trip.id, hidden.id, tagged.id, Entity.generate_id()]

      rows = readable_with(stand_ins, Module1, ids, nil)

      row_ids =
        rows
        |> Map.keys()
        |> Enum.sort()

      assert row_ids == Enum.sort([trip.id, tagged.id])
      assert rows[trip.id].place.city == "Rome"
      assert Enum.map(rows[tagged.id].tags, & &1.id) == [tag.id]
    end

    test "gives rows without related ones for stand-ins that read none" do
      trip = create(Module1)
      id = trip.id

      assert %{^id => %Module1{id: ^id}} = readable_with(%{}, Module1, [id], nil)
      assert readable_with(%{}, Module1, [], nil) == %{}
    end
  end

  describe "servable/3" do
    test "gives each row with its values and their revisions, in order" do
      place = create(Module2, %{city: "Rome"})
      trip = create(Module1, %{place_id: place.id})
      bare_trip = create(Module1)

      set_revisions(Module1, trip.id, %{"place_id" => 1})
      set_revisions(Module1, bare_trip.id, %{"place_id" => 4})
      set_revisions(Module2, place.id, %{"city" => 2})

      lens = current(lens([{:city, :string, @city}]))

      assert servable(lens, [bare_trip, place, trip], nil) === [
               {bare_trip, {%{city: nil}, %{city: 4}}},
               {place, {%{}, %{}}},
               {trip, {%{city: "Rome"}, %{city: 2}}}
             ]
    end

    test "leaves out a row reading one the given user may not read" do
      alice = create(Module14, %{email: "alice@example.com"})
      place = create(Module2, %{city: "Rome", open: false})
      trip = create(Module1, %{place_id: place.id})

      create(Module6, %{place_id: place.id, user_id: alice.id})

      lens = current(lens([{:city, :string, @city}]))

      assert servable_ids(lens, [trip], nil) == []
      assert servable_ids(lens, [trip], alice.id) == [trip.id]
    end

    test "judges a row of a type with no value read from related rows as it was read" do
      place = create(Module2, %{city: "Rome"})
      lens = lens([{:title, :string, {:name, [:name]}}])
      trip = %{create(Module1, %{place_id: place.id}) | name: "as read"}

      assert [{^trip, {%{title: "as read"}, _revisions}}] = servable(lens, [trip], nil)
    end

    # The row is sent as it was read, and the load can find it changed since.
    test "leaves out a row read while it held no value the tab requires" do
      trip = create(Module1, %{name: "trip", place_id: create(Module2, %{city: "Rome"}).id})
      lens = current(lens([{:city, :string, @city}]))
      requiring_lens = put_in(lens.types[Module1].required, [:name])

      assert servable_ids(requiring_lens, [trip], nil) == [trip.id]
      assert servable_ids(requiring_lens, [%{trip | name: nil}], nil) == []
    end

    # What the stand-ins read may be gone, so a load could raise.
    test "leaves out the rows with values read from related ones through a lens of another model" do
      place = create(Module2, %{city: "Rome"})
      trip = create(Module1, %{place_id: place.id})
      lens = %{lens([{:city, :string, @city}]) | data_model_digest: "0ld"}

      assert servable_ids(lens, [trip, place], nil) == [place.id]
    end

    test "gives nothing for no rows" do
      assert servable(current(lens([{:city, :string, @city}])), [], nil) == []
    end
  end

  describe "servable_members/3" do
    # A parent of one trip to a place nobody may read and one to a place everybody may.
    defp create_parent do
      [hidden_trip, trip] =
        for open <- [false, true] do
          create(Module1, %{place_id: create(Module2, %{city: "Rome", open: open}).id})
        end

      {%{create(Module1) | children: [hidden_trip, trip]}, hidden_trip, trip}
    end

    test "leaves the rows the tab can't be told about out of a set" do
      {parent, _hidden_trip, trip} = create_parent()
      lens = current(lens([{:city, :string, @city}]))

      assert [%{children: [^trip]}] = servable_members(lens, [parent], nil)
    end

    test "keeps every row of a type none of whose rows the tab is kept from" do
      {parent, hidden_trip, trip} = create_parent()

      # A load would leave all of them out.
      lens = %{lens([{:tag_count, :integer, @tag_count}]) | data_model_digest: "0ld"}

      assert [%{children: [^hidden_trip, ^trip]}] = servable_members(lens, [parent], nil)
    end

    # The older copy was read before the trip had the name the tab requires.
    test "judges each copy of a row by the values it holds" do
      place = create(Module2, %{city: "Rome"})
      trip = create(Module1, %{name: "Rome trip", place_id: place.id})
      parent = create(Module1)

      rows = [%{parent | children: [trip]}, %{parent | children: [%{trip | name: nil}]}]

      lens =
        put_in(current(lens([{:city, :string, @city}])).types[Module1].required, [:name])

      assert [%{children: [^trip]}, %{children: []}] = servable_members(lens, rows, nil)
    end

    test "leaves a set that isn't loaded as it is" do
      trip = create(Module1)
      lens = current(lens([{:city, :string, @city}]))

      assert %Hologram.Entity.NotIncluded{} = trip.children
      assert servable_members(lens, [trip], nil) == [trip]
    end
  end
end
