# credo:disable-for-this-file Credo.Check.Readability.Specs
# Started by a DynamicSupervisor that puts an arg in front of the one in the child spec.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module70 do
  def start_link(extra_arg, arg), do: Agent.start_link(fn -> {extra_arg, arg} end)
end
