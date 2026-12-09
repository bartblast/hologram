defmodule Hologram.Test.ScratchDatabaseCase do
  @moduledoc false

  # Case template for tests that need a real database: writes that commit, sessions that
  # see each other's work, and statements that refuse to run inside a transaction. The
  # sandboxed FixtureDatabaseCase wraps each test in one never-committed transaction, which puts
  # all three structurally out of its reach. Every test here gets a database of its own,
  # created from template0 before it runs and dropped after it - and another one each time it
  # calls start_scratch_database!/0 - so "virgin" and "absent" are literally true and nothing
  # a test leaves behind - a session lock held by a dead actor, a half-built index, a
  # straggler session - reaches the next test. The database is UTF8, or has the encoding a
  # @tag scratch_encoding: "LATIN1" names, under the C locale of libc, which takes any
  # encoding whatever the server's default locale and provider.
  #
  # The gateway is pointed at the scratch database with route/2: the migrator and the
  # gateway keep calling Connection.query/transaction and follow the routing. Nothing
  # here checks out a connection of the suite-wide ownership pool, so a gateway call made
  # outside route/2 reaches that pool without an owner and fails, unless a Hologram.DB.Instance
  # is put. Further sessions are raw Postgrex connections started from :scratch_opts, or a whole
  # unit started on the database (see Hologram.DB.Instance.Supervisor).
  #
  # The maintenance connection lives only as long as the statement it carries: one is
  # opened for the CREATE DATABASE and another for the DROP DATABASE, which runs in the
  # on_exit process after the scratch connection is gone (the test supervisor's children
  # terminate before on_exit callbacks run). WITH (FORCE) ends the sessions a test's
  # actors leave behind.
  #
  # The name carries the OS process before the counter, because the counter alone is not
  # unique where it has to be. System.unique_integer/1 is unique within ONE VM, and two VMs
  # started moments apart hand out values from the same narrow band - probed: three fresh
  # ones answered 1348, 1355 and 1349 - so two `mix test` runs against one server would pick
  # the same name and the second CREATE DATABASE would fail. The OS process id separates
  # them, and it also says which run owns a database, should a killed one leave one behind.
  #
  # A killed run's scratch database is dropped by a later run's database bootstrap, which
  # drops the databases carrying its mark that nothing is connected to. The mark goes on once
  # the scratch connection is up, so no bootstrap can drop the database before the test
  # connects - and since one may drop it between the scratch connection going down and the
  # on_exit drop, that drop takes IF EXISTS.

  use ExUnit.CaseTemplate

  alias Hologram.DB.Config
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.Test.DatabaseBootstrap
  alias Hologram.Test.Helpers

  using do
    quote do
      import Hologram.Commons.TestUtils
      import Hologram.Test.Helpers
      import Hologram.Test.ScratchDatabaseCase

      # What a run selects the database tests by: they are the ones that need a server.
      @moduletag :database
      @moduletag :scratch_database
    end
  end

  setup context do
    # The scratch connection is a child under the id Postgrex gives it, so a test can stop it by that.
    %{scratch: scratch, scratch_opts: scratch_opts} =
      start_scratch_database!(encoding_clause(context), DBConnection.ConnectionPool)

    [scratch: scratch, scratch_opts: scratch_opts]
  end

  @doc """
  Creates one more scratch database for the running test, dropped after it like the one the case
  gives, and returns its connection and connection options under the same keys. It's always UTF8,
  whatever the test's encoding tag names.
  """
  @spec start_scratch_database!() :: %{scratch: pid, scratch_opts: keyword}
  def start_scratch_database!, do: start_scratch_database!(encoding_clause(%{}), make_ref())

  @doc """
  Starts a task that runs the given statement in a transaction on a session of its own, holding
  its locks until the task is sent :release. The task sends the caller {:holding, pid}, with its
  own pid, once the statement returned, so a statement that queues for a lock says so only once it
  is granted. Its result is {:ok, :ok}.
  """
  @spec hold_in_transaction(keyword, String.t()) :: Task.t()
  def hold_in_transaction(scratch_opts, statement) do
    parent = self()

    Task.async(fn ->
      {:ok, session} = Postgrex.start_link(scratch_opts)

      Postgrex.transaction(session, fn connection ->
        Postgrex.query!(connection, statement, [])
        send(parent, {:holding, self()})

        receive do
          :release -> :ok
        end
      end)
    end)
  end

  @doc """
  Returns :ok once exactly the given number of sessions of the database the given
  connection options reach are waiting on a lock, failing the test when that does not
  happen in time.

  A session parked on a lock and one that has not got there yet look the same to a task
  that has not returned, so the wait is asserted where it is visible: PostgreSQL itself.
  It counts the sessions rather than naming a lock, because two waiting on one row do not
  wait on the same thing - the first waits on the transaction holding the row
  (`transactionid`), the next on the row itself (`tuple`), which is how PostgreSQL keeps
  several waiters for one row in order. Scoped to the one database and leaving out the
  observer, because pg_stat_activity is the whole server's, and the rest of the suite runs
  against another database meanwhile.
  """
  @spec wait_for_blocked_sessions(keyword, non_neg_integer) :: :ok
  def wait_for_blocked_sessions(scratch_opts, count) do
    {:ok, observer} = Postgrex.start_link(scratch_opts)

    statement = """
    SELECT count(*) FROM pg_catalog.pg_stat_activity
    WHERE "datname" = current_database() AND "wait_event_type" = 'Lock'
      AND "pid" <> pg_backend_pid()
    """

    Helpers.wait_until(fn ->
      %Postgrex.Result{rows: [[blocked]]} = Postgrex.query!(observer, statement, [])

      blocked == count
    end)
  end

  @doc """
  Runs the given function with the calling process's queries and transactions routed to
  the given scratch connection.
  """
  @spec route(GenServer.server(), (-> any)) :: any
  def route(scratch, fun), do: Connection.with_connection(scratch, fun)

  defp encoding_clause(%{scratch_encoding: encoding}) do
    "ENCODING '#{encoding}' LOCALE_PROVIDER libc LOCALE 'C'"
  end

  defp encoding_clause(_context), do: "ENCODING 'UTF8'"

  defp start_scratch_database!(encoding_clause, connection_id) do
    database = "hologram_scratch_#{System.pid()}_#{System.unique_integer([:positive])}"
    quoted_database = Mapper.quote_identifier(database)

    with_maintenance_connection(fn connection ->
      Postgrex.query!(
        connection,
        "CREATE DATABASE #{quoted_database} TEMPLATE template0 #{encoding_clause}",
        []
      )
    end)

    on_exit(fn ->
      with_maintenance_connection(fn connection ->
        Postgrex.query!(
          connection,
          "DROP DATABASE IF EXISTS #{quoted_database} WITH (FORCE)",
          []
        )
      end)
    end)

    scratch_opts = Config.connection_opts(database: database)

    scratch =
      start_supervised!(Supervisor.child_spec({Postgrex, scratch_opts}, id: connection_id))

    Postgrex.query!(
      scratch,
      "COMMENT ON DATABASE #{quoted_database} IS '#{DatabaseBootstrap.mark()}'",
      []
    )

    %{scratch: scratch, scratch_opts: scratch_opts}
  end

  defp with_maintenance_connection(fun) do
    connection_opts = Config.connection_opts([])
    {:ok, connection} = Postgrex.start_link(connection_opts)

    try do
      fun.(connection)
    after
      GenServer.stop(connection)
    end
  end
end
