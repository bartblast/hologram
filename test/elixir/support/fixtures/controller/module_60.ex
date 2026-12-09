# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module60 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module60"

  layout Hologram.Test.Fixtures.LayoutFixture

  middleware :broadcast
  middleware :deny

  def broadcast(server, _opts) do
    put_broadcast(server, {:instance, server.instance_id}, :earlier_action, text: "earlier")
  end

  def deny(server, _opts) do
    server
    |> put_broadcast({:instance, server.instance_id}, :terminal_action, text: "terminal")
    |> put_status(:forbidden)
  end

  @impl Page
  def init(_params, _component, _server) do
    raise "init must not run when middleware produces a terminal response"
  end

  @impl Page
  def template do
    ~HOLO"Module60"
  end
end
