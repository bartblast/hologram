defmodule HologramPagesBenchmark.RunLock do
  @moduledoc false

  # Keeps runs on one machine from wrecking each other, from any clone of the repo: they share the
  # databases and the server ports, and in one clone the bench folder too. A run holds the lock by
  # listening on a port of its own, which the system frees when the driver's VM goes down, even
  # killed, so no run leaves a lock behind.

  alias HologramPagesBenchmark.Server

  @doc """
  Takes the lock on the given port, calls the given await function, which waits until a killed run
  has stopped what it started, checks that the given server ports are free, then calls the given
  clear function, which clears what earlier runs left, and returns :ok. The calling process holds
  the lock until it exits. Raises before clearing anything when another run holds the lock or a
  server port is taken.
  """
  @spec claim!(:inet.port_number(), [:inet.port_number()], (-> any), (-> any)) :: :ok
  def claim!(lock_port, server_ports, await, clear) do
    case :gen_tcp.listen(lock_port, ip: {127, 0, 0, 1}) do
      {:ok, _socket} ->
        :ok

      {:error, :eaddrinuse} ->
        raise "another run of the pages benchmark is in progress on this machine, maybe from " <>
                "another clone: wait until it ends or stop it. It holds port #{lock_port}, " <>
                "which `lsof -nP -iTCP:#{lock_port} -sTCP:LISTEN` shows, so if that's no " <>
                "benchmark run, stop what listens on it"

      {:error, reason} ->
        raise "can't listen on port #{lock_port}, which keeps a second run from starting: " <>
                "#{:inet.format_error(reason)}"
    end

    # Before the port check, since a killed run's servers hold their ports until they stop.
    await.()

    Enum.each(server_ports, &Server.ensure_port_free!/1)

    clear.()

    :ok
  end
end
