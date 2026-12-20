defmodule Hologram.Compiler.SpawnFunctionsTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Compiler.SpawnFunctions

  defp atom?(arg), do: is_atom(arg)

  describe "is_spawn/2" do
    test "spawn functions" do
      for {function, arity} <- [
            {:spawn, 3},
            {:spawn, 4},
            {:spawn_link, 3},
            {:spawn_link, 4},
            {:spawn_monitor, 3},
            {:spawn_monitor, 4},
            {:spawn_opt, 4},
            {:spawn_opt, 5},
            {:spawn_request, 3},
            {:spawn_request, 4},
            {:spawn_request, 5}
          ] do
        assert is_spawn(function, arity)
      end
    end

    test "other functions" do
      for {function, arity} <- [
            {:spawn, 1},
            {:spawn, 2},
            {:spawn_link, 2},
            {:spawn_monitor, 2},
            {:spawn_opt, 3},
            {:spawn_request, 2},
            {:apply, 3}
          ] do
        refute is_spawn(function, arity)
      end
    end
  end

  test "functions/0" do
    assert functions() == [
             spawn: 3,
             spawn: 4,
             spawn_link: 3,
             spawn_link: 4,
             spawn_monitor: 3,
             spawn_monitor: 4,
             spawn_opt: 4,
             spawn_opt: 5,
             spawn_request: 3,
             spawn_request: 4,
             spawn_request: 5
           ]
  end

  describe "split/3" do
    test "module argument first" do
      assert split(:spawn, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], []}
      assert split(:spawn_link, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], []}
      assert split(:spawn_monitor, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], []}
      assert split(:spawn_opt, [:m, :f, [1], [:link]], &atom?/1) == {:m, :f, [1], [[:link]]}
      assert split(:spawn_request, [:m, :f, [1]], &atom?/1) == {:m, :f, [1], []}
    end

    test "node argument first" do
      assert split(:spawn, [:n, :m, :f, [1]], &atom?/1) == {:m, :f, [1], [:n]}
      assert split(:spawn_link, [:n, :m, :f, [1]], &atom?/1) == {:m, :f, [1], [:n]}
      assert split(:spawn_monitor, [:n, :m, :f, [1]], &atom?/1) == {:m, :f, [1], [:n]}

      assert split(:spawn_opt, [:n, :m, :f, [1], [:link]], &atom?/1) ==
               {:m, :f, [1], [:n, [:link]]}

      assert split(:spawn_request, [:n, :m, :f, [1], [:link]], &atom?/1) ==
               {:m, :f, [1], [:n, [:link]]}
    end

    test "spawn_request/4 with an atom third argument takes a node first" do
      assert split(:spawn_request, [:n, :m, :f, [1]], &atom?/1) == {:m, :f, [1], [:n]}
    end

    test "spawn_request/4 with any other third argument takes options last" do
      assert split(:spawn_request, [:m, :f, [1], [:link]], &atom?/1) == {:m, :f, [1], [[:link]]}

      assert split(:spawn_request, [:m, :f, "args", [:link]], &atom?/1) ==
               {:m, :f, "args", [[:link]]}
    end

    test "other functions" do
      assert split(:spawn, [:m, :f], &atom?/1) == nil
      assert split(:apply, [:m, :f, [1]], &atom?/1) == nil
    end
  end
end
