defmodule Hologram.Test.Fixtures.Controller.Module55 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module55"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def init(_params, component, server) do
    new_server =
      server
      |> put_response_header("content-security-policy", "default-src 'none'")
      |> put_response_header("content-type", "text/csv")
      |> put_response_body("denied,by,init")
      |> put_subscription(:room_page)
      |> put_status(:forbidden)

    {component, new_server}
  end

  @impl Page
  def template do
    ~HOLO"Module55"
  end
end
