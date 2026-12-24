defmodule HologramFeatureTests.Realtime.Page29 do
  use Hologram.Page

  route "/realtime/29"

  layout HologramFeatureTests.Components.DefaultLayout

  @own_channel {:room, 32}

  # Page28 subscribes to it too.
  @shared_channel {:room, 31}

  # Subscribed to by the command the page sends as it mounts.
  @joined_channel {:room, 33}

  state :received, :string

  def init(_params, component, server) do
    new_component =
      component
      |> put_state(:received, "none")
      |> put_action(:join)

    new_server =
      server
      |> put_subscription(@own_channel)
      |> put_subscription(@shared_channel)

    {new_component, new_server}
  end

  def template do
    ~HOLO"""
    <h1>Page 29</h1>
    <p>Received: <strong id="received">{@received}</strong></p>
    """
  end

  def action(:join, _params, component) do
    put_command(component, :subscribe)
  end

  def action(:show, params, component) do
    put_state(component, :received, params[:message])
  end

  def command(:subscribe, _params, server) do
    put_subscription(server, @joined_channel)
  end
end
