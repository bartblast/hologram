defmodule HologramPagesBenchmark.RunLockTest do
  use ExUnit.Case, async: true

  alias HologramPagesBenchmark.RunLock

  # Ports the system picks, so the tests never meet a real run.
  defp listen do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)

    {socket, port}
  end

  # All of them are held until the last one is picked, so no two are the same.
  defp free_ports(count) do
    listeners = Enum.map(1..count, fn _index -> listen() end)
    Enum.each(listeners, fn {socket, _port} -> :gen_tcp.close(socket) end)

    Enum.map(listeners, fn {_socket, port} -> port end)
  end

  defp claim!(lock_port, server_ports, await \\ fn -> :ok end) do
    RunLock.claim!(lock_port, server_ports, await, fn -> send(self(), :cleared) end)
  end

  describe "claim!/4" do
    test "clears what earlier runs left and holds the lock" do
      [lock_port, server_port] = free_ports(2)

      assert claim!(lock_port, [server_port]) == :ok
      assert_received :cleared

      assert_raise RuntimeError, ~r/another run of the pages benchmark is in progress/, fn ->
        claim!(lock_port, [])
      end
    end

    test "waits for a killed run before checking the server ports" do
      {server_socket, server_port} = listen()
      [lock_port] = free_ports(1)

      await = fn ->
        refute_received :cleared
        :gen_tcp.close(server_socket)
      end

      assert claim!(lock_port, [server_port], await) == :ok
      assert_received :cleared
    end

    test "raises before clearing anything when another run holds the lock" do
      {_socket, lock_port} = listen()

      assert_raise RuntimeError, ~r/It holds port #{lock_port}/, fn ->
        claim!(lock_port, [])
      end

      refute_received :cleared
    end

    test "raises before clearing anything when a server port is taken" do
      {_socket, server_port} = listen()
      [lock_port, free_port] = free_ports(2)

      assert_raise RuntimeError, ~r/port #{server_port} is taken/, fn ->
        claim!(lock_port, [free_port, server_port])
      end

      refute_received :cleared
    end
  end
end
