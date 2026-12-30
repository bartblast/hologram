defmodule HologramFeatureTests.Realtime.Page39 do
  use Hologram.Page

  route "/realtime/39"

  layout HologramFeatureTests.Components.DefaultLayout

  state :received, :string

  def init(_params, component, server) do
    {
      put_state(component, :received, "none"),
      put_subscription(server, {:room, 45})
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
