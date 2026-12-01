defmodule Hologram.Test.Fixtures.Template.Renderer.Module129 do
  use Hologram.Component

  @impl Component
  def init(_props, _component, _server) do
    raise "layout's init/3 must not run when the page's init/3 ends the request"
  end

  @impl Component
  def template do
    ~HOLO"<slot />"
  end
end
