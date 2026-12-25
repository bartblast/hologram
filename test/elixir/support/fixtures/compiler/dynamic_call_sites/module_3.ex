# credo:disable-for-this-file Credo.Check.Readability.Specs
# credo:disable-for-this-file Credo.Check.Refactor.Apply
defmodule Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module3 do
  alias Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module2

  # Module3 has no target/3: the fixture's calls are read, never run.
  @dialyzer {:no_missing_calls, make_fun_calls: 0}

  def apply_call(module), do: apply(__MODULE__, :target, [module, []])

  def call_in_anonymous_function(module), do: fn -> target(module, []) end

  def call_of_other_function(module), do: other(module)

  def call_on_rebound_param(module) do
    module = module || Module2
    target(module, [])
  end

  def call_with_state_value(component), do: target(component.state.module, [])

  def calls_repeated(module), do: {target(module, []), target(Module2, [])}

  # The first call passes the parameter after the front arg, the second one calls target/3.
  def front_arg_calls(module) do
    {
      Agent.get(:agent, __MODULE__, :target, [module]),
      Agent.get(:agent, __MODULE__, :target, [module, []]),
      Task.Supervisor.async_stream(:supervisor, [], __MODULE__, :target, [module])
    }
  end

  def hibernate_call(module), do: :erlang.hibernate(__MODULE__, :target, [module, []])

  def local_call(module), do: target(module, [])

  # The second one makes target/3.
  def make_fun_calls do
    {
      Function.capture(__MODULE__, :target, 2),
      Function.capture(__MODULE__, :target, 3)
    }
  end

  def other(module), do: module

  def remote_call(fields), do: __MODULE__.target(Module2, fields)

  # The state of the agent and the elements of the streams come before the args written out.
  def spawn_functions_adding_arg(module) do
    {
      Agent.update(:my_agent, __MODULE__, :target, [module]),
      Task.async_stream([], __MODULE__, :target, [module]),
      Task.Supervisor.async_stream(:my_supervisor, [], __MODULE__, :target, [module])
    }
  end

  def spawn_functions_of_agent_and_task(module) do
    {
      Agent.start_link(__MODULE__, :target, [module, []]),
      Task.async(__MODULE__, :target, [module, []]),
      Task.Supervisor.start_child(:my_supervisor, __MODULE__, :target, [module, []]),
      :proc_lib.start_link(__MODULE__, :target, [module, []])
    }
  end

  def spawn_call_after_local_call(module) do
    {target(Module2, []), spawn(__MODULE__, :target, [module, []])}
  end

  def spawn_functions(module) do
    {
      spawn(__MODULE__, :target, [module, []]),
      spawn_link(__MODULE__, :target, [module, []]),
      spawn_monitor(__MODULE__, :target, [module, []]),
      :erlang.spawn_opt(__MODULE__, :target, [module, []], []),
      :erlang.spawn_request(__MODULE__, :target, [module, []]),
      :erlang.spawn_request(__MODULE__, :target, [module, []], []),
      :erlang.spawn(node(), __MODULE__, :target, [module, []]),
      :erlang.spawn_link(node(), __MODULE__, :target, [module, []]),
      :erlang.spawn_monitor(node(), __MODULE__, :target, [module, []]),
      :erlang.spawn_opt(node(), __MODULE__, :target, [module, []], []),
      :erlang.spawn_request(node(), __MODULE__, :target, [module, []]),
      :erlang.spawn_request(node(), __MODULE__, :target, [module, []], [])
    }
  end

  def target(module, fields), do: {module, fields}

  def timer_functions(module) do
    {
      :timer.apply_after(1, __MODULE__, :target, [module, []]),
      :timer.apply_interval(1, __MODULE__, :target, [module, []]),
      :timer.apply_repeatedly(1, __MODULE__, :target, [module, []])
    }
  end

  # The ones that put an argument in front of the args list pass the parameter after it.
  def tuple_calls(module) do
    {
      Registry.dispatch(:registry, :key, {__MODULE__, :target, [module]}),
      Registry.dispatch(:registry, :key, {__MODULE__, :target, [module, []]}),
      :rpc.pmap({__MODULE__, :target}, [module], []),
      :rpc.parallel_eval([
        {__MODULE__, :target, [module, []]},
        {__MODULE__, :target, [Module2, []]}
      ])
    }
  end
end
