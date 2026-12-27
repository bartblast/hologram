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

  def child_start_after_local_call(module) do
    {target(Module2, []), %{id: 1, start: {__MODULE__, :target, [module, []]}}}
  end

  def child_start_in_pattern(child_spec) do
    case child_spec do
      %{start: {__MODULE__, :target, [module, []]}} -> module
      _other_child_spec -> nil
    end
  end

  def child_start_running_function_with_fewer_args(module) do
    %{id: 1, start: {:proc_lib, :start_link, [__MODULE__, :target, [module]]}}
  end

  def child_start_with_more_args(module, arg) do
    %{id: 1, start: {__MODULE__, :target, [module, [], arg]}}
  end

  def child_start_with_unknown_tail(module, args) do
    %{id: 1, start: {__MODULE__, :target, [module | args]}}
  end

  def child_start_with_unknown_args(args), do: %{id: 1, start: {__MODULE__, :target, args}}

  # The second one puts the state of the agent before the arg written out.
  def child_starts_naming_function(module) do
    [
      %{id: 1, start: {:proc_lib, :start_link, [__MODULE__, :target, [module, []]]}},
      %{id: 2, start: {Agent, :update, [:agent, __MODULE__, :target, [module]]}}
    ]
  end

  def child_starts_of_other_functions(module) do
    [
      %{id: 1, start: {__MODULE__, :other, [module, []]}},
      %{id: 2, start: {Module2, :target, [module, []]}}
    ]
  end

  # A supervisor can add the args missing in each start.
  def child_starts_with_fewer_args(module) do
    [
      %{id: 1, start: {__MODULE__, :target, []}},
      %{id: 2, start: {__MODULE__, :target, [module]}}
    ]
  end

  # One in each place a start tuple can be in.
  def child_starts_written_out(module, child_spec) do
    {
      %{id: 1, start: {__MODULE__, :target, [module, []]}},
      %{child_spec | start: {__MODULE__, :target, [module, []]}},
      [id: 1, start: {__MODULE__, :target, [module, []]}],
      {1, {__MODULE__, :target, [module, []]}, :permanent, 5_000, :worker, []}
    }
  end

  # Neither is a start function, since target doesn't start with start.
  def data_naming_function(module, helper) do
    {
      {__MODULE__, :target, [module, []]},
      helper.child(__MODULE__, :target, [module, []])
    }
  end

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

  # The functions named runner_* and runners_* call target/2 through a function that runs the one its args
  # name, which is itself called with apply/3, held in a variable or run by another such function.
  def runner_applied(module) do
    {
      apply(:proc_lib, :spawn_link, [__MODULE__, :target, [module, []]]),
      apply(Agent, :update, [:agent, __MODULE__, :target, [module]]),
      apply(:erlang, :apply, [__MODULE__, :target, [module, []]])
    }
  end

  def runner_applied_after_local_call(module) do
    {target(Module2, []), apply(:proc_lib, :spawn_link, [__MODULE__, :target, [module, []]])}
  end

  # These run another function, or one with another arity.
  def runner_applied_on_other_functions(module) do
    {
      apply(:proc_lib, :spawn_link, [__MODULE__, :other, [module, []]]),
      apply(:proc_lib, :spawn_link, [Module2, :target, [module, []]]),
      apply(:proc_lib, :spawn_link, [__MODULE__, :target, [module]]),
      apply(:erlang, :apply, [&other/1, [module]])
    }
  end

  def runner_applied_with_unknown_args(args) do
    {
      apply(:proc_lib, :spawn_link, args),
      apply(:erlang, :apply, args),
      spawn(:erlang, :apply, args)
    }
  end

  def runner_applied_with_unknown_target(target_module, function, module) do
    {
      apply(:proc_lib, :spawn_link, [target_module, :target, [module, []]]),
      apply(:proc_lib, :spawn_link, [__MODULE__, function, [module, []]])
    }
  end

  def runner_function_in_variable(function, module) do
    apply(:proc_lib, function, [__MODULE__, :target, [module, []]])
  end

  def runner_module_in_variable(runner, module) do
    runner.spawn_link(__MODULE__, :target, [module, []])
  end

  def runner_module_in_variable_applied(runner, module, args) do
    {
      apply(runner, :spawn_link, [__MODULE__, :target, [module, []]]),
      apply(runner, :spawn_link, args)
    }
  end

  # The last two go through two functions before target/2.
  def runners_run_by_runners(module) do
    {
      spawn(:proc_lib, :spawn_link, [__MODULE__, :target, [module, []]]),
      spawn(:erlang, :apply, [__MODULE__, :target, [module, []]]),
      apply(:proc_lib, :spawn_link, [:timer, :tc, [__MODULE__, :target, [module, []]]]),
      spawn(:proc_lib, :spawn_link, [:timer, :tc, [__MODULE__, :target, [module, []]]])
    }
  end

  def runners_run_by_unnamed_runners(runner, module, args) do
    {
      spawn(runner, :spawn_link, [__MODULE__, :target, [module, []]]),
      spawn(:proc_lib, :spawn_link, [module, :target, [module, []]]),
      spawn(:proc_lib, :spawn_link, [__MODULE__, :target, args])
    }
  end

  # The server_handler_* functions start init/3, which this module doesn't have.
  def server_handler_start_with_all_args(module),
    do: %{id: 1, start: {__MODULE__, :init, [module, [], []]}}

  # Each start may run init/3, but doesn't name it.
  def server_handler_starts_not_written_out(function, start, args),
    do: [%{id: 1, start: {__MODULE__, function, args}}, %{id: 2, start: start}]

  # The args list of the last one has a tail that isn't written out.
  def server_handler_starts_with_fewer_args(module, args) do
    [
      %{id: 1, start: {__MODULE__, :init, [module]}},
      %{id: 2, start: {__MODULE__, :init, args}},
      %{id: 3, start: {__MODULE__, :init, [module, [], [] | args]}}
    ]
  end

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

  # Each start has a part that isn't written out, and may run target/2. The third one can also be one
  # of a function that runs the function its args name.
  def unknown_child_start_parts(target_module, function, module, args) do
    [
      %{id: 1, start: {target_module, :target, [module, []]}},
      %{id: 2, start: {__MODULE__, function, [module, []]}},
      %{id: 3, start: {target_module, function, args}},
      %{id: 4, start: {:proc_lib, :start_link, [__MODULE__, function, [module, []]]}},
      %{id: 5, start: {:rpc, :multicall, [[node()], __MODULE__, function, [module, []]]}}
    ]
  end

  # Each start has a part that isn't written out, and one that is and isn't target/2's.
  def unknown_child_start_parts_of_other_functions(target_module, function, module) do
    [
      %{id: 1, start: {target_module, :other, [module, []]}},
      %{id: 2, start: {Module2, function, [module, []]}}
    ]
  end

  # Each start has a part that isn't written out, and fewer args than target/2 takes.
  def unknown_child_start_parts_with_fewer_args(target_module, function, module) do
    [
      %{id: 1, start: {target_module, :target, [module]}},
      %{id: 2, start: {__MODULE__, function, [module]}}
    ]
  end

  # The last one is a start function that runs the function its args name.
  def unknown_child_starts(start, args) do
    [
      %{id: 1, start: start},
      %{id: 2, start: other(start)},
      %{id: 3, start: {:proc_lib, :start_link, args}}
    ]
  end

  # The functions named unknown_function_* take the name of the function they call as a parameter.
  def unknown_function_after_local_call(function, module) do
    {target(Module2, []), apply(__MODULE__, function, [module, []])}
  end

  # With a node or nodes first, the third argument is the function, which decides the form of the call
  # when it's written out.
  def unknown_function_after_node(function, module) do
    {
      :erlang.spawn_request(node(), __MODULE__, function, [module, []]),
      :rpc.multicall([node()], __MODULE__, function, [module, []])
    }
  end

  def unknown_function_in_apply(function, module), do: apply(__MODULE__, function, [module, []])

  def unknown_function_in_make_fun(function), do: Function.capture(__MODULE__, function, 2)

  def unknown_function_in_spawn(function, module) do
    spawn(__MODULE__, function, [module, []])
  end

  def unknown_function_in_tuple(function, module) do
    :rpc.parallel_eval([{__MODULE__, function, [module, []]}])
  end

  def unknown_function_on_other_module(function, module) do
    {
      apply(Module2, function, [module, []]),
      spawn(Module2, function, [module, []]),
      Function.capture(Module2, function, 2)
    }
  end

  def unknown_function_on_unknown_module(target_module, function, module) do
    {
      apply(target_module, function, [module, []]),
      spawn(target_module, function, [module, []]),
      Function.capture(target_module, function, 2)
    }
  end

  # The first call passes the parameter after the front arg, the second one calls a function with
  # three params.
  def unknown_function_with_front_arg(function, module) do
    {
      Agent.get(:agent, __MODULE__, function, [module]),
      Agent.get(:agent, __MODULE__, function, [module, []])
    }
  end

  def unknown_function_with_other_arity(function, module) do
    {
      apply(__MODULE__, function, [module]),
      spawn(__MODULE__, function, [module]),
      Function.capture(__MODULE__, function, 3)
    }
  end

  def unknown_function_with_unknown_args(function, args, arity) do
    {
      apply(__MODULE__, function, args),
      spawn(__MODULE__, function, args),
      Agent.get(:agent, __MODULE__, function, args),
      Function.capture(__MODULE__, function, arity)
    }
  end

  # The third argument of dispatch/3 is a function too, and the ones here can't be a target.
  def unknown_target_not_counted(module) do
    {
      Registry.dispatch(:registry, :key, fn entries -> {entries, module} end),
      Registry.dispatch(:registry, :key, &other/1),
      Registry.dispatch(:registry, :key, {__MODULE__, :other, [module]}),
      :rpc.parallel_eval([{__MODULE__, :other, [module]}])
    }
  end

  # Each function takes the target in another shape.
  def unknown_targets(target, module_function, targets) do
    {
      Registry.dispatch(:registry, :key, target),
      Registry.dispatch(:registry, :key, target, []),
      :rpc.pmap(module_function, [], []),
      :rpc.parallel_eval(targets)
    }
  end

  # The first item names target/2, the second one isn't written out.
  def unknown_target_in_list(module, target) do
    :rpc.parallel_eval([{__MODULE__, :target, [module, []]}, target])
  end

  # No function that runs the one its args name has the written parts of these.
  def unknown_module_without_runner(runner, module) do
    {
      runner.build(__MODULE__, :target, [module, []]),
      runner.spawn_link(module),
      apply(runner, :build, [__MODULE__, :target, [module, []]])
    }
  end

  # These name the function, but not the rest.
  def written_function_with_unknown_rest(target_module, module, args, arity) do
    {
      apply(target_module, :target, [module, []]),
      apply(__MODULE__, :target, args),
      spawn(target_module, :target, [module, []]),
      spawn(__MODULE__, :target, args),
      Function.capture(target_module, :target, 2),
      Function.capture(__MODULE__, :target, arity)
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
