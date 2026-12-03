defmodule Hologram.Test.Fixtures.Controller.Module52 do
  use Hologram.Component

  state :server_params, :map

  @impl Component
  def init(_props, component, server) do
    put_state(component, server_params: server.params)
  end

  @impl Component
  def template do
    ~HOLO"component = {inspect(@server_params)}"
  end
end
