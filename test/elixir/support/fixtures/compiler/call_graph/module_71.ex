# credo:disable-for-this-file Credo.Check.Readability.Specs
# Calls functions of a module that has child_spec/1, but doesn't give it to a supervisor.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module71 do
  def my_fun do
    task = Task.async(fn -> :ok end)
    Task.await(task)
  end
end
