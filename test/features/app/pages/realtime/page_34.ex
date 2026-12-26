defmodule HologramFeatureTests.Realtime.Page34 do
  use Hologram.Page

  alias Hologram.Realtime
  alias HologramFeatureTests.Realtime.Page32

  route "/realtime/34"

  layout HologramFeatureTests.Components.DefaultLayout

  # Stands in for another process that subscribes the tab while the page's request runs. The sleep
  # leaves the browser the time to hear of the subscription before it asks for Page32.
  def init(_params, _component, server) do
    Realtime.subscribe({:instance, server.instance_id}, {:room, 38}, "page")
    Process.sleep(1_000)

    put_redirect(server, Page32)
  end

  def template do
    ~HOLO"""
    <h1>Page 34</h1>
    """
  end
end
