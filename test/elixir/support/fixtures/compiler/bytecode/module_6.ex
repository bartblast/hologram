# An implementation of the Inspect protocol derived without some of the fields, and with an optional one.
defmodule Hologram.Test.Fixtures.Compiler.Bytecode.Module6 do
  @derive {Inspect, except: [:a], optional: [:b]}
  defstruct [:c, :a, b: 1]
end
