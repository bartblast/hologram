# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module54 do
  use Hologram.Component

  middleware :record_params

  def record_params(server, _opts) do
    put_stash(server, :middleware_params, server.params)
  end

  @impl Component
  def command(:my_command_a, _params, server) do
    put_action(server, :my_action_a, middleware_params: get_stash(server, :middleware_params))
  end

  def command(:my_command_b, params, server) do
    put_action(server, :my_action_b, params: params, server_params: server.params)
  end

  @impl Component
  def template do
    ~HOLO""
  end
end
