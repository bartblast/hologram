defmodule HologramFeatureTests.InvalidUtf8Rendering.Page2 do
  use Hologram.Page

  route "/invalid-utf8-rendering/2"

  layout HologramFeatureTests.Components.DefaultLayout

  state :first_half, :any
  state :renders, :integer
  state :second_half, :any
  state :value, :any

  # The two halves are the bytes of one character, "ż". Neither is valid UTF-8 on its own.
  def init(_params, component, _server) do
    put_state(component,
      first_half: <<0xC5>>,
      renders: 0,
      second_half: <<0xBC>>,
      value: <<0xFF>>
    )
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="render"> Render </button>
      <button $click="change"> Change </button>
    </p>
    <p>
      Renders: <strong id="renders"><code>{@renders}</code></strong>
    </p>
    <p>
      Value: <strong id="value" title="a{@value}b">a{@value}b</strong>
    </p>
    <p>
      Split character: <strong id="split">a{@first_half}{@second_half}b</strong>
    </p>
    """
  end

  # The new value ends in the middle of a character, and the new halves make "€".
  def action(:change, _params, component) do
    put_state(component,
      first_half: <<0xE2, 0x82>>,
      second_half: <<0xAC>>,
      value: <<"caf", 0xC3>>
    )
  end

  def action(:render, _params, component) do
    put_state(component, :renders, component.state.renders + 1)
  end
end
