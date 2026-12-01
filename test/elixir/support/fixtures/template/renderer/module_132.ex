defmodule Hologram.Test.Fixtures.Template.Renderer.Module132 do
  use Hologram.Page

  route "/hologram-test-fixtures-template-renderer-module132"

  layout Hologram.Test.Fixtures.Template.Renderer.Module130

  @impl Page
  def template do
    ~HOLO"Module132"
  end
end
