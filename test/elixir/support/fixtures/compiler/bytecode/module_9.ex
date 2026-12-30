# An implementation of the Inspect protocol derived with only some of the fields, which are out of
# alphabetical order.
defmodule Hologram.Test.Fixtures.Compiler.Bytecode.Module9 do
  @derive {Inspect, only: [:b, :c]}
  defstruct [:c, :b, a: 1]
end
