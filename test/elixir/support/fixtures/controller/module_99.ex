defmodule Hologram.Test.Fixtures.Controller.Module99 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Controller.Module98

  route "/hologram-test-fixtures-controller-module99"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Fixture intentionally raises; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, init: 3}

  @impl Page
  def init(_params, _component, _server) do
    raise Module98
  end

  @impl Page
  def template do
    ~HOLO"Module99"
  end
end
