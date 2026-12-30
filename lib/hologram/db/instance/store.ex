defmodule Hologram.DB.Instance.Store do
  @moduledoc false

  # What a test run's instances (see Hologram.DB.Instance) share: the registry their processes are
  # named in, and a table of what is known of each one. While it runs, a flag kept as a persistent
  # term has every process look for an instance of its own. Nothing else starts it, so anywhere but
  # in a test run the look costs one read of a term that isn't there.
  #
  # An instance is leased to one test. Once the lease has ended, the table still says which processes
  # were the test's, so one left running is told its test has ended. What other processes were given
  # of the instance, by sharing it or by a claim, ends with the lease.

  use GenServer

  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Relay

  @refusing_key {__MODULE__, :refusing?}

  @registry Hologram.DB.InstanceRegistry

  @running_key {__MODULE__, :running?}

  @table __MODULE__

  @doc """
  Returns the group leader the given process had before it was bound (see `put_bound/3`) and the instance
  it's bound to, also once its lease or the process has ended, or nil when it wasn't bound. The instance
  is nil when it's bound to none.
  """
  @spec bound(pid) :: {pid, Instance.t() | nil} | nil
  def bound(pid) do
    case :ets.lookup(@table, {:bound, pid}) do
      [{_key, group_leader, nil}] -> {group_leader, nil}
      [{_key, group_leader, instance_id}] -> {group_leader, leased(instance_id)}
      [] -> nil
    end
  end

  @doc """
  Claims the given process for the given instance until its lease ends. Returns :ok, also when the
  instance has claimed it already, `{:error, :taken}` when another instance whose lease hasn't ended
  has claimed it, or `{:error, :ended}` when the given instance's lease has ended.

  An instance put in the process goes before it (see `Hologram.DB.Instance`).
  """
  @spec claim(pid, Instance.t()) :: :ok | {:error, :ended | :taken}
  def claim(pid, %Instance{id: id} = instance) do
    entry = {{:claimed, pid}, id, instance}

    if :ets.insert_new(@table, entry) do
      # Looked at after the insert: a lease ending meanwhile either removes the entry or shows here.
      if ended?(id) do
        :ets.delete_object(@table, entry)

        {:error, :ended}
      else
        :ok
      end
    else
      claim_taken(pid, instance)
    end
  end

  @doc """
  Returns the instance that has claimed the given process, or nil when none has or `end_lease/1` or
  `unclaim/2` has freed it.
  """
  @spec claimed(pid) :: Instance.t() | nil
  def claimed(pid) do
    case :ets.lookup(@table, {:claimed, pid}) do
      [{_key, _id, instance}] -> instance
      [] -> nil
    end
  end

  @doc """
  Removes what `put_bound/3` recorded of the given process.
  """
  @spec delete_bound(pid) :: :ok
  def delete_bound(pid) do
    :ets.delete(@table, {:bound, pid})

    :ok
  end

  @doc """
  Returns the doubt counter of the instance with the given id (see `Hologram.Sync.FinalSeq`), or nil
  when `put_new_doubts/2` put none.
  """
  @spec doubts(String.t()) :: :atomics.atomics_ref() | nil
  def doubts(instance_id) do
    case :ets.lookup(@table, {:doubts, instance_id}) do
      [{_key, ref}] -> ref
      [] -> nil
    end
  end

  @doc """
  Ends the lease of the given instance: it's shared with no process and claims no process any
  more, and every process of its test is told the test has ended.
  """
  @spec end_lease(Instance.t()) :: :ok
  def end_lease(%Instance{id: id} = instance) do
    unshare(instance)
    :ets.insert(@table, {{:ended, id}})
    :ets.match_delete(@table, {{:claimed, :_}, id, :_})

    :ok
  end

  @doc """
  Returns whether the lease of the instance with the given id has ended.
  """
  @spec ended?(String.t()) :: boolean
  def ended?(instance_id), do: :ets.member(@table, {:ended, instance_id})

  @doc """
  Returns whether the lease of the instance with the given id is ending (see `put_ending/1`) or has
  ended.
  """
  @spec ending?(String.t()) :: boolean
  def ending?(instance_id) do
    :ets.member(@table, {:ending, instance_id}) or ended?(instance_id)
  end

  @doc """
  Returns what `put_final_seq/2` put last for the instance with the given id, or nil when it put
  nothing.
  """
  @spec final_seq(String.t()) ::
          {:atomics.atomics_ref(), String.t() | nil, String.t() | nil} | nil
  def final_seq(instance_id) do
    case :ets.lookup(@table, {:final_seq, instance_id}) do
      [{_key, published}] -> published
      [] -> nil
    end
  end

  @doc """
  Returns the instance with the given id when it was leased to a process, also once its lease has
  ended, or nil when none was.
  """
  @spec leased(String.t()) :: Instance.t() | nil
  def leased(instance_id) do
    case :ets.lookup(@table, {:leased, instance_id}) do
      [{_key, instance}] -> instance
      [] -> nil
    end
  end

  @doc """
  Returns the instance leased to the given process, also once its lease or the process has ended, or
  nil when none was.
  """
  @spec owned(pid) :: Instance.t() | nil
  def owned(pid) do
    case :ets.lookup(@table, {:owner, pid}) do
      [{_key, instance}] -> instance
      [] -> nil
    end
  end

  @doc """
  Records that the given process answers a request bound to the given instance, or to none when that's
  nil (see `Hologram.DB.Instance.Request`), and the group leader it had before. The instance has to be a
  leased one.

  It's kept here as a web server may clear the process's dictionary between two requests, and so that
  what the request left is judged by it once the process has ended.
  """
  @spec put_bound(pid, pid, Instance.t() | nil) :: :ok
  def put_bound(pid, group_leader, instance) do
    :ets.insert(@table, {{:bound, pid}, group_leader, instance && instance.id})

    :ok
  end

  @doc """
  Records that the lease of the given instance is ending, so a stream that is still opening on it ends
  (see `Hologram.Realtime.SSE.stream/2`). Everything else uses the instance until `end_lease/1`.
  """
  @spec put_ending(Instance.t()) :: :ok
  def put_ending(%Instance{id: id}) do
    :ets.insert(@table, {{:ending, id}})

    :ok
  end

  @doc """
  Keeps the cell, the digest of the sync tokens and the server run the instance with the given id
  publishes its final limit with (see `Hologram.Sync.FinalSeq`).
  """
  @spec put_final_seq(
          String.t(),
          {:atomics.atomics_ref(), String.t() | nil, String.t() | nil}
        ) :: :ok
  def put_final_seq(instance_id, published) do
    :ets.insert(@table, {{:final_seq, instance_id}, published})

    :ok
  end

  @doc """
  Keeps the given doubt counter for the instance with the given id (see `Hologram.Sync.FinalSeq`)
  unless one is kept for it already.
  """
  @spec put_new_doubts(String.t(), :atomics.atomics_ref()) :: :ok
  def put_new_doubts(instance_id, ref) do
    :ets.insert_new(@table, {{:doubts, instance_id}, ref})

    :ok
  end

  @doc """
  Records that the given instance is leased to the given process.
  """
  @spec put_owner(pid, Instance.t()) :: :ok
  def put_owner(pid, %Instance{} = instance) do
    :ets.insert(@table, [{{:leased, instance.id}, instance}, {{:owner, pid}, instance}])

    :ok
  end

  @doc """
  Shares the given instance with every process that has none, until `unshare/1` or the end of its
  lease.
  """
  @spec put_shared(Instance.t()) :: :ok
  def put_shared(%Instance{id: id} = instance) do
    :ets.insert(@table, {:shared, id, instance})

    :ok
  end

  @doc """
  Has a process that has no instance refused the data layer (see `Hologram.DB.Instance.current!/0`)
  until the store stops.
  """
  @spec refuse_unowned() :: :ok
  def refuse_unowned, do: :persistent_term.put(@refusing_key, true)

  @doc """
  Returns whether a process that has no instance is refused the data layer.
  """
  @spec refusing?() :: boolean
  def refusing?, do: :persistent_term.get(@refusing_key, false)

  @doc """
  Returns the name of the registry the processes of instances are named in (see
  `Hologram.DB.Instance.new/1`).
  """
  @spec registry() :: atom
  def registry, do: @registry

  @doc """
  Returns the relay of the instance with the given id (see `Hologram.DB.Instance.Relay`), or nil when
  none was started.
  """
  @spec relay(String.t()) :: pid | nil
  def relay(instance_id) do
    case :ets.lookup(@table, {:relay, instance_id}) do
      [{_key, relay}] -> relay
      [] -> nil
    end
  end

  @doc """
  Returns the instance whose relay the given process is, also once its lease has ended, or nil when
  it's none's.
  """
  @spec relayed(pid) :: Instance.t() | nil
  def relayed(pid) do
    case :ets.lookup(@table, {:relayed, pid}) do
      [{_key, instance}] -> instance
      [] -> nil
    end
  end

  @doc """
  Returns whether the store runs, which is what has a process look for an instance of its own.
  """
  @spec running?() :: boolean
  def running?, do: :persistent_term.get(@running_key, false)

  @doc """
  Returns the instance shared with every process that has none, or nil when none is.
  """
  @spec shared() :: Instance.t() | nil
  def shared do
    case :ets.lookup(@table, :shared) do
      [{_key, _id, instance}] -> instance
      [] -> nil
    end
  end

  @doc """
  Starts the store.
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(_opts \\ []) do
    GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  end

  @doc """
  Starts the relay of the given instance (see `Hologram.DB.Instance.Relay`) and returns it. It passes
  on to the given group leader, by default the calling process's, and runs until the store ends, so
  that what a process left from the test prints still comes out. An instance has one.
  """
  @spec start_relay(Instance.t(), pid) :: pid
  def start_relay(%Instance{} = instance, group_leader \\ Process.group_leader()) do
    GenServer.call(__MODULE__, {:start_relay, instance, group_leader})
  end

  @doc """
  Ends the given instance's claim of the given process. Another instance's claim stays.
  """
  @spec unclaim(pid, Instance.t()) :: :ok
  def unclaim(pid, %Instance{id: id}) do
    :ets.match_delete(@table, {{:claimed, pid}, id, :_})

    :ok
  end

  @doc """
  Ends the sharing of the given instance. A shared instance other than it stays shared.
  """
  @spec unshare(Instance.t()) :: :ok
  def unshare(%Instance{id: id}) do
    :ets.match_delete(@table, {:shared, id, :_})

    :ok
  end

  # Trapping exits is what has terminate/2 run when the store is stopped by its supervisor.
  @impl GenServer
  def init(nil) do
    Process.flag(:trap_exit, true)

    registry = start_registry()

    # A store that was killed erased nothing.
    :persistent_term.erase(@refusing_key)

    :ets.new(@table, [:named_table, :public, read_concurrency: true])
    :persistent_term.put(@running_key, true)

    {:ok, registry}
  end

  @impl GenServer
  def handle_call({:start_relay, instance, group_leader}, _from, registry) do
    relay = Relay.start(group_leader, self())

    :ets.insert(@table, [{{:relay, instance.id}, relay}, {{:relayed, relay}, instance}])

    {:reply, relay, registry}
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
    :persistent_term.erase(@refusing_key)
  end

  # The entry there may be gone by now, or be one a lease that has just ended is about to remove.
  defp claim_taken(pid, %Instance{id: id} = instance) do
    case :ets.lookup(@table, {:claimed, pid}) do
      [{_key, ^id, _instance}] ->
        :ok

      [{_key, other_id, _other} = entry] ->
        if ended?(other_id) do
          :ets.delete_object(@table, entry)

          claim(pid, instance)
        else
          {:error, :taken}
        end

      [] ->
        claim(pid, instance)
    end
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
