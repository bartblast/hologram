# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module109 do
  use Hologram.Component

  @impl Component
  def command(:my_command_logging_in, %{user_id: user_id}, server) do
    put_user_id(server, user_id)
  end

  def command(:my_command_logging_out, _params, server) do
    delete_user_id(server)
  end

  def command(:my_command_changing_nothing, _params, server) do
    server
  end

  @impl Component
  def template do
    ~HOLO""
  end
end
