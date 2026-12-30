defmodule HologramFeatureTests.Navigation.Page10 do
  use Hologram.Page

  alias HologramFeatureTests.Components.Navigation.InitPutPageComponent

  route "/navigation/10"

  layout HologramFeatureTests.Components.DefaultLayout

  state :component_shown?, :boolean

  def init(_params, component, _server) do
    put_state(component, :component_shown?, false)
  end

  def template do
    ~HOLO"""
    <h1>Page 10 title</h1>
    <button $click="show_component">Show component</button>
    {%if @component_shown?}
      <InitPutPageComponent cid="init_put_page_component" />
    {/if}
    """
  end

  def action(:show_component, _params, component) do
    put_state(component, :component_shown?, true)
  end
end
