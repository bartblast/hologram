defmodule Hologram.Test.SandboxOwner do
  @moduledoc false

  # The process that owns a test's sandbox: a connection checked out of an ownership pool, in a
  # transaction that is never committed, so every write made on it stays invisible to other
  # connections and is gone once the owner is stopped.
  #
  # It must be a separate process that outlives the test process: a connection checked in by an
  # exiting owner that start!/1 started returns to the pool with its transaction still open, and
  # nothing rolls it back until an ownership timeout disconnects it.
  #
  # A test's case starts one by start!/1 and ends it by stop!/1, both of which raise what goes wrong.
  # Hologram.Test.Databases starts one by start/1, which waits for a connection as long as it takes,
  # and ends it by release/1, which never waits for a process that still uses the connection.

  alias DBConnection.Ownership

  # The proxy, which is made for the owner, takes its queue options from the checkout, and doubles the
  # target. No timeouts: they would count the wait for a connection, or cut off a long test.
  @checkout_opts [
    ownership_timeout: :infinity,
    queue_interval: :timer.hours(24),
    queue_target: :timer.hours(24),
    timeout: :infinity
  ]

  @doc """
  Waits until the given owner, told by release/1 to end, has ended.
  """
  @spec await_released(pid) :: :ok
  def await_released(owner_pid) do
    monitor_ref = Process.monitor(owner_pid)

    receive do
      {:DOWN, ^monitor_ref, :process, ^owner_pid, _reason} -> :ok
    end
  end

  @doc """
  Tells the given owner, started by start/1, to end. Its connection is checked in once its transaction
  has been rolled back, or disconnected when a process still uses it, so that the server rolls the
  transaction back. One that still waits for a connection ends once it got it.
  """
  @spec release(pid) :: :ok
  def release(owner_pid) do
    send(owner_pid, :release)

    :ok
  end

  @doc """
  Starts an owner on a connection of the given pool, which it waits for as long as it takes, and
  monitors it. The calling process is sent `{:sandbox_ready, owner}` once its transaction is open. The
  owner is released when the calling process ends.
  """
  @spec start(GenServer.server()) :: {pid, reference}
  def start(pool) do
    starter_pid = self()
    opts = [pre_checkin: &pre_checkin/3] ++ @checkout_opts

    spawn_monitor(fn ->
      starter_ref = Process.monitor(starter_pid)

      run(pool, starter_pid, opts, starter_ref)
    end)
  end

  @doc """
  Starts an owner on a connection of the given pool. Returns once its transaction is open.

  Other processes use the connection once they are allowed to, with the owner's pid as the owner.
  """
  @spec start!(GenServer.server()) :: pid
  def start!(pool) do
    starter_pid = self()

    # The owner is deliberately NOT linked (it must outlive the test process, failing
    # tests included) - a monitor turns an owner crash into an immediate clear failure
    # instead of a hanging receive. It's set as the owner starts, so an owner that dies
    # at once still reports its own exit reason, not :noproc.
    {owner_pid, monitor_ref} = spawn_monitor(fn -> run(pool, starter_pid, [], nil) end)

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

  # Rolls back what is checked in, in the proxy, which then has the connection to itself. A ROLLBACK the
  # owner sends could find it in use, with no process using it anymore once it's checked in.
  defp pre_checkin(:checkin, module, state) do
    case module.handle_rollback([], state) do
      {:ok, _result, new_state} -> {:ok, module, new_state}
      {:idle, new_state} -> {:ok, module, new_state}
      {:disconnect, error, new_state} -> {:disconnect, error, module, new_state}
    end
  end

  # A connection lost in a query takes the proxy with it, and the owner's connection is then gone for
  # good. Otherwise the proxy would check out another one, in no transaction, and what the test writes
  # next would be committed.
  defp pre_checkin({:disconnect, error}, module, state), do: {:disconnect, error, module, state}

  defp pre_checkin(_operation, module, state), do: {:ok, module, state}

  # What it answers when the connection is gone doesn't matter. The pool may have stopped, and so may the
  # registry it's named in.
  defp quiet_checkin(pool) do
    Ownership.ownership_checkin(pool, timeout: :infinity)

    :ok
  catch
    _kind, _reason -> :ok
  end

  defp run(pool, starter_pid, opts, starter_ref) do
    :ok = Ownership.ownership_checkout(pool, opts)
    Postgrex.query!(pool, "BEGIN", [], Keyword.take(opts, [:timeout]))
    send(starter_pid, {:sandbox_ready, self()})

    receive do
      {:rollback, caller_pid} ->
        Postgrex.query!(pool, "ROLLBACK", [])
        :ok = Ownership.ownership_checkin(pool, [])
        send(caller_pid, {:sandbox_finished, self()})

      :release ->
        quiet_checkin(pool)

      {:DOWN, ^starter_ref, :process, ^starter_pid, _reason} ->
        quiet_checkin(pool)
    end
  end
end
