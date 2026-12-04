# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module50 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.LayoutFixture

  route "/hologram-test-fixtures-controller-module50/:aaa/:bbb"

  param :aaa, :integer
  param :bbb, :string

  layout LayoutFixture

  middleware :show_params

  def show_params(server, _opts) do
    server
    |> put_response_body(inspect(server.params))
    |> put_status(:ok)
  end

  @impl Page
  def template do
    ~HOLO"Module50"
  end
end
