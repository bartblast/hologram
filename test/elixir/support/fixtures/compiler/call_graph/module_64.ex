# credo:disable-for-this-file Credo.Check.Readability.Specs
# A module with neither child_spec/1 nor an OTP behaviour, started by a child spec only.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module64 do
  def start(arg, step), do: Agent.start_link(fn -> arg + step end)
end
