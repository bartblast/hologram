defmodule Hologram.Compiler.MFARunnersTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Compiler.MFARunners

  defp atom?(arg), do: is_atom(arg)

  describe "is_mfa_runner/3" do
    test "functions that run the function their args name" do
      for {module, function, arity} <- [
            {:erlang, :hibernate, 3},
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
            {:proc_lib, :hibernate, 3},
            {:proc_lib, :spawn, 3},
            {:timer, :apply_after, 4},
            {:timer, :apply_interval, 4},
            {:timer, :apply_repeatedly, 4},
            {Process, :hibernate, 3}
          ] do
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
            {:timer, :apply_after, 3},
            {:timer, :send_after, 3},
            {:timer, :spawn, 3}
          ] do
        refute is_mfa_runner(module, function, arity)
      end
    end
  end

  test "functions/0" do
    assert functions() == [
             {Process, :hibernate, 3},
             {:erlang, :hibernate, 3},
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
             {:proc_lib, :hibernate, 3},
             {:proc_lib, :spawn, 3},
             {:timer, :apply_after, 4},
             {:timer, :apply_interval, 4},
             {:timer, :apply_repeatedly, 4}
           ]
  end

  describe "split/4" do
    test "module argument first" do
      assert split(:erlang, :spawn, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], []}
      assert split(:erlang, :spawn_link, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], []}
      assert split(:erlang, :spawn_monitor, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], []}

      assert split(:erlang, :spawn_opt, [:m, :f, [1], [:link]], &atom?/1) ==
               {:m, :f, [1], [[:link]]}

      assert split(:erlang, :spawn_request, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], []}
      assert split(:erlang, :hibernate, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], []}
      assert split(:proc_lib, :hibernate, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], []}
      assert split(:proc_lib, :spawn, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], []}
      assert split(Process, :hibernate, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], []}
    end

    test "node argument first" do
      assert split(:erlang, :spawn, [:n, :m, :f, [1]], &atom?/1) == {:m, :f, [1], [:n]}
      assert split(:erlang, :spawn_link, [:n, :m, :f, [1]], &atom?/1) == {:m, :f, [1], [:n]}
      assert split(:erlang, :spawn_monitor, [:n, :m, :f, [1]], &atom?/1) == {:m, :f, [1], [:n]}

      assert split(:erlang, :spawn_opt, [:n, :m, :f, [1], [:link]], &atom?/1) ==
               {:m, :f, [1], [:n, [:link]]}

      assert split(:erlang, :spawn_request, [:n, :m, :f, [1], [:link]], &atom?/1) ==
               {:m, :f, [1], [:n, [:link]]}
    end

    test "time argument first" do
      for function <- [:apply_after, :apply_interval, :apply_repeatedly] do
        assert split(:timer, function, [9, :m, :f, [1]], &atom?/1) == {:m, :f, [1], [9]}
      end
    end

    test "spawn_request/4 with an atom third argument takes a node first" do
      assert split(:erlang, :spawn_request, [:n, :m, :f, [1]], &atom?/1) == {:m, :f, [1], [:n]}
    end

    test "spawn_request/4 with any other third argument takes options last" do
      assert split(:erlang, :spawn_request, [:m, :f, [1], [:link]], &atom?/1) ==
               {:m, :f, [1], [[:link]]}

      assert split(:erlang, :spawn_request, [:m, :f, "args", [:link]], &atom?/1) ==
               {:m, :f, "args", [[:link]]}
    end

    test "other functions" do
      assert split(:erlang, :spawn, [:m, :f], &atom?/1) == nil
      assert split(:erlang, :apply, [:m, :f, [1]], &atom?/1) == nil
      assert split(:timer, :spawn, [:m, :f, [1]], &atom?/1) == nil
    end
  end
end
