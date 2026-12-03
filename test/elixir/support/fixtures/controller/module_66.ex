# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module66 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Controller.Module4

  route "/hologram-test-fixtures-controller-module66"

  layout Hologram.Test.Fixtures.LayoutFixture

  middleware :end_request

  def end_request(server, _opts) do
    server
    |> put_redirect(Module4)
    |> put_status(:forbidden)
  end

  @impl Page
  def template do
    ~HOLO"Module66"
  end
end
