defmodule HologramFeatureTests.Realtime.Page33 do
  use Hologram.Page

  route "/realtime/33"

  layout HologramFeatureTests.Components.DefaultLayout

  @channel_36 {:room, 36}

  # Subscribes the page, then ends the command, when the command has a status param. The page's own
  # request and the broadcast command have none, so they go through.
  middleware :subscribe_and_end

  state :deliveries, :integer, default: 0

  def subscribe_and_end(server, _opts) do
    case server.params[:status] do
      nil ->
        server

      status ->
        server
        |> put_subscription(@channel_36)
        |> put_status(status)
    end
  end

  def template do
    ~HOLO"""
    <p id="deliveries">deliveries: {@deliveries}</p>
    <button $click={command: :subscribe, params: %{status: 204}}>Subscribe with 204</button>
    <button $click={command: :subscribe, params: %{status: 403}}>Subscribe with 403</button>
    <button $click={command: :broadcast}>Broadcast</button>
    """
  end

  def action(:count_delivery, _params, component) do
    put_state(component, :deliveries, component.state.deliveries + 1)
  end

  # Never runs, since the middleware ends it.
  def command(:subscribe, _params, server) do
    server
  end

  def command(:broadcast, _params, server) do
    put_broadcast(server, @channel_36, :count_delivery)
  end
end
