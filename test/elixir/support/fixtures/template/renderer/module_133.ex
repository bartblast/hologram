defmodule Hologram.Test.Fixtures.Template.Renderer.Module133 do
  use Hologram.Component

  prop :body, :any

  @impl Component
  def template do
    ~HOLO"{@body}"
  end
end
