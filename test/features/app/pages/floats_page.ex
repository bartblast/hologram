defmodule HologramFeatureTests.FloatsPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/floats"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="float_to_binary"> Float to binary </button>
      <button $click="float_to_list"> Float to list </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:float_to_binary, _params, component) do
    result =
      30_362_806_462_743.55
      |> wrap_term()
      |> :erlang.float_to_binary([])

    put_state(component, :result, result)
  end

  def action(:float_to_list, _params, component) do
    result =
      30_362_806_462_743.55
      |> wrap_term()
      |> :erlang.float_to_list()
      |> List.to_string()

    put_state(component, :result, result)
  end
end
