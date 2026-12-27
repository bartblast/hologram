# credo:disable-for-this-file Credo.Check.Readability.Specs
# Its command runs the function the test put in the process dictionary under the module's name.
defmodule Hologram.Test.Fixtures.Controller.Module116 do
  use Hologram.Component

  @impl Component
  def template do
    ~HOLO""
  end

  @impl Component
  def command(:my_command, _params, server) do
    Process.get(__MODULE__).(server)
  end
end
