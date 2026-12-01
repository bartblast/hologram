defmodule Hologram.Sync.Gate do
  @moduledoc false

  # How many returning clients a node catches up at once. A deploy or a node restart closes every
  # stream together, and nearly every browser comes back within seconds - each one reading the ids
  # its user may read and what it missed. Let in all at once, they would take the database from the
  # app's own requests, which matter more than how soon sync catches up: the app keeps working from
  # what each browser holds meanwhile. So the catch-ups take turns, in the order they asked, a few at
  # a time.
  #
  # A session asks to be let in and is told `{:gate, :open}` when its turn comes; it leaves once its
  # client is caught up. One that ends before either - its client went, or it was cut - gives its
  # turn up by ending: the gate watches every session it knows of.

  use GenServer

  alias Hologram.DB.Instance

  @catchups_at_once 4

  @doc """
  Starts the gate, letting in as many catch-ups at once as `catchups_at_once/0` answers.

  `:limit` lets in another number at once. Only tests give it, to fill the gate with a few
  catch-ups.
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts \\ []) do
    limit = Keyword.get(opts, :limit, catchups_at_once())

    GenServer.start_link(__MODULE__, limit, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Asks the given gate to let the calling process in, and watches the gate: the caller is sent
  `{:gate, :open}` once its turn comes, and a `:DOWN` with the returned reference if the gate goes
  first. A gate that isn't running has gone already. The gate defaults to the one of the calling
  process's instance. A process asks once, and leaves with `leave/1`.
  """
  @spec ask(GenServer.server()) :: reference
  def ask(gate \\ Instance.current!().gate) do
    ref = watch(gate)

    GenServer.cast(gate, {:ask, self()})

    ref
  end

  @doc """
  Returns how many catch-ups a node runs at once: 4.

  A fixed number rather than one worked out from the node, so the database connections they take
  can be counted per node.
  """
  @spec catchups_at_once() :: pos_integer
  def catchups_at_once, do: @catchups_at_once

  @doc """
  Tells the given gate the calling process is done, which lets the next one in. The gate defaults to
  the one of the calling process's instance.
  """
  @spec leave(GenServer.server()) :: :ok
  def leave(gate \\ Instance.current!().gate) do
    GenServer.cast(gate, {:leave, self()})
  end

  # The ones waiting are kept twice: in the order they asked, and by the reference watching each.
  # One that ends while it waits is taken out of the second alone, and passed over when its turn
  # comes - taking it out of the queue would cost a pass over everyone waiting, and a deploy can
  # leave tens of thousands waiting while tabs close among them.
  @impl GenServer
  def init(limit) do
    {:ok, %{holders: %{}, limit: limit, queue: :queue.new(), waiting: MapSet.new()}}
  end

  @impl GenServer
  def handle_cast({:ask, pid}, state) do
    ref = Process.monitor(pid)

    queued = %{
      state
      | queue: :queue.in({pid, ref}, state.queue),
        waiting: MapSet.put(state.waiting, ref)
    }

    {:noreply, admit(queued)}
  end

  def handle_cast({:leave, pid}, state) do
    case Map.pop(state.holders, pid) do
      {nil, _holders} ->
        {:noreply, state}

      {ref, holders} ->
        Process.demonitor(ref, [:flush])

        {:noreply, admit(%{state | holders: holders})}
    end
  end

  @impl GenServer
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    case Map.pop(state.holders, pid) do
      {^ref, holders} ->
        {:noreply, admit(%{state | holders: holders})}

      _not_held ->
        {:noreply, %{state | waiting: MapSet.delete(state.waiting, ref)}}
    end
  end

  # Lets the longest waiting in while there is room, passing over the ones that ended meanwhile.
  defp admit(state) do
    with true <- map_size(state.holders) < state.limit,
         {{:value, {pid, ref}}, queue} <- :queue.out(state.queue) do
      if MapSet.member?(state.waiting, ref) do
        send(pid, {:gate, :open})

        admit(%{
          state
          | holders: Map.put(state.holders, pid, ref),
            queue: queue,
            waiting: MapSet.delete(state.waiting, ref)
        })
      else
        admit(%{state | queue: queue})
      end
    else
      _full_or_empty -> state
    end
  end

  # A process can't be monitored under a :via name, so it's resolved first. With nobody under the
  # name, the caller is sent what monitoring a process already gone would send.
  defp watch(gate) do
    case GenServer.whereis(gate) do
      nil ->
        ref = make_ref()
        send(self(), {:DOWN, ref, :process, gate, :noproc})

        ref

      server ->
        Process.monitor(server)
    end
  end
end
