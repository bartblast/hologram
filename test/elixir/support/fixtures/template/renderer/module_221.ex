defmodule Hologram.Test.Fixtures.Template.Renderer.Module221 do
  use Hologram.Component

  alias Hologram.Test.Fixtures.Template.Renderer.Module14

  @impl Component
  def init(_props, component, _server) do
    put_page(component, Module14)
  end

  @impl Component
  def template do
    ~HOLO"<slot />"
  end
end
