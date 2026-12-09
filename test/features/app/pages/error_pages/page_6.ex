defmodule HologramFeatureTests.ErrorPages.Page6 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.ErrorPages.Page1

  route "/error-pages/6"

  layout HologramFeatureTests.Components.DefaultLayout

  middleware :require_login

  state :user, :string

  def require_login(%{user_id: nil} = server, _opts), do: put_status(server, :unauthorized)

  def require_login(server, _opts), do: server

  def init(_params, component, server) do
    put_state(component, :user, server.user_id)
  end

  def template do
    ~HOLO"""
    <h1>Error Pages / Page 6</h1>

    <p>
      <Link to={Page1}>Origin link</Link>
    </p>

    <p>
      User: <strong id="user">{@user}</strong>
    </p>
    """
  end
end
