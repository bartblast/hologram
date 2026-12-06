defmodule HologramFeatureTests.Components.IdentityChange.Component1 do
  use Hologram.Component
  use Hologram.DB
  use Hologram.JS

  alias HologramFeatureTests.Entities.Memo
  alias HologramFeatureTests.Entities.Note
  alias HologramFeatureTests.Entities.User

  js_import from: "./helpers.mjs", as: :helpers

  prop :current_user, User, from_context: {Hologram, :user}

  state :recorded_user, :string

  derived :memos, [Memo], &memos_query/0

  def init(_props, component, _server) do
    put_state(component, :recorded_user, "none")
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="write_note"> Write note </button>
      <button $click={action: :write_note, delay: 3_000}> Delayed note </button>
      <button $click="hold"> Hold </button>
    </p>
    <p>
      Session user: <strong id="session_user"><code>{session_user_email(@current_user)}</code></strong>
    </p>
    <p>
      Recorded user: <strong id="recorded_user"><code>{@recorded_user}</code></strong>
    </p>
    <p>
      Memos: <strong id="memos"><code>{Enum.map_join(@memos, ",", & &1.body)}</code></strong>
    </p>
    """
  end

  # Awaits until the test lets it go, so the component's later actions wait behind it.
  def action(:hold, _params, component) do
    :helpers
    |> JS.call(:hold, [])
    |> Task.await()

    component
  end

  # Pushed by a command's reply. Keeps who the tab takes the session user to be as it runs, and
  # writes as them, so what it recorded stays after the tab has moved on to another user.
  def action(:record_session_user, _params, component) do
    user = component.props.current_user

    if user do
      %{author_id: user.id, body: "pushed_note"}
      |> Note.new()
      |> DB.create!()
    end

    put_state(component, :recorded_user, session_user_email(user))
  end

  # Runs in the BROWSER, as whoever the tab takes the session user to be, and the server checks
  # the author against who it takes the session user to be.
  def action(:write_note, _params, component) do
    %{author_id: component.props.current_user.id, body: "browser_note"}
    |> Note.new()
    |> DB.create!()

    component
  end

  defp memos_query do
    sort(Memo, body)
  end

  defp session_user_email(nil), do: "anonymous"

  defp session_user_email(user), do: user.email
end
