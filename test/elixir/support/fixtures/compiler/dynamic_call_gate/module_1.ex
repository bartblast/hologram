# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module1 do
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module2

  # Calls __changeset__/0 on its parameter.
  def build(module), do: module.__changeset__()

  # Calls __changeset__/0 on its second parameter. An agent passes its state as the first one.
  def build_in_agent(_state, module), do: module.__changeset__()

  # Names build/1 but not its module, so the graph has no edge to it.
  def calling_indirectly(builder, module), do: builder.build(module)

  def calling_indirectly_with_literal(builder), do: calling_indirectly(builder, Module2)

  def calling_indirectly_with_state_value(builder, component) do
    calling_indirectly(builder, component.state.module)
  end

  def capturing, do: Enum.map([Module2], &build/1)

  # Also calls build/1 with a written module, which alone would keep its site closed.
  def capturing_by_name, do: {build(Module2), Function.capture(__MODULE__, :build, 1)}

  def forwarding(module), do: build(module)

  def forwarding_with_literal, do: forwarding(Module2)

  def forwarding_with_state_value(component), do: forwarding(component.state.module)

  def in_agent(module), do: Agent.get(:agent, __MODULE__, :build_in_agent, [module])

  def in_agent_with_literal, do: in_agent(Module2)

  def in_agent_with_state_value(component), do: in_agent(component.state.module)

  # The functions named indirect_* also reach a caller of build/1 that passes a written module.
  def indirect_with_literal(builder), do: {with_literal(), builder.build(Module2)}

  def indirect_with_param_from_literal(builder) do
    {with_literal(), calling_indirectly_with_literal(builder)}
  end

  def indirect_with_param_from_state_value(builder, component) do
    {with_literal(), calling_indirectly_with_state_value(builder, component)}
  end

  def indirect_with_state_value(builder, component) do
    {with_literal(), builder.build(component.state.module)}
  end

  def indirect_with_unknown_args(builder, args) do
    {with_literal(), apply(builder, :build, args)}
  end

  def no_call, do: :ok

  def recursive(module, 0), do: build(module)

  def recursive(module, count), do: recursive(module, count - 1)

  def recursive_indirectly(_caller, module, 0), do: forwarding(module)

  def recursive_indirectly(caller, module, count) do
    caller.recursive_indirectly(caller, module, count - 1)
  end

  def recursive_indirectly_with_literal(caller), do: recursive_indirectly(caller, Module2, 3)

  def recursive_with_literal, do: recursive(Module2, 3)

  def with_literal, do: build(Module2)

  def with_state_value(component), do: build(component.state.module)
end
