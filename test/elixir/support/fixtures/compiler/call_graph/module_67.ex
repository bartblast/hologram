# credo:disable-for-this-file Credo.Check.Readability.Specs
# Calls that take the module, the name and the args of the function they run.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module67 do
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module46

  def agent(agent, arg), do: Agent.update(agent, Module46, :my_fun, [arg])

  def agent_with_unknown_args(agent, args), do: Agent.update(agent, Module46, :my_fun, args)

  def dispatch(registry, arg),
    do: Registry.dispatch(registry, :my_key, {Module46, :my_fun, [arg]})

  def dispatch_with_fun(registry, fun), do: Registry.dispatch(registry, :my_key, fun)

  def rpc(arg), do: :rpc.call(node(), Module46, :my_fun, [arg])

  def spawned(arg), do: spawn(Module46, :my_fun, [arg])

  def spawned_with_unknown_args(args), do: spawn(Module46, :my_fun, args)

  def spawned_with_unknown_function(function, arg), do: spawn(Module46, function, [arg])

  def spawned_with_unknown_module(module, arg), do: spawn(module, :my_fun, [arg])

  def task(arg), do: Task.async(Module46, :my_fun, [arg])
end
