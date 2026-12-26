# credo:disable-for-this-file Credo.Check.Readability.Specs
# credo:disable-for-this-file Credo.Check.Refactor.Apply
defmodule Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module4 do
  alias Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module2

  # Module2 has no build/1: the fixture's calls are read, never run.
  @dialyzer {:no_missing_calls, make_fun_on_literal_module: 0}

  def apply_on_literal_module(schema), do: apply(Module2, :build, [schema])

  def apply_on_literal_module_with_variable_args(args), do: apply(Module2, :build, args)

  def apply_on_variable(module, schema), do: apply(module, :build, [schema])

  def apply_on_variable_with_no_args(module), do: apply(module, :build, [])

  def apply_on_variable_with_variable_args(module, args), do: apply(module, :build, args)

  def apply_with_variable_function_name(module, function, args),
    do: apply(module, function, args)

  def call_in_anonymous_function(module, schema), do: fn -> module.build(schema) end

  def call_in_nested_expression(module, schema), do: {:ok, [%{result: module.build(schema)}]}

  def call_on_literal_module(schema), do: Map.keys(schema)

  def call_on_param(module, schema), do: module.build(schema)

  def call_on_state_value(component, schema), do: component.state.module.build(schema)

  def call_with_literal(module), do: module.build(Module2)

  def call_with_literal_and_param(module, schema), do: module.build(Module2, schema)

  def call_with_no_args(module), do: module.build()

  def call_with_rebound_param(module, schema) do
    schema = schema || Module2
    module.build(schema)
  end

  def call_with_state_value(module, component), do: module.build(component.state.schema)

  def calls_nested(module, schema), do: module.outer(%{result: module.inner(schema)})

  def calls_repeated(module, schema), do: {module.build(schema), module.build(schema)}

  def capture_on_variable(module), do: &module.build/1

  def child_start_in_anonymous_function(module, schema) do
    fn -> %{id: 1, start: {module, :build, [schema]}} end
  end

  def child_start_on_literal_module(schema), do: %{id: 1, start: {Module2, :build, [schema]}}

  def child_start_on_literal_module_with_variable_args(args),
    do: %{id: 1, start: {Module2, :build, args}}

  def child_start_on_variable(module, schema), do: %{id: 1, start: {module, :build, [schema]}}

  def child_start_on_variable_with_variable_args(module, args),
    do: %{id: 1, start: {module, :build, args}}

  def child_start_on_variable_with_most_args(module, schema) do
    %{id: 1, start: {module, :build, [schema, 2, 3, 4, 5, 6, 7, 8]}}
  end

  def child_start_with_literal(module), do: %{id: 1, start: {module, :build, [Module2]}}

  def child_start_with_no_args(module), do: %{id: 1, start: {module, :build, []}}

  def child_start_with_state_value(module, component),
    do: %{id: 1, start: {module, :build, [component.state.schema]}}

  def child_start_with_variable_function_name(module, function, schema),
    do: %{id: 1, start: {module, function, [schema]}}

  # Each function name differs, so that each call is listed on its own.
  def child_starts_naming_function(module, schema, args) do
    [
      %{id: 1, start: {:proc_lib, :start_link, [module, :init, [schema]]}},
      %{id: 2, start: {:proc_lib, :start_link, [Module2, :init_args, args]}},
      %{id: 3, start: {:proc_lib, :start_link, [Module2, :init_literal_module, [schema]]}},
      %{id: 4, start: {Agent, :update, [:agent, module, :update, [schema]]}}
    ]
  end

  def child_starts_repeated(module, schema) do
    [
      %{id: 1, start: {module, :run, [schema]}},
      %{id: 2, start: {module, :build, [schema]}},
      %{id: 3, start: {module, :run, [schema]}}
    ]
  end

  def data_naming_function(args), do: {Module2, :build, args}

  def data_parts_naming_function(args), do: start_parts(Module2, :build, args)

  def front_arg_on_literal_module(schema), do: Agent.get(:agent, Module2, :build, [schema])

  def front_arg_on_literal_module_with_variable_args(args),
    do: Agent.get(:agent, Module2, :build, args)

  # Each function name differs, so that each call is listed on its own.
  def front_arg_functions_on_variable(module, schema) do
    {
      Agent.get(:agent, module, :get, [schema]),
      Agent.update(:agent, module, :update, []),
      Task.Supervisor.async_stream(:supervisor, [], module, :async_stream, [Module2])
    }
  end

  def hibernate_on_literal_module(schema), do: :erlang.hibernate(Module2, :build, [schema])

  def hibernate_on_literal_module_with_variable_args(args),
    do: :erlang.hibernate(Module2, :build, args)

  def hibernate_on_variable(module, schema), do: :erlang.hibernate(module, :build, [schema])

  def hibernate_on_variable_with_variable_args(module, args),
    do: :erlang.hibernate(module, :build, args)

  def hibernate_with_literal(module), do: :erlang.hibernate(module, :build, [Module2])

  def hibernate_with_variable_function_name(module, function, args),
    do: :erlang.hibernate(module, function, args)

  def local_call(schema), do: no_calls(schema)

  def make_fun_on_literal_module, do: :erlang.make_fun(Module2, :build, 1)

  def make_fun_on_literal_module_with_variable_arity(arity),
    do: :erlang.make_fun(Module2, :build, arity)

  def make_fun_on_variable(module), do: :erlang.make_fun(module, :build, 1)

  def make_fun_with_variable_arity(module, arity), do: :erlang.make_fun(module, :build, arity)

  def make_fun_with_variable_function_name(module, function),
    do: :erlang.make_fun(module, function, 1)

  def make_fun_with_zero_arity(module), do: :erlang.make_fun(module, :build, 0)

  def no_calls(schema), do: schema

  def runner_applied(module, schema), do: apply(:timer, :tc, [module, :build, [schema]])

  # Each function name differs, so that each call is listed on its own.
  def runners_run_by_runners(module, schema, args) do
    {
      spawn(:timer, :tc, [module, :on_variable, [schema]]),
      spawn(:timer, :tc, [Module2, :with_variable_args, args]),
      spawn(:timer, :tc, [:timer, :tc, [module, :nested_twice, [schema]]]),
      spawn(:erlang, :apply, [module, :applied, [schema]]),
      spawn(Agent, :get, [:agent, module, :with_front_arg, [schema]])
    }
  end

  def runners_run_by_runners_not_listed(module, function, schema) do
    {
      spawn(:timer, :tc, [Module2, :written_out, [schema]]),
      spawn(:timer, :tc, [module, :with_literal, [Module2]]),
      spawn(:timer, :tc, [module, function, [schema]])
    }
  end

  # The server_handler_* functions start init, which runs only on the server when it takes three args.
  def server_handler_start_on_literal_module_with_variable_args(args),
    do: %{id: 1, start: {Module2, :init, args}}

  def server_handler_start_on_variable(module), do: %{id: 1, start: {module, :init, [Module2]}}

  def server_handler_start_on_variable_with_all_args(module, schema),
    do: %{id: 1, start: {module, :init, [schema, :a, :b]}}

  def server_handler_start_on_variable_with_variable_args(module, args),
    do: %{id: 1, start: {module, :init, args}}

  # Each function name differs, so that each call is listed on its own.
  def spawn_functions_adding_arg(module, schema, args) do
    {
      Agent.update(:my_agent, module, :agent_update, [schema]),
      Agent.update(:my_agent, module, :agent_update_args, args),
      Task.async_stream([], module, :task_async_stream, [schema])
    }
  end

  # Each function name differs, so that each call is listed on its own.
  def spawn_functions_on_literal_module(schema) do
    {
      spawn_link(Module2, :spawn_link_3, [schema]),
      spawn_monitor(Module2, :spawn_monitor_3, [schema]),
      :erlang.spawn_opt(Module2, :spawn_opt_4, [schema], []),
      :erlang.spawn_link(node(), Module2, :spawn_link_4, [schema]),
      :erlang.spawn_request(Module2, :spawn_request_4, [schema], []),
      :erlang.spawn_request(node(), Module2, :spawn_request_4_node, [schema])
    }
  end

  def spawn_functions_on_literal_module_with_variable_args(args) do
    {
      spawn_link(Module2, :spawn_link_3, args),
      spawn_monitor(Module2, :spawn_monitor_3, args),
      :erlang.spawn_opt(Module2, :spawn_opt_4, args, []),
      :erlang.spawn_link(node(), Module2, :spawn_link_4, args),
      :erlang.spawn_request(Module2, :spawn_request_4, args, []),
      :erlang.spawn_request(node(), Module2, :spawn_request_4_node, args)
    }
  end

  def spawn_functions_on_variable(module, schema) do
    {
      spawn_link(module, :spawn_link_3, [schema]),
      spawn_monitor(module, :spawn_monitor_3, [schema]),
      :erlang.spawn_opt(module, :spawn_opt_4, [schema], []),
      :erlang.spawn_link(node(), module, :spawn_link_4, [schema]),
      :erlang.spawn_request(module, :spawn_request_4, [schema], []),
      :erlang.spawn_request(node(), module, :spawn_request_4_node, [schema])
    }
  end

  def spawn_on_literal_module(schema), do: spawn(Module2, :build, [schema])

  def spawn_on_literal_module_with_variable_args(args), do: spawn(Module2, :build, args)

  def spawn_on_variable(module, schema), do: spawn(module, :build, [schema])

  def spawn_on_variable_with_variable_args(module, args), do: spawn(module, :build, args)

  def spawn_opt_with_call_in_options(module, schema),
    do: :erlang.spawn_opt(module, :build, [schema], module.options(schema))

  def sql_start_on_variable_with_variable_args(module, args),
    do: %{id: 1, start: {module, :sql, args}}

  def start_outside_child_spec(args), do: {Module2, :start_link, args}

  def start_parts(module, function, args), do: {module, function, args}

  def start_parts_outside_child_spec(args), do: start_parts(Module2, :start_link, args)

  # Each function name differs, so that each call is listed on its own.
  def timer_functions_on_variable(module, schema) do
    {
      :timer.apply_after(1, module, :apply_after, [schema]),
      :timer.apply_interval(1, module, :apply_interval, [schema]),
      :timer.apply_repeatedly(1, module, :apply_repeatedly, [schema])
    }
  end

  def tuple_functions_on_literal_module(schema) do
    {
      Registry.dispatch(:registry, :key, {Module2, :dispatch, [schema]}),
      :rpc.pmap({Module2, :pmap}, [schema], []),
      :rpc.parallel_eval([{Module2, :parallel_eval, [schema]}])
    }
  end

  def tuple_functions_on_literal_module_with_variable_args(args) do
    {
      Registry.dispatch(:registry, :key, {Module2, :dispatch, args}),
      :rpc.pmap({Module2, :pmap}, args, []),
      :rpc.parallel_eval([{Module2, :parallel_eval, args}])
    }
  end

  # Each function name differs, so that each call is listed on its own.
  def tuple_functions_on_variable(module, schema) do
    {
      Registry.dispatch(:registry, :key, {module, :dispatch, [schema]}),
      :rpc.pmap({module, :pmap}, [schema], []),
      :rpc.parallel_eval([
        {module, :parallel_eval_1, [schema]},
        {module, :parallel_eval_2, [Module2, schema]}
      ])
    }
  end

  def tuple_functions_with_variable_tuple(mfa, module_function, args) do
    {
      Registry.dispatch(:registry, :key, mfa),
      :rpc.pmap(module_function, args, []),
      :rpc.parallel_eval([mfa])
    }
  end
end
