# credo:disable-for-this-file Credo.Check.Readability.Specs
# Its init/3 runs the function the test put in the process dictionary under the module's name.
defmodule Hologram.Test.Fixtures.Controller.Module115 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module115"

  layout Hologram.Test.Fixtures.LayoutWithRuntime

  @impl Page
  def init(_params, _component, server) do
    Process.get(__MODULE__).(server)
  end

  @impl Page
  def template do
    ~HOLO""
  end
end
