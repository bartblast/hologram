defmodule HologramFeatureTests.FieldRulesTest do
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.Auth
  alias Hologram.DB
  alias HologramFeatureTests.Entities.Bulletin
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.FieldRulesPage

  # Other tables reference the user table, so every table truncates with it.
  setup do
    truncate_every_entity_table()

    bulletin =
      %{title: "original", topic: "general"}
      |> Bulletin.new()
      |> DB.create!()

    {:ok, bulletin: bulletin}
  end

  # Polls the SERVER until the bulletin's field holds the given value - a browser write lands after
  # its batch's round trip.
  defp await_stored(field, value) do
    Enum.reduce_while(1..100, nil, fn _attempt, _acc ->
      case DB.read(Bulletin) do
        [%Bulletin{} = bulletin] when :erlang.map_get(field, bulletin) == value ->
          {:halt, bulletin}

        _not_yet ->
          Process.sleep(50)
          {:cont, nil}
      end
    end)
  end

  defp session_user do
    User
    |> DB.read()
    |> Enum.find(&(&1.email == "session@example.com"))
  end

  # Signs the session in and gives its user the given role on the bulletin as trusted code, then
  # reloads: the reload is what makes the page hold the session user and the bulletin it may read.
  defp sign_in_as(session, bulletin, role) do
    session
    |> visit(FieldRulesPage)
    |> click(button("Log in"))
    |> assert_text(css("#result"), "logged_in")

    Auth.grant_role(session_user(), role, bulletin)

    session
    |> reload()
    |> assert_page(FieldRulesPage)
    |> assert_text(css("#title"), "original")
    |> await_local_fill()
  end

  feature "lands a member's browser write to a field a line lets them change", %{
    session: session,
    bulletin: bulletin
  } do
    session =
      session
      |> sign_in_as(bulletin, :member)
      |> click(button("Change topic"))
      |> assert_text(css("#result"), "changed_topic")
      |> assert_text(css("#topic"), "news")

    assert %Bulletin{topic: "news"} = await_stored(:topic, "news")

    # The server's answer lands without taking the value back.
    session
    |> await_pending_writes(0)
    |> assert_text(css("#topic"), "news")

    assert script_result(session, "return globalThis.Hologram.writes.rejected();") == []
  end

  feature "rolls back a member's browser write to a field no line lets them change", %{
    session: session,
    bulletin: bulletin
  } do
    # Held, so the tab shows the write applied before the server's refusal takes it back.
    session =
      session
      |> sign_in_as(bulletin, :member)
      |> hold_mutation_requests()
      |> click(button("Change title"))
      |> assert_text(css("#result"), "changed_title")
      |> assert_text(css("#title"), "renamed")

    assert [%Bulletin{title: "original"}] = DB.read(Bulletin)

    release_mutations(session)

    assert [%{"rejectionReason" => reason, "rejectionWriteIndex" => 0, "seq" => 1}] =
             await_rejected_writes(session)

    assert reason =~ "no allow line that holds covers :title"

    assert_text(session, css("#title"), "original")

    assert [%Bulletin{title: "original"}] = DB.read(Bulletin)
  end

  # The server's render already hides the control, so the check waits for a render the browser
  # made after the fill: the local check's answer is one, and it shows the member's grant is there.
  feature "hides a control can? refuses from a member", %{session: session, bulletin: bulletin} do
    session
    |> sign_in_as(bulletin, :member)
    |> click(button("Check fields locally"))
    |> assert_text(css("#result"), "topic:true,title:false,both:false")
    |> refute_has(button("Rename bulletin"))
  end

  feature "shows a control can? grants to an owner, and lands the write it makes", %{
    session: session,
    bulletin: bulletin
  } do
    session
    |> sign_in_as(bulletin, :owner)
    |> click(button("Rename bulletin"))
    |> assert_text(css("#result"), "changed_title")
    |> assert_text(css("#title"), "renamed")

    assert %Bulletin{title: "renamed"} = await_stored(:title, "renamed")
  end

  feature "answers in the browser which fields a member may change", %{
    session: session,
    bulletin: bulletin
  } do
    session
    |> sign_in_as(bulletin, :member)
    |> click(button("Check fields locally"))
    |> assert_text(css("#result"), "topic:true,title:false,both:false")
  end

  feature "answers in the browser which fields an owner may change", %{
    session: session,
    bulletin: bulletin
  } do
    session
    |> sign_in_as(bulletin, :owner)
    |> click(button("Check fields locally"))
    |> assert_text(css("#result"), "topic:true,title:true,both:true")
  end
end
