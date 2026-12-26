# credo:disable-for-this-file Credo.Check.Readability.Specs
# credo:disable-for-this-file Credo.Check.Refactor.Apply
defmodule Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module3 do
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module1
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module2

  # erlc keeps the exported functions and inlines their local calls. A remote call stays a call.
  @compile {:inline,
            inlined: 1,
            inlined_calling_build: 1,
            inlined_calling_build_remotely: 1,
            inlined_calling_indirectly: 2,
            inlined_calling_inlined: 1}

  # hibernate/3 never returns.
  @dialyzer {:no_return, hibernating_with_literal: 0, hibernating_with_state_value: 1}

  # Calls __changeset__/0 on its parameter.
  def build(module), do: module.__changeset__()

  # Like build/1, with an agent's state first.
  def build_in_agent(_state, module), do: module.__changeset__()

  # Calls __changeset__/0 on the state of an agent.
  def build_agent_state(module, _arg), do: module.__changeset__()

  # Only a task calls it.
  def build_in_task(module), do: module.__changeset__()

  def calling_inlined_with_param(module), do: {:ok, inlined(module)}

  def calling_inlined_with_literal, do: __MODULE__.inlined(Module2)

  def hibernating_with_literal do
    {Module1.with_literal(), :erlang.hibernate(Module1, :build, [Module2])}
  end

  def hibernating_with_state_value(component) do
    {Module1.with_literal(), :erlang.hibernate(Module1, :build, [component.state.module])}
  end

  def in_agent_with_literal(agent) do
    {build_in_agent(nil, Module2), Agent.update(agent, __MODULE__, :build_in_agent, [Module2])}
  end

  def in_agent_with_state_value(agent, component) do
    {
      build_in_agent(nil, Module2),
      Agent.update(agent, __MODULE__, :build_in_agent, [component.state.module])
    }
  end

  def in_agent_with_unknown_state(agent) do
    {build_agent_state(Module2, 1), Agent.update(agent, __MODULE__, :build_agent_state, [1])}
  end

  def in_comprehension_with_literal(list) do
    for item <- list, do: {item, build(Module2)}
  end

  def in_lambda_with_literal(list) do
    Enum.map(list, fn item -> {item, build(Module2)} end)
  end

  def in_lambda_with_param(list, module) do
    Enum.map(list, fn item -> {item, build(module)} end)
  end

  def in_lambda_with_param_from_literal(list), do: in_lambda_with_param(list, Module2)

  def in_lambda_with_state_value(component) do
    Enum.map(component.state.list, fn item -> {item, build(item)} end)
  end

  def inlined(module), do: module.__changeset__()

  def inlined_calling_build(module), do: {:ok, build(module)}

  def inlined_calling_build_remotely(module), do: {:ok, Module1.build(module)}

  # Names build/1 but not its module, so the graph has no edge to it.
  def inlined_calling_indirectly(builder, module), do: {:ok, builder.build(module)}

  # Holds enough code besides the call for erlc to inline the call into it.
  def inlined_calling_inlined(module) do
    result = inlined(module)

    case result do
      nil -> {:error, module}
      %{} -> {:ok, result, module}
      _fallback -> {:other, [result, module]}
    end
  end

  def in_only_task_with_literal, do: Task.async(__MODULE__, :build_in_task, [Module2])

  def in_only_task_with_state_value(component) do
    Task.async(__MODULE__, :build_in_task, [component.state.module])
  end

  def in_task_with_literal, do: {build(Module2), Task.async(__MODULE__, :build, [Module2])}

  def in_task_with_state_value(component) do
    {build(Module2), Task.async(__MODULE__, :build, [component.state.module])}
  end

  # The functions named runner_* call build/1 through a function that runs the one its args name, which
  # is itself called with apply/3, held in a variable or run by another such function. Each but the ones
  # named *_alone also calls build/1 with a written module, which alone would keep its site closed.
  def runner_applied(component) do
    {build(Module2),
     apply(:proc_lib, :spawn_link, [__MODULE__, :build, [component.state.module]])}
  end

  def runner_applied_with_literal do
    {build(Module2), apply(:proc_lib, :spawn_link, [__MODULE__, :build, [Module2]])}
  end

  def runner_applied_with_literal_alone do
    apply(:proc_lib, :spawn_link, [__MODULE__, :build, [Module2]])
  end

  def runner_in_variable(component) do
    runner = :proc_lib
    {build(Module2), runner.spawn_link(__MODULE__, :build, [component.state.module])}
  end

  def runner_in_variable_alone do
    runner = :proc_lib
    runner.spawn_link(__MODULE__, :build, [Module2])
  end

  def runner_name_in_variable(component) do
    function = :spawn_link

    {
      build(Module2),
      apply(:proc_lib, function, [__MODULE__, :build, [component.state.module]])
    }
  end

  def runner_spawned(component) do
    {build(Module2),
     spawn(:proc_lib, :spawn_link, [__MODULE__, :build, [component.state.module]])}
  end

  def runner_spawned_alone(component) do
    spawn(:proc_lib, :spawn_link, [__MODULE__, :build, [component.state.module]])
  end

  def runner_spawned_with_literal_alone do
    spawn(:proc_lib, :spawn_link, [__MODULE__, :build, [Module2]])
  end

  def spawning_indirectly_with_literal(builder) do
    {build(Module2), spawn_link(builder, :build, [Module2])}
  end

  def spawning_indirectly_with_state_value(builder, component) do
    {build(Module2), spawn_link(builder, :build, [component.state.module])}
  end

  # Names build/1 but not its module, so the graph has no edge to it.
  def spawning_runner_indirectly(builder, component) do
    spawn(:timer, :tc, [builder, :build, [component.state.module]])
  end

  def spawning_runner_of_reflection_function(component) do
    spawn(:timer, :tc, [component.state.module, :__changeset__, []])
  end

  def through_inlined(component) do
    {calling_inlined_with_literal(), calling_inlined_with_param(component.state.module)}
  end

  def through_inlined_calling_build(component) do
    {build(Module2), inlined_calling_build(component.state.module)}
  end

  def through_inlined_calling_build_remotely(component) do
    {Module1.build(Module2), inlined_calling_build_remotely(component.state.module)}
  end

  def through_inlined_calling_indirectly(builder, component) do
    {build(Module2), inlined_calling_indirectly(builder, component.state.module)}
  end

  def through_inlined_calling_indirectly_with_literal(builder) do
    {build(Module2), inlined_calling_indirectly(builder, Module2)}
  end

  def through_spawning_runner_indirectly(builder, component) do
    {build(Module2), spawning_runner_indirectly(builder, component)}
  end

  def through_two_inlined(component) do
    {calling_inlined_with_literal(), inlined_calling_inlined(component.state.module)}
  end

  # The functions named unknown_function_* hold the name of build/1 in a variable. Each but
  # unknown_function_alone/0 also calls it with a written module, which alone would keep its site closed.
  def unknown_function_alone do
    function = :build
    apply(__MODULE__, function, [Module2])
  end

  def unknown_function_applied(component) do
    function = :build
    {build(Module2), apply(__MODULE__, function, [component.state.module])}
  end

  def unknown_function_applied_with_literal do
    function = :build
    {build(Module2), apply(__MODULE__, function, [Module2])}
  end

  def unknown_function_captured do
    function = :build
    {build(Module2), Function.capture(__MODULE__, function, 1)}
  end

  def unknown_function_from_pattern(:build = function, component) do
    {build(Module2), apply(__MODULE__, function, [component.state.module])}
  end

  def unknown_function_spawned(component) do
    function = :build
    {build(Module2), spawn(__MODULE__, function, [component.state.module])}
  end

  # The functions named unknown_target_* hold the target, which names the module and the function, in
  # a variable. Each but the first also calls it with a written module.
  def unknown_target_and_unrelated_call(module, function, component) do
    target = {__MODULE__, :build_in_agent, [component.state.module]}
    {Registry.dispatch(:registry, :key, target), apply(module, function, [Module2, Module2])}
  end

  def unknown_target_dispatched(component) do
    target = {__MODULE__, :build_in_agent, [component.state.module]}
    {build_in_agent(nil, Module2), Registry.dispatch(:registry, :key, target)}
  end

  def unknown_target_evaluated(component) do
    target = {__MODULE__, :build, [component.state.module]}
    {build(Module2), :rpc.parallel_eval([target])}
  end

  def unknown_target_mapped(component) do
    target = {__MODULE__, :build_in_agent}
    {build_in_agent(nil, Module2), :rpc.pmap(target, [component.state.module], [1])}
  end

  def written_function_dispatched(component) do
    {
      build_in_agent(nil, Module2),
      Registry.dispatch(:registry, :key, fn entries -> {entries, component.state.module} end)
    }
  end

  # Nothing the function calls inlines inlined_calling_inlined/1, which passes its parameter on.
  def without_inlined_caller, do: calling_inlined_with_literal()
end
