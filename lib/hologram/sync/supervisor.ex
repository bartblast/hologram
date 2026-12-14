defmodule Hologram.Sync.Supervisor do
  @moduledoc false

  # Everything a node needs to keep its clients up to date: where the sync sessions on the node are
  # listed, the connection that hears about writes, and the dispatcher that reads them. The
  # sessions themselves are not here - each belongs to a connection and is started by it.
  #
  # Started inside the database unit rather than beside it, so that a database restart takes sync
  # with it: what the sessions read goes through that connection, and the synced types they read
  # come from the cache that repopulates behind it.
  #
  # A database that is away takes down nothing here. The listener waits for it rather than failing
  # (see Hologram.DB.Listener), and ends once when a session it had is lost, a LISTEN goes
  # unanswered for 4 seconds or its first statement for 150, taking the dispatcher with it. The
  # dispatcher keeps its final limit through a round that can't work out a new one, which a pool
  # checkout gives up on after about 4 seconds with DBConnection's default queue settings, and
  # crashes only on a read it can't make, which it makes only after a round that read the
  # database. So it stays within 3 restarts in 5 seconds, and only it restarts.

  use Supervisor

  alias Hologram.DB.Instance
  alias Hologram.DB.Listener
  alias Hologram.Sync.Dispatcher
  alias Hologram.Sync.FinalSeq
  alias Hologram.Sync.Gate
  alias Hologram.Sync.Live
  alias Hologram.Sync.Pool
  alias Hologram.Sync.ReadEdge
  alias Hologram.Sync.Sessions

  @doc """
  Returns the name of the connection the default instance hears appends on.
  """
  @spec notifications() :: atom
  def notifications, do: Instance.default().sync_notifications

  @doc """
  Starts the sync supervision unit of the instance given as `:instance`, the default one unless
  given (see `Hologram.DB.Instance`).
  """
  @spec start_link(keyword) :: Supervisor.on_start()
  def start_link(opts \\ []) do
    Supervisor.start_link(__MODULE__, opts, name: instance(opts).sync_supervisor)
  end

  @impl Supervisor
  def init(opts) do
    instance = instance(opts)

    # Only the default instance has a pool of sync's own (see `Hologram.Sync.Pool`).
    children =
      Enum.reject(
        [
          {ReadEdge, name: instance.read_edge},
          Pool.child_spec(instance: instance),
          {Gate, name: instance.gate},
          {Sessions, name: instance.sessions},
          {Listener, [name: instance.sync_notifications] ++ Instance.database_opts(instance)},
          dispatcher_child(instance)
        ],
        &is_nil/1
      )

    # The order above is a dependency order, and rest_for_one is what makes it one: each child is
    # restarted with everything after it, so nothing goes on running against something that has
    # been replaced underneath it. The unit holding this one restarts the same way, for the same
    # reason.
    #
    # What it prevents is quiet rather than loud. A notifications connection replaced on its own
    # leaves the dispatcher listening to a process that is gone, which nothing reports: it falls
    # back to its poll and is merely slower forever.
    #
    # The session list comes after the read edge for the same reason, from the other side: a read
    # edge replaced starts the dispatcher at the final limit as it stands, past the batches it had
    # not read yet, and a session left running would claim a place past them. Replacing the list
    # stops every session that registered in it (see `Hologram.Sync.Sessions`), so its client comes
    # back through the doors and is caught up.
    #
    # The pool comes before the sessions reading through it, which go with it when it is replaced.
    #
    # The gate comes before the session list: a gate replaced forgets whose turn it was, and the
    # sessions waiting at it stop when it goes (see `Hologram.Sync.Gate`), while the ones caught up
    # are replaced with the list after it.
    Supervisor.init(children, strategy: :rest_for_one)
  end

  # A server that lost commits the dispatcher read stops every session: each was dated past them,
  # and its client, back through the doors, is told to let go of what it holds when its place is
  # gone (see `Hologram.Sync.Catchup.check/4`). Run by the dispatcher, whose instance's sessions
  # these are.
  defp cut_sessions_on_loss, do: Sessions.cut_all({:shutdown, :commits_lost})

  # The dispatcher comes after what it hands work to: it starts reading straight away, and what it
  # reads goes to the sessions listed before it. It comes after the read edge for the same reason -
  # a restart resumes from what that kept, which it can only read from a read edge that is already
  # up.
  #
  # Being last is what makes keeping the edge worth it: nothing before the dispatcher is
  # restarted when the dispatcher dies, so it comes back beside the same sessions - which go on
  # advancing from the batches it sends, and would be carried past the range of the log it was
  # reading if it resumed anywhere but where it left off.
  #
  # Named, so a session that finds the log replaced can wake it (see `Hologram.Sync.Session`).
  defp dispatcher_child(instance) do
    {Dispatcher,
     doubts: &FinalSeq.doubts/0,
     final_checked: &FinalSeq.checked?/0,
     handler: &Live.route/4,
     instance: instance,
     name: instance.dispatcher,
     notifications: instance.sync_notifications,
     on_loss: &cut_sessions_on_loss/0,
     publish: &FinalSeq.publish/3,
     published: &FinalSeq.published/0,
     read_edge: instance.read_edge,
     vouch: &FinalSeq.vouch/2}
  end

  defp instance(opts), do: Keyword.get_lazy(opts, :instance, &Instance.default/0)
end
