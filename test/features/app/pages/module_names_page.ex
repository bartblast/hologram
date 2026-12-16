defmodule HologramFeatureTests.ModuleNamesPage do
  use Hologram.Page

  alias :"Elixir.HologramFeatureTests.ModuleNames.Dash-Mod", as: DashMod
  alias HologramFeatureTests.ModuleNames.Foo.Bar, as: FooDotBar
  alias HologramFeatureTests.ModuleNames.Foo_Bar, as: FooUnderscoreBar

  route "/module-names"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="underscore"> Underscore </button>
      <button $click="dot"> Dot </button>
      <button $click="dash"> Dash </button>
    </p>
    <p>
      Result: <strong id="result">{@result}</strong>
    </p>
    """
  end

  def action(:underscore, _params, component) do
    put_state(component, :result, FooUnderscoreBar.value())
  end

  def action(:dot, _params, component) do
    put_state(component, :result, FooDotBar.value())
  end

  def action(:dash, _params, component) do
    put_state(component, :result, DashMod.value())
  end
end
