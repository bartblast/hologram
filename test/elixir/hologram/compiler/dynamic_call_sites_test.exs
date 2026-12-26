defmodule Hologram.Compiler.DynamicCallSitesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.DynamicCallSites

  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR
  alias Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module1
  alias Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module2
  alias Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module3
  alias Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module4
  alias Hologram.Test.Fixtures.Compiler.DynamicCallSites.Module5

  @target {Module3, :target, 2}

  # The kinds of the arguments of each call of Module3.target/2 in the given function of Module3.
  defp call_arg_kinds(function) do
    function
    |> clause(Module3)
    |> call_args(Module3, @target)
    |> Enum.map(fn args -> Enum.map(args, &elem(&1, 0)) end)
  end

  # Like call_arg_kinds/1, for the calls that the child specs make.
  defp child_start_arg_kinds(function) do
    function
    |> clause(Module3)
    |> child_start_args(@target)
    |> Enum.map(fn args -> Enum.map(args, &elem(&1, 0)) end)
  end

  defp clause(function, module \\ Module1) do
    %IR.ModuleDefinition{body: %IR.Block{expressions: expressions}} = IR.for_module(module)

    Enum.find_value(expressions, fn
      %IR.FunctionDefinition{name: ^function, clause: clause} -> clause
      _expression -> nil
    end)
  end

  # What list_indirect_child_starts/1 lists for a start function with the given name, on a module the
  # code doesn't name, for the arities that args a supervisor adds give it: from the given one to 8.
  defp added_args_starts(function, min_arity) do
    for arity <- min_arity..8, do: {{nil, function, arity}, List.duplicate(:other, arity)}
  end

  defp indirect_calls(function) do
    function
    |> clause(Module4)
    |> list_indirect_calls()
  end

  defp indirect_child_starts(function) do
    function
    |> clause(Module4)
    |> list_indirect_child_starts()
  end

  defp named_targets(function) do
    function
    |> clause(Module5)
    |> list_named_targets()
  end

  # Like call_arg_kinds/1, for the calls that only might run Module3.target/2.
  defp possible_call_arg_kinds(function) do
    function
    |> clause(Module3)
    |> possible_call_args(Module3, @target)
    |> Enum.map(fn args -> Enum.map(args, &elem(&1, 0)) end)
  end

  # Like call_arg_kinds/1, for the calls that the child specs make and that only might run
  # Module3.target/2.
  defp possible_child_start_arg_kinds(function) do
    function
    |> clause(Module3)
    |> possible_child_start_args(@target)
    |> Enum.map(fn args -> Enum.map(args, &elem(&1, 0)) end)
  end

  describe "call_args/3" do
    test "apply/3 with the module, the function and the argument list written out" do
      assert call_arg_kinds(:apply_call) == [[{:param, 0}, :other]]
    end

    test "call in an anonymous function" do
      assert call_arg_kinds(:call_in_anonymous_function) == [[{:param, 0}, :other]]
    end

    test "call of another function" do
      assert call_arg_kinds(:call_of_other_function) == []
    end

    test "call on a rebound param" do
      assert call_arg_kinds(:call_on_rebound_param) == [[:other, :other]]
    end

    test "call with a state value" do
      assert call_arg_kinds(:call_with_state_value) == [[:other, :other]]
    end

    test "calls repeated, in the order written" do
      assert call_arg_kinds(:calls_repeated) == [[{:param, 0}, :other], [:literal, :other]]
    end

    test "functions that put an argument in front of the argument list" do
      assert call_arg_kinds(:front_arg_calls) == [[:other, {:param, 0}], [:other, {:param, 0}]]
    end

    test "hibernate/3 with the module, the function and the argument list written out" do
      assert call_arg_kinds(:hibernate_call) == [[{:param, 0}, :other]]
    end

    test "local call" do
      assert call_arg_kinds(:local_call) == [[{:param, 0}, :other]]
    end

    test "make_fun/3 with the module, the function and the arity written out" do
      assert call_arg_kinds(:make_fun_calls) == [[:other, :other]]
    end

    test "remote call, with each argument's IR" do
      assert [[{:literal, literal_ir}, {{:param, 0}, param_ir}]] =
               :remote_call
               |> clause(Module3)
               |> call_args(Module3, @target)

      assert literal_ir == %IR.AtomType{value: Module2}
      assert %IR.Variable{name: :fields} = param_ir
    end

    test "spawn/3 with the module, the function and the argument list written out, next to a direct call" do
      assert call_arg_kinds(:spawn_call_after_local_call) == [
               [:literal, :other],
               [{:param, 0}, :other]
             ]
    end

    test "each spawn function with the module, the function and the argument list written out" do
      assert call_arg_kinds(:spawn_functions) == List.duplicate([{:param, 0}, :other], 12)
    end

    test "functions of Agent, Task and proc_lib with the args written out" do
      assert call_arg_kinds(:spawn_functions_of_agent_and_task) ==
               List.duplicate([{:param, 0}, :other], 4)
    end

    test "spawn functions that put an argument before the ones written out" do
      assert call_arg_kinds(:spawn_functions_adding_arg) ==
               List.duplicate([:other, {:param, 0}], 3)
    end

    test "each timer function with the module, the function and the argument list written out" do
      assert call_arg_kinds(:timer_functions) == List.duplicate([{:param, 0}, :other], 3)
    end

    test "functions that take the module, the function and the argument list in a tuple" do
      assert call_arg_kinds(:tuple_calls) == [
               [:other, {:param, 0}],
               [:other, {:param, 0}],
               [{:param, 0}, :other],
               [:literal, :other]
             ]
    end

    test "call of :erlang.apply/3 or :erlang.make_fun/3 itself" do
      for {function, callee} <- [
            {:unknown_function_in_apply, {:erlang, :apply, 3}},
            {:unknown_function_in_make_fun, {:erlang, :make_fun, 3}}
          ] do
        assert [[{:literal, module_ir}, {{:param, 0}, _function_ir}, {:other, _last_ir}]] =
                 function
                 |> clause(Module3)
                 |> call_args(Module3, callee)

        assert module_ir == %IR.AtomType{value: Module3}
      end
    end

    test "calls that don't name the function, next to a direct call" do
      assert call_arg_kinds(:unknown_function_after_local_call) == [[:literal, :other]]
      assert call_arg_kinds(:unknown_function_on_unknown_module) == []
      assert call_arg_kinds(:unknown_targets) == []
    end

    test "the function written out, with the module, the argument list or the arity not" do
      assert call_arg_kinds(:written_function_with_unknown_rest) == []
    end

    test "spawn function called with apply/3, with everything written out" do
      assert call_arg_kinds(:runner_applied) == [
               [{:param, 0}, :other],
               [:other, {:param, 0}],
               [{:param, 0}, :other]
             ]

      assert call_arg_kinds(:runner_applied_after_local_call) == [
               [:literal, :other],
               [{:param, 0}, :other]
             ]
    end

    test "spawn function called with apply/3, with another function or arity" do
      assert call_arg_kinds(:runner_applied_on_other_functions) == []
    end

    test "spawn function run by another one" do
      assert call_arg_kinds(:runners_run_by_runners) ==
               List.duplicate([{:param, 0}, :other], 4)
    end

    test "spawn function not written out" do
      assert call_arg_kinds(:runner_applied_with_unknown_args) == []
      assert call_arg_kinds(:runner_applied_with_unknown_target) == []
      assert call_arg_kinds(:runner_function_in_variable) == []
      assert call_arg_kinds(:runner_module_in_variable) == []
      assert call_arg_kinds(:runner_module_in_variable_applied) == []
      assert call_arg_kinds(:runners_run_by_unnamed_runners) == []
    end

    test "call of a spawn function itself" do
      assert [[{:other, _time_ir}, {:literal, module_ir}, {:literal, _function_ir}, _args]] =
               :timer_functions
               |> clause(Module3)
               |> call_args(Module3, {:timer, :apply_after, 4})

      assert module_ir == %IR.AtomType{value: Module3}
    end

    test "a local call is not a call of another module's function of the same name" do
      assert :local_call
             |> clause(Module3)
             |> call_args(Module3, {Module1, :target, 2}) == []
    end
  end

  describe "child_start_args/2" do
    test "start function written out, in each place a start tuple can be in" do
      assert child_start_arg_kinds(:child_starts_written_out) ==
               List.duplicate([{:param, 0}, :other], 4)
    end

    test "each argument's IR" do
      assert [[{{:param, 0}, %IR.Variable{name: :module}}, {:other, %IR.ListType{data: []}}]] =
               :child_start_after_local_call
               |> clause(Module3)
               |> child_start_args(@target)
    end

    test "next to a direct call" do
      assert child_start_arg_kinds(:child_start_after_local_call) == [[{:param, 0}, :other]]
      assert call_arg_kinds(:child_start_after_local_call) == [[:literal, :other]]
    end

    test "start functions that run the function their args name" do
      assert child_start_arg_kinds(:child_starts_naming_function) == [
               [{:param, 0}, :other],
               [:other, {:param, 0}]
             ]
    end

    test "args list not written out" do
      assert child_start_arg_kinds(:child_start_with_unknown_args) == [[:other, :other]]
    end

    test "start function with fewer args, which a supervisor can add" do
      assert child_start_arg_kinds(:child_starts_with_fewer_args) == [
               [:other, :other],
               [:other, :other]
             ]
    end

    test "start function with fewer args, only up to the highest arity of a start function" do
      clause = clause(:child_starts_with_fewer_args, Module3)

      for {arity, count} <- [{8, 2}, {9, 0}] do
        args = child_start_args(clause, {Module3, :target, arity})
        assert {arity, length(args)} == {arity, count}
      end
    end

    test "args list whose tail isn't written out" do
      assert child_start_arg_kinds(:child_start_with_unknown_tail) == [[:other, :other]]
    end

    test "start function with more args" do
      assert child_start_arg_kinds(:child_start_with_more_args) == []
    end

    test "function that a start function runs, with fewer args" do
      assert child_start_arg_kinds(:child_start_running_function_with_fewer_args) == []
    end

    test "function that runs only on the server, only with as many written args as it takes" do
      for {function, count} <- [
            {:server_handler_starts_with_fewer_args, 0},
            {:server_handler_start_with_all_args, 1}
          ] do
        args =
          function
          |> clause(Module3)
          |> child_start_args({Module3, :init, 3})

        assert {function, length(args)} == {function, count}
      end
    end

    test "other arity of a function that runs only on the server" do
      clause = clause(:server_handler_starts_with_fewer_args, Module3)

      for {arity, count} <- [{1, 2}, {2, 2}, {4, 3}, {8, 3}, {9, 0}] do
        args = child_start_args(clause, {Module3, :init, arity})
        assert {arity, length(args)} == {arity, count}
      end
    end

    test "start function of another module or name" do
      assert child_start_arg_kinds(:child_starts_of_other_functions) == []
    end

    test "function named outside a child spec, with a name that doesn't start with start" do
      assert child_start_arg_kinds(:data_naming_function) == []
    end

    test "child spec in a pattern" do
      assert child_start_arg_kinds(:child_start_in_pattern) == []
    end

    test "module, function or the whole start not written out" do
      assert child_start_arg_kinds(:unknown_child_start_parts) == []
      assert child_start_arg_kinds(:unknown_child_starts) == []
    end

    test "calls that aren't in a child spec" do
      assert child_start_arg_kinds(:local_call) == []
      assert child_start_arg_kinds(:spawn_call_after_local_call) == []
    end
  end

  describe "possible_call_args/3" do
    test "apply/3 with the function in a variable" do
      assert possible_call_arg_kinds(:unknown_function_in_apply) == [[{:param, 1}, :other]]
    end

    test "spawn/3 with the function in a variable" do
      assert possible_call_arg_kinds(:unknown_function_in_spawn) == [[{:param, 1}, :other]]
    end

    test "make_fun/3 with the function in a variable" do
      assert possible_call_arg_kinds(:unknown_function_in_make_fun) == [[:other, :other]]
    end

    test "function that takes a tuple, with the function in a variable" do
      assert possible_call_arg_kinds(:unknown_function_in_tuple) == [[{:param, 1}, :other]]
    end

    test "functions with two forms, with a node first and the function in a variable" do
      assert possible_call_arg_kinds(:unknown_function_after_node) ==
               List.duplicate([{:param, 1}, :other], 2)
    end

    test "the function in a variable, next to a direct call" do
      assert possible_call_arg_kinds(:unknown_function_after_local_call) == [
               [{:param, 1}, :other]
             ]
    end

    test "the function and the module in variables" do
      assert possible_call_arg_kinds(:unknown_function_on_unknown_module) == [
               [{:param, 2}, :other],
               [{:param, 2}, :other],
               [:other, :other]
             ]
    end

    test "the function in a variable, on another module" do
      assert possible_call_arg_kinds(:unknown_function_on_other_module) == []
    end

    test "the function in a variable, with another arity" do
      assert possible_call_arg_kinds(:unknown_function_with_other_arity) == []
    end

    test "the function in a variable, with the argument list or the arity not written out" do
      assert possible_call_arg_kinds(:unknown_function_with_unknown_args) ==
               List.duplicate([:other, :other], 4)
    end

    test "the function in a variable, with an argument put in front of the argument list" do
      assert possible_call_arg_kinds(:unknown_function_with_front_arg) == [[:other, {:param, 1}]]
    end

    test "the function written out, with the module, the argument list or the arity not" do
      assert possible_call_arg_kinds(:written_function_with_unknown_rest) == []
    end

    test "calls that name the function" do
      assert possible_call_arg_kinds(:local_call) == []
      assert possible_call_arg_kinds(:spawn_functions) == []
      assert possible_call_arg_kinds(:make_fun_calls) == []
    end

    test "functions that take the target in a tuple or a list, with it in a variable" do
      assert possible_call_arg_kinds(:unknown_targets) == List.duplicate([:other, :other], 4)
    end

    test "list of targets with one in a variable" do
      assert call_arg_kinds(:unknown_target_in_list) == [[{:param, 0}, :other]]
      assert possible_call_arg_kinds(:unknown_target_in_list) == [[:other, :other]]
    end

    test "functions that take a target, with a function or another target written out" do
      assert possible_call_arg_kinds(:unknown_target_not_counted) == []
    end

    test "spawn function on a module in a variable" do
      assert possible_call_arg_kinds(:runner_module_in_variable) == [[:other, :other]]

      assert possible_call_arg_kinds(:runner_module_in_variable_applied) ==
               List.duplicate([:other, :other], 2)
    end

    test "spawn function with its name in a variable" do
      assert possible_call_arg_kinds(:runner_function_in_variable) == [[:other, :other]]
    end

    test "spawn function called with apply/3, with the argument list not written out" do
      assert possible_call_arg_kinds(:runner_applied_with_unknown_args) ==
               List.duplicate([:other, :other], 3)
    end

    test "spawn function called with apply/3, with the module or the function it runs in a variable" do
      assert possible_call_arg_kinds(:runner_applied_with_unknown_target) == [
               [{:param, 2}, :other],
               [{:param, 2}, :other]
             ]
    end

    test "spawn function called with apply/3, with everything written out" do
      assert possible_call_arg_kinds(:runner_applied) == []
      assert possible_call_arg_kinds(:runner_applied_on_other_functions) == []
    end

    test "spawn function run by another one" do
      assert possible_call_arg_kinds(:runners_run_by_runners) == []

      assert possible_call_arg_kinds(:runners_run_by_unnamed_runners) == [
               [:other, :other],
               [{:param, 1}, :other],
               [:other, :other]
             ]
    end

    test "module in a variable, with a function or an arity that no spawn function has" do
      assert possible_call_arg_kinds(:unknown_module_without_runner) == []
    end
  end

  describe "possible_child_start_args/2" do
    test "module or function not written out" do
      assert possible_child_start_arg_kinds(:unknown_child_start_parts) == [
               [{:param, 2}, :other],
               [{:param, 2}, :other],
               [:other, :other],
               [:other, :other],
               [{:param, 2}, :other],
               [{:param, 2}, :other]
             ]
    end

    test "module or function not written out, with fewer args, which a supervisor can add" do
      assert possible_child_start_arg_kinds(:unknown_child_start_parts_with_fewer_args) == [
               [:other, :other],
               [:other, :other]
             ]
    end

    test "function name or whole start not written out, for a function that runs only on the server" do
      args =
        :server_handler_starts_not_written_out
        |> clause(Module3)
        |> possible_child_start_args({Module3, :init, 3})

      assert length(args) == 2
    end

    test "module or function not written out, with a written part that isn't the callee's" do
      assert possible_child_start_arg_kinds(:unknown_child_start_parts_of_other_functions) == []
    end

    test "whole start, or the args of one that runs the function they name, not written out" do
      assert possible_child_start_arg_kinds(:unknown_child_starts) ==
               List.duplicate([:other, :other], 3)
    end

    test "start functions that name the function" do
      assert possible_child_start_arg_kinds(:child_starts_written_out) == []
      assert possible_child_start_arg_kinds(:child_starts_naming_function) == []
      assert possible_child_start_arg_kinds(:child_start_with_unknown_args) == []
    end

    test "child spec in a pattern" do
      assert possible_child_start_arg_kinds(:child_start_in_pattern) == []
    end
  end

  test "reflection_functions/0" do
    assert reflection_functions() == [
             {:__changeset__, 0},
             {:__schema__, 1},
             {:__schema__, 2}
           ]
  end

  describe "list/1" do
    test "apply/3 with a function name and an argument list written out" do
      assert list(clause(:apply_with_function_name)) == [{:__schema__, 1, {:param, 0}}]
    end

    test "apply/3 with a function name and a variable argument list" do
      assert list(clause(:apply_with_function_name_and_variable_args)) == [
               {:__schema__, 1, {:param, 0}},
               {:__schema__, 2, {:param, 0}}
             ]
    end

    test "apply/3 with a variable function name" do
      assert list(clause(:apply_with_variable_function_name)) == []
    end

    test "call in an anonymous function" do
      assert list(clause(:call_in_anonymous_function)) == [{:__changeset__, 0, {:param, 0}}]
    end

    test "call of another function on a variable" do
      assert list(clause(:call_of_other_function)) == []
    end

    test "call on a literal module" do
      assert list(clause(:call_on_literal_module)) == []
    end

    test "call on a param" do
      assert list(clause(:call_on_param)) == [{:__changeset__, 0, {:param, 1}}]
    end

    test "call on a rebound param" do
      assert list(clause(:call_on_rebound_param)) == [{:__changeset__, 0, :open}]
    end

    test "call on a state value" do
      assert list(clause(:call_on_state_value)) == [{:__changeset__, 0, :open}]
    end

    test "call on a variable in IR built from a code string" do
      clause =
        "fn module -> module.__changeset__() end"
        |> IR.for_code(%Context{module: Module1})
        |> Map.fetch!(:clauses)
        |> hd()

      assert list(clause) == [{:__changeset__, 0, :open}]
    end

    test "calls repeated" do
      assert list(clause(:calls_repeated)) == [{:__changeset__, 0, {:param, 0}}]
    end

    test "dot on a param" do
      assert list(clause(:changeset_dot_on_param)) == [{:__changeset__, 0, {:param, 0}}]
    end

    test "dot with the name of a reflection function that has no zero arity" do
      assert list(clause(:dot_with_schema_name)) == []
    end

    test "functions that put an argument in front of the argument list, with a function name" do
      assert list(clause(:front_arg_functions_with_function_name)) == [
               {:__schema__, 1, {:param, 0}},
               {:__schema__, 2, {:param, 0}}
             ]
    end

    test "functions that put an argument in front of the argument list, with another arity" do
      assert list(clause(:front_arg_functions_with_other_arity)) == []
    end

    test "hibernate/3 with a function name and an argument list written out" do
      assert list(clause(:hibernate_with_function_name)) == [{:__schema__, 1, {:param, 0}}]
    end

    test "make_fun/3 with a variable function name" do
      assert list(clause(:make_fun_with_variable_function_name)) == []
    end

    test "no calls" do
      assert list(clause(:no_calls)) == []
    end

    test "function that an apply/3 runs, which runs another one" do
      assert list(clause(:runner_applied)) == [{:__changeset__, 0, {:param, 0}}]
    end

    test "functions run by another one" do
      assert list(clause(:runners_run_by_runners)) == [
               {:__changeset__, 0, {:param, 0}},
               {:__schema__, 1, {:param, 0}},
               {:__schema__, 2, {:param, 0}}
             ]
    end

    test "function run by another one, on a literal module" do
      assert list(clause(:runner_run_by_runner_on_literal_module)) == []
    end

    test "apply/3 run by a function, with a variable argument list" do
      assert list(clause(:runner_applied_by_runner)) == [
               {:__schema__, 1, {:param, 0}},
               {:__schema__, 2, {:param, 0}}
             ]
    end

    test "__schema__/2 call" do
      assert list(clause(:schema_call_with_2_args)) == [{:__schema__, 2, {:param, 0}}]
    end

    test "spawn/3 with a function name and an argument list written out" do
      assert list(clause(:spawn_with_function_name)) == [{:__schema__, 1, {:param, 0}}]
    end

    test "spawn functions with a node or options, with a function name written out" do
      assert list(clause(:spawn_functions_with_function_name)) == [
               {:__changeset__, 0, {:param, 0}},
               {:__schema__, 1, {:param, 0}},
               {:__schema__, 2, {:param, 0}}
             ]
    end

    test "spawn function that puts an argument before the ones written out" do
      assert list(clause(:spawn_function_adding_arg_with_function_name)) == [
               {:__schema__, 2, {:param, 0}}
             ]
    end

    test "spawn/3 with a function name and a variable argument list" do
      assert list(clause(:spawn_with_function_name_and_variable_args)) == [
               {:__schema__, 1, {:param, 0}},
               {:__schema__, 2, {:param, 0}}
             ]
    end

    test "timer functions with a function name and an argument list written out" do
      assert list(clause(:timer_functions_with_function_name)) == [
               {:__changeset__, 0, {:param, 0}},
               {:__schema__, 1, {:param, 0}},
               {:__schema__, 2, {:param, 0}}
             ]
    end

    test "functions that take a tuple, with a function name written out" do
      assert list(clause(:tuple_functions_with_function_name)) == [
               {:__changeset__, 0, {:param, 0}},
               {:__schema__, 1, {:param, 0}},
               {:__schema__, 2, {:param, 0}}
             ]
    end

    # A struct's struct functions load with the struct type's chunks, so a call of one is not
    # tracked.
    test "__struct__ dot" do
      assert list(clause(:dot_on_param)) == []
    end

    test "__struct__/1 call" do
      assert list(clause(:struct_call_with_fields)) == []
    end
  end

  describe "list_indirect_calls/1" do
    test "apply/3 on a literal module with an argument list written out" do
      assert indirect_calls(:apply_on_literal_module) == []
    end

    test "apply/3 on a literal module with a variable argument list" do
      assert indirect_calls(:apply_on_literal_module_with_variable_args) == [
               {{Module2, :build, nil}, nil}
             ]
    end

    test "apply/3 on a variable with an argument list written out" do
      assert indirect_calls(:apply_on_variable) == [{{nil, :build, 1}, [{:param, 1}]}]
    end

    test "apply/3 on a variable with an empty argument list" do
      assert indirect_calls(:apply_on_variable_with_no_args) == []
    end

    test "apply/3 on a variable with a variable argument list" do
      assert indirect_calls(:apply_on_variable_with_variable_args) == [{{nil, :build, nil}, nil}]
    end

    test "apply/3 with a variable function name" do
      assert indirect_calls(:apply_with_variable_function_name) == []
    end

    test "call in an anonymous function" do
      assert indirect_calls(:call_in_anonymous_function) == [{{nil, :build, 1}, [{:param, 1}]}]
    end

    test "call in a nested expression" do
      assert indirect_calls(:call_in_nested_expression) == [{{nil, :build, 1}, [{:param, 1}]}]
    end

    test "call on a literal module" do
      assert indirect_calls(:call_on_literal_module) == []
    end

    test "call on a param" do
      assert indirect_calls(:call_on_param) == [{{nil, :build, 1}, [{:param, 1}]}]
    end

    test "call on a state value" do
      assert indirect_calls(:call_on_state_value) == [{{nil, :build, 1}, [{:param, 1}]}]
    end

    test "call with a literal" do
      assert indirect_calls(:call_with_literal) == []
    end

    test "call with a literal and a param" do
      assert indirect_calls(:call_with_literal_and_param) == [
               {{nil, :build, 2}, [:literal, {:param, 1}]}
             ]
    end

    test "call with no arguments" do
      assert indirect_calls(:call_with_no_args) == []
    end

    test "child spec that doesn't write out its start function" do
      assert indirect_calls(:child_start_on_variable) == []
    end

    test "call with a rebound param" do
      assert indirect_calls(:call_with_rebound_param) == [{{nil, :build, 1}, [:other]}]
    end

    test "call with a state value" do
      assert indirect_calls(:call_with_state_value) == [{{nil, :build, 1}, [:other]}]
    end

    test "calls nested, sorted" do
      assert indirect_calls(:calls_nested) == [
               {{nil, :inner, 1}, [{:param, 1}]},
               {{nil, :outer, 1}, [:other]}
             ]
    end

    test "calls repeated" do
      assert indirect_calls(:calls_repeated) == [{{nil, :build, 1}, [{:param, 1}]}]
    end

    test "capture on a variable" do
      assert indirect_calls(:capture_on_variable) == [{{nil, :build, 1}, [:other]}]
    end

    test "functions that put an argument in front of the argument list, on a variable" do
      assert indirect_calls(:front_arg_functions_on_variable) == [
               {{nil, :async_stream, 2}, [:other, :literal]},
               {{nil, :get, 2}, [:other, {:param, 1}]},
               {{nil, :update, 1}, [:other]}
             ]
    end

    test "function that puts an argument in front of the argument list, on a literal module" do
      assert indirect_calls(:front_arg_on_literal_module) == []

      assert indirect_calls(:front_arg_on_literal_module_with_variable_args) == [
               {{Module2, :build, nil}, nil}
             ]
    end

    test "hibernate/3 on a literal module with an argument list written out" do
      assert indirect_calls(:hibernate_on_literal_module) == []
    end

    test "hibernate/3 on a literal module with a variable argument list" do
      assert indirect_calls(:hibernate_on_literal_module_with_variable_args) == [
               {{Module2, :build, nil}, nil}
             ]
    end

    test "hibernate/3 on a variable with an argument list written out" do
      assert indirect_calls(:hibernate_on_variable) == [{{nil, :build, 1}, [{:param, 1}]}]
    end

    test "hibernate/3 on a variable with a variable argument list" do
      assert indirect_calls(:hibernate_on_variable_with_variable_args) == [
               {{nil, :build, nil}, nil}
             ]
    end

    test "hibernate/3 with a literal" do
      assert indirect_calls(:hibernate_with_literal) == []
    end

    test "hibernate/3 with a variable function name" do
      assert indirect_calls(:hibernate_with_variable_function_name) == []
    end

    test "local call" do
      assert indirect_calls(:local_call) == []
    end

    test "make_fun/3 on a literal module" do
      assert indirect_calls(:make_fun_on_literal_module) == []
    end

    test "make_fun/3 on a literal module with a variable arity" do
      assert indirect_calls(:make_fun_on_literal_module_with_variable_arity) == [
               {{Module2, :build, nil}, nil}
             ]
    end

    test "make_fun/3 on a variable" do
      assert indirect_calls(:make_fun_on_variable) == [{{nil, :build, 1}, nil}]
    end

    test "make_fun/3 with a variable arity" do
      assert indirect_calls(:make_fun_with_variable_arity) == [{{nil, :build, nil}, nil}]
    end

    test "make_fun/3 with a variable function name" do
      assert indirect_calls(:make_fun_with_variable_function_name) == []
    end

    test "make_fun/3 with a zero arity" do
      assert indirect_calls(:make_fun_with_zero_arity) == []
    end

    test "no calls" do
      assert indirect_calls(:no_calls) == []
    end

    test "function that an apply/3 runs, which runs another one" do
      assert indirect_calls(:runner_applied) == [{{nil, :build, 1}, [{:param, 1}]}]
    end

    test "functions run by another one" do
      assert indirect_calls(:runners_run_by_runners) == [
               {{Module2, :with_variable_args, nil}, nil},
               {{nil, :applied, 1}, [{:param, 1}]},
               {{nil, :nested_twice, 1}, [{:param, 1}]},
               {{nil, :on_variable, 1}, [{:param, 1}]},
               {{nil, :with_front_arg, 2}, [:other, {:param, 1}]}
             ]
    end

    test "functions run by another one, written out, with a literal or that don't name a function" do
      assert indirect_calls(:runners_run_by_runners_not_listed) == []
    end

    test "spawn functions that put an argument before the ones written out" do
      assert indirect_calls(:spawn_functions_adding_arg) == [
               {{nil, :agent_update, 2}, [:other, {:param, 1}]},
               {{nil, :agent_update_args, nil}, nil},
               {{nil, :task_async_stream, 2}, [:other, {:param, 1}]}
             ]
    end

    test "spawn functions on a literal module with an argument list written out" do
      assert indirect_calls(:spawn_functions_on_literal_module) == []
    end

    test "spawn functions on a literal module with a variable argument list" do
      assert indirect_calls(:spawn_functions_on_literal_module_with_variable_args) == [
               {{Module2, :spawn_link_3, nil}, nil},
               {{Module2, :spawn_link_4, nil}, nil},
               {{Module2, :spawn_monitor_3, nil}, nil},
               {{Module2, :spawn_opt_4, nil}, nil},
               {{Module2, :spawn_request_4, nil}, nil},
               {{Module2, :spawn_request_4_node, nil}, nil}
             ]
    end

    test "spawn functions on a variable with an argument list written out" do
      assert indirect_calls(:spawn_functions_on_variable) == [
               {{nil, :spawn_link_3, 1}, [{:param, 1}]},
               {{nil, :spawn_link_4, 1}, [{:param, 1}]},
               {{nil, :spawn_monitor_3, 1}, [{:param, 1}]},
               {{nil, :spawn_opt_4, 1}, [{:param, 1}]},
               {{nil, :spawn_request_4, 1}, [{:param, 1}]},
               {{nil, :spawn_request_4_node, 1}, [{:param, 1}]}
             ]
    end

    test "spawn/3 on a literal module with an argument list written out" do
      assert indirect_calls(:spawn_on_literal_module) == []
    end

    test "spawn/3 on a literal module with a variable argument list" do
      assert indirect_calls(:spawn_on_literal_module_with_variable_args) == [
               {{Module2, :build, nil}, nil}
             ]
    end

    test "spawn/3 on a variable with an argument list written out" do
      assert indirect_calls(:spawn_on_variable) == [{{nil, :build, 1}, [{:param, 1}]}]
    end

    test "spawn/3 on a variable with a variable argument list" do
      assert indirect_calls(:spawn_on_variable_with_variable_args) == [{{nil, :build, nil}, nil}]
    end

    test "spawn_opt/4 on a variable with a call in its options" do
      assert indirect_calls(:spawn_opt_with_call_in_options) == [
               {{nil, :build, 1}, [{:param, 1}]},
               {{nil, :options, 1}, [{:param, 1}]}
             ]
    end

    test "timer functions on a variable with an argument list written out" do
      assert indirect_calls(:timer_functions_on_variable) == [
               {{nil, :apply_after, 1}, [{:param, 1}]},
               {{nil, :apply_interval, 1}, [{:param, 1}]},
               {{nil, :apply_repeatedly, 1}, [{:param, 1}]}
             ]
    end

    test "functions that take a tuple, on a literal module" do
      assert indirect_calls(:tuple_functions_on_literal_module) == []

      assert indirect_calls(:tuple_functions_on_literal_module_with_variable_args) == [
               {{Module2, :dispatch, nil}, nil},
               {{Module2, :parallel_eval, nil}, nil},
               {{Module2, :pmap, nil}, nil}
             ]
    end

    test "functions that take a tuple, on a variable" do
      assert indirect_calls(:tuple_functions_on_variable) == [
               {{nil, :dispatch, 2}, [:other, {:param, 1}]},
               {{nil, :parallel_eval_1, 1}, [{:param, 1}]},
               {{nil, :parallel_eval_2, 2}, [:literal, {:param, 1}]},
               {{nil, :pmap, 2}, [:other, {:param, 1}]}
             ]
    end

    test "functions that take a tuple, with a variable in its place" do
      assert indirect_calls(:tuple_functions_with_variable_tuple) == []
    end
  end

  describe "list_indirect_child_starts/1" do
    test "child spec in an anonymous function" do
      assert indirect_child_starts(:child_start_in_anonymous_function) == [
               {{nil, :build, 1}, [{:param, 1}]} | added_args_starts(:build, 2)
             ]
    end

    test "start function written out" do
      assert indirect_child_starts(:child_start_on_literal_module) == []
    end

    test "start function on a literal module with a variable argument list" do
      assert indirect_child_starts(:child_start_on_literal_module_with_variable_args) == [
               {{Module2, :build, nil}, nil}
             ]
    end

    test "start function outside a child spec with a variable argument list, only with a name that starts with start" do
      start = {{Module2, :start_link, nil}, nil}

      assert indirect_child_starts(:start_outside_child_spec) == [start]
      assert indirect_child_starts(:start_parts_outside_child_spec) == [start]
      assert indirect_child_starts(:data_naming_function) == []
      assert indirect_child_starts(:data_parts_naming_function) == []
    end

    test "start function on a variable with a param" do
      assert indirect_child_starts(:child_start_on_variable) == [
               {{nil, :build, 1}, [{:param, 1}]} | added_args_starts(:build, 2)
             ]
    end

    test "start function on a variable with a variable argument list" do
      assert indirect_child_starts(:child_start_on_variable_with_variable_args) == [
               {{nil, :build, nil}, nil}
             ]
    end

    test "start function on a variable with as many args as a start function can have" do
      assert [{{nil, :build, 8}, [{:param, 1} | _other_args]}] =
               indirect_child_starts(:child_start_on_variable_with_most_args)
    end

    test "start function on a variable with a literal, only with the args a supervisor adds" do
      assert indirect_child_starts(:child_start_with_literal) == added_args_starts(:build, 2)
    end

    test "start function on a variable with no arguments, only with the args a supervisor adds" do
      assert indirect_child_starts(:child_start_with_no_args) == added_args_starts(:build, 1)
    end

    test "start function on a variable with a state value" do
      assert indirect_child_starts(:child_start_with_state_value) == added_args_starts(:build, 1)
    end

    test "start function with a variable function name" do
      assert indirect_child_starts(:child_start_with_variable_function_name) == []
    end

    test "start functions that run the function their args name" do
      assert indirect_child_starts(:child_starts_naming_function) == [
               {{Module2, :init_args, nil}, nil},
               {{nil, :init, 1}, [{:param, 1}]},
               {{nil, :update, 2}, [:other, {:param, 1}]}
             ]
    end

    test "function that runs only on the server, not with the arity it has there" do
      server_only_start = {{nil, :init, 3}, [:other, :other, :other]}
      starts = added_args_starts(:init, 1)
      [_arity_1_start | higher_starts] = expected = List.delete(starts, server_only_start)

      assert indirect_child_starts(:server_handler_start_on_variable) == higher_starts

      assert indirect_child_starts(:server_handler_start_on_variable_with_variable_args) ==
               expected
    end

    test "function that runs only on the server, on a literal module with a variable argument list" do
      assert indirect_child_starts(:server_handler_start_on_literal_module_with_variable_args) ==
               []
    end

    test "function that runs only on the server, with as many written args as it takes" do
      assert [{{nil, :init, 3}, [{:param, 1}, :literal, :literal]} | _other_starts] =
               indirect_child_starts(:server_handler_start_on_variable_with_all_args)
    end

    test "function with the name of one that reads the database on the server" do
      assert indirect_child_starts(:sql_start_on_variable_with_variable_args) == [
               {{nil, :sql, nil}, nil}
             ]
    end

    test "start functions repeated, sorted" do
      assert indirect_child_starts(:child_starts_repeated) ==
               [{{nil, :build, 1}, [{:param, 1}]} | added_args_starts(:build, 2)] ++
                 [{{nil, :run, 1}, [{:param, 1}]} | added_args_starts(:run, 2)]
    end

    test "calls that aren't in a child spec" do
      assert indirect_child_starts(:apply_on_variable) == []
      assert indirect_child_starts(:spawn_on_variable) == []
    end
  end

  describe "list_named_targets/1" do
    test "apply/3 with everything written out" do
      assert named_targets(:apply_call) == []
    end

    test "call in an anonymous function" do
      assert named_targets(:call_in_anonymous_function) == [{Module2, :build, 1}]
    end

    test "call in an argument of another call" do
      assert named_targets(:calls_nested) == [{Module2, :inner, 0}, {Module2, :outer, 1}]
    end

    test "calls repeated" do
      assert named_targets(:calls_repeated) == [{Module2, :build, 1}]
    end

    test "each hibernate/3 function and :proc_lib.spawn/3" do
      assert named_targets(:erlang_hibernate) == [{Module2, :build, 2}]
      assert named_targets(:proc_lib_hibernate) == [{Module2, :build, 2}]
      assert named_targets(:proc_lib_spawn) == [{Module2, :build, 2}]
    end

    test "call in an argument that isn't part of the named call" do
      assert named_targets(:runner_in_other_arg) == [{Module2, :inner, 1}, {Module2, :outer, 1}]
    end

    test "functions that put an argument in front of the argument list" do
      assert named_targets(:front_arg_functions) == [
               {Module2, :agent_get, 2},
               {Module2, :registry_dispatch, 2},
               {Module2, :rpc_pmap, 2},
               {Module2, :task_async_stream, 2}
             ]
    end

    test "function that names several calls, one of them not written out" do
      assert named_targets(:parallel_eval) == [{Module2, :eval_1, 1}, {Module2, :eval_2, 0}]
    end

    test "function that runs another one" do
      assert named_targets(:nested_runners) == [
               {Module2, :dispatched, 2},
               {Module2, :run_by_apply, 1},
               {Module2, :run_by_two, 1},
               {Module2, :timed, 1},
               {Registry, :dispatch, 3},
               {:erlang, :apply, 3},
               {:proc_lib, :spawn, 3},
               {:timer, :tc, 3}
             ]
    end

    test "function that an apply/3 runs, which runs another one" do
      assert named_targets(:runner_applied) == [{Module2, :build, 1}]
    end

    # Elixir inlines Process.hibernate/3 to :erlang.hibernate/3 in the debug info.
    test "Process.hibernate/3" do
      call = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Process},
        function: :hibernate,
        args: [
          %IR.AtomType{value: Module2},
          %IR.AtomType{value: :build},
          %IR.ListType{data: [%IR.AtomType{value: :a}]}
        ]
      }

      clause = %IR.FunctionClause{
        params: [],
        guards: [],
        body: %IR.Block{expressions: [call]}
      }

      assert list_named_targets(clause) == [{Module2, :build, 1}]
    end

    test "each spawn function" do
      assert named_targets(:spawn_functions) == [
               {Module2, :spawn_3, 1},
               {Module2, :spawn_4, 1},
               {Module2, :spawn_link_3, 1},
               {Module2, :spawn_link_4, 1},
               {Module2, :spawn_monitor_3, 1},
               {Module2, :spawn_monitor_4, 1},
               {Module2, :spawn_opt_4, 1},
               {Module2, :spawn_opt_5, 1},
               {Module2, :spawn_request_3, 1},
               {Module2, :spawn_request_4, 1},
               {Module2, :spawn_request_4_node, 1},
               {Module2, :spawn_request_5, 1}
             ]
    end

    test "each timer function" do
      assert named_targets(:timer_functions) == [
               {Module2, :apply_after, 1},
               {Module2, :apply_interval, 1},
               {Module2, :apply_repeatedly, 1}
             ]
    end

    test "argument list not written out" do
      assert named_targets(:variable_args) == []
    end

    test "function name not written out" do
      assert named_targets(:variable_function_name) == []
    end

    test "module not written out" do
      assert named_targets(:variable_module) == []
    end
  end
end
