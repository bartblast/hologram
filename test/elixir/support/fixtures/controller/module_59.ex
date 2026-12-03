defmodule Hologram.Test.Fixtures.Controller.Module59 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module59"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def init(_params, _component, server) do
    server
    |> put_broadcast({:instance, server.instance_id}, :my_broadcast_action, text: "hi")
    |> put_status(:forbidden)
  end

  @impl Page
  def template do
    ~HOLO"Module59"
  end
end
