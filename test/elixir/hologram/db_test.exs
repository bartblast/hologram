defmodule Hologram.DBTest do
  # async: false - the boot-mechanism tests flip the HOLOGRAM_ENV env var, which is global.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.DB

  import Hologram.Query,
    only: [
      add_relationship: 3,
      decrement: 3,
      filter: 2,
      include: 2,
      increment: 3,
      one: 1,
      put_attribute: 3
    ]

  import Hologram.Test, only: [as_user: 2]

  alias Hologram.AccessDeniedError
  alias Hologram.Auth.Context
  alias Hologram.Auth.RoleGrant
  alias Hologram.DatabaseError
  alias Hologram.DB.Config
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.IndexPlan
  alias Hologram.DB.Instance
  alias Hologram.DB.Introspection
  alias Hologram.DB.Mapper
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.Schema
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Entity.NotIncluded
  alias Hologram.Entity.Validator
  alias Hologram.Migrator.Dev
  alias Hologram.MisuseError
  alias Hologram.Query
  alias Hologram.Reflection
  alias Hologram.Sync.FinalSeq
  alias Hologram.Test.ClosingTCP
  alias Hologram.Test.CountingListener
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module10
  alias Hologram.Test.Fixtures.Entity.Module13
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module19
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module26
  alias Hologram.Test.Fixtures.Entity.Module27
  alias Hologram.Test.Fixtures.Entity.Module29
  alias Hologram.Test.Fixtures.Entity.Module3
  alias Hologram.Test.Fixtures.Entity.Module32
  alias Hologram.Test.Fixtures.Entity.Module33
  alias Hologram.Test.Fixtures.Entity.Module53
  alias Hologram.Test.Fixtures.Entity.Module54
  alias Hologram.Test.Fixtures.Entity.Module59
  alias Hologram.Test.Fixtures.Job.Module1, as: JobModule1
  alias Hologram.Test.Fixtures.Policy.Module1, as: PolicyModule1
  alias Hologram.Test.TCPProxy
  alias Hologram.Test.TLSProxy
  alias Hologram.WriteError

  @rendering_sql_msg "DB.sql can't run while a template or a derived function is being evaluated: its rows aren't entities, so nothing hides their server-only values. Run it in init/3 or a command and pass the template what it may show."

  @stale_data_model_msg "the code changed since the last compile that validated the data model - fix the compile error, if there is one, and save again"

  defp assert_user_delete_refused(user, fun) do
    assert_error MisuseError, Validator.user_delete_message(Module14), fn -> fun.() end

    assert read(Module14, user.id) != nil
  end

  defp create_user(email) do
    [email: email]
    |> Module14.new()
    |> create!()
  end

  # A message in a channel, read with the channel and the derived channel_name included.
  defp create_channel_message do
    put_derived_definitions([Module32, Module33])

    channel = create!(Module32.new(name: "general"))

    message =
      %{body: "before", channel_id: channel.id, position: 1}
      |> Module33.new()
      |> create!()

    Module33
    |> filter(id: ^message.id)
    |> one()
    |> include([channel, channel_name])
    |> read()
  end

  # A row the user may update as its editor and read only while it's public.
  defp create_public_row_for_editor(user) do
    row =
      %{priority: 5, public: true}
      |> PolicyModule1.new()
      |> create!()

    :ok = Hologram.Auth.grant_role(user, :editor, row)

    row
  end

  # Runs the function on a connection of its own rather than in the sandbox, so that its outermost
  # transaction is a real one, whose time limit the driver enforces by closing the connection.
  defp run_on_own_connection(fun) do
    connection = start_supervised!({Postgrex, Config.connection_opts(pool_size: 1)})

    Connection.with_connection(connection, fn ->
      # A transaction's time limit counts the wait for the connection, so a connect still in progress
      # would spend it.
      Connection.query!("SELECT 1")

      fun.()
    end)
  end

  # A connection the app opened itself, as it does to another database.
  defp start_app_connection do
    opts = Config.connection_opts(pool_size: 1)

    start_supervised!(Supervisor.child_spec({Postgrex, opts}, id: :app_connection))
  end

  # A server that answers every connection the way PostgreSQL does while it starts up: a FATAL
  # 57P03 in place of the authentication request. Returns its port.
  defp start_starting_up_server do
    {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false])
    {:ok, port} = :inet.port(listen_socket)

    fields =
      [{?S, "FATAL"}, {?V, "FATAL"}, {?C, "57P03"}, {?M, "the database system is starting up"}]
      |> Enum.map(fn {type, value} -> <<type, value::binary, 0>> end)
      |> IO.iodata_to_binary()

    error_response = <<?E, byte_size(fields) + 5::32, fields::binary, 0>>

    spawn_link(fn -> answer_starting_up(listen_socket, error_response) end)

    port
  end

  # A connection that goes away before it is answered - its caller killed mid-handshake - is
  # closed and the next one answered.
  defp answer_starting_up(listen_socket, error_response) do
    {:ok, socket} = :gen_tcp.accept(listen_socket)

    with {:ok, _startup_packet} <- :gen_tcp.recv(socket, 0) do
      :gen_tcp.send(socket, error_response)
    end

    :gen_tcp.close(socket)

    answer_starting_up(listen_socket, error_response)
  end

  # A pool behind a proxy that refuses connections until the test opens it, giving up on a checkout
  # and reconnecting within milliseconds rather than seconds. Each try to connect logs, so a test
  # starts it inside its log capture and stops it there with stop_unreachable_pool/0.
  defp start_unreachable_pool(proxy \\ start_supervised!(TCPProxy)) do
    port = TCPProxy.port(proxy)

    opts =
      Config.connection_opts(
        backoff_max: 50,
        backoff_min: 10,
        pool_size: 1,
        port: port,
        queue_interval: 20,
        queue_target: 10
      )

    start_supervised!(Supervisor.child_spec({Postgrex, opts}, id: :unreachable_pool))
  end

  defp stop_unreachable_pool, do: stop_supervised!(:unreachable_pool)

  # Stops a process waiting for the database, and returns once the probe connection it may have
  # been opening is gone too. The probe traps exits and finishes its connect before it goes, so it
  # would otherwise log after the test's capture ended. Suspended first, so it opens no other.
  defp stop_waiter(waiter) do
    :erlang.suspend_process(waiter)
    {:links, links} = Process.info(waiter, :links)

    refs = for pid <- [waiter | Enum.filter(links, &is_pid/1)], do: {pid, Process.monitor(pid)}

    Process.exit(waiter, :kill)

    for {pid, ref} <- refs do
      receive do
        {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
      end
    end
  end

  # Waits for the time limit of the transaction the calling process is in to pass and the driver to
  # close its connection, without sending anything on it.
  # Runs the test as in dev, with the given stored status of the dev database and a dev index plan
  # converged to that no mapping gives.
  defp put_dev_status(status) do
    System.put_env("HOLOGRAM_ENV", "dev")

    on_exit(fn ->
      System.delete_env("HOLOGRAM_ENV")
      :persistent_term.erase({Hologram.Migrator.Dev, :status})
    end)

    :persistent_term.put({Hologram.Migrator.Dev, :status}, status)
    :persistent_term.put({Hologram.Migrator.Dev, :plan}, :none)
  end

  defp wait_until_closed do
    {:transaction, connection, 1} = Process.get({Connection, :transaction})

    wait_until(fn -> DBConnection.status(connection) == :error end, 5_000)
  end

  # The boot steps wait before they touch the database: each is left waiting on a pool that
  # cannot reach it, and stopped there.
  defp assert_waits_for_database(run_boot_step) do
    log =
      capture_log(fn ->
        pool = start_unreachable_pool()

        {pid, monitor_ref} =
          spawn_monitor(fn -> Connection.with_connection(pool, run_boot_step) end)

        refute_receive {:DOWN, ^monitor_ref, :process, ^pid, _reason}, 1_000

        stop_waiter(pid)
        stop_unreachable_pool()
      end)

    # The configured database answers, so the wait is on the pool alone.
    assert log =~ "the database answers, but the pool has not connected to it yet"
  end

  describe "__using__/1" do
    test "imports the query and write stages, and aliases the modules the verbs live on" do
      {{:module, module, _binary, _result}, _bindings} =
        Code.eval_string("""
        defmodule Hologram.Test.Fixtures.DB.DataSurface do
          use Hologram.DB

          def query, do: filter(Hologram.Test.Fixtures.Entity.Module2, c: "abc")

          def write, do: put_attribute(Hologram.Test.Fixtures.Entity.Module2.new(), :c, "abc")

          def executor, do: DB.pool_name()

          def job_fields, do: Job.framework_field_names()
        end
        """)

      assert module.query() == %Query{
               entity: Module2,
               filter: [{:c, :==, "abc"}]
             }

      assert module.write().__meta__.attribute_ops == %{c: {:put, "abc"}}
      assert module.executor() == pool_name()

      assert module.job_fields() ==
               [
                 :actor,
                 :actor_id,
                 :actor_kind,
                 :attempt,
                 :ended_at,
                 :error,
                 :node,
                 :scheduled_at,
                 :started_at,
                 :status
               ]
    end

    test "refuses a call to an own function named like a reserved query word" do
      code = """
      defmodule Hologram.Test.Fixtures.DB.ReservedLocal do
        use Hologram.DB

        def run, do: most_common(1, 2)

        def most_common(a, b), do: {a, b}
      end
      """

      assert_error Hologram.CompileError,
                   "nofile:4: most_common/2 is reserved - if you meant the query word most_common, it works only in a migration's backfill: for now - if this is your own function, rename it",
                   fn -> Code.eval_string(code) end
    end

    test "refuses the same call from a nested module" do
      code = """
      defmodule Hologram.Test.Fixtures.DB.ReservedOuter do
        use Hologram.DB

        defmodule Inner do
          def run, do: inverse(1, 2)

          def inverse(a, b), do: {a, b}
        end
      end
      """

      assert_error Hologram.CompileError,
                   "nofile:5: inverse/2 is reserved for a query word Hologram doesn't have yet - if this is your own function, rename it",
                   fn -> Code.eval_string(code) end
    end

    test "refuses a call to an own function named like a reserved aggregate" do
      for name <- ["average", "sum"] do
        code = """
        defmodule Hologram.Test.Fixtures.DB.Reserved#{Macro.camelize(name)} do
          use Hologram.DB

          def run, do: #{name}(1, 2)

          def #{name}(a, b), do: {a, b}
        end
        """

        assert_error Hologram.CompileError,
                     "nofile:4: #{name}/2 is reserved for a query word Hologram doesn't have yet - if this is your own function, rename it",
                     fn -> Code.eval_string(code) end
      end
    end

    test "leaves an own function nothing calls unqualified" do
      {{:module, module, _binary, _result}, _bindings} =
        Code.eval_string("""
        defmodule Hologram.Test.Fixtures.DB.ReservedUncalled do
          use Hologram.DB

          def most_common(a, b), do: {a, b}
        end
        """)

      assert module.most_common(1, 2) == {1, 2}
    end

    test "leaves a function of the same name with another arity alone" do
      {{:module, module, _binary, _result}, _bindings} =
        Code.eval_string("""
        defmodule Hologram.Test.Fixtures.DB.ReservedOtherArity do
          use Hologram.DB

          def run, do: inverse(1)

          def inverse(a), do: {:inverse, a}
        end
        """)

      assert module.run() == {:inverse, 1}
    end
  end

  describe "init/1" do
    test "derives the mapping from the model cache" do
      mapping = mapping()

      on_exit(fn ->
        reset_model_caches()
        :persistent_term.put(mapping_key(), mapping)
      end)

      Model.put_facts([Module1], [], nil)

      init([])

      assert mapping() == Mapper.derive!([Module1], [])
    end

    # A vanished node's sessions would otherwise stay open on the server for hours, holding the row
    # locks of whatever job they were claiming.
    test "sets the keepalives and the user timeout of each pool connection" do
      statement =
        "SELECT current_setting('tcp_keepalives_idle'), current_setting('tcp_keepalives_interval'), current_setting('tcp_keepalives_count'), current_setting('tcp_user_timeout')"

      assert {:ok, %Postgrex.Result{rows: [["30", "10", "3", user_timeout]]}} =
               Connection.query(statement)

      # A platform without the user timeout keeps it at 0.
      assert user_timeout in ["0", "60000"]
    end

    test "applies the session settings as each pool connection connects" do
      {:ok,
       {_flags,
        [
          %{
            start:
              {_pool, :start_link,
               [{Hologram.DB.Protocol, %DBConnection.SensitiveData{data: opts}}]}
          }
        ]}} = init([])

      assert opts[:after_connect] ==
               {Hologram.DB, :apply_session_settings, [Instance.default()]}
    end

    test "opens the pool connections with the configured ssl" do
      {:ok,
       {_flags,
        [
          %{
            start:
              {_pool, :start_link,
               [{Hologram.DB.Protocol, %DBConnection.SensitiveData{data: opts}}]}
          }
        ]}} = init([])

      assert Keyword.fetch(opts, :ssl) == {:ok, false}
    end

    test "opens the pool connections with the ssl the config sets" do
      database_config = Application.get_env(:hologram, :database, [])

      Application.put_env(
        :hologram,
        :database,
        Keyword.put(database_config, :ssl, mode: :require)
      )

      on_exit(fn -> Application.put_env(:hologram, :database, database_config) end)

      {:ok,
       {_flags,
        [
          %{
            start:
              {_pool, :start_link,
               [{Hologram.DB.Protocol, %DBConnection.SensitiveData{data: opts}}]}
          }
        ]}} = init([])

      assert opts[:ssl] == [verify: :verify_none]
    end

    test "leaves the given after_connect in place" do
      after_connect = {IO, :inspect, []}

      {:ok,
       {_flags,
        [
          %{
            start:
              {_pool, :start_link,
               [{Hologram.DB.Protocol, %DBConnection.SensitiveData{data: opts}}]}
          }
        ]}} =
        init(after_connect: after_connect)

      assert opts[:after_connect] == after_connect
    end

    test "starts only the connection pool in test" do
      {:ok, {_flags, children}} = init([])

      assert Enum.map(children, & &1.id) == [DBConnection.ConnectionPool]
    end

    test "adds the dev migrations and local database rebuild boot steps in dev" do
      System.put_env("HOLOGRAM_ENV", "dev")
      on_exit(fn -> System.delete_env("HOLOGRAM_ENV") end)

      {:ok, {_flags, children}} = init([])

      assert Enum.map(children, & &1.id) == [
               DBConnection.ConnectionPool,
               :dev_migrations,
               :local_database_rebuild
             ]

      assert Enum.at(children, 1).start == {Hologram.Migrator.Dev, :boot, []}
    end

    test "starts only the connection pool in dev when told not to boot" do
      System.put_env("HOLOGRAM_ENV", "dev")
      on_exit(fn -> System.delete_env("HOLOGRAM_ENV") end)

      {:ok,
       {_flags,
        [
          %{
            start:
              {_pool, :start_link,
               [{Hologram.DB.Protocol, %DBConnection.SensitiveData{data: opts}}]}
          }
        ] = children}} =
        init(boot: false)

      assert Enum.map(children, & &1.id) == [DBConnection.ConnectionPool]
      refute Keyword.has_key?(opts, :boot)
    end

    test "derives no mapping when told not to boot" do
      mapping = :persistent_term.get(mapping_key())
      :persistent_term.put(mapping_key(), :not_derived)
      on_exit(fn -> :persistent_term.put(mapping_key(), mapping) end)

      {:ok, _spec} = init(boot: false)

      assert :persistent_term.get(mapping_key()) == :not_derived
    end

    test "keeps the default instance's doubt counter and its count" do
      counter = :persistent_term.get({FinalSeq, :doubts})
      doubts = FinalSeq.doubts()

      {:ok, _spec} = init(boot: false)

      assert :persistent_term.get({FinalSeq, :doubts}) == counter
      assert FinalSeq.doubts() == doubts
    end

    test "adds the migration apply and local database rebuild boot steps outside dev and test" do
      System.put_env("HOLOGRAM_ENV", "prod")
      on_exit(fn -> System.delete_env("HOLOGRAM_ENV") end)

      # Only dev and test carry default connection options - a prod resolve needs them
      # configured, though nothing connects here (init/1 only builds the child specs).
      database_config = Application.get_env(:hologram, :database, [])

      Application.put_env(:hologram, :database,
        database: "my_app_prod",
        host: "db.internal",
        password: "secret",
        user: "my_app"
      )

      on_exit(fn -> Application.put_env(:hologram, :database, database_config) end)

      {:ok, {_flags, children}} = init([])

      assert Enum.map(children, & &1.id) == [
               DBConnection.ConnectionPool,
               :migrations,
               :local_database_rebuild
             ]
    end
  end

  describe "mapping/0" do
    test "returns the mapping derived from the discovered entity types" do
      assert mapping() == Mapper.derive!(Reflection.list_entities(), Reflection.list_roles())
    end

    test "raises when the model is under a hold" do
      on_exit(&Model.release/0)

      Model.hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn -> mapping() end
    end
  end

  describe "migrate_at_boot/0" do
    test "waits for the database first" do
      assert_waits_for_database(&migrate_at_boot/0)
    end

    test "the dev boot step waits for the database first" do
      assert_waits_for_database(&Dev.boot/0)
    end
  end

  describe "pool_name/0" do
    test "names a running connection pool that executes queries" do
      assert Postgrex.query!(pool_name(), "SELECT 1", []).rows == [[1]]
    end
  end

  describe "put_boot_facts/0" do
    test "derives the mapping from the model cache" do
      mapping = mapping()

      on_exit(fn ->
        reset_model_caches()
        :persistent_term.put(mapping_key(), mapping)
      end)

      Model.put_facts([Module1], [], nil)

      assert put_boot_facts() == :ok

      assert mapping() == Mapper.derive!([Module1], [])
    end
  end

  describe "reconciliation_context/0" do
    test "carries the mapping, the model, guard facts, and Hologram version" do
      context = reconciliation_context()

      assert context.mapping == mapping()
      assert context.plan == IndexPlan.plan(mapping())
      assert context.model == Model.current()
      assert context.otp_app == "hologram"
      assert context.env == "test"
      assert context.hologram_version == Mix.Project.config()[:version]
    end
  end

  describe "apply_session_settings/1" do
    # A server that lacks a keepalive or a conversion setting would otherwise leave the pool without
    # a connection it could use - each one raising on connect, then trying again. The isolation level
    # is what the writes need, and every PostgreSQL takes it, so its refusal raises.
    test "warns about the keepalives and the conversions and raises for the isolation when the server refuses them" do
      connection = start_supervised!({Postgrex, Config.connection_opts(pool_size: 1)})
      Postgrex.query!(connection, "BEGIN", [])
      {:error, _error} = Postgrex.query(connection, "SELECT 1 / 0", [])

      log =
        capture_log(fn ->
          assert_raise DBConnection.ConnectionError,
                       ~r/^the database refused the session's isolation setting/,
                       fn -> apply_session_settings(connection) end
        end)

      assert log =~ "the database refused the session's keepalive settings"
      assert log =~ "the database refused the session's conversion settings"
    end
  end

  describe "await_database/1" do
    test "returns :ok when the database answers" do
      assert await_database(retry_interval_ms: 10) == :ok
    end

    test "waits while the database cannot be reached, and returns once it answers" do
      proxy = start_supervised!(TCPProxy)
      port = TCPProxy.port(proxy)

      log =
        capture_log(fn ->
          pool = start_unreachable_pool(proxy)

          task =
            Task.async(fn ->
              Connection.with_connection(pool, fn ->
                await_database(
                  connection_opts: Config.connection_opts(port: port),
                  retry_interval_ms: 20
                )
              end)
            end)

          refute Task.yield(task, 200)

          TCPProxy.open(proxy)

          assert Task.await(task) == :ok

          stop_unreachable_pool()
        end)

      assert log =~ "the database cannot be reached yet, trying again in 20 ms"
      assert log =~ "tcp recv (idle): closed"
    end

    test "waits while the database is starting up" do
      connection_opts = Config.connection_opts(port: start_starting_up_server())

      log =
        capture_log(fn ->
          pool = start_unreachable_pool()

          {pid, monitor_ref} =
            spawn_monitor(fn ->
              Connection.with_connection(pool, fn ->
                await_database(connection_opts: connection_opts, retry_interval_ms: 10)
              end)
            end)

          refute_receive {:DOWN, ^monitor_ref, :process, ^pid, _reason}, 1_000

          stop_waiter(pid)
          stop_unreachable_pool()
        end)

      assert log =~ "the database cannot be reached yet"
      assert log =~ "the database system is starting up"
    end

    # As a peer that resets the connection right after accepting it can make the probe fail.
    test "waits while the connections it probes with fail as they open" do
      peer = start_supervised!(CountingListener)

      connection_opts =
        Config.connection_opts(
          port: CountingListener.port(peer),
          socket_options: ClosingTCP.socket_options()
        )

      log =
        capture_log(fn ->
          pool = start_unreachable_pool()

          {pid, monitor_ref} =
            spawn_monitor(fn ->
              Connection.with_connection(pool, fn ->
                await_database(connection_opts: connection_opts, retry_interval_ms: 10)
              end)
            end)

          wait_until(fn -> CountingListener.accepted(peer) >= 2 end)

          refute_received {:DOWN, ^monitor_ref, :process, ^pid, _reason}

          stop_waiter(pid)
          stop_unreachable_pool()
        end)

      assert log =~ "the database cannot be reached yet"
      assert log =~ "tcp setopts: invalid argument - :einval"
    end

    # A server that is down and settings that are wrong look the same through the pool, and only
    # the first is worth waiting for.
    test "raises when the database cannot be connected to for a reason other than being away" do
      connection_opts = Config.connection_opts(database: "hologram_no_such_database")

      capture_log(fn ->
        pool = start_unreachable_pool()

        assert_raise Postgrex.Error, ~r/hologram_no_such_database/, fn ->
          Connection.with_connection(pool, fn ->
            await_database(connection_opts: connection_opts, retry_interval_ms: 10)
          end)
        end

        stop_unreachable_pool()
      end)
    end

    # A refused handshake is refused the same way on every try.
    test "raises when the server's certificate is signed by a CA it wasn't given" do
      proxy = start_supervised!(Supervisor.child_spec(TLSProxy, id: :proxy))
      other_proxy = start_supervised!(Supervisor.child_spec(TLSProxy, id: :other_proxy))

      connection_opts =
        Config.connection_opts(
          port: TLSProxy.port(proxy),
          ssl: [cacertfile: TLSProxy.ca_cert_path(other_proxy), verify: :verify_peer]
        )

      capture_log(fn ->
        pool = start_unreachable_pool()

        error =
          assert_raise DBConnection.ConnectionError, ~r/^ssl connect: .*:unknown_ca/s, fn ->
            Connection.with_connection(pool, fn ->
              await_database(connection_opts: connection_opts, retry_interval_ms: 10)
            end)
          end

        assert Exception.message(error) =~ "set ssl entry :ca_cert_path"

        stop_unreachable_pool()
      end)
    end

    test "raises, naming ca_cert_path, when the server's certificate is issued for another host" do
      proxy = start_supervised!({TLSProxy, cert: :other_host})

      connection_opts =
        Config.connection_opts(
          port: TLSProxy.port(proxy),
          ssl: [cacertfile: TLSProxy.ca_cert_path(proxy), verify: :verify_peer]
        )

      capture_log(fn ->
        pool = start_unreachable_pool()

        error =
          assert_raise DBConnection.ConnectionError, ~r/hostname_check_failed/, fn ->
            Connection.with_connection(pool, fn ->
              await_database(connection_opts: connection_opts, retry_interval_ms: 10)
            end)
          end

        assert Exception.message(error) =~ "set ssl entry :ca_cert_path"

        stop_unreachable_pool()
      end)
    end

    # Under TLS 1.3 the server refuses the client's certificate only after the connect returned.
    test "raises when the server refuses the client's certificate" do
      proxy = start_supervised!(Supervisor.child_spec({TLSProxy, client_cert: true}, id: :proxy))
      other_proxy = start_supervised!(Supervisor.child_spec(TLSProxy, id: :other_proxy))
      client_cert_paths = TLSProxy.client_cert_paths(other_proxy)

      connection_opts =
        Config.connection_opts(
          port: TLSProxy.port(proxy),
          ssl: [
            cacertfile: TLSProxy.ca_cert_path(proxy),
            certfile: client_cert_paths[:cert_path],
            keyfile: client_cert_paths[:key_path],
            verify: :verify_peer
          ]
        )

      capture_log(fn ->
        pool = start_unreachable_pool()

        error =
          assert_raise DBConnection.ConnectionError, ~r/^ssl recv .*:unknown_ca/s, fn ->
            Connection.with_connection(pool, fn ->
              await_database(connection_opts: connection_opts, retry_interval_ms: 10)
            end)
          end

        refute Exception.message(error) =~ "ca_cert_path"

        stop_unreachable_pool()
      end)
    end

    test "raises, naming ssl: false and ?sslmode=disable, when the server offers no encryption" do
      proxy = start_supervised!({TLSProxy, tls: false})

      connection_opts =
        Config.connection_opts(port: TLSProxy.port(proxy), ssl: [verify: :verify_none])

      capture_log(fn ->
        pool = start_unreachable_pool()

        error =
          assert_raise Postgrex.Error, fn ->
            Connection.with_connection(pool, fn ->
              await_database(connection_opts: connection_opts, retry_interval_ms: 10)
            end)
          end

        message = Exception.message(error)

        assert message =~ "ssl not available"
        assert message =~ "set ssl: false"
        assert message =~ "?sslmode=disable"

        stop_unreachable_pool()
      end)

      assert TLSProxy.refused_sessions(proxy) == 1
    end

    test "raises when the TLS options are refused" do
      proxy = start_supervised!(TLSProxy)
      cacertfile = Path.join(System.tmp_dir!(), "hologram_no_such_ca.pem")

      connection_opts =
        Config.connection_opts(
          port: TLSProxy.port(proxy),
          ssl: [cacertfile: cacertfile, verify: :verify_peer]
        )

      capture_log(fn ->
        pool = start_unreachable_pool()

        assert_raise DBConnection.ConnectionError, ~r/^ssl connect: .*:options/s, fn ->
          Connection.with_connection(pool, fn ->
            await_database(connection_opts: connection_opts, retry_interval_ms: 10)
          end)
        end

        stop_unreachable_pool()
      end)
    end

    test "names the reset when the database doesn't exist in dev" do
      System.put_env("HOLOGRAM_ENV", "dev")
      on_exit(fn -> System.delete_env("HOLOGRAM_ENV") end)

      connection_opts = Config.connection_opts(database: "hologram_no_such_database")

      expected_msg =
        ~s(database "hologram_no_such_database" does not exist - create it, or run ) <>
          "mix holo.db.reset to create it with Hologram's tables"

      capture_log(fn ->
        pool = start_unreachable_pool()

        assert_raise RuntimeError, expected_msg, fn ->
          Connection.with_connection(pool, fn ->
            await_database(connection_opts: connection_opts, retry_interval_ms: 10)
          end)
        end

        stop_unreachable_pool()
      end)
    end

    # Waiting is for a database that is away - one that answers with an error would answer the
    # same way on every try.
    test "raises an error other than a connection error" do
      connection = start_supervised!({Postgrex, Config.connection_opts(pool_size: 1)})
      Postgrex.query!(connection, "BEGIN", [])
      {:error, _error} = Postgrex.query(connection, "SELECT 1 / 0", [])

      assert_raise Postgrex.Error, ~r/current transaction is aborted/, fn ->
        Connection.with_connection(connection, fn -> await_database(retry_interval_ms: 10) end)
      end
    end
  end

  describe "create/1" do
    test "evaluates the claim under an acting user" do
      entity = Module1.new()

      expected_msg =
        ~s(not allowed to create Hologram.Test.Fixtures.Entity.Module1 "#{entity.id}")

      assert_error AccessDeniedError, expected_msg, fn ->
        as_user(Entity.generate_id(), fn -> create(entity) end)
      end
    end

    # Both shapes in one test: the first create binds {:ok, _} or the match fails, and the
    # second pins the violation travelling out through the gateway unchanged.
    test "returns the unique violation from the write itself" do
      {:ok, _entity} =
        %{slug: "x"}
        |> Module19.new()
        |> create()

      result =
        %{slug: "x"}
        |> Module19.new()
        |> create()

      assert result == {:error, %{slug: [:unique]}}
    end

    test "returns a value violation and a taken unique value in one map" do
      {:ok, _entity} =
        %{code: "gateway_taken", slug: "gateway_a"}
        |> Module19.new()
        |> create()

      assert create(Module19.new(code: "gateway_taken", slug: 123)) ==
               {:error, %{code: [:unique], slug: [type: :string]}}
    end

    test "writes the links recorded on the entity" do
      target = create!(Module2.new(c: "linked"))
      reference = create!(Module1.new())

      entity =
        [c_id: reference.id]
        |> Module3.new()
        |> add_relationship(:a, target)

      assert {:ok, created} = create(entity)
      assert created.__meta__.relationship_ops == %{}

      assert %Module3{a: [%Module2{c: "linked"}]} =
               Module3
               |> filter(id: ^entity.id)
               |> one()
               |> include([a])
               |> read()
    end

    test "raises DatabaseError for a recorded link whose target has no row, writing nothing" do
      reference = create!(Module1.new())

      entity =
        [c_id: reference.id]
        |> Module3.new()
        |> add_relationship(:a, Entity.generate_id())

      error = assert_raise DatabaseError, fn -> create(entity) end

      assert error.code == :foreign_key_violation
      assert read(Module3, entity.id) == nil
    end

    test "returns a missing reference target, writing no recorded link" do
      target = create!(Module2.new(c: "unlinked"))

      entity =
        [c_id: Entity.generate_id()]
        |> Module3.new()
        |> add_relationship(:a, target)

      assert create(entity) == {:error, %{c_id: [:not_found]}}
      assert read(Module3, entity.id) == nil
      assert EntityOperations.related_rows(Module3, entity.id, :a) == []
    end

    test "returns every missing reference target" do
      assert create(Module3.new(b_id: Entity.generate_id(), c_id: Entity.generate_id())) ==
               {:error, %{b_id: [:not_found], c_id: [:not_found]}}
    end

    test "rejects role grants" do
      expected_msg = "role grants are written only through grant_role/revoke_role"

      assert_error MisuseError, expected_msg, fn -> create(%RoleGrant{}) end
    end

    test "rejects jobs" do
      expected_msg =
        "Hologram.Test.Fixtures.Job.Module1 is a job type - create it through Job.create/2, which records who enqueued it so the worker can run it as them after the transaction commits"

      assert_error MisuseError, expected_msg, fn -> create(JobModule1.new()) end
    end

    test "returns the server-only default it wrote outside a render" do
      entity =
        %{label: "a"}
        |> Module59.new()
        |> Entity.strip_server_only()

      assert {:ok, %{token: "token-default"}} = create(entity)
    end

    test "returns the placeholder for a server-only default it wrote in a render" do
      entity =
        %{label: "a"}
        |> Module59.new()
        |> Entity.strip_server_only()

      {:ok, created_entity} = Context.in_render(fn -> create(entity) end)

      assert Entity.server_only?(created_entity.token)
      assert created_entity.created_at
      assert read(Module59, entity.id).token == "token-default"
    end

    test "returns the violations in a render" do
      %{label: "a"}
      |> Module59.new()
      |> create!()

      entity =
        %{label: "a"}
        |> Module59.new()
        |> Entity.strip_server_only()

      assert Context.in_render(fn -> create(entity) end) ==
               {:error, %{label: [unique: [:label, :token]], token: [unique: [:label, :token]]}}
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      assert_checkout_refused(fn -> create(Module1.new()) end)
    end

    test "raises DatabaseError with the server's code and whole text" do
      error =
        assert_raise DatabaseError, fn ->
          transaction(fn ->
            {:error, _error} = Connection.query("SELECT 1 / 0")
            create(Module1.new())
          end)
        end

      assert error.code == :in_failed_sql_transaction

      assert error.message =~
               "ERROR 25P02 (in_failed_sql_transaction) current transaction is aborted, " <>
                 "commands ignored until end of transaction block"
    end
  end

  describe "create!/1" do
    test "returns the created entity" do
      entity = create!(Module1.new())

      assert entity.created_at
      assert read(Module1, entity.id).id == entity.id
    end

    test "raises a write error naming every value violation" do
      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Entity.Module2:
          * attribute :b must be of type :integer, got: "nope"
          * attribute :c is required\
        """)

      assert_error Hologram.WriteError, expected_msg, fn ->
        %{b: "nope"}
        |> Module2.new()
        |> create!()
      end

      error =
        try do
          %{b: "nope"}
          |> Module2.new()
          |> create!()
        rescue
          error in Hologram.WriteError -> error
        end

      assert error.reason == %{b: [type: :integer], c: [:required]}
    end

    # assert_error sees the message and nothing else, so the reason field - what the plain
    # variant would have returned - is caught and asserted separately.
    test "raises naming the taken value beside the value violation" do
      {:ok, _entity} =
        %{code: "bang_taken", slug: "bang_a"}
        |> Module19.new()
        |> create()

      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Entity.Module19:
          * attribute :code "bang_taken" is already taken
          * attribute :slug must be of type :string, got: 123\
        """)

      assert_error Hologram.WriteError, expected_msg, fn ->
        create!(Module19.new(code: "bang_taken", slug: 123))
      end
    end

    test "raises a write error when a unique attribute's value is taken" do
      {:ok, _entity} =
        %{slug: "x"}
        |> Module19.new()
        |> create()

      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Entity.Module19:
          * attribute :slug "x" is already taken\
        """)

      assert_error Hologram.WriteError, expected_msg, fn ->
        %{slug: "x"}
        |> Module19.new()
        |> create!()
      end

      error =
        try do
          %{slug: "x"}
          |> Module19.new()
          |> create!()
        rescue
          error in Hologram.WriteError -> error
        end

      assert error.reason == %{slug: [:unique]}
    end

    test "raises a write error naming a taken key once, with the values given" do
      create!(keyed(Module53, a: "bang_key_a", b: "bang_key_b"))

      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Entity.Module53:
          * key [:a, :b] is already taken (a "bang_key_a", b "bang_key_b")\
        """)

      assert_error Hologram.WriteError, expected_msg, fn ->
        create!(keyed(Module53, a: "bang_key_a", b: "bang_key_b"))
      end
    end

    test "raises a write error naming a taken unique reference" do
      channel =
        %{name: "general"}
        |> Module26.new()
        |> create!()

      %{channel_id: channel.id, summary: "first"}
      |> Module27.new()
      |> create!()

      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Entity.Module27:
          * reference :channel_id "#{channel.id}" is already taken\
        """)

      assert_error Hologram.WriteError, expected_msg, fn ->
        %{channel_id: channel.id, summary: "second"}
        |> Module27.new()
        |> create!()
      end
    end

    test "raises naming the missing target" do
      gone_id = Entity.generate_id()

      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Entity.Module13:
          * reference :parent_id "#{gone_id}" names no existing entity\
        """)

      assert_error Hologram.WriteError, expected_msg, fn ->
        create!(Module13.new(parent_id: gone_id, title: "t"))
      end

      error =
        try do
          create!(Module13.new(parent_id: gone_id, title: "t"))
        rescue
          error in Hologram.WriteError -> error
        end

      assert error.reason == %{parent_id: [:not_found]}
    end

    test "raises naming the missing target beside the value violation" do
      gone_id = Entity.generate_id()

      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Entity.Module13:
          * reference :parent_id "#{gone_id}" names no existing entity
          * attribute :title is required\
        """)

      assert_error Hologram.WriteError, expected_msg, fn ->
        create!(Module13.new(parent_id: gone_id, title: nil))
      end
    end

    test "returns the placeholder for a server-only default it wrote in a render" do
      entity =
        %{label: "a"}
        |> Module59.new()
        |> Entity.strip_server_only()

      created_entity = Context.in_render(fn -> create!(entity) end)

      assert Entity.server_only?(created_entity.token)
    end

    test "raises a write error printing a server-only default outside a render" do
      %{label: "a"}
      |> Module59.new()
      |> create!()

      entity =
        %{label: "a"}
        |> Module59.new()
        |> Entity.strip_server_only()

      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Entity.Module59:
          * key [:label, :token] is already taken (label "a", token "token-default")\
        """)

      assert_error WriteError, expected_msg, fn -> create!(entity) end
    end

    test "raises a write error printing the placeholder for a server-only default in a render" do
      %{label: "a"}
      |> Module59.new()
      |> create!()

      entity =
        %{label: "a"}
        |> Module59.new()
        |> Entity.strip_server_only()

      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Entity.Module59:
          * key [:label, :token] is already taken (label "a", token %Hologram.Entity.ServerOnly{__meta__: %{field: :token}})\
        """)

      assert_error WriteError, expected_msg, fn ->
        Context.in_render(fn -> create!(entity) end)
      end
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      assert_checkout_refused(fn -> create!(Module1.new()) end)
    end
  end

  describe "delete/2" do
    test "rejects role grants" do
      expected_msg = "role grants are written only through grant_role/revoke_role"

      assert_error MisuseError, expected_msg, fn ->
        delete(RoleGrant, "02wSyz8E9khZO82QLJOgGt")
      end
    end

    test "refuses a user outside a session" do
      user = create_user("delete-2-raw@example.com")

      assert_user_delete_refused(user, fn -> delete(Module14, user.id) end)
    end

    test "refuses a user whose row does not exist" do
      assert_error MisuseError, Validator.user_delete_message(Module14), fn ->
        delete(Module14, Entity.generate_id())
      end
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      assert_checkout_refused(fn -> delete(Module1, Entity.generate_id()) end)
    end
  end

  describe "delete/1" do
    test "deletes the given entity struct" do
      {:ok, entity} = create(Module1.new())

      assert delete(entity) == :ok
      assert read(Module1, entity.id) == nil
    end

    test "refuses a user outside a session" do
      user = create_user("delete-1-raw@example.com")

      assert_user_delete_refused(user, fn -> delete(user) end)
    end

    test "refuses a user deleting itself in its session" do
      user = create_user("delete-1-self@example.com")

      assert_user_delete_refused(user, fn -> as_user(user.id, fn -> delete(user) end) end)
    end

    test "refuses a user in a session of another user" do
      user = create_user("delete-1-other@example.com")
      other = create_user("delete-1-other-session@example.com")

      assert_user_delete_refused(user, fn -> as_user(other.id, fn -> delete(user) end) end)
    end

    test "refuses a user in an anonymous session" do
      user = create_user("delete-1-anonymous@example.com")

      assert_user_delete_refused(user, fn ->
        Context.with_actor(nil, fn -> delete(user) end)
      end)
    end

    test "refuses a trusted user struct" do
      user = create_user("delete-1-trusted@example.com")

      assert_user_delete_refused(user, fn ->
        as_user(user.id, fn ->
          user
          |> Query.trust()
          |> delete()
        end)
      end)
    end

    test "refuses a user struct whose row does not exist" do
      assert_error MisuseError, Validator.user_delete_message(Module14), fn ->
        [email: "delete-1-missing@example.com"]
        |> Module14.new()
        |> delete()
      end
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      assert_checkout_refused(fn -> delete(Module1.new()) end)
    end
  end

  describe "delete!/1" do
    test "deletes the given entity struct" do
      {:ok, entity} = create(Module1.new())

      assert delete!(entity) == :ok
      assert read(Module1, entity.id) == nil
    end

    test "lets a denied claim propagate" do
      {:ok, entity} = create(Module1.new())

      expected_msg =
        ~s(not allowed to delete Hologram.Test.Fixtures.Entity.Module1 "#{entity.id}")

      assert_error AccessDeniedError, expected_msg, fn ->
        as_user(Entity.generate_id(), fn -> delete!(entity) end)
      end

      assert read(Module1, entity.id) != nil
    end

    test "raises on a restricted delete" do
      {:ok, target} = create(Module1.new())

      {:ok, source} =
        %{c_id: target.id}
        |> Module3.new()
        |> create()

      expected_msg =
        "cannot delete Hologram.Test.Fixtures.Entity.Module1 #{inspect(target.id)} - " <>
          "still referenced by Hologram.Test.Fixtures.Entity.Module3 through :c"

      assert_error WriteError, expected_msg, fn -> delete!(target) end

      assert read(Module3, source.id) != nil
    end

    test "raises on a restricted delete inside a transaction" do
      {:ok, target} = create(Module1.new())

      {:ok, _source} =
        %{c_id: target.id}
        |> Module3.new()
        |> create()

      expected_msg =
        "cannot delete Hologram.Test.Fixtures.Entity.Module1 #{inspect(target.id)} - " <>
          "still referenced by Hologram.Test.Fixtures.Entity.Module3 through :c"

      assert_error WriteError, expected_msg, fn ->
        transaction(fn -> delete!(target) end)
      end
    end

    test "refuses a user" do
      user = create_user("delete-bang-1@example.com")

      assert_user_delete_refused(user, fn -> delete!(user) end)
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      assert_checkout_refused(fn -> delete!(Module1.new()) end)
    end
  end

  describe "delete!/2" do
    test "returns :ok" do
      {:ok, entity} = create(Module1.new())

      assert delete!(Module1, entity.id) == :ok
      assert read(Module1, entity.id) == nil
    end

    test "raises a write error when another entity references the row" do
      {:ok, target} = create(Module1.new())

      {:ok, _referencing} =
        %{c_id: target.id}
        |> Module3.new()
        |> create()

      expected_msg =
        ~s(cannot delete Hologram.Test.Fixtures.Entity.Module1 "#{target.id}" - ) <>
          "still referenced by Hologram.Test.Fixtures.Entity.Module3 through :c"

      assert_error Hologram.WriteError, expected_msg, fn ->
        delete!(Module1, target.id)
      end

      error =
        try do
          delete!(Module1, target.id)
        rescue
          error in Hologram.WriteError -> error
        end

      assert error.reason == {:referenced_by, %{entity_type: Module3, relationship: :c}}
      assert unnumbered(read(Module1, target.id)) == target
    end

    test "refuses a user" do
      user = create_user("delete-bang-2@example.com")

      assert_user_delete_refused(user, fn -> delete!(Module14, user.id) end)
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      assert_checkout_refused(fn -> delete!(Module1, Entity.generate_id()) end)
    end
  end

  describe "join_table_name/2" do
    test "returns the join table of a to-many relationship" do
      assert join_table_name(Module3, :a) == "test_fixtures_entity_module3_a_$join"
    end

    test "raises for a to-one relationship" do
      expected_msg =
        "relationship :c of Hologram.Test.Fixtures.Entity.Module3 is a to-one relationship, " <>
          "stored as the c_id column of the entity type's own table - a join table backs a " <>
          "to-many relationship only"

      assert_error MisuseError, expected_msg, fn -> join_table_name(Module3, :c) end
    end

    test "raises for an inverse of a to-one" do
      expected_msg =
        "relationship :messages of Hologram.Test.Fixtures.Entity.Module26 is an inverse - it " <>
          "reads the channel_id column of Hologram.Test.Fixtures.Entity.Module28's table, and a " <>
          "join table backs a stored to-many relationship only"

      assert_error MisuseError, expected_msg, fn -> join_table_name(Module26, :messages) end
    end

    test "raises for an inverse of a to-many" do
      expected_msg =
        "relationship :messages of Hologram.Test.Fixtures.Entity.Module29 is an inverse - it " <>
          "reads the join table of the labels relationship of Hologram.Test.Fixtures.Entity.Module28"

      assert_error MisuseError, expected_msg, fn -> join_table_name(Module29, :messages) end
    end

    test "raises for an undeclared relationship" do
      assert_error MisuseError,
                   "Hologram.Test.Fixtures.Entity.Module3 declares no relationship :x",
                   fn -> join_table_name(Module3, :x) end
    end

    test "raises for a module that is not an entity type" do
      expected_msg =
        "Hologram.Reflection is not an entity type module - join_table_name/2 takes an entity " <>
          "type and the name of one of its to-many relationships"

      assert_error MisuseError, expected_msg, fn -> join_table_name(Reflection, :a) end
    end
  end

  describe "refusal_lines/3" do
    # One line per key, in the place of the first of its fields, then the field's own lines.
    test "writes a taken key once, beside the other reasons its fields carry" do
      violations = %{
        a: [unique: [:a, :b]],
        b: [unique: [:a, :b], unique: [:b, :d]],
        d: [unique: [:b, :d]],
        kind: [unique: [:kind, :slug]],
        slug: [:unique, {:unique, [:kind, :slug]}]
      }

      values = %{a: "x", b: "y", d: "z", kind: :y, slug: "s"}

      assert refusal_lines(Module53, violations, values) ==
               normalize_newlines("""
                 * key [:a, :b] is already taken (a "x", b "y")
                 * key [:b, :d] is already taken (b "y", d "z")
                 * key [:kind, :slug] is already taken (kind :y, slug "s")
                 * attribute :slug "s" is already taken\
               """)
    end

    # An update moving a field by an amount names no value for it.
    test "leaves out the values the write did not give" do
      assert refusal_lines(Module19, %{code: [:unique]}, %{}) ==
               "  * attribute :code is already taken"

      violations = %{count: [unique: [:name, :count]], name: [unique: [:name, :count]]}

      assert refusal_lines(Module54, violations, %{}) ==
               "  * key [:name, :count] is already taken"
    end
  end

  describe "reload/2" do
    test "re-derives the mapping and reconciles the schema" do
      {:ok, _result} = Connection.query(~s(DROP SCHEMA "hologram_system" CASCADE))
      {:ok, _result} = Connection.query(~s(DROP SCHEMA "hologram_data" CASCADE))

      assert reload(Reflection.list_entities(), Reflection.list_roles()) == :ok

      assert Introspection.schema() == Schema.from_mapping(mapping(), IndexPlan.plan(mapping()))
    end

    test "records the data model" do
      {:ok, _result} = Connection.query(~s(DELETE FROM "hologram_system"."data_model"))

      {data_model_digest, model} = Model.identified()

      assert reload(Reflection.list_entities(), Reflection.list_roles()) == :ok

      assert {:ok, %{model: ^model}} = ModelHistory.fetch_model(data_model_digest)
    end

    test "in dev, leaves the schema to the migrations and computes the dev database's status" do
      System.put_env("HOLOGRAM_ENV", "dev")

      on_exit(fn ->
        System.delete_env("HOLOGRAM_ENV")
        :persistent_term.erase({Hologram.Migrator.Dev, :status})
      end)

      {:ok, _result} = Connection.query(~s(DROP SCHEMA "hologram_data" CASCADE))

      assert reload(Reflection.list_entities(), Reflection.list_roles()) == :ok

      # The fixture database's marker says schema reconciliation manages it.
      assert Dev.stored_status() == :rebuild_needed
      refute Map.has_key?(Introspection.schema().tables, Mapper.table_name(Module1))
    end

    test "derives the mapping from the given modules" do
      expected_msg =
        normalize_newlines("""
        colliding table names - rename modules so that every entity type derives a unique table name:
          * table name "blog_post" is derived from Hologram.Blog.Post, Hologram.BlogPost\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        reload([Hologram.Blog.Post, Hologram.BlogPost], [])
      end
    end
  end

  describe "reload_indexes/0" do
    @plan_key {Hologram.DB, :plan}
    @dev_plan_key {Hologram.Migrator.Dev, :plan}

    setup do
      original_plans =
        Map.new([@plan_key, @dev_plan_key], &{&1, :persistent_term.get(&1, nil)})

      on_exit(fn ->
        Enum.each(original_plans, fn
          {key, nil} -> :persistent_term.erase(key)
          {key, plan} -> :persistent_term.put(key, plan)
        end)
      end)
    end

    test "reconciles the schema when the index plan differs from the last one converged to" do
      :persistent_term.put(@plan_key, :none)

      {:ok, _result} = Connection.query(~s(DROP SCHEMA "hologram_system" CASCADE))
      {:ok, _result} = Connection.query(~s(DROP SCHEMA "hologram_data" CASCADE))

      assert reload_indexes() == :ok

      assert Introspection.schema() == Schema.from_mapping(mapping(), IndexPlan.plan(mapping()))
      assert :persistent_term.get(@plan_key) == IndexPlan.plan(mapping())
    end

    test "in dev, leaves the indexes alone when the dev database isn't in step" do
      put_dev_status(:rebuild_needed)

      plan = IndexPlan.plan(mapping())
      {table, indexes} = Enum.find(plan, fn {_table, indexes} -> indexes != %{} end)

      index =
        indexes
        |> Map.keys()
        |> Enum.min()

      {:ok, _result} = Connection.query(~s(DROP INDEX "hologram_data"."#{index}"))

      assert reload_indexes() == :ok

      refute Map.has_key?(Introspection.schema().tables[table].indexes, index)
      assert :persistent_term.get(@dev_plan_key) == :none
    end

    # The converge runs on a session of its own, which the test's uncommitted changes would block,
    # so the indexes it builds are another test's: here it stores the plan once it converged.
    test "in dev, converges the plan when the dev database is in step" do
      put_dev_status(:in_step)

      assert reload_indexes() == :ok

      assert {_generation, plan} = :persistent_term.get(@dev_plan_key)
      assert plan == IndexPlan.plan(mapping())
    end

    test "leaves the schema alone when the index plan is the last one converged to" do
      :persistent_term.put(@plan_key, IndexPlan.plan(mapping()))

      {:ok, _result} = Connection.query(~s(DROP SCHEMA "hologram_data" CASCADE))

      assert reload_indexes() == :ok

      refute Map.has_key?(Introspection.schema().tables, Mapper.table_name(Module1))
    end
  end

  describe "schema_name/0" do
    test "returns the data schema" do
      assert schema_name() == "hologram_data"
    end
  end

  describe "sql/3" do
    test "reads rows the sandbox transaction wrote" do
      {:ok, _entity} = create(Module1.new())

      assert sql(
               ~s|SELECT count(*) AS "count" FROM "hologram_data"."test_fixtures_entity_module1"|
             ) ==
               {:ok, %{columns: ["count"], rows: [[1]]}}
    end

    test "leaves the sandbox transaction writable" do
      {:ok, _result} = sql(~s|SELECT 1 AS "one"|)

      assert {:ok, %Module1{}} = create(Module1.new())
    end

    test "holds a transaction-level advisory lock inside a transaction in the sandbox" do
      key = 175_012

      count_statement =
        ~s|SELECT count(*) AS "count" FROM pg_locks WHERE locktype = 'advisory' | <>
          "AND pid = pg_backend_pid() AND objid::int8 = $1"

      {:ok, result} =
        transaction(fn ->
          {:ok, _result} = sql("SELECT pg_advisory_xact_lock($1)", [key])
          {:ok, sql!(count_statement, [key])}
        end)

      assert result == %{columns: ["count"], rows: [[1]]}
    end

    test "raises on a transaction-level advisory lock outside a transaction in the sandbox" do
      expected_msg =
        "DB.sql/3 cannot hold a transaction-level advisory lock outside a transaction - the " <>
          "lock would end with the read. Call it inside DB.transaction/2."

      assert_error MisuseError, expected_msg, fn ->
        sql("SELECT pg_advisory_xact_lock($1)", [175_013])
      end
    end

    test "reads an entity id in the 36-character form" do
      {:ok, entity} = create(Module1.new())

      statement =
        ~s|SELECT "id" FROM "hologram_data"."test_fixtures_entity_module1" WHERE "id" = $1|

      assert sql(statement, [entity.id]) ==
               {:ok, %{columns: ["id"], rows: [[Hologram.Entity.id_to_uuid(entity.id)]]}}
    end

    test "refuses a delete" do
      assert {:error, %DatabaseError{code: :read_only_sql_transaction}} =
               sql(~s|DELETE FROM "hologram_data"."test_fixtures_entity_module1"|)
    end

    test "raises while rendering" do
      statement = ~s|SELECT 1 AS "one"|

      assert_error MisuseError, @rendering_sql_msg, fn ->
        Context.in_render(fn -> sql(statement) end)
      end

      assert sql(statement) == {:ok, %{columns: ["one"], rows: [[1]]}}
    end
  end

  describe "sql!/3" do
    test "returns the result" do
      assert sql!(~s|SELECT 1 AS "one"|) == %{columns: ["one"], rows: [[1]]}
    end

    test "raises on a refused delete" do
      expected_msg =
        "DB.sql/3 can only read data, and this statement writes it (PostgreSQL: cannot execute " <>
          "DELETE in a read-only transaction). Use DB.create/1, DB.update/3 or DB.delete/2 to " <>
          "write, so that the change reaches the sync and the clients."

      assert_error DatabaseError, expected_msg, fn ->
        sql!(~s|DELETE FROM "hologram_data"."test_fixtures_entity_module1"|)
      end
    end

    test "raises on a param that does not fit its placeholder" do
      assert_error MisuseError,
                   "DB.sql/3 got 0 params for a statement with 1 placeholder",
                   fn ->
                     sql!(~s|SELECT $1::uuid AS "id"|)
                   end
    end

    test "raises while rendering" do
      statement = ~s|SELECT 1 AS "one"|

      assert_error MisuseError, @rendering_sql_msg, fn ->
        Context.in_render(fn -> sql!(statement) end)
      end

      assert sql!(statement) == %{columns: ["one"], rows: [[1]]}
    end
  end

  describe "table_name/1" do
    test "returns the table of an entity type" do
      assert table_name(Module1) == "test_fixtures_entity_module1"
    end

    test "returns the pinned table of the role grant store" do
      assert table_name(RoleGrant) == "hologram_role_grant"
    end

    test "returns the table of a job type" do
      assert table_name(JobModule1) == "test_fixtures_job_module1"
    end

    test "raises for a module that is not an entity type" do
      assert_error MisuseError,
                   "Hologram.Reflection is not an entity type module - table_name/1 takes an entity type",
                   fn -> table_name(Reflection) end
    end
  end

  describe "transaction/2" do
    test "commits and returns :ok when the function returns :ok" do
      result =
        transaction(fn ->
          {:ok, entity} = create(Module1.new())
          Process.put(:entity_id, entity.id)
          :ok
        end)

      assert result == :ok
      assert read(Module1, Process.get(:entity_id))
    end

    test "commits and returns {:ok, value} when the function returns {:ok, value}" do
      result = transaction(fn -> create(Module1.new()) end)

      assert {:ok, %Module1{id: id}} = result
      assert read(Module1, id)
    end

    test "rolls back and returns {:error, reason} when the function returns {:error, reason}" do
      result =
        transaction(fn ->
          {:ok, entity} = create(Module1.new())
          Process.put(:entity_id, entity.id)
          {:error, :kept_out}
        end)

      assert result == {:error, :kept_out}
      assert read(Module1, Process.get(:entity_id)) == nil
    end

    test "stays usable after an update of an entity that isn't there" do
      {:ok, entity} =
        %{c: "before"}
        |> Module2.new()
        |> create()

      result =
        transaction(fn ->
          {:error, :entity_not_found} = update(Module2, Entity.generate_id(), c: "missing")
          update(Module2, entity.id, c: "after")
        end)

      assert {:ok, %Module2{c: "after"}} = result
      assert read(Module2, entity.id).c == "after"
    end

    test "raises naming the value and rolls back when the function returns another value" do
      expected_msg =
        "DB.transaction/2 takes a function that returns :ok, {:ok, value} or {:error, reason} - " <>
          "{:error, reason} rolls the transaction back and the other two commit it. " <>
          "The function returned :done"

      assert_error MisuseError, expected_msg, fn ->
        transaction(fn ->
          {:ok, entity} = create(Module1.new())
          Process.put(:entity_id, entity.id)
          :done
        end)
      end

      assert read(Module1, Process.get(:entity_id)) == nil
    end

    test "raises and rolls back when the function returns an entity" do
      assert_raise MisuseError,
                   ~r/The function returned %Hologram\.Test\.Fixtures\.Entity\.Module1\{/,
                   fn ->
                     transaction(fn ->
                       {:ok, entity} = create(Module1.new())
                       Process.put(:entity_id, entity.id)
                       entity
                     end)
                   end

      assert read(Module1, Process.get(:entity_id)) == nil
    end

    test "raises when the function returns a bare :error" do
      expected_msg =
        "DB.transaction/2 takes a function that returns :ok, {:ok, value} or {:error, reason} - " <>
          "{:error, reason} rolls the transaction back and the other two commit it. " <>
          "The function returned :error"

      assert_error MisuseError, expected_msg, fn ->
        transaction(fn -> :error end)
      end
    end

    test "a nested call returning {:error, reason} undoes only its own write" do
      result =
        transaction(fn ->
          {:ok, outer} = create(Module1.new())

          inner =
            transaction(fn ->
              {:ok, entity} = create(Module1.new())
              Process.put(:inner_id, entity.id)
              {:error, :kept_out}
            end)

          {:ok, {inner, outer.id}}
        end)

      assert {:ok, {{:error, :kept_out}, outer_id}} = result
      assert read(Module1, outer_id)
      assert read(Module1, Process.get(:inner_id)) == nil
    end

    test "rollback/1 rolls back and returns {:error, reason}" do
      result =
        transaction(fn ->
          {:ok, entity} = create(Module1.new())
          Process.put(:entity_id, entity.id)
          rollback(:kept_out)
        end)

      assert result == {:error, :kept_out}
      assert read(Module1, Process.get(:entity_id)) == nil
    end

    test "rolls back a write made before a refused write when the function returns {:error, reason}" do
      {:ok, _entity} =
        %{slug: "result_decides_held"}
        |> Module19.new()
        |> create()

      result =
        transaction(fn ->
          {:ok, earlier} =
            %{slug: "result_decides_earlier"}
            |> Module19.new()
            |> create()

          Process.put(:earlier_id, earlier.id)

          {:error, %{slug: [:unique]}} =
            %{slug: "result_decides_held"}
            |> Module19.new()
            |> create()

          {:error, :kept_out}
        end)

      assert result == {:error, :kept_out}
      assert read(Module19, Process.get(:earlier_id)) == nil
    end

    test "rolls back and returns a refused write's completed map returned by the function" do
      {:ok, _entity} =
        %{code: "nested_taken", slug: "nested_taken"}
        |> Module19.new()
        |> create()

      result =
        transaction(fn ->
          %{code: "nested_taken", slug: "nested_taken"}
          |> Module19.new()
          |> create()
        end)

      assert result == {:error, %{code: [:unique], slug: [:unique]}}
    end

    test "returns a refused update's violations inside a transaction" do
      {:ok, first} =
        %{slug: "nested_update_held"}
        |> Module19.new()
        |> create()

      {:ok, second} =
        %{slug: "nested_update_other"}
        |> Module19.new()
        |> create()

      result =
        transaction(fn ->
          refusal = update(Module19, second.id, slug: first.slug)

          {:ok, {refusal, update(Module19, second.id, slug: "nested_update_free")}}
        end)

      assert {:ok, {{:error, %{slug: [:unique]}}, {:ok, %Module19{slug: "nested_update_free"}}}} =
               result
    end

    test "returns a refused write's violations inside a transaction and keeps it usable" do
      {:ok, _entity} =
        %{slug: "nested_held"}
        |> Module19.new()
        |> create()

      result =
        transaction(fn ->
          refusal =
            %{slug: "nested_held"}
            |> Module19.new()
            |> create()

          {:ok, other} =
            %{slug: "nested_other"}
            |> Module19.new()
            |> create()

          {:ok, {refusal, other.id}}
        end)

      assert {:ok, {{:error, %{slug: [:unique]}}, other_id}} = result
      assert read(Module19, other_id)
    end

    test "returns a restricted delete's referencer inside a transaction" do
      {:ok, target} = create(Module1.new())

      {:ok, _referencing} =
        %{c_id: target.id}
        |> Module3.new()
        |> create()

      result =
        transaction(fn ->
          refusal = delete(Module1, target.id)

          {:ok, {refusal, unnumbered(read(Module1, target.id))}}
        end)

      assert result ==
               {:ok,
                {{:error, {:referenced_by, %{entity_type: Module3, relationship: :c}}}, target}}
    end

    test "rolls back and returns a value violation returned by the function" do
      result =
        transaction(fn ->
          %{b: "nope"}
          |> Module2.new()
          |> create()
        end)

      assert result == {:error, %{b: [type: :integer], c: [:required]}}
    end

    test "raises through the bang for a value violation inside a transaction" do
      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Entity.Module2:
          * attribute :b must be of type :integer, got: "nope"
          * attribute :c is required\
        """)

      assert_error Hologram.WriteError, expected_msg, fn ->
        transaction(fn ->
          %{b: "nope"}
          |> Module2.new()
          |> create!()
        end)
      end
    end

    test "raises through the bang inside a transaction and rolls it back" do
      {:ok, _entity} =
        %{slug: "nested_bang_held"}
        |> Module19.new()
        |> create()

      expected_msg =
        normalize_newlines("""
        cannot create Hologram.Test.Fixtures.Entity.Module19:
          * attribute :slug "nested_bang_held" is already taken\
        """)

      assert_error Hologram.WriteError, expected_msg, fn ->
        transaction(fn ->
          {:ok, earlier} =
            %{slug: "nested_bang_earlier"}
            |> Module19.new()
            |> create()

          Process.put(:earlier_id, earlier.id)

          %{slug: "nested_bang_held"}
          |> Module19.new()
          |> create!()
        end)
      end

      assert read(Module19, Process.get(:earlier_id)) == nil
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      assert_checkout_refused(fn -> transaction(fn -> flunk("the function ran") end) end)
    end

    # A trigger stands in for the other session whose locks the write would cross.
    test "has a write inside it raise DatabaseError when it's aborted as a deadlock victim" do
      Connection.query!(
        "CREATE FUNCTION pg_temp.abort_write() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'deadlock detected' USING ERRCODE = 'deadlock_detected'; END $$"
      )

      Connection.query!(
        "CREATE TRIGGER abort_write BEFORE INSERT ON hologram_data.#{table_name(Module1)} FOR EACH ROW EXECUTE FUNCTION pg_temp.abort_write()"
      )

      transaction(fn ->
        error = assert_raise DatabaseError, fn -> create(Module1.new()) end

        assert error.code == :deadlock_detected
        assert error.message =~ "ERROR 40P01 (deadlock_detected) deadlock detected"

        {:error, :aborted}
      end)
    end

    test "raises DatabaseError when its time limit passes while a statement runs" do
      entity = Module1.new()

      # The sandbox transaction holds the lock the read waits for.
      Connection.query!(
        "LOCK TABLE hologram_data.#{table_name(Module2)} IN ACCESS EXCLUSIVE MODE"
      )

      capture_log(fn ->
        error =
          assert_raise DatabaseError, fn ->
            run_on_own_connection(fn ->
              transaction(
                fn ->
                  create!(entity)
                  {:ok, read(Module2)}
                end,
                timeout: 1_000
              )
            end)
          end

        # The driver has the server cancel the statement as it closes the connection, and the server's
        # answer can arrive first.
        assert error.code in [nil, :query_canceled]
      end)

      assert read(Module1, entity.id) == nil
    end

    test "raises DatabaseError when its time limit passes between statements" do
      entity = Module1.new()

      expected_msg =
        "the transaction was rolled back instead of committed - its connection was closed or a " <>
          "statement in it failed"

      capture_log(fn ->
        error =
          assert_raise DatabaseError, fn ->
            run_on_own_connection(fn ->
              transaction(
                fn ->
                  create!(entity)
                  wait_until_closed()
                  :ok
                end,
                timeout: 1_000
              )
            end)
          end

        assert error == %DatabaseError{code: nil, message: expected_msg}
      end)

      assert read(Module1, entity.id) == nil
    end

    test "lets a driver error of the app's own connection propagate unchanged and rolls back" do
      app_connection = start_app_connection()

      run_on_own_connection(fn ->
        error =
          assert_raise Postgrex.Error, fn ->
            transaction(fn ->
              Process.put(:entity_id, create!(Module1.new()).id)
              Postgrex.query!(app_connection, "SELECT 1 / 0", [])
              :ok
            end)
          end

        assert error.postgres.code == :division_by_zero
        assert read(Module1, Process.get(:entity_id)) == nil
      end)
    end

    test "lets a driver error of the app's own connection propagate from a nested call, undoing only its write" do
      app_connection = start_app_connection()

      {:ok, {error, outer_id}} =
        transaction(fn ->
          outer = create!(Module1.new())

          error =
            assert_raise Postgrex.Error, fn ->
              transaction(fn ->
                Process.put(:inner_id, create!(Module1.new()).id)
                Postgrex.query!(app_connection, "SELECT 1 / 0", [])
                :ok
              end)
            end

          {:ok, {error, outer.id}}
        end)

      assert error.postgres.code == :division_by_zero
      assert read(Module1, outer_id)
      assert read(Module1, Process.get(:inner_id)) == nil
    end

    test "lets a driver error of the app's own connection propagate through every nested call" do
      error = DBConnection.ConnectionError.exception("my message")

      assert_error DBConnection.ConnectionError, "my message", fn ->
        transaction(fn -> transaction(fn -> raise error end) end)
      end
    end
  end

  describe "update/3" do
    test "returns {:error, :entity_not_found} when no entity has the id" do
      assert update(Module2, Entity.generate_id(), c: "after") == {:error, :entity_not_found}
    end

    test "returns the entity as the database holds it after the update" do
      message = create_channel_message()

      assert {:ok, %Module33{} = updated} = update(Module33, message.id, body: "after")

      assert updated.id == message.id
      assert updated.body == "after"
      assert updated.position == 1
      assert updated.channel_id == message.channel_id
      assert %NotIncluded{} = updated.channel
      assert %NotIncluded{} = updated.channel_name
      assert updated.__meta__.attribute_ops == %{}
      assert updated.__meta__.relationship_ops == %{}
    end

    test "returns the entity with the transaction's own writes inside a transaction" do
      {:ok, entity} =
        %{c: "before"}
        |> Module2.new()
        |> create()

      result =
        transaction(fn ->
          {:ok, _updated} = update(Module2, entity.id, c: "after")
          update(Module2, entity.id, a: true)
        end)

      assert {:ok, %Module2{a: true, c: "after"}} = result
    end

    test "returns nil in a session when the update takes away the user's read access" do
      user = create_user("update-3-unreadable@example.com")
      row = create_public_row_for_editor(user)

      assert as_user(user.id, fn -> update(PolicyModule1, row.id, public: false) end) ==
               {:ok, nil}

      assert read(PolicyModule1, row.id).public == false
    end

    test "returns the entity outside a session, whatever the read rules" do
      row =
        %{priority: 5, public: false}
        |> PolicyModule1.new()
        |> create!()

      assert {:ok, %PolicyModule1{priority: 6, public: false}} =
               update(PolicyModule1, row.id, priority: 6)
    end

    test "returns the unique violation from the write itself" do
      {:ok, first} =
        %{slug: "held"}
        |> Module19.new()
        |> create()

      {:ok, second} =
        %{slug: "other"}
        |> Module19.new()
        |> create()

      assert update(Module19, second.id, slug: first.slug) == {:error, %{slug: [:unique]}}
    end

    test "returns a value violation and a taken unique value in one map" do
      {:ok, first} =
        %{code: "gateway_update_taken", slug: "gateway_update_a"}
        |> Module19.new()
        |> create()

      {:ok, second} =
        %{code: "gateway_update_free", slug: "gateway_update_b"}
        |> Module19.new()
        |> create()

      assert update(Module19, second.id, %{code: first.code, slug: 123}) ==
               {:error, %{code: [:unique], slug: [type: :string]}}
    end

    test "returns a missing reference target" do
      {:ok, target_entity} = create(Module1.new())

      {:ok, entity} =
        %{c_id: target_entity.id}
        |> Module3.new()
        |> create()

      assert update(Module3, entity.id, %{c_id: Entity.generate_id()}) ==
               {:error, %{c_id: [:not_found]}}
    end

    test "returns every missing reference target" do
      {:ok, target_entity} = create(Module1.new())

      {:ok, entity} =
        %{c_id: target_entity.id}
        |> Module3.new()
        |> create()

      changes = %{b_id: Entity.generate_id(), c_id: Entity.generate_id()}

      assert update(Module3, entity.id, changes) ==
               {:error, %{b_id: [:not_found], c_id: [:not_found]}}
    end

    test "rejects role grants" do
      expected_msg = "role grants are written only through grant_role/revoke_role"

      assert_error MisuseError, expected_msg, fn ->
        update(RoleGrant, "02wSyz8E9khZO82QLJOgGt", role: :owner)
      end
    end

    test "raises on a change to a derived field" do
      {:ok, entity} = create(Module32.new(name: "general"))

      expected_msg =
        "invalid changes for Hologram.Test.Fixtures.Entity.Module32 - :message_count is a derived field of Hologram.Test.Fixtures.Entity.Module32 - it's computed from its definition, so it's read-only"

      assert_error MisuseError, expected_msg, fn ->
        update(Module32, entity.id, message_count: 3)
      end
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      assert_checkout_refused(fn -> update(Module2, Entity.generate_id(), c: "after") end)
    end
  end

  describe "update!/1" do
    test "raises a write error when no entity has the struct's id" do
      entity = put_attribute(Module2.new(), :c, "after")

      expected_msg =
        ~s(cannot update Hologram.Test.Fixtures.Entity.Module2 "#{entity.id}" - no entity with that id)

      assert_error Hologram.WriteError, expected_msg, fn -> update!(entity) end

      error =
        try do
          update!(entity)
        rescue
          error in Hologram.WriteError -> error
        end

      assert error.reason == :entity_not_found
    end

    test "writes the changes recorded on the struct" do
      {:ok, entity} =
        %{c: "before"}
        |> Module2.new()
        |> create()

      assert %Module2{c: "after"} =
               entity
               |> put_attribute(:c, "after")
               |> update!()

      assert read(Module2, entity.id).c == "after"
    end

    test "returns nil in a session when the update takes away the user's read access" do
      user = create_user("update-bang-1-unreadable@example.com")
      row = create_public_row_for_editor(user)

      result =
        as_user(user.id, fn ->
          row
          |> put_attribute(:public, false)
          |> update!()
        end)

      assert result == nil
    end

    test "lets a denied claim propagate" do
      {:ok, entity} =
        %{c: "before"}
        |> Module2.new()
        |> create()

      expected_msg =
        ~s(not allowed to update Hologram.Test.Fixtures.Entity.Module2 "#{entity.id}" - no allow line that holds covers :c)

      assert_error AccessDeniedError, expected_msg, fn ->
        as_user(Entity.generate_id(), fn ->
          entity
          |> put_attribute(:c, "after")
          |> update!()
        end)
      end

      assert read(Module2, entity.id).c == "before"
    end

    test "raises on a refused value" do
      {:ok, entity} =
        %{slug: "taken"}
        |> Module19.new()
        |> create()

      {:ok, other_entity} =
        %{slug: "free"}
        |> Module19.new()
        |> create()

      expected_msg =
        "cannot update Hologram.Test.Fixtures.Entity.Module19 #{inspect(other_entity.id)}:\n" <>
          ~s|  * attribute :slug "taken" is already taken|

      assert_error WriteError, expected_msg, fn ->
        other_entity
        |> put_attribute(:slug, "taken")
        |> update!()
      end

      assert read(Module19, entity.id).slug == "taken"
    end

    # An update gives only its changes, so the key's line spells out the changed field and
    # names the rest by the key.
    test "raises naming a taken key with the changed values" do
      create!(keyed(Module53, a: "update_key_a", b: "update_key_b"))
      entity = create!(keyed(Module53, a: "update_key_a", b: "update_key_free"))

      expected_msg =
        "cannot update Hologram.Test.Fixtures.Entity.Module53 #{inspect(entity.id)}:\n" <>
          ~s|  * key [:a, :b] is already taken (b "update_key_b")|

      assert_error WriteError, expected_msg, fn ->
        entity
        |> put_attribute(:b, "update_key_b")
        |> update!()
      end
    end

    # A move names no value, so the key's line gives none.
    test "raises naming a key a counter's move repeats" do
      create!(keyed(Module54, count: 3, name: "moved_bang"))
      entity = create!(keyed(Module54, count: 4, name: "moved_bang"))

      expected_msg =
        "cannot update Hologram.Test.Fixtures.Entity.Module54 #{inspect(entity.id)}:\n" <>
          "  * key [:name, :count] is already taken"

      assert_error WriteError, expected_msg, fn ->
        entity
        |> decrement(:count, 1)
        |> update!()
      end
    end

    test "raises naming a moved attribute's refused result" do
      {:ok, entity} =
        %{count: 1}
        |> Module10.new()
        |> create()

      expected_msg =
        "cannot update Hologram.Test.Fixtures.Entity.Module10 #{inspect(entity.id)}:\n" <>
          "  * attribute :count must be at least 1"

      assert_error WriteError, expected_msg, fn ->
        entity
        |> decrement(:count, 1)
        |> update!()
      end

      assert read(Module10, entity.id).count == 1
    end

    test "names the value the write used, not the one the struct holds" do
      {:ok, _entity} =
        %{slug: "written"}
        |> Module19.new()
        |> create()

      {:ok, other_entity} =
        %{slug: "spare"}
        |> Module19.new()
        |> create()

      # The recorded change is what the write uses - a field set directly on the struct
      # afterwards is neither written nor named in the refusal.
      entity = %{put_attribute(other_entity, :slug, "written") | slug: "set directly"}

      expected_msg =
        "cannot update Hologram.Test.Fixtures.Entity.Module19 #{inspect(other_entity.id)}:\n" <>
          ~s|  * attribute :slug "written" is already taken|

      assert_error WriteError, expected_msg, fn -> update!(entity) end
    end

    test "raises on a refused value inside a transaction" do
      {:ok, _entity} =
        %{slug: "held"}
        |> Module19.new()
        |> create()

      {:ok, other_entity} =
        %{slug: "spare"}
        |> Module19.new()
        |> create()

      expected_msg =
        "cannot update Hologram.Test.Fixtures.Entity.Module19 #{inspect(other_entity.id)}:\n" <>
          ~s|  * attribute :slug "held" is already taken|

      assert_error WriteError, expected_msg, fn ->
        transaction(fn ->
          other_entity
          |> put_attribute(:slug, "held")
          |> update!()
        end)
      end
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      entity = put_attribute(Module2.new(), :c, "after")

      assert_checkout_refused(fn -> update!(entity) end)
    end
  end

  describe "update!/3" do
    test "raises a write error when no entity has the id" do
      id = Entity.generate_id()

      expected_msg =
        ~s(cannot update Hologram.Test.Fixtures.Entity.Module2 "#{id}" - no entity with that id)

      assert_error Hologram.WriteError, expected_msg, fn -> update!(Module2, id, c: "after") end

      error =
        try do
          update!(Module2, id, c: "after")
        rescue
          error in Hologram.WriteError -> error
        end

      assert error.reason == :entity_not_found
    end

    test "returns the updated entity" do
      {:ok, entity} =
        %{slug: "before"}
        |> Module19.new()
        |> create()

      assert %Module19{slug: "after"} = update!(Module19, entity.id, slug: "after")
    end

    test "returns nil in a session when the update takes away the user's read access" do
      user = create_user("update-bang-3-unreadable@example.com")
      row = create_public_row_for_editor(user)

      assert as_user(user.id, fn -> update!(PolicyModule1, row.id, public: false) end) == nil
    end

    test "raises a write error naming every change violation" do
      {:ok, entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      expected_msg =
        normalize_newlines("""
        cannot update Hologram.Test.Fixtures.Entity.Module2 "#{entity.id}":
          * attribute :b must be of type :integer, got: "nope"\
        """)

      assert_error Hologram.WriteError, expected_msg, fn ->
        update!(Module2, entity.id, b: "nope")
      end

      error =
        try do
          update!(Module2, entity.id, b: "nope")
        rescue
          error in Hologram.WriteError -> error
        end

      assert error.reason == %{b: [type: :integer]}
    end

    test "raises a write error when the new value is taken" do
      {:ok, first} =
        %{slug: "held"}
        |> Module19.new()
        |> create()

      {:ok, second} =
        %{slug: "other"}
        |> Module19.new()
        |> create()

      expected_msg =
        normalize_newlines("""
        cannot update Hologram.Test.Fixtures.Entity.Module19 "#{second.id}":
          * attribute :slug "held" is already taken\
        """)

      assert_error Hologram.WriteError, expected_msg, fn ->
        update!(Module19, second.id, slug: first.slug)
      end

      error =
        try do
          update!(Module19, second.id, slug: first.slug)
        rescue
          error in Hologram.WriteError -> error
        end

      assert error.reason == %{slug: [:unique]}
    end

    test "raises naming the missing target" do
      gone_id = Entity.generate_id()

      {:ok, target_entity} = create(Module1.new())

      {:ok, entity} =
        %{c_id: target_entity.id}
        |> Module3.new()
        |> create()

      expected_msg =
        normalize_newlines("""
        cannot update Hologram.Test.Fixtures.Entity.Module3 "#{entity.id}":
          * reference :c_id "#{gone_id}" names no existing entity\
        """)

      assert_error Hologram.WriteError, expected_msg, fn ->
        update!(Module3, entity.id, c_id: gone_id)
      end

      error =
        try do
          update!(Module3, entity.id, c_id: gone_id)
        rescue
          error in Hologram.WriteError -> error
        end

      assert error.reason == %{c_id: [:not_found]}
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      assert_checkout_refused(fn -> update!(Module2, Entity.generate_id(), c: "after") end)
    end
  end

  describe "update/1" do
    test "returns {:error, :entity_not_found} when no entity has the struct's id" do
      result =
        Module2.new()
        |> put_attribute(:c, "after")
        |> update()

      assert result == {:error, :entity_not_found}
    end

    test "writes the changes recorded on the struct" do
      {:ok, entity} =
        %{c: "before"}
        |> Module2.new()
        |> create()

      assert {:ok, %Module2{c: "after"}} =
               entity
               |> put_attribute(:c, "after")
               |> update()

      assert read(Module2, entity.id).c == "after"
    end

    test "returns the entity as the database holds it, with nothing recorded and nothing included" do
      message = create_channel_message()

      assert %Module32{} = message.channel
      assert message.channel_name == "general"

      assert {:ok, %Module33{} = updated} =
               message
               |> put_attribute(:body, "after")
               |> update()

      assert updated.body == "after"
      assert updated.channel_id == message.channel_id
      assert %NotIncluded{} = updated.channel
      assert %NotIncluded{} = updated.channel_name
      assert updated.__meta__.attribute_ops == %{}
      assert updated.__meta__.relationship_ops == %{}
    end

    test "returns the value the database holds after an increment, not the struct's preview" do
      message = create_channel_message()

      {:ok, _updated} =
        message
        |> increment(:position, 1)
        |> update()

      stale = increment(message, :position, 1)

      assert stale.position == 2
      assert {:ok, %Module33{position: 3}} = update(stale)
    end

    test "returns nil in a session when the update takes away the user's read access" do
      user = create_user("update-1-unreadable@example.com")
      row = create_public_row_for_editor(user)

      result =
        as_user(user.id, fn ->
          row
          |> put_attribute(:public, false)
          |> update()
        end)

      assert result == {:ok, nil}
    end

    test "returns the entity in a session for a trusted update the user may no longer read" do
      user = create_user("update-1-trusted@example.com")
      row = create_public_row_for_editor(user)

      result =
        as_user(user.id, fn ->
          row
          |> put_attribute(:public, false)
          |> Query.trust()
          |> update()
        end)

      assert {:ok, %PolicyModule1{public: false}} = result
    end

    test "raises a teaching error for a struct carrying nothing recorded" do
      {:ok, entity} = create(Module1.new())

      expected_msg =
        "update takes recorded changes - put values with put_attribute, move counters with " <>
          "increment or decrement, and edges with add_relationship or delete_relationship. " <>
          "A field set directly on the struct is not recorded: writing the whole struct " <>
          "would overwrite concurrent changes to fields you didn't touch."

      assert_error MisuseError, expected_msg, fn -> update(entity) end
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      entity = put_attribute(Module2.new(), :c, "after")

      assert_checkout_refused(fn -> update(entity) end)
    end
  end
end
