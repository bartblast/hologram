defmodule HologramFeatureTests.Realtime.Page34 do
  use Hologram.Page

  route "/realtime/34"

  layout HologramFeatureTests.Components.DefaultLayout

  @channel_37 {:room, 37}
  @channel_38 {:room, 38}
  @user_id 1

  # How many times each message came.
  state :counts, :map, default: %{}

  def init(_params, component, server) do
    {component, put_subscription(server, @channel_37)}
  end

  def template do
    ~HOLO"""
    <p id="counts">Counts: {%for {message, count} <- @counts}[{message}: {count}]{/for}</p>
    <button $click={command: :log_in}>Log in</button>
    <button $click={command: :log_out}>Log out</button>
    <button $click={command: :subscribe}>Subscribe</button>
    """
  end

  def action(:count, params, component) do
    counts = Map.update(component.state.counts, params.message, 1, &(&1 + 1))

    put_state(component, :counts, counts)
  end

  def command(:log_in, _params, server) do
    Map.put(server, :user_id, @user_id)
  end

  def command(:log_out, _params, server) do
    Map.put(server, :user_id, nil)
  end

  def command(:subscribe, _params, server) do
    put_subscription(server, @channel_38)
  end
end
