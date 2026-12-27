# credo:disable-for-this-file Credo.Check.Readability.Specs
# credo:disable-for-this-file Credo.Check.Refactor.Apply
defmodule Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module1 do
  alias Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module2

  def apply_with_function_name(module), do: apply(module, :__schema__, [:fields])

  def apply_with_function_name_and_variable_args(module, args),
    do: apply(module, :__schema__, args)

  def apply_with_variable_function_name(module, function), do: apply(module, function, [])

  def call_in_anonymous_function(module), do: fn -> module.__changeset__() end

  def call_of_other_function(module), do: module.other_fun()

  def call_on_literal_module, do: Module2.__changeset__()

  def call_on_param(_other, module), do: module.__changeset__()

  def call_on_rebound_param(module) do
    module = module || Module2
    module.__changeset__()
  end

  def call_on_state_value(component), do: component.state.schema.__changeset__()

  def calls_repeated(module), do: {module.__changeset__(), module.__changeset__()}

  def changeset_dot_on_param(module), do: module.__changeset__

  def dot_on_param(module), do: module.__struct__

  def dot_with_schema_name(module), do: module.__schema__

  def front_arg_functions_with_function_name(module) do
    {
      Agent.get(:agent, module, :__schema__, []),
      Task.async_stream([:type], module, :__schema__, [:field])
    }
  end

  # The state in front of the args makes these call __changeset__/1 and __schema__/3.
  def front_arg_functions_with_other_arity(module) do
    {
      Agent.get(:agent, module, :__changeset__, []),
      Agent.get(:agent, module, :__schema__, [:type, :field])
    }
  end

  def hibernate_with_function_name(module), do: :erlang.hibernate(module, :__schema__, [:fields])

  def make_fun_with_variable_function_name(module, function),
    do: :erlang.make_fun(module, function, 0)

  def no_calls, do: :ok

  # The state in front of the args makes the last one call __schema__/2.
  def runners_run_by_runners(module) do
    {
      spawn(:timer, :tc, [module, :__changeset__, []]),
      spawn(:timer, :tc, [:timer, :tc, [module, :__schema__, [:fields]]]),
      spawn(Agent, :get, [:agent, module, :__schema__, [:field]])
    }
  end

  def runner_applied(module), do: apply(:timer, :tc, [module, :__changeset__, []])

  def runner_applied_by_runner(module, args),
    do: spawn(:erlang, :apply, [module, :__schema__, args])

  def runner_run_by_runner_on_literal_module,
    do: spawn(:timer, :tc, [Module2, :__changeset__, []])

  def schema_call_with_2_args(module, field), do: module.__schema__(:type, field)

  def spawn_with_function_name(module), do: spawn(module, :__schema__, [:fields])

  def spawn_with_function_name_and_variable_args(module, args),
    do: spawn(module, :__schema__, args)

  def spawn_function_adding_arg_with_function_name(module),
    do: Agent.get(:my_agent, module, :__schema__, [:field])

  def spawn_functions_with_function_name(module) do
    {
      :erlang.spawn_opt(module, :__schema__, [:fields], []),
      :erlang.spawn_request(module, :__schema__, [:type, :field], []),
      :erlang.spawn_request(node(), module, :__changeset__, [])
    }
  end

  def struct_call_with_fields(module, fields), do: module.__struct__(fields)

  def timer_functions_with_function_name(module) do
    {
      :timer.apply_after(1, module, :__schema__, [:fields]),
      :timer.apply_interval(1, module, :__schema__, [:type, :field]),
      :timer.apply_repeatedly(1, module, :__changeset__, [])
    }
  end

  # The entries and the element in front of the args make the first two call __schema__/1 and
  # __schema__/2.
  def tuple_functions_with_function_name(module) do
    {
      Registry.dispatch(:registry, :key, {module, :__schema__, []}),
      :rpc.pmap({module, :__schema__}, [:field], [:type]),
      :rpc.parallel_eval([{module, :__changeset__, []}])
    }
  end
end
