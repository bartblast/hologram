defmodule HologramFeatureTests.TickServerFixture do
  use GenServer

  @interval 20

  @impl GenServer
  def init(on_tick) do
    schedule_tick()

    {:ok, {on_tick, 1}}
  end

  @impl GenServer
  def handle_info(:tick, {on_tick, count}) do
    on_tick.(count)
    schedule_tick()

    {:noreply, {on_tick, count + 1}}
  end

  # Calls the function with 1, 2, 3 and so on.
  def start_link(on_tick) do
    GenServer.start_link(__MODULE__, on_tick, name: __MODULE__)
  end

  defp schedule_tick do
    Process.send_after(self(), :tick, @interval)
  end
end
