# credo:disable-for-this-file Credo.Check.Readability.Specs
# A module that is no protocol, with a function named like a protocol's.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module71 do
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module1

  def impl_for(_term), do: Module1
end
