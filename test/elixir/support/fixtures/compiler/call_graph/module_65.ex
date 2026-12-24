# credo:disable-for-this-file Credo.Check.Readability.Specs
# Like Module62, for a child listed as a bare module.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module65 do
  use Task

  def start_link(arg), do: Task.start_link(fn -> arg end)
end
