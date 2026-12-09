# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module65 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module65"

  layout Hologram.Test.Fixtures.LayoutFixture

  middleware :end_request

  def end_request(server, _opts) do
    server
    |> put_response_body("")
    |> put_status(:forbidden)
  end

  @impl Page
  def template do
    ~HOLO"Module65"
  end
end
