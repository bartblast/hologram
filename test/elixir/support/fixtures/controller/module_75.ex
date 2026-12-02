defmodule Hologram.Test.Fixtures.Controller.Module75 do
  use Hologram.Component

  # Fixture intentionally raises in init/3; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, init: 3}

  @impl Component
  def init(_props, _component, _server) do
    raise "expected component error"
  end

  @impl Component
  def template do
    ~HOLO"Module75"
  end
end
