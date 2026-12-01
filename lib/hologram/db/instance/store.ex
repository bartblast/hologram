defmodule Hologram.DB.Instance.Store do
  @moduledoc false

  # What a test run's instances (see Hologram.DB.Instance) share: the registry their processes are
  # named in, and a table of what is known of each one. While it runs, a flag kept as a persistent
  # term has every process look for an instance of its own. Nothing else starts it, so anywhere but
  # in a test run the look costs one read of a term that isn't there.

  use GenServer

  @registry Hologram.DB.InstanceRegistry

  @running_key {__MODULE__, :running?}

  @table __MODULE__

  @doc """
  Returns what `put_final_seq/2` put last for the instance with the given id, or nil when it put
  nothing.
  """
  @spec final_seq(String.t()) :: {:atomics.atomics_ref(), String.t() | nil} | nil
  def final_seq(instance_id) do
    case :ets.lookup(@table, {:final_seq, instance_id}) do
      [{_key, published}] -> published
      [] -> nil
    end
  end

  @doc """
  Keeps the cell and the log id the instance with the given id publishes its final limit with (see
  `Hologram.Sync.FinalSeq`).
  """
  @spec put_final_seq(String.t(), {:atomics.atomics_ref(), String.t() | nil}) :: :ok
  def put_final_seq(instance_id, published) do
    :ets.insert(@table, {{:final_seq, instance_id}, published})

    :ok
  end

  @doc """
  Returns the name of the registry the processes of instances are named in (see
  `Hologram.DB.Instance.new/1`).
  """
  @spec registry() :: atom
  def registry, do: @registry

  @doc """
  Returns whether the store runs, which is what has a process look for an instance of its own.
  """
  @spec running?() :: boolean
  def running?, do: :persistent_term.get(@running_key, false)

  @doc """
  Starts the store.
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(_opts \\ []) do
    GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  end

  # Trapping exits is what has terminate/2 run when the store is stopped by its supervisor.
  @impl GenServer
  def init(nil) do
    Process.flag(:trap_exit, true)

    registry = start_registry()

    :ets.new(@table, [:named_table, :public, read_concurrency: true])
    :persistent_term.put(@running_key, true)

    {:ok, registry}
  end

  @impl GenServer
  def handle_info({:EXIT, registry, reason}, registry), do: {:stop, reason, registry}

  def handle_info(_message, registry), do: {:noreply, registry}

  # The registry is stopped here rather than left to the link, so its name is free once the store
  # has stopped. It's stopped before the flag is erased, as that takes down the processes named in it
  # that don't trap exits, before they could run on as the default instance's. The other ones run on
  # so, which is why the store has to outlive every process an instance was put in.
  @impl GenServer
  def terminate(_reason, registry) do
    if Process.alive?(registry), do: Supervisor.stop(registry)
  after
    :persistent_term.erase(@running_key)
  end

  # A store that was killed ran no terminate/2, so its registry may still be going down.
  defp start_registry do
    case Registry.start_link(keys: :unique, name: @registry) do
      {:ok, registry} ->
        registry

      {:error, {:already_started, registry}} ->
        ref = Process.monitor(registry)

        receive do
          {:DOWN, ^ref, :process, ^registry, _reason} -> start_registry()
        end
    end
  end
end
