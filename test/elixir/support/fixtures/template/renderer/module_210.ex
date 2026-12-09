defmodule Hologram.Test.Fixtures.Template.Renderer.Module210 do
  use Hologram.Component

  @impl Component
  def template do
    ~HOLO"""
    <path viewBox="0 0 1 1" />
    """
  end
end
