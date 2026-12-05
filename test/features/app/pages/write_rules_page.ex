defmodule HologramFeatureTests.WriteRulesPage do
  use Hologram.Page
  use Hologram.DB

  alias Hologram.AccessDeniedError
  alias HologramFeatureTests.Entities.Note
  alias HologramFeatureTests.Entities.User

  route "/write-rules"

  layout HologramFeatureTests.Components.DefaultLayout

  state :note, Note
  state :result, :string

  def init(_params, component, _server) do
    component
    |> put_state(:note, nil)
    |> put_state(:result, nil)
  end

  # No label may be a substring of another - Wallaby matches a button by substring, and this
  # page pairs "Pin note" with "Pin pinned note" on purpose.
  def template do
    ~HOLO"""
    <p>
      <button $click={command: :add_note_as_author}> Add note as author </button>
      <button $click={command: :add_note_as_other}> Add note as other </button>
      <button $click={command: :add_note_by_server}> Add note by server </button>
      <button $click={command: :delete_own_note}> Delete own note </button>
      <button $click={command: :edit_note_body}> Edit note body </button>
      <button $click={action: :edit_fetched_note_body}> Edit fetched note body </button>
      <button $click={command: :fetch_note}> Fetch note </button>
      <button $click={action: :forge_trust_on_fetched_note}> Forge trust on fetched note </button>
      <button $click={command: :log_in}> Log in </button>
      <button $click={command: :pin_note}> Pin note </button>
      <button $click={action: :pin_fetched_note}> Pin fetched note </button>
      <button $click={command: :pin_pinned_note}> Pin pinned note </button>
      <button $click={action: :send_trusted_html}> Send trusted HTML </button>
      <button $click={action: :send_trusted_query}> Send trusted query </button>
      <button $click={command: :update_unrecorded_note}> Update unrecorded note </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  # The edit, pin and forge actions run in the BROWSER: each records a change on the note the
  # server sent and sends the note back to a command, which hands it to DB.update!/1 as is.
  def action(:edit_fetched_note_body, _params, component) do
    note = put_attribute(component.state.note, :body, "edited")

    put_command(component, :update_sent_note, note: note)
  end

  # trust/1 raises in the browser, so the claim is put on __meta__ by hand, as a forged request
  # would carry it.
  def action(:forge_trust_on_fetched_note, _params, component) do
    edited = put_attribute(component.state.note, :body, "forged")
    note = %{edited | __meta__: %{edited.__meta__ | claim: :trust}}

    put_command(component, :update_sent_note, note: note)
  end

  def action(:keep_note, params, component) do
    component
    |> put_state(:note, params.note)
    |> put_state(:result, "fetched_note")
  end

  def action(:pin_fetched_note, _params, component) do
    note = put_attribute(component.state.note, :pinned, true)

    put_command(component, :update_sent_note, note: note)
  end

  def action(:send_trusted_html, _params, component) do
    put_command(component, :run_with_term, term: trust_html("<b>x</b>"))
  end

  def action(:send_trusted_query, _params, component) do
    put_command(component, :run_with_term, term: %Hologram.Query{entity: Note, trust: true})
  end

  def action(:show_result, params, component) do
    put_state(component, :result, params.result)
  end

  def command(:add_note_as_author, _params, server) do
    %{body: "own", author_id: server.user_id}
    |> Note.new()
    |> DB.create!()

    put_action(server, :show_result, result: "added_note_as_author")
  end

  def command(:add_note_as_other, _params, server) do
    other_user = create_user("other_author@example.com")

    result =
      try do
        %{body: "other", author_id: other_user.id}
        |> Note.new()
        |> DB.create!()

        "added_note_as_other"
      rescue
        error in AccessDeniedError -> error.message
      end

    put_action(server, :show_result, result: result)
  end

  def command(:add_note_by_server, _params, server) do
    other_user = create_user("server_author@example.com")

    %{body: "by server", author_id: other_user.id}
    |> Note.new()
    |> trust()
    |> DB.create!()

    put_action(server, :show_result, result: "added_note_by_server")
  end

  def command(:delete_own_note, _params, server) do
    note = create_note(server.user_id, false)

    DB.delete!(note)

    put_action(server, :show_result, result: "deleted_own_note")
  end

  def command(:edit_note_body, _params, server) do
    note = create_note(server.user_id, false)

    result =
      try do
        note
        |> put_attribute(:body, "edited")
        |> DB.update!()

        "edited_note_body"
      rescue
        error in AccessDeniedError -> error.message
      end

    put_action(server, :show_result, result: result)
  end

  # Read back, like a page showing a stored note would get it.
  def command(:fetch_note, _params, server) do
    create_note(server.user_id, false)

    note =
      Note
      |> one()
      |> DB.read()

    put_action(server, :keep_note, note: note)
  end

  def command(:log_in, _params, server) do
    user = create_user("session@example.com")

    put_action(%{server | user_id: user.id}, :show_result, result: "logged_in")
  end

  def command(:pin_note, _params, server) do
    note = create_note(server.user_id, false)

    note
    |> put_attribute(:pinned, true)
    |> DB.update!()

    put_action(server, :show_result, result: "pinned_note")
  end

  def command(:pin_pinned_note, _params, server) do
    note = create_note(server.user_id, true)

    result =
      try do
        note
        |> put_attribute(:pinned, true)
        |> DB.update!()

        "pinned_pinned_note"
      rescue
        error in AccessDeniedError -> error.message
      end

    put_action(server, :show_result, result: result)
  end

  def command(:run_with_term, _params, server) do
    put_action(server, :show_result, result: "ran_with_term")
  end

  def command(:update_sent_note, params, server) do
    result =
      try do
        DB.update!(params.note)

        "updated_sent_note"
      rescue
        error in AccessDeniedError -> error.message
      end

    put_action(server, :show_result, result: result)
  end

  def command(:update_unrecorded_note, _params, server) do
    note = create_note(server.user_id, false)

    result =
      try do
        DB.update!(%{note | pinned: true})

        "updated_unrecorded_note"
      rescue
        error in Hologram.MisuseError -> error.message
      end

    put_action(server, :show_result, result: result)
  end

  # Trusted so the session user becomes the note's owner through the creator role without the
  # :create rule being the thing under test.
  defp create_note(author_id, pinned) do
    %{author_id: author_id, body: "seeded", pinned: pinned}
    |> Note.new()
    |> trust()
    |> DB.create!()
  end

  defp create_user(email) do
    %{email: email}
    |> User.new()
    |> trust()
    |> DB.create!()
  end
end
