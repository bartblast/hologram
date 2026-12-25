# credo:disable-for-this-file Credo.Check.Readability.Specs
# Lists children by child specs. Each function that lists one also calls Module5.start_link/1 with a
# written module, which alone would keep its site closed.
defmodule Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module4 do
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module2
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module5

  def unknown_args(args) do
    {Module5.start_link(Module2), [%{id: 1, start: {Module5, :start_link, args}}]}
  end

  def unknown_module(worker, module) do
    {Module5.start_link(Module2), [%{id: 1, start: {worker, :start_link, [module]}}]}
  end

  def unknown_module_with_literal(worker) do
    {Module5.start_link(Module2), [%{id: 1, start: {worker, :start_link, [Module2]}}]}
  end

  def unknown_module_with_param_from_literal(worker), do: unknown_module(worker, Module2)

  def unknown_module_with_param_from_state_value(worker, component) do
    unknown_module(worker, component.state.module)
  end
end
