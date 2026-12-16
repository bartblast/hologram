defmodule HologramFeatureTests.MapComparisonPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/map-comparison"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="map_less_than_map"> Map less than map </button>
      <button $click="integer_less_than_map"> Integer less than map </button>
      <button $click="sort_maps"> Sort maps </button>
      <button $click="max_of_tuples_with_maps"> Max of tuples with maps </button>
      <button $click="atom_less_than_function"> Atom less than function </button>
      <button $click="reference_less_than_function"> Reference less than function </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:map_less_than_map, _params, component) do
    put_result(component, wrap_term(%{a: 1}) < wrap_term(%{b: 1}))
  end

  def action(:integer_less_than_map, _params, component) do
    put_result(component, wrap_term(1) < wrap_term(%{a: 1}))
  end

  def action(:sort_maps, _params, component) do
    put_result(component, Enum.sort([%{b: 1}, %{a: 1}]))
  end

  def action(:max_of_tuples_with_maps, _params, component) do
    put_result(component, Enum.max([{1, %{a: 1}}, {1, %{a: 2}}]))
  end

  def action(:atom_less_than_function, _params, component) do
    put_result(component, wrap_term(:a) < wrap_term(fn -> 1 end))
  end

  def action(:reference_less_than_function, _params, component) do
    put_result(component, wrap_term(make_ref()) < wrap_term(fn -> 1 end))
  end

  defp put_result(component, result) do
    put_state(component, :result, inspect(result))
  end
end
