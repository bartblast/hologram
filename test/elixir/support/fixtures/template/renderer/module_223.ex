defmodule Hologram.Test.Fixtures.Template.Renderer.Module223 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Template.Renderer.Module14

  route "/hologram-test-fixtures-template-renderer-module223"

  layout Hologram.Test.Fixtures.Template.Renderer.Module49

  @impl Page
  def init(_params, component, _server) do
    put_page(component, Module14)
  end

  @impl Page
  def template do
    ~HOLO"page template"
  end
end
