# A page whose action deletes a module.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module25 do
  use Hologram.Page

  route "/hologram-test-fixtures-mix-tasks-compile-hologram-module25"

  layout Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module2

  state :value, :atom

  @impl Page
  def action(:my_action, _params, component) do
    put_state(component, :value, :erlang.delete_module(:my_module))
  end

  @impl Page
  def template do
    ~HOLO""
  end
end
