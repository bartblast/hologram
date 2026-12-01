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
  alias Hologram.DB.Protocol
  alias Hologram.Job
  alias Hologram.Sync

  # Small, because a test run starts many units and the server's connections bound how many. Sync
  # reads share the pool (see Hologram.Sync.Pool).
  @pool_size 4

  @doc """
  Starts the unit of the instance given as `:instance`, which is required.
  """
  @spec start_link(keyword) :: Supervisor.on_start()
  def start_link(opts) do
    Supervisor.start_link(__MODULE__, Keyword.fetch!(opts, :instance))
  end

  @impl Supervisor
  def init(instance) do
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
      after_connect: {DB, :apply_session_settings, []},
      name: instance.pool,
      pool_size: @pool_size
    )
    |> Config.connection_opts()
    |> Protocol.child_spec()
  end
end
