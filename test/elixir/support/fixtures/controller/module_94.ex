# Raises an exception whose message can't be read.
defmodule Hologram.Test.Fixtures.Controller.Module94 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Controller.Module93

  route "/hologram-test-fixtures-controller-module94"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Fixture intentionally raises in init/3; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, init: 3}

  @impl Page
  def init(_params, _component, _server) do
    raise %Module93{}
  end

  @impl Page
  def template do
    ~HOLO"Module94"
  end
end
