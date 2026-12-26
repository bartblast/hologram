defmodule HologramFeatureTests.Realtime.Page36 do
  use Hologram.Page

  alias Phoenix.PubSub

  route "/realtime/36"

  layout HologramFeatureTests.Components.DefaultLayout

  state :received, :string

  # Tells the test that the page has subscribed. The sleep stands in for a slow read, so that the
  # test can remove the subscription to the first channel while the request runs.
  def init(_params, component, server) do
    new_server =
      server
      |> put_subscription({:room, 41})
      |> put_subscription({:room, 42})

    PubSub.broadcast(Hologram.PubSub, "page_36", {:page_36_subscribed, server.instance_id})
    Process.sleep(3_000)

    {put_state(component, :received, "none"), new_server}
  end

  def template do
    ~HOLO"""
    <h1>Page 36</h1>
    <p>Received: <strong id="received">{@received}</strong></p>
    """
  end

  def action(:show, params, component) do
    put_state(component, :received, params[:message])
  end
end
