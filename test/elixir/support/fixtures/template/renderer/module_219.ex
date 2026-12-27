# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module219 do
  use Hologram.Component
  use Hologram.DB

  alias Hologram.Test.Fixtures.Entity.Module30

  derived :entities, [Module30], fn -> include(Module30, followers) end

  @impl Component
  def template do
    ~HOLO"""
    count = {length(@entities)}
    """
  end
end
