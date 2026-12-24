# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module59 do
  def by_name(module, args), do: module.format("~p", args)

  def heavy_format(arg), do: :io_lib.format("~p", [arg])

  def light_format(arg), do: :io_lib.format("~s", [arg])
end
