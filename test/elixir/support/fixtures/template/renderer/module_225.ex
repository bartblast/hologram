defmodule Hologram.Test.Fixtures.Template.Renderer.Module225 do
  use Hologram.Page

  route "/hologram-test-fixtures-template-renderer-module225"

  layout Hologram.Test.Fixtures.Template.Renderer.Module221

  @impl Page
  def template do
    ~HOLO"page template"
  end
end
