defmodule HologramFeatureTests.WriteRulesTest do
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Note
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.WriteRulesPage

  # Other tables reference the user table, so every table truncates with it.
  setup do
    truncate_every_entity_table()
  end

  defp log_in(session) do
    session
    |> visit(WriteRulesPage)
    |> click(button("Log in"))
    |> assert_text(css("#result"), "logged_in")
  end

  defp fetch_note(session) do
    session
    |> log_in()
    |> click(button("Fetch note"))
    |> assert_text(css("#result"), "fetched_note")
  end

  defp session_user do
    User
    |> DB.read()
    |> Enum.find(&(&1.email == "session@example.com"))
  end

  feature "adds a note on the acting user's authority when the rule's predicate holds on the new row",
          %{session: session} do
    session
    |> log_in()
    |> click(button("Add note as author"))
    |> assert_text(css("#result"), "added_note_as_author")

    assert [%Note{body: "own"} = note] = DB.read(Note)
    assert note.author_id == session_user().id
  end

  feature "adds a note on the server's authority", %{session: session} do
    session
    |> log_in()
    |> click(button("Add note by server"))
    |> assert_text(css("#result"), "added_note_by_server")

    assert [%Note{body: "by server"}] = DB.read(Note)
  end

  feature "denies a note for a user who is not its author", %{session: session} do
    session
    |> log_in()
    |> click(button("Add note as other"))
    |> assert_text(
      css("#result"),
      ~r/^not allowed to create HologramFeatureTests\.Entities\.Note /
    )

    assert DB.read(Note) == []
  end

  feature "denies pinning a note the current row already shows pinned", %{session: session} do
    session
    |> log_in()
    |> click(button("Pin pinned note"))
    |> assert_text(
      css("#result"),
      ~r/^not allowed to update HologramFeatureTests\.Entities\.Note .+ - no allow line that holds covers :pinned$/
    )
  end

  feature "deletes a note on its owner's authority", %{session: session} do
    session
    |> log_in()
    |> click(button("Delete own note"))
    |> assert_text(css("#result"), "deleted_own_note")

    assert DB.read(Note) == []
  end

  feature "denies a change to a field no update line covers", %{session: session} do
    session
    |> log_in()
    |> click(button("Edit note body"))
    |> assert_text(
      css("#result"),
      ~r/^not allowed to update HologramFeatureTests\.Entities\.Note .+ - no allow line that holds covers :body$/
    )

    assert [%Note{body: "seeded"}] = DB.read(Note)
  end

  feature "denies a change recorded in the browser to a field no update line covers",
          %{session: session} do
    session
    |> fetch_note()
    |> click(button("Edit fetched note body"))
    |> assert_text(
      css("#result"),
      ~r/^not allowed to update HologramFeatureTests\.Entities\.Note .+ - no allow line that holds covers :body$/
    )

    assert [%Note{body: "seeded"}] = DB.read(Note)
  end

  feature "judges a note the browser sent with a trust claim by the rules", %{session: session} do
    session
    |> fetch_note()
    |> click(button("Forge trust on fetched note"))
    |> assert_text(
      css("#result"),
      ~r/^not allowed to update HologramFeatureTests\.Entities\.Note .+ - no allow line that holds covers :body$/
    )

    assert [%Note{body: "seeded"}] = DB.read(Note)
  end

  feature "pins a note the browser recorded the change on", %{session: session} do
    session
    |> fetch_note()
    |> click(button("Pin fetched note"))
    |> assert_text(css("#result"), "updated_sent_note")

    assert [%Note{pinned: true}] = DB.read(Note)
  end

  feature "pins a note on an editor's authority", %{session: session} do
    session
    |> log_in()
    |> click(button("Pin note"))
    |> assert_text(css("#result"), "pinned_note")

    assert [%Note{pinned: true}] = DB.read(Note)
  end

  feature "refuses a query the browser sends to a command", %{session: session} do
    assert_js_error session, "command failed: 500", fn ->
      session
      |> visit(WriteRulesPage)
      |> click(button("Send trusted query"))
    end
  end

  feature "refuses trusted HTML the browser sends to a command", %{session: session} do
    assert_js_error session, "command failed: 500", fn ->
      session
      |> visit(WriteRulesPage)
      |> click(button("Send trusted HTML"))
    end
  end

  feature "refuses an update that recorded nothing", %{session: session} do
    session
    |> log_in()
    |> click(button("Update unrecorded note"))
    |> assert_text(css("#result"), ~r/^update takes recorded changes/)

    assert [%Note{pinned: false}] = DB.read(Note)
  end
end
