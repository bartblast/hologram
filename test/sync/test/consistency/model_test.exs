defmodule HologramSyncTests.Consistency.ModelTest do
  # async: false - each test truncates the shared tables.
  use HologramSyncTests.TestCase, async: false

  import Hologram.Query, only: [include: 2]
  import Hologram.Test, only: [as_user: 2]
  import HologramSyncTests.Helpers

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.Policy
  alias Hologram.Sync.Fill
  alias Hologram.Sync.WireData
  alias HologramSyncTests.Consistency.Model
  alias HologramSyncTests.Entities.Board
  alias HologramSyncTests.Entities.Card
  alias HologramSyncTests.Entities.Notice
  alias HologramSyncTests.Entities.Space
  alias HologramSyncTests.Entities.SpaceMember
  alias HologramSyncTests.Entities.Tag
  alias HologramSyncTests.Entities.User

  setup do
    truncate_tables()

    %{users: write_fixture()}
  end

  test "a signed-in user's rows are the rows Hologram reads for them", %{users: users} do
    state = Model.snapshot()

    for user <- users, type <- Model.types() do
      expected =
        state
        |> Model.expected(user.id)
        |> Map.fetch!(type)
        |> Map.keys()
        |> Enum.sort()

      read = as_user(user, fn -> ids(DB.read(type)) end)

      assert expected == read, "#{user.name} reads other #{inspect(type)} rows"
    end
  end

  test "a signed-in user's sets are the readable ids Hologram includes for them", %{users: users} do
    state = Model.snapshot()

    queries = [{Card, :tags, include(Card, tags)}, {Tag, :cards, include(Tag, cards)}]

    for user <- users, {type, set, query} <- queries do
      expected =
        state
        |> Model.expected(user.id)
        |> Map.fetch!(type)
        |> Map.new(fn {id, row} -> {id, Map.fetch!(row, Atom.to_string(set))} end)

      read =
        as_user(user, fn ->
          query
          |> DB.read()
          |> Map.new(&{&1.id, ids(Map.fetch!(&1, set))})
        end)

      assert expected == read, "#{user.name} is given other #{inspect(type)} #{set}"
    end
  end

  test "a board's viewers read each other's grants, and a type-wide grant only its holder", %{
    users: [_member, viewer, wide_viewer, outsider]
  } do
    [other_viewer, other_wide_viewer] =
      Enum.map(~w(other_viewer other_wide_viewer), &create!(User, name: &1))

    [board] =
      Board
      |> DB.read()
      |> Enum.filter(&(&1.name == "archived"))

    Auth.grant_role(other_viewer, :viewer, board)
    Auth.grant_role(other_wide_viewer, :viewer, Board)

    [viewer_grant, other_viewer_grant] =
      Enum.map([viewer, other_viewer], &RoleGrant.derive_id(&1.id, Board, board.id, :viewer))

    [wide_grant, other_wide_grant] =
      Enum.map([wide_viewer, other_wide_viewer], &RoleGrant.derive_id(&1.id, Board, nil, :viewer))

    on_board = [viewer_grant, other_viewer_grant]
    state = Model.snapshot()

    for {user, grants} <- [
          {viewer, on_board},
          {other_viewer, on_board},
          {wide_viewer, [wide_grant | on_board]},
          {other_wide_viewer, [other_wide_grant | on_board]},
          {outsider, []}
        ] do
      expected =
        state
        |> Model.expected(user.id)
        |> Map.fetch!(RoleGrant)
        |> Map.keys()
        |> Enum.sort()

      read = as_user(user, fn -> ids(DB.read(RoleGrant)) end)

      assert expected == Enum.sort(grants), "#{user.name} is expected to read other grants"
      assert read == expected, "#{user.name} reads other grants"
    end
  end

  # What the fill sends, as the wire spells it - each user's and an anonymous session's rows,
  # with every field and set - is what the model expects, cut only to what the model leaves out. The
  # fill's reads hold no verdicts, which the server adds as it builds the frames.
  test "the fill sends each user and an anonymous session what the model expects", %{
    users: users
  } do
    state = Model.snapshot()

    for user_id <- [nil | Enum.map(users, & &1.id)], type <- Model.types() do
      {rows, _applied_seq} = Fill.read(type, user_id, nil, Model.types())

      expected =
        state
        |> Model.expected(user_id)
        |> Map.fetch!(type)
        |> Map.new(fn {id, row} -> {id, Map.delete(row, "$verdicts")} end)

      assert Map.new(rows, &{&1.id, as_wire(&1)}) == expected,
             "#{inspect(user_id)} is sent other #{inspect(type)} rows"
    end
  end

  test "the state holds every pair and grant" do
    state = Model.snapshot()

    assert MapSet.size(state.pairs) == 3
    assert MapSet.size(state.grants) == 2
    assert Enum.any?(state.grants, &match?({_user_id, :all}, &1))
  end

  # The model answers each operation by its own clause, so one the rules add or drop shows here.
  test "the server sends its verdict on the operations the model answers" do
    operations =
      for type <- Model.types(),
          pairs = Policy.verdict_operations(type),
          pairs != [],
          into: %{},
          do: {type, operations(pairs)}

    assert operations == %{
             Board => [:archive, :read, :rename, {:update, :archived}, {:update, :name}],
             Notice => [:read],
             Space => [:read]
           }
  end

  describe "verdicts" do
    # Nobody in the fixture is both a viewer of a board and a member of its space, which archiving
    # takes, so a type-wide viewer and a board's viewer become both.
    setup %{users: [_member, viewer, wide_viewer, _outsider] = users} do
      [open_space] =
        Space
        |> DB.read()
        |> Enum.filter(&(&1.name == "open"))

      [other_board] =
        Board
        |> DB.read()
        |> Enum.filter(&(&1.name == "other"))

      create!(SpaceMember, space_id: open_space.id, user_id: wide_viewer.id)
      Auth.grant_role(viewer, :viewer, other_board)

      %{state: Model.snapshot(), users: users}
    end

    test "are the ones Hologram gives each user on every row they may read", %{
      state: state,
      users: users
    } do
      for user <- users, type <- Model.types() do
        expected =
          state
          |> Model.expected(user.id)
          |> Map.fetch!(type)

        for row <- DB.read(type), expected_row = expected[row.id] do
          assert Map.get(expected_row, "$verdicts", %{}) == Auth.verdicts(user.id, row),
                 "#{user.name} is given other verdicts on #{inspect(type)} #{row.id}"
        end
      end
    end

    # Reading is always allowed on a row the user holds.
    test "take both answers on every operation but reading", %{state: state, users: users} do
      answers =
        for user <- users,
            {_id, row} <- Model.expected(state, user.id)[Board],
            {key, operation} <- Policy.verdict_operations(Board),
            operation != :read,
            uniq: true,
            do: {operation, row["$verdicts"][key]}

      both_answers =
        for operation <- [:archive, :rename, {:update, :archived}, {:update, :name}],
            answer <- [false, true],
            do: {operation, answer}

      assert Enum.sort(answers) == both_answers
    end
  end

  # A row as a client files it, without the fields the model doesn't hold, with its sets sorted.
  defp as_wire(row) do
    row
    |> WireData.row()
    |> Jason.encode!()
    |> Jason.decode!()
    |> Map.drop(
      ~w(id created_at server_created_at server_created_seq server_updated_at server_updated_seq updated_at $revisions)
    )
    |> Map.new(fn
      {name, ids} when is_list(ids) -> {name, Enum.sort(ids)}
      field -> field
    end)
  end

  defp ids(rows) do
    rows
    |> Enum.map(& &1.id)
    |> Enum.sort()
  end

  defp operations(pairs) do
    pairs
    |> Enum.map(&elem(&1, 1))
    |> Enum.sort()
  end
end
