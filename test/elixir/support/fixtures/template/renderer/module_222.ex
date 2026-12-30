defmodule Hologram.Test.Fixtures.Template.Renderer.Module222 do
  use Hologram.Component

  alias Hologram.Test.Fixtures.Template.Renderer.Module14

  @impl Component
  def init(_props, component, server) do
    {put_page(component, Module14, a: 1), server}
  end

  @impl Component
  def template do
    ~HOLO"<slot />"
  end
end
