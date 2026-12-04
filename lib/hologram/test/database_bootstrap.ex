defmodule Hologram.Test.DatabaseBootstrap do
  @moduledoc false

  # Not public API: apps reach it through Hologram.Test.setup/0, while Hologram's own suite and
  # test apps call it directly.

  alias Hologram.DB
  alias Hologram.DB.Config
  alias Hologram.DB.Mapper
  alias Hologram.DB.Protocol
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Migration.ShadowVerifier
  alias Hologram.Test.DatabaseBootstrap.Connection

  # What a later run's sweep tells a test database by - never its name, so a database whose name
  # only looks like one is never dropped. No quotes, so it goes into SQL as a literal unescaped.
  @mark "Hologram test database, dropped by a later test run once nothing is connected"

  @ran_key {__MODULE__, :ran}

  # How long the sessions of a database being emptied may take to end once told to. A session ends
  # well within it unless the server is stuck.
  @sessions_end_ms 10_000

  # How long to wait before asking again whether the sessions have ended.
  @sessions_end_poll_ms 5

  # What a template's schema build sets its pool's queue by, which then waits about 3 minutes for the
  # pool to connect. With the default it's about 6 s, which a connect on a busy machine can take.
  @schema_queue_ms :timer.minutes(1)

  # What the sweep tells a template database by, followed by the name of its run's database. No
  # connection stays open to a template, since one with a session can't be copied, so it's judged by
  # whether its run's database is still there.
  @template_mark_prefix "Hologram test template, dropped by a later test run once its run's database is gone: "

  @doc """
  Returns the connection options of a connection to the given database that waits for a slow server.
  The caller passes the resolved database options.
  """
  @spec connection_opts(keyword, String.t()) :: keyword
  # No handshake timeout: the handshake starts once the server accepted the TCP connection,
  # and a server that is up either finishes it, however long its cold start takes, or closes
  # the socket. The TCP connect itself keeps the driver's timeout. No ping timeout either, for the
  # same reason: a ping left unanswered for the driver's 15 s would stop the connection, and
  # through the link the whole run - the held connections live as long as it does, and the
  # maintenance one sits idle while they connect. The pings themselves stay, since they keep the
  # session from idling out on a server that sets idle_session_timeout.
  def connection_opts(database_opts, database) do
    database_opts
    |> Config.postgrex_opts()
    |> Keyword.merge(database: database, handshake_timeout: :infinity, ping_timeout: :infinity)
  end

  @doc """
  Creates the given database through the given connection, empty and UTF8-encoded.
  """
  @spec create_database!(pid, String.t()) :: Postgrex.Result.t()
  # From template0, which holds nothing: template1 may have been customised, and a database
  # cannot be copied from a template anyone is connected to. Its encoding is stated because the
  # server's default can be another one, and Hologram claims only a UTF8 database.
  def create_database!(maintenance_pid, database) do
    quoted_database = Mapper.quote_identifier(database)

    Connection.query!(
      maintenance_pid,
      "CREATE DATABASE #{quoted_database} TEMPLATE template0 ENCODING 'UTF8'"
    )
  end

  @doc """
  Creates the given slot or sandbox database as a copy of the given template database, with a digest
  of the sync tokens of its own (see Hologram.DB.Oplog.sync_tokens_digest/0) and the mark (see
  mark/0), and returns the pid of a connection to it, linked to the caller. While that one is open,
  no later run drops the database.

  The caller passes the resolved database options. When the copy can't be finished, it's dropped and
  the error raised. A caller that ends meanwhile, as one that doesn't trap exits does when the
  connection breaks, leaves an unmarked copy, which the test env's mix holo.db.reset drops by name.
  """
  @spec create_slot!(pid, keyword, String.t(), String.t()) :: pid
  # The template's sync token renewed on a dump restore is filled in, and a copy takes it over, so
  # it's renewed to have every slot give out places under a digest of its own.
  def create_slot!(maintenance_pid, database_opts, slot, template) do
    Connection.query!(
      maintenance_pid,
      "CREATE DATABASE #{Mapper.quote_identifier(slot)} " <>
        "TEMPLATE #{Mapper.quote_identifier(template)}"
    )

    hold_database!(maintenance_pid, database_opts, slot, &renew_dump_restore_token!/1)
  end

  @doc """
  Creates the given template database, with the schema of the app's model, for the run that has the
  given run database, and closes its connection to it, so it can be copied.

  The caller passes the resolved database options. The run's database has to be there already, held
  by the run, since a later run drops the template once it's gone. When the schema can't be built,
  the template is dropped and the error raised.
  """
  @spec create_template!(pid, keyword, String.t(), String.t()) :: :ok
  # The comment goes on before the schema, so the template of a run killed meanwhile is found.
  def create_template!(maintenance_pid, database_opts, template, run_database) do
    create_database!(maintenance_pid, template)

    try do
      Connection.query!(
        maintenance_pid,
        "COMMENT ON DATABASE #{Mapper.quote_identifier(template)} IS " <>
          literal(@template_mark_prefix <> run_database)
      )

      build_schema!(database_opts, template)
    catch
      kind, reason ->
        drop_and_reraise!(maintenance_pid, template, kind, reason, __STACKTRACE__)
    end

    :ok
  end

  @doc """
  Drops the template, slot and sandbox databases of the given run (see run/0), with the sessions they
  have.
  """
  @spec drop_copies!(%{database: String.t(), run_database: String.t(), run_id: String.t()}) :: :ok
  # A name ends with the run's id and what the database is to the run, however the name was cut. The id
  # is random, so it says alone whose the database is.
  def drop_copies!(%{run_id: run_id}) do
    maintenance_pid =
      :hologram
      |> Application.get_env(:database, [])
      |> Config.resolve!(:test)
      |> start_maintenance_connection!()

    try do
      %{rows: rows} =
        Connection.query!(maintenance_pid, """
        SELECT "datname" FROM pg_catalog.pg_database
        WHERE "datname" ~ '_run_#{run_id}_(t|sb|s[1-9][0-9]*)$'
        """)

      for [database] <- rows do
        quoted_database = Mapper.quote_identifier(database)

        Connection.query!(
          maintenance_pid,
          "DROP DATABASE IF EXISTS #{quoted_database} WITH (FORCE)"
        )
      end
    after
      Connection.stop(maintenance_pid)
    end

    :ok
  end

  @doc """
  Empties the database the given connection reaches, made by create_slot!/4, and changes its digest
  of the sync tokens again. Every other client's session of the database is ended first. The
  sequences go on counting.
  """
  @spec empty_slot!(pid) :: :ok
  # One statement deletes the rows of every table, so a key that restricts deletes finds no row left
  # that refers to a deleted one, and no privilege over the keys is needed. Deleted rather than
  # truncated, since a table's file is then kept, and a test leaves few rows.
  def empty_slot!(connection_pid) do
    deadline = System.monotonic_time(:millisecond) + @sessions_end_ms
    end_other_sessions!(connection_pid, deadline)

    Connection.query!(connection_pid, empty_statement())

    renew_dump_restore_token!(connection_pid)

    :ok
  end

  @doc """
  Returns the comment a test database carries for a later run to drop it once nothing is
  connected to it.

  For a test support module creating databases of its own, which marks each one once a
  connection to it is up, with `COMMENT ON DATABASE`. Marked before that, a database could be
  dropped by a run starting meanwhile.
  """
  @spec mark() :: String.t()
  def mark, do: @mark

  @doc """
  Returns the configured test database's name, the one of the run's database for it and the id of the
  run, as run!/1 made them last in this VM, or nil when it hasn't run.
  """
  @spec run() :: %{database: String.t(), run_database: String.t(), run_id: String.t()} | nil
  def run, do: :persistent_term.get(@ran_key, nil)

  @doc """
  Creates the databases of this test run, points the app at them and returns a map from each
  prepared name, the configured test database's and the given ones, to the name of the run's
  own database.

  Every run gets fresh databases, named after the configured one and the given ones with a
  suffix of the run's own, so two runs against one server, from two checkouts or two in one
  checkout, never touch each other's tables. The configured database itself is never created
  or written to. The :hologram app's :database config is rewritten to name the run's database
  for the configured one, so every connection opened afterwards reaches it - a suite exercising
  more than one database (a second mechanism, a second app instance) reaches the others by the
  names returned.

  Each run database keeps a connection of its own open until the caller ends: linked to it,
  never stopped. Call this from the test helper, whose process lives as long as the run.

  The databases runs left behind are dropped here: every database carrying the mark (see
  mark/0) that the configured role owns and nothing is connected to, together with the
  scratch database the shadow verifier named after it. A run's database gets the mark only
  once its held connection is up, so one with the mark and no session belongs to a run that
  ended, crashed or was killed, whose sessions the server ended with its sockets.

  The templates of runs whose database is gone are dropped too (see create_template!/4).

  The configured role must be allowed to create databases, since every run creates its own.

  Runs before anything connects a pool, so it holds no assumption about the app being
  up. Each connection opens synchronously: a server slow to answer is waited for, while
  one that refuses the connection fails at once. A connection that cannot be established
  prints the error with what to check and halts: a usable server is a hard requirement of
  any suite calling this, and every later failure would be noise.

  Refuses to run outside the test environment. When neither HOLOGRAM_ENV nor MIX_ENV is set,
  environment detection recognizes the test env by the running ExUnit server, so the call
  belongs after ExUnit.start().
  """
  @spec run!(list(String.t())) :: %{String.t() => String.t()}
  def run!(extra_databases \\ []) do
    refuse_outside_test!(
      "Hologram.Test.DatabaseBootstrap.run!/1 creates and drops databases and points the " <>
        "database config at them",
      "run!/1"
    )

    database_opts =
      :hologram
      |> Application.get_env(:database, [])
      |> Config.resolve!(:test)

    run_id =
      4
      |> :crypto.strong_rand_bytes()
      |> Base.encode16(case: :lower)

    run_databases =
      Map.new([database_opts[:database] | extra_databases], fn database ->
        {database, run_database_name(database, run_id)}
      end)

    maintenance_pid = start_maintenance_connection!(database_opts)

    try do
      maintenance_pid
      |> list_leftover_databases()
      |> Enum.each(&drop_leftover_database!(maintenance_pid, &1))

      # After the run databases, so a template goes in the same sweep as its run's one.
      maintenance_pid
      |> list_leftover_templates()
      |> Enum.each(&drop_unused_databases!(maintenance_pid, [&1]))

      Enum.each(run_databases, fn {_database, run_database} ->
        create_database!(maintenance_pid, run_database)
        hold_database!(maintenance_pid, database_opts, run_database)
      end)
    after
      Connection.stop(maintenance_pid)
    end

    # The resolved discrete keys, without :url - a configured url would win over the run's
    # database name. :ssl among them, normalized, so every connection opened afterwards
    # reaches the server the way the bootstrap's did.
    database = database_opts[:database]
    run_database = run_databases[database]

    Application.put_env(
      :hologram,
      :database,
      Keyword.put(database_opts, :database, run_database)
    )

    :persistent_term.put(@ran_key, %{
      database: database,
      run_database: run_database,
      run_id: run_id
    })

    run_databases
  end

  @doc """
  Returns the name of the run database a run with the given id makes for the given configured
  database.
  """
  @spec run_database_name(String.t(), String.t()) :: String.t()
  # Fitted rather than concatenated: PostgreSQL truncates an over-long identifier to 63 bytes
  # without saying so, and a configured name at the limit would lose the run's suffix, so every
  # run would get the same name.
  def run_database_name(database, run_id) do
    Mapper.fit_identifier([database], [], "run_" <> run_id)
  end

  @doc """
  Runs run!/1 with no extra databases when the app declares entities and this VM hasn't run it
  yet, so a test helper that ran it first, for databases of its own beside the configured one,
  keeps the ones it got. When it has run, the copies made of the run's database are dropped, as the
  apps of an umbrella, whose helpers run one after another in one VM, can have different models.

  An app without entities starts no database, so it needs no server.

  Refuses outside the test environment when it would run run!/1, naming Hologram.Test.setup/0,
  its caller.
  """
  @spec run_once!() :: :ok
  def run_once! do
    ran = run()

    cond do
      not Model.exists?() ->
        :ok

      ran ->
        drop_copies!(ran)

      true ->
        refuse_outside_test!(
          "Hologram.Test.setup/0 gives an app with entities a database of its own for the test " <>
            "run, which it creates and points the database config at",
          "setup/0"
        )

        run!()
        :ok
    end
  end

  @doc """
  Returns the name of the sandbox database of the run with the given id, for the given configured
  database.
  """
  @spec sandbox_database_name(String.t(), String.t()) :: String.t()
  def sandbox_database_name(database, run_id) do
    Mapper.fit_identifier([database], [], "run_#{run_id}_sb")
  end

  @doc """
  Returns the name of the n-th slot database of the run with the given id, for the given configured
  database.
  """
  @spec slot_database_name(String.t(), String.t(), pos_integer) :: String.t()
  def slot_database_name(database, run_id, n) do
    Mapper.fit_identifier([database], [], "run_#{run_id}_s#{n}")
  end

  @doc """
  Returns the name of the template database of the run with the given id, for the given configured
  database.
  """
  @spec template_database_name(String.t(), String.t()) :: String.t()
  def template_database_name(database, run_id) do
    Mapper.fit_identifier([database], [], "run_#{run_id}_t")
  end

  # A connection opened first waits for a server slow to answer and raises what a connect fails with,
  # which a pool does neither of. The reconciler needs a pool all the same, for its parameters and
  # transactions. How long its statements take is the server's to decide.
  defp build_schema!(database_opts, database) do
    opts = connection_opts(database_opts, database)

    case Connection.start(opts) do
      {:ok, connection_pid} -> Connection.stop(connection_pid)
      {:error, error} -> raise error
    end

    {:ok, pool_pid} =
      opts
      |> Keyword.merge(
        pool_size: 1,
        queue_interval: @schema_queue_ms,
        queue_target: @schema_queue_ms
      )
      # TODO(#1696): Postgrex.start_link/1 again, see Hologram.DB.Protocol.
      |> Protocol.start_link()

    try do
      DB.Connection.with_connection(pool_pid, fn ->
        DB.Connection.with_timeout(:infinity, fn ->
          SchemaReconciler.reconcile(DB.reconciliation_context())
        end)
      end)
    after
      GenServer.stop(pool_pid)
    end
  end

  # Raised in after, so what went wrong first is what the caller sees even when the drop fails.
  @spec drop_and_reraise!(pid, String.t(), :error | :exit | :throw, any, Exception.stacktrace()) ::
          no_return
  defp drop_and_reraise!(maintenance_pid, database, kind, reason, stacktrace) do
    drop_database_if_exists!(maintenance_pid, database)
  after
    :erlang.raise(kind, reason, stacktrace)
  end

  # IF EXISTS: another run's sweep, or a test dropping its own databases, may have got there
  # first.
  defp drop_database_if_exists!(maintenance_pid, database) do
    quoted_database = Mapper.quote_identifier(database)
    Connection.query!(maintenance_pid, "DROP DATABASE IF EXISTS #{quoted_database}")
  end

  # The shadow verifier's scratch database goes too: a run killed while it verified leaves
  # one, and with run names never repeating, the verifier's own drop of a stale one never
  # reaches it. Dropped first, so a sweep stopped between the two drops leaves the mark for a
  # later one to find both by.
  defp drop_leftover_database!(maintenance_pid, database) do
    drop_unused_databases!(
      maintenance_pid,
      [ShadowVerifier.shadow_database_name(database), database]
    )
  end

  # Without FORCE, so a session the listing missed is never ended: a database someone connected to
  # since is left for a later run, and so are those after it in the list.
  defp drop_unused_databases!(maintenance_pid, databases) do
    Enum.each(databases, &drop_database_if_exists!(maintenance_pid, &1))
  rescue
    error in Postgrex.Error ->
      case error do
        %Postgrex.Error{postgres: %{code: :object_in_use}} -> :ok
        _other -> reraise error, __STACKTRACE__
      end
  end

  # A data-modifying CTE per table that has rows, so the statement stays short whatever the model has.
  # ONLY, because a table's children are tables of their own here. The system tables other than the
  # log and the mutations describe the schema.
  defp empty_statement do
    system_schema = literal(Mapper.system_schema())

    """
    DO $hologram$
    DECLARE
      "deletes" text;
      "filled" boolean;
      "found_table" record;
    BEGIN
      FOR "found_table" IN
        SELECT format('ONLY %I.%I', "n"."nspname", "c"."relname") AS "target", "c"."oid"
        FROM pg_catalog.pg_class AS "c"
        JOIN pg_catalog.pg_namespace AS "n" ON "n"."oid" = "c"."relnamespace"
        WHERE "c"."relkind" = 'r' AND "c"."relpersistence" <> 't'
          AND "n"."nspname" NOT IN ('pg_catalog', 'information_schema')
          AND ("n"."nspname" <> #{system_schema} OR "c"."relname" IN ('oplog', 'mutation'))
      LOOP
        EXECUTE format('SELECT EXISTS (SELECT FROM %s)', "found_table"."target") INTO "filled";

        IF "filled" THEN
          "deletes" := concat_ws(', ', "deletes",
            format('"t%s" AS (DELETE FROM %s)', "found_table"."oid", "found_table"."target"));
        END IF;
      END LOOP;

      IF "deletes" IS NOT NULL THEN
        EXECUTE 'WITH ' || "deletes" || ' SELECT 1';
      END IF;
    END
    $hologram$
    """
  end

  # Asked again until none is left, since a session told to end is gone only a moment later. A session
  # of another role that this one may not end raises.
  defp end_other_sessions!(connection_pid, deadline) do
    statement = """
    SELECT pg_catalog.pg_terminate_backend("pid")
    FROM pg_catalog.pg_stat_activity
    WHERE "datname" = current_database() AND "pid" <> pg_catalog.pg_backend_pid()
      AND ("backend_type" = 'client backend'
        OR ("backend_type" IS NULL AND "usesysid" IS NOT NULL))
    """

    cond do
      Connection.query!(connection_pid, statement).rows == [] ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        raise "the other sessions of a test database didn't end"

      true ->
        Process.sleep(@sessions_end_poll_ms)
        end_other_sessions!(connection_pid, deadline)
    end
  end

  # Opens the connection that holds the database, runs the given function with it and marks the
  # database. Returns the connection's pid. A database that can't be held, or fails before the mark,
  # is dropped at once: without the mark, no later run would drop it.
  defp hold_database!(maintenance_pid, database_opts, database, prepare \\ fn _pid -> :ok end) do
    connection_result =
      database_opts
      |> connection_opts(database)
      |> Connection.start()

    case connection_result do
      {:ok, connection_pid} ->
        try do
          prepare.(connection_pid)
          mark_database!(connection_pid, database)
        catch
          kind, reason ->
            stop_if_open(connection_pid)
            drop_and_reraise!(maintenance_pid, database, kind, reason, __STACKTRACE__)
        end

        connection_pid

      # Raised in after, so the connect error is what the caller sees even when the drop fails.
      {:error, reason} ->
        try do
          drop_database_if_exists!(maintenance_pid, database)
        after
          raise reason
        end
    end
  end

  # Only the databases the configured role owns, since it can drop no others. A database
  # someone is connected to is left out: dropping one waits several seconds for its sessions
  # before it fails. An autovacuum worker, which has no user, isn't counted, since dropping the
  # database ends it.
  defp list_leftover_databases(maintenance_pid) do
    statement = """
    SELECT "datname" FROM pg_catalog.pg_database AS "d"
    WHERE pg_catalog.shobj_description("d"."oid", 'pg_database') = '#{@mark}'
      AND "d"."datdba" = (SELECT "oid" FROM pg_catalog.pg_roles WHERE "rolname" = current_user)
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_stat_activity AS "a"
        WHERE "a"."datid" = "d"."oid" AND "a"."usesysid" IS NOT NULL
      )
    """

    %{rows: rows} = Connection.query!(maintenance_pid, statement)

    Enum.map(rows, fn [database] -> database end)
  end

  # A template whose run's database is gone, which no run copies anymore, since a run's database
  # goes only once the run has ended and a run's id is never used again. Only those the configured
  # role owns and nothing is connected to, as for the run databases.
  defp list_leftover_templates(maintenance_pid) do
    prefix = literal(@template_mark_prefix)

    statement = """
    SELECT "t"."datname"
    FROM pg_catalog.pg_database AS "t"
    CROSS JOIN LATERAL pg_catalog.shobj_description("t"."oid", 'pg_database') AS "c" ("comment")
    WHERE pg_catalog.starts_with("c"."comment", #{prefix})
      AND "t"."datdba" = (SELECT "oid" FROM pg_catalog.pg_roles WHERE "rolname" = current_user)
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_database AS "r"
        WHERE "r"."datname" = substr("c"."comment", length(#{prefix}) + 1)
      )
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_stat_activity AS "a"
        WHERE "a"."datid" = "t"."oid" AND "a"."usesysid" IS NOT NULL
      )
    """

    %{rows: rows} = Connection.query!(maintenance_pid, statement)

    Enum.map(rows, fn [template] -> template end)
  end

  # An escape string with backslashes and quotes doubled, read the same whatever
  # standard_conforming_strings says.
  defp literal(value) do
    escaped =
      value
      |> String.replace("\\", "\\\\")
      |> String.replace("'", "''")

    "E'" <> escaped <> "'"
  end

  defp mark_database!(connection_pid, database) do
    quoted_database = Mapper.quote_identifier(database)

    Connection.query!(connection_pid, "COMMENT ON DATABASE #{quoted_database} IS '#{@mark}'")
  end

  defp print_unusable_server_message(database_opts, reason) do
    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    IO.puts(:stderr, """

    Postgres is required to run this test suite, but no connection could be established \
    to #{database_opts[:host]}:#{database_opts[:port]} as user "#{database_opts[:user]}":

      #{Exception.format_banner(:error, reason)}

    The usual causes are:

      * no server is running there - start one, e.g.
          macOS (Homebrew): brew services start postgresql
          Linux (systemd): sudo systemctl start postgresql
          Docker: docker run -d -p 5432:5432 -e POSTGRES_PASSWORD=postgres postgres
      * the credentials are refused - check the user and password
      * TLS failed - with ssl set, the server may not offer TLS, or may present a \
    certificate the configured CA or host name doesn't match
      * the "postgres" maintenance database is missing - this bootstrap connects to it \
    to create the test databases

    Override the connection settings with config :hologram, :database in config/test.exs.
    """)
  end

  # The prod path this closes is one line in a release console: the :test atom passed to
  # Config.resolve!/2 supplies defaults only, so the app's real config wins, and the run's
  # databases would be created on whatever server it names, with the running app's config
  # repointed at them and the marked databases nobody is connected to dropped. A release with
  # no HOLOGRAM_ENV reports :dev, so it refuses. Named after the function the caller called, so a
  # test helper calling setup/0 too early is told to move that call.
  defp refuse_outside_test!(action, function) do
    env = Hologram.env()

    if env != :test do
      raise "#{action}, so it runs in the test env only - the current env is #{inspect(env)}. " <>
              "When neither HOLOGRAM_ENV nor MIX_ENV is set, the test env is recognized by the " <>
              "running ExUnit server, so call #{function} after ExUnit.start()."
    end
  end

  # Gives the database a digest of the sync tokens of its own (see
  # Hologram.DB.Oplog.sync_tokens_digest/0).
  defp renew_dump_restore_token!(connection_pid) do
    quoted_schema = Mapper.quote_identifier(Mapper.system_schema())

    Connection.query!(
      connection_pid,
      ~s(REFRESH MATERIALIZED VIEW #{quoted_schema}."sync_token_renewed_on_dump_restore")
    )
  end

  # The maintenance database always exists, so connecting to it doubles as the server
  # connectivity check.
  defp start_maintenance_connection!(database_opts) do
    connection_result =
      database_opts
      |> connection_opts("postgres")
      |> Connection.start()

    case connection_result do
      {:ok, connection_pid} ->
        connection_pid

      {:error, reason} ->
        print_unusable_server_message(database_opts, reason)
        System.halt(1)
    end
  end

  # A connection that broke has ended by itself. Only a caller that traps exits gets here after that.
  defp stop_if_open(connection_pid) do
    Connection.stop(connection_pid)
  catch
    :exit, _reason -> :ok
  end
end
