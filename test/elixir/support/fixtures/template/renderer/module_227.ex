# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module227 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Template.Renderer.Module226

  route "/hologram-test-fixtures-template-renderer-module227"

  layout Hologram.Test.Fixtures.Template.Renderer.Module49

  @impl Page
  def template do
    ~HOLO"""
    <Module226 />
    """
  end
end
