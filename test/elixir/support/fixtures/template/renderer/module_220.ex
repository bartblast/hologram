# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module220 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Template.Renderer.Module219

  route "/hologram-test-fixtures-template-renderer-module220"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO"""
    <Module219 />
    """
  end
end
