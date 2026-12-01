# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module198 do
  use Hologram.Component

  alias Hologram.Test.Fixtures.Entity.Module15

  prop :row, :any, default: %Module15{token: "tok_default_secret"}

  derived :row_token_server_only, :boolean, fn row -> server_only?(row.token) end

  @impl Component
  def template do
    ~HOLO"""
    stateless = {inspect(@row.token)}; derived = {inspect(@row_token_server_only)}
    """
  end
end
