defmodule Hologram.Test.Fixtures.Controller.Module110 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module110"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def init(_params, component, _server) do
    send(self(), :page_init_ran)

    component
  end

  @impl Page
  def template do
    ~HOLO""
  end
end
