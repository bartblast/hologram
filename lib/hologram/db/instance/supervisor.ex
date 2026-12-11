defmodule Hologram.DB.Instance.Supervisor do
  @moduledoc false

  # A whole unit on a database of its own, under the names of an instance made by
  # Hologram.DB.Instance.new/1: the pool its processes read and write through, its sync and its jobs.
  # The default instance's unit is Hologram.DB.Supervisor. What that one has beside these, the mapping
  # and the query cache, describes the model rather than the database, so every instance reads the
  # default one's.
  #
  # The schema is not touched here: the database has to have it already, with its indexes, so no
  # index builder runs either.
  #
  # rest_for_one, as in Hologram.DB.Supervisor: sync reads through the pool, and the jobs run what was
  # committed through it.

  use Supervisor

  alias Hologram.DB
  alias Hologram.DB.Config
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.Protocol
  alias Hologram.Job
  alias Hologram.Sync
  alias Hologram.Sync.FinalSeq

  # Small, because a test run starts many units and the server's connections bound how many. Sync
  # reads share the pool (see Hologram.Sync.Pool).
  @pool_size 4

  @doc """
  Returns how many connections the pool of a unit has.
  """
  @spec pool_size() :: pos_integer
  def pool_size, do: @pool_size

  @doc """
  Starts the unit of the instance given as `:instance`, which is required.
  """
  @spec start_link(keyword) :: Supervisor.on_start()
  def start_link(opts) do
    Supervisor.start_link(__MODULE__, Keyword.fetch!(opts, :instance))
  end

  @impl Supervisor
  def init(instance) do
    put_relay(instance)

    # Before the pool opens a connection, and kept when the unit starts again. It's kept in the
    # store, as the limit the unit's dispatcher publishes is.
    FinalSeq.put_doubt_counter(instance)

    children = [
      pool_child(instance),
      {Sync.Supervisor, instance: instance},
      {Job.Supervisor, instance: instance}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  defp pool_child(instance) do
    instance
    |> Instance.database_opts()
    |> Keyword.merge(
      after_connect: {DB, :apply_session_settings, [instance]},
      name: instance.pool,
      pool_size: @pool_size
    )
    |> Config.connection_opts()
    |> Protocol.child_spec()
  end

  # As this process's group leader, which the processes of its sync and its jobs take from it, the
  # runs and what those spawn included. With none started, what a run spawns is known only while the
  # run goes on.
  defp put_relay(instance) do
    relay = if Store.running?(), do: Store.relay(instance.id)

    if relay, do: Process.group_leader(self(), relay)
  end
end
