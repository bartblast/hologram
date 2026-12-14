defmodule HologramFeatureTests.Realtime.Page26 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Realtime.Page27

  route "/realtime/26"

  layout HologramFeatureTests.Components.RealtimeLateReplyLayout

  # Page27 isn't subscribed to it, so a self echo on it must not reach Page27's page module.
  @page_channel {:room, 29}

  @marker_channel {:room, 26}

  def init(_params, component, server) do
    {component, put_subscription(server, @page_channel)}
  end

  def template do
    ~HOLO"""
    <h1>Page 26</h1>
    <button $click={command: :broadcast_slowly}>Broadcast slowly</button>
    <Link to={Page27}>Go to Page 27</Link>
    """
  end

  # The sleep stands in for a slow write, so that the reply lands after the navigation.
  def command(:broadcast_slowly, _params, server) do
    Process.sleep(3_000)

    server
    |> put_broadcast(@page_channel, :show_echo, message: "echoed")
    |> put_broadcast(@marker_channel, :show_landed, message: "landed")
  end
end
