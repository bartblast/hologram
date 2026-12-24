defmodule HologramFeatureTests.Commands.BigCommandPage do
  use Hologram.Page

  route "/commands/big-command"

  layout HologramFeatureTests.Components.DefaultLayout

  state :received_size, :integer, default: 0

  def template do
    ~HOLO"""
    <p>
      <button $click={:send_text, size: 1_500_000}>Send 1.5 MB</button>
      <button $click={:send_text, size: 8_100_000}>Send 8.1 MB</button>
    </p>
    <p>
      Received size: <strong id="received_size"><code>{@received_size}</code></strong>
    </p>
    """
  end

  def action(:send_text, params, component) do
    put_command(component, :measure_text, text: String.duplicate("a", params.size))
  end

  def action(:show_received_size, params, component) do
    put_state(component, :received_size, params.size)
  end

  def command(:measure_text, params, server) do
    put_action(server, :show_received_size, size: byte_size(params.text))
  end
end
