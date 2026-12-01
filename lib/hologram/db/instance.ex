defmodule Hologram.DB.Instance do
  @moduledoc false

  # The names one database unit runs under: its pool, its sync processes and its job processes. A
  # node runs one unit, the default one, under fixed names. A test run can start more of them, each
  # on a database of its own, so that tests using different databases run at the same time.
  #
  # What the code reads and writes goes through the calling process's current instance. Anywhere
  # but in a test run that has started Hologram.DB.Instance.Store, that's the default one.
  #
  # An instance made by new/1 names its processes by an id never used again, so a process left from
  # an earlier test finds nobody rather than a later test's unit. The id is in its session registry's
  # name too, which has to be an atom.

  alias Hologram.DB.Instance.Store
  alias Hologram.Sync

  @current_key {__MODULE__, :current}

  @id_bytes 16

  @enforce_keys [
    :dispatcher,
    :gate,
    :job_notifications,
    :job_supervisor,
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

  defstruct [:database, :id | @enforce_keys]

  @type name :: atom | {:via, module, term}

  @type t :: %__MODULE__{
          database: String.t() | nil,
          dispatcher: name,
          gate: name,
          id: String.t() | nil,
          job_notifications: name,
          job_supervisor: name,
          pool: name,
          read_edge: name,
          run_lock: name,
          runs: name,
          sessions: atom,
          sync_notifications: name,
          sync_pool: name,
          sync_supervisor: name,
          worker: name
        }

  @doc """
  Returns the instance the calling process reads and writes through: the one put by
  `put_current/1`, else the default one. It's always the default one while no
  `Hologram.DB.Instance.Store` runs.
  """
  @spec current() :: t
  def current do
    if Store.running?() do
      Process.get(@current_key) || default()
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
  Returns a new instance on the given database, with a random id. It makes an atom, so it's for test
  runs only. Its names resolve while a `Hologram.DB.Instance.Store` runs.
  """
  @spec new(String.t()) :: t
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
  Makes the given instance the calling process's current one.
  """
  @spec put_current(t) :: :ok
  def put_current(%__MODULE__{} = instance) do
    Process.put(@current_key, instance)

    :ok
  end

  defp via(id, role), do: {:via, Registry, {Store.registry(), {id, role}}}
end
