# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.LibraryIR.Module3 do
  # erlc inlines these into their callers, so the BEAM file has the edges of the first one only on the
  # callers.
  @compile {:inline, call_module: 2, call_through: 2}

  def capture(module), do: Enum.map([1], &call_through(module, &1))

  def capture_by_name, do: &call_module/2

  def direct_caller(module, arg), do: call_module(module, arg)

  def indirect_caller(module, arg), do: call_through(module, arg)

  def other_arity(module), do: call_module(module)

  def other_function(arg), do: arg

  def overridable(module, arg), do: module.build(arg)

  defoverridable overridable: 2

  def overridable(module, arg), do: super(module, arg)

  defp call_module(module, arg), do: module.build(arg)

  defp call_module(arg), do: arg

  defp call_through(module, arg), do: call_module(module, arg)
end
