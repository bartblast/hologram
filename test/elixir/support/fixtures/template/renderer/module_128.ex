defmodule Hologram.Test.Fixtures.Template.Renderer.Module128 do
  use Hologram.Page

  route "/hologram-test-fixtures-template-renderer-module128"

  layout Hologram.Test.Fixtures.Template.Renderer.Module129

  @impl Page
  def init(_params, _component, server) do
    put_status(server, 403)
  end

  # Raises when evaluated, since the var is not defined.
  @impl Page
  def template do
    ~HOLO"""
    {@undefined_var}
    """
  end
end
