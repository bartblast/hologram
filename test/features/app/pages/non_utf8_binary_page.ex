defmodule HologramFeatureTests.NonUtf8BinaryPage do
  use Hologram.Page

  route "/non-utf8-binary"

  layout HologramFeatureTests.Components.DefaultLayout

  state :bin, :any
  state :renders, :integer
  state :result, :string

  def init(_params, component, _server) do
    put_state(component, bin: <<255, 254>>, renders: 0, result: nil)
  end

  # Inspecting the binary on the client reads its text, which caches that it isn't valid UTF-8.
  def template do
    ~HOLO"""
    <p>
      <button $click="render"> Render </button>
      <button $click="copy"> Copy </button>
      <button $click="concat"> Concat </button>
    </p>
    <p>
      Binary: <strong id="bin"><code>{inspect(@bin)}</code></strong>
      Renders: <strong id="renders"><code>{@renders}</code></strong>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:render, _params, component) do
    put_state(component, :renders, component.state.renders + 1)
  end

  def action(:copy, _params, component) do
    put_result(component, :binary.copy(component.state.bin, 2))
  end

  def action(:concat, _params, component) do
    put_result(component, component.state.bin <> "a")
  end

  defp put_result(component, result) do
    put_state(component, :result, inspect(:erlang.binary_to_list(result)))
  end
end
