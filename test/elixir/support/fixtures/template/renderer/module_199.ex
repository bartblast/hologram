# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module199 do
  use Hologram.Component

  alias Hologram.Test.Fixtures.Entity.Module15

  prop :row, :any, default: %Module15{token: "tok_default_secret"}

  state :init_token_server_only, :boolean

  # It reads no state, so it's computed before init/3.
  derived :row_token_server_only, :boolean, fn row -> server_only?(row.token) end

  @impl Component
  def init(props, component, _server) do
    put_state(component, :init_token_server_only, server_only?(props.row.token))
  end

  @impl Component
  def template do
    ~HOLO"""
    stateful = {inspect(@row.token)}; derived = {inspect(@row_token_server_only)}; init = {inspect(@init_token_server_only)}
    """
  end
end
