defmodule HologramFeatureTests.Realtime.Page38 do
  use Hologram.Page

  route "/realtime/38"

  layout HologramFeatureTests.Components.DefaultLayout

  state :received, :string

  def init(_params, component, server) do
    {
      put_state(component, :received, "none"),
      put_subscription(server, {:room, 43})
    }
  end

  def template do
    ~HOLO"""
    <p>Received: <strong id="received">{@received}</strong></p>
    """
  end

  def action(:show, params, component) do
    put_state(component, :received, params[:message])
  end
end
