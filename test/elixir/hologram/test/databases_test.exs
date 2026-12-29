defmodule Hologram.Test.DatabasesTest do
  # async: false - the store is one for the whole VM, and the database config is changed.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Test.Databases, except: [start_link: 1]

  alias DBConnection.Ownership
  alias Hologram.DB
  alias Hologram.DB.Config
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.Entity.Model
  alias Hologram.Job
  alias Hologram.MisuseError
  alias Hologram.Realtime
  alias Hologram.Realtime.Handshake
  alias Hologram.Realtime.SSE
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Realtime.Tombstone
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

    put_database_config(database: database)

    on_exit(fn ->
      try do
        drop_copies(scratch_opts)
      after
        if original_config do
          Application.put_env(:hologram, :database, original_config)
        else
          Application.delete_env(:hologram, :database)
        end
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

  # Without Postgrex's timeout, since a DROP DATABASE can take longer on a busy server. ExUnit's own
  # still bounds the cleanup.
  defp drop_copies(scratch_opts) do
    {:ok, maintenance} =
      scratch_opts
      |> Keyword.put(:database, "postgres")
      |> Postgrex.start_link()

    for copy <- copies(maintenance, scratch_opts[:database]) do
      Postgrex.query!(
        maintenance,
        "DROP DATABASE IF EXISTS #{Mapper.quote_identifier(copy)} WITH (FORCE)",
        [],
        timeout: :infinity
      )
    end

    GenServer.stop(maintenance)
  end

  defp pool_running?(instance), do: GenServer.whereis(instance.pool) != nil

  defp put_allow_connections(connection, database, allow?) do
    quoted_database = Mapper.quote_identifier(database)

    Postgrex.query!(
      connection,
      "ALTER DATABASE #{quoted_database} ALLOW_CONNECTIONS #{allow?}",
      []
    )
  end

  # Changes the given options only, so the rest of the configuration still says where the server is.
  # It's resolved first, since a :url would win over the options.
  defp put_database_config(opts) do
    config =
      :hologram
      |> Application.get_env(:database, [])
      |> Config.resolve!(Hologram.env())
      |> Keyword.merge(opts)

    Application.put_env(:hologram, :database, config)
  end

  defp put_env_until_exit(key, value) do
    outer_env = Application.fetch_env(:hologram, key)
    Application.put_env(:hologram, key, value)

    on_exit(fn ->
      case outer_env do
        {:ok, outer_value} -> Application.put_env(:hologram, key, outer_value)
        :error -> Application.delete_env(:hologram, key)
      end
    end)
  end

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

  # Starts a process that holds the sandbox's connection in a transaction until it's killed. Returns once
  # it has written.
  defp start_transaction(instance) do
    test_pid = self()

    pid =
      spawn(fn ->
        Instance.put_current(instance)

        Connection.transaction(fn ->
          %{c: "left"}
          |> Module2.new()
          |> DB.create!()

          send(test_pid, {:written, self()})
          Process.sleep(:infinity)
        end)
      end)

    on_exit(fn -> Process.exit(pid, :kill) end)
    assert_receive {:written, ^pid}, @timeout_ms

    pid
  end

  defp table(module), do: ~s("hologram_data"."#{Mapper.table_name(module)}")

  # Waits until the sandbox's pool has the given number of connections, one of which is leased.
  defp wait_until_connected(sandbox, count) do
    wait_until(
      fn ->
        [%{ready_conn_count: ready} | _proxies] =
          DBConnection.get_connection_metrics(sandbox.pool, pool: Ownership)

        ready == count - 1
      end,
      @timeout_ms
    )
  end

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

  describe "budget/2" do
    test "gives each kind its part of the connections" do
      # 100 - 10 spare: a third for sandboxes, the rest by 8.
      assert budget(100, 64) == %{sandboxes: 30, slots: 7}
    end

    test "gives each kind no more than the tests that run at once" do
      assert budget(100, 5) == %{sandboxes: 5, slots: 5}
      assert budget(100, 1) == %{sandboxes: 1, slots: 2}
    end

    test "gives 1 sandbox and 2 databases when there are no connections left" do
      assert budget(10, 8) == %{sandboxes: 1, slots: 2}
      assert budget(-5, 8) == %{sandboxes: 1, slots: 2}
    end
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

    test "waits for a free database once a unit can't be started", %{run: run, scratch: scratch} do
      databases = start_databases!(run, ready_ms: 3_000)

      first = start_owner(&lease/0)
      assert_receive {^first, first_instance}, @timeout_ms

      second = start_owner(&lease/0)
      assert_receive {^second, second_instance}, @timeout_ms

      third = start_owner(&lease/0)
      assert_receive {^third, third_instance}, @timeout_ms

      release(third)
      wait_until(fn -> map_size(:sys.get_state(databases).leases) == 2 end, @timeout_ms)
      put_allow_connections(scratch, third_instance.database, false)

      log =
        capture_log(fn ->
          waiting = start_owner(&lease/0)

          wait_until(fn -> :sys.get_state(databases).budget.slots == 2 end, @timeout_ms)
          wait_until(fn -> map_size(:sys.get_state(databases).leases) == 2 end, @timeout_ms)
          refute_receive {^waiting, _instance}, 200

          release(first)

          assert_receive {^waiting, instance}, @timeout_ms
          assert instance.database == first_instance.database
          assert within(second_instance, fn -> count(table(Module2)) end) == 0
        end)

      assert log =~ "no more than 2 test databases are used at once"
      assert log =~ third_instance.database
    end

    test "has those whose units can't be started wait in the order asked", %{
      run: run,
      scratch: scratch
    } do
      databases = start_databases!(run, ready_ms: 3_000)

      [first, second | rest] =
        for _n <- 1..4 do
          owner = start_owner(&lease/0)
          assert_receive {^owner, instance}, @timeout_ms

          {owner, instance}
        end

      for {owner, _instance} <- rest, do: release(owner)
      wait_until(fn -> map_size(:sys.get_state(databases).leases) == 2 end, @timeout_ms)

      for {_owner, instance} <- rest do
        put_allow_connections(scratch, instance.database, false)
      end

      capture_log(fn ->
        asked =
          for count <- 3..4 do
            owner = start_owner(&lease/0)

            wait_until(
              fn -> map_size(:sys.get_state(databases).leases) == count end,
              @timeout_ms
            )

            owner
          end

        wait_until(
          fn ->
            %{queue: queue} = :sys.get_state(databases)

            queue
            |> :queue.to_list()
            |> Enum.map(& &1.owner) == asked
          end,
          @timeout_ms
        )

        wait_until(fn -> map_size(:sys.get_state(databases).leases) == 2 end, @timeout_ms)

        for {{owner, instance}, waiting} <- Enum.zip([first, second], asked) do
          release(owner)

          assert_receive {^waiting, waiting_instance}, @timeout_ms
          assert waiting_instance.database == instance.database
        end
      end)
    end

    test "uses the database of a unit that couldn't be started last", %{run: run} do
      databases = start_databases!(run)

      first = start_owner(&lease/0)
      assert_receive {^first, first_instance}, @timeout_ms

      second = start_owner(&lease/0)
      assert_receive {^second, second_instance}, @timeout_ms

      release(first)
      wait_until(fn -> length(:sys.get_state(databases).idle) == 1 end, @timeout_ms)

      # As if the unit of the second one had failed, whose reset ends after the first one's.
      :sys.replace_state(databases, fn state ->
        [lease] = Map.keys(state.leases)

        put_in(state.leases[lease].status, :failed)
      end)

      release(second)
      wait_until(fn -> length(:sys.get_state(databases).idle) == 2 end, @timeout_ms)

      assert Enum.map(:sys.get_state(databases).idle, & &1.database) == [
               first_instance.database,
               second_instance.database
             ]

      assert lease().database == first_instance.database
    end

    test "raises when a unit can't be started while one other database is leased", %{
      run: run,
      scratch: scratch
    } do
      databases = start_databases!(run, ready_ms: 3_000)

      first = start_owner(&lease/0)
      assert_receive {^first, _instance}, @timeout_ms

      second = start_owner(&lease/0)
      assert_receive {^second, second_instance}, @timeout_ms

      release(second)
      wait_until(fn -> map_size(:sys.get_state(databases).leases) == 1 end, @timeout_ms)
      put_allow_connections(scratch, second_instance.database, false)

      capture_log(fn ->
        assert_raise RuntimeError, ~r/#{second_instance.database}/, fn -> lease() end
      end)

      put_allow_connections(scratch, second_instance.database, true)
      wait_until(fn -> map_size(:sys.get_state(databases).leases) == 1 end, @timeout_ms)

      assert lease().database == second_instance.database
    end

    test "raises when no unit can be started", %{run: run, scratch: scratch} do
      databases = start_databases!(run, ready_ms: 3_000)

      leases =
        for _n <- 1..3 do
          owner = start_owner(&lease/0)
          assert_receive {^owner, instance}, @timeout_ms

          {owner, instance}
        end

      for {owner, _instance} <- leases, do: release(owner)
      wait_until_reset(databases)

      for {_owner, instance} <- leases do
        put_allow_connections(scratch, instance.database, false)
      end

      log =
        capture_log(fn ->
          owners = for _n <- 1..3, do: start_owner(fn -> catch_error(lease()) end)

          for owner <- owners do
            assert_receive {^owner, %RuntimeError{message: message}}, @timeout_ms
            assert message =~ "wasn't connected to within 3000 ms"
          end
        end)

      refute log =~ "test databases are used at once"
      assert :sys.get_state(databases).budget.slots == 4
    end

    test "raises when a unit can't be started for a process released meanwhile", %{
      run: run,
      scratch: scratch
    } do
      databases = start_databases!(run, ready_ms: 3_000)

      for _n <- 1..2 do
        owner = start_owner(&lease/0)
        assert_receive {^owner, _instance}, @timeout_ms
      end

      third = start_owner(&lease/0)
      assert_receive {^third, third_instance}, @timeout_ms

      release(third)
      wait_until(fn -> map_size(:sys.get_state(databases).leases) == 2 end, @timeout_ms)
      put_allow_connections(scratch, third_instance.database, false)

      capture_log(fn ->
        released = start_owner(fn -> catch_error(lease()) end)
        wait_until(fn -> map_size(:sys.get_state(databases).leases) == 3 end, @timeout_ms)
        release(released)

        assert_receive {^released, %RuntimeError{message: message}}, @timeout_ms
        assert message =~ third_instance.database
      end)

      assert :queue.is_empty(:sys.get_state(databases).queue)
      assert :sys.get_state(databases).budget.slots == 4
    end

    test "raises in an app without entities, before it connects" do
      Model.put_facts([], [], nil)
      on_exit(&reset_model_caches/0)
      start_supervised!({Databases, database_opts: []})

      expected_msg =
        "there's no database to give the test, because the app has no entity types. Use " <>
          "the app's own test setup, like Ecto's sandbox"

      assert_error RuntimeError, expected_msg, fn -> lease() end
    end

    test "raises when the test run has no databases" do
      ran_key = {DatabaseBootstrap, :ran}
      ran = :persistent_term.get(ran_key, nil)
      on_exit(fn -> if ran, do: :persistent_term.put(ran_key, ran) end)
      :persistent_term.erase(ran_key)

      start_supervised!(Databases)

      expected_msg =
        "no database can be leased: the test run has none. An app with entity types gets " <>
          "one from Hologram.Test.setup/0, called from its test helper"

      assert_error RuntimeError, expected_msg, fn -> lease() end
    end

    test "raises when no lessor runs" do
      expected_msg =
        "no database can be leased: the process that leases them isn't running. " <>
          "Either the test helper doesn't call Hologram.Test.setup/0, which starts it, or " <>
          "it crashed, which its log tells"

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

  describe "lease_sandbox/1" do
    test "returns a sandbox on a database of its own", %{run: run, scratch: scratch} do
      start_databases!(run)

      assert copies(scratch, run.database) == []

      instance = lease_sandbox()

      assert instance.database == run.database <> "_run_0123abcd_sb"
      assert instance.mode == :sandbox

      assert copies(scratch, run.database) ==
               [run.database <> "_run_0123abcd_sb", run.database <> "_run_0123abcd_t"]

      assert within(instance, fn ->
               Connection.query!("SELECT current_database()::text", []).rows
             end) ==
               [[instance.database]]

      write(instance, "x")

      assert within(instance, fn -> count(table(Module2)) end) == 1
    end

    test "records the owner, and gives it the relay as its group leader", %{run: run} do
      start_databases!(run)

      instance = lease_sandbox()

      assert Store.owned(self()) == instance
      assert Store.leased(instance.id) == instance
      assert Instance.current!() == instance
      assert Process.group_leader() == Store.relay(instance.id)
    end

    test "has the database marked and held", %{run: run, scratch: scratch} do
      start_databases!(run, max_cases: 1)
      instance = lease_sandbox()

      comment_statement = """
      SELECT pg_catalog.shobj_description("oid", 'pg_database')
      FROM pg_catalog.pg_database WHERE "datname" = $1
      """

      assert Postgrex.query!(scratch, comment_statement, [instance.database]).rows ==
               [[DatabaseBootstrap.mark()]]

      sessions_statement =
        "SELECT count(*) FROM pg_stat_activity WHERE datname = $1 AND backend_type = 'client backend'"

      # The pool's connection and the one that holds it.
      assert Postgrex.query!(scratch, sessions_statement, [instance.database]).rows == [[2]]
    end

    test "gives leases at the same time transactions of their own", %{run: run} do
      start_databases!(run)

      instances =
        for _n <- 1..3 do
          owner = start_owner(&lease_sandbox/0)
          assert_receive {^owner, instance}, @timeout_ms

          instance
        end

      write(hd(instances), "x")

      assert Enum.map(instances, fn instance ->
               within(instance, fn -> count(table(Module2)) end)
             end) == [1, 0, 0]
    end

    test "passes over a waiting process that has ended", %{run: run} do
      databases = start_databases!(run, max_cases: 1)

      first = start_owner(&lease_sandbox/0)
      assert_receive {^first, _instance}, @timeout_ms

      ended = start_owner(&lease_sandbox/0)
      refute_receive {^ended, _instance}, 200
      Process.exit(ended, :kill)
      wait_until(fn -> map_size(:sys.get_state(databases).sandboxes) == 1 end)

      waiting = start_owner(&lease_sandbox/0)
      refute_receive {^waiting, _instance}, 200

      release(first)

      assert_receive {^waiting, _instance}, @timeout_ms
    end

    test "waits for a release while every connection is leased, in the order asked", %{run: run} do
      start_databases!(run, max_cases: 1)

      first = start_owner(&lease_sandbox/0)
      assert_receive {^first, _instance}, @timeout_ms

      second = start_owner(&lease_sandbox/0)
      refute_receive {^second, _instance}, 200

      third = start_owner(&lease_sandbox/0)
      refute_receive {^third, _instance}, 200

      release(first)

      assert_receive {^second, _instance}, @timeout_ms
      refute_received {^third, _instance}

      release(second)

      assert_receive {^third, _instance}, @timeout_ms
    end

    test "isn't held up by tests that wait for a database", %{run: run} do
      start_databases!(run, max_cases: 2)

      for _n <- 1..2 do
        owner = start_owner(&lease/0)
        assert_receive {^owner, _instance}, @timeout_ms
      end

      waiting = start_owner(&lease/0)
      refute_receive {^waiting, _instance}, 200

      assert lease_sandbox().mode == :sandbox
    end

    test "has the budget the first lease worked out, when that is a database's", %{run: run} do
      # So many tests at once that the server's connections decide.
      databases = start_databases!(run, max_cases: 1_000)

      lease()
      budget = :sys.get_state(databases).budget
      sandbox = lease_sandbox()

      assert :sys.get_state(databases).budget == budget

      wait_until_connected(sandbox, budget.sandboxes)
    end

    test "has the budget the first lease worked out, when that is a sandbox's", %{run: run} do
      databases = start_databases!(run, max_cases: 1_000)

      sandbox = lease_sandbox()
      budget = :sys.get_state(databases).budget

      # By then the server has fewer free connections than when the budget was worked out.
      wait_until_connected(sandbox, budget.sandboxes)

      lease()

      assert :sys.get_state(databases).budget == budget
    end

    test "raises when the sandbox database can't be made, and goes on", %{
      run: run,
      scratch: scratch
    } do
      start_databases!(run)

      # Its name is taken.
      database = run.database <> "_run_0123abcd_sb"
      quoted_database = Mapper.quote_identifier(database)
      Postgrex.query!(scratch, "CREATE DATABASE #{quoted_database} TEMPLATE template0", [])

      assert_raise Postgrex.Error, ~r/already exists/, fn -> lease_sandbox() end

      Postgrex.query!(scratch, "DROP DATABASE #{quoted_database}", [])

      assert lease_sandbox().database == database
    end

    test "starts the pool again when it stopped", %{run: run} do
      databases = start_databases!(run)
      first = lease_sandbox()
      %{sandbox_pool: pool} = :sys.get_state(databases)

      GenServer.stop(pool, :shutdown)
      wait_until(fn -> :sys.get_state(databases).sandbox_pool == nil end)

      second = lease_sandbox()
      write(second, "x")

      assert within(second, fn -> count(table(Module2)) end) == 1
      assert release(self()) == :ok
      assert Store.ended?(first.id)
    end

    test "raises when the pool gets no connection, and goes on", %{run: run, scratch: scratch} do
      databases = start_databases!(run, connect_grace_ms: 200, ready_ms: 200)
      first = lease_sandbox()
      %{sandbox_pool: pool} = :sys.get_state(databases)

      GenServer.stop(pool, :shutdown)
      wait_until(fn -> :sys.get_state(databases).sandbox_pool == nil end)
      put_allow_connections(scratch, first.database, false)

      log =
        capture_log(fn ->
          waiting =
            for _n <- 1..2, do: start_owner(fn -> catch_error(lease_sandbox()) end)

          for owner <- waiting do
            assert_receive {^owner, %Postgrex.Error{postgres: %{message: message}}}, @timeout_ms
            assert message =~ "is not currently accepting connections"
          end
        end)

      refute log =~ "terminating"
      assert %{sandbox_pool: nil, sandboxes: sandboxes} = :sys.get_state(databases)
      assert Map.keys(sandboxes) == [first.owner]

      put_allow_connections(scratch, first.database, true)
      second = lease_sandbox()
      write(second, "x")

      assert within(second, fn -> count(table(Module2)) end) == 1
    end

    test "waits for a pool that connects after another connection couldn't", %{
      run: run,
      scratch: scratch
    } do
      databases = start_databases!(run, connect_grace_ms: 60_000, ready_ms: 200)
      test_pid = self()

      first = lease_sandbox()
      %{sandbox_pool: first_pool} = :sys.get_state(databases)

      GenServer.stop(first_pool, :shutdown)
      wait_until(fn -> :sys.get_state(databases).sandbox_pool == nil end)
      put_allow_connections(scratch, first.database, false)

      :sys.install(
        databases,
        {fn
           checked, {:in, {:check_sandbox_pool, pool}}, _process when pool != first_pool ->
             send(test_pid, {:checked, pool})
             checked

           checked, _event, _process ->
             checked
         end, nil}
      )

      capture_log(fn ->
        waiting = start_owner(&lease_sandbox/0)
        assert_receive {:checked, pool}, @timeout_ms

        # Answered once the check is done.
        assert %{sandbox_connected?: false, sandbox_pool: ^pool} = :sys.get_state(databases)

        put_allow_connections(scratch, first.database, true)
        assert_receive {^waiting, %Instance{}}, @timeout_ms

        # The grace's end.
        send(databases, {:sandbox_pool_failed, pool, RuntimeError.exception("failed")})
        assert %{sandbox_pool: ^pool} = :sys.get_state(databases)
        assert Process.alive?(pool)
      end)
    end

    test "counts a pool as connected by the sandboxes started on it", %{
      run: run,
      scratch: scratch
    } do
      databases = start_databases!(run)
      first = lease_sandbox()

      GenServer.stop(:sys.get_state(databases).sandbox_pool, :shutdown)
      wait_until(fn -> :sys.get_state(databases).sandbox_pool == nil end)
      put_allow_connections(scratch, first.database, false)

      capture_log(fn ->
        released = start_owner(fn -> catch_error(lease_sandbox()) end)
        wait_until(fn -> map_size(:sys.get_state(databases).sandboxes) == 2 end)

        # As from one of the earlier pool that was released while it waited.
        send(databases, {:sandbox_ready, self()})
        refute :sys.get_state(databases).sandbox_connected?

        # Its connection comes after it was released.
        release(released)
        put_allow_connections(scratch, first.database, true)
        wait_until(fn -> :sys.get_state(databases).sandbox_connected? end, @timeout_ms)
      end)
    end

    test "waits when the pool is only slow to connect", %{run: run} do
      databases = start_databases!(run, ready_ms: 1)

      assert lease_sandbox().owner in Map.keys(:sys.get_state(databases).sandboxes)
    end

    test "raises in an app without entities, before it connects" do
      Model.put_facts([], [], nil)
      on_exit(&reset_model_caches/0)
      start_supervised!({Databases, database_opts: []})

      expected_msg =
        "there's no database to give the test, because the app has no entity types. Use " <>
          "the app's own test setup, like Ecto's sandbox"

      assert_error RuntimeError, expected_msg, fn -> lease_sandbox() end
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

      [{_id, run_pid, _type, _modules}] = Supervisor.which_children(instance.runs)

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

    test "waits for a stream that is still opening, which ends without an error", %{run: run} do
      for module <- [Hologram.PubSub, Handshake, SubscriptionRegistry, Tombstone] do
        wait_for_process_cleanup(module)
      end

      start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})
      start_supervised!(Handshake)
      start_supervised!(SubscriptionRegistry)
      start_supervised!(Tombstone)

      start_databases!(run)
      instance = lease()
      test_pid = self()

      conn =
        :get
        |> Plug.Test.conn("/?instance_id=my-instance&handshake_id=my-handshake")
        |> Plug.Test.init_test_session(%{hologram_session_id: "my-session"})

      log =
        capture_log(fn ->
          {stream, ref} =
            spawn_monitor(fn ->
              Instance.put_current(instance)
              SSE.stream(conn, server_wait_ms: @timeout_ms)
              send(test_pid, {:stream_ended, pool_running?(instance)})
            end)

          on_exit(fn -> Process.exit(stream, :kill) end)
          wait_until(fn -> :sys.get_state(Handshake).waiters != %{} end)

          # Stashed once the release waits for the stream, well within the time it waits.
          stashing =
            Task.async(fn ->
              Process.sleep(500)
              expires_at = System.system_time(:millisecond) + Handshake.stash_ttl_ms()

              Handshake.insert(
                "my-handshake",
                [],
                {"my-instance", "my-session", nil},
                expires_at
              )
            end)

          release(self())
          Task.await(stashing)

          assert_receive {:DOWN, ^ref, :process, ^stream, reason}, @timeout_ms
          assert reason == :normal
        end)

      assert log == ""
      assert_received {:stream_ended, true}
    end

    test "marks the lease as ending before its streams are told to close", %{run: run} do
      wait_for_process_cleanup(Hologram.PubSub)
      start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})
      start_databases!(run)
      instance = lease()
      test_pid = self()

      spawn(fn ->
        Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.streams_topic(instance))
        send(test_pid, :subscribed)

        receive do
          {:close, :lease_ended} ->
            send(test_pid, {:closed, Store.ending?(instance.id), Store.ended?(instance.id)})
        end
      end)

      assert_receive :subscribed
      refute Store.ending?(instance.id)

      release(self())

      assert_received {:closed, true, false}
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
        ~s(DROP MATERIALIZED VIEW "hologram_system"."sync_token_renewed_on_dump_restore"),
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
      assert within(second, fn -> Oplog.sync_tokens_digest() end)
    end
  end

  describe "release/2 of a sandbox" do
    test "rolls back what was written, and gives its connection to a later lease", %{run: run} do
      start_databases!(run, max_cases: 1)

      first = lease_sandbox()
      write(first, "x")

      backend = fn -> Connection.query!("SELECT pg_backend_pid()", []).rows end
      first_backend = within(first, backend)

      assert release(self()) == :ok
      assert Store.ended?(first.id)
      refute Process.alive?(first.owner)
      assert_raise MisuseError, ~r/has ended/, fn -> Instance.current!() end

      second = lease_sandbox()

      assert second.id != first.id
      assert within(second, fn -> count(table(Module2)) end) == 0
      assert within(second, backend) == first_backend
    end

    test "ends the sharing", %{run: run} do
      start_databases!(run)
      instance = lease_sandbox()
      Store.put_shared(instance)

      release(self())

      assert Store.shared() == nil
    end

    test "closes the streams before the lease ends, and again after", %{run: run} do
      wait_for_process_cleanup(Hologram.PubSub)
      start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})
      start_databases!(run)
      instance = lease_sandbox()
      test_pid = self()

      spawn(fn ->
        Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.streams_topic(instance))
        send(test_pid, :subscribed)

        receive do
          {:close, _reason} = message -> send(test_pid, {message, :first})
        end

        receive do
          {:close, _reason} = message -> send(test_pid, {message, Store.ended?(instance.id)})
        end
      end)

      assert_receive :subscribed

      release(self())

      assert_receive {{:close, :lease_ended}, :first}
      assert_receive {{:close, :lease_ended}, true}
    end

    test "disconnects a connection that a process left in a transaction, without waiting for it",
         %{run: run} do
      start_databases!(run, max_cases: 1)
      first = lease_sandbox()
      leftover = start_transaction(first)

      capture_log(fn ->
        assert release(self()) == :ok

        assert Process.alive?(leftover)
        refute Process.alive?(first.owner)

        # It waits for the connection to be made again, so the disconnection has been logged by then.
        send(self(), {:second, lease_sandbox()})
      end)

      assert_received {:second, second}

      assert within(second, fn -> count(table(Module2)) end) == 0
    end

    test "doesn't wait for a connection when the sandbox lost its own", %{
      run: run,
      scratch: scratch
    } do
      start_databases!(run, max_cases: 1)

      first = start_owner(&lease_sandbox/0)
      assert_receive {^first, instance}, @timeout_ms

      [[backend]] =
        within(instance, fn -> Connection.query!("SELECT pg_backend_pid()", []).rows end)

      second = start_owner(&lease_sandbox/0)
      refute_receive {^second, _instance}, 200

      capture_log(fn ->
        Postgrex.query!(scratch, "SELECT pg_terminate_backend($1)", [backend])

        # Its connection goes to the one that waits.
        spawn(fn ->
          try do
            Postgrex.query(instance.pool, "SELECT 1", [], caller: instance.owner)
          catch
            :exit, _reason -> :ok
          end
        end)

        assert_receive {^second, _instance}, @timeout_ms

        assert release(first) == :ok
      end)

      assert Store.ended?(instance.id)
      refute Process.alive?(instance.owner)
    end

    test "refuses a process left from the test", %{run: run} do
      start_databases!(run, max_cases: 1)
      instance = lease_sandbox()
      test_pid = self()

      leftover =
        spawn(fn ->
          write(instance, "x")
          Instance.put_current(instance)
          send(test_pid, {self(), :written})

          receive do
            :go_on -> :ok
          end

          result =
            try do
              Connection.query!("SELECT 1", [])
            rescue
              error -> error
            end

          send(test_pid, {self(), result})
        end)

      assert_receive {^leftover, :written}, @timeout_ms

      release(self())
      send(leftover, :go_on)

      assert_receive {^leftover, %MisuseError{message: message}}, @timeout_ms
      assert message =~ "has ended"

      # What got past that.
      assert {:error, %DBConnection.OwnershipError{}} =
               Postgrex.query(instance.pool, "SELECT 1", [], caller: instance.owner)
    end

    test "returns :ok when a process was killed in a transaction", %{run: run} do
      start_databases!(run, max_cases: 1)
      first = lease_sandbox()
      holder = start_transaction(first)

      capture_log(fn ->
        Process.exit(holder, :kill)
        wait_until(fn -> not Process.alive?(holder) end)

        assert release(self()) == :ok
      end)

      refute Process.alive?(first.owner)

      second = lease_sandbox()

      assert within(second, fn -> count(table(Module2)) end) == 0
    end

    test "ends the process's wait for one, and the connection goes to the next", %{run: run} do
      databases = start_databases!(run, max_cases: 1)

      first = start_owner(&lease_sandbox/0)
      assert_receive {^first, _instance}, @timeout_ms

      waiting = start_owner(fn -> catch_error(lease_sandbox()) end)
      wait_until(fn -> map_size(:sys.get_state(databases).sandboxes) == 2 end)

      assert release(waiting) == :ok

      assert_receive {^waiting, %RuntimeError{message: message}}
      assert message == "the lease was released before it was given"

      next = start_owner(&lease_sandbox/0)
      refute_receive {^next, _instance}, 200

      release(first)

      assert_receive {^next, _instance}, @timeout_ms
    end

    test "ends the process's lease of a database too", %{run: run} do
      start_databases!(run)
      sandbox = lease_sandbox()
      own = lease()

      assert release(self()) == :ok

      assert Store.ended?(sandbox.id)
      assert Store.ended?(own.id)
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

  describe "a sandbox's owner that ended without a release" do
    test "has it released after the grace", %{run: run} do
      databases = start_databases!(run, max_cases: 1, owner_grace_ms: 0)

      owner = start_owner(&lease_sandbox/0)
      assert_receive {^owner, instance}, @timeout_ms
      write(instance, "x")

      Process.exit(owner, :kill)

      wait_until(fn -> :sys.get_state(databases).sandboxes == %{} end)

      assert Store.ended?(instance.id)

      second = lease_sandbox()

      assert within(second, fn -> count(table(Module2)) end) == 0
    end

    test "keeps it during the grace", %{run: run} do
      start_databases!(run)

      owner = start_owner(&lease_sandbox/0)
      assert_receive {^owner, instance}, @timeout_ms

      Process.exit(owner, :kill)
      wait_until(fn -> not Process.alive?(owner) end)

      # Long enough for a release at once to have begun.
      Process.sleep(100)

      refute Store.ended?(instance.id)
      write(instance, "x")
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

  describe "a sandbox whose connection was lost in a query" do
    @tag :capture_log
    test "refuses what comes after, so nothing is committed", %{run: run, scratch: scratch} do
      start_databases!(run, max_cases: 1)
      first = lease_sandbox()

      [[backend]] =
        within(first, fn -> Connection.query!("SELECT pg_backend_pid()", []).rows end)

      Postgrex.query!(scratch, "SELECT pg_terminate_backend($1)", [backend])

      assert {:error, _error} = within(first, fn -> Connection.query("SELECT 1", []) end)

      # A plain statement, since a write of an entity type starts with a savepoint, which fails on a
      # connection in no transaction anyway.
      create_table = fn -> Connection.query("CREATE TABLE left_behind (id integer)", []) end

      assert within(first, fn ->
               assert_raise MisuseError,
                            ~r/^the test's database connection was lost/,
                            create_table
             end)

      assert release(self()) == :ok

      table_exists = fn ->
        Connection.query!("SELECT to_regclass('left_behind') IS NOT NULL", []).rows
      end

      assert within(lease_sandbox(), table_exists) == [[false]]
    end
  end

  describe "a sandbox whose connection's owner crashed" do
    test "has ended", %{run: run} do
      databases = start_databases!(run, max_cases: 1)
      first = lease_sandbox()
      write(first, "x")

      capture_log(fn ->
        Process.exit(first.owner, :kill)
        wait_until(fn -> :sys.get_state(databases).sandboxes == %{} end)

        assert Store.ended?(first.id)

        second = lease_sandbox()

        assert within(second, fn -> count(table(Module2)) end) == 0
      end)
    end

    test "has its streams closed", %{run: run} do
      wait_for_process_cleanup(Hologram.PubSub)
      start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})
      start_databases!(run, max_cases: 1)
      instance = lease_sandbox()
      Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.streams_topic(instance))

      capture_log(fn ->
        Process.exit(instance.owner, :kill)

        assert_receive {:close, :lease_ended}
      end)
    end
  end

  describe "a sandbox whose store crashed" do
    test "has its owner end without a crash", %{run: run} do
      # A killed store leaves its flags set, which has the next test look for an instance in a table that
      # is gone. One that is stopped clears them.
      on_exit(fn ->
        {:ok, store} = Store.start_link()
        GenServer.stop(store)
      end)

      databases =
        start_supervised!(
          Supervisor.child_spec({Databases, max_cases: 1, run: run}, restart: :temporary)
        )

      instance = lease_sandbox()
      %{store: store} = :sys.get_state(databases)
      databases_ref = Process.monitor(databases)
      owner_ref = Process.monitor(instance.owner)

      capture_log(fn ->
        # Held back until the registry is gone too, since the owner is released right after.
        :sys.suspend(databases)
        Process.exit(store, :kill)
        wait_until(fn -> Process.whereis(Store.registry()) == nil end, @timeout_ms)
        :sys.resume(databases)

        assert_receive {:DOWN, ^owner_ref, :process, _pid, reason}, @timeout_ms
        assert reason == :normal
        assert_receive {:DOWN, ^databases_ref, :process, ^databases, :killed}, @timeout_ms
      end)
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
    test "has its streams closed", %{run: run, scratch: scratch} do
      wait_for_process_cleanup(Hologram.PubSub)
      start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})
      databases = start_databases!(run)
      instance = lease()
      Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.streams_topic(instance))

      [lease] = Map.keys(:sys.get_state(databases).leases)

      capture_log(fn ->
        Process.exit(lease, :kill)

        assert_receive {:close, :lease_ended}, @timeout_ms
        wait_until(fn -> instance.database not in copies(scratch, run.database) end, @timeout_ms)
      end)
    end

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

    test "closes the streams before the units stop when it's stopped", %{run: run} do
      wait_for_process_cleanup(Hologram.PubSub)
      start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})
      start_databases!(run)
      instance = lease()
      test_pid = self()

      stream =
        spawn(fn ->
          Phoenix.PubSub.subscribe(Hologram.PubSub, Realtime.streams_topic(instance))
          send(test_pid, :subscribed)

          receive do
            {:close, _reason} = message ->
              # The unit has to wait for the stream, not only tell it.
              Process.sleep(100)
              send(test_pid, {message, pool_running?(instance)})
          end
        end)

      on_exit(fn -> Process.exit(stream, :kill) end)
      assert_receive :subscribed

      stop_supervised!(Databases)

      assert_received {{:close, :lease_ended}, true}
    end

    test "ends the sandboxes and stops their pool when it's stopped", %{run: run} do
      databases = start_databases!(run)
      instance = lease_sandbox()
      %{sandbox_database: %{hold: hold}, sandbox_pool: pool} = :sys.get_state(databases)

      stop_supervised!(Databases)

      refute Process.alive?(instance.owner)
      refute Process.alive?(pool)
      refute Process.alive?(hold)
      refute Store.running?()
    end
  end

  describe "start_under!/2" do
    setup do
      %{
        supervisor:
          start_supervised!(%{
            id: :supervisor,
            start: {Supervisor, :start_link, [[], [strategy: :one_for_one]]},
            type: :supervisor
          })
      }
    end

    test "starts the lessor under the supervisor, with the options", %{
      run: run,
      supervisor: supervisor
    } do
      assert start_under!(supervisor, name: :my_lessor, run: run) == :ok

      lessor = Process.whereis(:my_lessor)

      assert [{_id, ^lessor, :worker, _modules}] = Supervisor.which_children(supervisor)
      assert :sys.get_state(lessor).opts[:run] == run
    end

    test "has a process that belongs to no test refused", %{run: run, supervisor: supervisor} do
      assert Instance.current!() == Instance.default()

      start_under!(supervisor, run: run)

      assert_raise MisuseError, ~r/^this process belongs to no test/, fn ->
        Instance.current!()
      end
    end

    test "has no process refused with the :shared_test_database setting", %{
      run: run,
      supervisor: supervisor
    } do
      put_env_until_exit(:shared_test_database, true)

      start_under!(supervisor, run: run)

      assert Store.running?()
      refute Store.refusing?()
    end

    test "has processes refused when the setting isn't true", %{run: run, supervisor: supervisor} do
      put_env_until_exit(:shared_test_database, false)

      start_under!(supervisor, run: run)

      assert Store.refusing?()
    end

    test "has no process refused in an app without entities", %{run: run, supervisor: supervisor} do
      Model.put_facts([], [], nil)
      on_exit(&reset_model_caches/0)

      start_under!(supervisor, run: run)

      assert Store.running?()
      refute Store.refusing?()
    end

    test "has the lessor not started again when it ends", %{run: run, supervisor: supervisor} do
      start_under!(supervisor, run: run)
      lessor = Process.whereis(Databases)
      ref = Process.monitor(lessor)

      capture_log(fn ->
        GenServer.stop(lessor, :crash)
        assert_receive {:DOWN, ^ref, :process, ^lessor, :crash}
      end)

      assert Supervisor.which_children(supervisor) == []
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

      put_database_config(password: "secret", user: role)

      [role: role]
    end

    test "leases, empties and leases again", %{role: role, run: run} do
      databases = start_databases!(run)

      first = lease()

      assert within(first, fn -> Connection.query!("SELECT current_user::text", []).rows end) ==
               [[role]]

      write(first, "x")
      sync_tokens_digest = within(first, fn -> Oplog.sync_tokens_digest() end)

      release_and_reset(databases, self())

      second = lease()

      assert second.database == first.database
      assert within(second, fn -> count(table(Module2)) end) == 0
      assert within(second, fn -> Oplog.sync_tokens_digest() end) != sync_tokens_digest
    end

    test "leases sandboxes", %{role: role, run: run} do
      start_databases!(run, max_cases: 1)

      first = lease_sandbox()

      assert within(first, fn -> Connection.query!("SELECT current_user::text", []).rows end) ==
               [[role]]

      write(first, "x")
      release(self())

      second = lease_sandbox()

      assert within(second, fn -> count(table(Module2)) end) == 0
    end

    test "has the budget its connection limit leaves", %{
      role: role,
      run: run,
      scratch: scratch
    } do
      quoted_role = Mapper.quote_identifier(role)
      Postgrex.query!(scratch, "ALTER ROLE #{quoted_role} CONNECTION LIMIT 26", [])
      databases = start_databases!(run, max_cases: 1_000)

      lease_sandbox()

      # The connection that asks is one of them, and 10 are spare.
      assert :sys.get_state(databases).budget == %{sandboxes: 5, slots: 2}
    end

    test "has a database another role is connected to dropped", %{
      run: run,
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      databases = start_databases!(run)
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

          # The drop comes with the end of the first lease.
          wait_until(fn -> map_size(:sys.get_state(databases).leases) == 1 end, @timeout_ms)
        end)

      assert log =~ "the test database #{first.database} can't be used again"
      assert log =~ "the test database #{first.database} couldn't be dropped"
      assert first.database in copies(scratch, run.database)

      GenServer.stop(connection)
    end
  end
end
