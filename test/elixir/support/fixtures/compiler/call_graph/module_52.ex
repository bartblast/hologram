# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module52 do
  def by_name(module, args), do: module.format("~p", args)

  def heavy_capitalize(string, mode), do: String.capitalize(string, mode)

  def heavy_format(arg), do: :io_lib.format("~p", [arg])

  def light_capitalize(string), do: String.capitalize(string, :ascii)

  def light_format(arg), do: :io_lib.format("~s", [arg])
end
