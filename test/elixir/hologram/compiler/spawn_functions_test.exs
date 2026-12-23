defmodule Hologram.Compiler.SpawnFunctionsTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Compiler.SpawnFunctions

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
            {:timer, :spawn, 3}
          ] do
        refute is_spawn(module, function, arity)
      end
    end
  end

  test "functions/0" do
    assert functions() == [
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
