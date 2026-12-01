# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module195 do
  use Hologram.Component
  use Hologram.DB

  prop :read_token, :any

  derived :derived_token, :string, fn read_token -> inspect(read_token.()) end

  @impl Component
  def template do
    ~HOLO"""
    template = {inspect(@read_token.())}; derived = {@derived_token}
    """
  end
end
