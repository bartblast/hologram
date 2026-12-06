defmodule Hologram.Test.DatabaseBootstrapTest do
  # async: false - the tests mutate the HOLOGRAM_ENV variable, the :hologram app's :database
  # config, the record of the bootstrap having run and the cached data model, all BEAM-global.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Test.DatabaseBootstrap

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Config
  alias Hologram.DB.Connection, as: Gateway
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Listener
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Job
  alias Hologram.Mutation.Record
  alias Hologram.Test.DatabaseBootstrap
  alias Hologram.Test.DatabaseBootstrap.Connection
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module37
  alias Hologram.Test.Fixtures.Entity.Module38
  alias Hologram.Test.Fixtures.Job.Module1
  alias Hologram.Test.Fixtures.Policy.Module1, as: PolicyModule1
  alias Hologram.Test.TLSProxy

  @claim %{
    otp_app: "hologram",
    env: "test"
  }

  # The configured database is the one the running suite depends on, so every test points
  # the bootstrap at the test's own scratch database instead. The config is restored before
  # the case template drops that database: on_exit callbacks run in reverse order of
  # registration, and the template registers its drop first.
  setup %{scratch_opts: scratch_opts} do
    original_config = Application.get_env(:hologram, :database)
    original_env = System.get_env("HOLOGRAM_ENV")

    Application.put_env(:hologram, :database, database: scratch_opts[:database])

    on_exit(fn ->
      if original_config do
        Application.put_env(:hologram, :database, original_config)
      else
        Application.delete_env(:hologram, :database)
      end

      if original_env do
        System.put_env("HOLOGRAM_ENV", original_env)
      else
        System.delete_env("HOLOGRAM_ENV")
      end
    end)

    :ok
  end

  defp accept_connections(listen_socket, upstream_opts, delay_ms, test_pid) do
    case :gen_tcp.accept(listen_socket) do
      {:ok, client_socket} ->
        send(test_pid, :proxy_connection_accepted)

        forwarder =
          spawn_link(fn -> forward_connection(client_socket, upstream_opts, delay_ms) end)

        :ok = :gen_tcp.controlling_process(client_socket, forwarder)
        send(forwarder, :socket_handed_over)

        accept_connections(listen_socket, upstream_opts, 0, test_pid)

      # The listen socket closes with the test process that owns it.
      {:error, :closed} ->
        :ok
    end
  end

  defp claim(scratch, context) do
    route(scratch, fn -> SchemaReconciler.ensure_managed!(context) end)
  end

  defp close_connections(listen_socket) do
    case :gen_tcp.accept(listen_socket) do
      {:ok, client_socket} ->
        :gen_tcp.close(client_socket)
        close_connections(listen_socket)

      # The listen socket closes with the test process that owns it.
      {:error, :closed} ->
        :ok
    end
  end

  # Opens a connection to the maintenance database through the given proxy, checking its
  # certificate under the given mode against the CA in the given file.
  defp connect_through(proxy, mode, ca_cert_path) do
    [
      database: "postgres",
      port: TLSProxy.port(proxy),
      ssl: [ca_cert_path: ca_cert_path, mode: mode]
    ]
    |> Config.resolve!(:test)
    |> Config.postgrex_opts()
    |> Connection.start()
  end

  defp create_database(scratch, database) do
    quoted_database = Mapper.quote_identifier(database)
    Postgrex.query!(scratch, "CREATE DATABASE #{quoted_database} TEMPLATE template0", [])
  end

  defp database_comment(scratch, database) do
    statement = """
    SELECT pg_catalog.shobj_description("oid", 'pg_database')
    FROM pg_catalog.pg_database
    WHERE "datname" = $1
    """

    %{rows: [[comment]]} = Postgrex.query!(scratch, statement, [database])

    comment
  end

  defp database_exists?(scratch, database) do
    statement = "SELECT 1 FROM pg_catalog.pg_database WHERE datname = $1"

    %{rows: rows} = Postgrex.query!(scratch, statement, [database])

    rows != []
  end

  # Drops the database when the test exits, whether it passed or failed. The connection
  # options come from the scratch database's: by exit time the config may name a proxy that
  # died with the test.
  defp drop_database_on_exit(scratch_opts, database) do
    maintenance_opts = Keyword.put(scratch_opts, :database, "postgres")

    on_exit(fn ->
      {:ok, connection} = Postgrex.start_link(maintenance_opts)

      quoted_database = Mapper.quote_identifier(database)
      drop_statement = "DROP DATABASE IF EXISTS #{quoted_database} WITH (FORCE)"

      Postgrex.query!(connection, drop_statement, [])
      GenServer.stop(connection)
    end)
  end

  defp drop_database(scratch, database) do
    Postgrex.query!(scratch, "DROP DATABASE #{Mapper.quote_identifier(database)}", [])
  end

  defp forward_connection(client_socket, upstream_opts, delay_ms) do
    receive do
      :socket_handed_over -> :ok
    end

    Process.sleep(delay_ms)

    {:ok, upstream_socket} =
      upstream_opts[:hostname]
      |> String.to_charlist()
      |> :gen_tcp.connect(upstream_opts[:port], [:binary, active: true])

    :ok = :inet.setopts(client_socket, active: true)

    relay(client_socket, upstream_socket)
  end

  defp hologram_schemas(scratch) do
    statement = """
    SELECT nspname
    FROM pg_catalog.pg_namespace
    WHERE nspname IN ('hologram_data', 'hologram_system')
    ORDER BY nspname
    """

    %{rows: rows} = Postgrex.query!(scratch, statement, [])

    Enum.map(rows, fn [name] -> name end)
  end

  defp in_database(scratch_opts, database, fun) do
    {:ok, connection} =
      scratch_opts
      |> Keyword.put(:database, database)
      |> Postgrex.start_link()

    try do
      route(connection, fun)
    after
      GenServer.stop(connection)
    end
  end

  # Either side closing ends the relay normally, which closes the other side too: the bootstrap
  # stops its maintenance connection while the test still runs, and a crash would take the
  # linked test process down.
  defp relay(client_socket, upstream_socket) do
    receive do
      {:tcp, ^client_socket, data} ->
        :gen_tcp.send(upstream_socket, data)
        relay(client_socket, upstream_socket)

      {:tcp, ^upstream_socket, data} ->
        :gen_tcp.send(client_socket, data)
        relay(client_socket, upstream_socket)

      {:tcp_closed, _socket} ->
        :ok
    end
  end

  # The suite's helper ran the bootstrap, so the record of it is put back for the tests after.
  defp restore_ran(_context) do
    ran_key = {DatabaseBootstrap, :ran}
    original_ran = :persistent_term.get(ran_key, nil)

    on_exit(fn ->
      if original_ran do
        :persistent_term.put(ran_key, original_ran)
      else
        :persistent_term.erase(ran_key)
      end
    end)

    %{ran_key: ran_key}
  end

  # How many rows each table of the routed database has, by the table's name with its schema.
  defp row_counts do
    statement = """
    SELECT "schemaname", "tablename" FROM pg_catalog.pg_tables
    WHERE "schemaname" IN ('hologram_data', 'hologram_system')
    """

    Map.new(Gateway.query!(statement).rows, fn [schema, table] ->
      count_statement = ~s|SELECT count(*) FROM "#{schema}"."#{table}"|
      [[count]] = Gateway.query!(count_statement).rows

      {"#{schema}.#{table}", count}
    end)
  end

  # Runs the bootstrap and drops the databases it created when the test exits.
  defp run_and_drop!(scratch_opts, extra_databases \\ []) do
    run_databases = run!(extra_databases)

    Enum.each(run_databases, fn {_database, run_database} ->
      drop_database_on_exit(scratch_opts, run_database)
    end)

    run_databases
  end

  # Runs the bootstrap in a process that is then shut down, the way a run ends, and returns the
  # databases it created once the server has ended their sessions. Shut down rather than left
  # to return: an exit :normal doesn't take the linked held connections down. The config is put
  # back for the next run.
  defp run_in_ended_process!(scratch, scratch_opts) do
    test_pid = self()

    run_pid =
      spawn(fn ->
        send(test_pid, {:run_databases, run!()})
        Process.sleep(:infinity)
      end)

    assert_receive {:run_databases, run_databases}, 10_000

    Enum.each(run_databases, fn {_database, run_database} ->
      drop_database_on_exit(scratch_opts, run_database)
    end)

    Process.exit(run_pid, :shutdown)

    ended_databases = Map.values(run_databases)

    wait_until(fn -> Enum.all?(ended_databases, &(session_count(scratch, &1) == 0)) end, 5_000)

    Application.put_env(:hologram, :database, database: scratch_opts[:database])

    run_databases
  end

  defp session_count(scratch, database) do
    statement = "SELECT count(*) FROM pg_catalog.pg_stat_activity WHERE datname = $1"

    %{rows: [[count]]} = Postgrex.query!(scratch, statement, [database])

    count
  end

  # The resolved options and a maintenance connection, as what creates a run's databases has them.
  defp start_maintenance do
    database_opts =
      :hologram
      |> Application.get_env(:database, [])
      |> Config.resolve!(:test)

    {:ok, maintenance_pid} =
      database_opts
      |> Config.postgrex_opts()
      |> Keyword.put(:database, "postgres")
      |> Connection.start()

    {maintenance_pid, database_opts}
  end

  # A TCP proxy in front of the given server that forwards the first connection it accepts and
  # closes every later one at once, the way a server that stops taking connections would.
  # Returns the port it listens on.
  defp start_first_connection_only_proxy(upstream_opts) do
    {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false])
    {:ok, port} = :inet.port(listen_socket)

    spawn_link(fn ->
      {:ok, client_socket} = :gen_tcp.accept(listen_socket)

      forwarder = spawn_link(fn -> forward_connection(client_socket, upstream_opts, 0) end)

      :ok = :gen_tcp.controlling_process(client_socket, forwarder)
      send(forwarder, :socket_handed_over)

      close_connections(listen_socket)
    end)

    port
  end

  # A TCP proxy in front of the given server that holds the first connection it accepts for
  # the given time before forwarding it, the way a server just started answers its first
  # connection, and forwards later ones at once. Sends the calling process
  # :proxy_connection_accepted for each connection it accepts. Returns the port it listens on.
  defp start_slow_first_connection_proxy(upstream_opts, delay_ms) do
    {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false])
    {:ok, port} = :inet.port(listen_socket)
    test_pid = self()

    spawn_link(fn -> accept_connections(listen_socket, upstream_opts, delay_ms, test_pid) end)

    port
  end

  # The values the digest of the sync tokens is taken over, without the database's oid.
  defp sync_tokens_without_oid do
    statement = """
    SELECT
      (SELECT "value"::text FROM "hologram_system"."sync_token_renewed_on_write_loss"),
      (SELECT "value"::text FROM "hologram_system"."sync_token_renewed_on_dump_restore"),
      pg_catalog.pg_relation_filenode('"hologram_system"."oplog"'::pg_catalog.regclass)
    """

    [sync_tokens] = Gateway.query!(statement).rows

    sync_tokens
  end

  describe "connection_opts/2" do
    test "names the database, and waits for a slow server" do
      database_opts = Config.resolve!([database: "my_db", port: 6543], :test)
      opts = connection_opts(database_opts, "other_db")

      assert opts[:database] == "other_db"
      assert opts[:port] == database_opts[:port]
      assert opts[:handshake_timeout] == :infinity
      assert opts[:ping_timeout] == :infinity
    end
  end

  describe "create_slot!/4" do
    setup %{scratch_opts: scratch_opts} do
      base = scratch_opts[:database]
      template = template_database_name(base, "0123abcd")
      {maintenance_pid, database_opts} = start_maintenance()

      drop_database_on_exit(scratch_opts, template)
      create_template!(maintenance_pid, database_opts, template, base)

      %{
        base: base,
        database_opts: database_opts,
        maintenance_pid: maintenance_pid,
        template: template
      }
    end

    test "creates a marked copy with sync tokens of its own, held by the connection it returns",
         %{
           base: base,
           database_opts: database_opts,
           maintenance_pid: maintenance_pid,
           scratch: scratch,
           scratch_opts: scratch_opts,
           template: template
         } do
      slots = Enum.map([1, 2], &slot_database_name(base, "0123abcd", &1))

      hold_pids =
        Enum.map(slots, fn slot ->
          drop_database_on_exit(scratch_opts, slot)
          create_slot!(maintenance_pid, database_opts, slot, template)
        end)

      for {slot, hold_pid} <- Enum.zip(slots, hold_pids) do
        assert database_comment(scratch, slot) == mark()
        assert Connection.query!(hold_pid, "SELECT current_database()").rows == [[slot]]
        assert session_count(scratch, slot) == 1
      end

      sync_tokens_digests =
        Enum.map(
          [template | slots],
          &in_database(scratch_opts, &1, fn -> Oplog.sync_tokens_digest() end)
        )

      assert Enum.all?(sync_tokens_digests)
      assert Enum.uniq(sync_tokens_digests) == sync_tokens_digests

      # The copies take over every value but the oid, so it alone tells the digests apart.
      sync_tokens =
        Enum.map([template | slots], fn database ->
          in_database(scratch_opts, database, &sync_tokens_without_oid/0)
        end)

      assert [shared_sync_tokens] = Enum.uniq(sync_tokens)
      assert Enum.all?(shared_sync_tokens)

      registries =
        Enum.map([template | slots], fn database ->
          in_database(scratch_opts, database, fn -> SchemaReconciler.registry() end)
        end)

      assert [registry] = Enum.uniq(registries)
      refute Enum.empty?(registry)
    end

    test "creates a copy that keeps its digest of the sync tokens when it's renamed", %{
      base: base,
      database_opts: database_opts,
      maintenance_pid: maintenance_pid,
      scratch: scratch,
      scratch_opts: scratch_opts,
      template: template
    } do
      slot = slot_database_name(base, "0123abcd", 1)
      renamed_slot = slot_database_name(base, "0123abcd", 2)

      drop_database_on_exit(scratch_opts, slot)
      drop_database_on_exit(scratch_opts, renamed_slot)

      hold_pid = create_slot!(maintenance_pid, database_opts, slot, template)
      sync_tokens_digest = in_database(scratch_opts, slot, &Oplog.sync_tokens_digest/0)

      # Unmarked, so no other run's sweep drops it once nothing is connected to it.
      Postgrex.query!(
        scratch,
        "COMMENT ON DATABASE #{Mapper.quote_identifier(slot)} IS NULL",
        []
      )

      # A database anyone is connected to can't be renamed.
      Connection.stop(hold_pid)
      wait_until(fn -> session_count(scratch, slot) == 0 end, 5_000)

      Postgrex.query!(
        scratch,
        "ALTER DATABASE #{Mapper.quote_identifier(slot)} " <>
          "RENAME TO #{Mapper.quote_identifier(renamed_slot)}",
        []
      )

      assert in_database(scratch_opts, renamed_slot, &Oplog.sync_tokens_digest/0) ==
               sync_tokens_digest
    end

    test "drops the copy when it can't be finished", %{
      base: base,
      database_opts: database_opts,
      maintenance_pid: maintenance_pid,
      scratch: scratch,
      scratch_opts: scratch_opts,
      template: template
    } do
      slot = slot_database_name(base, "0123abcd", 1)
      drop_database_on_exit(scratch_opts, slot)

      # The maintenance connection is open already, and the copy's own doesn't get through.
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false])
      {:ok, port} = :inet.port(listen_socket)
      spawn_link(fn -> close_connections(listen_socket) end)

      unreachable_opts = Keyword.put(database_opts, :port, port)

      log =
        capture_log(fn ->
          assert_raise DBConnection.ConnectionError, fn ->
            create_slot!(maintenance_pid, unreachable_opts, slot, template)
          end
        end)

      assert log =~ "failed to connect to Postgres"
      refute database_exists?(scratch, slot)
    end
  end

  describe "create_template!/4" do
    test "creates a database with the model's schema and no session left", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      template = template_database_name(scratch_opts[:database], "0123abcd")
      {maintenance_pid, database_opts} = start_maintenance()
      drop_database_on_exit(scratch_opts, template)

      assert create_template!(maintenance_pid, database_opts, template, scratch_opts[:database]) ==
               :ok

      wait_until(fn -> session_count(scratch, template) == 0 end)

      in_database(scratch_opts, template, fn ->
        context = DB.reconciliation_context()

        assert %{ops: [], status: :managed} = SchemaReconciler.reconcile(context)
      end)
    end

    test "drops the template when its schema can't be built", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      template = template_database_name(scratch_opts[:database], "0123abcd")
      {maintenance_pid, database_opts} = start_maintenance()
      drop_database_on_exit(scratch_opts, template)

      # No connection can be opened with it, so the schema's build fails.
      wrong_opts = Keyword.put(database_opts, :user, "hologram_missing_role")

      capture_log(fn ->
        assert_raise Postgrex.Error, fn ->
          create_template!(maintenance_pid, wrong_opts, template, scratch_opts[:database])
        end
      end)

      refute database_exists?(scratch, template)
    end
  end

  describe "drop_copies!/1" do
    test "drops the run's template, slots and sandbox database only", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      database = scratch_opts[:database]

      # Random, since the copies of every database with the id are dropped, other runs' tests' too.
      [run_id, other_run_id] =
        for _n <- 1..2 do
          4
          |> :crypto.strong_rand_bytes()
          |> Base.encode16(case: :lower)
        end

      run_database = database <> "_run_" <> run_id
      run = %{database: database, run_database: run_database, run_id: run_id}

      copies = for suffix <- ["sb", "s1", "s12", "t"], do: run_database <> "_" <> suffix
      [sandbox_database | _slots_and_template] = copies

      others = [
        run_database,
        run_database <> "_s1x",
        database <> "_run_" <> other_run_id <> "_t"
      ]

      for other <- copies ++ others do
        drop_database_on_exit(scratch_opts, other)
        create_database(scratch, other)
      end

      session =
        start_supervised!({Postgrex, Keyword.put(scratch_opts, :database, sandbox_database)},
          id: :session
        )

      Postgrex.query!(session, "SELECT 1", [])

      capture_log(fn ->
        assert drop_copies!(run) == :ok

        # The session's connection logs that it was ended.
        stop_supervised!(:session)
      end)

      assert Enum.filter(copies ++ others, &database_exists?(scratch, &1)) == others
    end
  end

  describe "empty_slot!/1" do
    setup %{scratch_opts: scratch_opts} do
      base = scratch_opts[:database]
      template = template_database_name(base, "0123abcd")
      slot = slot_database_name(base, "0123abcd", 1)
      {maintenance_pid, database_opts} = start_maintenance()

      drop_database_on_exit(scratch_opts, template)
      drop_database_on_exit(scratch_opts, slot)

      create_template!(maintenance_pid, database_opts, template, base)

      %{
        hold_pid: create_slot!(maintenance_pid, database_opts, slot, template),
        slot: slot
      }
    end

    test "deletes every row, whatever keys restrict it, and the log", %{
      hold_pid: hold_pid,
      scratch_opts: scratch_opts,
      slot: slot
    } do
      initial_counts = in_database(scratch_opts, slot, &row_counts/0)

      in_database(scratch_opts, slot, fn ->
        user =
          %{email: "user@example.com"}
          |> Module14.new()
          |> DB.create!()

        channel =
          %{name: "general"}
          |> Module37.new()
          |> DB.create!()

        # A to-one key, and the two keys of a join table.
        %{channel_id: channel.id, pinned: false}
        |> Module38.new()
        |> DB.create!()

        member =
          %{c: "x"}
          |> Module2.new()
          |> DB.create!()

        :ok = EntityOperations.add_relationship(Module37, channel.id, :members, member.id)

        project = DB.create!(PolicyModule1.new())
        Auth.grant_role(user, :viewer, project, trust: true)

        Job.create!(Module1, [], trust: true)

        Gateway.transaction(fn ->
          Record.claim!(
            UUID.uuid4(),
            1,
            Entity.generate_id(),
            nil,
            "0123456789abcdef0123456789abcdef"
          )
        end)
      end)

      filled = in_database(scratch_opts, slot, &row_counts/0)

      filled_tables =
        for {table, count} <- filled, count > Map.fetch!(initial_counts, table), do: table

      data_tables = [
        "hologram_data.#{Mapper.table_name(RoleGrant)}",
        "hologram_data.#{Mapper.table_name(Module1)}",
        "hologram_data.#{Mapper.table_name(Module14)}",
        "hologram_data.#{Mapper.table_name(Module2)}",
        "hologram_data.#{Mapper.table_name(Module37)}",
        "hologram_data.#{hd(Mapper.join_tables(Module37)).name}",
        "hologram_data.#{Mapper.table_name(Module38)}",
        "hologram_data.#{Mapper.table_name(PolicyModule1)}"
      ]

      assert Enum.sort(filled_tables) ==
               Enum.sort(["hologram_system.oplog", "hologram_system.write_batch" | data_tables])

      assert empty_slot!(hold_pid) == :ok

      assert in_database(scratch_opts, slot, &row_counts/0) == initial_counts
    end

    test "gives the database sync tokens of its own again", %{
      hold_pid: hold_pid,
      scratch_opts: scratch_opts,
      slot: slot
    } do
      sync_tokens_digest = in_database(scratch_opts, slot, &Oplog.sync_tokens_digest/0)

      empty_slot!(hold_pid)

      new_sync_tokens_digest = in_database(scratch_opts, slot, &Oplog.sync_tokens_digest/0)

      assert new_sync_tokens_digest
      assert new_sync_tokens_digest != sync_tokens_digest
    end

    test "leaves the schema and its record alone", %{
      hold_pid: hold_pid,
      scratch_opts: scratch_opts,
      slot: slot
    } do
      empty_slot!(hold_pid)

      in_database(scratch_opts, slot, fn ->
        context = DB.reconciliation_context()

        assert %{ops: [], status: :managed} = SchemaReconciler.reconcile(context)
      end)
    end

    test "ends the other sessions, an open transaction with them", %{
      hold_pid: hold_pid,
      scratch: scratch,
      scratch_opts: scratch_opts,
      slot: slot
    } do
      test_pid = self()

      capture_log(fn ->
        leftover =
          spawn(fn ->
            {:ok, connection} =
              scratch_opts
              |> Keyword.put(:database, slot)
              |> Postgrex.start_link()

            Postgrex.transaction(connection, fn conn ->
              Postgrex.query!(conn, ~s(LOCK TABLE "hologram_system"."oplog"), [])
              send(test_pid, :locked)
              Process.sleep(:infinity)
            end)
          end)

        assert_receive :locked, 5_000

        empty_slot!(hold_pid)

        Process.exit(leftover, :shutdown)
      end)

      wait_until(fn -> session_count(scratch, slot) == 1 end)
    end

    test "empties a database that has no rows", %{hold_pid: hold_pid} do
      assert empty_slot!(hold_pid) == :ok
      assert empty_slot!(hold_pid) == :ok
    end
  end

  describe "run/0" do
    setup :restore_ran

    test "returns nil when the bootstrap hasn't run", %{ran_key: ran_key} do
      :persistent_term.erase(ran_key)

      assert run() == nil
    end

    test "returns the configured database, the run's one and the run's id", %{
      scratch_opts: scratch_opts
    } do
      database = scratch_opts[:database]
      %{^database => run_database} = run_and_drop!(scratch_opts)

      assert %{database: ^database, run_database: ^run_database, run_id: run_id} = run()
      assert run_database == run_database_name(database, run_id)
    end
  end

  describe "run!/1" do
    test "leaves the tables of a run in progress alone", %{scratch_opts: scratch_opts} do
      run!()

      first_run_database = Config.connection_opts()[:database]
      drop_database_on_exit(scratch_opts, first_run_database)

      first_run_opts = Keyword.put(scratch_opts, :database, first_run_database)
      first_run = start_supervised!({Postgrex, first_run_opts}, id: :first_run)

      Postgrex.query!(first_run, ~s(CREATE SCHEMA IF NOT EXISTS "hologram_data"), [])
      Postgrex.query!(first_run, ~s{CREATE TABLE "hologram_data"."kept" ("id" integer)}, [])

      # A second run starts from the same config the first one did.
      Application.put_env(:hologram, :database, database: scratch_opts[:database])

      run!()

      drop_database_on_exit(scratch_opts, Config.connection_opts()[:database])

      %{rows: [[regclass]]} =
        Postgrex.query!(first_run, ~s[SELECT to_regclass('"hologram_data"."kept"')::text], [])

      assert regclass == "hologram_data.kept"
    end

    test "points the database config at a database of the run's own, named after the configured one",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      scratch_database = scratch_opts[:database]

      assert %{^scratch_database => run_database} = run_and_drop!(scratch_opts)

      assert String.starts_with?(run_database, scratch_database <> "_run_")
      assert database_exists?(scratch, run_database)

      run_connection =
        start_supervised!({Postgrex, Keyword.put(scratch_opts, :database, run_database)},
          id: :run_connection
        )

      assert hologram_schemas(run_connection) == []

      expected_opts =
        scratch_opts
        |> Keyword.put(:database, run_database)
        |> Enum.sort()

      assert Enum.sort(Config.connection_opts()) == expected_opts
    end

    test "gives each run databases of its own", %{scratch_opts: scratch_opts} do
      first_run_databases = run_and_drop!(scratch_opts)

      Application.put_env(:hologram, :database, database: scratch_opts[:database])

      second_run_databases = run_and_drop!(scratch_opts)

      assert first_run_databases[scratch_opts[:database]] !=
               second_run_databases[scratch_opts[:database]]
    end

    test "creates a database of the run's own for each given name", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      given_database = scratch_opts[:database] <> "_given"

      run_databases = run_and_drop!(scratch_opts, [given_database])

      prepared_databases =
        run_databases
        |> Map.keys()
        |> Enum.sort()

      assert prepared_databases == Enum.sort([scratch_opts[:database], given_database])

      assert String.starts_with?(run_databases[given_database], given_database <> "_run_")
      assert database_exists?(scratch, run_databases[given_database])
    end

    test "replaces the database a configured url names", %{scratch_opts: scratch_opts} do
      url =
        "postgres://#{scratch_opts[:username]}:#{scratch_opts[:password]}@" <>
          "#{scratch_opts[:hostname]}:#{scratch_opts[:port]}/#{scratch_opts[:database]}"

      Application.put_env(:hologram, :database, url: url)

      run_databases = run_and_drop!(scratch_opts)

      assert Config.connection_opts()[:database] == run_databases[scratch_opts[:database]]
    end

    test "leaves the configured database alone", %{scratch: scratch, scratch_opts: scratch_opts} do
      claim(scratch, @claim)

      run!()

      drop_database_on_exit(scratch_opts, Config.connection_opts()[:database])

      assert hologram_schemas(scratch) == ["hologram_data", "hologram_system"]
    end

    test "holds each run database with a connection that waits out a slow ping", %{
      scratch_opts: scratch_opts
    } do
      run_databases = run_and_drop!(scratch_opts)
      run_database = run_databases[scratch_opts[:database]]

      {:links, linked_pids} = Process.info(self(), :links)

      [held_connection] =
        Enum.filter(linked_pids, fn pid ->
          :proc_lib.get_label(pid) == {Postgrex.Protocol, run_database}
        end)

      {_state_name, state} = :sys.get_state(held_connection)

      assert state.protocol.ping_timeout == :infinity
    end

    test "marks the run's databases", %{scratch: scratch, scratch_opts: scratch_opts} do
      run_databases = run_and_drop!(scratch_opts, [scratch_opts[:database] <> "_given"])

      Enum.each(run_databases, fn {_database, run_database} ->
        assert database_comment(scratch, run_database) == mark()
      end)
    end

    test "drops a run database nothing is connected to", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      ended_run_databases = run_in_ended_process!(scratch, scratch_opts)

      run_and_drop!(scratch_opts)

      refute database_exists?(scratch, ended_run_databases[scratch_opts[:database]])
    end

    test "drops a template once the run database it names is gone", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      # Unmarked, so no other run's sweep drops it. The name shows that it's escaped in the comment.
      run_database = scratch_opts[:database] <> "_it's_run"
      template = scratch_opts[:database] <> "_template"
      {maintenance_pid, database_opts} = start_maintenance()

      create_database(scratch, run_database)
      drop_database_on_exit(scratch_opts, run_database)
      drop_database_on_exit(scratch_opts, template)

      create_template!(maintenance_pid, database_opts, template, run_database)
      wait_until(fn -> session_count(scratch, template) == 0 end)

      run_and_drop!(scratch_opts)

      assert database_exists?(scratch, template)

      drop_database(scratch, run_database)
      Application.put_env(:hologram, :database, database: scratch_opts[:database])

      run_and_drop!(scratch_opts)

      refute database_exists?(scratch, template)
    end

    test "drops a template along with the run database it names", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      ended_run_databases = run_in_ended_process!(scratch, scratch_opts)
      run_database = ended_run_databases[scratch_opts[:database]]
      template = run_database <> "_t"
      {maintenance_pid, database_opts} = start_maintenance()

      drop_database_on_exit(scratch_opts, template)

      create_template!(maintenance_pid, database_opts, template, run_database)
      wait_until(fn -> session_count(scratch, template) == 0 end)

      run_and_drop!(scratch_opts)

      refute database_exists?(scratch, run_database)
      refute database_exists?(scratch, template)
    end

    test "drops the shadow verifier's database named after a run database it drops", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      ended_run_databases = run_in_ended_process!(scratch, scratch_opts)

      shadow_database =
        Mapper.fit_identifier([ended_run_databases[scratch_opts[:database]]], [], "shadow")

      create_database(scratch, shadow_database)
      drop_database_on_exit(scratch_opts, shadow_database)

      run_and_drop!(scratch_opts)

      refute database_exists?(scratch, shadow_database)
    end

    test "leaves a run database a run is connected to alone, without waiting on it", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      first_run_databases = run_and_drop!(scratch_opts)

      Application.put_env(:hologram, :database, database: scratch_opts[:database])

      {elapsed_us, _run_databases} = :timer.tc(fn -> run_and_drop!(scratch_opts) end)

      assert database_exists?(scratch, first_run_databases[scratch_opts[:database]])

      # Dropping a database someone is connected to fails only after the server has waited 5 s
      # for its sessions to end, so a run that tried would take longer than that.
      assert elapsed_us < 5_000_000
    end

    test "drops a run database whose connection failed", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      run_database_prefix = scratch_opts[:database] <> "_run_"
      maintenance_opts = Keyword.put(scratch_opts, :database, "postgres")

      # The run database's name is random, so should it be left behind, it's found by prefix.
      on_exit(fn ->
        {:ok, connection} = Postgrex.start_link(maintenance_opts)

        %{rows: rows} =
          Postgrex.query!(
            connection,
            "SELECT datname FROM pg_catalog.pg_database WHERE starts_with(datname, $1)",
            [run_database_prefix]
          )

        Enum.each(rows, fn [database] ->
          quoted_database = Mapper.quote_identifier(database)

          Postgrex.query!(
            connection,
            "DROP DATABASE IF EXISTS #{quoted_database} WITH (FORCE)",
            []
          )
        end)

        GenServer.stop(connection)
      end)

      # The maintenance connection gets through, the run database's own connection doesn't.
      proxy_port = start_first_connection_only_proxy(scratch_opts)

      Application.put_env(:hologram, :database,
        database: scratch_opts[:database],
        port: proxy_port
      )

      log =
        capture_log(fn ->
          assert_raise DBConnection.ConnectionError, fn -> run!() end
        end)

      assert log =~ "failed to connect to Postgres"

      statement = "SELECT datname FROM pg_catalog.pg_database WHERE starts_with(datname, $1)"

      assert Postgrex.query!(scratch, statement, [run_database_prefix]).rows == []
    end

    test "leaves a database without the mark alone", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      unmarked_database = scratch_opts[:database] <> "_unmarked"

      create_database(scratch, unmarked_database)
      drop_database_on_exit(scratch_opts, unmarked_database)

      run_and_drop!(scratch_opts)

      assert database_exists?(scratch, unmarked_database)
    end

    test "waits for a server slow to answer its first connection", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      # DBConnection's pool drops a request queued for a connection still opening about 6 s
      # after the pool starts (the third poll of its default 2 s queue interval), so a shorter
      # hold would not tell a connection that waits from one that gives up.
      proxy_port = start_slow_first_connection_proxy(scratch_opts, 8_000)

      Application.put_env(:hologram, :database,
        database: scratch_opts[:database],
        port: proxy_port
      )

      run_databases = run_and_drop!(scratch_opts)

      # One connection to the maintenance database, one held to the run's database.
      assert_received :proxy_connection_accepted
      assert_received :proxy_connection_accepted
      refute_received :proxy_connection_accepted

      assert database_exists?(scratch, run_databases[scratch_opts[:database]])
    end

    test "refuses to run outside the test env" do
      System.put_env("HOLOGRAM_ENV", "dev")

      expected_msg =
        "Hologram.Test.DatabaseBootstrap.run!/1 creates and drops databases and points " <>
          "the database config at them, so it runs in the test env only - the current env " <>
          "is :dev. When neither HOLOGRAM_ENV nor MIX_ENV is set, the test env " <>
          "is recognized by the running ExUnit server, so call run!/1 after ExUnit.start()."

      assert_error RuntimeError, expected_msg, fn -> run!() end
    end
  end

  describe "TLS" do
    test "run!/1 reaches the server through TLS when the config sets ssl, checking its certificate",
         %{scratch_opts: scratch_opts} do
      proxy = start_supervised!(TLSProxy)
      ssl = [ca_cert_path: TLSProxy.ca_cert_path(proxy), mode: :verify_full]

      Application.put_env(:hologram, :database,
        database: scratch_opts[:database],
        port: TLSProxy.port(proxy),
        ssl: ssl
      )

      run_and_drop!(scratch_opts)

      # One connection to the maintenance database, one held to the run's database.
      assert TLSProxy.tls_sessions(proxy) == 2
      assert TLSProxy.plain_sessions(proxy) == 0

      assert Application.get_env(:hologram, :database)[:ssl] == ssl
    end

    test "run!/1 presents the client certificate the config sets", %{scratch_opts: scratch_opts} do
      proxy = start_supervised!({TLSProxy, client_cert: true})

      ssl =
        [ca_cert_path: TLSProxy.ca_cert_path(proxy), mode: :verify_full] ++
          TLSProxy.client_cert_paths(proxy)

      Application.put_env(:hologram, :database,
        database: scratch_opts[:database],
        port: TLSProxy.port(proxy),
        ssl: ssl
      )

      run_and_drop!(scratch_opts)

      assert TLSProxy.client_cert_sessions(proxy) == 2
    end

    test "a held connection reaches the server through TLS when the config sets ssl", %{
      scratch_opts: scratch_opts
    } do
      proxy = start_supervised!(TLSProxy)

      Application.put_env(:hologram, :database,
        database: scratch_opts[:database],
        ssl: [ca_cert_path: TLSProxy.ca_cert_path(proxy), mode: :verify_full]
      )

      start_supervised!(
        Supervisor.child_spec(
          {Listener, port: TLSProxy.port(proxy), sync_connect: true},
          restart: :temporary
        )
      )

      assert TLSProxy.tls_sessions(proxy) == 1
      assert TLSProxy.plain_sessions(proxy) == 0
    end

    test "run!/1 under mode :verify_ca accepts a certificate for another host", %{
      scratch_opts: scratch_opts
    } do
      proxy = start_supervised!({TLSProxy, cert: :other_host})

      Application.put_env(:hologram, :database,
        database: scratch_opts[:database],
        port: TLSProxy.port(proxy),
        ssl: [ca_cert_path: TLSProxy.ca_cert_path(proxy), mode: :verify_ca]
      )

      run_and_drop!(scratch_opts)

      assert TLSProxy.tls_sessions(proxy) == 2
    end

    test "run!/1 under mode :verify_ca accepts a certificate with no subjectAltName", %{
      scratch_opts: scratch_opts
    } do
      proxy = start_supervised!({TLSProxy, cert: :common_name_only})

      Application.put_env(:hologram, :database,
        database: scratch_opts[:database],
        port: TLSProxy.port(proxy),
        ssl: [ca_cert_path: TLSProxy.ca_cert_path(proxy), mode: :verify_ca]
      )

      run_and_drop!(scratch_opts)

      assert TLSProxy.tls_sessions(proxy) == 2
    end

    test "mode :verify_ca refuses a certificate its CA didn't sign" do
      proxy = start_supervised!(TLSProxy)
      other_proxy = start_supervised!(TLSProxy, id: :other_proxy)

      capture_log(fn ->
        assert {:error, %DBConnection.ConnectionError{message: message}} =
                 connect_through(proxy, :verify_ca, TLSProxy.ca_cert_path(other_proxy))

        assert message =~ "Unknown CA"
      end)
    end

    test "mode :verify_full refuses a certificate for another host" do
      proxy = start_supervised!({TLSProxy, cert: :other_host})

      capture_log(fn ->
        assert {:error, %DBConnection.ConnectionError{message: message}} =
                 connect_through(proxy, :verify_full, TLSProxy.ca_cert_path(proxy))

        assert message =~ "hostname_check_failed"
      end)
    end

    test "mode :verify_full refuses a certificate with no subjectAltName for another host" do
      proxy = start_supervised!({TLSProxy, cert: :common_name_only})

      capture_log(fn ->
        assert {:error, %DBConnection.ConnectionError{message: message}} =
                 connect_through(proxy, :verify_full, TLSProxy.ca_cert_path(proxy))

        assert message =~ "hostname_check_failed"
      end)
    end
  end

  describe "run_once!/0" do
    setup :restore_ran

    test "creates the run's database when the app declares entities and this VM has none yet",
         %{ran_key: ran_key, scratch: scratch, scratch_opts: scratch_opts} do
      :persistent_term.erase(ran_key)

      assert run_once!() == :ok

      run_database = Config.connection_opts()[:database]
      drop_database_on_exit(scratch_opts, run_database)

      assert String.starts_with?(run_database, scratch_opts[:database] <> "_run_")
      assert database_exists?(scratch, run_database)
    end

    test "keeps the run's databases when this VM made them already", %{scratch_opts: scratch_opts} do
      run_and_drop!(scratch_opts)
      Application.put_env(:hologram, :database, database: scratch_opts[:database])

      assert run_once!() == :ok

      assert Application.get_env(:hologram, :database) == [database: scratch_opts[:database]]
    end

    test "drops the copies of the run's database when this VM made it already", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      run_and_drop!(scratch_opts)
      %{database: database, run_id: run_id} = run()
      template = template_database_name(database, run_id)
      drop_database_on_exit(scratch_opts, template)
      create_database(scratch, template)

      assert run_once!() == :ok

      refute database_exists?(scratch, template)
    end

    test "creates no database when the app declares no entities", %{
      ran_key: ran_key,
      scratch_opts: scratch_opts
    } do
      :persistent_term.erase(ran_key)
      Model.put_facts([], [], nil)
      on_exit(&Model.reset_caches/0)

      assert run_once!() == :ok

      assert Application.get_env(:hologram, :database) == [database: scratch_opts[:database]]
    end

    test "refuses to run outside the test env, naming setup/0", %{ran_key: ran_key} do
      :persistent_term.erase(ran_key)
      System.put_env("HOLOGRAM_ENV", "dev")

      expected_msg =
        "Hologram.Test.setup/0 gives an app with entity types a database of its own for the " <>
          "test run, which it creates and points the database config at, so it runs in the " <>
          "test env only - the current env is :dev. When neither HOLOGRAM_ENV nor MIX_ENV is " <>
          "set, the test env is recognized by the running ExUnit server, so call setup/0 " <>
          "after ExUnit.start()."

      assert_error RuntimeError, expected_msg, fn -> run_once!() end
    end
  end

  describe "sandbox_database_name/2" do
    test "names the sandbox database after the configured database and the run" do
      assert sandbox_database_name("my_app_test", "0123abcd") == "my_app_test_run_0123abcd_sb"
    end

    test "keeps the run's id of a name that has to be cut" do
      name =
        "a"
        |> String.duplicate(63)
        |> sandbox_database_name("0123abcd")

      assert byte_size(name) == 63
      assert String.ends_with?(name, "_run_0123abcd_sb")
    end
  end

  describe "slot_database_name/3" do
    test "names the slot after the configured database and the run" do
      assert slot_database_name("my_app_test", "0123abcd", 12) == "my_app_test_run_0123abcd_s12"
    end

    test "keeps the run's id and the slot's number of a name that has to be cut" do
      name =
        "a"
        |> String.duplicate(63)
        |> slot_database_name("0123abcd", 12)

      assert byte_size(name) == 63
      assert String.ends_with?(name, "_run_0123abcd_s12")
    end
  end

  describe "template_database_name/2" do
    test "names the template after the configured database and the run" do
      assert template_database_name("my_app_test", "0123abcd") == "my_app_test_run_0123abcd_t"
    end

    test "keeps the run's id of a name that has to be cut" do
      name =
        "a"
        |> String.duplicate(63)
        |> template_database_name("0123abcd")

      assert byte_size(name) == 63
      assert String.ends_with?(name, "_run_0123abcd_t")
    end
  end
end
