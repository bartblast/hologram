defmodule HologramFeatureTests.SegmentErrorsPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/segment-errors"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="string_in_float_segment"> String in float segment </button>
      <button $click="float_in_integer_segment"> Float in integer segment </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:string_in_float_segment, _params, component) do
    value = wrap_term("abc")
    put_result(component, fn -> <<value::float>> end)
  end

  def action(:float_in_integer_segment, _params, component) do
    value = wrap_term(1.5)
    put_result(component, fn -> <<value::integer>> end)
  end

  defp put_result(component, fun) do
    result =
      try do
        inspect(fun.())
      rescue
        error in ArgumentError -> error.message
      end

    put_state(component, :result, result)
  end
end
