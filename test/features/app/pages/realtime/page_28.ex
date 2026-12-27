defmodule HologramFeatureTests.Realtime.Page28 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Realtime.Page29

  route "/realtime/28"

  layout HologramFeatureTests.Components.DefaultLayout

  @own_channel {:room, 30}

  # Page29 subscribes to it too, so only the command below can end the tab's subscription to it.
  @shared_channel {:room, 31}

  state :received, :string
  state :result, :string

  def init(_params, component, server) do
    new_component = put_state(component, received: "none", result: "none")

    new_server =
      server
      |> put_subscription(@own_channel)
      |> put_subscription(@shared_channel)

    {new_component, new_server}
  end

  def template do
    ~HOLO"""
    <h1>Page 28</h1>
    <p>Received: <strong id="received">{@received}</strong></p>
    <p>Result: <strong id="result">{@result}</strong></p>
    <button $click={command: :unsubscribe_slowly}>Unsubscribe slowly</button>
    <Link to={Page29}>Go to Page 29</Link>
    """
  end

  def action(:show, params, component) do
    put_state(component, :received, params[:message])
  end

  def action(:show_unsubscribed, _params, component) do
    put_state(component, :result, "unsubscribed")
  end

  # The sleep stands in for a slow write, so that the link is pressed while the command runs.
  def command(:unsubscribe_slowly, _params, server) do
    Process.sleep(3_000)

    server
    |> delete_subscription(@shared_channel)
    |> put_action(:show_unsubscribed)
  end
end
