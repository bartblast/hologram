defmodule Hologram.DB.ConnectionTest do
  # async: false - the store is one for the whole VM, and a process of another test using the data
  # layer just as it stops would find its table gone.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureLog
  import Hologram.DB.Connection

  alias DBConnection.Ownership
  alias Ecto.Adapters.SQL.Sandbox
  alias Hologram.DatabaseError
  alias Hologram.DB
  alias Hologram.DB.Config
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.Protocol
  alias Hologram.MisuseError
  alias Hologram.Test.EctoRepo
  alias Hologram.Test.TCPProxy

  # Reaches the server outside the sandbox: this is the transaction machinery the sandbox
  # routes through, so it is tested on a real connection.
  @moduletag :database

  # Stand-ins for the errors PostgreSQL raises, carrying the fields Postgrex.Error renders - a real
  # deadlock needs two sessions crossing, which the scratch tier stages.
  @deadlock_error %Postgrex.Error{
    postgres: %{
      code: :deadlock_detected,
      message: "deadlock detected",
      pg_code: "40P01",
      severity: "ERROR"
    }
  }

  @insert_given_id_sql ~s|INSERT INTO "hologram_data"."test_fixtures_entity_module1" ("id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions") VALUES ($1, now(), now(), 0, now(), 0, now(), '{}')|

  @insert_returning_id_sql ~s|INSERT INTO "hologram_data"."test_fixtures_entity_module1" ("id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions") VALUES (gen_random_uuid(), now(), now(), 0, now(), 0, now(), '{}') RETURNING "id"|

  @lost_transaction_msg "the transaction was rolled back instead of committed - its connection was closed or a statement in it failed"

  @unique_violation_error %Postgrex.Error{
    postgres: %{
      code: :unique_violation,
      message: "duplicate key value violates unique constraint",
      pg_code: "23505",
      severity: "ERROR"
    }
  }

  defp count_by_id(id) do
    count_sql =
      ~s|SELECT count(*) FROM "hologram_data"."test_fixtures_entity_module1" WHERE "id" = $1|

    {:ok, %Postgrex.Result{rows: [[count]]}} = query(count_sql, [id])
    count
  end

  # Counts a run of the function under test and returns which run this is.
  defp count_run(runs) do
    Agent.get_and_update(runs, &{&1 + 1, &1 + 1})
  end

  defp delete_by_id(id) do
    delete_sql = ~s|DELETE FROM "hologram_data"."test_fixtures_entity_module1" WHERE "id" = $1|

    {:ok, _result} = query(delete_sql, [id])
    :ok
  end

  # Runs the function in a transaction with a short time limit, on a connection of its own, since the
  # driver closes it as the limit passes.
  defp run_with_time_limit(fun) do
    connection = start_supervised!({Postgrex, Config.connection_opts(pool_size: 1)})

    with_connection(connection, fn ->
      # The limit counts from the moment the transaction asks for the connection, so a connect still in
      # progress would spend it.
      {:ok, _result} = query("SELECT 1")

      transaction(fun, timeout: 1_000)
    end)
  end

  # Waits for the time limit of the transaction the calling process is in to pass and the driver to
  # close its connection, without sending anything on it.
  defp wait_until_closed do
    {:transaction, connection, 1} = Process.get({Hologram.DB.Connection, :transaction})

    wait_until(fn -> DBConnection.status(connection) == :error end, 5_000)
  end

  # DB.transaction/2's own tests run in the sandbox, where the outermost transaction is a
  # savepoint. These run it on a real outermost transaction, which ends with a commit or a
  # Postgrex rollback.
  describe "DB.transaction/2" do
    test "commits and returns {:ok, value} when the function returns {:ok, value}" do
      result =
        DB.transaction(fn ->
          {:ok, %Postgrex.Result{rows: [[id]]}} = query(@insert_returning_id_sql)
          {:ok, id}
        end)

      assert {:ok, inserted_id} = result
      assert count_by_id(inserted_id) == 1

      delete_by_id(inserted_id)
    end

    test "rolls back and returns {:error, reason} when the function returns {:error, reason}" do
      result =
        DB.transaction(fn ->
          {:ok, %Postgrex.Result{rows: [[id]]}} = query(@insert_returning_id_sql)
          Process.put(:inserted_id, id)
          {:error, :kept_out}
        end)

      assert result == {:error, :kept_out}
      assert count_by_id(Process.get(:inserted_id)) == 0
    end
  end

  describe "capture/1" do
    test "runs the function on the connection of the process that captured it" do
      {:ok, connection} =
        [parameters: [application_name: "my_app"]]
        |> Config.connection_opts()
        |> Postgrex.start_link()

      captured =
        with_connection(connection, fn ->
          capture(fn -> query("SELECT current_setting('application_name')") end)
        end)

      assert {:ok, %Postgrex.Result{rows: [["my_app"]]}} =
               captured
               |> Task.async()
               |> Task.await()

      GenServer.stop(connection)
    end

    test "runs the function in the test sandbox of the process that captured it" do
      captured =
        fn ->
          enter_sandbox()
          capture(&sandboxed?/0)
        end
        |> Task.async()
        |> Task.await()

      assert captured.()
      refute sandboxed?()
    end

    test "restores what the calling process's queries went through" do
      captured = capture(&sandboxed?/0)

      restored =
        fn ->
          enter_sandbox()
          {captured.(), sandboxed?()}
        end
        |> Task.async()
        |> Task.await()

      assert restored == {false, true}
    end

    test "is refused inside a transaction" do
      transaction(fn ->
        assert_raise MisuseError, "cannot hand a transaction to another process", fn ->
          capture(fn -> :ok end)
        end
      end)
    end
  end

  describe "checkout/2" do
    defp backend_pid do
      {:ok, %Postgrex.Result{rows: [[pid]]}} = query("SELECT pg_backend_pid()")

      pid
    end

    # A connection of its own, through a proxy that closes it once the driver sends a statement on it,
    # as a load balancer does with one that was idle for long.
    defp with_closing_connection(fun) do
      proxy = start_supervised!(TCPProxy)
      :ok = TCPProxy.open(proxy)

      {:ok, connection} =
        [pool_size: 1]
        |> Config.connection_opts()
        |> Keyword.merge(hostname: "localhost", port: TCPProxy.port(proxy))
        |> Postgrex.start_link()

      with_connection(connection, fn ->
        pid = backend_pid()
        :ok = TCPProxy.close_all_at_next_statement(proxy)

        ExUnit.CaptureLog.capture_log(fn -> fun.(pid) end)
      end)

      GenServer.stop(connection)
    end

    test "runs every query of the function on one connection" do
      pids = checkout(fn -> Enum.map(1..3, fn _index -> backend_pid() end) end)

      assert [_pid] = Enum.uniq(pids)
    end

    test "runs a transaction on the same connection" do
      assert {pid, {:ok, pid}} = checkout(fn -> {backend_pid(), transaction(&backend_pid/0)} end)
    end

    test "returns what the function returns and gives the connection back" do
      {:ok, connection} =
        [pool_size: 1]
        |> Config.connection_opts()
        |> Postgrex.start_link()

      with_connection(connection, fn ->
        pid = checkout(&backend_pid/0)

        assert backend_pid() == pid
      end)

      GenServer.stop(connection)
    end

    test "passes over a connection found closed" do
      with_closing_connection(fn closed_pid ->
        assert checkout(&backend_pid/0) != closed_pid
      end)
    end

    test "tells of a connection at hand and of one passed over" do
      test_pid = self()

      with_closing_connection(fn _closed_pid ->
        checkout(fn -> send(test_pid, :run) end,
          on_checkout: fn -> send(test_pid, :on_checkout) end,
          on_retry: fn -> send(test_pid, :on_retry) end
        )
      end)

      messages =
        Enum.map(1..4, fn _index ->
          assert_received message when is_atom(message)
          message
        end)

      assert messages == [:on_checkout, :on_retry, :on_checkout, :run]
    end

    test "tells of a connection at hand in the test sandbox" do
      test_pid = self()

      fn ->
        enter_sandbox()
        checkout(fn -> :ok end, on_checkout: fn -> send(test_pid, :on_checkout) end)
      end
      |> Task.async()
      |> Task.await()

      assert_received :on_checkout
    end

    test "stays on the connection of an enclosing transaction" do
      transaction(fn ->
        pid = backend_pid()

        assert checkout(fn -> {backend_pid(), in_transaction?()} end) == {pid, true}
      end)
    end

    test "checks none out in the test sandbox" do
      sandboxed =
        fn ->
          enter_sandbox()
          checkout(&sandboxed?/0)
        end
        |> Task.async()
        |> Task.await()

      assert sandboxed
    end
  end

  describe "in_transaction?/0" do
    test "is false outside a transaction" do
      refute in_transaction?()
    end

    test "is true inside a transaction" do
      assert transaction(fn -> in_transaction?() end) == {:ok, true}
    end

    test "is true inside a nested transaction" do
      assert transaction(fn -> transaction(fn -> in_transaction?() end) end) == {:ok, {:ok, true}}
    end

    test "is false in the sandbox outside a transaction" do
      task =
        Task.async(fn ->
          enter_sandbox()
          in_transaction?()
        end)

      refute Task.await(task)
    end

    test "is false on another connection routed from inside a transaction" do
      {:ok, connection} = Postgrex.start_link(Config.connection_opts())

      assert transaction(fn ->
               with_connection(connection, fn -> in_transaction?() end)
             end) == {:ok, false}

      GenServer.stop(connection)
    end
  end

  describe "inside an Ecto transaction" do
    setup do
      [repo_pid: EctoRepo.start_for_test!()]
    end

    defp assert_refused(fun) do
      assert {:ok, :refused} =
               EctoRepo.transaction(fn ->
                 assert_raise MisuseError, ~r/inside a Hologram\.Test\.EctoRepo transaction/, fun

                 :refused
               end)
    end

    test "execute/3 is refused" do
      {:ok, prepared} = prepare("SELECT 1")

      assert_refused(fn -> execute(prepared, []) end)
    end

    test "prepare/2 is refused" do
      assert_refused(fn -> prepare("SELECT 1") end)
    end

    test "query/3 is refused" do
      assert_refused(fn -> query("SELECT 1") end)
    end

    test "retry_on_deadlock/1 is refused without running the function" do
      assert_refused(fn -> retry_on_deadlock(fn -> flunk("the function ran") end) end)
    end

    test "retry_on_deadlock/1 is refused for the nesting in a process refused data too" do
      start_supervised!(Store)
      Store.refuse_unowned()

      assert_refused(fn -> retry_on_deadlock(fn -> flunk("the function ran") end) end)
    end

    test "snapshot/1 is refused without running the function" do
      assert_refused(fn -> snapshot(fn -> flunk("the function ran") end) end)
    end

    test "transaction/2 is refused without running the function" do
      assert_refused(fn -> transaction(fn -> flunk("the function ran") end) end)
    end

    test "a refused write leaves no row" do
      id = :crypto.strong_rand_bytes(16)

      assert_refused(fn -> query(@insert_given_id_sql, [id]) end)

      assert count_by_id(id) == 0
    end

    test "a call works again once the Ecto transaction has ended" do
      {:ok, :done} = EctoRepo.transaction(fn -> :done end)

      assert {:ok, %Postgrex.Result{rows: [[1]]}} = query("SELECT 1")
    end

    test "a call under Hologram's sandbox with no transaction of its own isn't refused" do
      in_sandbox(fn ->
        assert {:ok, %Postgrex.Result{rows: [[1]]}} = query("SELECT 1")
      end)
    end

    test "a call under Ecto's SQL sandbox with no transaction of its own isn't refused", %{
      repo_pid: repo_pid
    } do
      :ok = Sandbox.checkout(repo_pid)

      assert {:ok, %Postgrex.Result{rows: [[1]]}} = query("SELECT 1")
    end
  end

  describe "query/3" do
    test "executes the statement with the given params" do
      assert {:ok, %Postgrex.Result{rows: [[42]]}} = query("SELECT $1::int8 + 1", [41])
    end

    test "returns errors as tagged tuples" do
      assert {:error, %Postgrex.Error{}} = query("SELECT * FROM nonexistent_table")
    end
  end

  describe "query!/3" do
    test "returns the result of the statement with the given params" do
      assert %Postgrex.Result{rows: [[42]]} = query!("SELECT $1::int8 + 1", [41])
    end

    test "raises the error the answer carries" do
      assert_raise DBConnection.ConnectionError, fn ->
        run_on_refusing_pool(fn -> query!("SELECT 1") end)
      end
    end
  end

  describe "another instance" do
    defp application_name do
      {:ok, %Postgrex.Result{rows: [[name]]}} =
        query("SELECT current_setting('application_name')")

      name
    end

    setup do
      start_supervised!(Store)
      instance = Instance.new("my_db")

      [name: instance.pool, parameters: [application_name: "my_instance"], pool_size: 1]
      |> Config.connection_opts()
      |> Protocol.child_spec()
      |> Supervisor.child_spec(id: :instance_pool)
      |> start_supervised!()

      Instance.put_current(instance)

      :ok
    end

    test "runs a statement on its pool" do
      assert application_name() == "my_instance"
    end

    test "runs a prepared statement on its pool" do
      {:ok, prepared} = prepare("SELECT current_setting('application_name')")

      assert {:ok, _query, %Postgrex.Result{rows: [["my_instance"]]}} = execute(prepared, [])
    end

    test "runs a transaction on its pool, savepoints included" do
      assert transaction(fn ->
               {:ok, nested} = transaction(&application_name/0)

               {application_name(), nested}
             end) == {:ok, {"my_instance", "my_instance"}}
    end

    test "runs a snapshot on its pool" do
      assert snapshot(&application_name/0) == {:ok, "my_instance"}
    end

    test "gives way to a connection the process is routed to" do
      routed =
        [parameters: [application_name: "routed"]]
        |> Config.connection_opts()
        |> Postgrex.child_spec()
        |> start_supervised!()

      assert with_connection(routed, &application_name/0) == "routed"
      assert application_name() == "my_instance"
    end

    test "doesn't take the place of a nil connection the process is routed to" do
      result =
        with_connection(nil, fn ->
          try do
            application_name()
          catch
            :exit, _reason -> :exited
          end
        end)

      assert result == :exited
    end

    test "runs a statement of a process it starts on its pool" do
      name =
        fn -> application_name() end
        |> Task.async()
        |> Task.await()

      assert name == "my_instance"
    end

    # What started it has ended, so nothing leads from it to the test.
    test "leaves a process that has no instance on the default pool" do
      test_pid = self()

      {starter, ref} =
        spawn_monitor(fn ->
          orphan =
            spawn(fn ->
              receive do
                :go -> send(test_pid, {:name, application_name()})
              end
            end)

          send(test_pid, {:orphan, orphan})
        end)

      assert_receive {:DOWN, ^ref, :process, ^starter, :normal}
      assert_receive {:orphan, orphan}
      send(orphan, :go)

      assert_receive {:name, name}, 5_000
      refute name == "my_instance"
    end
  end

  describe "a sandbox instance" do
    defp assert_connection_lost(fun) do
      assert_raise MisuseError, ~r/^the test's database connection was lost/, fun
    end

    # Runs the function in a process that uses the default instance, so on a connection that doesn't
    # see what the sandbox's transaction wrote.
    defp in_default_instance(fun) do
      in_task(fn ->
        Instance.put_current(Instance.default())
        fun.()
      end)
    end

    defp in_task(fun) do
      fun
      |> Task.async()
      |> Task.await()
    end

    defp start_sandbox_pool! do
      [
        name: :connection_test_sandbox,
        ownership_mode: :manual,
        pool: Ownership,
        pool_size: 1
      ]
      |> Config.connection_opts()
      |> Protocol.child_spec()
      |> Supervisor.child_spec(id: :sandbox_pool)
      |> start_supervised!()

      :connection_test_sandbox
    end

    # Waits until the sandbox's connection is in use, with the given number of processes waiting for it.
    defp wait_until_in_use(waiting_count) do
      wait_until(
        fn ->
          :connection_test_sandbox
          |> DBConnection.get_connection_metrics(pool: Ownership)
          |> Enum.any?(
            &match?(
              %{
                source: {:proxy, _pid},
                ready_conn_count: 0,
                checkout_queue_length: ^waiting_count
              },
              &1
            )
          )
        end,
        5_000
      )
    end

    # Starts a process that is in a transaction until it's told to go on, and then ends it the given
    # way. Returns once the transaction has inserted a row, with the process and the row's id.
    defp start_transaction(ending) do
      test_pid = self()

      task =
        Task.async(fn ->
          transaction(fn ->
            send(test_pid, {:inserted, self(), insert_row()})

            receive do
              :go_on -> ending.()
            end
          end)
        end)

      task_pid = task.pid
      assert_receive {:inserted, ^task_pid, id}, 5_000

      {task, id}
    end

    setup do
      start_supervised!(Store)
      pool = start_sandbox_pool!()

      owner = start_supervised!({Agent, fn -> nil end})

      Agent.get(owner, fn _state ->
        # A process waits for another's transaction as long as it takes.
        :ok = Ownership.ownership_checkout(pool, queue_interval: 60_000, queue_target: 60_000)
        Postgrex.query!(pool, "BEGIN", [])
      end)

      instance = Instance.new_sandbox("my_db", pool, owner)
      Store.put_owner(self(), instance)

      [instance: instance]
    end

    test "has the processes of its test share its transaction" do
      id = insert_row()

      assert in_task(fn -> count_by_id(id) end) == 1
      assert in_task(fn -> transaction(fn -> count_by_id(id) end) end) == {:ok, 1}
      assert in_default_instance(fn -> count_by_id(id) end) == 0
    end

    test "shares its transaction with a process that isn't a task" do
      id = insert_row()
      test_pid = self()

      spawn(fn -> send(test_pid, {:count, count_by_id(id)}) end)

      assert_receive {:count, 1}, 5_000
    end

    test "never commits a transaction" do
      {:ok, id} = transaction(&insert_row/0)

      assert count_by_id(id) == 1
      assert in_default_instance(fn -> count_by_id(id) end) == 0
    end

    test "rolls a transaction back alone" do
      kept_id = insert_row()
      test_pid = self()

      result =
        transaction(fn ->
          send(test_pid, {:id, insert_row()})
          rollback(:some_reason)
        end)

      assert result == {:error, :some_reason}
      assert_received {:id, id}
      assert count_by_id(id) == 0
      assert count_by_id(kept_id) == 1
    end

    test "rolls each nesting level back on its own" do
      test_pid = self()

      {:ok, kept_id} =
        transaction(fn ->
          kept_id = insert_row()

          transaction(fn ->
            send(test_pid, {:id, insert_row()})
            rollback(:some_reason)
          end)

          kept_id
        end)

      assert_received {:id, id}
      assert count_by_id(id) == 0
      assert count_by_id(kept_id) == 1
    end

    test "has the transactions of two processes take turns" do
      test_pid = self()
      {first, first_id} = start_transaction(fn -> rollback(:some_reason) end)

      second =
        Task.async(fn ->
          transaction(fn ->
            id = insert_row()
            send(test_pid, :second_inserted)

            id
          end)
        end)

      refute_receive :second_inserted, 200
      send(first.pid, :go_on)

      assert Task.await(first) == {:error, :some_reason}
      assert {:ok, second_id} = Task.await(second)
      assert count_by_id(first_id) == 0
      assert count_by_id(second_id) == 1
    end

    test "has a statement of another process wait for the transaction" do
      test_pid = self()
      {transaction, _id} = start_transaction(fn -> rollback(:some_reason) end)

      statement =
        Task.async(fn ->
          id = insert_row()
          send(test_pid, :inserted)

          id
        end)

      refute_receive :inserted, 200
      send(transaction.pid, :go_on)

      assert Task.await(transaction) == {:error, :some_reason}

      id = Task.await(statement)
      assert count_by_id(id) == 1
    end

    test "gives the connection back after a transaction that raises" do
      assert_error RuntimeError, "boom", fn ->
        transaction(fn -> raise RuntimeError, "boom" end)
      end

      refute in_transaction?()
      assert in_task(fn -> transaction(fn -> :ok end) end) == {:ok, :ok}
    end

    test "rolls a transaction that exits back" do
      test_pid = self()

      assert catch_exit(
               transaction(fn ->
                 send(test_pid, {:id, insert_row()})
                 {:error, %Postgrex.Error{}} = query("SELECT * FROM nonexistent_table")
                 exit(:boom)
               end)
             ) == :boom

      assert_received {:id, id}
      assert count_by_id(id) == 0
      refute in_transaction?()
    end

    test "rolls a transaction that throws back" do
      test_pid = self()

      assert catch_throw(
               transaction(fn ->
                 transaction(fn ->
                   send(test_pid, {:id, insert_row()})
                   throw(:boom)
                 end)
               end)
             ) == :boom

      assert_received {:id, id}
      assert count_by_id(id) == 0
      refute in_transaction?()
    end

    test "stays usable after a query whose param can't be encoded" do
      id = insert_row()

      assert_raise DBConnection.EncodeError, fn -> query(@insert_given_id_sql, [:not_an_id]) end
      assert count_by_id(id) == 1
    end

    test "stays usable after a query that fails" do
      id = insert_row()

      assert {:error, %Postgrex.Error{}} = query(@insert_given_id_sql, [id])
      assert count_by_id(id) == 1
    end

    test "stays usable after a transaction whose statement failed" do
      id = insert_row()

      assert transaction(fn ->
               {:error, %Postgrex.Error{}} = query(@insert_given_id_sql, [id])
               rollback(:refused)
             end) == {:error, :refused}

      assert count_by_id(id) == 1
    end

    test "stays usable after a statement that can't be prepared" do
      id = insert_row()

      assert {:error, %Postgrex.Error{}} = prepare("SELECT * FROM nonexistent_table")
      assert count_by_id(id) == 1
    end

    test "runs a prepared statement" do
      id = insert_row()

      {:ok, prepared} =
        prepare(
          ~s|SELECT count(*) FROM "hologram_data"."test_fixtures_entity_module1" WHERE "id" = $1|
        )

      assert {:ok, _query, %Postgrex.Result{rows: [[1]]}} = execute(prepared, [id])
      assert {:ok, _query, %Postgrex.Result{rows: [[1]]}} = execute(prepared, [id])
    end

    test "stays usable after a prepared statement that fails" do
      id = insert_row()
      {:ok, prepared} = prepare(@insert_given_id_sql)

      assert {:error, %Postgrex.Error{}} = execute(prepared, [id])
      assert count_by_id(id) == 1
    end

    test "drops the timeout of a transaction" do
      {:ok, id} =
        transaction(
          fn ->
            query!("SELECT pg_sleep(0.3)")
            insert_row()
          end,
          timeout: 50
        )

      assert count_by_id(id) == 1
    end

    test "drops the timeout of a with_timeout/2 around a transaction" do
      {:ok, id} =
        with_timeout(50, fn ->
          transaction(fn ->
            query!("SELECT pg_sleep(0.3)")
            insert_row()
          end)
        end)

      assert count_by_id(id) == 1
    end

    test "is no transaction of the process's own" do
      refute in_transaction?()
      assert transaction(&in_transaction?/0) == {:ok, true}
      refute in_transaction?()
    end

    test "makes every process of its test sandboxed" do
      assert sandboxed?()
      assert transaction(&sandboxed?/0) == {:ok, true}
      assert in_task(&sandboxed?/0)
    end

    test "gives way to a connection the process is routed to" do
      routed = start_supervised!(Postgrex.child_spec(Config.connection_opts()))
      id = insert_row()

      assert with_connection(routed, fn -> {sandboxed?(), count_by_id(id)} end) == {false, 0}
      assert {sandboxed?(), count_by_id(id)} == {true, 1}
    end

    test "doesn't rerun a child process's transaction aborted by a deadlock" do
      {:ok, runs} = Agent.start_link(fn -> 0 end)

      in_task(fn ->
        assert_error Postgrex.Error, "ERROR 40P01 (deadlock_detected) deadlock detected", fn ->
          retry_on_deadlock(fn ->
            count_run(runs)
            raise @deadlock_error
          end)
        end
      end)

      assert Agent.get(runs, & &1) == 1
    end

    test "runs a child process's snapshot as a savepoint" do
      id = insert_row()

      assert in_task(fn ->
               snapshot(fn -> {setting("transaction_isolation"), count_by_id(id)} end)
             end) == {:ok, {"read committed", 1}}
    end

    test "drops a record of an Ecto call with the transaction" do
      assert_error MisuseError, ~r/^SomeRepo ran "INSERT INTO audit" inside/, fn ->
        transaction(fn -> record_ecto_call(SomeRepo, "INSERT INTO audit") end)
      end

      assert transaction(fn -> :ok end) == {:ok, :ok}
    end

    @tag :capture_log
    test "says that the connection was lost once a process was killed in a query" do
      pid = spawn(fn -> query("SELECT pg_sleep(30)") end)

      wait_until_in_use(0)
      Process.exit(pid, :kill)

      assert_connection_lost(&insert_row/0)
      assert_connection_lost(fn -> transaction(&insert_row/0) end)
    end

    @tag :capture_log
    test "says that the connection was lost once a transaction's process was killed" do
      test_pid = self()

      pid =
        spawn(fn ->
          transaction(fn ->
            send(test_pid, :started)
            Process.sleep(:infinity)
          end)
        end)

      assert_receive :started, 5_000
      Process.exit(pid, :kill)

      assert_connection_lost(fn -> transaction(&insert_row/0) end)
    end

    test "says that the connection was lost once a query timed out" do
      capture_log(fn ->
        assert {:error, _error} = query("SELECT pg_sleep(30)", [], timeout: 50)
      end)

      assert_connection_lost(fn -> query("SELECT 1") end)
      assert_connection_lost(fn -> prepare("SELECT 1") end)
      assert_connection_lost(fn -> transaction(&insert_row/0) end)
    end

    @tag :capture_log
    test "says that the connection was lost to a process that waited for it" do
      {transaction, _id} = start_transaction(fn -> Process.sleep(:infinity) end)
      Process.unlink(transaction.pid)

      waiting = Task.async(fn -> assert_connection_lost(&insert_row/0) end)
      wait_until_in_use(1)
      Process.exit(transaction.pid, :kill)

      Task.await(waiting)
    end

    @tag :capture_log
    test "says that the lease has ended when the connection was lost with it", %{
      instance: instance
    } do
      {transaction, _id} = start_transaction(fn -> Process.sleep(:infinity) end)
      Process.unlink(transaction.pid)

      waiting =
        Task.async(fn ->
          assert_raise MisuseError, ~r/has ended/, fn -> insert_row() end
        end)

      wait_until_in_use(1)
      Store.end_lease(instance)
      Process.exit(transaction.pid, :kill)

      Task.await(waiting)
    end

    @tag :capture_log
    test "says that the test has ended to a process that only worked for it", %{
      instance: instance
    } do
      {transaction, _id} = start_transaction(fn -> Process.sleep(:infinity) end)
      Process.unlink(transaction.pid)

      test_pid = self()

      # Started by the timer server, so it belongs to no test.
      :timer.apply_after(1, fn ->
        :ok = Store.claim(self(), instance)
        send(test_pid, {:result, catch_error(insert_row())})
      end)

      wait_until_in_use(1)
      Store.end_lease(instance)
      Process.exit(transaction.pid, :kill)

      assert_receive {:result, %MisuseError{message: message}}, 5_000
      assert message =~ "the test this process worked for has ended"
    end

    test "leaves another pool's errors inside a transaction as they are", %{instance: instance} do
      assert_raise DBConnection.OwnershipError, fn ->
        transaction(fn -> raise DBConnection.OwnershipError, message: "boom" end)
      end

      reason = {:noproc, {DBConnection.Holder, :checkout, [instance.owner, []]}}

      assert catch_exit(transaction(fn -> exit(reason) end)) == reason

      error = %DBConnection.OwnershipError{message: "boom"}

      assert transaction(fn -> rollback(error) end) == {:error, error}
      assert query!("SELECT 1").rows == [[1]]
    end
  end

  describe "record_ecto_call/2" do
    @ecto_call_msg "SomeRepo ran \"INSERT INTO audit\" inside a data layer transaction - Ecto commits on a connection of its own, so anything it wrote may already be committed while this transaction rolls back. Run Ecto calls before or after the transaction."

    # A transaction the way the test sandbox holds one: opened outside the code under test, with
    # the code's outermost transaction emulated by a savepoint.
    defp in_sandbox(fun) do
      task =
        Task.async(fn ->
          pool_name = DB.pool_name()
          Postgrex.query!(pool_name, "BEGIN", [])
          enter_sandbox()

          try do
            fun.()
          after
            Postgrex.query!(pool_name, "ROLLBACK", [])
          end
        end)

      Task.await(task)
    end

    defp insert_row do
      id = :crypto.strong_rand_bytes(16)
      {:ok, _result} = query(@insert_given_id_sql, [id])

      id
    end

    # A rollback that goes ahead throws, which an assertion on what it raises can't see, and the
    # end of the transaction then raises the same error.
    defp refused_rollback do
      rollback(:some_reason)
    catch
      :throw, _value -> flunk("the rollback went ahead")
    end

    test "fails the transaction at its next statement and rolls its writes back" do
      id = :crypto.strong_rand_bytes(16)

      assert_error MisuseError, @ecto_call_msg, fn ->
        transaction(fn ->
          {:ok, _result} = query(@insert_given_id_sql, [id])
          record_ecto_call(SomeRepo, "INSERT INTO audit")
          query("SELECT 1")
          flunk("the statement ran")
        end)
      end

      assert count_by_id(id) == 0
    end

    test "fails the transaction at the end of its block and rolls its writes back" do
      id = :crypto.strong_rand_bytes(16)

      assert_error MisuseError, @ecto_call_msg, fn ->
        transaction(fn ->
          {:ok, _result} = query(@insert_given_id_sql, [id])
          record_ecto_call(SomeRepo, "INSERT INTO audit")
        end)
      end

      assert count_by_id(id) == 0
    end

    test "fails the emulated transaction of the test sandbox and rolls its writes back" do
      in_sandbox(fn ->
        id = :crypto.strong_rand_bytes(16)

        assert_error MisuseError, @ecto_call_msg, fn ->
          transaction(fn ->
            {:ok, _result} = query(@insert_given_id_sql, [id])
            record_ecto_call(SomeRepo, "INSERT INTO audit")
          end)
        end

        assert count_by_id(id) == 0
        assert transaction(fn -> :ok end) == {:ok, :ok}
      end)
    end

    test "still fails the transaction when the caller rescues the first raise" do
      id = :crypto.strong_rand_bytes(16)

      assert_error MisuseError, @ecto_call_msg, fn ->
        transaction(fn ->
          {:ok, _result} = query(@insert_given_id_sql, [id])
          record_ecto_call(SomeRepo, "INSERT INTO audit")

          assert_error MisuseError, @ecto_call_msg, fn -> query("SELECT 1") end
        end)
      end

      assert count_by_id(id) == 0
    end

    test "still fails the outermost block when the caller rescues a nested block's raise" do
      id = :crypto.strong_rand_bytes(16)

      assert_error MisuseError, @ecto_call_msg, fn ->
        transaction(fn ->
          {:ok, _result} = query(@insert_given_id_sql, [id])

          assert_error MisuseError, @ecto_call_msg, fn ->
            transaction(fn -> record_ecto_call(SomeRepo, "INSERT INTO audit") end)
          end
        end)
      end

      assert count_by_id(id) == 0
    end

    test "makes rollback/1 raise rather than return the reason" do
      id = :crypto.strong_rand_bytes(16)

      assert_error MisuseError, @ecto_call_msg, fn ->
        transaction(fn ->
          {:ok, _result} = query(@insert_given_id_sql, [id])
          record_ecto_call(SomeRepo, "INSERT INTO audit")
          refused_rollback()
        end)
      end

      assert count_by_id(id) == 0
    end

    test "leaves an exception the block raises itself as it is" do
      assert_error RuntimeError, "raised by the block", fn ->
        transaction(fn ->
          record_ecto_call(SomeRepo, "INSERT INTO audit")
          raise "raised by the block"
        end)
      end
    end

    test "fails the test sandbox's emulated transaction at its next statement" do
      in_sandbox(fn ->
        id = :crypto.strong_rand_bytes(16)

        assert_error MisuseError, @ecto_call_msg, fn ->
          transaction(fn ->
            {:ok, _result} = query(@insert_given_id_sql, [id])
            record_ecto_call(SomeRepo, "INSERT INTO audit")
            query("SELECT 1")
            flunk("the statement ran")
          end)
        end

        assert count_by_id(id) == 0
      end)
    end

    test "refuses every kind of data layer call that follows it" do
      {:ok, prepared} = prepare("SELECT 1")

      calls = [
        fn -> execute(prepared, []) end,
        fn -> prepare("SELECT 1") end,
        fn -> query("SELECT 1") end,
        fn -> retry_on_deadlock(fn -> flunk("the function ran") end) end,
        fn -> snapshot(fn -> flunk("the function ran") end) end,
        fn -> transaction(fn -> flunk("the function ran") end) end
      ]

      Enum.each(calls, fn call ->
        assert_error MisuseError, @ecto_call_msg, fn ->
          transaction(fn ->
            record_ecto_call(SomeRepo, "INSERT INTO audit")

            assert_error MisuseError, @ecto_call_msg, fn -> call.() end
          end)
        end
      end)
    end

    test "reports a call made while a rollback unwinds the block" do
      assert_error MisuseError, @ecto_call_msg, fn ->
        transaction(fn ->
          try do
            rollback(:some_reason)
          after
            record_ecto_call(SomeRepo, "INSERT INTO audit")
          end
        end)
      end

      assert transaction(fn -> :ok end) == {:ok, :ok}
    end

    test "reports a call made while a rollback unwinds the test sandbox's transaction" do
      in_sandbox(fn ->
        assert_error MisuseError, @ecto_call_msg, fn ->
          transaction(fn ->
            try do
              rollback(:some_reason)
            after
              record_ecto_call(SomeRepo, "INSERT INTO audit")
            end
          end)
        end

        assert transaction(fn -> :ok end) == {:ok, :ok}
      end)
    end

    test "names the statement rather than the begin before it" do
      assert_error MisuseError, @ecto_call_msg, fn ->
        transaction(fn ->
          record_ecto_call(SomeRepo, "begin")
          record_ecto_call(SomeRepo, "INSERT INTO audit")
          record_ecto_call(SomeRepo, "commit")
        end)
      end
    end

    test "names the begin of an Ecto transaction that ran no statement" do
      assert_error MisuseError, ~r/^SomeRepo ran "begin" inside/, fn ->
        transaction(fn ->
          record_ecto_call(SomeRepo, "begin")
          record_ecto_call(SomeRepo, "commit")
        end)
      end
    end

    test "a call inside an Ecto transaction opened in the block is told to move out of it" do
      EctoRepo.start_for_test!()

      assert_error MisuseError, ~r/^Hologram\.Test\.EctoRepo ran "begin" inside/, fn ->
        transaction(fn ->
          record_ecto_call(EctoRepo, "begin")

          EctoRepo.transaction(fn ->
            assert_error MisuseError, ~r/^cannot run a data layer statement inside a/, fn ->
              query("SELECT 1")
            end
          end)
        end)
      end
    end

    test "a rollback inside an Ecto transaction opened in the block is told to move out of it" do
      EctoRepo.start_for_test!()

      assert_error MisuseError, ~r/^Hologram\.Test\.EctoRepo ran "begin" inside/, fn ->
        transaction(fn ->
          record_ecto_call(EctoRepo, "begin")

          EctoRepo.transaction(fn ->
            assert_error MisuseError, ~r/^cannot run a data layer statement inside a/, fn ->
              refused_rollback()
            end
          end)
        end)
      end
    end

    test "names the first call" do
      assert_error MisuseError, @ecto_call_msg, fn ->
        transaction(fn ->
          record_ecto_call(SomeRepo, "INSERT INTO audit")
          record_ecto_call(OtherRepo, "DELETE FROM audit")
        end)
      end
    end

    test "shows the first 200 characters of the statement" do
      statement = String.duplicate("a", 201)
      shown = String.duplicate("a", 200)

      assert_error MisuseError, ~r/^SomeRepo ran "#{shown}" inside/, fn ->
        transaction(fn -> record_ecto_call(SomeRepo, statement) end)
      end
    end

    test "says a query when the statement is unknown" do
      assert_error MisuseError, ~r/^SomeRepo ran a query inside/, fn ->
        transaction(fn -> record_ecto_call(SomeRepo, nil) end)
      end
    end

    test "doesn't carry over into the next transaction" do
      assert_error MisuseError, @ecto_call_msg, fn ->
        transaction(fn -> record_ecto_call(SomeRepo, "INSERT INTO audit") end)
      end

      assert transaction(fn -> :ok end) == {:ok, :ok}
    end

    test "doesn't carry over after the block raised on its own" do
      assert_error RuntimeError, "raised by the block", fn ->
        transaction(fn ->
          record_ecto_call(SomeRepo, "INSERT INTO audit")
          raise "raised by the block"
        end)
      end

      assert transaction(fn -> :ok end) == {:ok, :ok}
    end

    test "records nothing outside a transaction" do
      assert record_ecto_call(SomeRepo, "INSERT INTO audit") == :ok

      assert {:ok, %Postgrex.Result{rows: [[1]]}} = query("SELECT 1")
      assert transaction(fn -> :ok end) == {:ok, :ok}
    end

    test "records nothing in the test sandbox outside a transaction" do
      in_sandbox(fn ->
        assert record_ecto_call(SomeRepo, "INSERT INTO audit") == :ok

        id = insert_row()

        assert count_by_id(id) == 1
        assert transaction(fn -> :ok end) == {:ok, :ok}
      end)
    end

    test "with_connection/2 keeps the outer transaction's record" do
      {:ok, connection} = Postgrex.start_link(Config.connection_opts())

      assert_error MisuseError, @ecto_call_msg, fn ->
        transaction(fn ->
          record_ecto_call(SomeRepo, "INSERT INTO audit")

          {:ok, :ok} = with_connection(connection, fn -> transaction(fn -> :ok end) end)
        end)
      end

      GenServer.stop(connection)
    end

    test "with_connection/2 keeps an inner transaction's record from reaching the outer one" do
      {:ok, connection} = Postgrex.start_link(Config.connection_opts())

      assert {:ok, :rescued} =
               transaction(fn ->
                 with_connection(connection, fn ->
                   try do
                     transaction(fn -> record_ecto_call(SomeRepo, "INSERT INTO audit") end)
                   rescue
                     MisuseError -> :rescued
                   end
                 end)
               end)

      GenServer.stop(connection)
    end
  end

  describe "retry_on_deadlock/1" do
    test "reruns the transaction it opened when PostgreSQL aborts it as a deadlock victim" do
      {:ok, runs} = Agent.start_link(fn -> 0 end)

      result =
        retry_on_deadlock(fn ->
          case count_run(runs) do
            1 -> raise @deadlock_error
            _run -> :landed
          end
        end)

      assert result == {:ok, :landed}
      assert Agent.get(runs, & &1) == 2
    end

    test "commits what the rerun wrote and nothing of the aborted run" do
      {:ok, runs} = Agent.start_link(fn -> 0 end)
      {:ok, inserted_ids} = Agent.start_link(fn -> [] end)

      result =
        retry_on_deadlock(fn ->
          {:ok, %Postgrex.Result{rows: [[id]]}} = query(@insert_returning_id_sql)
          Agent.update(inserted_ids, &[id | &1])

          if count_run(runs) == 1 do
            raise @deadlock_error
          end

          :landed
        end)

      [rerun_id, aborted_id] = Agent.get(inserted_ids, & &1)

      assert result == {:ok, :landed}
      assert count_by_id(aborted_id) == 0
      assert count_by_id(rerun_id) == 1

      delete_by_id(rerun_id)
    end

    test "answers a rollback the way transaction/2 does" do
      assert retry_on_deadlock(fn -> rollback(:some_reason) end) == {:error, :some_reason}
    end

    test "does not rerun inside an enclosing transaction" do
      {:ok, runs} = Agent.start_link(fn -> 0 end)

      assert_error Postgrex.Error, "ERROR 40P01 (deadlock_detected) deadlock detected", fn ->
        transaction(fn ->
          retry_on_deadlock(fn ->
            case count_run(runs) do
              1 -> raise @deadlock_error
              _run -> :landed
            end
          end)
        end)
      end

      assert Agent.get(runs, & &1) == 1
    end

    test "reraises any other database error" do
      {:ok, runs} = Agent.start_link(fn -> 0 end)

      expected_msg =
        "ERROR 23505 (unique_violation) duplicate key value violates unique constraint"

      assert_error Postgrex.Error, expected_msg, fn ->
        retry_on_deadlock(fn ->
          case count_run(runs) do
            1 -> raise @unique_violation_error
            _run -> :landed
          end
        end)
      end

      assert Agent.get(runs, & &1) == 1
    end

    test "reruns the transaction when a public function in it raised the deadlock" do
      {:ok, runs} = Agent.start_link(fn -> 0 end)

      result =
        retry_on_deadlock(fn ->
          case count_run(runs) do
            1 -> raise %DatabaseError{code: :deadlock_detected, message: "my message"}
            _run -> :landed
          end
        end)

      assert result == {:ok, :landed}
      assert Agent.get(runs, & &1) == 2
    end

    test "reraises a DatabaseError with another code" do
      {:ok, runs} = Agent.start_link(fn -> 0 end)

      assert_error DatabaseError, "my message", fn ->
        retry_on_deadlock(fn ->
          case count_run(runs) do
            1 -> raise %DatabaseError{code: :unique_violation, message: "my message"}
            _run -> :landed
          end
        end)
      end

      assert Agent.get(runs, & &1) == 1
    end
  end

  describe "rollback/1" do
    test "makes the innermost enclosing transaction return the reason" do
      assert transaction(fn -> rollback(:some_reason) end) == {:error, :some_reason}
    end

    # The driver's own answer for a transaction it lost is the same term.
    test "returns the reason :rollback like any other" do
      assert transaction(fn -> rollback(:rollback) end) == {:error, :rollback}
    end

    test "returns the reason when the transaction's connection was closed before it" do
      {result, _log} =
        with_log(fn ->
          run_with_time_limit(fn ->
            wait_until_closed()
            rollback(:some_reason)
          end)
        end)

      assert result == {:error, :some_reason}
    end

    test "raises outside of a transaction" do
      assert_error MisuseError, "cannot rollback - not inside a transaction", fn ->
        rollback(:some_reason)
      end
    end
  end

  describe "sandboxed?/0" do
    test "is false in a process of no test" do
      refute sandboxed?()
    end

    test "is false in a process of no test that is refused data" do
      start_supervised!(Store)
      Store.refuse_unowned()

      refute sandboxed?()
    end

    test "is false on another instance's own database" do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      Instance.put_current(instance)

      refute sandboxed?()
    end
  end

  describe "snapshot/1" do
    defp setting(name) do
      {:ok, %Postgrex.Result{rows: [[value]]}} = query("SHOW #{name}")

      value
    end

    test "runs the function in a read-only repeatable read transaction" do
      assert snapshot(fn ->
               {setting("transaction_isolation"), setting("transaction_read_only")}
             end) ==
               {:ok, {"repeatable read", "on"}}
    end

    test "reads every statement from the snapshot its first one took" do
      {:ok, %Postgrex.Result{rows: [[id]]}} = query(@insert_returning_id_sql)

      {:ok, counts} =
        snapshot(fn ->
          before = count_by_id(id)

          # On a connection of its own, so the delete commits outside the snapshot.
          fn -> delete_by_id(id) end
          |> Task.async()
          |> Task.await()

          {before, count_by_id(id)}
        end)

      assert counts == {1, 1}
      assert count_by_id(id) == 0
    end

    # The isolation of a transaction can be set only before its first statement, and an enclosing
    # transaction may have run any number of them, so the snapshot reads at the enclosing one's.
    test "runs the function as a savepoint inside an enclosing transaction" do
      result =
        transaction(fn ->
          snapshot(fn -> setting("transaction_isolation") end)
        end)

      assert result == {:ok, {:ok, "read committed"}}
    end

    test "raises when a statement failed and the function went on" do
      assert_error DBConnection.ConnectionError, @lost_transaction_msg, fn ->
        snapshot(fn -> {:error, _error} = query("SELECT 1 / 0") end)
      end
    end
  end

  describe "transaction/2" do
    test "commits on success and returns the function result" do
      {:ok, inserted_id} =
        transaction(fn ->
          {:ok, %Postgrex.Result{rows: [[id]]}} = query(@insert_returning_id_sql)
          id
        end)

      assert count_by_id(inserted_id) == 1

      delete_by_id(inserted_id)
    end

    test "keeps the enclosing transaction usable after a nested statement fails" do
      result =
        transaction(fn ->
          {:ok, %Postgrex.Result{rows: [[id]]}} = query(@insert_returning_id_sql)
          Process.put(:outer_id, id)

          transaction(fn ->
            {:error, %Postgrex.Error{}} = query(@insert_given_id_sql, [id])
            rollback(:refused)
          end)

          {:ok, _result} = query("SELECT 1")

          :usable
        end)

      outer_id = Process.get(:outer_id)

      assert result == {:ok, :usable}
      assert count_by_id(outer_id) == 1

      delete_by_id(outer_id)
    end

    # The probe runs one level down and its result travels out through rollback/1: a
    # savepoint that is gone cannot be released, and the refusal aborts the transaction
    # until the enclosing level rolls its own savepoint back.
    test "releases a nested transaction's savepoint when it raises" do
      result =
        transaction(fn ->
          transaction(fn ->
            Enum.each(1..3, fn _index ->
              try do
                transaction(fn -> raise RuntimeError, "boom" end)
              rescue
                _error in RuntimeError -> :ok
              end
            end)

            rollback(query("RELEASE SAVEPOINT hologram_3"))
          end)
        end)

      assert {:ok, {:error, {:error, %Postgrex.Error{postgres: %{code: code}}}}} = result
      assert code == :invalid_savepoint_specification
    end

    test "releases a nested transaction's savepoint when it rolls back" do
      result =
        transaction(fn ->
          transaction(fn ->
            Enum.each(1..3, fn _index -> transaction(fn -> rollback(:aborted) end) end)

            rollback(query("RELEASE SAVEPOINT hologram_3"))
          end)
        end)

      assert {:ok, {:error, {:error, %Postgrex.Error{postgres: %{code: code}}}}} = result
      assert code == :invalid_savepoint_specification
    end

    test "returns a nested transaction's result to the enclosing one" do
      assert transaction(fn -> transaction(fn -> :inner end) end) == {:ok, {:ok, :inner}}
    end

    test "rollback in a nested transaction aborts it alone and the enclosing one continues" do
      result =
        transaction(fn ->
          {:ok, %Postgrex.Result{rows: [[outer_id]]}} = query(@insert_returning_id_sql)
          Process.put(:outer_id, outer_id)

          nested_result =
            transaction(fn ->
              {:ok, %Postgrex.Result{rows: [[inner_id]]}} = query(@insert_returning_id_sql)
              Process.put(:inner_id, inner_id)
              rollback(:aborted)
            end)

          assert nested_result == {:error, :aborted}

          :continued
        end)

      outer_id = Process.get(:outer_id)

      assert result == {:ok, :continued}
      assert count_by_id(outer_id) == 1
      assert count_by_id(Process.get(:inner_id)) == 0

      delete_by_id(outer_id)
    end

    test "rolls each nesting level back on its own" do
      result =
        transaction(fn ->
          {:ok, %Postgrex.Result{rows: [[outer_id]]}} = query(@insert_returning_id_sql)
          Process.put(:outer_id, outer_id)

          transaction(fn ->
            {:ok, %Postgrex.Result{rows: [[middle_id]]}} = query(@insert_returning_id_sql)

            transaction(fn ->
              {:ok, %Postgrex.Result{rows: [[inner_id]]}} = query(@insert_returning_id_sql)
              Process.put(:inner_id, inner_id)
              rollback(:innermost)
            end)

            assert count_by_id(Process.get(:inner_id)) == 0
            assert count_by_id(middle_id) == 1

            Process.put(:middle_id, middle_id)
            rollback(:middle)
          end)

          assert count_by_id(Process.get(:middle_id)) == 0
          assert count_by_id(outer_id) == 1

          :continued
        end)

      outer_id = Process.get(:outer_id)

      assert result == {:ok, :continued}
      assert count_by_id(outer_id) == 1

      delete_by_id(outer_id)
    end

    test "rolls back and reraises on exceptions" do
      assert_error RuntimeError, "boom", fn ->
        transaction(fn ->
          {:ok, %Postgrex.Result{rows: [[id]]}} = query(@insert_returning_id_sql)
          Process.put(:inserted_id, id)
          raise RuntimeError, "boom"
        end)
      end

      assert count_by_id(Process.get(:inserted_id)) == 0
    end

    test "raises when a statement failed and the function went on" do
      assert_error DBConnection.ConnectionError, @lost_transaction_msg, fn ->
        transaction(fn ->
          {:ok, %Postgrex.Result{rows: [[id]]}} = query(@insert_returning_id_sql)
          Process.put(:inserted_id, id)
          {:error, _error} = query("SELECT 1 / 0")
        end)
      end

      assert count_by_id(Process.get(:inserted_id)) == 0
    end

    test "raises when its time limit passed between statements" do
      capture_log(fn ->
        assert_error DBConnection.ConnectionError, @lost_transaction_msg, fn ->
          run_with_time_limit(fn ->
            {:ok, %Postgrex.Result{rows: [[id]]}} = query(@insert_returning_id_sql)
            Process.put(:inserted_id, id)
            wait_until_closed()
          end)
        end
      end)

      assert count_by_id(Process.get(:inserted_id)) == 0
    end
  end

  describe "with_default_timeout/2" do
    defp timeout, do: Process.get({Hologram.DB.Connection, :timeout})

    test "sets the timeout of a process that has none" do
      assert with_default_timeout(50, &timeout/0) == 50
      assert timeout() == nil
    end

    test "leaves the timeout of a process that has one" do
      assert with_timeout(50, fn -> with_default_timeout(100, &timeout/0) end) == 50
    end
  end

  describe "with_timeout/2" do
    test "applies the timeout to queries that name none" do
      # A short timeout rather than the infinite one the migration paths use, so the effect
      # shows in a moment instead of after the driver's fifteen second default - and on a
      # connection of its own, because the pool answers a client that outstays its timeout
      # by dropping the connection, which on the shared pool would disturb every other test.
      {:ok, connection_pid} =
        [connection_listeners: [self()]]
        |> Config.connection_opts()
        |> Postgrex.start_link()

      # The timeout counts from the moment the query asks for the connection, so a connect
      # still in progress would spend it before the query reached the server.
      assert_receive {:connected, _connection_process}, 15_000

      # The drop is logged as an error, which is alarming in a CI log that cannot tell an
      # intended timeout from a real outage - so it is captured, and checked below.
      {_disconnected, log} =
        ExUnit.CaptureLog.with_log(fn ->
          with_connection(connection_pid, fn ->
            # Far longer than the timeout, so the timeout fires long before the statement
            # could end on its own, however slow the runner.
            with_timeout(50, fn -> query("SELECT pg_sleep(10)") end)
          end)

          # The query can return before the drop is logged, when the timeout ran out before
          # it reached the socket. The driver logs the drop before it closes the connection
          # and reports the closed connection after, so waiting for that report means the
          # log is in.
          assert_receive {:disconnected, _connection_process}, 15_000
        end)

      GenServer.stop(connection_pid)

      # The log rather than the result, because the result races. On the timeout the driver
      # logs the drop, asks the server to cancel the statement, and closes the socket only
      # once the cancel has gone through - so a cancel slower than the rest of the sleep lets
      # the statement finish and return {:ok, _}. On Windows, which has no fork, the server
      # launches a whole new process for the cancel, which on a loaded runner can take more
      # than a second. Naming 50 ms, the log shows that this timeout was applied, not the
      # driver's fifteen second default.
      assert log =~ "checked out the connection for longer than 50ms"
    end

    test "leaves a query carrying its own timeout alone" do
      assert {:ok, %Postgrex.Result{}} =
               with_timeout(50, fn -> query("SELECT pg_sleep(1)", [], timeout: 5_000) end)
    end

    test "restores the enclosing default afterwards" do
      with_timeout(50, fn -> :ok end)

      assert {:ok, %Postgrex.Result{}} = query("SELECT pg_sleep(1)")
    end
  end

  describe "with_connection/2" do
    test "restores the enclosing connection when nested" do
      maintenance_opts = Config.connection_opts(database: "postgres")

      {:ok, outer_pid} = Postgrex.start_link(maintenance_opts)
      {:ok, inner_pid} = Postgrex.start_link(Config.connection_opts())

      after_nesting =
        with_connection(outer_pid, fn ->
          with_connection(inner_pid, fn -> :inner end)

          {:ok, %Postgrex.Result{rows: [[database]]}} = query("SELECT current_database()")

          database
        end)

      GenServer.stop(outer_pid)
      GenServer.stop(inner_pid)

      assert after_nesting == "postgres"
    end

    test "routes queries to the given connection and restores the pool afterwards" do
      database_opts =
        :hologram
        |> Application.get_env(:database, [])
        |> Config.resolve!(:test)

      {:ok, maintenance_pid} =
        Postgrex.start_link(
          database: "postgres",
          hostname: database_opts[:host],
          password: database_opts[:password],
          port: database_opts[:port],
          username: database_opts[:user]
        )

      current_database_sql = "SELECT current_database()"

      inside_result =
        with_connection(maintenance_pid, fn ->
          {:ok, %Postgrex.Result{rows: [[database]]}} = query(current_database_sql)
          database
        end)

      GenServer.stop(maintenance_pid)

      {:ok, %Postgrex.Result{rows: [[outside_database]]}} = query(current_database_sql)

      assert inside_result == "postgres"
      assert outside_database == database_opts[:database]
    end
  end
end
