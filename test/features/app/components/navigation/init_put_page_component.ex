defmodule HologramFeatureTests.Components.Navigation.InitPutPageComponent do
  use Hologram.Component

  alias HologramFeatureTests.Navigation.Page3

  state :result, :string

  def init(_props, component) do
    component
    |> put_state(:result, "none")
    |> put_page(Page3, s: "abc", i: 123)
  end

  def template do
    ~HOLO"""
    <button $click="put_result">Put component result</button>
    <p>
      Component result: <strong id="component_result">{@result}</strong>
    </p>
    """
  end

  def action(:put_result, _params, component) do
    put_state(component, :result, "Component result")
  end
end
