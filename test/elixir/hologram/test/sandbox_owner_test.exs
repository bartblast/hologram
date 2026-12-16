defmodule Hologram.Test.SandboxOwnerTest do
  # async: true - each test works on an owner and rows of its own.
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.SandboxOwner

  alias DBConnection.Ownership
  alias Hologram.DB
  alias Hologram.DB.Config
  alias Hologram.DB.Protocol

  @moduletag :database

  defp allow(owner_pid), do: Ownership.ownership_allow(DB.pool_name(), owner_pid, self(), [])

  defp query!(statement), do: Postgrex.query!(DB.pool_name(), statement, [])

  defp table_exists?(name) do
    %{rows: [[regclass]]} = query!("SELECT to_regclass('public.#{name}')")

    regclass != nil
  end

  # Starts an owner the way Hologram.Test.Databases does, on a pool of one connection.
  defp start_leased(pool) do
    {owner_pid, _ref} = start(pool)
    assert_receive {:sandbox_ready, ^owner_pid}, 5_000

    owner_pid
  end

  defp start_pool! do
    [
      ownership_mode: :manual,
      pool: Ownership,
      pool_size: 1,
      queue_interval: 60_000,
      queue_target: 60_000
    ]
    |> Config.connection_opts()
    |> Protocol.child_spec()
    |> Supervisor.child_spec(id: :pool)
    |> start_supervised!()
  end

  defp transaction_status(pool, owner_pid) do
    DBConnection.run(pool, &DBConnection.status/1, caller: owner_pid)
  end

  describe "release/1" do
    test "rolls the transaction back, checks the connection in and ends the owner" do
      pool = start_pool!()
      owner_pid = start_leased(pool)
      opts = [caller: owner_pid]

      %{rows: [[backend]]} = Postgrex.query!(pool, "SELECT pg_backend_pid()", [], opts)
      Postgrex.query!(pool, "CREATE TABLE sandbox_owner_test_release (id integer)", [], opts)

      assert release(owner_pid) == :ok
      assert await_released(owner_pid) == :ok
      refute Process.alive?(owner_pid)

      next_pid = start_leased(pool)

      assert Postgrex.query!(
               pool,
               "SELECT pg_backend_pid(), to_regclass('public.sandbox_owner_test_release')::text",
               [],
               caller: next_pid
             ).rows == [[backend, nil]]
    end

    test "has an owner that waits for a connection end once it got it" do
      pool = start_pool!()
      first_pid = start_leased(pool)

      {waiting_pid, ref} = start(pool)
      refute_receive {:sandbox_ready, ^waiting_pid}, 200

      release(waiting_pid)
      refute_receive {:DOWN, ^ref, :process, ^waiting_pid, _reason}, 200

      release(first_pid)

      assert_receive {:DOWN, ^ref, :process, ^waiting_pid, :normal}, 5_000
      assert transaction_status(pool, start_leased(pool)) == :transaction
    end

    test "ends an owner whose pool has stopped" do
      pool = start_pool!()
      owner_pid = start_leased(pool)

      stop_supervised!(:pool)
      release(owner_pid)

      assert await_released(owner_pid) == :ok
    end
  end

  describe "start/1" do
    test "has a process wait for another's use of the connection" do
      pool = start_pool!()
      opts = [caller: start_leased(pool)]
      test_pid = self()

      DBConnection.run(
        pool,
        fn _connection ->
          task = Task.async(fn -> Postgrex.query!(pool, "SELECT 1", [], opts) end)

          # By default it would be dropped from the queue after about 1 s.
          send(test_pid, {:waiting, task, Task.yield(task, 2_500)})
        end,
        opts
      )

      assert_received {:waiting, task, nil}
      assert Task.await(task).rows == [[1]]
    end

    test "releases the owner when the process that started it ends" do
      pool = start_pool!()
      test_pid = self()

      {starter_pid, _ref} =
        spawn_monitor(fn ->
          {owner_pid, _owner_ref} = start(pool)

          receive do
            {:sandbox_ready, ^owner_pid} -> send(test_pid, {:owner, owner_pid})
          end

          Process.sleep(:infinity)
        end)

      assert_receive {:owner, owner_pid}, 5_000

      Process.exit(starter_pid, :kill)

      assert await_released(owner_pid) == :ok
      assert transaction_status(pool, start_leased(pool)) == :transaction
    end

    test "has the transaction of an owner that was killed rolled back" do
      pool = start_pool!()
      owner_pid = start_leased(pool)

      %{rows: [[backend]]} =
        Postgrex.query!(pool, "SELECT pg_backend_pid()", [], caller: owner_pid)

      Postgrex.query!(
        pool,
        "CREATE TABLE sandbox_owner_test_killed (id integer)",
        [],
        caller: owner_pid
      )

      Process.exit(owner_pid, :kill)

      assert Postgrex.query!(
               pool,
               "SELECT pg_backend_pid(), to_regclass('public.sandbox_owner_test_killed')::text",
               [],
               caller: start_leased(pool)
             ).rows == [[backend, nil]]
    end
  end

  describe "start!/1" do
    test "opens a transaction on a connection that allowed processes use" do
      owner_pid = start!(DB.pool_name())
      on_exit(fn -> stop!(owner_pid) end)

      :ok = allow(owner_pid)

      # A savepoint is refused outside a transaction.
      assert %Postgrex.Result{} = query!("SAVEPOINT sandbox_owner_test")
    end

    test "starts an owner that outlives the starting process" do
      test_pid = self()

      {starter_pid, monitor_ref} =
        spawn_monitor(fn -> send(test_pid, {:owner, start!(DB.pool_name())}) end)

      assert_receive {:DOWN, ^monitor_ref, :process, ^starter_pid, :normal}, 5_000
      assert_received {:owner, owner_pid}

      assert Process.alive?(owner_pid)
      assert stop!(owner_pid) == :ok
    end

    test "raises when the owner can't check a connection out" do
      assert_raise RuntimeError,
                   ~r/^sandbox owner process crashed during checkout: .*sandbox_owner_test_no_such_pool/,
                   fn -> start!(:sandbox_owner_test_no_such_pool) end
    end

    # In a VM of its own, since +T 9 (modified timing) applies to the whole VM. It schedules a process
    # out right after it spawns another, so the owner is dead before start!/1 goes on.
    test "raises the owner's own exit reason when the owner dies at once" do
      # The default 15 seconds to boot can run out on a busy Windows CI runner, and 45 stays under
      # the 60 the test itself has.
      {:ok, peer, _node} =
        :peer.start_link(%{
          args: [~c"+T", ~c"9" | Enum.flat_map(:code.get_path(), &[~c"-pa", &1])],
          connection: :standard_io,
          wait_boot: 45_000
        })

      start_in_peer = fn ->
        :peer.call(peer, Hologram.Test.SandboxOwner, :start!, [:sandbox_owner_test_no_such_pool])
      end

      # The first call loads modules, which can keep the owner alive long enough to be monitored.
      assert_raise RuntimeError, start_in_peer

      assert_raise RuntimeError,
                   ~r/^sandbox owner process crashed during checkout: .*sandbox_owner_test_no_such_pool/,
                   start_in_peer

      :peer.stop(peer)
    end
  end

  describe "stop!/1" do
    test "rolls the transaction back" do
      owner_pid = start!(DB.pool_name())

      try do
        :ok = allow(owner_pid)

        query!("CREATE TABLE sandbox_owner_test_rollback (id integer)")
        assert table_exists?("sandbox_owner_test_rollback")
      after
        assert stop!(owner_pid) == :ok
      end

      next_owner_pid = start!(DB.pool_name())
      on_exit(fn -> stop!(next_owner_pid) end)

      :ok = allow(next_owner_pid)

      refute table_exists?("sandbox_owner_test_rollback")
    end

    test "ends the owner" do
      owner_pid = start!(DB.pool_name())
      monitor_ref = Process.monitor(owner_pid)

      assert stop!(owner_pid) == :ok
      assert_receive {:DOWN, ^monitor_ref, :process, ^owner_pid, :normal}, 5_000
    end

    test "raises when the owner has ended" do
      owner_pid = start!(DB.pool_name())
      monitor_ref = Process.monitor(owner_pid)
      stop!(owner_pid)

      # It answers before it ends.
      assert_receive {:DOWN, ^monitor_ref, :process, ^owner_pid, :normal}, 5_000

      assert_raise RuntimeError,
                   "sandbox owner process crashed before rollback: :noproc",
                   fn -> stop!(owner_pid) end
    end
  end
end
