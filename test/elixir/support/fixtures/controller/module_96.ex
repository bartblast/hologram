# Raises an exception that declares the status 404 and whose message can't be read.
defmodule Hologram.Test.Fixtures.Controller.Module96 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Controller.Module95

  route "/hologram-test-fixtures-controller-module96"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Fixture intentionally raises in init/3; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, init: 3}

  @impl Page
  def init(_params, _component, _server) do
    raise %Module95{}
  end

  @impl Page
  def template do
    ~HOLO"Module96"
  end
end
