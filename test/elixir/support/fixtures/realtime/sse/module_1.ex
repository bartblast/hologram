defmodule Hologram.Test.Fixtures.Realtime.SSE.Module1 do
  @behaviour Hologram.Realtime.SSE.Adapter

  @impl Hologram.Realtime.SSE.Adapter
  def handle_message(_conn, :goodbye), do: :closed

  def handle_message(conn, _message), do: {:cont, conn}

  @impl Hologram.Realtime.SSE.Adapter
  def watch(_conn), do: :ok
end
