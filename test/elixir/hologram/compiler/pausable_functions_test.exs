defmodule Hologram.Compiler.PausableFunctionsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.CompiledErlang, only: [info: 2]
  import Hologram.Compiler.PausableFunctions

  alias Hologram.Commons.PLT
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Protocol2
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Protocol3

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # Takes the functions as {module, name, arity} => what each calls, or :pauses, and what differs in
  # the infos by module, also for modules without such functions, and returns the listed ones, sorted.
  defp list_pausable(functions, async_mfas \\ [], infos \\ %{}) do
    items =
      functions
      |> Enum.group_by(
        fn {{module, _name, _arity}, _targets} -> module end,
        fn {{_module, name, arity}, targets} -> {{name, arity}, targets(targets)} end
      )
      |> Map.new(fn {module, pause_targets} -> {module, info_of(Map.new(pause_targets))} end)
      |> Map.merge(Map.new(infos, fn {module, _info} -> {module, info_of(%{})} end), fn
        _module, info, _empty -> info
      end)
      |> Enum.map(fn {module, info} -> {module, Map.merge(info, Map.get(infos, module, %{}))} end)

    plt = PLT.start(items: items)
    result = list(plt, MapSet.new(async_mfas))
    PLT.stop(plt)

    Enum.sort(result)
  end

  # The info of a module whose functions call what their pause targets say.
  defp info_of(pause_targets) do
    compiled =
      Map.new(pause_targets, fn
        {function, :pauses} -> {function, MapSet.new()}
        {function, targets} -> {function, targets}
      end)

    %{
      compiled: compiled,
      pause_targets: pause_targets,
      skipped: MapSet.new(),
      undefined_handler_exports: nil
    }
  end

  defp targets(:pauses), do: :pauses

  defp targets(mfas), do: MapSet.new(mfas)

  describe "list/2" do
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
        # A module with no info in the PLT.
        {:m, :b, 0} => [{:missing, :f, 0}]
      }

      assert list_pausable(functions, [], %{m: %{skipped: MapSet.new(ported: 0)}}) == []
    end

    test "call of a function its module doesn't define" do
      for module <- [:n, Module1] do
        functions = %{
          {:m, :a, 0} => [{module, :missing, 1}],
          {:m, :b, 0} => [{:m, :a, 0}],
          {:m, :c, 0} => [{module, :d, 0}],
          {module, :d, 0} => []
        }

        assert list_pausable(functions) ==
                 Enum.sort([{:m, :a, 0}, {:m, :b, 0}, {module, :missing, 1}])
      end
    end

    test "call of a missing function from one that pauses anyway" do
      functions = %{{:m, :a, 0} => :pauses}
      calls = MapSet.new([{:local, {:a, 0}}, {:n, :missing, 0}, {:module, Module1}, :callback])
      infos = %{m: %{compiled: %{{:a, 0} => calls}}, n: %{}}

      assert list_pausable(functions, [], infos) == [{:m, :a, 0}, {:n, :missing, 0}]
    end

    test "call of a missing function from one whose compiled code isn't used" do
      infos = %{
        m: %{
          compiled: %{{:a, 0} => MapSet.new([{:n, :missing, 0}])},
          skipped: MapSet.new(a: 0)
        },
        n: %{}
      }

      assert list_pausable(%{}, [], infos) == []
    end

    test "call of a skipped function" do
      functions = %{{:m, :a, 0} => [{:n, :skipped, 0}]}
      infos = %{n: %{skipped: MapSet.new(skipped: 0)}}

      assert list_pausable(functions, [], infos) == []
    end

    test "private function of a module whose undefined function handler can pause, and its caller" do
      handler = {:n, :"$handle_undefined_function", 2}

      functions = %{
        {:m, :a, 0} => [{:n, :private, 0}],
        {:m, :b, 0} => [{:n, :exported, 0}],
        {:n, :exported, 0} => [],
        {:n, :private, 0} => [],
        handler => :pauses
      }

      infos = %{
        n: %{
          undefined_handler_exports: MapSet.new("$handle_undefined_function": 2, exported: 0)
        }
      }

      assert list_pausable(functions, [], infos) == [
               {:m, :a, 0},
               handler,
               {:n, :private, 0}
             ]

      assert list_pausable(%{functions | handler => []}, [], infos) == []
    end

    test "undefined function handler that calls a private function of its module" do
      handler = {:n, :"$handle_undefined_function", 2}
      exports = MapSet.new("$handle_undefined_function": 2, exported: 0)

      functions = %{
        {:m, :a, 0} => [{:n, :private, 0}],
        {:n, :exported, 0} => [{:n, :private, 0}],
        {:n, :private, 0} => [],
        handler => [{:n, :private, 0}]
      }

      local_calls = MapSet.new([{:local, {:private, 0}}])

      local_info = %{
        compiled: %{
          {:exported, 0} => local_calls,
          {:private, 0} => MapSet.new(),
          {:"$handle_undefined_function", 2} => local_calls
        },
        undefined_handler_exports: exports
      }

      assert list_pausable(functions, [], %{n: local_info}) == []

      # Called by the module's name, the private function runs the handler again.
      by_name_info = %{undefined_handler_exports: exports}

      assert list_pausable(functions, [], %{n: by_name_info}) ==
               Enum.sort([{:m, :a, 0}, {:n, :exported, 0}, {:n, :private, 0}, handler])
    end

    test "undefined function handler that can pause because of another module's one" do
      handler_1 = {:n, :"$handle_undefined_function", 2}
      handler_2 = {:o, :"$handle_undefined_function", 2}

      functions = %{
        {:n, :private, 0} => [],
        {:o, :private, 0} => [],
        handler_1 => [{:o, :private, 0}],
        handler_2 => :pauses
      }

      info = %{undefined_handler_exports: MapSet.new("$handle_undefined_function": 2)}

      assert list_pausable(functions, [], %{n: info, o: info}) == [
               handler_1,
               {:n, :private, 0},
               handler_2,
               {:o, :private, 0}
             ]
    end

    test "missing function of the async set" do
      functions = %{{:m, :a, 0} => [{:n, :missing, 0}]}

      assert list_pausable(functions, [{:n, :missing, 0}], %{n: %{}}) == [{:m, :a, 0}]
    end

    test "real infos of missing, hand-ported, server-only and missing modules' functions" do
      no_beam = :pausable_functions_test_no_beam
      no_elixir_beam = Hologram.Test.Fixtures.Compiler.NotExisting

      calls = [
        {:lists, :missing, 1},
        {:lists, :reverse, 2},
        {:io, :_ansi_style_to_css, 1},
        {:gen_tcp, :connect, 3},
        {no_beam, :missing, 0},
        {no_elixir_beam, :missing, 0}
      ]

      functions =
        for {target, index} <- Enum.with_index(calls), into: %{} do
          {{:m, :f, index}, [target]}
        end

      infos = for {module, _name, _arity} <- calls, do: {module, info(module, @erlang_js_dir)}

      own_mfas =
        functions
        |> list_pausable([], Map.new(infos))
        |> Enum.filter(fn {module, name, _arity} -> module == :m or name == :missing end)

      assert own_mfas == [
               {no_elixir_beam, :missing, 0},
               {:lists, :missing, 1},
               {:m, :f, 0},
               {:m, :f, 4},
               {:m, :f, 5},
               {no_beam, :missing, 0}
             ]
    end

    test "call of a hand port that calls callbacks" do
      functions = %{{:m, :a, 0} => [{:erlang, :apply, 2}], {:m, :b, 0} => [{:lists, :reverse, 2}]}

      assert list_pausable(functions) == [{:m, :a, 0}]
    end

    # What a real build asks, as opposed to the runs of BytecodeRunner with every function pausable.
    test "call of a hand port that has a block in the scheduler" do
      for mfa <- [
            {:error_handler, :undefined_function, 3},
            {:error_handler, :undefined_lambda, 3},
            {:file, :format_error, 1}
          ] do
        assert list_pausable(%{{:m, :a, 0} => [mfa]}) == [{:m, :a, 0}]
      end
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
        caller_info = info_of(%{{:a, 1} => MapSet.new([{protocol, :run, 1}])})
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
