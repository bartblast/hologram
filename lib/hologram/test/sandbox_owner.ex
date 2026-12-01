defmodule Hologram.Test.SandboxOwner do
  @moduledoc false

  # The process that owns a test's sandbox: a connection checked out of an ownership pool, in a
  # transaction that is never committed, so every write made on it stays invisible to other
  # connections and is gone once the owner is stopped.
  #
  # It must be a separate process that outlives the test process: a connection checked in by an
  # exiting owner returns to the pool with its transaction still open, and nothing rolls it back until
  # an ownership timeout disconnects it.

  alias DBConnection.Ownership

  @doc """
  Starts an owner on a connection of the given pool. Returns once its transaction is open.

  Other processes use the connection once they are allowed to, with the owner's pid as the owner.
  """
  @spec start!(GenServer.server()) :: pid
  def start!(pool) do
    starter_pid = self()

    owner_pid = spawn(fn -> run(pool, starter_pid) end)

    # The owner is deliberately NOT linked (it must outlive the test process, failing
    # tests included) - a monitor turns an owner crash into an immediate clear failure
    # instead of a hanging receive.
    monitor_ref = Process.monitor(owner_pid)

    receive do
      {:sandbox_ready, ^owner_pid} ->
        Process.demonitor(monitor_ref, [:flush])
        owner_pid

      {:DOWN, ^monitor_ref, :process, ^owner_pid, reason} ->
        raise "sandbox owner process crashed during checkout: #{inspect(reason)}"
    end
  end

  @doc """
  Rolls the given owner's transaction back, checks its connection in clean and ends it.
  """
  @spec stop!(pid) :: :ok
  def stop!(owner_pid) do
    monitor_ref = Process.monitor(owner_pid)
    send(owner_pid, {:rollback, self()})

    receive do
      {:sandbox_finished, ^owner_pid} ->
        Process.demonitor(monitor_ref, [:flush])
        :ok

      {:DOWN, ^monitor_ref, :process, ^owner_pid, reason} ->
        raise "sandbox owner process crashed before rollback: #{inspect(reason)}"
    end
  end

  defp run(pool, starter_pid) do
    :ok = Ownership.ownership_checkout(pool, [])
    Postgrex.query!(pool, "BEGIN", [])
    send(starter_pid, {:sandbox_ready, self()})

    receive do
      {:rollback, caller_pid} ->
        Postgrex.query!(pool, "ROLLBACK", [])
        :ok = Ownership.ownership_checkin(pool, [])
        send(caller_pid, {:sandbox_finished, self()})
    end
  end
end
