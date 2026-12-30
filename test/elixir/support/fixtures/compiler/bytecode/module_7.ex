# An implementation of the Inspect protocol derived with all the fields, which are all optional.
defmodule Hologram.Test.Fixtures.Compiler.Bytecode.Module7 do
  @derive {Inspect, optional: :all}
  defstruct [:c, :a, b: 1]
end
