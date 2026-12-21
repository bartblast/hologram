# credo:disable-for-this-file Credo.Check.Readability.Specs
# credo:disable-for-this-file Credo.Check.Refactor.Apply
defmodule Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module4 do
  alias Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module2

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

  def local_call(schema), do: no_calls(schema)

  def make_fun_on_literal_module, do: :erlang.make_fun(Module2, :build, 1)

  def make_fun_on_variable(module), do: :erlang.make_fun(module, :build, 1)

  def make_fun_with_variable_arity(module, arity), do: :erlang.make_fun(module, :build, arity)

  def make_fun_with_variable_function_name(module, function),
    do: :erlang.make_fun(module, function, 1)

  def make_fun_with_zero_arity(module), do: :erlang.make_fun(module, :build, 0)

  def no_calls(schema), do: schema

  def spawn_on_literal_module(schema), do: spawn(Module2, :build, [schema])

  def spawn_on_literal_module_with_variable_args(args), do: spawn(Module2, :build, args)

  def spawn_on_variable(module, schema), do: spawn(module, :build, [schema])

  def spawn_on_variable_with_variable_args(module, args), do: spawn(module, :build, args)
end
