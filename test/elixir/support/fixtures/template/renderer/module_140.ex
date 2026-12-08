defmodule Hologram.Test.Fixtures.Template.Renderer.Module140 do
  use Hologram.Component

  alias Hologram.Test.Fixtures.Template.Renderer.Module135

  @impl Component
  def template do
    ~HOLO"<table><Module135 /></table>"
  end
end
