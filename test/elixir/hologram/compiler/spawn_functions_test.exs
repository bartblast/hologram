defmodule Hologram.Compiler.SpawnFunctionsTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Compiler.SpawnFunctions

  # The functions followed only with pausable execution on, each with the index of its module argument
  # and the number of args it puts before the ones in the args list.
  @pausable_functions [
    {:proc_lib, :spawn, 4, 1, 0},
    {:proc_lib, :spawn_link, 3, 0, 0},
    {:proc_lib, :spawn_link, 4, 1, 0},
    {:proc_lib, :spawn_opt, 4, 0, 0},
    {:proc_lib, :spawn_opt, 5, 1, 0},
    {:proc_lib, :start, 3, 0, 0},
    {:proc_lib, :start, 4, 0, 0},
    {:proc_lib, :start, 5, 0, 0},
    {:proc_lib, :start_link, 3, 0, 0},
    {:proc_lib, :start_link, 4, 0, 0},
    {:proc_lib, :start_link, 5, 0, 0},
    {:proc_lib, :start_monitor, 3, 0, 0},
    {:proc_lib, :start_monitor, 4, 0, 0},
    {:proc_lib, :start_monitor, 5, 0, 0},
    {Agent, :cast, 4, 1, 1},
    {Agent, :get, 4, 1, 1},
    {Agent, :get, 5, 1, 1},
    {Agent, :get_and_update, 4, 1, 1},
    {Agent, :get_and_update, 5, 1, 1},
    {Agent, :start, 3, 0, 0},
    {Agent, :start, 4, 0, 0},
    {Agent, :start_link, 3, 0, 0},
    {Agent, :start_link, 4, 0, 0},
    {Agent, :update, 4, 1, 1},
    {Agent, :update, 5, 1, 1},
    {Task, :async, 3, 0, 0},
    {Task, :async_stream, 4, 1, 1},
    {Task, :async_stream, 5, 1, 1},
    {Task, :start, 3, 0, 0},
    {Task, :start_link, 3, 0, 0},
    {Task.Supervisor, :async, 4, 1, 0},
    {Task.Supervisor, :async, 5, 1, 0},
    {Task.Supervisor, :async_nolink, 4, 1, 0},
    {Task.Supervisor, :async_nolink, 5, 1, 0},
    {Task.Supervisor, :async_stream, 5, 2, 1},
    {Task.Supervisor, :async_stream, 6, 2, 1},
    {Task.Supervisor, :async_stream_nolink, 5, 2, 1},
    {Task.Supervisor, :async_stream_nolink, 6, 2, 1},
    {Task.Supervisor, :start_child, 4, 1, 0},
    {Task.Supervisor, :start_child, 5, 1, 0}
  ]

  defp atom?(arg), do: is_atom(arg)

  describe "is_spawn/3" do
    test "spawn functions" do
      for {module, function, arity} <- [
            {:erlang, :spawn, 3},
            {:erlang, :spawn, 4},
            {:erlang, :spawn_link, 3},
            {:erlang, :spawn_link, 4},
            {:erlang, :spawn_monitor, 3},
            {:erlang, :spawn_monitor, 4},
            {:erlang, :spawn_opt, 4},
            {:erlang, :spawn_opt, 5},
            {:erlang, :spawn_request, 3},
            {:erlang, :spawn_request, 4},
            {:erlang, :spawn_request, 5},
            {:timer, :apply_after, 4},
            {:timer, :apply_interval, 4},
            {:timer, :apply_repeatedly, 4}
          ] do
        assert is_spawn(module, function, arity)
      end
    end

    test "functions of Agent, Task and proc_lib" do
      assert is_spawn(:proc_lib, :spawn, 3)

      for {module, function, arity, _index, _extra_args_count} <- @pausable_functions do
        assert is_spawn(module, function, arity)
      end
    end

    test "other functions" do
      for {module, function, arity} <- [
            {:erlang, :spawn, 1},
            {:erlang, :spawn, 2},
            {:erlang, :spawn_link, 2},
            {:erlang, :spawn_monitor, 2},
            {:erlang, :spawn_opt, 3},
            {:erlang, :spawn_request, 2},
            {:erlang, :apply, 3},
            {:erlang, :apply_after, 4},
            {:timer, :apply_after, 3},
            {:timer, :send_after, 3},
            {:timer, :spawn, 3},
            {:proc_lib, :hibernate, 3},
            {:proc_lib, :spawn, 1},
            {:proc_lib, :start, 2},
            {Agent, :cast, 2},
            {Agent, :start_link, 2},
            {Agent, :update, 3},
            {Task, :async, 1},
            {Task, :async_stream, 3},
            {Task.Supervisor, :async_stream, 4},
            {Task.Supervisor, :start_child, 3}
          ] do
        refute is_spawn(module, function, arity)
      end
    end
  end

  test "functions/0" do
    assert functions() == [
             {Agent, :cast, 4},
             {Agent, :get, 4},
             {Agent, :get, 5},
             {Agent, :get_and_update, 4},
             {Agent, :get_and_update, 5},
             {Agent, :start, 3},
             {Agent, :start, 4},
             {Agent, :start_link, 3},
             {Agent, :start_link, 4},
             {Agent, :update, 4},
             {Agent, :update, 5},
             {Task, :async, 3},
             {Task, :async_stream, 4},
             {Task, :async_stream, 5},
             {Task, :start, 3},
             {Task, :start_link, 3},
             {Task.Supervisor, :async, 4},
             {Task.Supervisor, :async, 5},
             {Task.Supervisor, :async_nolink, 4},
             {Task.Supervisor, :async_nolink, 5},
             {Task.Supervisor, :async_stream, 5},
             {Task.Supervisor, :async_stream, 6},
             {Task.Supervisor, :async_stream_nolink, 5},
             {Task.Supervisor, :async_stream_nolink, 6},
             {Task.Supervisor, :start_child, 4},
             {Task.Supervisor, :start_child, 5},
             {:erlang, :spawn, 3},
             {:erlang, :spawn, 4},
             {:erlang, :spawn_link, 3},
             {:erlang, :spawn_link, 4},
             {:erlang, :spawn_monitor, 3},
             {:erlang, :spawn_monitor, 4},
             {:erlang, :spawn_opt, 4},
             {:erlang, :spawn_opt, 5},
             {:erlang, :spawn_request, 3},
             {:erlang, :spawn_request, 4},
             {:erlang, :spawn_request, 5},
             {:proc_lib, :spawn, 3},
             {:proc_lib, :spawn, 4},
             {:proc_lib, :spawn_link, 3},
             {:proc_lib, :spawn_link, 4},
             {:proc_lib, :spawn_opt, 4},
             {:proc_lib, :spawn_opt, 5},
             {:proc_lib, :start, 3},
             {:proc_lib, :start, 4},
             {:proc_lib, :start, 5},
             {:proc_lib, :start_link, 3},
             {:proc_lib, :start_link, 4},
             {:proc_lib, :start_link, 5},
             {:proc_lib, :start_monitor, 3},
             {:proc_lib, :start_monitor, 4},
             {:proc_lib, :start_monitor, 5},
             {:timer, :apply_after, 4},
             {:timer, :apply_interval, 4},
             {:timer, :apply_repeatedly, 4}
           ]
  end

  describe "followed?/2" do
    test "functions of Agent, Task and proc_lib only with pausable execution on" do
      for {module, function, arity, _index, _extra_args_count} <- @pausable_functions do
        assert followed?({module, function, arity}, true)
        refute followed?({module, function, arity}, false)
      end
    end

    test "other functions always" do
      pausable_mfas =
        for {module, function, arity, _index, _extra_args_count} <- @pausable_functions,
            do: {module, function, arity}

      for mfa <- functions() -- pausable_mfas do
        assert followed?(mfa, true)
        assert followed?(mfa, false)
      end

      assert followed?({:proc_lib, :spawn, 3}, false)
    end
  end

  describe "split/4" do
    test "module argument first" do
      assert split(:erlang, :spawn, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], 0, []}
      assert split(:erlang, :spawn_link, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], 0, []}
      assert split(:erlang, :spawn_monitor, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], 0, []}

      assert split(:erlang, :spawn_opt, [:m, :f, [1], [:link]], &atom?/1) ==
               {:m, :f, [1], 0, [[:link]]}

      assert split(:erlang, :spawn_request, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], 0, []}
    end

    test "node argument first" do
      assert split(:erlang, :spawn, [:n, :m, :f, [1]], &atom?/1) == {:m, :f, [1], 0, [:n]}
      assert split(:erlang, :spawn_link, [:n, :m, :f, [1]], &atom?/1) == {:m, :f, [1], 0, [:n]}
      assert split(:erlang, :spawn_monitor, [:n, :m, :f, [1]], &atom?/1) == {:m, :f, [1], 0, [:n]}

      assert split(:erlang, :spawn_opt, [:n, :m, :f, [1], [:link]], &atom?/1) ==
               {:m, :f, [1], 0, [:n, [:link]]}

      assert split(:erlang, :spawn_request, [:n, :m, :f, [1], [:link]], &atom?/1) ==
               {:m, :f, [1], 0, [:n, [:link]]}
    end

    test "time argument first" do
      for function <- [:apply_after, :apply_interval, :apply_repeatedly] do
        assert split(:timer, function, [9, :m, :f, [1]], &atom?/1) == {:m, :f, [1], 0, [9]}
      end
    end

    test "functions of Agent, Task and proc_lib" do
      for {module, function, arity, index, extra_args_count} <- @pausable_functions do
        other_args = Enum.to_list(1..(arity - 3)//1)
        {before, rest} = Enum.split(other_args, index)
        args = before ++ [:m, :f, [1]] ++ rest

        assert {module, function, split(module, function, args, &atom?/1)} ==
                 {module, function, {:m, :f, [1], extra_args_count, other_args}}
      end
    end

    test "spawn_request/4 with an atom third argument takes a node first" do
      assert split(:erlang, :spawn_request, [:n, :m, :f, [1]], &atom?/1) == {:m, :f, [1], 0, [:n]}
    end

    test "spawn_request/4 with any other third argument takes options last" do
      assert split(:erlang, :spawn_request, [:m, :f, [1], [:link]], &atom?/1) ==
               {:m, :f, [1], 0, [[:link]]}

      assert split(:erlang, :spawn_request, [:m, :f, "args", [:link]], &atom?/1) ==
               {:m, :f, "args", 0, [[:link]]}
    end

    test "other functions" do
      assert split(:erlang, :spawn, [:m, :f], &atom?/1) == nil
      assert split(:erlang, :apply, [:m, :f, [1]], &atom?/1) == nil
      assert split(:timer, :spawn, [:m, :f, [1]], &atom?/1) == nil
    end
  end
end
