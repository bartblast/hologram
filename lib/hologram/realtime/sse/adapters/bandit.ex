defmodule Hologram.Realtime.SSE.Adapters.Bandit do
  @moduledoc false

  # Bandit runs the plug in a process of its own over HTTP/2 and in the process that owns
  # the connection over HTTP/1.1, so a departed client reaches the stream differently on
  # each. Everything here is matched by shape because Hologram doesn't depend on Bandit - a
  # Bandit that reshapes these internals falls through to noticing through the heartbeat.
  # Bandit's transport is reached through http_transport/0, since neither the compiler nor
  # Dialyzer can see it in a build without Bandit.

  @behaviour Hologram.Realtime.SSE.Adapter

  @compile {:no_warn_undefined, Bandit.HTTPTransport}

  # Bandit delivers a client's HTTP/2 stream reset to the stream's process, which is the
  # pump's. Left unhandled it would be swallowed and the stream would live on until a
  # heartbeat write fails.
  @impl Hologram.Realtime.SSE.Adapter
  def handle_message(_conn, {:bandit, {:rst_stream, _error_code}}), do: :closed

  # Over HTTP/2 a client grants the stream more room to send as it reads, and Bandit looks for
  # these grants in the mailbox only while it sends, so one the pump took would be lost and the
  # stream would stall once the room ran out. It is handed back, and an empty send makes Bandit
  # take one grant from the mailbox without writing anything. That is the oldest one, not always
  # this one, but as many are taken as were received. Leaving them all for the next event wouldn't
  # do: Bandit takes just one per send, and resets a stream that leaves too many unread.
  #
  # Bandit raises when a reset is ahead of the grant or the grant is invalid. The stream ends
  # then, as it does when writing an event fails.
  def handle_message(
        %Plug.Conn{
          adapter:
            {Bandit.Adapter, %{transport: %{__struct__: Bandit.HTTP2.Stream} = transport} = state}
        } = conn,
        {:bandit, {:send_window_update, _delta}} = message
      ) do
    send(self(), message)
    new_transport = http_transport().send_data(transport, "", false)

    {:cont, %{conn | adapter: {Bandit.Adapter, %{state | transport: new_transport}}}}
  rescue
    _error -> :closed
  end

  # Over HTTP/1.1 the pump watches its own socket (see watch/1), so a closed tab arrives
  # here rather than waiting for a heartbeat write to fail. The message is handed back
  # before closing: Thousand Island owns the socket and ends the connection on this
  # message, and without it would hold the dead connection open until its read timeout.
  def handle_message(_conn, {closed, _socket} = message)
      when closed in [:ssl_closed, :tcp_closed] do
    send(self(), message)
    :closed
  end

  # Anything else from the socket ends the stream too. An SSE client sends nothing once
  # the stream is open, so bytes or an error here mean the connection is no longer one.
  # Handed back for the same reason.
  def handle_message(_conn, {event, _socket, _payload} = message)
      when event in [:ssl, :ssl_error, :tcp, :tcp_error] do
    send(self(), message)
    :closed
  end

  def handle_message(conn, _message), do: {:cont, conn}

  # Over HTTP/1.1 Bandit reads nothing from the socket while the plug runs, so a closed tab
  # goes unnoticed until a heartbeat write fails. Asking for the socket's next event makes
  # the close arrive in the pump's mailbox instead. Over HTTP/2 there is nothing to arm -
  # the connection process reports a reset on its own.
  @impl Hologram.Realtime.SSE.Adapter
  def watch(%Plug.Conn{
        adapter:
          {Bandit.Adapter,
           %{
             transport: %{
               __struct__: Bandit.HTTP1.Socket,
               socket: %{socket: raw_socket, transport_module: transport_module}
             }
           }}
      }) do
    transport_module.setopts(raw_socket, active: :once)
    :ok
  end

  def watch(_conn), do: :ok

  defp http_transport, do: Bandit.HTTPTransport
end
