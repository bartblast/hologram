# credo:disable-for-this-file Credo.Check.Readability.Specs
# credo:disable-for-this-file Credo.Check.Refactor.Apply
defmodule Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module5 do
  alias Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module2

  # Module2 has none of the named functions: the fixture's calls are read, never run.

  def apply_call(arg), do: apply(Module2, :build, [arg])

  def call_in_anonymous_function(arg), do: fn -> spawn(Module2, :build, [arg]) end

  def calls_nested, do: spawn(Module2, :outer, [spawn(Module2, :inner, [])])

  def calls_repeated(arg), do: {spawn(Module2, :build, [arg]), spawn(Module2, :build, [arg])}

  def erlang_hibernate(arg), do: :erlang.hibernate(Module2, :build, [arg, 1])

  # Each function name differs, so that each call is listed on its own.
  def front_arg_functions(agent, arg) do
    {
      Agent.get(agent, Module2, :agent_get, [arg]),
      Registry.dispatch(:my_registry, :my_key, {Module2, :registry_dispatch, [arg]}),
      Task.async_stream([1, 2], Module2, :task_async_stream, [arg]),
      :rpc.pmap({Module2, :rpc_pmap}, [arg], [1, 2])
    }
  end

  # Each function name of Module2 differs, so that each call is listed on its own.
  def nested_runners(arg, module) do
    {
      Task.start(:timer, :tc, [Module2, :timed, [arg]]),
      Task.start(:erlang, :apply, [Module2, :run_by_apply, [arg]]),
      Task.start(Registry, :dispatch, [:my_registry, :my_key, {Module2, :dispatched, [arg]}]),
      Task.start(:timer, :tc, [:proc_lib, :spawn, [Module2, :run_by_two, [arg]]]),
      Task.start(:timer, :tc, [module, :not_listed, [arg]])
    }
  end

  def parallel_eval(arg, call) do
    :rpc.parallel_eval([{Module2, :eval_1, [arg]}, call, {Module2, :eval_2, []}])
  end

  def proc_lib_hibernate(arg), do: :proc_lib.hibernate(Module2, :build, [arg, 1])

  def proc_lib_spawn(arg), do: :proc_lib.spawn(Module2, :build, [arg, 1])

  # Each function name differs, so that each call is listed on its own.
  def spawn_functions(arg) do
    {
      spawn(Module2, :spawn_3, [arg]),
      spawn_link(Module2, :spawn_link_3, [arg]),
      spawn_monitor(Module2, :spawn_monitor_3, [arg]),
      :erlang.spawn_opt(Module2, :spawn_opt_4, [arg], []),
      :erlang.spawn_request(Module2, :spawn_request_3, [arg]),
      :erlang.spawn_request(Module2, :spawn_request_4, [arg], []),
      :erlang.spawn(node(), Module2, :spawn_4, [arg]),
      :erlang.spawn_link(node(), Module2, :spawn_link_4, [arg]),
      :erlang.spawn_monitor(node(), Module2, :spawn_monitor_4, [arg]),
      :erlang.spawn_opt(node(), Module2, :spawn_opt_5, [arg], []),
      :erlang.spawn_request(node(), Module2, :spawn_request_4_node, [arg]),
      :erlang.spawn_request(node(), Module2, :spawn_request_5, [arg], [])
    }
  end

  def runner_applied(arg), do: apply(:timer, :tc, [Module2, :build, [arg]])

  def runner_in_other_arg(arg) do
    Module2
    |> spawn(:inner, [arg])
    |> Agent.get(Module2, :outer, [])
  end

  # Each function name differs, so that each call is listed on its own.
  def timer_functions(arg) do
    {
      :timer.apply_after(1, Module2, :apply_after, [arg]),
      :timer.apply_interval(1, Module2, :apply_interval, [arg]),
      :timer.apply_repeatedly(1, Module2, :apply_repeatedly, [arg])
    }
  end

  def variable_args(args) do
    {
      spawn(Module2, :build, args),
      :erlang.spawn_request(Module2, :build, args, []),
      :proc_lib.spawn(Module2, :build, args)
    }
  end

  def variable_function_name(function, arg) do
    {spawn(Module2, function, [arg]), :proc_lib.spawn(Module2, function, [arg])}
  end

  def variable_module(module, arg) do
    {spawn(module, :build, [arg]), :proc_lib.spawn(module, :build, [arg])}
  end
end
