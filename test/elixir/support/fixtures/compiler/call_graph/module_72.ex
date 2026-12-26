# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module72 do
  def start_link(arg), do: GenServer.start_link(:my_server, arg)
end
