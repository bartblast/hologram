defmodule HologramFeatureTests.BigIntegerDivisionPage do
  use Hologram.Page

  route "/big-integer-division"

  layout HologramFeatureTests.Components.DefaultLayout

  # The operands live in state so the compiler can't fold the calls into constants.
  state :integer, :integer
  state :divisor, :integer
  state :float, :float
  state :result, :string

  def init(_params, component, _server) do
    put_state(component,
      integer: 9_007_199_254_740_993,
      divisor: 3,
      float: 894_409_892_244_004.25,
      result: nil
    )
  end

  def template do
    ~HOLO"""
    <p>
      <button id="div" $click="div"> div </button>
      <button id="floor_div" $click="floor_div"> floor_div </button>
      <button id="float_round" $click="float_round"> float_round </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:div, _params, component) do
    result = div(component.state.integer, component.state.divisor)
    put_state(component, :result, Integer.to_string(result))
  end

  def action(:floor_div, _params, component) do
    result = Integer.floor_div(component.state.integer, component.state.divisor)
    put_state(component, :result, Integer.to_string(result))
  end

  def action(:float_round, _params, component) do
    float = component.state.float
    rounded = Float.round(float, 2)

    put_state(component, :result, "#{Float.to_string(rounded)} #{rounded == float}")
  end
end
