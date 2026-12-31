# credo:disable-for-this-file Credo.Check.Readability.Specs
# A special process, which declares no OTP behaviour.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module88 do
  def loop(parent, state) do
    receive do
      {:system, from, request} ->
        :sys.handle_system_msg(request, from, parent, __MODULE__, [], state)
    end
  end

  def my_fun, do: :ok

  def system_continue(parent, _debug, state), do: loop(parent, state)

  def system_get_state(state), do: {:ok, state}

  def system_terminate(reason, _parent, _debug, _state), do: exit(reason)
end
