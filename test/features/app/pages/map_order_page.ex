defmodule HologramFeatureTests.MapOrderPage do
  use Hologram.Page

  route "/map-order"

  layout HologramFeatureTests.Components.DefaultLayout

  # The pairs live in state, in an order other than the BEAM's, so the compiler can't fold the map
  # into a constant and the client builds it at runtime.
  state :pairs, :list
  state :result, :string

  def init(_params, component, _server) do
    pairs = [{"b", 1}, {2.0, 2}, {3, 6}, {1, 3}, {"a", 4}, {{1}, 5}]

    put_state(component, pairs: pairs, result: "server " <> list_map(pairs))
  end

  def template do
    ~HOLO"""
    <p>
      <button id="list_map" $click="list_map"> list_map </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:list_map, _params, component) do
    put_state(component, :result, "client " <> list_map(component.state.pairs))
  end

  defp list_map(pairs) do
    pairs
    |> Map.new()
    |> Map.to_list()
    |> inspect()
  end
end
