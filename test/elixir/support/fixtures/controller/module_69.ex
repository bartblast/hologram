# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module69 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module69"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def init(_params, _component, server) do
    server
    |> put_response_header("content-range", "bytes */123")
    |> put_response_header("content-type", "text/csv")
    |> put_status(:range_not_satisfiable)
  end

  @impl Page
  def template do
    ~HOLO"Module69"
  end
end
