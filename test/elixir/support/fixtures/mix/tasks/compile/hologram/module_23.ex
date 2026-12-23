# A page whose action starts a GenServer.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module23 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module20

  route "/hologram-test-fixtures-mix-tasks-compile-hologram-module23"

  layout Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module2

  state :value, :integer

  @impl Page
  def action(:my_action, _params, component) do
    {:ok, pid} = GenServer.start_link(Module20, 0)

    put_state(component, :value, GenServer.call(pid, :next))
  end

  @impl Page
  def template do
    ~HOLO""
  end
end
