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
      <button $click="downcase"> Downcase </button>
      <button $click="upcase"> Upcase </button>
      <button $click="trim"> Trim </button>
      <button $click="contains"> Contains </button>
      <button $click="replace"> Replace </button>
      <button $click="titlecase"> Titlecase </button>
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

  def action(:downcase, _params, component) do
    put_result(component, String.downcase(component.state.bin))
  end

  def action(:upcase, _params, component) do
    put_result(component, String.upcase(component.state.bin))
  end

  def action(:trim, _params, component) do
    put_result(component, String.trim(component.state.bin))
  end

  def action(:contains, _params, component) do
    put_state(component, :result, inspect(String.contains?(component.state.bin, "a")))
  end

  def action(:replace, _params, component) do
    put_result(component, String.replace(component.state.bin, "a", "b"))
  end

  def action(:titlecase, _params, component) do
    put_state(component, :result, inspect(:string.titlecase([64_256 | component.state.bin])))
  end

  defp put_result(component, result) do
    put_state(component, :result, inspect(:erlang.binary_to_list(result)))
  end
end
