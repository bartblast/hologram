defmodule Hologram.Test.Fixtures.Controller.Module88 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Controller.Module87

  route "/hologram-test-fixtures-controller-module88"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Fixture intentionally raises; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, init: 3}

  @impl Page
  def init(_params, _component, _server) do
    raise Module87
  end

  @impl Page
  def template do
    ~HOLO"Module88"
  end
end
