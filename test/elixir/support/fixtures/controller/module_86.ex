defmodule Hologram.Test.Fixtures.Controller.Module86 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Controller.Module85

  route "/hologram-test-fixtures-controller-module86"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Fixture intentionally raises; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, init: 3}

  @impl Page
  def init(_params, _component, _server) do
    raise Module85
  end

  @impl Page
  def template do
    ~HOLO"Module86"
  end
end
