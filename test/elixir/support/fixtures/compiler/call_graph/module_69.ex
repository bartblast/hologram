# credo:disable-for-this-file Credo.Check.Readability.Specs
# Like Module63, for a child that a function gives.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module69 do
  use Agent

  def start_link(arg), do: Agent.start_link(fn -> arg end)
end
