defmodule Hologram.Compiler.MFARunnersTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Compiler.MFARunners

  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR

  defp ir_list(data), do: %IR.ListType{data: data}

  defp shape(arg) when is_atom(arg), do: {:atom, arg}

  defp shape(arg) when is_list(arg), do: {:list, arg}

  defp shape(arg) when is_tuple(arg), do: {:tuple, Tuple.to_list(arg)}

  defp shape(_arg), do: nil

  describe "is_mfa_runner/3" do
    test "functions that run the function their args name" do
      for {module, function, arity} <- functions() do
        assert is_mfa_runner(module, function, arity)
      end
    end

    test "other functions" do
      for {module, function, arity} <- [
            {:erlang, :hibernate, 0},
            {:erlang, :spawn, 1},
            {:erlang, :spawn, 2},
            {:erlang, :spawn_link, 2},
            {:erlang, :spawn_monitor, 2},
            {:erlang, :spawn_opt, 3},
            {:erlang, :spawn_request, 2},
            {:erlang, :apply, 3},
            {:erlang, :apply_after, 4},
            {:proc_lib, :spawn, 1},
            {:rpc, :call, 3},
            {:timer, :apply_after, 3},
            {:timer, :send_after, 3},
            {:timer, :spawn, 3},
            {:timer, :tc, 2},
            {Agent, :get, 3},
            {Task, :async, 1}
          ] do
        refute is_mfa_runner(module, function, arity)
      end
    end
  end

  describe "functions/0" do
    test "sorted" do
      result = functions()

      assert {:erlang, :spawn, 3} in result
      assert {:rpc, :call, 4} in result
      assert {Task, :async, 3} in result

      assert result == Enum.sort(result)
    end

    # An entry with a wrong arity matches no call, which nothing else would show.
    test "each is an exported function of its module" do
      for {module, function, arity} <- functions() do
        Code.ensure_loaded!(module)

        assert function_exported?(module, function, arity),
               "#{inspect(module)}.#{function}/#{arity} is not exported"
      end
    end
  end

  describe "split/4" do
    test "module argument first" do
      assert split(:erlang, :spawn, [:m, :f, [1]], &shape/1) == {[{:m, :f, [1], 0}], []}
      assert split(:erlang, :spawn_link, [:m, :f, [1]], &shape/1) == {[{:m, :f, [1], 0}], []}
      assert split(:erlang, :spawn_monitor, [:m, :f, [1]], &shape/1) == {[{:m, :f, [1], 0}], []}

      assert split(:erlang, :spawn_opt, [:m, :f, [1], [:link]], &shape/1) ==
               {[{:m, :f, [1], 0}], [[:link]]}

      assert split(:erlang, :spawn_request, [:m, :f, [1]], &shape/1) == {[{:m, :f, [1], 0}], []}
      assert split(:erlang, :hibernate, [:m, :f, [1]], &shape/1) == {[{:m, :f, [1], 0}], []}
      assert split(:proc_lib, :hibernate, [:m, :f, [1]], &shape/1) == {[{:m, :f, [1], 0}], []}
      assert split(:proc_lib, :spawn, [:m, :f, [1]], &shape/1) == {[{:m, :f, [1], 0}], []}

      assert split(:timer, :tc, [:m, :f, [1], :second], &shape/1) ==
               {[{:m, :f, [1], 0}], [:second]}

      assert split(Process, :hibernate, [:m, :f, [1]], &shape/1) == {[{:m, :f, [1], 0}], []}
      assert split(Task, :async, [:m, :f, [1]], &shape/1) == {[{:m, :f, [1], 0}], []}
    end

    test "node argument first" do
      assert split(:erlang, :spawn, [:n, :m, :f, [1]], &shape/1) == {[{:m, :f, [1], 0}], [:n]}

      assert split(:erlang, :spawn_link, [:n, :m, :f, [1]], &shape/1) ==
               {[{:m, :f, [1], 0}], [:n]}

      assert split(:erlang, :spawn_monitor, [:n, :m, :f, [1]], &shape/1) ==
               {[{:m, :f, [1], 0}], [:n]}

      assert split(:erlang, :spawn_opt, [:n, :m, :f, [1], [:link]], &shape/1) ==
               {[{:m, :f, [1], 0}], [:n, [:link]]}

      assert split(:erlang, :spawn_request, [:n, :m, :f, [1], [:link]], &shape/1) ==
               {[{:m, :f, [1], 0}], [:n, [:link]]}

      assert split(:rpc, :call, [:n, :m, :f, [1]], &shape/1) == {[{:m, :f, [1], 0}], [:n]}
      assert split(:rpc, :call, [:n, :m, :f, [1], 9], &shape/1) == {[{:m, :f, [1], 0}], [:n, 9]}
    end

    test "time argument first" do
      for function <- [:apply_after, :apply_interval, :apply_repeatedly] do
        assert split(:timer, function, [9, :m, :f, [1]], &shape/1) == {[{:m, :f, [1], 0}], [9]}
      end
    end

    test "spawn_request/4 with an atom third argument takes a node first" do
      assert split(:erlang, :spawn_request, [:n, :m, :f, [1]], &shape/1) ==
               {[{:m, :f, [1], 0}], [:n]}
    end

    test "spawn_request/4 with any other third argument takes options last" do
      assert split(:erlang, :spawn_request, [:m, :f, [1], [:link]], &shape/1) ==
               {[{:m, :f, [1], 0}], [[:link]]}

      assert split(:erlang, :spawn_request, [:m, :f, "args", [:link]], &shape/1) ==
               {[{:m, :f, "args", 0}], [[:link]]}
    end

    test "multicall/4 with an atom third argument takes nodes first" do
      assert split(:rpc, :multicall, [[:n], :m, :f, [1]], &shape/1) ==
               {[{:m, :f, [1], 0}], [[:n]]}
    end

    test "multicall/4 with any other third argument takes a timeout last" do
      assert split(:rpc, :multicall, [:m, :f, [1], 9], &shape/1) == {[{:m, :f, [1], 0}], [9]}
    end

    test "supervisor argument first" do
      assert split(Task.Supervisor, :async, [:s, :m, :f, [1], []], &shape/1) ==
               {[{:m, :f, [1], 0}], [:s, []]}
    end

    test "front args" do
      assert split(Agent, :get, [:a, :m, :f, [1]], &shape/1) == {[{:m, :f, [1], 1}], [:a]}
      assert split(Agent, :get, [:a, :m, :f, [1], 9], &shape/1) == {[{:m, :f, [1], 1}], [:a, 9]}

      assert split(Task, :async_stream, [[:e], :m, :f, [1]], &shape/1) ==
               {[{:m, :f, [1], 1}], [[:e]]}
    end

    test "module argument third, with front args" do
      for function <- [:async_stream, :async_stream_nolink] do
        assert split(Task.Supervisor, function, [:s, [:e], :m, :f, [1]], &shape/1) ==
                 {[{:m, :f, [1], 1}], [:s, [:e]]}

        assert split(Task.Supervisor, function, [:s, [:e], :m, :f, [1], []], &shape/1) ==
                 {[{:m, :f, [1], 1}], [:s, [:e], []]}
      end
    end

    test "dispatch/3,4 with a module, function and args tuple" do
      assert split(Registry, :dispatch, [:r, "k", {:m, :f, [1]}], &shape/1) ==
               {[{:m, :f, [1], 1}], [:r, "k"]}

      assert split(Registry, :dispatch, [:r, "k", {:m, :f, [1]}, [:o]], &shape/1) ==
               {[{:m, :f, [1], 1}], [:r, "k", [:o]]}
    end

    test "dispatch/3,4 with anything else" do
      for arg <- ["fun", {:m, :f}, [{:m, :f, [1]}]] do
        assert split(Registry, :dispatch, [:r, "k", arg], &shape/1) == {[], [:r, "k", arg]}

        assert split(Registry, :dispatch, [:r, "k", arg, [:o]], &shape/1) ==
                 {[], [:r, "k", arg, [:o]]}
      end
    end

    test "pmap/3 with a module and function tuple" do
      assert split(:rpc, :pmap, [{:m, :f}, [1], [:e]], &shape/1) ==
               {[{:m, :f, [1], 1}], [[:e]]}
    end

    test "pmap/3 with anything else" do
      for arg <- ["tuple", {:m, :f, [1]}] do
        assert split(:rpc, :pmap, [arg, [1], [:e]], &shape/1) == {[], [arg, [1], [:e]]}
      end
    end

    test "parallel_eval/1 with a list of module, function and args tuples" do
      assert split(:rpc, :parallel_eval, [[{:m, :f, [1]}, {:n, :g, []}]], &shape/1) ==
               {[{:m, :f, [1], 0}, {:n, :g, [], 0}], []}
    end

    test "parallel_eval/1 with a list that has other elements" do
      assert split(:rpc, :parallel_eval, [["x", {:m, :f, [1]}, {:m, :f}]], &shape/1) ==
               {[{:m, :f, [1], 0}], ["x", {:m, :f}]}
    end

    test "parallel_eval/1 with anything else" do
      assert split(:rpc, :parallel_eval, ["list"], &shape/1) == {[], ["list"]}
    end

    test "other functions" do
      assert split(:erlang, :spawn, [:m, :f], &shape/1) == nil
      assert split(:erlang, :apply, [:m, :f, [1]], &shape/1) == nil
      assert split(:timer, :spawn, [:m, :f, [1]], &shape/1) == nil
    end
  end

  describe "might_run?/3" do
    defp might_run_code?(module, function, args) do
      [module_ir, function_ir, args_ir] =
        Enum.map([module, function, args], &IR.for_code(&1, %Context{}))

      might_run?(module_ir, function_ir, args_ir)
    end

    test "module, function or args list not written out" do
      assert might_run_code?("x", ":start_link", "[MyModule, :run, [y]]")
      assert might_run_code?(":proc_lib", "x", "[MyModule, :run, [y]]")
      assert might_run_code?(":proc_lib", ":start_link", "x")
      assert might_run_code?(":proc_lib", ":start_link", "[x | y]")
      assert might_run_code?("x", "y", "z")
    end

    test "function to run not written out" do
      assert might_run_code?("x", ":start_link", "[y, z, args]")
      assert might_run_code?("x", ":dispatch", "[y, z, target]")
    end

    test "module or function that isn't one of a runner" do
      refute might_run_code?("MyModule", "x", "[MyModule, :run, [y]]")
      refute might_run_code?("x", ":my_fun", "[MyModule, :run, [y]]")
      refute might_run_code?(":proc_lib", ":init_p", "x")
      refute might_run_code?("[x]", ":start_link", "y")
    end

    test "args that no runner with the written name takes" do
      refute might_run_code?("x", ":start_link", "[y]")
      refute might_run_code?("x", ":start_link", "[y, 1, [z]]")
      refute might_run_code?("x", ":start_link", "[y, :run, :no_list]")
      refute might_run_code?("x", ":start_link", "%{y: z}")
      refute might_run_code?("x", ":dispatch", "[y, z, fn entries -> entries end]")
    end
  end

  describe "run_calls/3" do
    defp run_calls_of_code(module, function, args) do
      [module_ir, function_ir, args_ir] =
        Enum.map([module, function, args], &IR.for_code(&1, %Context{}))

      run_calls(module_ir, function_ir, args_ir)
    end

    test "function that runs the one its args name, written out" do
      assert run_calls_of_code(":proc_lib", ":start_link", "[:m, :f, [:a]]") == [
               {%IR.AtomType{value: :m}, %IR.AtomType{value: :f},
                %IR.ListType{data: [%IR.AtomType{value: :a}]}, 0}
             ]
    end

    test "other function, written out" do
      assert run_calls_of_code(":proc_lib", ":start_link", "[:m, :f]") == []
      assert run_calls_of_code("MyModule", ":start_link", "[:m, :f, [:a]]") == []
    end

    test "module, function or args list not written out" do
      assert run_calls_of_code("x", ":start_link", "[:m, :f, [:a]]") == [:unknown]
      assert run_calls_of_code(":proc_lib", "x", "[:m, :f, [:a]]") == [:unknown]
      assert run_calls_of_code(":proc_lib", ":start_link", "x") == [:unknown]
      assert run_calls_of_code("x", ":my_fun", "[:m, :f, [:a]]") == []
    end

    test ":erlang.apply/3" do
      assert run_calls_of_code(":erlang", ":apply", "[:m, :f, [:a]]") == [
               {%IR.AtomType{value: :m}, %IR.AtomType{value: :f},
                %IR.ListType{data: [%IR.AtomType{value: :a}]}, 0}
             ]

      assert run_calls_of_code(":erlang", ":apply", "x") == [:unknown]
      assert run_calls_of_code(":erlang", ":apply", "[:m | x]") == [:unknown]
      assert run_calls_of_code(":erlang", ":apply", "[x, [:a]]") == []
      assert run_calls_of_code("x", ":apply", "[:m, :f, [:a]]") == [:unknown]
    end
  end

  describe "possible_calls/3" do
    @module %IR.AtomType{value: :m}
    @function %IR.AtomType{value: :f}
    @args_list %IR.ListType{data: [%IR.AtomType{value: :a}]}
    @other %IR.Variable{name: :other}

    test "function with one form" do
      assert possible_calls(:erlang, :spawn, [@module, @other, @args_list]) ==
               [{@module, @other, @args_list, 0}]
    end

    test "function with two forms, with an atom or a list as the third argument" do
      for {module, function} <- [{:erlang, :spawn_request}, {:rpc, :multicall}] do
        assert possible_calls(module, function, [@other, @module, @function, @args_list]) ==
                 [{@module, @function, @args_list, 0}]

        assert possible_calls(module, function, [@module, @function, @args_list, @other]) ==
                 [{@module, @function, @args_list, 0}]
      end
    end

    test "function with two forms, with anything else as the third argument" do
      for {module, function} <- [{:erlang, :spawn_request}, {:rpc, :multicall}] do
        node = %IR.Variable{name: :node}

        assert possible_calls(module, function, [node, @module, @other, @args_list]) == [
                 {node, @module, @other, 0},
                 {@module, @other, @args_list, 0}
               ]
      end
    end

    test "function that takes a tuple" do
      tuple = %IR.TupleType{data: [@module, @other, @args_list]}
      function = %IR.AnonymousFunctionType{arity: 1, clauses: []}

      assert possible_calls(Registry, :dispatch, [@other, @other, tuple]) ==
               [{@module, @other, @args_list, 1}]

      assert possible_calls(Registry, :dispatch, [@other, @other, @other]) == [:unknown]
      assert possible_calls(Registry, :dispatch, [@other, @other, function]) == []
      assert possible_calls(:rpc, :pmap, [@other, @args_list, @other]) == [:unknown]
    end

    test "function that takes a list of tuples" do
      tuple = %IR.TupleType{data: [@module, @function, @args_list]}

      assert possible_calls(:rpc, :parallel_eval, [%IR.ListType{data: [tuple, @other]}]) ==
               [{@module, @function, @args_list, 0}, :unknown]

      assert possible_calls(:rpc, :parallel_eval, [@other]) == [:unknown]
    end
  end

  describe "named_functions/5" do
    defp named(module, function, args),
      do: named_functions(module, function, args, &shape/1, "front")

    test "one level" do
      assert named(Task, :start, [:m, :f, [1, 2]]) == {[{:m, :f, 2}], [1, 2]}
      assert named(:rpc, :call, [:n, :m, :f, [1]]) == {[{:m, :f, 1}], [:n, 1]}
    end

    test "two levels" do
      assert named(Task, :start, [:timer, :tc, [:m, :f, [1]]]) ==
               {[{:timer, :tc, 3}, {:m, :f, 1}], [1]}
    end

    test "three levels" do
      assert named(Task, :start, [:timer, :tc, [:proc_lib, :spawn, [:n, :m, :f, [1]]]]) ==
               {[{:timer, :tc, 3}, {:proc_lib, :spawn, 4}, {:m, :f, 1}], [:n, 1]}
    end

    test ":erlang.apply/3" do
      assert named(:erlang, :apply, [:m, :f, [1]]) == {[{:m, :f, 1}], [1]}

      assert named(:erlang, :apply, [:timer, :tc, [:m, :f, [1]]]) ==
               {[{:timer, :tc, 3}, {:m, :f, 1}], [1]}

      assert named(Task, :start, [:erlang, :apply, [:m, :f, [1]]]) ==
               {[{:erlang, :apply, 3}, {:m, :f, 1}], [1]}
    end

    test "front args at the first level" do
      assert named(Registry, :dispatch, [1, 2, {:m, :f, [3]}]) == {[{:m, :f, 2}], [1, 2, 3]}

      # The agent's state is the module that apply/3 gets.
      assert named(Agent, :get, [1, :erlang, :apply, [:f, [2]]]) ==
               {[{:erlang, :apply, 3}], [1, :f, [2]]}
    end

    test "front args at an inner level" do
      assert named(Task, :start, [Registry, :dispatch, [1, 2, {:m, :f, [3]}]]) ==
               {[{Registry, :dispatch, 3}, {:m, :f, 2}], [1, 2, 3]}

      # The agent's state is the time that apply_after/4 gets.
      assert named(Agent, :get, [1, :timer, :apply_after, [:m, :f, [2]]]) ==
               {[{:timer, :apply_after, 4}, {:m, :f, 1}], [1, 2]}
    end

    test "several named calls" do
      calls = [{:timer, :tc, [:m1, :f1, []]}, 1, {:m2, :f2, [2]}]

      assert named(:rpc, :parallel_eval, [calls]) ==
               {[{:timer, :tc, 3}, {:m1, :f1, 0}, {:m2, :f2, 1}], [1, 2]}
    end

    test "level that isn't written out" do
      assert named(Task, :start, [1, :f, [2]]) == {[], [1, :f, [2]]}
      assert named(Task, :start, [:timer, :tc, 1]) == {[], [:timer, :tc, 1]}

      assert named(Task, :start, [:timer, :tc, [1, :f, [2]]]) ==
               {[{:timer, :tc, 3}], [1, :f, [2]]}

      assert named(Task, :start, [:timer, :tc, [:m, 1, [2]]]) ==
               {[{:timer, :tc, 3}], [:m, 1, [2]]}

      assert named(Task, :start, [:timer, :tc, [:m, :f, 1]]) == {[{:timer, :tc, 3}], [:m, :f, 1]}
    end

    test "any other function" do
      assert named(:my_module, :spawn, [:m, :f, [1]]) == {[], [:m, :f, [1]]}

      # No function that runs another one has this arity.
      assert named(Task, :start, [:timer, :tc, [:m, :f]]) == {[{:timer, :tc, 2}], [:m, :f]}
    end
  end

  test "named_functions_ir/3" do
    x = %IR.Variable{name: :x}
    tuple = %IR.TupleType{data: [%IR.AtomType{value: :m}, %IR.AtomType{value: :f}, ir_list([x])]}

    args = [
      %IR.AtomType{value: Registry},
      %IR.AtomType{value: :dispatch},
      ir_list([x, x, tuple])
    ]

    assert named_functions_ir(Task, :start, args) ==
             {[{Registry, :dispatch, 3}, {:m, :f, 2}], [x, x, x]}
  end

  describe "split_ir/3" do
    @args_list %IR.ListType{data: [%IR.Variable{name: :x}]}
    @function %IR.AtomType{value: :f}
    @module %IR.AtomType{value: :m}
    @other %IR.Variable{name: :other}

    test "atoms" do
      assert split_ir(:rpc, :multicall, [@other, @module, @function, @args_list]) ==
               {[{@module, @function, @args_list, 0}], [@other]}

      assert split_ir(:rpc, :multicall, [@module, @function, @args_list, @other]) ==
               {[{@module, @function, @args_list, 0}], [@other]}
    end

    test "lists and tuples" do
      tuple = %IR.TupleType{data: [@module, @function, @args_list]}

      assert split_ir(:rpc, :parallel_eval, [%IR.ListType{data: [tuple, @other]}]) ==
               {[{@module, @function, @args_list, 0}], [@other]}
    end

    test "other functions" do
      assert split_ir(:erlang, :apply, [@module, @function, @args_list]) == nil
    end
  end

  test "put_front_args/2" do
    arg = %IR.AtomType{value: :a}
    list = %IR.ListType{data: [arg]}
    variable = %IR.Variable{name: :x}

    assert put_front_args(list, 0) == list

    assert put_front_args(list, 2) == %IR.ListType{
             data: [%IR.Variable{}, %IR.Variable{}, arg]
           }

    assert put_front_args(variable, 2) == variable
  end

  test "written_value?/1" do
    for code <- [":a", "1", "1.0", ~s("a"), "[x]", "%{a: x}", "{x, y}", "fn -> x end"] do
      ir = IR.for_code(code, %Context{})
      assert {code, written_value?(ir)} == {code, true}
    end

    for code <- ["x", "x.a", "my_fun(x)", "MyModule.my_fun(x)", "[x | y]", "case x do y -> y end"] do
      ir = IR.for_code(code, %Context{})
      assert {code, written_value?(ir)} == {code, false}
    end
  end
end
