# credo:disable-for-this-file Credo.Check.Readability.Specs
# Like Module60, for a child listed as a bare module.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module63 do
  use Task

  def start_link(arg), do: Task.start_link(fn -> arg end)
end
