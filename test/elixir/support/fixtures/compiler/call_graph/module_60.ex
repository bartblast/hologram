# credo:disable-for-this-file Credo.Check.Readability.Specs
# A module with child_spec/1 and no OTP behaviour.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module60 do
  use Agent

  def start_link(arg), do: Agent.start_link(fn -> arg end)
end
