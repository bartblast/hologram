defmodule Hologram.Realtime.SSE.Adapters.BanditTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Realtime.SSE.Adapters.Bandit

  @max_window_size 2_147_483_647

  # The test process stands in for the connection's, so anything Bandit writes lands in its mailbox.
  defp http2_conn(send_window_size) do
    stream = %Bandit.HTTP2.Stream{
      connection_pid: self(),
      send_window_size: send_window_size,
      state: :remote_closed,
      stream_id: 1
    }

    %Plug.Conn{adapter: {Bandit.Adapter, %{transport: stream}}}
  end

  defp send_window_size(%Plug.Conn{adapter: {Bandit.Adapter, %{transport: stream}}}) do
    stream.send_window_size
  end

  describe "handle_message/2" do
    setup do
      [conn: Plug.Test.conn(:get, "/")]
    end

    test "closes the stream on an HTTP/2 stream reset", %{conn: conn} do
      assert handle_message(conn, {:bandit, {:rst_stream, 8}}) == :closed
    end

    test "closes the stream on a socket close and hands the message back to the socket's owner",
         %{conn: conn} do
      assert handle_message(conn, {:tcp_closed, :dummy_socket}) == :closed
      assert_received {:tcp_closed, :dummy_socket}
    end

    test "closes the stream on bytes from the socket and hands them back to the socket's owner",
         %{conn: conn} do
      assert handle_message(conn, {:tcp, :dummy_socket, "stray bytes"}) == :closed
      assert_received {:tcp, :dummy_socket, "stray bytes"}
    end

    test "passes an HTTP/2 window update on to Bandit" do
      conn = http2_conn(100)

      assert {:cont, updated_conn} = handle_message(conn, {:bandit, {:send_window_update, 50}})

      assert send_window_size(updated_conn) == 150
      refute_received _message
    end

    test "passes on every HTTP/2 window update when several are waiting" do
      conn = http2_conn(100)
      send(self(), {:bandit, {:send_window_update, 7}})

      assert {:cont, conn_1} = handle_message(conn, {:bandit, {:send_window_update, 50}})

      assert_received {:bandit, {:send_window_update, _delta}} = waiting_update
      assert {:cont, conn_2} = handle_message(conn_1, waiting_update)

      assert send_window_size(conn_2) == 157
      refute_received _message
    end

    test "closes the stream when an HTTP/2 stream reset is ahead of a window update" do
      conn = http2_conn(100)
      send(self(), {:bandit, {:rst_stream, 8}})

      assert handle_message(conn, {:bandit, {:send_window_update, 50}}) == :closed
    end

    test "closes the stream when an HTTP/2 window update overflows the window" do
      conn = http2_conn(@max_window_size)

      assert handle_message(conn, {:bandit, {:send_window_update, 1}}) == :closed
    end

    test "ignores any other message", %{conn: conn} do
      assert handle_message(conn, :some_unknown_message) == {:cont, conn}
    end
  end

  describe "watch/1" do
    test "arms the socket of an HTTP/1.1 connection, so a client close reaches the mailbox" do
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
      {:ok, port} = :inet.port(listen_socket)
      {:ok, client_socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
      {:ok, server_socket} = :gen_tcp.accept(listen_socket)

      adapter_state = %{
        transport: %{
          __struct__: Bandit.HTTP1.Socket,
          socket: %{socket: server_socket, transport_module: :inet}
        }
      }

      conn = %Plug.Conn{adapter: {Bandit.Adapter, adapter_state}}

      assert watch(conn) == :ok

      :ok = :gen_tcp.close(client_socket)

      assert_receive {:tcp_closed, ^server_socket}, 1_000

      :gen_tcp.close(listen_socket)
    end

    test "arms nothing for any other connection" do
      conn = Plug.Test.conn(:get, "/")

      assert watch(conn) == :ok
    end
  end
end
