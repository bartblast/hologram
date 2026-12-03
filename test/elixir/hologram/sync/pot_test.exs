defmodule Hologram.Sync.PotTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Sync.Pot

  alias Hologram.Entity.NotIncluded
  alias Hologram.Sync.Held
  alias Hologram.Sync.PackedIds
  alias Hologram.Sync.Pot
  alias Hologram.Test.Fixtures.Entity.Module30
  alias Hologram.Test.Fixtures.Entity.Module62, as: Catalog
  alias Hologram.Test.Fixtures.Policy.Module17, as: Project
  alias Hologram.Test.Fixtures.Policy.Module19, as: Label
  alias Hologram.Test.Fixtures.Policy.Module20, as: Task
  alias Hologram.Test.Fixtures.Policy.Module21, as: Tag

  # A project's labels are a to-many with no inverse. A task's tags are a to-many whose inverse,
  # tasks, the tag files. A Module30 follows other Module30 rows, and is followed back.
  @synced [Label, Module30, Project, Tag, Task]

  @labels {Project, :labels, Label}
  @tags {Task, :tags, Tag}
  @follows {Module30, :follows, Module30}

  @id_1 "02y1zRviSAYGVwSyzxs4pt"
  @id_2 "02y1zRviSAYGVwSyzxs4pu"
  @id_3 "02y1zRviSAYGVwSyzxs4pv"
  @id_4 "02y1zRviSAYGVwSyzxs4pw"

  defp edge(op, type, entity_id, relationship, target_id) do
    %{
      entity_id: entity_id,
      op: op,
      relationship: relationship,
      target_id: target_id,
      type: type
    }
  end

  # Rows the client's own batches created, per entity type, packed as a part names them.
  defp created(ids_by_type) do
    Map.new(ids_by_type, fn {entity_type, ids} -> {entity_type, PackedIds.pack(ids)} end)
  end

  defp held(ids_by_type) do
    Enum.reduce(ids_by_type, Held.new(), fn {entity_type, ids}, held ->
      Held.add(held, entity_type, ids)
    end)
  end

  # What the session knows of a client holding the given ids.
  defp pot(ids_by_type) do
    ids_by_type
    |> held()
    |> Pot.from_held()
  end

  # A part as `Hologram.Sync.Live.parts/7` builds it: checked ids, readable rows, the batch's
  # pairs and its pair effects given as plain values, and packed here.
  defp part(opts) do
    readable =
      opts
      |> Keyword.get(:readable, [])
      |> Enum.group_by(& &1.__struct__)
      |> Map.new(fn {entity_type, rows} -> {entity_type, Map.new(rows, &{&1.id, &1})} end)

    readable_ids =
      Map.new(readable, fn {entity_type, rows} -> {entity_type, Map.keys(rows)} end)

    checked =
      readable_ids
      |> Map.merge(Keyword.get(opts, :unreadable, %{}), fn _type, ids, more -> ids ++ more end)
      |> Map.new(fn {entity_type, ids} -> {entity_type, PackedIds.pack(ids)} end)

    moved =
      opts
      |> Keyword.get(:moved, %{})
      |> Map.new(fn {entity_type, ids} -> {entity_type, PackedIds.pack(ids)} end)

    %{
      checked: checked,
      moved: moved,
      pair_effects: pack_pairs(Keyword.get(opts, :pair_effects, %{})),
      pairs: pack_pairs(Keyword.get(opts, :pairs, %{})),
      readable: readable,
      synced_types: Keyword.get(opts, :synced_types, @synced),
      verdicts: Keyword.get(opts, :verdicts, %{}),
      written: Keyword.get(opts, :written, %{})
    }
  end

  defp pack_pairs(pairs_by_key) do
    Map.new(pairs_by_key, fn {key, pairs} -> {key, PackedIds.pack_pairs(pairs)} end)
  end

  # A note has markers, which are of a lazy type and have their notes, and markers near them.
  defmodule Marker do
    use Hologram.Entity, sync_mode: :lazy

    relationship :notes, [Hologram.Sync.PotTest.Note], inverse: markers
    relationship :near, [__MODULE__]
  end

  defmodule Note do
    use Hologram.Entity

    relationship :markers, [Hologram.Sync.PotTest.Marker]
  end

  @markers {Note, :markers, Marker}
  @near {Marker, :near, Marker}

  # Reads the given pairs, as `Hologram.Sync.Live.pairs_touching/2` answers them.
  defp read_pairs(pairs_by_key), do: fn _ids -> pack_pairs(pairs_by_key) end

  describe "admit/4" do
    test "hands over the rows the client doesn't hold, and holds them" do
      rows = [%Catalog{id: @id_1, name: "held"}, %Catalog{id: @id_2, name: "new"}]

      {news, told} = admit(pot(%{Catalog => [@id_1]}), rows, read_pairs(%{}), [Catalog])

      assert [%Catalog{id: @id_2, name: "new"}] = news.appeared
      assert %{edges: [], hidden: [], patched: [], unsynced: []} = news
      assert Held.ids(told.held, Catalog) == [@id_1, @id_2]
    end

    test "hands over rows of several types, a row among them twice once" do
      rows = [%Catalog{id: @id_1}, %Label{id: @id_2}, %Catalog{id: @id_1}]

      {news, _told} = admit(Pot.new(), rows, read_pairs(%{}), [Catalog, Label])

      assert Enum.sort_by(news.appeared, & &1.id) == [%Catalog{id: @id_1}, %Label{id: @id_2}]
    end

    test "no longer takes a row it hands over as dropped" do
      pot =
        %{Catalog => [@id_1]}
        |> pot()
        |> Pot.drop(Catalog, [@id_1])

      {_news, told} = admit(pot, [%Catalog{id: @id_1}], read_pairs(%{}), [Catalog])

      assert Held.ids(told.dropped, Catalog) == []
    end

    test "reads the pairs of the rows it hands over alone, and tells them under held rows" do
      test_pid = self()

      read_pairs = fn ids_by_type ->
        send(test_pid, {:read_pairs, ids_by_type})

        pack_pairs(%{@markers => [{@id_1, @id_2}]})
      end

      {news, _told} =
        admit(
          pot(%{Marker => [@id_3], Note => [@id_1]}),
          [%Marker{id: @id_2}, %Marker{id: @id_3}],
          read_pairs,
          [Marker, Note]
        )

      assert_received {:read_pairs, ids_by_type}
      assert ids_by_type == %{Marker => [@id_2]}
      refute_received {:read_pairs, _ids_by_type}

      assert edge(:put_relationship, Note, @id_1, "markers", @id_2) in news.edges
    end

    test "reads no pairs when nothing is handed over" do
      {news, _told} =
        admit(
          pot(%{Catalog => [@id_1]}),
          [%Catalog{id: @id_1}],
          fn _ids -> flunk("read pairs") end,
          [Catalog]
        )

      assert news == %{appeared: [], edges: [], hidden: [], patched: [], unsynced: []}
    end

    test "hands over two lazy rows naming each other's with the pair in the set" do
      rows = [%Marker{id: @id_1}, %Marker{id: @id_2}]

      {news, _told} =
        admit(
          Pot.new(),
          rows,
          read_pairs(%{@near => [{@id_1, @id_2}, {@id_2, @id_1}]}),
          [Marker, Note]
        )

      assert [
               %Marker{id: @id_1, near: [%Marker{id: @id_2}], notes: []},
               %Marker{id: @id_2, near: [%Marker{id: @id_1}], notes: []}
             ] = news.appeared
    end

    test "states the sets of an eager row it hands over of lazy rows too" do
      rows = [%Note{id: @id_1}, %Marker{id: @id_2}]

      {news, _told} =
        admit(Pot.new(), rows, read_pairs(%{@markers => [{@id_1, @id_2}]}), [Marker, Note])

      assert %Note{markers: [%Marker{id: @id_2}]} = Enum.find(news.appeared, &(&1.id == @id_1))
      assert %Marker{notes: [%Note{id: @id_1}]} = Enum.find(news.appeared, &(&1.id == @id_2))
    end

    test "states a set over the pairs rather than the rows the query read of it" do
      row = %Note{id: @id_1, markers: [%Marker{id: @id_3}]}

      {news, _told} =
        admit(
          pot(%{Marker => [@id_2, @id_3]}),
          [row],
          read_pairs(%{@markers => [{@id_1, @id_2}, {@id_1, @id_3}]}),
          [Marker, Note]
        )

      assert [%Note{markers: [%Marker{id: @id_2}, %Marker{id: @id_3}]}] = news.appeared
    end

    test "leaves rows the client doesn't hold out of the sets" do
      {news, _told} =
        admit(
          Pot.new(),
          [%Note{id: @id_1}],
          read_pairs(%{@markers => [{@id_1, @id_2}]}),
          [Marker, Note]
        )

      assert [%Note{markers: []}] = news.appeared
    end

    test "states no set of a type that isn't synced" do
      {news, _told} = admit(Pot.new(), [%Note{id: @id_1}], read_pairs(%{}), [Note])

      assert [%Note{markers: %NotIncluded{}}] = news.appeared
    end

    test "leaves out the rows the query read under a row, of a type that isn't synced too" do
      row = %Note{id: @id_1, markers: [%Marker{id: @id_2}]}

      {news, _told} = admit(pot(%{Marker => [@id_2]}), [row], read_pairs(%{}), [Note])

      assert [%Note{markers: %NotIncluded{}}] = news.appeared
    end
  end

  describe "decide/2" do
    test "hands over a row the user may read that the client doesn't hold, and holds it" do
      project = %Project{id: @id_1, name: "new", public: true}

      {news, told} = decide(Pot.new(), part(readable: [project]))

      assert [%Project{id: @id_1, name: "new"}] = news.appeared
      assert news.patched == []
      assert news.unsynced == []
      assert Held.member?(told.held, Project, @id_1)
    end

    test "patches a held row with the attributes the batch wrote" do
      project = %Project{id: @id_1, name: "renamed", public: true}
      part = part(readable: [project], written: %{@id_1 => MapSet.new(["name"])})

      {news, told} = decide(pot(%{Project => [@id_1]}), part)

      assert news.appeared == []
      assert news.patched == [{project, %{name: "renamed"}}]
      assert Held.ids(told.held, Project) == [@id_1]
    end

    test "passes over an attribute the row doesn't have" do
      project = %Project{id: @id_1, name: "renamed", public: true}
      part = part(readable: [project], written: %{@id_1 => MapSet.new(["colour"])})

      {news, _held} = decide(pot(%{Project => [@id_1]}), part)

      assert news.patched == []
    end

    test "tells nothing of a held row the batch didn't write" do
      project = %Project{id: @id_1, public: true}

      {news, told} = decide(pot(%{Project => [@id_1]}), part(readable: [project]))

      assert news == %{appeared: [], edges: [], hidden: [], patched: [], unsynced: []}
      assert Held.ids(told.held, Project) == [@id_1]
    end

    test "drops a held row the user may no longer read, and no longer holds it" do
      part = part(unreadable: %{Project => [@id_1]})

      {news, told} = decide(pot(%{Project => [@id_1, @id_2]}), part)

      assert news.unsynced == [{@id_1, Project}]
      assert Held.ids(told.held, Project) == [@id_2]
    end

    test "tells nothing of a row it doesn't hold that the user may not read" do
      part = part(unreadable: %{Project => [@id_1]})

      {news, told} = decide(Pot.new(), part)

      assert news == %{appeared: [], edges: [], hidden: [], patched: [], unsynced: []}
      assert told == Pot.new()
    end

    test "hands a row over with its sets, holding only the rows the client holds once told" do
      project = %Project{id: @id_1, public: true}
      appearing_label = %Label{id: @id_4}

      part =
        part(
          readable: [project, appearing_label],
          pairs: %{@labels => [{@id_1, @id_2}, {@id_1, @id_3}, {@id_1, @id_4}]}
        )

      {news, _held} = decide(pot(%{Label => [@id_2]}), part)

      handed_project = Enum.find(news.appeared, &(&1.id == @id_1))

      assert Enum.map(handed_project.labels, & &1.id) == [@id_2, @id_4]
    end

    test "hands a row over with its inverse sets" do
      tag = %Tag{id: @id_3}
      part = part(readable: [tag], pairs: %{@tags => [{@id_1, @id_3}, {@id_2, @id_3}]})

      {news, _held} = decide(pot(%{Task => [@id_1]}), part)

      assert [%Tag{tasks: [%Task{id: @id_1}]}] = news.appeared
    end

    test "hands a row over with no set of a type sync doesn't send" do
      project = %Project{id: @id_1, public: true}

      part =
        part(readable: [project], pairs: %{@labels => [{@id_1, @id_2}]}, synced_types: [Project])

      {news, _held} = decide(pot(%{Label => [@id_2]}), part)

      assert [%Project{labels: %NotIncluded{}}] = news.appeared
    end

    test "tells a pair the batch added when the client holds both ends" do
      part =
        part(
          readable: [%Project{id: @id_1, public: true}],
          pair_effects: %{@labels => [{@id_1, @id_2}]},
          pairs: %{@labels => [{@id_1, @id_2}]}
        )

      {news, _held} = decide(pot(%{Label => [@id_2], Project => [@id_1]}), part)

      assert news.edges == [edge(:put_relationship, Project, @id_1, "labels", @id_2)]
    end

    test "doesn't tell an added pair naming a row the client doesn't hold" do
      part =
        part(
          readable: [%Project{id: @id_1, public: true}],
          pair_effects: %{@labels => [{@id_1, @id_2}]},
          pairs: %{@labels => [{@id_1, @id_2}]}
        )

      {news, _held} = decide(pot(%{Project => [@id_1]}), part)

      assert news.edges == []
    end

    test "tells a pair the batch removed when the client holds the other end" do
      part =
        part(
          readable: [%Project{id: @id_1, public: true}],
          pair_effects: %{@labels => [{@id_1, @id_2}]}
        )

      {news, _held} = decide(pot(%{Label => [@id_2], Project => [@id_1]}), part)

      assert news.edges == [edge(:unsync_relationship, Project, @id_1, "labels", @id_2)]
    end

    test "tells a pair removed with a row the client drops in the same batch" do
      part =
        part(
          readable: [%Project{id: @id_1, public: true}],
          unreadable: %{Label => [@id_2]},
          pair_effects: %{@labels => [{@id_1, @id_2}]}
        )

      {news, _held} = decide(pot(%{Label => [@id_2], Project => [@id_1]}), part)

      assert news.edges == [edge(:unsync_relationship, Project, @id_1, "labels", @id_2)]
      assert news.unsynced == [{@id_2, Label}]
    end

    test "never names a row the client never held in a removed pair" do
      part =
        part(
          readable: [%Project{id: @id_1, public: true}],
          pair_effects: %{@labels => [{@id_1, @id_2}]}
        )

      {news, _held} = decide(pot(%{Project => [@id_1]}), part)

      assert news.edges == []
    end

    test "tells a pair under its target too, when the target files an inverse of it" do
      part =
        part(
          readable: [%Task{id: @id_1}, %Tag{id: @id_2}],
          pair_effects: %{@tags => [{@id_1, @id_2}]},
          pairs: %{@tags => [{@id_1, @id_2}]}
        )

      {news, _held} = decide(pot(%{Tag => [@id_2], Task => [@id_1]}), part)

      assert news.edges == [
               edge(:put_relationship, Task, @id_1, "tags", @id_2),
               edge(:put_relationship, Tag, @id_2, "tasks", @id_1)
             ]
    end

    test "tells no pair under a row it hands over whole, whose sets say it" do
      part =
        part(
          readable: [%Project{id: @id_1, public: true}],
          pair_effects: %{@labels => [{@id_1, @id_2}]},
          pairs: %{@labels => [{@id_1, @id_2}]}
        )

      {news, _held} = decide(pot(%{Label => [@id_2]}), part)

      assert news.edges == []
      assert [%Project{labels: [%Label{id: @id_2}]}] = news.appeared
    end

    test "files a row it hands over under the held rows whose sets hold it" do
      part =
        part(
          readable: [%Label{id: @id_2}, %Task{id: @id_3}],
          pairs: %{@labels => [{@id_1, @id_2}, {@id_4, @id_2}], @tags => [{@id_3, @id_4}]}
        )

      {news, _held} = decide(pot(%{Project => [@id_1], Tag => [@id_4]}), part)

      assert news.edges == [
               edge(:put_relationship, Project, @id_1, "labels", @id_2),
               edge(:put_relationship, Tag, @id_4, "tasks", @id_3)
             ]
    end

    test "takes a row it drops out of the held rows whose sets hold it" do
      part =
        part(
          unreadable: %{Label => [@id_2], Task => [@id_3]},
          pairs: %{@labels => [{@id_1, @id_2}], @tags => [{@id_3, @id_4}]}
        )

      held = held(%{Label => [@id_2], Project => [@id_1], Tag => [@id_4], Task => [@id_3]})

      {news, _held} = decide(Pot.from_held(held), part)

      assert news.edges == [
               edge(:unsync_relationship, Project, @id_1, "labels", @id_2),
               edge(:unsync_relationship, Tag, @id_4, "tasks", @id_3)
             ]
    end

    test "files a row of a to-many onto its own type under the held rows at either end" do
      part =
        part(
          readable: [%Module30{id: @id_1, body: "new"}],
          pairs: %{@follows => [{@id_1, @id_2}, {@id_2, @id_1}]}
        )

      {news, _held} = decide(pot(%{Module30 => [@id_2]}), part)

      assert news.edges == [
               edge(:put_relationship, Module30, @id_2, "followers", @id_1),
               edge(:put_relationship, Module30, @id_2, "follows", @id_1)
             ]

      assert [%Module30{followers: [%Module30{id: @id_2}], follows: [%Module30{id: @id_2}]}] =
               news.appeared
    end

    test "tells a removed pair naming a row the client was told to drop earlier" do
      dropping = part(readable: [%Task{id: @id_1}], unreadable: %{Tag => [@id_2]})

      {_news, told} = decide(pot(%{Tag => [@id_2], Task => [@id_1]}), dropping)

      removing =
        part(readable: [%Task{id: @id_1}], pair_effects: %{@tags => [{@id_1, @id_2}]})

      {news, _told} = decide(told, removing)

      assert news.edges == [edge(:unsync_relationship, Task, @id_1, "tags", @id_2)]
    end

    test "tells a removed pair naming a dropped row handed over again in the same batch" do
      dropping = part(readable: [%Task{id: @id_1}], unreadable: %{Tag => [@id_2]})

      {_news, told} = decide(pot(%{Tag => [@id_2], Task => [@id_1]}), dropping)

      handing_over_and_removing =
        part(
          readable: [%Task{id: @id_1}, %Tag{id: @id_2}],
          pair_effects: %{@tags => [{@id_1, @id_2}]}
        )

      {news, after_batch} = decide(told, handing_over_and_removing)

      assert news.edges == [edge(:unsync_relationship, Task, @id_1, "tags", @id_2)]
      assert after_batch.dropped == Held.new()
    end

    test "tells a removed pair under a held target when its dropped source is all of its type" do
      dropping = part(readable: [%Tag{id: @id_2}], unreadable: %{Task => [@id_1]})

      {_news, told} = decide(pot(%{Tag => [@id_2], Task => [@id_1]}), dropping)

      removing = part(readable: [%Tag{id: @id_2}], pair_effects: %{@tags => [{@id_1, @id_2}]})

      {news, _told} = decide(told, removing)

      assert news.edges == [edge(:unsync_relationship, Tag, @id_2, "tasks", @id_1)]
    end

    test "files a row handed over and a row dropped of one type under the held row naming both" do
      part =
        part(
          readable: [%Task{id: @id_1}, %Tag{id: @id_3}],
          unreadable: %{Tag => [@id_4]},
          pairs: %{@tags => [{@id_1, @id_3}, {@id_1, @id_4}]}
        )

      {news, _told} = decide(pot(%{Tag => [@id_4], Task => [@id_1]}), part)

      assert news.edges == [
               edge(:put_relationship, Task, @id_1, "tags", @id_3),
               edge(:unsync_relationship, Task, @id_1, "tags", @id_4)
             ]

      assert [%Tag{id: @id_3, tasks: [%Task{id: @id_1}]}] = news.appeared
    end

    test "forgets a dropped row once it is handed over again" do
      dropping = part(unreadable: %{Tag => [@id_2]})
      handing_over = part(readable: [%Tag{id: @id_2}])

      {_news, dropped} = decide(pot(%{Tag => [@id_2]}), dropping)
      {_news, handed_over} = decide(dropped, handing_over)

      assert Held.ids(dropped.dropped, Tag) == [@id_2]
      assert handed_over.dropped == Held.new()
      assert Held.ids(handed_over.held, Tag) == [@id_2]
    end

    test "tells a removed pair under the target that files an inverse of it" do
      part =
        part(
          readable: [%Task{id: @id_1}, %Tag{id: @id_2}],
          pair_effects: %{@tags => [{@id_1, @id_2}]}
        )

      {news, _told} = decide(pot(%{Tag => [@id_2], Task => [@id_1]}), part)

      assert news.edges == [
               edge(:unsync_relationship, Task, @id_1, "tags", @id_2),
               edge(:unsync_relationship, Tag, @id_2, "tasks", @id_1)
             ]
    end

    test "tells nothing of a pair effect under a row the client doesn't hold" do
      part =
        part(
          readable: [%Task{id: @id_1}],
          unreadable: %{Tag => [@id_2]},
          pair_effects: %{@tags => [{@id_1, @id_2}]},
          pairs: %{@tags => [{@id_1, @id_2}]}
        )

      {news, _told} = decide(pot(%{Task => [@id_1]}), part)

      assert news.edges == []
    end

    test "takes a pair still there out of the held end's set when its other end is dropped" do
      part =
        part(
          readable: [%Project{id: @id_1, public: true}],
          unreadable: %{Label => [@id_2]},
          pair_effects: %{@labels => [{@id_1, @id_2}]},
          pairs: %{@labels => [{@id_1, @id_2}]}
        )

      {news, _told} = decide(pot(%{Label => [@id_2], Project => [@id_1]}), part)

      assert news.edges == [edge(:unsync_relationship, Project, @id_1, "labels", @id_2)]
    end

    test "tells a fact the batch names twice once" do
      part =
        part(
          readable: [%Task{id: @id_1}],
          pair_effects: %{@tags => [{@id_1, @id_2}]},
          pairs: %{@tags => [{@id_1, @id_2}]}
        )

      {news, _told} = decide(pot(%{Tag => [@id_2]}), part)

      assert news.edges == [edge(:put_relationship, Tag, @id_2, "tasks", @id_1)]
    end

    test "hands a row paired with itself over with itself in its sets, and tells no pair" do
      part =
        part(
          readable: [%Module30{id: @id_1, body: "self"}],
          pairs: %{@follows => [{@id_1, @id_1}]}
        )

      {news, _told} = decide(Pot.new(), part)

      assert news.edges == []

      assert [%Module30{followers: [%Module30{id: @id_1}], follows: [%Module30{id: @id_1}]}] =
               news.appeared
    end

    test "changes nothing, and hands over and drops nothing again, when the same trusted part is decided twice" do
      part =
        part(
          readable: [%Project{id: @id_1, name: "renamed", public: true}, %Label{id: @id_3}],
          unreadable: %{Label => [@id_2]},
          written: %{@id_1 => MapSet.new(["name"])},
          pairs: %{@labels => [{@id_1, @id_3}]}
        )

      {first_news, first} = decide(pot(%{Label => [@id_2], Project => [@id_1]}), part)
      {second_news, second} = decide(first, part)

      assert second == first
      assert second_news.patched == first_news.patched
      assert second_news.appeared == []
      assert second_news.unsynced == []
    end
  end

  describe "decide/3" do
    test "hands every row the user may read over whole when held isn't trusted, filed under held rows" do
      project = %Project{id: @id_1, name: "renamed", public: true}

      part =
        part(
          readable: [project, %Label{id: @id_2}],
          written: %{@id_1 => MapSet.new(["name"])},
          pairs: %{@labels => [{@id_1, @id_2}]}
        )

      {news, told} =
        decide(pot(%{Label => [@id_2], Project => [@id_1]}), part, trust_held?: false)

      # Rows go out in id order within each type, the types in no order.
      appeared_ids =
        news.appeared
        |> Enum.map(& &1.id)
        |> Enum.sort()

      assert appeared_ids == [@id_1, @id_2]
      assert news.patched == []
      assert news.edges == []
      assert %Project{labels: [%Label{id: @id_2}]} = Enum.find(news.appeared, &(&1.id == @id_1))
      assert Held.ids(told.held, Project) == [@id_1]
    end

    test "files a row handed over whole when held isn't trusted under the held rows naming it" do
      part = part(readable: [%Label{id: @id_2}], pairs: %{@labels => [{@id_1, @id_2}]})

      {news, _told} =
        decide(pot(%{Label => [@id_2], Project => [@id_1]}), part, trust_held?: false)

      assert news.edges == [edge(:put_relationship, Project, @id_1, "labels", @id_2)]
    end

    test "still drops a held row the user may no longer read when held isn't trusted" do
      part = part(unreadable: %{Project => [@id_1]})

      {news, _told} = decide(pot(%{Project => [@id_1]}), part, trust_held?: false)

      assert news.unsynced == [{@id_1, Project}]
    end

    test "tells by hash the moved rows the user may not read that the client isn't taken to hold" do
      part =
        part(
          moved: %{Project => [@id_3, @id_1, @id_2]},
          readable: [%Project{id: @id_2, public: true}],
          unreadable: %{Project => [@id_1, @id_3]}
        )

      {news, told} = decide(pot(%{Project => [@id_3]}), part, hidden_salt: "q3Vx")

      assert news.hidden == [{Project, "q3Vx", [@id_1]}]
      assert news.unsynced == [{@id_3, Project}]
      assert Held.ids(told.dropped, Project) == [@id_3]
    end

    test "tells nothing by hash of a row the batch checked but didn't move" do
      part = part(unreadable: %{Project => [@id_1]})

      {news, _told} = decide(Pot.new(), part, hidden_salt: "q3Vx")

      assert news.hidden == []
    end

    test "tells nothing by hash without a salt" do
      part = part(moved: %{Project => [@id_1]}, unreadable: %{Project => [@id_1]})

      {news, _told} = decide(Pot.new(), part)

      assert news.hidden == []
    end
  end

  describe "decide/3 - a lazy type" do
    test "tells nothing of a row the user may read that the client doesn't hold" do
      part =
        part(
          readable: [%Catalog{id: @id_1, name: "new"}],
          written: %{@id_1 => MapSet.new(["name"])}
        )

      {news, told} = decide(Pot.new(), part)

      assert news == %{appeared: [], edges: [], hidden: [], patched: [], unsynced: []}
      assert Held.ids(told.held, Catalog) == []
    end

    test "tells nothing of a row the client doesn't hold when held isn't trusted" do
      part =
        part(
          readable: [%Catalog{id: @id_1, name: "new"}],
          written: %{@id_1 => MapSet.new(["name"])}
        )

      {news, told} = decide(Pot.new(), part, trust_held?: false)

      assert news == %{appeared: [], edges: [], hidden: [], patched: [], unsynced: []}
      assert Held.ids(told.held, Catalog) == []
    end

    test "patches a held row with the attributes the batch wrote" do
      catalog = %Catalog{id: @id_1, name: "renamed"}
      part = part(readable: [catalog], written: %{@id_1 => MapSet.new(["name"])})

      {news, _told} = decide(pot(%{Catalog => [@id_1]}), part)

      assert news.appeared == []
      assert news.patched == [{catalog, %{name: "renamed"}}]
    end

    test "hands a held row over whole when held isn't trusted" do
      part =
        part(
          readable: [%Catalog{id: @id_1, name: "new"}, %Catalog{id: @id_2, name: "new"}],
          written: %{@id_1 => MapSet.new(["name"]), @id_2 => MapSet.new(["name"])}
        )

      {news, told} = decide(pot(%{Catalog => [@id_1]}), part, trust_held?: false)

      assert [%Catalog{id: @id_1}] = news.appeared
      assert news.patched == []
      assert Held.ids(told.held, Catalog) == [@id_1]
    end

    test "drops a held row the user may no longer read" do
      part = part(unreadable: %{Catalog => [@id_1]})

      {news, told} = decide(pot(%{Catalog => [@id_1]}), part)

      assert news.unsynced == [{@id_1, Catalog}]
      assert Held.ids(told.held, Catalog) == []
    end

    # The client files it itself once the batch is confirmed.
    test "hands a created row the user may read over whole, and holds it" do
      part =
        part(
          readable: [%Catalog{id: @id_1, name: "new"}, %Catalog{id: @id_2, name: "new"}],
          written: %{@id_1 => MapSet.new(["name"]), @id_2 => MapSet.new(["name"])}
        )

      {news, told} = decide(Pot.new(), part, created: created(%{Catalog => [@id_1]}))

      assert [%Catalog{id: @id_1}] = news.appeared
      assert news.patched == []
      assert Held.ids(told.held, Catalog) == [@id_1]
    end
  end

  describe "decide/3 - sets of a lazy type" do
    test "hands an eager row over with the held rows of its set" do
      part =
        part(
          readable: [%Note{id: @id_1}],
          pairs: %{@markers => [{@id_1, @id_2}, {@id_1, @id_3}]},
          synced_types: [Marker, Note]
        )

      {news, _told} = decide(pot(%{Marker => [@id_2]}), part)

      assert [%Note{markers: [%Marker{id: @id_2}]}] = news.appeared
    end
  end

  describe "decide/3 - rows the client's own batches created" do
    test "drops a created row the user may not read, among the dropped" do
      part = part(unreadable: %{Project => [@id_1]})

      {news, told} = decide(Pot.new(), part, created: created(%{Project => [@id_1]}))

      assert news.unsynced == [{@id_1, Project}]
      assert Held.ids(told.held, Project) == []
      assert Held.ids(told.dropped, Project) == [@id_1]
    end

    test "hands a created row the user may read over whole, and holds it" do
      project = %Project{id: @id_1, name: "new", public: true}

      {news, told} =
        decide(Pot.new(), part(readable: [project]), created: created(%{Project => [@id_1]}))

      assert [%Project{id: @id_1}] = news.appeared
      assert news.unsynced == []
      assert Held.ids(told.held, Project) == [@id_1]
    end

    test "drops a created row once when it is held" do
      part = part(unreadable: %{Project => [@id_1]})

      {news, _told} =
        decide(pot(%{Project => [@id_1]}), part, created: created(%{Project => [@id_1]}))

      assert news.unsynced == [{@id_1, Project}]
    end

    test "tells nothing of a created row it holds that the user may read and the batch didn't write" do
      project = %Project{id: @id_1, public: true}

      {news, _told} =
        decide(pot(%{Project => [@id_1]}), part(readable: [project]),
          created: created(%{Project => [@id_1]})
        )

      assert news == %{appeared: [], edges: [], hidden: [], patched: [], unsynced: []}
    end

    # A catch-up's chunk has the rows an earlier chunk settled taken out of what it checked.
    test "drops a created row the part doesn't check" do
      {news, _told} = decide(Pot.new(), part([]), created: created(%{Project => [@id_1]}))

      assert news.unsynced == [{@id_1, Project}]
    end

    test "drops created rows in id order beside the held rows of the type it drops" do
      part = part(unreadable: %{Project => [@id_1, @id_3]})

      {news, _told} =
        decide(pot(%{Project => [@id_3]}), part, created: created(%{Project => [@id_1]}))

      assert news.unsynced == [{@id_1, Project}, {@id_3, Project}]
    end

    test "takes a dropped created row out of the held rows whose sets hold it" do
      part = part(unreadable: %{Label => [@id_2]}, pairs: %{@labels => [{@id_1, @id_2}]})

      {news, _told} =
        decide(pot(%{Project => [@id_1]}), part, created: created(%{Label => [@id_2]}))

      assert news.edges == [edge(:unsync_relationship, Project, @id_1, "labels", @id_2)]
    end

    test "drops a created row by id alone when given a salt" do
      part = part(moved: %{Project => [@id_1, @id_2]}, unreadable: %{Project => [@id_1, @id_2]})

      {news, _told} =
        decide(Pot.new(), part, created: created(%{Project => [@id_1]}), hidden_salt: "q3Vx")

      assert news.hidden == [{Project, "q3Vx", [@id_2]}]
      assert news.unsynced == [{@id_1, Project}]
    end
  end

  describe "drop/3 and hand_over/3" do
    test "move rows between held and dropped" do
      dropped = drop(pot(%{Project => [@id_1, @id_2]}), Project, [@id_1, @id_3])

      assert Held.ids(dropped.held, Project) == [@id_2]
      assert Held.ids(dropped.dropped, Project) == [@id_1, @id_3]

      handed_over = hand_over(dropped, Project, [@id_3])

      assert Held.ids(handed_over.held, Project) == [@id_2, @id_3]
      assert Held.ids(handed_over.dropped, Project) == [@id_1]
    end
  end

  describe "reread/4" do
    test "hands over the rows read that the client doesn't hold, and drops the held ones left out" do
      rows = [%Project{id: @id_1, public: true}, %Project{id: @id_2, public: true}]

      {news, told} =
        reread(pot(%{Project => [@id_2, @id_3]}), Project, rows, fn _ids -> %{} end)

      assert Enum.map(news.appeared, & &1.id) == [@id_1]
      assert news.unsynced == [{@id_3, Project}]
      assert news.patched == []
      assert Held.ids(told.held, Project) == [@id_1, @id_2]
      assert Held.ids(told.dropped, Project) == [@id_3]
    end

    test "reads the pairs of the rows it hands over and drops, and tells them under held rows" do
      rows = [%Label{id: @id_2}]
      test_pid = self()

      read_pairs = fn ids_by_type ->
        send(test_pid, {:read_pairs, ids_by_type})

        %{@labels => PackedIds.pack_pairs([{@id_1, @id_2}, {@id_1, @id_3}])}
      end

      {news, _told} =
        reread(pot(%{Label => [@id_3], Project => [@id_1]}), Label, rows, read_pairs)

      assert_received {:read_pairs, %{Label => [@id_2, @id_3]}}

      assert news.edges == [
               edge(:put_relationship, Project, @id_1, "labels", @id_2),
               edge(:unsync_relationship, Project, @id_1, "labels", @id_3)
             ]
    end

    # Neither is held before the reread, so each stays in the other's set only when sets are judged
    # by what the client holds after it.
    test "hands over rows naming each other with each other in their sets" do
      rows = [
        %Module30{id: @id_1, follows: [%Module30{id: @id_2}]},
        %Module30{id: @id_2, follows: [%Module30{id: @id_1}]}
      ]

      {news, _told} = reread(Pot.new(), Module30, rows, fn _ids -> %{} end)

      assert [
               %Module30{id: @id_1, follows: [%Module30{id: @id_2}]},
               %Module30{id: @id_2, follows: [%Module30{id: @id_1}]}
             ] = news.appeared
    end

    test "reads no pairs when nothing is handed over or dropped" do
      rows = [%Label{id: @id_2}]

      {news, _told} =
        reread(pot(%{Label => [@id_2]}), Label, rows, fn _ids -> flunk("read pairs") end)

      assert news == %{appeared: [], edges: [], hidden: [], patched: [], unsynced: []}
    end

    test "hands a row over with its sets holding only the rows the client holds" do
      rows = [%Project{id: @id_1, labels: [%Label{id: @id_2}, %Label{id: @id_3}], public: true}]

      {news, _told} = reread(pot(%{Label => [@id_3]}), Project, rows, fn _ids -> %{} end)

      assert [%Project{labels: [%Label{id: @id_3}]}] = news.appeared
    end
  end

  describe "reread/5" do
    test "hands every row read over when held isn't trusted" do
      rows = [%Label{id: @id_2}]

      {news, _told} =
        reread(pot(%{Label => [@id_2]}), Label, rows, fn _ids -> %{} end, trust_held?: false)

      assert Enum.map(news.appeared, & &1.id) == [@id_2]
    end
  end

  describe "reread/5 - sets of a lazy type" do
    test "hands a row over with the held rows of its set" do
      pairs = %{@markers => [{@id_1, @id_2}, {@id_1, @id_3}]}

      {news, _told} =
        reread(pot(%{Marker => [@id_2]}), Note, [%Note{id: @id_1}], read_pairs(pairs),
          synced_types: [Marker, Note]
        )

      assert [%Note{markers: [%Marker{id: @id_2}]}] = news.appeared
    end
  end

  describe "verdict_rows/2" do
    test "returns the held rows the part carries verdicts of, each with them" do
      held_project = %Project{id: @id_1, public: true}
      new_project = %Project{id: @id_2, public: true}

      part =
        part(
          readable: [held_project, new_project],
          unreadable: %{Project => [@id_3]},
          verdicts: %{Project => %{@id_1 => %{"archive" => true}, @id_2 => %{"archive" => false}}}
        )

      assert verdict_rows(pot(%{Project => [@id_1, @id_3]}), part) == [
               {held_project, %{"archive" => true}}
             ]
    end
  end

  describe "row_seq/1" do
    test "of the last update, or of the creation for a row without one" do
      assert row_seq(%Catalog{server_created_seq: 3, server_updated_seq: 7}) == 7
      assert row_seq(%Catalog{server_created_seq: 3, server_updated_seq: nil}) == 3
    end
  end

  describe "verify/5" do
    defp verify_rows(pot, rows, presented, pairs \\ %{}) do
      verify(pot, rows, presented, read_pairs(pairs), [Catalog, Marker, Note])
    end

    test "holds a row with the number the client holds, and puts nothing of it" do
      row = %Catalog{id: @id_1, server_created_seq: 3}

      {news, _links, told} = verify_rows(Pot.new(), [row], %{Catalog => %{@id_1 => 3}})

      assert %{appeared: [], edges: [], hidden: [], unsynced: []} = news
      assert [{%Catalog{id: @id_1}, changes}] = news.patched
      assert changes == %{}
      assert Held.ids(told.held, Catalog) == [@id_1]
    end

    test "hands over a row with another number than the client's, or with none" do
      rows = [
        %Catalog{id: @id_1, server_created_seq: 3, server_updated_seq: 9},
        %Catalog{id: @id_2, server_created_seq: 3},
        %Catalog{id: @id_3, server_created_seq: 3}
      ]

      presented = %{Catalog => %{@id_1 => 3, @id_2 => nil, @id_3 => 4}}

      {news, _links, told} = verify_rows(Pot.new(), rows, presented)

      assert Enum.map(news.appeared, & &1.id) == [@id_1, @id_2, @id_3]
      assert news.patched == []
      assert Held.ids(told.held, Catalog) == [@id_1, @id_2, @id_3]
    end

    test "hands over a row with no number though the client has none of it" do
      {news, _links, _told} =
        verify_rows(Pot.new(), [%Catalog{id: @id_1}], %{Catalog => %{@id_1 => nil}})

      assert [%Catalog{id: @id_1}] = news.appeared
      assert news.patched == []
    end

    test "tells to drop a row the user may not read, and keeps no note of one it didn't hold" do
      test_pid = self()

      read_pairs = fn ids_by_type ->
        send(test_pid, {:read_pairs, ids_by_type})
        pack_pairs(%{})
      end

      {news, _links, told} =
        verify(Pot.new(), [], %{Catalog => %{@id_1 => 3}}, read_pairs, [Catalog])

      assert news.unsynced == [{@id_1, Catalog}]
      assert news.edges == []
      assert Held.ids(told.held, Catalog) == []
      assert Held.ids(told.dropped, Catalog) == []
      refute_received {:read_pairs, _ids}
    end

    test "removes the pairs naming a held row to drop, and none naming one not held" do
      pairs = %{@markers => [{@id_1, @id_2}, {@id_1, @id_3}]}
      presented = %{Marker => %{@id_2 => 3, @id_3 => 3}}
      test_pid = self()

      read_pairs = fn ids ->
        send(test_pid, {:read_pairs, ids})
        pack_pairs(pairs)
      end

      pot = pot(%{Marker => [@id_2], Note => [@id_1]})

      {news, _links, told} = verify(pot, [], presented, read_pairs, [Catalog, Marker, Note])

      assert_received {:read_pairs, ids}
      assert ids == %{Marker => [@id_2]}
      assert news.edges == [edge(:unsync_relationship, Note, @id_1, "markers", @id_2)]
      assert news.unsynced == [{@id_2, Marker}, {@id_3, Marker}]
      assert Held.ids(told.held, Marker) == []
      assert Held.ids(told.dropped, Marker) == [@id_2]
    end

    test "states the sets of every row, naming rows presented with it" do
      rows = [
        %Marker{id: @id_1, server_created_seq: 3},
        %Marker{id: @id_2, server_created_seq: 8}
      ]

      presented = %{Marker => %{@id_1 => 3, @id_2 => 5}}
      pairs = %{@near => [{@id_1, @id_2}, {@id_2, @id_1}, {@id_1, @id_3}]}

      {news, _links, _told} = verify_rows(Pot.new(), rows, presented, pairs)

      assert [{%Marker{id: @id_1}, changes}] = news.patched
      assert changes == %{near: [%Marker{id: @id_2}], notes: []}
      assert [%Marker{id: @id_2, near: [%Marker{id: @id_1}]}] = news.appeared
      assert news.edges == []
    end

    test "tells the pairs naming a row, filed under the rows the client holds" do
      rows = [%Marker{id: @id_2, server_created_seq: 3}]

      {news, _links, _told} =
        verify_rows(pot(%{Note => [@id_1]}), rows, %{Marker => %{@id_2 => 3}}, %{
          @markers => [{@id_1, @id_2}]
        })

      assert news.edges == [edge(:put_relationship, Note, @id_1, "markers", @id_2)]
    end

    test "links the rows presented with each other, whatever number the client holds of them" do
      rows = [
        %Marker{id: @id_1, server_created_seq: 3},
        %Marker{id: @id_2, server_created_seq: 8}
      ]

      presented = %{Marker => %{@id_1 => 3, @id_2 => 5}}
      pairs = %{@near => [{@id_1, @id_2}, {@id_2, @id_1}, {@id_1, @id_3}]}

      {_news, links, _told} = verify_rows(Pot.new(), rows, presented, pairs)

      assert links == [
               edge(:put_relationship, Marker, @id_1, "near", @id_2),
               edge(:put_relationship, Marker, @id_2, "near", @id_1)
             ]
    end

    test "links a row presented with the ones presented before it, both ways" do
      pairs = %{@near => [{@id_1, @id_2}, {@id_2, @id_1}]}
      first = [%Marker{id: @id_1, server_created_seq: 3}]
      second = [%Marker{id: @id_2, server_created_seq: 3}]

      {_news, first_links, told} =
        verify_rows(Pot.new(), first, %{Marker => %{@id_1 => 3}}, pairs)

      assert first_links == []

      {_news, second_links, _told} = verify_rows(told, second, %{Marker => %{@id_2 => 3}}, pairs)

      assert second_links == [
               edge(:put_relationship, Marker, @id_1, "near", @id_2),
               edge(:put_relationship, Marker, @id_2, "near", @id_1)
             ]
    end

    test "links a row under the rows the client holds, and no row to drop" do
      rows = [%Marker{id: @id_2, server_created_seq: 3}]
      presented = %{Marker => %{@id_2 => 3, @id_3 => 3}}
      pairs = %{@markers => [{@id_1, @id_2}, {@id_1, @id_3}]}

      {_news, links, _told} =
        verify_rows(pot(%{Marker => [@id_3], Note => [@id_1]}), rows, presented, pairs)

      assert links == [
               edge(:put_relationship, Note, @id_1, "markers", @id_2),
               edge(:put_relationship, Marker, @id_2, "notes", @id_1)
             ]
    end

    test "no longer takes a row it holds as dropped, and keeps the other held rows" do
      pot =
        %{Catalog => [@id_1, @id_2]}
        |> pot()
        |> Pot.drop(Catalog, [@id_1])

      row = %Catalog{id: @id_1, server_created_seq: 3}
      {_news, _links, told} = verify_rows(pot, [row], %{Catalog => %{@id_1 => 3}})

      assert Held.ids(told.dropped, Catalog) == []
      assert Held.ids(told.held, Catalog) == [@id_1, @id_2]
    end

    test "reads no pairs when nothing is presented" do
      {news, links, told} =
        verify(Pot.new(), [], %{}, fn _ids -> flunk("read pairs") end, [Catalog])

      assert news == %{appeared: [], edges: [], hidden: [], patched: [], unsynced: []}
      assert links == []
      assert told == Pot.new()
    end
  end
end
