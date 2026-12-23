# credo:disable-for-this-file Credo.Check.Readability.Specs
# A GenServer whose callbacks use a struct and a helper no page's code names.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module20 do
  use GenServer

  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module21
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module22

  def start_link(count), do: GenServer.start_link(__MODULE__, count)

  @impl GenServer
  def init(count), do: {:ok, %Module21{count: count}}

  @impl GenServer
  def handle_call(:next, _from, state) do
    next_state = Module22.next(state)

    {:reply, next_state.count, next_state}
  end
end
