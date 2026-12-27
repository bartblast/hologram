# credo:disable-for-this-file Credo.Check.Readability.Specs
# A GenServer that declares no OTP behaviour.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module83 do
  def handle_info(_message, state), do: {:noreply, state}

  def init(arg), do: {:ok, arg}

  def my_fun, do: :ok

  def start_link(arg), do: GenServer.start_link(__MODULE__, arg)
end
