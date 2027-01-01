defmodule HologramFeatureTests.CrashServerFixture do
  use GenServer

  alias HologramFeatureTests.SelfExceptionFixture

  @impl GenServer
  def init(state), do: {:ok, state}

  @impl GenServer
  def handle_cast(:crash, _state), do: raise(SelfExceptionFixture)
end
