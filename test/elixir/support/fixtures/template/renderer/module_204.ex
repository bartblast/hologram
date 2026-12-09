defmodule Hologram.Test.Fixtures.Template.Renderer.Module204 do
  use Hologram.Page

  alias Hologram.Sync.Rebuild

  route "/hologram-test-fixtures-template-renderer-module204"

  layout Hologram.Test.Fixtures.Template.Renderer.Module49

  @impl Page
  def init(_params, component, _server) do
    Rebuild.put_seq(Rebuild.seq() + 1)

    component
  end

  @impl Page
  def template do
    ~HOLO"""
    page template
    """
  end
end
