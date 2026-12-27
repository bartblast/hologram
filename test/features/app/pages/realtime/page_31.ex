defmodule HologramFeatureTests.Realtime.Page31 do
  use Hologram.Page

  route "/realtime/31"

  layout HologramFeatureTests.Components.DefaultLayout

  state :received, :string

  # The sleep stands in for a slow read, so that the tab moves to Page32 while the request runs.
  def init(_params, component, server) do
    Process.sleep(3_000)

    {
      put_state(component, :received, "none"),
      put_subscription(server, {:room, 34})
    }
  end

  def template do
    ~HOLO"""
    <h1>Page 31</h1>
    <p>Received: <strong id="received">{@received}</strong></p>
    """
  end

  def action(:show, params, component) do
    put_state(component, :received, params[:message])
  end
end
