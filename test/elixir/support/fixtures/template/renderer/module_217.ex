# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module217 do
  use Hologram.Page

  alias Hologram.Policy

  route "/hologram-test-fixtures-template-renderer-module217"

  layout Hologram.Test.Fixtures.Template.Renderer.Module49

  @impl Page
  def init(_params, component, _server) do
    :persistent_term.put({Policy, :cursor_digest}, "fedcba9876543210fedcba9876543210")

    component
  end

  @impl Page
  def template do
    ~HOLO"""
    page template
    """
  end
end
