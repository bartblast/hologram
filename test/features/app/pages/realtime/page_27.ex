defmodule HologramFeatureTests.Realtime.Page27 do
  use Hologram.Page

  route "/realtime/27"

  layout HologramFeatureTests.Components.RealtimeLateReplyLayout

  state :echo, :string

  def init(_params, component, _server) do
    put_state(component, :echo, "none")
  end

  def template do
    ~HOLO"""
    <h1>Page 27</h1>
    <p>Page echo: <strong id="page-echo">{@echo}</strong></p>
    <button $click={command: :broadcast}>Broadcast</button>
    """
  end

  # Page27 isn't subscribed to the channel this action is broadcast on, so only a self echo
  # delivered against Page26's subscriptions can run it.
  def action(:show_echo, params, component) do
    put_state(component, :echo, params[:message])
  end

  # Broadcasts on the channel the layout's late subscribe_slowly reply would have added. The
  # marker broadcast shows that the reply has landed.
  def command(:broadcast, _params, server) do
    server
    |> put_broadcast({:room, 27}, :show_put, message: "echoed")
    |> put_broadcast({:room, 26}, :show_landed, message: "sent")
  end
end
