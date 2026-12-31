defmodule HologramFeatureTests.CounterServerFixture do
  use GenServer

  @impl GenServer
  def init(count), do: {:ok, count}

  @impl GenServer
  def handle_call(:count, _from, count), do: {:reply, count, count}

  @impl GenServer
  def handle_cast({:add, number}, count), do: {:noreply, count + number}

  def start_link(opts) do
    {count, opts} = Keyword.pop!(opts, :count)

    GenServer.start_link(__MODULE__, count, opts)
  end
end
