defmodule Hologram.Compiler.PausableFunctionsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.CompiledErlang, only: [info: 2]
  import Hologram.Compiler.PausableFunctions

  alias Hologram.Commons.PLT
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Protocol2
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Protocol3

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # Takes the functions as {module, name, arity} => what each calls, or :pauses, and returns the
  # listed ones, sorted.
  defp list_pausable(functions, async_mfas \\ [], waiting_ports \\ []) do
    items =
      functions
      |> Enum.group_by(
        fn {{module, _name, _arity}, _targets} -> module end,
        fn {{_module, name, arity}, targets} -> {{name, arity}, targets(targets)} end
      )
      |> Enum.map(fn {module, pause_targets} ->
        {module, %{pause_targets: Map.new(pause_targets)}}
      end)

    plt = PLT.start(items: items)
    result = list(plt, MapSet.new(async_mfas), waiting_ports)
    PLT.stop(plt)

    Enum.sort(result)
  end

  defp targets(:pauses), do: :pauses

  defp targets(mfas), do: MapSet.new(mfas)

  describe "list/3" do
    test "function that calls nothing" do
      assert list_pausable(%{{:m, :a, 0} => []}) == []
    end

    test "function that can pause whatever it calls" do
      assert list_pausable(%{{:m, :a, 0} => :pauses}) == [{:m, :a, 0}]
    end

    test "plain functions that call plain ones, also of other modules" do
      functions = %{
        {:m, :a, 0} => [{:m, :b, 0}, {:n, :c, 0}],
        {:m, :b, 0} => [{:n, :c, 0}],
        {:n, :c, 0} => []
      }

      assert list_pausable(functions) == []
    end

    test "callers of a function that can pause, direct and not" do
      functions = %{
        {:m, :a, 0} => [{:m, :b, 0}, {:m, :d, 0}],
        {:m, :b, 0} => [{:n, :c, 0}],
        {:m, :d, 0} => [],
        {:n, :c, 0} => :pauses
      }

      assert list_pausable(functions) == [{:m, :a, 0}, {:m, :b, 0}, {:n, :c, 0}]
    end

    test "callers of a hand port that waits for a promise, without the port" do
      functions = %{
        {:m, :a, 0} => [{:m, :b, 0}],
        {:m, :b, 0} => [{:n, :port, 1}],
        {:m, :c, 0} => [{:n, :port, 2}]
      }

      assert list_pausable(functions, [], [{:n, :port, 1}]) == [{:m, :a, 0}, {:m, :b, 0}]
    end

    test "function that calls itself, and its caller" do
      functions = %{
        {:m, :a, 0} => [{:m, :b, 0}],
        {:m, :b, 0} => [{:m, :b, 0}, {:m, :c, 0}],
        {:m, :c, 0} => []
      }

      assert list_pausable(functions) == [{:m, :a, 0}, {:m, :b, 0}]
    end

    test "cycle through several functions and modules" do
      functions = %{
        {:m, :a, 0} => [{:n, :b, 0}],
        {:n, :b, 0} => [{:o, :c, 0}, {:o, :leaf, 0}],
        {:o, :c, 0} => [{:m, :a, 0}],
        {:o, :leaf, 0} => []
      }

      assert list_pausable(functions) == [{:m, :a, 0}, {:n, :b, 0}, {:o, :c, 0}]
    end

    test "functions with the same name and another arity are apart" do
      functions = %{{:m, :a, 0} => [{:m, :a, 1}], {:m, :a, 1} => []}

      assert list_pausable(functions) == []
    end

    test "call of a function that isn't compiled" do
      functions = %{
        # A hand port or a C function of a module with compiled functions.
        {:m, :a, 0} => [{:m, :ported, 0}],
        # A module missing from the PLT.
        {:m, :b, 0} => [{:missing, :f, 0}]
      }

      assert list_pausable(functions) == []
    end

    test "call of a hand port that calls callbacks" do
      functions = %{{:m, :a, 0} => [{:erlang, :apply, 2}], {:m, :b, 0} => [{:lists, :reverse, 2}]}

      assert list_pausable(functions) == [{:m, :a, 0}]
    end

    # What a real build asks, as opposed to the runs of BytecodeRunner with every function pausable.
    test "call of a hand port that has a block in the scheduler" do
      assert list_pausable(%{{:m, :a, 0} => [{:file, :format_error, 1}]}) == [{:m, :a, 0}]
    end

    test "call of a function of an Elixir-named module" do
      assert list_pausable(%{{:m, :a, 0} => [{Enum, :count, 1}]}) == [{:m, :a, 0}]
    end

    test "call of a compiled function of an Elixir-named module" do
      functions = %{{:m, :a, 0} => [{String.Chars, :f, 1}], {String.Chars, :f, 1} => []}

      assert list_pausable(functions) == []
    end

    test "leaves the async set out, but not the callers of its functions" do
      functions = %{
        {:m, :a, 0} => [{:m, :b, 0}],
        {:m, :b, 0} => :pauses,
        {:m, :c, 0} => []
      }

      assert list_pausable(functions, [{:m, :b, 0}, {:m, :c, 0}]) == [{:m, :a, 0}]
    end

    test "real modules" do
      items = for module <- [:lists, :orddict], do: {module, info(module, @erlang_js_dir)}
      plt = PLT.start(items: items)
      result = list(plt, MapSet.new())
      PLT.stop(plt)

      # Calls itself.
      assert MapSet.member?(result, {:orddict, :store, 3})
      # Calls orddict:reverse_pairs/2, which calls itself.
      assert MapSet.member?(result, {:orddict, :from_list, 1})
      refute MapSet.member?(result, {:orddict, :new, 0})
      # Calls a callback.
      assert MapSet.member?(result, {:lists, :map, 2})
      assert MapSet.member?(result, {:lists, :foldr, 3})
      # A hand port.
      refute MapSet.member?(result, {:lists, :reverse, 2})
    end

    test "dispatcher of a consolidated protocol whose only implementation can't pause, and its caller" do
      # Protocol2 has an implementation for Any only.
      for {protocol, impl} <- [{Protocol2, Protocol2.Any}, {Protocol3, Protocol3.Integer}] do
        caller_info = %{pause_targets: %{{:a, 1} => MapSet.new([{protocol, :run, 1}])}}
        infos = for module <- [protocol, impl], do: {module, info(module, @erlang_js_dir)}

        plt = PLT.start(items: [{:m, caller_info} | infos])
        result = list(plt, MapSet.new())
        PLT.stop(plt)

        assert MapSet.member?(result, {protocol, :run, 1})
        assert MapSet.member?(result, {:m, :a, 1})
        refute MapSet.member?(result, {impl, :run, 1})
      end
    end

    test "empty PLT" do
      assert list_pausable(%{}) == []
    end
  end
end
