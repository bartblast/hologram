# credo:disable-for-this-file Credo.Check.Readability.Specs
# A task that asks for the file of a module.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module89 do
  def my_fun(module), do: Task.async(:code, :is_loaded, [module])
end
