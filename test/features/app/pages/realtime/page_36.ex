defmodule HologramFeatureTests.Realtime.Page36 do
  use Hologram.Page

  alias Phoenix.PubSub

  route "/realtime/36"

  layout HologramFeatureTests.Components.DefaultLayout

  state :received, :string

  # Tells the test that the page has subscribed, then waits until the test lets it go on, so that the
  # test can remove the subscription to the first channel while the request runs.
  def init(_params, component, server) do
    new_server =
      server
      |> put_subscription({:room, 41})
      |> put_subscription({:room, 42})

    message = {:page_36_subscribed, server.instance_id, self()}
    PubSub.broadcast(Hologram.PubSub, "page_36", message)

    receive do
      :continue_page_36 -> :ok
    after
      10_000 -> raise "the test didn't let page 36 go on"
    end

    {put_state(component, :received, "none"), new_server}
  end

  def template do
    ~HOLO"""
    <h1>Page 36</h1>
    <p>Received: <strong id="received">{@received}</strong></p>
    """
  end

  # Keeps the earlier messages, so that one that shouldn't have come can't be hidden by the next.
  def action(:show, params, component) do
    put_state(component, :received, component.state.received <> ", " <> params[:message])
  end
end
