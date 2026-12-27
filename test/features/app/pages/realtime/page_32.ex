defmodule HologramFeatureTests.Realtime.Page32 do
  use Hologram.Page

  route "/realtime/32"

  layout HologramFeatureTests.Components.DefaultLayout

  state :received, :string

  def init(_params, component, server) do
    {
      put_state(component, :received, "none"),
      put_subscription(server, {:room, 35})
    }
  end

  def template do
    ~HOLO"""
    <h1>Page 32</h1>
    <p>Received: <strong id="received">{@received}</strong></p>
    """
  end

  def action(:show, params, component) do
    put_state(component, :received, params[:message])
  end
end
