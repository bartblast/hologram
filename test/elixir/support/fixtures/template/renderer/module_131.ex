defmodule Hologram.Test.Fixtures.Template.Renderer.Module131 do
  use Hologram.Component

  alias Hologram.Test.Fixtures.Template.Renderer.Module130

  @impl Component
  def init(_props, component, server) do
    {component, server}
  end

  @impl Component
  def template do
    ~HOLO"""
    <Module130 cid="nested_component" />
    """
  end
end
