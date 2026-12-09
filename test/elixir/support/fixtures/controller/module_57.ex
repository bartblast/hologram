defmodule Hologram.Test.Fixtures.Controller.Module57 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module57"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def init(_params, _component, server) do
    server
    |> put_response_body("answered by init/3")
    |> put_status(200)
  end

  @impl Page
  def template do
    ~HOLO"Module57"
  end
end
