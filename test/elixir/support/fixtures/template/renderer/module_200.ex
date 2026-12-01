# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module200 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Entity.Module15

  route "/hologram-test-fixtures-template-renderer-module200"

  layout Hologram.Test.Fixtures.Template.Renderer.Module185,
    row: %Module15{token: "tok_layout_secret"}

  @impl Page
  def template do
    ~HOLO"""
    page
    """
  end
end
