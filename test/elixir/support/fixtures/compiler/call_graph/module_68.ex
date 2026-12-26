# credo:disable-for-this-file Credo.Check.Readability.Specs
# Calls of functions made by name, with apply/3 or on a module known only at runtime, and captures.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module68 do
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module46

  def applied(arg), do: :erlang.apply(Module46, :my_fun, [arg])

  def applied_with_unknown_args(args), do: :erlang.apply(Module46, :my_fun, args)

  def applied_with_unknown_function(function, arg), do: :erlang.apply(Module46, function, [arg])

  def applied_with_unknown_module(module, arg), do: :erlang.apply(module, :my_fun, [arg])

  def captured, do: &Module46.my_fun/1

  def captured_by_name, do: :erlang.make_fun(Module46, :my_fun, 1)

  def captured_with_unknown_arity(arity), do: :erlang.make_fun(Module46, :my_fun, arity)

  def captured_with_unknown_function(function), do: :erlang.make_fun(Module46, function, 1)

  def captured_with_unknown_module(module), do: :erlang.make_fun(module, :my_fun, 1)

  def fun_call(fun, arg), do: fun.(arg)

  def fun_call_in_closure(fun), do: fn arg -> fun.(arg) end

  def remote_call(arg), do: Module46.my_fun(arg)
end
