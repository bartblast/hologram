defmodule Hologram.Realtime.SSE.Adapter do
  @moduledoc false

  # What the realtime stream needs to know about the server it runs on: what the server sends
  # to the pump's mailbox. That is how a client that has gone away shows up there, and on some
  # servers also messages the server needs back to go on writing to the client.

  @doc """
  Handles a mailbox message the pump doesn't recognise: `:closed` ends the stream, `{:cont, conn}`
  leaves it running on the returned conn. Any hand-back the server needs for the message happens
  here.
  """
  @callback handle_message(Plug.Conn.t(), term) :: {:cont, Plug.Conn.t()} | :closed

  @doc """
  Arms whatever the server needs so that a departed client arrives in the pump's mailbox.
  Called once, right after the stream's response is opened.
  """
  @callback watch(Plug.Conn.t()) :: :ok
end
