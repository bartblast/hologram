# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module58 do
  use Hologram.Component

  alias Hologram.Test.Fixtures.Controller.Module4

  @impl Component
  def command(:my_command_with_broadcast, _params, server) do
    server
    |> put_broadcast({:instance, server.instance_id}, :my_broadcast_action, text: "hi")
    |> put_status(:forbidden)
  end

  def command(:my_command_with_content_type, _params, server) do
    server
    |> put_response_header("content-type", "text/plain")
    |> put_status(:forbidden)
  end

  def command(:my_command_with_redirect, _params, server) do
    put_redirect(server, Module4)
  end

  def command(:my_command_with_status, _params, server) do
    put_status(server, :forbidden)
  end

  @impl Component
  def template do
    ~HOLO""
  end
end
