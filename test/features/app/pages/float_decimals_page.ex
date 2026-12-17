defmodule HologramFeatureTests.FloatDecimalsPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/float-decimals"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="binary_rounding"> Binary rounding </button>
      <button $click="binary_large_float"> Binary large float </button>
      <button $click="charlist_rounding"> Charlist rounding </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:binary_rounding, _params, component) do
    result =
      4.94475
      |> wrap_term()
      |> :erlang.float_to_binary(decimals: 4)

    put_state(component, :result, result)
  end

  def action(:binary_large_float, _params, component) do
    result =
      1.0e22
      |> wrap_term()
      |> :erlang.float_to_binary(decimals: 2)

    put_state(component, :result, result)
  end

  def action(:charlist_rounding, _params, component) do
    result =
      4.94475
      |> wrap_term()
      |> :erlang.float_to_list(decimals: 4)
      |> List.to_string()

    put_state(component, :result, result)
  end
end
