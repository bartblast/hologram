# credo:disable-for-this-file Credo.Check.Readability.Specs
# Lists children by child specs. The functions named apply_child*, direct_call*, nested_run_child*,
# run_child*, start_*, through_inlined_child* and unknown_* also call start_link/1 of the worker with a
# written module, which alone would keep its site closed. So do the functions named fewer_args*, with
# start_with_opts/2, whose child specs hold one arg.
defmodule Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module4 do
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module2
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module5
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module6

  # erlc keeps the exported function and inlines its local calls.
  @compile {:inline, inlined_child: 1}

  def apply_child_with_literal do
    {
      Module5.start_link(Module2),
      [%{id: 1, start: {:erlang, :apply, [Module5, :start_link, [Module2]]}}]
    }
  end

  def apply_child_with_state_value(component) do
    {
      Module5.start_link(Module2),
      [%{id: 1, start: {:erlang, :apply, [Module5, :start_link, [component.state.module]]}}]
    }
  end

  # The functions named build_* also call build/1 of the worker with a written module.
  def build_in_child_spec(component) do
    {Module5.build(Module2), [%{id: 1, start: {Module5, :build, [component.state.module]}}]}
  end

  def build_in_tuple(component) do
    {Module5.build(Module2), {Module5, :build, [component.state.module]}}
  end

  def build_parts_to_helper(component) do
    {Module5.build(Module2), child_from_parts(Module5, :build, [component.state.module])}
  end

  def child_from_parts(module, function, args), do: %{id: 1, start: {module, function, args}}

  def child_from_start(start), do: %{id: 1, start: start}

  def child_spec_call, do: Module6.child_spec(Module2)

  def child_with_literal, do: [%{id: 1, start: {Module5, :start_link, [Module2]}}]

  def child_with_param(module), do: [%{id: 1, start: {Module5, :start_link, [module]}}]

  def child_with_param_from_literal, do: child_with_param(Module2)

  def child_with_param_from_state_value(component), do: child_with_param(component.state.module)

  def child_with_state_value(component) do
    [%{id: 1, start: {Module5, :start_link, [component.state.module]}}]
  end

  def child_with_unknown_args(args), do: [%{id: 1, start: {Module5, :start_link, args}}]

  def child_with_unknown_module(worker, module) do
    [%{id: 1, start: {worker, :start_link, [module]}}]
  end

  def direct_call, do: Module5.start_link(Module2)

  def direct_call_and_child_with_state_value(component) do
    {
      Module5.start_link(Module2),
      [%{id: 1, start: {Module5, :start_link, [component.state.module]}}]
    }
  end

  def direct_call_and_module_child(component) do
    {Module6.start_link(Module2), [{Module6, component.state.module}]}
  end

  def direct_call_and_other_function_with_unknown_args(args) do
    {Module5.start_link(Module2), child_with_unknown_args(args)}
  end

  def direct_call_and_other_function_with_unknown_module(worker, component) do
    {Module5.start_link(Module2), child_with_unknown_module(worker, component.state.module)}
  end

  def direct_call_and_other_function_with_unknown_module_and_literal(worker) do
    {Module5.start_link(Module2), child_with_unknown_module(worker, Module2)}
  end

  def direct_call_and_unknown_runner(component) do
    runner = :proc_lib

    {
      Module5.start_link(Module2),
      [%{id: 1, start: {runner, :start_link, [Module5, :start_link, [component.state.module]]}}]
    }
  end

  def direct_call_and_unknown_start(component) do
    start = {Module5, :start_link, [component.state.module]}
    {Module5.start_link(Module2), [%{id: 1, start: start}]}
  end

  def fewer_args do
    {
      Module5.start_with_opts(Module2, []),
      [%{id: 1, start: {Module5, :start_with_opts, [Module2]}}]
    }
  end

  def fewer_args_direct_call, do: Module5.start_with_opts(Module2, [])

  def fewer_args_on_unknown_module(worker) do
    {
      Module5.start_with_opts(Module2, []),
      [%{id: 1, start: {worker, :start_with_opts, [Module2]}}]
    }
  end

  def fewer_args_to_run do
    {
      Module5.start_with_opts(Module2, []),
      [%{id: 1, start: {:proc_lib, :start_link, [Module5, :start_with_opts, [Module2]]}}]
    }
  end

  def inlined_child(module), do: [%{id: 1, start: {Module5, :start_link, [module]}}]

  def module_child(component), do: [{Module6, component.state.module}]

  def nested_run_child_with_literal do
    {
      Module5.start_link(Module2),
      [
        %{
          id: 1,
          start: {:proc_lib, :start_link, [:timer, :tc, [Module5, :start_link, [Module2]]]}
        }
      ]
    }
  end

  def nested_run_child_with_state_value(component) do
    {
      Module5.start_link(Module2),
      [
        %{
          id: 1,
          start:
            {:proc_lib, :start_link,
             [:timer, :tc, [Module5, :start_link, [component.state.module]]]}
        }
      ]
    }
  end

  def only_start_in_map_put_with_literal(spec) do
    [Map.put(spec, :start, {Module5, :start_link, [Module2]})]
  end

  def only_unknown_module_with_literal(worker) do
    [%{id: 1, start: {worker, :start_link, [Module2]}}]
  end

  def run_child_with_literal do
    {
      Module5.start_link(Module2),
      [%{id: 1, start: {:proc_lib, :start_link, [Module5, :start_link, [Module2]]}}]
    }
  end

  def run_child_with_state_value(component) do
    {
      Module5.start_link(Module2),
      [
        %{
          id: 1,
          start: {:proc_lib, :start_link, [Module5, :start_link, [component.state.module]]}
        }
      ]
    }
  end

  # The functions named server_handler_* also call init/3 of the worker with a written module.
  def server_handler_with_all_args(component) do
    {
      Module5.init(Module2, [], []),
      [%{id: 1, start: {Module5, :init, [component.state.module, [], []]}}]
    }
  end

  def server_handler_with_fewer_args do
    {
      Module5.init(Module2, [], []),
      [%{id: 1, start: {Module5, :init, [Module2]}}]
    }
  end

  def server_handler_with_unknown_args(args) do
    {
      Module5.init(Module2, [], []),
      [%{id: 1, start: {Module5, :init, args}}]
    }
  end

  def server_handler_with_unknown_module(worker, args) do
    {
      Module5.init(Module2, [], []),
      [%{id: 1, start: {worker, :init, [Module2]}}, %{id: 2, start: {worker, :init, args}}]
    }
  end

  def start_in_6_tuple_with_literal(restart) do
    {Module5.start_link(Module2),
     [{1, {Module5, :start_link, [Module2]}, restart, 5_000, :worker, []}]}
  end

  def start_in_6_tuple_with_state_value(restart, component) do
    {Module5.start_link(Module2),
     [{1, {Module5, :start_link, [component.state.module]}, restart, 5_000, :worker, []}]}
  end

  def start_in_map_put_with_literal(spec) do
    {Module5.start_link(Module2), [Map.put(spec, :start, {Module5, :start_link, [Module2]})]}
  end

  def start_in_map_put_with_state_value(spec, component) do
    {Module5.start_link(Module2),
     [Map.put(spec, :start, {Module5, :start_link, [component.state.module]})]}
  end

  def start_parts_to_helper_with_literal(_arg) do
    {Module5.start_link(Module2), [child_from_parts(Module5, :start_link, [Module2])]}
  end

  def start_parts_to_helper_with_state_value(_arg, component) do
    {Module5.start_link(Module2),
     [child_from_parts(Module5, :start_link, [component.state.module])]}
  end

  def start_parts_to_unknown_helper_with_literal(helper) do
    {Module5.start_link(Module2), [helper.child(Module5, :start_link, [Module2])]}
  end

  def start_parts_to_unknown_helper_with_state_value(helper, component) do
    {Module5.start_link(Module2), [helper.child(Module5, :start_link, [component.state.module])]}
  end

  def start_to_helper_with_literal(_arg) do
    {Module5.start_link(Module2), [child_from_start({Module5, :start_link, [Module2]})]}
  end

  def start_to_helper_with_state_value(_arg, component) do
    {Module5.start_link(Module2),
     [child_from_start({Module5, :start_link, [component.state.module]})]}
  end

  def start_under_unknown_key_with_literal(key) do
    {Module5.start_link(Module2), [%{:id => 1, key => {Module5, :start_link, [Module2]}}]}
  end

  def start_under_unknown_key_with_state_value(key, component) do
    {Module5.start_link(Module2),
     [%{:id => 1, key => {Module5, :start_link, [component.state.module]}}]}
  end

  def through_inlined_child_with_literal do
    {Module5.start_link(Module2), inlined_child(Module2)}
  end

  def through_inlined_child_with_state_value(component) do
    {Module5.start_link(Module2), inlined_child(component.state.module)}
  end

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
