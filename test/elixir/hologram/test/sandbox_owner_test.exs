defmodule Hologram.Test.SandboxOwnerTest do
  # async: true - each test works on an owner and rows of its own.
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.SandboxOwner

  alias DBConnection.Ownership
  alias Hologram.DB

  @moduletag :database

  defp allow(owner_pid), do: Ownership.ownership_allow(DB.pool_name(), owner_pid, self(), [])

  defp query!(statement), do: Postgrex.query!(DB.pool_name(), statement, [])

  defp table_exists?(name) do
    %{rows: [[regclass]]} = query!("SELECT to_regclass('public.#{name}')")

    regclass != nil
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
  end

  describe "stop!/1" do
    test "rolls the transaction back" do
      owner_pid = start!(DB.pool_name())
      :ok = allow(owner_pid)

      query!("CREATE TABLE sandbox_owner_test_rollback (id integer)")
      assert table_exists?("sandbox_owner_test_rollback")

      assert stop!(owner_pid) == :ok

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
      stop!(owner_pid)

      assert_raise RuntimeError,
                   "sandbox owner process crashed before rollback: :noproc",
                   fn -> stop!(owner_pid) end
    end
  end
end
