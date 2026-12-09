# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module61 do
  use Hologram.Component

  middleware :deny

  def deny(server, _opts) do
    server
    |> put_broadcast({:instance, server.instance_id}, :my_broadcast_action, text: "hi")
    |> put_status(:forbidden)
  end

  @impl Component
  def command(:my_command, _params, _server) do
    raise "command must not run when middleware produces a terminal response"
  end

  @impl Component
  def template do
    ~HOLO""
  end
end
