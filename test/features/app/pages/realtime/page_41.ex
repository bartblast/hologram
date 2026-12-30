defmodule HologramFeatureTests.Realtime.Page41 do
  use Hologram.Page

  route "/realtime/41"

  layout HologramFeatureTests.Components.DefaultLayout

  # Page40 subscribes to it too.
  @channel_46 {:room, 46}

  state :received, :string, default: "none"

  def init(_params, component, server) do
    {component, put_subscription(server, @channel_46)}
  end

  def template do
    ~HOLO"""
    <h1>Page 41</h1>
    <p>Received: <strong id="received">{@received}</strong></p>
    <button $click={command: :broadcast}>Broadcast</button>
    """
  end

  def action(:show, params, component) do
    put_state(component, :received, params.message)
  end

  def command(:broadcast, _params, server) do
    put_broadcast(server, @channel_46, :show, message: "from the tab's own command")
  end
end
