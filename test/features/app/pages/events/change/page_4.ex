defmodule HologramFeatureTests.Events.Change.Page4 do
  use Hologram.Page

  route "/events/change/4"

  layout HologramFeatureTests.Components.DefaultLayout

  state :text, :string

  def init(_params, component, _server) do
    put_state(component, :text, "")
  end

  def template do
    ~HOLO"""
    <p>
      <input $change="handle_text_input_change" type="text" id="text_input_elem" value={@text} />
    </p>

    <p>
      Byte size: <strong id="byte_size"><code>{byte_size(@text)}</code></strong>
    </p>
    """
  end

  def action(:handle_text_input_change, params, component) do
    put_state(component, :text, params.event.value)
  end
end
