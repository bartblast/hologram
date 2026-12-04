defmodule Hologram.Test.Fixtures.Controller.Module64 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module64/:status"

  param :status, :integer

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def init(params, _component, server) do
    put_status(server, params.status)
  end

  @impl Page
  def template do
    ~HOLO"Module64"
  end
end
