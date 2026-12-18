# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module45 do
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module46
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Struct1

  defstruct [:field_1]

  def my_fun_1(items) do
    Enum.map(items, fn item -> my_fun_2(item) end)
  end

  def my_fun_2(item) do
    Module46.my_fun(item)
  end

  def my_fun_3, do: :ok

  def my_fun_4, do: Struct1
end
