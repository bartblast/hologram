defmodule Hologram.Test.Fixtures.Template.Renderer.Module224 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Template.Renderer.Module14

  route "/hologram-test-fixtures-template-renderer-module224"

  layout Hologram.Test.Fixtures.Template.Renderer.Module49

  @impl Page
  def init(_params, component, server) do
    {put_page(component, Module14, a: 1), put_redirect(server, Module14)}
  end

  @impl Page
  def template do
    ~HOLO"page template"
  end
end
