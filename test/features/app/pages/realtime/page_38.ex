defmodule HologramFeatureTests.Realtime.Page38 do
  use Hologram.Page

  route "/realtime/38"

  layout HologramFeatureTests.Components.DefaultLayout

  @channel_43 {:room, 43}
  @channel_44 {:room, 44}
  @user_id 1

  state :received_43, :string, default: "none"
  state :received_44, :string, default: "none"
  state :resubscribed?, :boolean, default: false

  def init(_params, component, server) do
    new_server =
      server
      |> put_subscription(@channel_43)
      |> put_subscription(@channel_44)

    {component, new_server}
  end

  def template do
    ~HOLO"""
    <p>Channel 43: <strong id="received-43">{@received_43}</strong></p>
    <p>Channel 44: <strong id="received-44">{@received_44}</strong></p>
    <p>Resubscribed: <strong id="resubscribed">{@resubscribed?}</strong></p>
    <button $click={command: :log_in}>Log in</button>
    <button $click={command: :log_out}>Log out</button>
    <button $click={command: :resubscribe}>Resubscribe</button>
    """
  end

  def action(:mark_resubscribed, _params, component) do
    put_state(component, :resubscribed?, true)
  end

  def action(:show_43, params, component) do
    put_state(component, :received_43, params.message)
  end

  def action(:show_44, params, component) do
    put_state(component, :received_44, params.message)
  end

  def command(:log_in, _params, server) do
    Map.put(server, :user_id, @user_id)
  end

  def command(:log_out, _params, server) do
    Map.put(server, :user_id, nil)
  end

  # Subscribes to a channel the page is subscribed to already.
  def command(:resubscribe, _params, server) do
    server
    |> put_subscription(@channel_43)
    |> put_action(:mark_resubscribed)
  end
end
