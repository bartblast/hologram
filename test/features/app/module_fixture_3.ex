defmodule HologramFeatureTests.ModuleFixture3 do
  # credo:disable-for-next-line Credo.Check.Readability.PredicateFunctionNames
  def is_integer(term), do: Kernel.is_integer(term)

  def reverse(list), do: Enum.reverse(list)
end
