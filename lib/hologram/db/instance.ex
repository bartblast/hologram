defmodule Hologram.DB.Instance do
  @moduledoc false

  # The names one database unit runs under: its pool, its sync processes and its job processes. A
  # node runs one unit, the default one, under fixed names. A test run can start more of them, each
  # on a database of its own, so that tests using different databases run at the same time.
  #
  # A test run can also start an instance that is a sandbox: no unit, only a connection its owner
  # process checked out of a pool, in a transaction that never commits. Its pool is that pool, it has
  # no run lock, and its other names resolve to nobody.
  #
  # What the code reads and writes goes through the calling process's current instance. Anywhere
  # but in a test run that has started Hologram.DB.Instance.Store, that's the default one.
  #
  # There a process's instance is the first of these it has:
  #
  # 1. the one put in it
  # 2. the one that has claimed it, then the one leased to it
  # 3. the one that the first process it was started for or by has by 1 or 2. The processes are the
  #    pids in $callers, then the parent, then the pids in $ancestors, and each one's own before the
  #    next one
  # 4. the one whose relay is its group leader (see Hologram.DB.Instance.Relay)
  #
  # A process with none of them belongs to no test. It uses the instance shared by a running test
  # that isn't async, else the default one, unless current!/0 refuses it that. Those of the default
  # unit's processes that read data have the default one put in them, so they are never refused. One that
  # answers a request bound to none, or was started by one that does, uses no shared instance, and is
  # refused with a text of its own.
  #
  # An instance leased to the process, or to a test and found by 3 or 4, is put in the process, as how
  # it was started can't change. One that has claimed it, or its starter, is looked up each
  # time, since that ends with the test, and so is one whose lease has ended. A sync session keeps the
  # one of the process that started it, whichever way that one had it.
  #
  # A web request keeps the one it's bound to as it comes, or none (see Hologram.DB.Instance.Request),
  # and what it's bound to is known of its process for good. So a task left under a supervisor of the
  # app, which prints through no relay, is still judged by the request that started it, however long
  # that one's process is gone.
  #
  # An instance made by new/1 names its processes by an id never used again, so a process left from
  # an earlier test finds nobody rather than a later test's unit. The id is in its session registry's
  # name too, which has to be an atom.

  alias Hologram.DB.Instance.Store
  alias Hologram.MisuseError
  alias Hologram.Sync

  @current_key {__MODULE__, :current}

  @id_bytes 16

  @unbound_msg "this request belongs to no test, so it has no database to use. In an async test only the Chrome browsers that `use Wallaby.Feature` starts use the test's database, with `use Hologram.Test.E2ECase` before it. A test that uses any other browser or client needs async: false. A test that calls the app's endpoint itself, like a controller test, needs Hologram.Test.DatabaseCase."

  @unowned_msg "this process belongs to no test, so it has no database to use. A test that uses the data layer needs Hologram.Test.DatabaseCase, or Hologram.Test.E2ECase when it drives the app from its UI, and a setup_all or on_exit block has no database in either. A process that was running before the test, like one the app started, can use the test's database after Hologram.Test.claim_process/1, and in a test with async: false it uses it without that."

  @enforce_keys [
    :dispatcher,
    :gate,
    :job_notifications,
    :job_supervisor,
    :mode,
    :pool,
    :read_edge,
    :run_lock,
    :runs,
    :sessions,
    :sync_notifications,
    :sync_pool,
    :sync_supervisor,
    :worker
  ]

  defstruct [:database, :id, :owner | @enforce_keys]

  @type name :: atom | {:via, module, term}

  @type t :: %__MODULE__{
          database: String.t() | nil,
          dispatcher: name,
          gate: name,
          id: String.t() | nil,
          job_notifications: name,
          job_supervisor: name,
          mode: :default | :own | :sandbox,
          owner: pid | nil,
          pool: name,
          read_edge: name,
          run_lock: name | nil,
          runs: name,
          sessions: atom,
          sync_notifications: name,
          sync_pool: name,
          sync_supervisor: name,
          worker: name
        }

  @doc """
  Returns the calling process's instance. For a process that belongs to no test that's the instance
  shared by a running test that isn't async, or the default one. It's always the default one while no
  `Hologram.DB.Instance.Store` runs.

  For work that uses no data. Raises Hologram.MisuseError when the process's test has ended.
  """
  @spec current() :: t
  def current do
    if Store.running?() do
      case usable() do
        %__MODULE__{} = instance -> instance
        _none -> default()
      end
    else
      default()
    end
  end

  @doc """
  Like `current/0`, for work that reads or writes data: it also raises Hologram.MisuseError for a
  process that belongs to no test while such processes are refused (see
  `Hologram.DB.Instance.Store.refuse_unowned/0`) and no test shares its instance. The message is another
  one for a process that answers a request bound to none, or was started by one that does, which uses no
  shared instance.
  """
  @spec current!() :: t
  def current! do
    if Store.running?() do
      case usable() do
        %__MODULE__{} = instance -> instance
        :none -> default_unless_refused!(@unbound_msg)
        nil -> default_unless_refused!(@unowned_msg)
      end
    else
      default()
    end
  end

  @doc """
  Returns the connection options that point a connection at the given instance's database, to
  override the configured ones with. None for the default instance, whose database is the configured
  one.
  """
  @spec database_opts(t) :: keyword
  def database_opts(%__MODULE__{database: nil}), do: []

  def database_opts(%__MODULE__{database: database}), do: [database: database]

  @doc """
  Returns the default instance, the one a node runs. It has no id and no database, as its database
  is the configured one.
  """
  @spec default() :: t
  def default do
    %__MODULE__{
      dispatcher: Sync.Dispatcher,
      gate: Sync.Gate,
      job_notifications: Hologram.Job.Notifications,
      job_supervisor: Hologram.Job.Supervisor,
      mode: :default,
      pool: Hologram.DB.Pool,
      read_edge: Sync.ReadEdge,
      run_lock: Hologram.Job.RunLock,
      runs: Hologram.Job.Runs,
      sessions: Sync.SessionRegistry,
      sync_notifications: Sync.Notifications,
      sync_pool: Sync.Pool,
      sync_supervisor: Sync.Supervisor,
      worker: Hologram.Job.Worker
    }
  end

  @doc """
  Takes the instance put in the calling process out of it.
  """
  @spec delete_current() :: :ok
  def delete_current do
    Process.delete(@current_key)

    :ok
  end

  @doc """
  Returns what the given process of this node, by default the calling one, has an instance by, also one
  whose lease has ended: `{:lease, instance}` for one that's its own for good, or `{:passing, instance}`
  for one that has claimed it or for the default one put in a process. For a process that belongs to no test
  that's nil, or `:none` when it answers a request bound to none, or was started by one that does. Nothing
  is put in the process.

  Works only while a `Hologram.DB.Instance.Store` runs.
  """
  @spec lookup(pid) :: {:lease | :passing, t} | :none | nil
  def lookup(pid \\ self()), do: walk([pid], pid, []) || relayed(pid)

  @doc """
  Returns a new instance on the given database, with a random id. It makes an atom, so it's for test
  runs only. Its names resolve while a `Hologram.DB.Instance.Store` runs.
  """
  @spec new(String.t()) :: t
  # The id is random and new instances are made in test runs only, so the atoms stay few.
  # sobelow_skip ["DOS.ModuleConcat"]
  def new(database) do
    id =
      @id_bytes
      |> :crypto.strong_rand_bytes()
      |> Base.encode16(case: :lower)

    %__MODULE__{
      database: database,
      dispatcher: via(id, :dispatcher),
      gate: via(id, :gate),
      id: id,
      job_notifications: via(id, :job_notifications),
      job_supervisor: via(id, :job_supervisor),
      mode: :own,
      pool: via(id, :pool),
      read_edge: via(id, :read_edge),
      run_lock: via(id, :run_lock),
      runs: via(id, :runs),
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      sessions: Module.concat(Sync.SessionRegistry, id),
      sync_notifications: via(id, :sync_notifications),
      sync_pool: via(id, :sync_pool),
      sync_supervisor: via(id, :sync_supervisor),
      worker: via(id, :worker)
    }
  end

  @doc """
  Returns a new sandbox instance on the given database: its pool is the given ownership pool, and its
  processes share the connection the given owner checked out of it, in a transaction it opened.

  It has no run lock, as no other session sees its jobs (see `Hologram.Job.RunLock.acquire/2`). The
  other names are as in `new/1`, with nobody under them.
  """
  @spec new_sandbox(String.t(), name, pid) :: t
  def new_sandbox(database, pool, owner) do
    %{new(database) | mode: :sandbox, owner: owner, pool: pool, run_lock: nil}
  end

  @doc """
  Returns the instance the calling process uses, also one whose lease has ended, or nil when it uses
  none. Nothing is put in the process.

  Works only while a `Hologram.DB.Instance.Store` runs.
  """
  @spec peek() :: t | nil
  def peek do
    case lookup() do
      {_by, instance} -> instance
      :none -> nil
      nil -> Store.shared()
    end
  end

  @doc """
  Makes the given instance the calling process's current one.
  """
  @spec put_current(t) :: :ok
  def put_current(%__MODULE__{} = instance) do
    Process.put(@current_key, instance)

    :ok
  end

  @doc """
  Returns whether `current!/0` refuses the calling process because it belongs to no test. A process
  whose test has ended belongs to that one.
  """
  @spec refused?() :: boolean
  def refused?, do: Store.running?() and Store.refusing?() and is_nil(peek())

  @doc """
  Returns whether the calling process's instance is a sandbox, also one whose lease has ended.
  """
  @spec sandbox?() :: boolean
  def sandbox?, do: Store.running?() and match?(%__MODULE__{mode: :sandbox}, peek())

  defp default_unless_refused!(message) do
    if Store.refusing?(), do: raise(MisuseError, message: message)

    default()
  end

  # Returns the process's instance, :none when it belongs to no test and uses no shared instance either,
  # or nil when it belongs to no test.
  defp find, do: Process.get(@current_key) || search()

  # One whose lease has ended isn't put in the process, so that a later test can still claim the
  # process.
  defp keep(instance) do
    if not Store.ended?(instance.id), do: put_current(instance)

    instance
  end

  # An app can set these to anything, so what isn't a process here is left out. So is a name, which
  # proc_lib records a registered starter by: a later test's process may go by it by now. The direct
  # starter is the process's parent as well, so only one further up, past a starter that has ended, is
  # lost.
  defp local_pids([pid | entries]) when is_pid(pid) and node(pid) == node() do
    [pid | local_pids(entries)]
  end

  defp local_pids([_other | entries]), do: local_pids(entries)

  defp local_pids(_no_entries), do: []

  # What the process looked up is by its own relay, when the given one is another process that answers
  # requests. That one may be bound to another request by now, when a test calls the app's endpoint
  # itself. A web server's process isn't, as it answers one.
  defp outlived(pid, looked_up) do
    if pid != looked_up and Store.bound(pid), do: relayed(looked_up)
  end

  defp refuse_ended!(%__MODULE__{id: nil}), do: :ok

  defp refuse_ended!(%__MODULE__{id: id}) do
    if Store.ended?(id) do
      raise MisuseError,
        message:
          "the test this process was started for or worked for has ended, and its database with it. Wait for the process in the test, or start it with start_supervised!/1, so that it ends with the test."
    end

    :ok
  end

  # What the given process is by the relay it prints through.
  defp relayed(pid) do
    with {:group_leader, group_leader} <- Process.info(pid, :group_leader),
         %__MODULE__{} = instance <- Store.relayed(group_leader) do
      {:lease, instance}
    else
      _none -> nil
    end
  end

  defp search do
    case lookup() do
      {:lease, instance} -> keep(instance)
      {:passing, instance} -> instance
      none -> none
    end
  end

  # Returns the instance the process uses. When it uses none, that's :none for a process find/0 returns it
  # for, or else nil.
  defp usable do
    case find() do
      :none ->
        :none

      nil ->
        Store.shared()

      instance ->
        refuse_ended!(instance)

        instance
    end
  end

  # Goes through the given processes and those they were started for or by, each one's own before the
  # next one, each one visited once. One that has ended is judged by what the table says of it.
  defp walk([], _looked_up, _seen), do: nil

  defp walk([pid | pids], looked_up, seen) do
    if pid in seen do
      walk(pids, looked_up, seen)
    else
      info =
        Process.info(pid, [
          :parent,
          {:dictionary, @current_key},
          {:dictionary, :"$ancestors"},
          {:dictionary, :"$callers"}
        ])

      case outlived(pid, looked_up) || walked(pid, info) do
        {:starters, starters} -> walk(starters ++ pids, looked_up, [pid | seen])
        found -> found
      end
    end
  end

  # The default instance put in a process isn't a lease, so it isn't kept in the one that found it.
  defp walked(_pid, [_parent, {_current, %__MODULE__{id: nil} = instance} | _items]) do
    {:passing, instance}
  end

  defp walked(_pid, [_parent, {_current, %__MODULE__{} = instance} | _items]) do
    {:lease, instance}
  end

  defp walked(pid, info) do
    bound = Store.bound(pid)
    claimed = Store.claimed(pid)
    owned = Store.owned(pid)

    cond do
      match?({_group_leader, %__MODULE__{}}, bound) -> {:lease, elem(bound, 1)}
      claimed -> {:passing, claimed}
      owned -> {:lease, owned}
      bound -> :none
      true -> {:starters, starters(info)}
    end
  end

  defp starters(nil), do: []

  defp starters([{:parent, parent}, _current, {_ancestors, ancestors}, {_callers, callers}]) do
    local_pids(callers) ++ local_pids([parent]) ++ local_pids(ancestors)
  end

  defp via(id, role), do: {:via, Registry, {Store.registry(), {id, role}}}
end
