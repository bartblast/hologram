# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module58 do
  use GenServer

  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module4
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Struct1

  def my_fun, do: :ok

  @impl GenServer
  def init(_arg), do: {:ok, %Struct1{}}

  @impl GenServer
  def handle_call(task, _from, state), do: {:reply, {Task.await(task), Module4}, state}
end
