defmodule Hologram.Test.Fixtures.Template.Renderer.Module127 do
  use Hologram.Page

  route "/hologram-test-fixtures-template-renderer-module127"

  layout Hologram.Test.Fixtures.Template.Renderer.Module129

  @impl Page
  def init(_params, component, server) do
    {component, put_status(server, 404)}
  end

  # Raises when evaluated, since the var is not defined.
  @impl Page
  def template do
    ~HOLO"""
    {@undefined_var}
    """
  end
end
