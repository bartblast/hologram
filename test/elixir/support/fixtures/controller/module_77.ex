defmodule Hologram.Test.Fixtures.Controller.Module77 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module77"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Fixture intentionally throws; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, init: 3}

  @impl Page
  def init(_params, _component, _server) do
    throw(:expected_throw)
  end

  @impl Page
  def template do
    ~HOLO"Module77"
  end
end
