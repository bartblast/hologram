defmodule HologramFeatureTests.CompoundKeyTest do
  # async: false - each test truncates the shared table.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias HologramFeatureTests.CompoundKeyPage
  alias HologramFeatureTests.Entities.Badge
  alias HologramFeatureTests.Entities.Reaction

  @violations "%{emoji: [unique: [:reactor, :emoji]], reactor: [unique: [:reactor, :emoji]]}"

  @key_violation "{:error, #{@violations}}"

  @team_violations "%{holder: [unique: [:holder, :team]], team: [unique: [:holder, :team]]}"

  @number_violations "%{holder: [unique: [:holder, :number]], number: [unique: [:holder, :number]]}"

  defp await_server_reactions(expected_count) do
    Enum.reduce_while(1..100, [], fn _attempt, _acc ->
      reactions = server_reactions()

      if length(reactions) == expected_count do
        {:halt, reactions}
      else
        Process.sleep(50)
        {:cont, reactions}
      end
    end)
  end

  defp server_badges do
    Badge
    |> DB.read()
    |> Enum.map(&{&1.holder, &1.team, &1.number})
    |> Enum.sort()
  end

  defp server_reactions do
    Reaction
    |> DB.read()
    |> Enum.map(&{&1.reactor, &1.emoji})
    |> Enum.sort()
  end

  # Badge and Reaction reference nothing, so they truncate alone. Every test starts from the one
  # reaction and the one badge whose keys the page's writes repeat - the badge without a team.
  setup do
    tables =
      Enum.map_join([Badge, Reaction], ", ", &~s("hologram_data"."#{Mapper.table_name(&1)}"))

    {:ok, _result} = Connection.query("TRUNCATE #{tables}", [])

    %{emoji: "thumbs_up", reactor: "ann"}
    |> Reaction.new()
    |> DB.create!()

    %{holder: "ann", number: 7}
    |> Badge.new()
    |> DB.create!()

    :ok
  end

  feature "refuses a create repeating a key, naming every field of the key", %{session: session} do
    session
    |> visit(CompoundKeyPage)
    |> click(button("Repeat a key on the server"))
    |> assert_text(css("#result"), "repeated_key_#{@key_violation}")

    assert server_reactions() == [{"ann", "thumbs_up"}]
  end

  feature "refuses an update that leaves a row repeating a key", %{session: session} do
    session
    |> visit(CompoundKeyPage)
    |> click(button("Update into a repeated key"))
    |> assert_text(css("#result"), "updated_into_repeated_key_#{@key_violation}")

    assert server_reactions() == [{"ann", "heart"}, {"ann", "thumbs_up"}]
  end

  feature "raises on a repeated key through the bang variant, naming the key once", %{
    session: session
  } do
    session =
      session
      |> visit(CompoundKeyPage)
      |> click(button("Raise on a repeated key"))
      |> assert_text(css("#result"), "cannot create")

    expected =
      "cannot create HologramFeatureTests.Entities.Reaction:\n" <>
        ~s(  * key [:reactor, :emoji] is already taken \(reactor "ann", emoji "thumbs_up"\))

    assert script_result(session, "return document.querySelector('#result').textContent;") ==
             expected
  end

  # The browser cannot judge a key, so the row shows first and goes away when the server refuses
  # the batch that carried it.
  feature "rolls back a row written in the browser whose key is taken", %{session: session} do
    session =
      session
      |> visit(CompoundKeyPage)
      |> assert_text(css("#reactions"), "ann thumbs_up")

    session
    |> click(button("React again in the browser"))
    |> assert_text(css("#result"), "reacted_again")

    assert [
             %{
               "rejectionReason" => @violations,
               "rejectionWriteIndex" => 0,
               "rows" => [_row],
               "seq" => 1
             }
           ] =
             await_rejected_writes(session)

    assert_has(session, css("#reactions li", count: 1))

    assert server_reactions() == [{"ann", "thumbs_up"}]
  end

  # One action is one batch, refused whole: the row that repeats nothing goes with the one whose
  # key is taken, and the refusal names the write it came from.
  feature "rolls back every row of a batch written in the browser when one repeats a key", %{
    session: session
  } do
    session =
      session
      |> visit(CompoundKeyPage)
      |> assert_text(css("#reactions"), "ann thumbs_up")

    session
    |> click(button("React twice in the browser"))
    |> assert_text(css("#result"), "reacted_twice")

    assert [
             %{
               "rejectionReason" => @violations,
               "rejectionWriteIndex" => 1,
               "rows" => [_free, _repeated],
               "seq" => 1
             }
           ] =
             await_rejected_writes(session)

    assert_has(session, css("#reactions li", count: 1))
    refute_text(session, css("#reactions"), "bob")

    assert server_reactions() == [{"ann", "thumbs_up"}]
  end

  feature "keeps a row written in the browser that shares only part of a key", %{
    session: session
  } do
    session =
      session
      |> visit(CompoundKeyPage)
      |> assert_text(css("#reactions"), "ann thumbs_up")

    session
    |> click(button("React with another emoji in the browser"))
    |> assert_text(css("#result"), "reacted_with_heart")
    |> assert_text(css("#reactions"), "ann heart")

    assert await_server_reactions(2) == [{"ann", "heart"}, {"ann", "thumbs_up"}]
    assert script_result(session, "return globalThis.Hologram.writes.rejected();") == []
  end

  feature "refuses a create repeating a key through nil, naming every field of the key", %{
    session: session
  } do
    session
    |> visit(CompoundKeyPage)
    |> click(button("Leave a team out on the server"))
    |> assert_text(css("#result"), "repeated_nil_key_{:error, #{@team_violations}}")

    assert server_badges() == [{"ann", nil, 7}]
  end

  feature "rolls back a row written in the browser whose key is taken through nil", %{
    session: session
  } do
    session =
      session
      |> visit(CompoundKeyPage)
      |> assert_text(css("#badges"), "ann")

    session
    |> click(button("Leave a team out in the browser"))
    |> assert_text(css("#result"), "left_team_out")

    assert [
             %{
               "rejectionReason" => @team_violations,
               "rejectionWriteIndex" => 0,
               "rows" => [_row],
               "seq" => 1
             }
           ] =
             await_rejected_writes(session)

    assert_has(session, css("#badges li", count: 1))

    assert server_badges() == [{"ann", nil, 7}]
  end

  feature "keeps every row left out of a key by its condition", %{session: session} do
    session
    |> visit(CompoundKeyPage)
    |> click(button("Leave two numbers out"))
    |> assert_text(css("#result"), "left_numbers_out_[:ok, :ok]")

    assert server_badges() == [{"ann", nil, 7}, {"ann", "blue", nil}, {"ann", "red", nil}]
  end

  feature "refuses an update that gives a row a value its conditional key already holds", %{
    session: session
  } do
    session
    |> visit(CompoundKeyPage)
    |> click(button("Give a badge a taken number"))
    |> assert_text(css("#result"), "gave_taken_number_{:error, #{@number_violations}}")

    assert server_badges() == [{"ann", nil, 7}, {"ann", "red", nil}]
  end
end
