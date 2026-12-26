# credo:disable-for-this-file Credo.Check.Readability.Specs
# credo:disable-for-this-file Credo.Check.Refactor.Apply
# Runs functions through a function that another one runs.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module72 do
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module73

  def my_fun(arg) do
    Task.start(:timer, :tc, [Module73, :timed, [arg]])
    Task.start(:erlang, :apply, [Module73, :run_by_apply, [arg]])
    Task.start(Registry, :dispatch, [:my_registry, :my_key, {Module73, :dispatched, [arg]}])
    :erlang.apply(:timer, :tc, [Module73, :applied, [arg]])
  end
end
