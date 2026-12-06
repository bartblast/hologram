defmodule HologramFeatureTests.LoggedInRulePage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Components.LoggedInRule.WikiPages
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.Entities.WikiPage

  route "/logged-in-rule"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  # No label may be a substring of another - Wallaby matches a button by substring.
  def template do
    ~HOLO"""
    <p>
      <button $click="log_in"> Log in </button>
      <button $click="check_on_server"> Check on server </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    <WikiPages />
    """
  end

  def init(_params, component, _server) do
    put_state(component, :result, "none")
  end

  def action(:check_on_server, _params, component) do
    put_command(component, :check_on_server)
  end

  def action(:log_in, _params, component) do
    put_command(component, :log_in)
  end

  def action(:show_result, params, component) do
    put_state(component, :result, params.result)
  end

  # Asks the server what the browser answers: which wiki pages the session's user may update. The
  # rows are read with trust, so a visitor is asked about the private page too.
  def command(:check_on_server, _params, server) do
    titles =
      WikiPage
      |> sort(title)
      |> trust()
      |> DB.read()
      |> Enum.filter(&can?(server.user_id, :update, &1))
      |> Enum.map_join(",", & &1.title)

    put_action(server, :show_result, result: "server_updatable_#{titles}")
  end

  def command(:log_in, _params, server) do
    user =
      %{email: "reader@example.com"}
      |> User.new()
      |> trust()
      |> DB.create!()

    put_action(%{server | user_id: user.id}, :show_result, result: "logged_in")
  end
end
