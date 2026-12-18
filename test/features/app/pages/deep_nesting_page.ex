defmodule HologramFeatureTests.DeepNestingPage do
  use Hologram.Page

  route "/deep-nesting"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="equal"> Equal </button>
      <button $click="less_than"> Less than </button>
      <button $click="sort"> Sort </button>
      <button $click="map_key"> Map key </button>
      <button $click="inspect"> Inspect </button>
      <button $click="send_to_server"> Send to server </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:equal, _params, component) do
    put_result(component, deep(1) == deep(1))
  end

  def action(:less_than, _params, component) do
    put_result(component, deep(1) < deep(2))
  end

  def action(:sort, _params, component) do
    put_result(component, Enum.sort([deep(2), deep(1)]) == [deep(1), deep(2)])
  end

  def action(:map_key, _params, component) do
    map = Map.put(%{}, deep(1), :found)

    put_result(component, Map.fetch(map, deep(1)))
  end

  def action(:inspect, _params, component) do
    text = inspect(deep(1), limit: :infinity)

    # Not String.length/1, which recurses once per grapheme on the client (#869).
    put_result(component, byte_size(text))
  end

  def action(:send_to_server, _params, component) do
    put_command(component, :check_on_server, term: deep(1))
  end

  def action(:checked_on_server, params, component) do
    put_result(component, {params.equal, params.term == deep(1)})
  end

  def command(:check_on_server, params, server) do
    put_action(server, :checked_on_server, equal: params.term == deep(1), term: params.term)
  end

  # Builds {{...{bottom}...}} 50,000 levels deep, past what the browser's stack takes when a term
  # is walked by plain recursion.
  defp deep(bottom) do
    :lists.foldl(fn _index, acc -> {acc} end, bottom, :lists.seq(1, 50_000))
  end

  defp put_result(component, result) do
    put_state(component, :result, inspect(result))
  end
end
