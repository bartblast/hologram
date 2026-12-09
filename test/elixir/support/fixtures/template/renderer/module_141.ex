defmodule Hologram.Test.Fixtures.Template.Renderer.Module141 do
  use Hologram.Component

  alias Hologram.Test.Fixtures.Template.Renderer.Module134

  @impl Component
  def template do
    ~HOLO"<p><Module134 /></p>"
  end
end
