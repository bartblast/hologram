defmodule HologramFeatureTests.Realtime.Page35 do
  use Hologram.Page

  alias Hologram.Realtime

  route "/realtime/35"

  layout HologramFeatureTests.Components.DefaultLayout

  state :received, :string

  # Stands in for another process that subscribes the tab while the page's request runs. The sleep
  # leaves the browser the time to hear of the subscription before the page's answer.
  def init(_params, component, server) do
    Realtime.subscribe({:instance, server.instance_id}, {:room, 40}, "page")
    Process.sleep(1_000)

    {
      put_state(component, :received, "none"),
      put_subscription(server, {:room, 37})
    }
  end

  def template do
    ~HOLO"""
    <h1>Page 35</h1>
    <p>Received: <strong id="received">{@received}</strong></p>
    """
  end

  def action(:show, params, component) do
    put_state(component, :received, params[:message])
  end
end
