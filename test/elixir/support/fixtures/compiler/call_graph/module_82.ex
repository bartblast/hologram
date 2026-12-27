# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module82 do
  def start_link(arg), do: GenServer.start_link(:my_server, arg)

  def switch_server(data), do: {:keep_state, data, [{:change_callback_module, :my_other_server}]}
end
