defmodule Hologram.Test.Fixtures.Template.Renderer.Module213 do
  use Hologram.Component

  @impl Component
  def template do
    ~HOLO"<slot />"
  end
end
