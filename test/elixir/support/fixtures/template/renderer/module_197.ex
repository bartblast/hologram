# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module197 do
  use Hologram.Component

  prop :hidden, :string

  @impl Component
  def template do
    ~HOLO"""
    hidden = {@hidden}
    """
  end
end
