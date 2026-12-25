# A page whose command starts a GenServer.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module24 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module20

  route "/hologram-test-fixtures-mix-tasks-compile-hologram-module24"

  layout Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module2

  @impl Page
  def command(:my_command, _params, server) do
    {:ok, _pid} = GenServer.start_link(Module20, 0)

    server
  end

  @impl Page
  def template do
    ~HOLO""
  end
end
