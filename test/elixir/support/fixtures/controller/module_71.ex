defmodule Hologram.Test.Fixtures.Controller.Module71 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module71"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Fixture intentionally raises in init/3; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, init: 3}

  @impl Page
  def init(_params, _component, _server) do
    raise "expected init error"
  end

  @impl Page
  def template do
    ~HOLO"Module71"
  end
end
