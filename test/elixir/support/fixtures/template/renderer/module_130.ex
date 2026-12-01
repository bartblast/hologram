defmodule Hologram.Test.Fixtures.Template.Renderer.Module130 do
  use Hologram.Component

  @impl Component
  def init(_props, _component, server) do
    put_status(server, 404)
  end

  @impl Component
  def template do
    ~HOLO"<slot />"
  end
end
