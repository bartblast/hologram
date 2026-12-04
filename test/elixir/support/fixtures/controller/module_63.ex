# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module63 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module63/:status"

  param :status, :integer

  layout Hologram.Test.Fixtures.LayoutFixture

  middleware :end_request

  def end_request(server, _opts) do
    send(self(), :module_63_middleware_run)

    put_status(server, server.params.status)
  end

  @impl Page
  def template do
    ~HOLO"Module63"
  end
end
