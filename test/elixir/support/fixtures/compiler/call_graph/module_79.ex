# credo:disable-for-this-file Credo.Check.Readability.Specs
# Calls that can need the option code of the pretty_print rule, and ones that don't.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module79 do
  def applied_heavy(arg), do: :erlang.apply(:io_lib, :format, ["~p", [arg]])

  def applied_light(arg), do: :erlang.apply(:io_lib, :format, ["~s", [arg]])

  # The call doesn't show the name, but the function's code holds it.
  def applied_name_in_variable(module, arg) do
    name = :format
    :erlang.apply(module, name, [arg, []])
  end

  def dispatched_heavy(registry) do
    Registry.dispatch(registry, :my_key, {:io, :format, ["~p", []]})
  end

  def dispatched_light(registry) do
    Registry.dispatch(registry, :my_key, {:io, :format, ["~s", []]})
  end

  def heavy_in_closure, do: fn arg -> :io_lib.format("~p", [arg]) end

  def rule_module, do: %{a: :io}

  def spawned_heavy, do: spawn(:io_lib, :format, ["~p", []])

  def spawned_light, do: spawn(:io_lib, :format, ["~s", []])

  def task_heavy, do: Task.start(:timer, :tc, [:io, :format, ["~p", []]])

  def task_light, do: Task.start(:timer, :tc, [:io, :format, ["~s", []]])
end
