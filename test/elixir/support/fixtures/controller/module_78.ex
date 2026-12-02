defmodule Hologram.Test.Fixtures.Controller.Module78 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module78"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Fixture intentionally exits; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, init: 3}

  @impl Page
  def init(_params, _component, _server) do
    exit(:expected_exit)
  end

  @impl Page
  def template do
    ~HOLO"Module78"
  end
end
