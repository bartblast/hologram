# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module201 do
  use Hologram.Component

  alias Hologram.Test.Fixtures.Entity.Module15

  prop :row, :any,
    default: %Module15{token: "tok_default_secret"},
    values: [%Module15{token: "tok_default_secret"}, %Module15{token: "tok_other_secret"}]

  @impl Component
  def template do
    ~HOLO"""
    limited = {inspect(@row.token)}
    """
  end
end
