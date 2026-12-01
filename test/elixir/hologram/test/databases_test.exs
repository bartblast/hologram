defmodule Hologram.Test.DatabasesTest do
  # async: false - the store is one for the whole VM, and the database config is changed.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Test.Databases, except: [start_link: 1]

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.Job
  alias Hologram.MisuseError
  alias Hologram.Realtime
  alias Hologram.Sync.Sessions
  alias Hologram.Test.DatabaseBootstrap
  alias Hologram.Test.Databases
  alias Hologram.Test.Databases.Lease
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Job.Module3

  @timeout_ms 10_000

  # The scratch database stands for the configured one and for the run's. The databases made after it
  # are dropped when the test exits.
  setup %{scratch_opts: scratch_opts} do
    original_config = Application.get_env(:hologram, :database)
    database = scratch_opts[:database]

    Application.put_env(:hologram, :database, database: database)

    on_exit(fn ->
      drop_copies(scratch_opts)

      if original_config do
        Application.put_env(:hologram, :database, original_config)
      else
        Application.delete_env(:hologram, :database)
      end
    end)

    [run: %{database: database, run_database: database, run_id: "0123abcd"}]
  end

  # What has to be listed is made by the code under test.
  defp copies(connection, database) do
    statement = """
    SELECT "datname" FROM pg_catalog.pg_database
    WHERE pg_catalog.starts_with("datname", $1) ORDER BY "datname"
    """

    %{rows: rows} = Postgrex.query!(connection, statement, [database <> "_run_"])

    List.flatten(rows)
  end

  defp count(table) do
    %{rows: [[count]]} = Connection.query!("SELECT count(*) FROM #{table}", [])

    count
  end

  defp drop_copies(scratch_opts) do
    {:ok, maintenance} =
      scratch_opts
      |> Keyword.put(:database, "postgres")
      |> Postgrex.start_link()

    for copy <- copies(maintenance, scratch_opts[:database]) do
      Postgrex.query!(
        maintenance,
        "DROP DATABASE IF EXISTS #{Mapper.quote_identifier(copy)} WITH (FORCE)",
        []
      )
    end

    GenServer.stop(maintenance)
  end

  defp pool_running?(instance), do: GenServer.whereis(instance.pool) != nil

  # Releases the owner's leases and waits until their databases are free, since until then a lease is
  # given a new one.
  defp release_and_reset(databases, owner) do
    :ok = release(owner)

    wait_until_reset(databases)
  end

  # Runs the function in a process that is an owner, which stays until the test ends it.
  defp start_owner(fun) do
    test_pid = self()

    owner =
      spawn(fn ->
        send(test_pid, {self(), fun.()})

        receive do
          :stop -> :ok
        end
      end)

    on_exit(fn -> Process.exit(owner, :kill) end)

    owner
  end

  defp start_databases!(run, opts \\ []) do
    start_supervised!({Databases, Keyword.merge([max_cases: 4, run: run], opts)})
  end

  defp table(module), do: ~s("hologram_data"."#{Mapper.table_name(module)}")

  defp wait_until_reset(databases) do
    wait_until(fn -> :sys.get_state(databases).leases == %{} end, @timeout_ms)
  end

  # In a process of its own, so each call starts with no instance put.
  defp within(instance, fun) do
    task =
      Task.async(fn ->
        Instance.put_current(instance)

        fun.()
      end)

    Task.await(task, @timeout_ms)
  end

  defp write(instance, value) do
    within(instance, fn ->
      %{c: value}
      |> Module2.new()
      |> DB.create!()
    end)
  end

  describe "lease/1" do
    test "returns the instance of a unit running on a database of its own", %{
      run: run,
      scratch: scratch
    } do
      start_databases!(run)

      assert copies(scratch, run.database) == []

      instance = lease()

      assert instance.database == run.database <> "_run_0123abcd_s1"

      assert copies(scratch, run.database) ==
               [run.database <> "_run_0123abcd_s1", run.database <> "_run_0123abcd_t"]

      write(instance, "x")

      assert within(instance, fn -> count(table(Module2)) end) == 1

      job = within(instance, fn -> Job.create!(Module3, [outcome: :create_row], trust: true) end)

      wait_until(fn ->
        within(instance, fn -> EntityOperations.get(Module3, job.id).status end) == :done
      end)
    end

    test "records the owner, and has the unit print to its group leader", %{run: run} do
      start_databases!(run)

      instance = lease()

      assert Store.owned(self()) == instance
      assert Store.leased(instance.id) == instance
      assert Instance.current!() == instance

      relay = Store.relay(instance.id)
      worker = GenServer.whereis(instance.worker)

      assert Process.info(worker, :group_leader) == {:group_leader, relay}
      assert Process.group_leader() == relay
    end

    test "returns once the unit has all of its connections", %{run: run} do
      start_databases!(run)

      instance = lease()

      # A pool of 4, the two listeners, the run lock connection and the one that holds the database.
      assert within(instance, fn ->
               %{rows: [[count]]} =
                 Connection.query!(
                   "SELECT count(*) FROM pg_catalog.pg_stat_activity WHERE datname = current_database() AND backend_type = 'client backend'",
                   []
                 )

               count
             end) == 8
    end

    test "logs nothing when a unit stops right after its start", %{run: run} do
      start_databases!(run)

      log =
        capture_log(fn ->
          for _round <- 1..5 do
            lease()
            release(self())
          end
        end)

      assert log == ""
    end

    test "gives leases at the same time databases of their own", %{run: run} do
      start_databases!(run)

      instances =
        1..3
        |> Enum.map(fn _n -> Task.async(fn -> lease() end) end)
        |> Task.await_many(@timeout_ms)

      databases = Enum.map(instances, & &1.database)

      assert Enum.uniq(databases) == databases

      write(hd(instances), "x")

      assert Enum.map(instances, fn instance ->
               within(instance, fn -> count(table(Module2)) end)
             end) == [1, 0, 0]
    end

    test "gives one test two leases when one test runs at a time", %{run: run} do
      start_databases!(run, max_cases: 1)

      assert lease().database != lease().database
    end

    test "waits for a release while every database is leased, in the order asked", %{run: run} do
      start_databases!(run, max_cases: 2)

      first = start_owner(&lease/0)
      assert_receive {^first, first_instance}, @timeout_ms

      second = start_owner(&lease/0)
      assert_receive {^second, _instance}, @timeout_ms

      third = start_owner(&lease/0)
      refute_receive {^third, _instance}, 200

      fourth = start_owner(&lease/0)
      refute_receive {^fourth, _instance}, 200

      release(first)

      assert_receive {^third, third_instance}, @timeout_ms
      assert third_instance.database == first_instance.database
      assert third_instance.id != first_instance.id
      refute_received {^fourth, _instance}

      release(second)

      assert_receive {^fourth, _instance}, @timeout_ms
    end

    test "passes over a waiting process that has ended", %{run: run} do
      start_databases!(run, max_cases: 2)

      first = start_owner(&lease/0)
      assert_receive {^first, first_instance}, @timeout_ms

      second = start_owner(&lease/0)
      assert_receive {^second, _instance}, @timeout_ms

      ended = start_owner(&lease/0)
      refute_receive {^ended, _instance}, 200
      Process.exit(ended, :kill)

      waiting = start_owner(&lease/0)
      refute_receive {^waiting, _instance}, 200

      release(first)

      assert_receive {^waiting, waiting_instance}, @timeout_ms
      assert waiting_instance.database == first_instance.database
    end

    test "waits for a free database once no more can be made", %{run: run, scratch: scratch} do
      start_databases!(run)

      first = start_owner(&lease/0)
      assert_receive {^first, first_instance}, @timeout_ms

      second = start_owner(&lease/0)
      assert_receive {^second, _instance}, @timeout_ms

      # The next database's name is taken.
      Postgrex.query!(
        scratch,
        ~s(CREATE DATABASE "#{run.database}_run_0123abcd_s3" TEMPLATE template0),
        []
      )

      log =
        capture_log(fn ->
          waiting = start_owner(&lease/0)
          refute_receive {^waiting, _instance}, 500

          release(first)

          assert_receive {^waiting, instance}, @timeout_ms
          assert instance.database == first_instance.database
        end)

      assert log =~ "no more than 2 test databases are used at once"
      assert log =~ "already exists"
    end

    test "raises when the test run has no databases" do
      ran_key = {DatabaseBootstrap, :ran}
      ran = :persistent_term.get(ran_key, nil)
      on_exit(fn -> if ran, do: :persistent_term.put(ran_key, ran) end)
      :persistent_term.erase(ran_key)

      start_supervised!(Databases)

      expected_msg =
        "no database can be leased: the test run has none. An app with entities gets one from " <>
          "Hologram.Test.setup/0, called from its test helper"

      assert_error RuntimeError, expected_msg, fn -> lease() end
    end

    test "raises when no database can be made, and goes on", %{run: run, scratch: scratch} do
      start_databases!(run)

      # The template's name is taken.
      template = run.database <> "_run_0123abcd_t"
      quoted_template = Mapper.quote_identifier(template)
      Postgrex.query!(scratch, "CREATE DATABASE #{quoted_template} TEMPLATE template0", [])

      assert_raise Postgrex.Error, ~r/already exists/, fn -> lease() end

      Postgrex.query!(scratch, "DROP DATABASE #{quoted_template}", [])

      assert lease().database
    end

    test "drops a database whose connection broke while it was free", %{
      run: run,
      scratch: scratch
    } do
      databases = start_databases!(run)
      first = lease()
      release_and_reset(databases, self())

      capture_log(fn ->
        Postgrex.query!(
          scratch,
          "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = $1",
          [first.database]
        )

        wait_until(fn -> first.database not in copies(scratch, run.database) end, @timeout_ms)
      end)

      assert lease().database == run.database <> "_run_0123abcd_s2"
    end
  end

  describe "release/2" do
    test "empties the database, which a later lease then gets", %{run: run} do
      databases = start_databases!(run)

      first = lease()
      write(first, "x")

      release_and_reset(databases, self())

      second = lease()

      assert second.database == first.database
      assert within(second, fn -> count(table(Module2)) end) == 0
    end

    test "ends the lease and stops the unit", %{run: run} do
      start_databases!(run)
      instance = lease()
      Store.put_shared(instance)
      supervisor = GenServer.whereis(instance.sync_supervisor)

      release(self())

      refute Process.alive?(supervisor)
      assert Store.ended?(instance.id)
      assert Store.shared() == nil
      assert_raise MisuseError, ~r/has ended/, fn -> Instance.current!() end
    end

    test "kills the jobs that run", %{run: run} do
      databases = start_databases!(run)
      instance = lease()

      job = within(instance, fn -> Job.create!(Module3, [outcome: :hang], trust: true) end)

      wait_until(fn ->
        within(instance, fn -> EntityOperations.get(Module3, job.id).status end) == :running
      end)

      [{_id, run_pid, _type, _modules}] = DynamicSupervisor.which_children(instance.runs)

      release(self())

      refute Process.alive?(run_pid)

      wait_until_reset(databases)

      second = lease()
      assert second.database == instance.database
      assert within(second, fn -> count(table(Module3)) end) == 0
    end

    test "closes the streams before the unit stops", %{run: run} do
      wait_for_process_cleanup(Hologram.PubSub)
      start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})
      start_databases!(run)
      instance = lease()
      test_pid = self()

      stream =
        spawn(fn ->
          Instance.put_current(instance)
          Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.streams_topic(instance))
          send(test_pid, :subscribed)

          receive do
            {:close, _reason} = message ->
              send(test_pid, {message, pool_running?(instance), Store.shared()})
          end
        end)

      session =
        spawn(fn ->
          Instance.put_current(instance)
          Sessions.register(nil)
          send(test_pid, :registered)

          receive do
            {:cut, _reason} = message ->
              send(test_pid, {message, pool_running?(instance)})
          end
        end)

      assert_receive :subscribed
      assert_receive :registered
      Store.put_shared(instance)

      release(self())

      # The sharing ended before that.
      assert_received {{:close, :lease_ended}, true, nil}
      assert_received {{:cut, {:shutdown, :lease_ended}}, true}
      refute Process.alive?(stream)
      refute Process.alive?(session)
    end

    test "ends every lease of the process", %{run: run} do
      start_databases!(run)

      instances = [lease(), lease()]

      release(self())

      assert Enum.all?(instances, &Store.ended?(&1.id))
    end

    test "ends the process's wait for a lease", %{run: run} do
      databases = start_databases!(run, max_cases: 2)

      first = start_owner(&lease/0)
      assert_receive {^first, _instance}, @timeout_ms

      second = start_owner(&lease/0)
      assert_receive {^second, _instance}, @timeout_ms

      waiting = start_owner(fn -> catch_error(lease()) end)
      wait_until(fn -> not :queue.is_empty(:sys.get_state(databases).queue) end)

      release(waiting)

      assert_receive {^waiting, %RuntimeError{message: message}}
      assert message == "the lease was released before it was given"
      assert :queue.is_empty(:sys.get_state(databases).queue)
    end

    test "goes on when a stream doesn't end", %{run: run} do
      wait_for_process_cleanup(Hologram.PubSub)
      start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})
      start_databases!(run)
      instance = lease()
      test_pid = self()

      stream =
        spawn(fn ->
          Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.streams_topic(instance))
          send(test_pid, :subscribed)
          Process.sleep(:infinity)
        end)

      assert_receive :subscribed

      assert release(self()) == :ok
      assert Store.ended?(instance.id)

      # Told at the start, and once more at the end.
      assert Process.info(stream, :messages) ==
               {:messages, [{:close, :lease_ended}, {:close, :lease_ended}]}

      Process.exit(stream, :kill)
    end

    test "drops a database whose connection broke while it was leased", %{
      run: run,
      scratch: scratch
    } do
      databases = start_databases!(run)
      instance = lease()
      [%{slot: %{hold: hold}}] = Map.values(:sys.get_state(databases).leases)

      log =
        capture_log(fn ->
          Process.exit(hold, :kill)
          release(self())

          wait_until(
            fn -> instance.database not in copies(scratch, run.database) end,
            @timeout_ms
          )
        end)

      assert log =~ "the test database #{instance.database} can't be used again"
    end

    test "returns :ok for a process with no lease, and for one released before", %{run: run} do
      start_databases!(run)

      assert release(self()) == :ok

      lease()

      assert release(self()) == :ok
      assert release(self()) == :ok
    end

    test "drops a database that couldn't be emptied, and gives another", %{
      run: run,
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      start_databases!(run)
      first = lease()

      {:ok, connection} =
        scratch_opts
        |> Keyword.put(:database, first.database)
        |> Postgrex.start_link()

      Postgrex.query!(
        connection,
        ~s(DROP MATERIALIZED VIEW "hologram_system"."database_copy"),
        []
      )

      GenServer.stop(connection)

      log =
        capture_log(fn ->
          release(self())

          wait_until(fn -> first.database not in copies(scratch, run.database) end, @timeout_ms)
        end)

      assert log =~ "the test database #{first.database} can't be used again"

      second = lease()

      assert second.database == run.database <> "_run_0123abcd_s2"
      assert within(second, fn -> Oplog.log_id() end)
    end
  end

  describe "an owner that ended without a release" do
    test "has its lease released after the grace", %{run: run} do
      databases = start_databases!(run, owner_grace_ms: 0)

      owner = start_owner(&lease/0)
      assert_receive {^owner, instance}, @timeout_ms
      write(instance, "x")

      Process.exit(owner, :kill)

      wait_until_reset(databases)

      assert Store.ended?(instance.id)

      second = lease()

      assert second.database == instance.database
      assert within(second, fn -> count(table(Module2)) end) == 0
    end

    test "keeps its lease during the grace", %{run: run} do
      start_databases!(run)

      owner = start_owner(&lease/0)
      assert_receive {^owner, instance}, @timeout_ms

      Process.exit(owner, :kill)
      wait_until(fn -> not Process.alive?(owner) end)

      # Long enough for a release at once to have begun.
      Process.sleep(100)

      refute Store.ended?(instance.id)
      write(instance, "x")

      release(owner)

      assert Store.ended?(instance.id)
    end
  end

  describe "a database whose connection breaks as its lease reports it empty" do
    test "is dropped", %{run: run, scratch: scratch} do
      databases = start_databases!(run)
      instance = lease()
      [{lease, %{slot: %{hold: hold}}}] = Map.to_list(:sys.get_state(databases).leases)

      log =
        capture_log(fn ->
          :sys.suspend(databases)
          Lease.release(lease)
          wait_until(fn -> not Process.alive?(lease) end, @timeout_ms)
          Process.exit(hold, :kill)
          wait_until(fn -> not Process.alive?(hold) end)
          :sys.resume(databases)

          wait_until(
            fn -> instance.database not in copies(scratch, run.database) end,
            @timeout_ms
          )
        end)

      assert log =~ "the connection that holds it broke"
      assert :sys.get_state(databases).idle == []
    end
  end

  describe "a unit that stops while its database is leased" do
    test "is logged, and its database is used again", %{run: run} do
      databases = start_databases!(run)
      instance = lease()
      [lease] = Map.keys(:sys.get_state(databases).leases)
      %{unit: unit} = :sys.get_state(lease)

      log =
        capture_log(fn ->
          Supervisor.stop(unit, :shutdown)
          :sys.get_state(lease)
          release_and_reset(databases, self())
        end)

      assert log =~ "what runs on the test database #{instance.database} stopped: shutdown"
      assert lease().database == instance.database
    end
  end

  describe "a lease whose process crashed" do
    test "has ended, and its database is dropped", %{run: run, scratch: scratch} do
      databases = start_databases!(run)
      instance = lease()

      [lease] = Map.keys(:sys.get_state(databases).leases)

      capture_log(fn ->
        Process.exit(lease, :kill)

        wait_until(fn -> instance.database not in copies(scratch, run.database) end, @timeout_ms)
      end)

      assert Store.ended?(instance.id)
      assert release(self()) == :ok
    end
  end

  describe "start_link/1" do
    test "stops the units and then the store when it's stopped", %{run: run} do
      start_databases!(run)
      instance = lease()
      supervisor = GenServer.whereis(instance.sync_supervisor)

      assert Store.running?()

      stop_supervised!(Databases)

      refute Process.alive?(supervisor)
      refute Store.running?()
    end
  end

  describe "a role that isn't a superuser" do
    @describetag :requires_superuser

    setup %{scratch: scratch, scratch_opts: scratch_opts} do
      role = scratch_opts[:database] <> "_role"
      quoted_role = Mapper.quote_identifier(role)

      Postgrex.query!(
        scratch,
        "CREATE ROLE #{quoted_role} LOGIN NOSUPERUSER CREATEDB PASSWORD 'secret'",
        []
      )

      on_exit(fn ->
        {:ok, maintenance} =
          scratch_opts
          |> Keyword.put(:database, "postgres")
          |> Postgrex.start_link()

        drop_copies(scratch_opts)
        Postgrex.query!(maintenance, "DROP ROLE #{quoted_role}", [])
        GenServer.stop(maintenance)
      end)

      Application.put_env(:hologram, :database,
        database: scratch_opts[:database],
        password: "secret",
        user: role
      )

      [role: role]
    end

    test "leases, empties and leases again", %{role: role, run: run} do
      databases = start_databases!(run)

      first = lease()

      assert within(first, fn -> Connection.query!("SELECT current_user::text", []).rows end) ==
               [[role]]

      write(first, "x")
      log_id = within(first, fn -> Oplog.log_id() end)

      release_and_reset(databases, self())

      second = lease()

      assert second.database == first.database
      assert within(second, fn -> count(table(Module2)) end) == 0
      assert within(second, fn -> Oplog.log_id() end) != log_id
    end

    test "has a database another role is connected to dropped", %{
      run: run,
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      start_databases!(run)
      first = lease()

      {:ok, connection} =
        scratch_opts
        |> Keyword.put(:database, first.database)
        |> Postgrex.start_link()

      Postgrex.query!(connection, "SELECT 1", [])

      log =
        capture_log(fn ->
          release(self())

          # It can't end the other role's session, so it can't drop the database either.
          assert lease().database == run.database <> "_run_0123abcd_s2"
        end)

      assert log =~ "the test database #{first.database} can't be used again"
      assert log =~ "the test database #{first.database} couldn't be dropped"
      assert first.database in copies(scratch, run.database)

      GenServer.stop(connection)
    end
  end
end
