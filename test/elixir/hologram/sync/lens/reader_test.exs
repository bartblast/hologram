defmodule Hologram.Sync.Lens.ReaderTest do
  use Hologram.Test.FixtureDatabaseCase, async: true
  use Hologram.DB

  import Hologram.Sync.Lens.Reader

  alias Hologram.DB
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.QueryRunner
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.Query.Stage
  alias Hologram.Sync.Lens
  alias Hologram.Test.Fixtures.Entity.Module14, as: User
  alias Hologram.Test.Fixtures.Entity.Module34, as: Member
  alias Hologram.Test.Fixtures.Entity.Module39, as: Player
  alias Hologram.Test.Fixtures.Entity.Module40, as: Team
  alias Hologram.Test.Fixtures.Entity.Module41, as: Note
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module1, as: Trip
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module2, as: Place
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module3, as: Tag
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module4, as: Region
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module5, as: Item
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module6, as: PlaceMember

  # The tab had a member computed from a player's kind that has no value for `:staff`, and one read
  # from a member's name that has none for a name spelling no number.
  @category %{
    kind: :attribute,
    opts: [values: [:guest]],
    required?: true,
    stand_in: {:labels, %{staff: Lens.new_since()}, {:field, :kind}},
    type: :enum
  }

  @number %{
    kind: :attribute,
    opts: [],
    required?: true,
    stand_in: {:cast, :string, :integer, {:field, :nickname}},
    type: :integer
  }

  defp add(team_or_player, name, %{id: id}) do
    %entity_type{} = team_or_player
    :ok = EntityOperations.add_relationship(entity_type, team_or_player.id, name, id)
  end

  defp create_member(name) do
    %{nickname: name, score: 1}
    |> Member.new()
    |> DB.create!()
  end

  # Scored in order.
  defp create_players(kinds, first_score \\ 1) do
    for {kind, score} <- Enum.with_index(kinds, first_score) do
      %{kind: kind, score: score}
      |> Player.new()
      |> DB.create!()
    end
  end

  defp create_team(name, players) do
    team =
      %{name: name}
      |> Team.new()
      |> DB.create!()

    Enum.each(players, &add(team, :players, &1))

    team
  end

  defp lens!(given_by_type) do
    ops =
      for {type, _given} <- given_by_type, do: %{op: :add_role, entity_type: type, name: :viewer}

    {:ok, lens} = Lens.build(Model.empty(), ops)

    types =
      Map.new(lens.types, fn {type, entry} ->
        {type, %{entry | given: Map.fetch!(given_by_type, type)}}
      end)

    Lens.resolve(%{lens | types: types}, [Member, Note, Player, Team])
  end

  # What the query answers with, and how many times it ran a term.
  defp read_counted(query, given_by_type \\ %{Player => %{category: @category}}) do
    counter = :counters.new(1, [])

    run = fn term ->
      :counters.add(counter, 1, 1)
      QueryRunner.run(term, DB.mapping())
    end

    result =
      given_by_type
      |> lens!()
      |> read(Stage.normalize(query), nil, run)

    {result, :counters.get(counter, 1)}
  end

  defp read_query(query) do
    {result, _run_count} = read_counted(query)

    result
  end

  defp scores(players), do: Enum.map(players, & &1.score)

  defp sorted_players, do: sort(Player, score)

  describe "read/4 - rows" do
    test "fills a page past a hidden row on it" do
      create_players([:guest, :staff, :guest, :guest])

      page = take(sorted_players(), 2)

      assert scores(read_query(page)) == [1, 3]
    end

    test "repeats and loses no row between pages" do
      kinds = [:staff, :guest, :guest, :staff, :staff, :guest, :guest, :guest, :staff, :guest]
      create_players(kinds)

      pages =
        for number <- 0..3 do
          sorted_players()
          |> skip(^(number * 2))
          |> take(2)
          |> read_query()
          |> scores()
        end

      assert pages == [[2, 3], [6, 7], [8, 10], []]
    end

    test "passes more hidden rows than a slice has" do
      create_players(List.duplicate(:staff, 9) ++ [:guest, :guest])

      page = take(sorted_players(), 1)

      # Slices of 1, 2, 4 and 8 rows, then the page.
      assert {[%Player{score: 10}], 5} = read_counted(page)
    end

    test "reads what there is when fewer servable rows are left than a page has" do
      create_players([:staff, :guest, :staff])

      page = take(sorted_players(), 5)

      assert scores(read_query(page)) == [2]
      assert read_query(skip(page, 1)) == []
    end

    test "passes the hidden rows before and after a skip with no end" do
      create_players([:guest, :staff, :guest, :staff, :guest])

      rest = skip(sorted_players(), 1)

      assert scores(read_query(rest)) == [3, 5]
    end

    test "reads a page in the order and under the filter of its query" do
      create_players([:guest, :guest, :staff, :guest, :staff])

      page =
        Player
        |> filter(score < 5)
        |> sort(score: :desc)
        |> take(2)

      assert scores(read_query(page)) == [4, 2]
    end

    test "passes more hidden rows than the biggest slice has" do
      [hidden] = create_players([:staff])
      insert_copies(hidden, 10_100)
      create_players([:guest, :staff, :guest], 2)

      assert scores(read_query(take(sorted_players(), 2))) == [2, 4]
      assert read_query(count(Player)) === 2
    end

    test "reads a page filtered through a to-one and sorted by a derived field" do
      put_derived_definitions([Player])

      [member, other_member] = for name <- ["a", "b"], do: create_member(name)

      for {kind, score, %{id: member_id}} <- [
            {:staff, 12, member},
            {:guest, 11, other_member},
            {:guest, 7, member},
            {:staff, 6, member},
            {:guest, 1, member}
          ] do
        %{kind: kind, member_id: member_id, score: score}
        |> Player.new()
        |> DB.create!()
      end

      page =
        Player
        |> filter(member.nickname == "a")
        |> sort([tier, score])
        |> take(2)

      assert scores(read_query(page)) == [7, 1]
    end

    test "drops the hidden rows of a set read whole, in one run" do
      create_players([:guest, :staff, :guest])

      assert {players, 1} = read_counted(sorted_players())
      assert scores(players) == [1, 3]
    end

    test "reads the first servable row" do
      create_players([:staff, :staff, :guest, :guest])

      first = one(sorted_players())

      assert read_query(first).score == 3
      assert read_query(skip(first, 1)).score == 4
      assert read_query(skip(first, 2)) == nil
    end

    test "reads no row for an empty page" do
      create_players([:staff, :guest])

      assert read_counted(take(Player, 0)) == {[], 1}
    end

    test "reads a type with no such rows in one run" do
      create_players([:guest, :staff, :guest])

      page = take(sorted_players(), 2)

      assert {players, 1} = read_counted(page, %{Member => %{number: @number}})
      assert scores(players) == [1, 2]

      # A clause on the field tells these, which the term gets before it comes here. This one has none.
      level = %{@category | opts: [], stand_in: {:reference, :member_id}, type: :id}
      assert {players, 1} = read_counted(page, %{Player => %{level: level}})
      assert scores(players) == [1, 2]
    end
  end

  describe "read/4 - counts" do
    test "counts the servable rows" do
      create_players([:guest, :staff, :guest, :guest])

      assert read_query(count(Player)) === 3

      filtered = filter(Player, score < 3)
      assert read_query(count(filtered)) === 1
    end

    test "counts within bounds" do
      create_players([:guest, :staff, :guest, :guest])

      for {skip, take, expected} <- [{1, 1, 1}, {1, 5, 2}, {4, 1, 0}, {0, 0, 0}] do
        bounded =
          Player
          |> skip(^skip)
          |> take(^take)
          |> count()

        assert read_query(bounded) === expected
      end

      skipped = skip(Player, 1)
      assert read_query(count(skipped)) === 2
    end

    test "counts a type with no such rows in one run" do
      create_players([:guest, :staff])

      assert read_counted(count(Player), %{Member => %{number: @number}}) === {2, 1}
    end
  end

  describe "read/4 - included sets" do
    test "drops the hidden rows of a set included whole, in one run" do
      create_team("a", create_players([:staff, :guest, :staff, :guest]))

      assert {[%Team{players: players}], 1} = read_counted(include(Team, players))
      assert [2, 4] = scores(Enum.sort_by(players, & &1.score))
    end

    test "drops the hidden rows of a set included under a to-one" do
      %{id: team_id} = create_team("a", create_players([:staff, :guest, :staff, :guest]))

      for team_id <- [team_id, nil] do
        %{public: true, team_id: team_id}
        |> Note.new()
        |> DB.create!()
      end

      notes =
        Note
        |> include(team.players)
        |> read_query()

      assert length(notes) == 2

      teams = Map.new(notes, &{&1.team_id, &1.team})

      assert %{^team_id => %Team{players: players}, nil => nil} = teams
      assert [2, 4] = scores(Enum.sort_by(players, & &1.score))
    end

    test "leaves a hidden row of a to-one include to the caller" do
      member = create_member("a")

      %{kind: :guest, member_id: member.id, score: 1}
      |> Player.new()
      |> DB.create!()

      query = include(Player, member)

      assert {[%Player{member: %Member{nickname: "a"}}], 1} =
               read_counted(query, %{Member => %{number: @number}})
    end

    test "leaves the rows of a derived field to the caller" do
      put_derived_definitions([Team])

      team = create_team("a", [])

      %{public: true, team_id: team.id}
      |> Note.new()
      |> DB.create!()

      # No note has a value for it.
      label = %{
        kind: :attribute,
        opts: [],
        required?: true,
        stand_in: {:labels, %{true: Lens.new_since()}, {:field, :public}},
        type: :boolean
      }

      given = %{Note => %{label: label}}

      assert {[%Team{picked_notes: [%Note{}]}], 1} =
               read_counted(include(Team, picked_notes), given)

      assert {[%Team{notes: []}], 1} = read_counted(include(Team, notes), given)
    end
  end

  describe "read/4 - values read from related rows" do
    # The tab's trips had a required city, which is their place's now.
    defp city_lens do
      types = [Trip, Place, Tag, Region, Item, PlaceMember, User]
      current = Model.from_modules(types)
      member = %{entity_type: Trip, line: 3, name: :city}
      add = Map.merge(member, %{op: :add_attribute, opts: [], type: :string})
      opts = [old_clients_get: %Value{term: {:name, [:place, :city]}}]

      {:ok, lens} =
        current
        |> Model.fold_op(add)
        |> Lens.build([Map.merge(member, %{op: :delete_attribute, opts: opts})])

      %{Lens.resolve(lens, types) | data_model_digest: Model.digest()}
    end

    defp create_trip(name, place_fields) do
      place =
        place_fields
        |> Place.new()
        |> DB.create!()

      %{name: name, place_id: place.id}
      |> Trip.new()
      |> DB.create!()
    end

    defp read_as(query, user_id) do
      read(city_lens(), Stage.normalize(query), user_id, &QueryRunner.run(&1, DB.mapping()))
    end

    test "fills a page past the rows reading ones the given user may not read" do
      user =
        %{email: "alice@example.com"}
        |> User.new()
        |> DB.create!()

      create_trip("a", %{city: "Rome"})
      create_trip("b", %{city: nil})
      members_trip = create_trip("c", %{city: "Oslo", open: false})
      create_trip("d", %{city: "Bern"})

      %{place_id: members_trip.place_id, user_id: user.id}
      |> PlaceMember.new()
      |> DB.create!()

      page =
        Trip
        |> sort(name)
        |> take(2)

      names = fn user_id ->
        page
        |> read_as(user_id)
        |> Enum.map(& &1.name)
      end

      assert names.(nil) == ["a", "d"]
      assert names.(user.id) == ["a", "c"]

      assert read_as(count(Trip), nil) === 2
      assert read_as(count(Trip), user.id) === 3
    end
  end
end
