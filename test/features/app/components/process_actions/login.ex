defmodule HologramFeatureTests.Components.ProcessActions.Login do
  use Hologram.Component
  use Hologram.DB

  alias HologramFeatureTests.Entities.User

  state :login_result, :string

  def init(_props, component, _server) do
    put_state(component, :login_result, "none")
  end

  def template do
    ~HOLO"""
    <p>
      <button $click={command: :log_in}> Log in </button>
      <button $click={command: :log_out}> Log out </button>
    </p>
    <p>
      Login result: <strong id="login_result"><code>{@login_result}</code></strong>
    </p>
    """
  end

  # The tab has taken up the reply's user by the time this runs.
  def action(:show_result, params, component) do
    put_state(component, :login_result, params.result)
  end

  def command(:log_in, _params, server) do
    user =
      %{email: "process_actions@example.com"}
      |> User.new()
      |> trust()
      |> DB.create!()

    put_action(%{server | user_id: user.id}, :show_result, result: "logged_in")
  end

  def command(:log_out, _params, server) do
    put_action(%{server | user_id: nil}, :show_result, result: "logged_out")
  end
end
