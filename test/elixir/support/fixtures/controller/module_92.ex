# Raises an exception whose message isn't valid UTF-8.
defmodule Hologram.Test.Fixtures.Controller.Module92 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module92"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Fixture intentionally raises in init/3; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, init: 3}

  @impl Page
  def init(_params, _component, _server) do
    raise "expected invalid \xFF error"
  end

  @impl Page
  def template do
    ~HOLO"Module92"
  end
end
