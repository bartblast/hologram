defmodule HologramFeatureTests.JavaScriptInterop.LoneSurrogatesPage do
  use Hologram.Page
  use Hologram.JS

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/js-interop/lone-surrogates"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="get_byte_sizes"> Get byte sizes </button>
    </p>
    <p>
      <button $click="compare_joined"> Compare joined </button>
    </p>
    <p>
      <button $click="convert_to_list"> Convert to list </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:compare_joined, _params, component) do
    joined = high_half() <> low_half()

    put_state(component, :result, {:compare_joined, joined == "\uFFFD\uFFFD"})
  end

  def action(:convert_to_list, _params, component) do
    put_state(component, :result, {:convert_to_list, :unicode.characters_to_list(high_half())})
  end

  def action(:get_byte_sizes, _params, component) do
    a = high_half()
    b = low_half()

    put_state(component, :result, {byte_size(a), byte_size(b), byte_size(a <> b)})
  end

  # The two halves of the surrogate pair JavaScript keeps U+1F600 as.

  defp high_half, do: JS.eval(~S("\uD83D"))

  defp low_half, do: JS.eval(~S("\uDE00"))
end
