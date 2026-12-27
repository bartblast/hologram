# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module216 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Template.Renderer.Module138
  alias Hologram.Test.Fixtures.Template.Renderer.Module215

  route "/hologram-test-fixtures-template-renderer-module216"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO"""
    <Module138 />
    <Module215 cid="logging" />
    """
  end
end
