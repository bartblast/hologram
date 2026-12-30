defmodule HologramFeatureTests.Realtime.Page40 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Realtime.Page41

  route "/realtime/40"

  layout HologramFeatureTests.Components.DefaultLayout

  @channel_46 {:room, 46}

  state :received, :string, default: "none"
  state :resubscribed?, :boolean, default: false

  def init(_params, component, server) do
    {component, put_subscription(server, @channel_46)}
  end

  def template do
    ~HOLO"""
    <h1>Page 40</h1>
    <p>Received: <strong id="received">{@received}</strong></p>
    <p>Resubscribed: <strong id="resubscribed">{@resubscribed?}</strong></p>
    <button $click={command: :resubscribe}>Resubscribe</button>
    <button $click={command: :broadcast}>Broadcast</button>
    <Link to={Page41}>Go to Page 41</Link>
    """
  end

  def action(:mark_resubscribed, _params, component) do
    put_state(component, :resubscribed?, true)
  end

  def action(:show, params, component) do
    put_state(component, :received, params.message)
  end

  def command(:broadcast, _params, server) do
    put_broadcast(server, @channel_46, :show, message: "from the tab's own command")
  end

  def command(:resubscribe, _params, server) do
    server
    |> put_subscription(@channel_46)
    |> put_action(:mark_resubscribed)
  end
end
