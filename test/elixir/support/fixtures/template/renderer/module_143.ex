defmodule Hologram.Test.Fixtures.Template.Renderer.Module143 do
  use Hologram.Page

  route "/hologram-test-fixtures-template-renderer-module143"

  layout Hologram.Test.Fixtures.Template.Renderer.Module142

  @impl Page
  def template do
    ~HOLO"<div>page</div>"
  end
end
