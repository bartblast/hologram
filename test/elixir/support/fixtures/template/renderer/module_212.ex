defmodule Hologram.Test.Fixtures.Template.Renderer.Module212 do
  use Hologram.Component

  alias Hologram.Test.Fixtures.Template.Renderer.Module213

  @impl Component
  def template do
    ~HOLO"<Module213><div><svg><slot /></svg></div></Module213>"
  end
end
