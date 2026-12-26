# credo:disable-for-this-file Credo.Check.Readability.Specs
# Its functions are named only as data, in Module72.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module73 do
  def applied(arg), do: arg

  def dispatched(entries, arg), do: {entries, arg}

  def not_run(arg), do: arg

  def run_by_apply(arg), do: arg

  def timed(arg), do: arg
end
