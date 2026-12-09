defmodule Hologram.Test.Fixtures.Template.Renderer.Module211 do
  use Hologram.Component

  @impl Component
  def template do
    ~HOLO"<div><svg><slot /></svg></div>"
  end
end
