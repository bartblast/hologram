# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module51 do
  defstruct [:schema]
end

defimpl String.Chars, for: Hologram.Test.Fixtures.Compiler.CallGraph.Module51 do
  def to_string(wrapper) do
    inspect(wrapper.schema.__changeset__())
  end
end
