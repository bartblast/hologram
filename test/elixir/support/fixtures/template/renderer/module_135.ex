defmodule Hologram.Test.Fixtures.Template.Renderer.Module135 do
  use Hologram.Component

  @impl Component
  def template do
    ~HOLO"abc"
  end
end
