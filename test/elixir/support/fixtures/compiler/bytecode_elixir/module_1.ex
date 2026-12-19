defmodule Hologram.Test.Fixtures.Compiler.BytecodeElixir.Module1 do
  alias Hologram.Test.Fixtures.Compiler.BytecodeElixir.Module2

  def dot(value), do: value.name

  def inlined(value), do: String.to_atom(value)

  def local(value), do: inlined(value)

  def module_name, do: Module2

  def with_lambda(values), do: Enum.map(values, fn value -> Module2.fun(value) end)
end
